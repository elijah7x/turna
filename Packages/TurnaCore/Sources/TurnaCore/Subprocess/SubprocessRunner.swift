import Darwin
import Foundation

public struct SubprocessRequest: Sendable, Equatable {
    public var executablePath: String
    public var arguments: [String]
    public var environment: [String: String]?
    public var workingDirectoryPath: String?
    public var stdinData: Data?
    public var timeoutSeconds: TimeInterval
    public var gracePeriodSeconds: TimeInterval
    public var maxOutputBytes: Int

    public init(
        executablePath: String,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        workingDirectoryPath: String? = nil,
        stdinData: Data? = nil,
        timeoutSeconds: TimeInterval = 8.0,
        gracePeriodSeconds: TimeInterval = 2.0,
        maxOutputBytes: Int = 1_048_576
    ) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.environment = environment
        self.workingDirectoryPath = workingDirectoryPath
        self.stdinData = stdinData
        self.timeoutSeconds = timeoutSeconds
        self.gracePeriodSeconds = gracePeriodSeconds
        self.maxOutputBytes = maxOutputBytes
    }
}

public struct SubprocessResult: Sendable, Equatable {
    public let exitCode: Int32
    public let terminationSignal: Int32?
    public let stdout: Data
    public let stderr: Data
    public let stdoutTruncated: Bool
    public let stderrTruncated: Bool
    public let timedOut: Bool
    public let durationSeconds: TimeInterval

    public init(
        exitCode: Int32,
        terminationSignal: Int32? = nil,
        stdout: Data = Data(),
        stderr: Data = Data(),
        stdoutTruncated: Bool = false,
        stderrTruncated: Bool = false,
        timedOut: Bool = false,
        durationSeconds: TimeInterval = 0
    ) {
        self.exitCode = exitCode
        self.terminationSignal = terminationSignal
        self.stdout = stdout
        self.stderr = stderr
        self.stdoutTruncated = stdoutTruncated
        self.stderrTruncated = stderrTruncated
        self.timedOut = timedOut
        self.durationSeconds = durationSeconds
    }
}

public enum SubprocessError: Error, Sendable, Equatable {
    case executableNotFound(String)
    case spawnFailed(errno: Int32, message: String)
    case cancelled
}

public protocol SubprocessRunning: Sendable {
    func run(_ request: SubprocessRequest) async throws -> SubprocessResult
    func run(
        _ request: SubprocessRequest,
        onOutputChunk: (@Sendable (Data) -> Void)?
    ) async throws -> SubprocessResult
}

public extension SubprocessRunning {
    func run(
        _ request: SubprocessRequest,
        onOutputChunk: (@Sendable (Data) -> Void)?
    ) async throws -> SubprocessResult {
        try await run(request)
    }
}

public final class SubprocessRunner: SubprocessRunning, Sendable {
    private let ioQueue: DispatchQueue
    private let timerQueue: DispatchQueue
    private let registry: ActiveProcessRegistry

    public init() {
        self.ioQueue = DispatchQueue(
            label: "io.github.elijah7x.Turna.subprocess.io",
            qos: .userInitiated,
            attributes: .concurrent
        )
        self.timerQueue = DispatchQueue(
            label: "io.github.elijah7x.Turna.subprocess.timer",
            qos: .userInitiated
        )
        self.registry = ActiveProcessRegistry()
    }

    public func run(_ request: SubprocessRequest) async throws -> SubprocessResult {
        try await run(request, onOutputChunk: nil)
    }

