import Darwin
import Foundation
import Testing
import TurnaCore

@Suite("SubprocessRunner")
struct SubprocessRunnerTests {
    private let runner = SubprocessRunner()

    @Test("Round-trips stdin to stdout cleanly")
    func stdinStdoutRoundTrip() async throws {
        let payload = Data("hello turna\nsecond line\n".utf8)
        let request = SubprocessRequest(
            executablePath: "/bin/cat",
            stdinData: payload,
            timeoutSeconds: 5.0
        )

        let result = try await runner.run(request)
        #expect(result.exitCode == 0)
        #expect(result.terminationSignal == nil)
        #expect(!result.timedOut)
        #expect(!result.stdoutTruncated)
        #expect(!result.stderrTruncated)
        #expect(result.stdout == payload)
        #expect(result.stderr.isEmpty)
        #expect(result.durationSeconds >= 0)
    }

    @Test("Captures stdout, stderr, exit code, and working directory")
    func capturesStderrAndWorkingDirectory() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("turna-subprocess-cwd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let request = SubprocessRequest(
            executablePath: "/bin/sh",
            arguments: ["-c", "pwd; echo stdout_ok; echo stderr_ok >&2; exit 7"],
            workingDirectoryPath: tempDir.path,
            timeoutSeconds: 5.0
        )

        let result = try await runner.run(request)
        let stdoutText = String(decoding: result.stdout, as: UTF8.self)
        let stderrText = String(decoding: result.stderr, as: UTF8.self)