    public func run(
        _ request: SubprocessRequest,
        onOutputChunk: (@Sendable (Data) -> Void)?
    ) async throws -> SubprocessResult {
        if Task.isCancelled {
            throw SubprocessError.cancelled
        }

        guard !request.executablePath.isEmpty else {
            throw SubprocessError.executableNotFound(request.executablePath)
        }

        if Darwin.access(request.executablePath, F_OK) != 0 {
            let err = errno
            if err == ENOENT || err == ENOTDIR {
                throw SubprocessError.executableNotFound(request.executablePath)
            }
        }

        let startNanos = DispatchTime.now().uptimeNanoseconds

        let spawned = try spawnProcess(request)
        let pid = spawned.pid
        let control = ProcessControl(
            pid: pid,
            gracePeriodSeconds: max(0.0, request.gracePeriodSeconds),
            timerQueue: timerQueue
        )

        registry.register(control, for: pid)

        let maxOutputBytes = max(0, request.maxOutputBytes)
        let outputBox = OutputCollector()
        let group = DispatchGroup()

        // 1. Write stdin concurrently (if any) and always close parent write FD.
        let stdinWriteFD = spawned.stdinWriteFD
        let stdinData = request.stdinData
        if let stdinData, !stdinData.isEmpty {
            group.enter()
            ioQueue.async {
                defer {
                    Darwin.close(stdinWriteFD)
                    group.leave()
                }
                Self.writeAll(stdinData, to: stdinWriteFD)
            }
        } else {
            Darwin.close(stdinWriteFD)
        }

        // 2. Drain stdout up to maxOutputBytes, discarding any excess to avoid pipe deadlocks.
        let stdoutReadFD = spawned.stdoutReadFD
        Self.setNonBlocking(stdoutReadFD)
        group.enter()
        ioQueue.async {
            defer {
                Darwin.close(stdoutReadFD)
                group.leave()
            }
            let (data, truncated) = Self.readAll(
                from: stdoutReadFD,
                maxBytes: maxOutputBytes,
                shouldAbort: { control.shouldAbortPipeWait() },
                onChunk: onOutputChunk
            )
            outputBox.setStdout(data, truncated: truncated)
        }

        // 3. Drain stderr up to maxOutputBytes, discarding any excess to avoid pipe deadlocks.
        let stderrReadFD = spawned.stderrReadFD
        Self.setNonBlocking(stderrReadFD)
        group.enter()
        ioQueue.async {
            defer {
                Darwin.close(stderrReadFD)
                group.leave()
            }
            let (data, truncated) = Self.readAll(
                from: stderrReadFD,
                maxBytes: maxOutputBytes,
                shouldAbort: { control.shouldAbortPipeWait() },
                onChunk: onOutputChunk
            )
            outputBox.setStderr(data, truncated: truncated)
        }

        // 4. Enforce hard timeout across process execution and pipe drainage.
        //    Defer waitpid until pipe readers finish (or abort after SIGKILL) so an early-exiting
        //    parent stays un-reaped (pinning its PID and PGID against kernel reuse) while any
        //    descendant still holds stdout/stderr open.
        control.armTimeout(seconds: request.timeoutSeconds)

        // 5. Enforce Swift Task cancellation, still waiting for pipe close + reap before throwing.
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    control.terminate(reason: .cancelled)
                }

                group.notify(queue: ioQueue) { [registry, timerQueue] in
                    if !control.tryReapNonBlocking() {
                        var rawStatus: Int32 = 0
                        while true {
                            let waited = Darwin.waitpid(pid, &rawStatus, 0)
                            if waited == pid {
                                break
                            }
                            if waited == -1 && errno == EINTR {
                                continue
                            }
                            break
                        }
                        control.markReaped(rawStatus: rawStatus)
                    }

                    timerQueue.async {
                        control.markCompleted()
                        registry.unregister(pid: pid)

                        let durationNanos = DispatchTime.now().uptimeNanoseconds &- startNanos
                        let durationSeconds = Double(durationNanos) / 1_000_000_000.0
                        let snapshot = control.snapshot()
                        let outputs = outputBox.snapshot()

                        if snapshot.wasCancelled {
                            continuation.resume(throwing: SubprocessError.cancelled)
                            return
                        }

                        let (exitCode, terminationSignal) = Self.decodeWaitStatus(snapshot.rawStatus)
                        let result = SubprocessResult(
                            exitCode: exitCode,
                            terminationSignal: terminationSignal,
                            stdout: outputs.stdout,
                            stderr: outputs.stderr,
                            stdoutTruncated: outputs.stdoutTruncated,
                            stderrTruncated: outputs.stderrTruncated,
                            timedOut: snapshot.timedOut,
                            durationSeconds: durationSeconds
                        )
                        continuation.resume(returning: result)
                    }
                }
            }
        } onCancel: {
            control.terminate(reason: .cancelled)
        }
    }

    /// Terminates all currently active child process groups (e.g. during applicationWillTerminate).
    public func terminateAllActive() {
        let activeControls = registry.allControls()
        for control in activeControls {
            control.terminate(reason: .shutdown)
        }
    }

    // MARK: - POSIX Spawn

    private struct SpawnedProcess {
        let pid: pid_t
        let stdinWriteFD: Int32
        let stdoutReadFD: Int32
        let stderrReadFD: Int32
    }

    private func spawnProcess(_ request: SubprocessRequest) throws -> SpawnedProcess {
        var stdinPipe: [Int32] = [-1, -1]
        var stdoutPipe: [Int32] = [-1, -1]
        var stderrPipe: [Int32] = [-1, -1]

        func closeIfOpen(_ fd: inout Int32) {
            if fd >= 0 {
                Darwin.close(fd)
                fd = -1
            }
        }

        func closeAllPipes() {
            closeIfOpen(&stdinPipe[0])
            closeIfOpen(&stdinPipe[1])
            closeIfOpen(&stdoutPipe[0])
            closeIfOpen(&stdoutPipe[1])
            closeIfOpen(&stderrPipe[0])
            closeIfOpen(&stderrPipe[1])
        }

        if Darwin.pipe(&stdinPipe) != 0 {
            let err = errno
            closeAllPipes()
            throw SubprocessError.spawnFailed(errno: err, message: Self.errorMessage(for: err))
        }
        if Darwin.pipe(&stdoutPipe) != 0 {
            let err = errno
            closeAllPipes()
            throw SubprocessError.spawnFailed(errno: err, message: Self.errorMessage(for: err))
        }
        if Darwin.pipe(&stderrPipe) != 0 {
            let err = errno
            closeAllPipes()
            throw SubprocessError.spawnFailed(errno: err, message: Self.errorMessage(for: err))
        }

        // Prevent leaking pipe FDs into unrelated concurrent spawns.
        for fd in [stdinPipe[0], stdinPipe[1], stdoutPipe[0], stdoutPipe[1], stderrPipe[0], stderrPipe[1]] where fd > STDERR_FILENO {
            _ = Darwin.fcntl(fd, F_SETFD, FD_CLOEXEC)
        }

        // Avoid SIGPIPE terminating the host app if the child closes stdin early.
        _ = Darwin.fcntl(stdinPipe[1], F_SETNOSIGPIPE, 1)

        var fileActions: posix_spawn_file_actions_t?
        let initActionsErr = posix_spawn_file_actions_init(&fileActions)
        if initActionsErr != 0 {
            closeAllPipes()
            throw SubprocessError.spawnFailed(errno: initActionsErr, message: Self.errorMessage(for: initActionsErr))
        }
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        let dupSpecs: [(Int32, Int32)] = [
            (stdinPipe[0], STDIN_FILENO),
            (stdoutPipe[1], STDOUT_FILENO),
            (stderrPipe[1], STDERR_FILENO),
        ]
        for (sourceFD, targetFD) in dupSpecs {
            let err = posix_spawn_file_actions_adddup2(&fileActions, sourceFD, targetFD)
            if err != 0 {
                closeAllPipes()
                throw SubprocessError.spawnFailed(errno: err, message: Self.errorMessage(for: err))
            }
        }

        for fd in [stdinPipe[0], stdinPipe[1], stdoutPipe[0], stdoutPipe[1], stderrPipe[0], stderrPipe[1]] {
            if fd != STDIN_FILENO && fd != STDOUT_FILENO && fd != STDERR_FILENO {
                let err = posix_spawn_file_actions_addclose(&fileActions, fd)
                if err != 0 {
                    closeAllPipes()
                    throw SubprocessError.spawnFailed(errno: err, message: Self.errorMessage(for: err))
                }
            }
        }

        if let cwd = request.workingDirectoryPath, !cwd.isEmpty {
            let err = posix_spawn_file_actions_addchdir_np(&fileActions, cwd)
            if err != 0 {
                closeAllPipes()
                throw SubprocessError.spawnFailed(errno: err, message: Self.errorMessage(for: err))
            }
        }

        var attr: posix_spawnattr_t?
        let initAttrErr = posix_spawnattr_init(&attr)
        if initAttrErr != 0 {
            closeAllPipes()
            throw SubprocessError.spawnFailed(errno: initAttrErr, message: Self.errorMessage(for: initAttrErr))
        }
        defer { posix_spawnattr_destroy(&attr) }

        // POSIX_SPAWN_SETPGROUP: the child leads its own process group so `kill(-pid)` targets the whole tree.
        // POSIX_SPAWN_CLOEXEC_DEFAULT: every descriptor not explicitly inherited through file actions is
        // marked close-on-exec, so FDs the parent opens concurrently (atomic-write temp files, sockets)
        // can never leak into the child regardless of their own O_CLOEXEC / FD_CLOEXEC state.
        let spawnFlags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
        let flagsErr = posix_spawnattr_setflags(&attr, Int16(spawnFlags))
        if flagsErr != 0 {
            closeAllPipes()
            throw SubprocessError.spawnFailed(errno: flagsErr, message: Self.errorMessage(for: flagsErr))
        }

        let pgroupErr = posix_spawnattr_setpgroup(&attr, 0)
        if pgroupErr != 0 {
            closeAllPipes()
            throw SubprocessError.spawnFailed(errno: pgroupErr, message: Self.errorMessage(for: pgroupErr))
        }

        let argStrings = [request.executablePath] + request.arguments
        var argv: [UnsafeMutablePointer<CChar>?] = argStrings.map { strdup($0) }
        argv.append(nil)
        defer {
            for ptr in argv {
                if let ptr { free(ptr) }
            }
        }

        let envDict = request.environment ?? ProcessInfo.processInfo.environment
        var envp: [UnsafeMutablePointer<CChar>?] = envDict.map { key, value in
            strdup("\(key)=\(value)")
        }
        envp.append(nil)
        defer {
            for ptr in envp {
                if let ptr { free(ptr) }
            }
        }

        var childPID: pid_t = 0
        let spawnErr = posix_spawn(
            &childPID,
            request.executablePath,
            &fileActions,
            &attr,
            argv,
            envp
        )

        if spawnErr != 0 {
            closeAllPipes()
            if spawnErr == ENOENT && Darwin.access(request.executablePath, F_OK) != 0 {
                throw SubprocessError.executableNotFound(request.executablePath)
            }
            throw SubprocessError.spawnFailed(errno: spawnErr, message: Self.errorMessage(for: spawnErr))
        }

        // Close child-side pipe ends immediately in parent.
        closeIfOpen(&stdinPipe[0])
        closeIfOpen(&stdoutPipe[1])
        closeIfOpen(&stderrPipe[1])

        return SpawnedProcess(
            pid: childPID,
            stdinWriteFD: stdinPipe[1],
            stdoutReadFD: stdoutPipe[0],
            stderrReadFD: stderrPipe[0]
        )
    }

    // MARK: - Pipe I/O & Status Decoding

    private static func writeAll(_ data: Data, to fd: Int32) {
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            let total = rawBuffer.count
            var offset = 0
            while offset < total {
                let written = Darwin.write(fd, baseAddress.advanced(by: offset), total - offset)
                if written > 0 {
                    offset += written
                } else if written == -1 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }

    private static func setNonBlocking(_ fd: Int32) {
        let flags = Darwin.fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
    }

    private static func readAll(
        from fd: Int32,
        maxBytes: Int,
        shouldAbort: () -> Bool,
        onChunk: (@Sendable (Data) -> Void)? = nil
    ) -> (Data, Bool) {
        var captured = Data()
        if maxBytes > 0 {
            captured.reserveCapacity(min(maxBytes, 16_384))
        }
        var truncated = false
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var sawAbortAfterKill = false

        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let baseAddress = rawBuffer.baseAddress else { return 0 }
                return Darwin.read(fd, baseAddress, rawBuffer.count)
            }

            if bytesRead > 0 {
                if let onChunk {
                    let chunk = buffer.withUnsafeBufferPointer { ptr -> Data in
                        guard let base = ptr.baseAddress else { return Data() }
                        return Data(bytes: base, count: bytesRead)
                    }
                    if !chunk.isEmpty {
                        onChunk(chunk)
                    }
                }
                if captured.count < maxBytes {
                    let remaining = maxBytes - captured.count
                    let bytesToCopy = min(bytesRead, remaining)
                    buffer.withUnsafeBufferPointer { ptr in
                        if let base = ptr.baseAddress {
                            captured.append(base, count: bytesToCopy)
                        }
                    }
                    if bytesRead > remaining {
                        truncated = true
                    }
                } else {
                    truncated = true
                }
            } else if bytesRead == 0 {
                break
            } else {
                let err = errno
                if err == EINTR {
                    continue
                }
                if err == EAGAIN || err == EWOULDBLOCK {
                    if shouldAbort() {
                        if sawAbortAfterKill {
                            break
                        }
                        sawAbortAfterKill = true
                        var finalPoll = Darwin.pollfd(
                            fd: fd,
                            events: Int16(POLLIN | POLLHUP | POLLERR),
                            revents: 0
                        )
                        _ = Darwin.poll(&finalPoll, 1, 25)
                        continue
                    }
                    var pfd = Darwin.pollfd(
                        fd: fd,
                        events: Int16(POLLIN | POLLHUP | POLLERR),
                        revents: 0
                    )
                    _ = Darwin.poll(&pfd, 1, 50)
                    continue
                }
                break
            }
        }

        return (captured, truncated)
    }

    private static func decodeWaitStatus(_ rawStatus: Int32) -> (exitCode: Int32, signal: Int32?) {
        // Darwin <sys/wait.h> bit layout:
        // _WSTATUS(x) = x & 0x7f; _WSTOPPED = 0x7f
        let wstatus = rawStatus & 0x7f
        if wstatus == 0 {
            let code = (rawStatus >> 8) & 0xff
            return (code, nil)
        }
        if wstatus != 0x7f {
            return (128 + wstatus, wstatus)
        }
        return (-1, nil)
    }

    private static func errorMessage(for code: Int32) -> String {
        if let cString = Darwin.strerror(code) {
            return String(cString: cString)
        }
        return "POSIX error \(code)"
    }
}