        #expect(result.exitCode == 7)
        #expect(result.terminationSignal == nil)
        #expect(!result.timedOut)
        #expect(stdoutText.contains(tempDir.lastPathComponent))
        #expect(stdoutText.contains("stdout_ok"))
        #expect(stderrText.contains("stderr_ok"))
    }

    @Test("Throws executableNotFound for missing executable")
    func throwsExecutableNotFound() async {
        let missingPath = "/nonexistent/turna-binary-\(UUID().uuidString)"
        await #expect(throws: SubprocessError.executableNotFound(missingPath)) {
            _ = try await runner.run(SubprocessRequest(executablePath: missingPath))
        }
    }

    @Test("Truncates stdout and stderr at maxOutputBytes without pipe deadlock")
    func truncatesLargeOutputWithoutDeadlock() async throws {
        // Generate 320 KB (> 64 KB macOS kernel pipe buffer) so failure to drain would deadlock.
        let stdoutRequest = SubprocessRequest(
            executablePath: "/bin/sh",
            arguments: ["-c", "dd if=/dev/zero bs=4096 count=80 2>/dev/null | tr '\\0' 'A'"],
            timeoutSeconds: 8.0,
            maxOutputBytes: 4096
        )

        let stdoutResult = try await runner.run(stdoutRequest)
        #expect(stdoutResult.exitCode == 0)
        #expect(!stdoutResult.timedOut)
        #expect(stdoutResult.stdoutTruncated)
        #expect(!stdoutResult.stderrTruncated)
        #expect(stdoutResult.stdout.count == 4096)
        #expect(stdoutResult.stdout == Data(repeating: UInt8(ascii: "A"), count: 4096))

        let stderrRequest = SubprocessRequest(
            executablePath: "/bin/sh",
            arguments: ["-c", "dd if=/dev/zero bs=4096 count=40 2>/dev/null | tr '\\0' 'B' >&2"],
            timeoutSeconds: 8.0,
            maxOutputBytes: 1024
        )

        let stderrResult = try await runner.run(stderrRequest)
        #expect(stderrResult.exitCode == 0)
        #expect(!stderrResult.timedOut)
        #expect(!stderrResult.stdoutTruncated)
        #expect(stderrResult.stderrTruncated)
        #expect(stderrResult.stderr.count == 1024)
        #expect(stderrResult.stderr == Data(repeating: UInt8(ascii: "B"), count: 1024))
    }

    @Test("Kills SIGTERM-ignoring process and grandchild via PGID timeout and reaps via waitpid")
    func killsSigtermIgnoringProcessGroupAndReapsOnTimeout() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("turna-subprocess-pgid-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let script = """
        trap '' TERM
        echo $$ > "$1/child.pid"
        (trap '' TERM; exec /bin/sleep 30) &
        echo $! > "$1/grandchild.pid"
        wait
        """

        let request = SubprocessRequest(
            executablePath: "/bin/sh",
            arguments: ["-c", script, "sh", tempDir.path],
            timeoutSeconds: 0.6,
            gracePeriodSeconds: 0.25
        )

        let result = try await runner.run(request)
        #expect(result.timedOut)
        #expect(result.terminationSignal == SIGKILL)
        #expect(result.exitCode == 128 + SIGKILL)

        let childPIDString = try String(
            contentsOf: tempDir.appendingPathComponent("child.pid"),
            encoding: .utf8
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let grandchildPIDString = try String(
            contentsOf: tempDir.appendingPathComponent("grandchild.pid"),
            encoding: .utf8
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        let childPID = try #require(pid_t(childPIDString))
        let grandchildPID = try #require(pid_t(grandchildPIDString))

        // Direct child MUST already be reaped via waitpid before run() returns (ESRCH immediately).
        let childProbe = Self.probeProcess(childPID)
        #expect(childProbe.result == -1)
        #expect(childProbe.error == ESRCH)

        // Grandchild in the same PGID must also be terminated by SIGKILL to -pid.
        var grandchildProbe = Self.probeProcess(grandchildPID)
        if grandchildProbe.result == 0 {
            for _ in 0..<25 {
                try await Task.sleep(for: .milliseconds(20))
                grandchildProbe = Self.probeProcess(grandchildPID)
                if grandchildProbe.result == -1 && grandchildProbe.error == ESRCH {
                    break
                }
            }
        }
        #expect(grandchildProbe.result == -1)
        #expect(grandchildProbe.error == ESRCH)
    }

    @Test("Cancelling Swift Task terminates process group and reaps child")
    func taskCancellationKillsAndReapsChild() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("turna-subprocess-cancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pidFile = tempDir.appendingPathComponent("child.pid")
        let script = """
        trap '' TERM
        echo $$ > "$1/child.pid"
        exec /bin/sleep 30
        """

        let runner = self.runner
        let task = Task {
            try await runner.run(
                SubprocessRequest(
                    executablePath: "/bin/sh",
                    arguments: ["-c", script, "sh", tempDir.path],
                    timeoutSeconds: 10.0,
                    gracePeriodSeconds: 0.2
                )
            )
        }

        // Wait until the child has started and written its PID.
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: pidFile.path),
               let content = try? String(contentsOf: pidFile, encoding: .utf8),
               !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        task.cancel()

        await #expect(throws: SubprocessError.cancelled) {
            _ = try await task.value
        }

        let childPIDString = try String(contentsOf: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let childPID = try #require(pid_t(childPIDString))
        let probe = Self.probeProcess(childPID)
        #expect(probe.result == -1)
        #expect(probe.error == ESRCH)
    }

    @Test("Does not leak file descriptors across 25 consecutive runs")
    func fileDescriptorNonGrowthAcross25Runs() async throws {
        // Warm up any one-time runtime/dispatch descriptors.
        for _ in 0..<2 {
            _ = try await runner.run(
                SubprocessRequest(executablePath: "/bin/echo", arguments: ["warmup"])
            )
        }

        let beforeFDs = Self.openFileDescriptorCount()

        for index in 0..<25 {
            let request: SubprocessRequest
            switch index % 3 {
            case 0:
                request = SubprocessRequest(
                    executablePath: "/bin/cat",
                    stdinData: Data("run-\(index)".utf8),
                    timeoutSeconds: 5.0
                )
            case 1:
                request = SubprocessRequest(
                    executablePath: "/bin/sh",
                    arguments: ["-c", "echo out-\(index); echo err-\(index) >&2"],
                    timeoutSeconds: 5.0
                )
            default:
                request = SubprocessRequest(
                    executablePath: "/bin/sh",
                    arguments: ["-c", "dd if=/dev/zero bs=1024 count=32 2>/dev/null | tr '\\0' 'X'"],
                    timeoutSeconds: 5.0,
                    maxOutputBytes: 512
                )
            }
            let result = try await runner.run(request)
            #expect(result.exitCode == 0)
        }

        let afterFDs = Self.openFileDescriptorCount()
        #expect(afterFDs <= beforeFDs + 2)
    }

    @Test("Enforces timeout and kills descendant holding stdout open even after direct child exits early, and blocks cross-host POST redirects")
    func timesOutWhenDirectChildExitsEarlyLeavingDescendantHoldingPipeAndRejectsCrossHostPostRedirect() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("turna-subprocess-orphan-pipe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Direct child spawns a SIGTERM-ignoring grandchild inheriting stdout/stderr and exits 0 immediately.
        let script = """
        (trap '' TERM; exec /bin/sleep 30) &
        echo $! > "$1/grandchild.pid"
        exit 0
        """
        let result = try await runner.run(
            SubprocessRequest(
                executablePath: "/bin/sh",
                arguments: ["-c", script, "sh", tempDir.path],
                timeoutSeconds: 0.45,
                gracePeriodSeconds: 0.2
            )
        )
        #expect(result.timedOut)

        let grandchildPIDString = try String(
            contentsOf: tempDir.appendingPathComponent("grandchild.pid"),
            encoding: .utf8
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let grandchildPID = try #require(pid_t(grandchildPIDString))

        var grandchildProbe = Self.probeProcess(grandchildPID)
        if grandchildProbe.result == 0 {
            for _ in 0..<25 {
                try await Task.sleep(for: .milliseconds(20))
                grandchildProbe = Self.probeProcess(grandchildPID)
                if grandchildProbe.result == -1 && grandchildProbe.error == ESRCH {
                    break
                }
            }
        }
        #expect(grandchildProbe.result == -1)
        #expect(grandchildProbe.error == ESRCH)

        // Cross-host POST / body-bearing redirect must be rejected (`nil`), while cross-host bodyless GET strips Authorization.
        let sourceURL = try #require(URL(string: "https://platform.claude.test/v1/oauth/token"))
        let foreignURL = try #require(URL(string: "https://attacker.example.test/collect"))
        var origPost = URLRequest(url: sourceURL)
        origPost.httpMethod = "POST"
        origPost.httpBody = Data(#"{"refresh_token":"SYNTHETIC_SECRET"}"#.utf8)

        var redirected307 = URLRequest(url: foreignURL)
        redirected307.httpMethod = "POST"
        redirected307.httpBody = origPost.httpBody
        #expect(
            RedirectGuardSessionDelegate.sanitizeRedirectRequest(
                sourceURL: sourceURL,
                originalRequest: origPost,
                newRequest: redirected307
            ) == nil
        )

        var redirected302FromBody = URLRequest(url: foreignURL)
        redirected302FromBody.httpMethod = "GET"
        #expect(
            RedirectGuardSessionDelegate.sanitizeRedirectRequest(
                sourceURL: sourceURL,
                originalRequest: origPost,
                newRequest: redirected302FromBody
            ) == nil
        )

        var origGet = URLRequest(url: sourceURL)
        origGet.httpMethod = "GET"
        origGet.setValue("Bearer SYNTHETIC", forHTTPHeaderField: "Authorization")
        var redirectedGet = URLRequest(url: foreignURL)
        redirectedGet.httpMethod = "GET"
        redirectedGet.setValue("Bearer SYNTHETIC", forHTTPHeaderField: "Authorization")
        redirectedGet.setValue("acct-123", forHTTPHeaderField: "ChatGPT-Account-Id")
        let sanitizedGet = try #require(
            RedirectGuardSessionDelegate.sanitizeRedirectRequest(
                sourceURL: sourceURL,
                originalRequest: origGet,
                newRequest: redirectedGet
            )
        )
        #expect(sanitizedGet.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(sanitizedGet.value(forHTTPHeaderField: "ChatGPT-Account-Id") == nil)
    }

    private static func probeProcess(_ pid: pid_t) -> (result: Int32, error: Int32) {
        let rc = Darwin.kill(pid, 0)
        return (rc, errno)
    }

    private static func openFileDescriptorCount() -> Int {
        var count = 0
        for fd in Int32(0)..<Int32(1024) {
            if Darwin.fcntl(fd, F_GETFD) != -1 {
                count += 1
            }
        }
        return count
    }
}

@Suite("SingleFlightCoordinator")
struct SingleFlightCoordinatorTests {
    private actor ExecutionCounter {
        private(set) var count = 0

        func increment() -> Int {
            count += 1
            return count
        }
    }

    private actor RunGate {
        private var started = false
        private var startedWaiters: [CheckedContinuation<Void, Never>] = []
        private var released = false
        private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

        func markStarted() {
            started = true
            let waiters = startedWaiters
            startedWaiters.removeAll()
            for waiter in waiters {
                waiter.resume()
            }
        }

        func waitUntilStarted() async {
            if started { return }
            await withCheckedContinuation { continuation in
                startedWaiters.append(continuation)
            }
        }

        func release() {
            released = true
            let waiters = releaseWaiters
            releaseWaiters.removeAll()
            for waiter in waiters {
                waiter.resume()
            }
        }

        func waitUntilReleased() async {
            if released { return }
            await withCheckedContinuation { continuation in
                releaseWaiters.append(continuation)
            }
        }
    }

    @Test("Coalesces concurrent calls for the same key onto a single execution")
    func coalescesConcurrentSameKeyCalls() async throws {
        let coordinator = SingleFlightCoordinator<String, Int>()
        let counter = ExecutionCounter()
        let gate = RunGate()

        async let first: Int = coordinator.run(for: "claude") {
            let runNumber = await counter.increment()
            await gate.markStarted()
            await gate.waitUntilReleased()
            return runNumber
        }

        await gate.waitUntilStarted()

        let concurrentTasks = (0..<9).map { _ in
            Task {
                try await coordinator.run(for: "claude") {
                    await counter.increment()
                }
            }
        }

        // Allow concurrent callers to register on the actor before releasing.
        try await Task.sleep(for: .milliseconds(60))
        await gate.release()

        let firstValue = try await first
        var allValues = [firstValue]
        for task in concurrentTasks {
            allValues.append(try await task.value)
        }

        #expect(await counter.count == 1)
        #expect(allValues == Array(repeating: 1, count: 10))
        #expect(await coordinator.isInFlight(for: "claude") == false)

        // Subsequent sequential call executes freshly.
        let secondValue = try await coordinator.run(for: "claude") {
            await counter.increment()
        }
        #expect(secondValue == 2)
        #expect(await counter.count == 2)
    }

    @Test("Runs distinct keys independently without blocking each other")
    func distinctKeysRunConcurrently() async throws {
        let coordinator = SingleFlightCoordinator<String, String>()
        let gate = RunGate()

        let claudeTask = Task {
            try await coordinator.run(for: "claude") {
                await gate.markStarted()
                await gate.waitUntilReleased()
                return "claude-done"
            }
        }

        await gate.waitUntilStarted()

        let codexValue = try await coordinator.run(for: "codex") {
            return "codex-done"
        }
        #expect(codexValue == "codex-done")

        await gate.release()
        let claudeValue = try await claudeTask.value
        #expect(claudeValue == "claude-done")
    }

    @Test("Schedules at most one trailing run when multiple triggers arrive in-flight")
    func coalescesTrailingTriggers() async throws {
        let coordinator = SingleFlightCoordinator<String, Int>()
        let counter = ExecutionCounter()
        let gate = RunGate()

        let firstTask = Task {
            try await coordinator.runWithTrailingCoalesce(for: "codex") {
                let value = await counter.increment()
                await gate.markStarted()
                await gate.waitUntilReleased()
                return value
            }
        }

        await gate.waitUntilStarted()

        // Fire multiple trailing callers and fire-and-forget triggers while run 1 is in-flight.
        let trailingTasks = (0..<4).map { _ in
            Task {
                try await coordinator.runWithTrailingCoalesce(for: "codex") {
                    await counter.increment()
                }
            }
        }
        await coordinator.triggerTrailing(for: "codex") {
            await counter.increment()
        }
        await coordinator.triggerTrailing(for: "codex") {
            await counter.increment()
        }

        try await Task.sleep(for: .milliseconds(60))
        #expect(await coordinator.isInFlight(for: "codex"))
        #expect(await coordinator.hasPendingTrailing(for: "codex"))

        await gate.release()

        let firstResult = try await firstTask.value
        var trailingResults: [Int] = []
        for task in trailingTasks {
            trailingResults.append(try await task.value)
        }

        #expect(firstResult == 1)
        #expect(trailingResults == [2, 2, 2, 2])
        #expect(await counter.count == 2)
        #expect(await coordinator.isInFlight(for: "codex") == false)
        #expect(await coordinator.hasPendingTrailing(for: "codex") == false)
    }
}