// MARK: - Active Process Registry & Lifecycle Control

private enum TerminationReason: Sendable {
    case timeout
    case cancelled
    case shutdown
}

private struct ProcessSnapshot: Sendable {
    let rawStatus: Int32
    let timedOut: Bool
    let wasCancelled: Bool
}

private final class ProcessControl: @unchecked Sendable {
    private let pid: pid_t
    private let gracePeriodSeconds: TimeInterval
    private let timerQueue: DispatchQueue
    private let lock = NSLock()

    private var reaped = false
    private var completed = false
    private var abortPipeWait = false
    private var rawStatus: Int32 = 0
    private var terminationStarted = false
    private var timedOut = false
    private var wasCancelled = false
    private var timeoutTimer: DispatchSourceTimer?
    private var graceTimer: DispatchSourceTimer?

    init(pid: pid_t, gracePeriodSeconds: TimeInterval, timerQueue: DispatchQueue) {
        self.pid = pid
        self.gracePeriodSeconds = gracePeriodSeconds
        self.timerQueue = timerQueue
    }

    func armTimeout(seconds: TimeInterval) {
        let clamped = seconds.isFinite ? max(0.0, min(seconds, 86_400.0)) : 86_400.0
        lock.withLock {
            guard !completed else { return }
            let timer = DispatchSource.makeTimerSource(queue: timerQueue)
            let delayNanos = Int(clamped * 1_000_000_000.0)
            timer.schedule(deadline: .now() + .nanoseconds(max(1, delayNanos)), leeway: .milliseconds(5))
            timer.setEventHandler { [weak self] in
                self?.terminate(reason: .timeout)
            }
            timeoutTimer = timer
            timer.resume()
        }
    }

    func terminate(reason: TerminationReason) {
        let clampedGrace = gracePeriodSeconds.isFinite ? max(0.0, min(gracePeriodSeconds, 86_400.0)) : 2.0
        let shouldSignal = lock.withLock { () -> Bool in
            // PID-reuse guard: once the child is reaped its PID / process group may already belong to an
            // unrelated process, so never send SIGTERM (or arm the SIGKILL escalation) again.
            guard !reaped else { return false }

            switch reason {
            case .timeout:
                timedOut = true
            case .cancelled:
                wasCancelled = true
            case .shutdown:
                break
            }

            guard !completed else { return false }

            if terminationStarted {
                return false
            }
            terminationStarted = true

            timeoutTimer?.cancel()
            timeoutTimer = nil

            let timer = DispatchSource.makeTimerSource(queue: timerQueue)
            let graceNanos = Int(clampedGrace * 1_000_000_000.0)
            timer.schedule(deadline: .now() + .nanoseconds(max(1, graceNanos)), leeway: .milliseconds(5))
            timer.setEventHandler { [weak self] in
                self?.escalateToSIGKILL()
            }
            graceTimer = timer
            timer.resume()

            return true
        }

        if shouldSignal {
            _ = Darwin.kill(-pid, SIGTERM)
        }
    }

    private func escalateToSIGKILL() {
        let shouldKill = lock.withLock { () -> Bool in
            graceTimer?.cancel()
            graceTimer = nil
            abortPipeWait = true
            // PID-reuse guard: a reaped child must never receive SIGKILL either (see terminate(reason:)).
            return !reaped && !completed
        }

        if shouldKill {
            _ = Darwin.kill(-pid, SIGKILL)
        }
    }

    func shouldAbortPipeWait() -> Bool {
        lock.withLock {
            abortPipeWait
        }
    }

    /// Atomically attempts a non-blocking reap under `lock` so `reaped` flips in the same critical
    /// section as `waitpid(..., WNOHANG)`, preventing any concurrent timer callback from signaling `-pid`
    /// after the kernel releases `pid`.
    func tryReapNonBlocking() -> Bool {
        lock.withLock {
            if reaped {
                return true
            }
            var status: Int32 = 0
            let waited = Darwin.waitpid(pid, &status, WNOHANG)
            if waited == pid {
                rawStatus = status
                reaped = true
                timeoutTimer?.cancel()
                timeoutTimer = nil
                graceTimer?.cancel()
                graceTimer = nil
                return true
            }
            return false
        }
    }

    func markReaped(rawStatus: Int32) {
        lock.withLock {
            self.rawStatus = rawStatus
            self.reaped = true
            timeoutTimer?.cancel()
            timeoutTimer = nil
            graceTimer?.cancel()
            graceTimer = nil
        }
    }

    func markCompleted() {
        lock.withLock {
            completed = true
            timeoutTimer?.cancel()
            timeoutTimer = nil
            graceTimer?.cancel()
            graceTimer = nil
        }
    }

    func snapshot() -> ProcessSnapshot {
        lock.withLock {
            ProcessSnapshot(rawStatus: rawStatus, timedOut: timedOut, wasCancelled: wasCancelled)
        }
    }
}

private final class ActiveProcessRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var active: [pid_t: ProcessControl] = [:]

    func register(_ control: ProcessControl, for pid: pid_t) {
        lock.withLock {
            active[pid] = control
        }
    }

    func unregister(pid: pid_t) {
        lock.withLock {
            _ = active.removeValue(forKey: pid)
        }
    }

    func allControls() -> [ProcessControl] {
        lock.withLock {
            Array(active.values)
        }
    }
}

private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var stdout = Data()
    private var stderr = Data()
    private var stdoutTruncated = false
    private var stderrTruncated = false

    func setStdout(_ data: Data, truncated: Bool) {
        lock.withLock {
            stdout = data
            stdoutTruncated = truncated
        }
    }

    func setStderr(_ data: Data, truncated: Bool) {
        lock.withLock {
            stderr = data
            stderrTruncated = truncated
        }
    }

    func snapshot() -> (stdout: Data, stderr: Data, stdoutTruncated: Bool, stderrTruncated: Bool) {
        lock.withLock {
            (stdout, stderr, stdoutTruncated, stderrTruncated)
        }
    }
}
