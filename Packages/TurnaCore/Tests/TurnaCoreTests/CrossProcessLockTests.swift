import Darwin
import Foundation
import Testing
import TurnaCore

private final class EventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [LockEvent] = []

    func record(_ event: LockEvent) {
        lock.lock()
        storage.append(event)
        lock.unlock()
    }

    var events: [LockEvent] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private struct SampleOperationError: Error, Equatable {}

@Suite("CrossProcessLock and ProviderLockHierarchy")
struct CrossProcessLockTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("turna-lock-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func readOwnerMetadata(in lockDirectory: URL) throws -> LockOwnerMetadata {
        let sidecarURL = CrossProcessLockManager.sidecarOwnerFileURL(for: lockDirectory)
        if let data = try? Data(contentsOf: sidecarURL) {
            return try JSONDecoder().decode(LockOwnerMetadata.self, from: data)
        }
        let legacyOwnerURL = lockDirectory.appendingPathComponent("owner.json")
        let data = try Data(contentsOf: legacyOwnerURL)
        return try JSONDecoder().decode(LockOwnerMetadata.self, from: data)
    }

    private func openFDCount(matchingInodeAtPath path: String) -> Int {
        var targetStat = Darwin.stat()
        guard Darwin.lstat(path, &targetStat) == 0 else {
            return 0
        }

        var count = 0
        for fd in Int32(0)..<Int32(4096) {
            var fdStat = Darwin.stat()
            if Darwin.fstat(fd, &fdStat) == 0,
               fdStat.st_dev == targetStat.st_dev,
               fdStat.st_ino == targetStat.st_ino
            {
                count += 1
            }
        }
        return count
    }

    @Test("Directory lock contention times out while held by a live holder")
    func directoryLockContentionTimesOut() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let baseTime = Date(timeIntervalSince1970: 1_800_000_000)
        let lockURL = tempDir.appendingPathComponent("locks/shared.lock")

        let holderManager = CrossProcessLockManager(
            clock: { baseTime },
            pidIsAlive: { _ in true },
            currentPID: { 42_001 }
        )
        let contenderManager = CrossProcessLockManager(
            clock: { baseTime.addingTimeInterval(5) },
            pidIsAlive: { _ in true },
            currentPID: { 42_002 }
        )

        let holderSpec = LockSpec(
            url: lockURL,
            mechanism: .directory,
            staleTimeoutSeconds: 60,
            waitTimeoutSeconds: 1,
            retryBaseNanoseconds: 5_000_000
        )
        let contenderSpec = LockSpec(
            url: lockURL,
            mechanism: .directory,
            staleTimeoutSeconds: 60,
            waitTimeoutSeconds: 0.10,
            retryBaseNanoseconds: 5_000_000
        )

        let held = try await holderManager.acquire(holderSpec)
        defer { held.release() }

        // Turna keeps the lock directory empty for proper-lockfile & claude-swap rmdir() compatibility.
        let lockDirEntries = try FileManager.default.contentsOfDirectory(atPath: lockURL.path)
        #expect(lockDirEntries.isEmpty)

        let owner = try readOwnerMetadata(in: lockURL)
        #expect(owner.pid == 42_001)
        #expect(owner.deviceID != nil)
        #expect(owner.inode != nil)
        #expect(abs(owner.createdAtUnix - baseTime.timeIntervalSince1970) < 1e-3)

        do {
            _ = try await contenderManager.acquire(contenderSpec)
            Issue.record("Expected contention acquire to time out")
        } catch let error as CrossProcessLockError {
            if case let .timedOut(path, waitedSeconds) = error {
                #expect(path == lockURL.standardizedFileURL.path)
                #expect(waitedSeconds >= 0.08)
            } else {
                Issue.record("Expected .timedOut, got \(error)")
            }
        }
    }

    @Test("Directory lock allows immediate re-acquire after release and release is idempotent")
    func immediateReacquireAfterRelease() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let lockURL = tempDir.appendingPathComponent("reacquire.lock")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let t1 = t0.addingTimeInterval(1)

        let firstManager = CrossProcessLockManager(
            clock: { t0 },
            pidIsAlive: { _ in true },
            currentPID: { 10_001 }
        )
        let secondManager = CrossProcessLockManager(
            clock: { t1 },
            pidIsAlive: { _ in true },
            currentPID: { 10_002 }
        )

        let spec = LockSpec(
            url: lockURL,
            mechanism: .directory,
            staleTimeoutSeconds: 60,
            waitTimeoutSeconds: 0.0,
            retryBaseNanoseconds: 5_000_000
        )

        let firstLock = try await firstManager.acquire(spec)
        #expect(!firstLock.isReleased)
        #expect(FileManager.default.fileExists(atPath: lockURL.path))

        firstLock.release()
        #expect(firstLock.isReleased)
        #expect(!FileManager.default.fileExists(atPath: lockURL.path))

        let secondLock = try await secondManager.acquire(spec)
        defer { secondLock.release() }

        // Idempotent second release on firstLock must not affect secondLock.
        firstLock.release()
        #expect(FileManager.default.fileExists(atPath: lockURL.path))
        let owner = try readOwnerMetadata(in: lockURL)
        #expect(owner.pid == 10_002)
    }

    @Test("Stale directory lock is taken over when age > staleTimeout and owner PID is dead")
    func staleLockTakeoverWhenExpiredAndDeadPID() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let lockURL = tempDir.appendingPathComponent("stale.lock")
        let createdAt = Date(timeIntervalSince1970: 1_800_000_000)
        let now = createdAt.addingTimeInterval(61)

        let spec = LockSpec(
            url: lockURL,
            mechanism: .directory,
            staleTimeoutSeconds: 60,
            waitTimeoutSeconds: 0.25,
            retryBaseNanoseconds: 5_000_000
        )

        // Create lock on disk and simulate a crashed process leaving the directory behind.
        try FileManager.default.createDirectory(at: lockURL, withIntermediateDirectories: true)
        let staleMetadata = LockOwnerMetadata(pid: 77_001, createdAtUnix: createdAt.timeIntervalSince1970)
        let staleData = try JSONEncoder().encode(staleMetadata)
        try staleData.write(to: lockURL.appendingPathComponent("owner.json"))

        let newHolder = CrossProcessLockManager(
            clock: { now },
            pidIsAlive: { pid in pid == 77_002 },
            currentPID: { 77_002 }
        )

        let acquired = try await newHolder.acquire(spec)
        defer { acquired.release() }

        let newOwner = try readOwnerMetadata(in: lockURL)
        #expect(newOwner.pid == 77_002)
        #expect(abs(newOwner.createdAtUnix - now.timeIntervalSince1970) < 1e-3)

        // Verify renamed stale directory was cleaned up by rename winner.
        let siblings = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        #expect(siblings == ["stale.lock"])
    }

    @Test("Refuses to steal directory lock when owner PID is alive even past staleTimeout")
    func refusesTakeoverWhenPIDIsAlivePastStaleTimeout() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let lockURL = tempDir.appendingPathComponent("alive-past-stale.lock")
        let createdAt = Date(timeIntervalSince1970: 1_800_000_000)
        let now = createdAt.addingTimeInterval(300) // way past 60s stale timeout

        try FileManager.default.createDirectory(at: lockURL, withIntermediateDirectories: true)
        let original = LockOwnerMetadata(pid: 88_001, createdAtUnix: createdAt.timeIntervalSince1970)
        try JSONEncoder().encode(original).write(to: lockURL.appendingPathComponent("owner.json"))

        let contender = CrossProcessLockManager(
            clock: { now },
            pidIsAlive: { pid in pid == 88_001 }, // still alive!
            currentPID: { 88_002 }
        )

        let spec = LockSpec(
            url: lockURL,
            mechanism: .directory,
            staleTimeoutSeconds: 60,
            waitTimeoutSeconds: 0.10,
            retryBaseNanoseconds: 5_000_000
        )

        do {
            _ = try await contender.acquire(spec)
            Issue.record("Must not steal lock owned by an alive PID")
        } catch let error as CrossProcessLockError {
            if case let .timedOut(path, _) = error {
                #expect(path == lockURL.standardizedFileURL.path)
            } else {
                Issue.record("Expected .timedOut, got \(error)")
            }
        }

        let preserved = try readOwnerMetadata(in: lockURL)
        #expect(preserved.pid == 88_001)
    }

    @Test("Refuses to steal directory lock before staleTimeout even if owner PID is dead")
    func refusesTakeoverBeforeStaleTimeoutEvenWhenPIDDead() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let lockURL = tempDir.appendingPathComponent("fresh-dead-pid.lock")
        let createdAt = Date(timeIntervalSince1970: 1_800_000_000)
        let now = createdAt.addingTimeInterval(59) // strictly below 60s stale timeout

        try FileManager.default.createDirectory(at: lockURL, withIntermediateDirectories: true)
        let original = LockOwnerMetadata(pid: 99_001, createdAtUnix: createdAt.timeIntervalSince1970)
        try JSONEncoder().encode(original).write(to: lockURL.appendingPathComponent("owner.json"))

        let contender = CrossProcessLockManager(
            clock: { now },
            pidIsAlive: { _ in false }, // PID is dead, but age <= staleTimeout
            currentPID: { 99_002 }
        )

        let spec = LockSpec(
            url: lockURL,
            mechanism: .directory,
            staleTimeoutSeconds: 60,
            waitTimeoutSeconds: 0.10,
            retryBaseNanoseconds: 5_000_000
        )

        do {
            _ = try await contender.acquire(spec)
            Issue.record("Must not steal lock before staleTimeout expires")
        } catch let error as CrossProcessLockError {
            if case let .timedOut(path, _) = error {
                #expect(path == lockURL.standardizedFileURL.path)
            } else {
                Issue.record("Expected .timedOut, got \(error)")
            }
        }

        let preserved = try readOwnerMetadata(in: lockURL)
        #expect(preserved.pid == 99_001)
    }

    @Test("Treats corrupt or missing owner metadata as stale only after staleTimeout")
    func corruptOwnerMetadataStaleBehavior() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let lockURL = tempDir.appendingPathComponent("corrupt.lock")
        try FileManager.default.createDirectory(at: lockURL, withIntermediateDirectories: true)
        try Data("not-valid-json".utf8).write(to: lockURL.appendingPathComponent("owner.json"))

        // Before staleTimeout (using current wall clock ~ directory mtime): must refuse takeover.
        let freshManager = CrossProcessLockManager(
            clock: { Date() },
            pidIsAlive: { _ in false },
            currentPID: { 55_001 }
        )
        let spec = LockSpec(
            url: lockURL,
            mechanism: .directory,
            staleTimeoutSeconds: 60,
            waitTimeoutSeconds: 0.08,
            retryBaseNanoseconds: 5_000_000
        )

        do {
            _ = try await freshManager.acquire(spec)
            Issue.record("Must not steal corrupt lock before staleTimeout")
        } catch let error as CrossProcessLockError {
            if case .timedOut = error {
                // expected
            } else {
                Issue.record("Expected .timedOut, got \(error)")
            }
        }

        // After staleTimeout: directory mtime age > 60s -> takeover allowed.
        let futureClock = Date().addingTimeInterval(120)
        let staleManager = CrossProcessLockManager(
            clock: { futureClock },
            pidIsAlive: { _ in true },
            currentPID: { 55_002 }
        )
        let acquired = try await staleManager.acquire(spec)
        defer { acquired.release() }

        let owner = try readOwnerMetadata(in: lockURL)
        #expect(owner.pid == 55_002)
    }

    @Test("Claude 3-lock hierarchy acquires strictly 1->2->3 and releases strictly 3->2->1")
    func claudeThreeLockForwardAcquireAndReverseReleaseOrder() async throws {
        let homeDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: homeDir) }

        let specs = ProviderLockHierarchy.claudeSwitchLocks(homeDirectory: homeDir)
        #expect(specs.count == 3)
        #expect(specs[0].url.path == homeDir.appendingPathComponent(".claude/.oauth_refresh.lock").path)
        #expect(specs[0].staleTimeoutSeconds == 60)
        #expect(specs[0].mechanism == .directory)

        #expect(specs[1].url.path == homeDir.appendingPathComponent(".claude.lock").path)
        #expect(specs[1].staleTimeoutSeconds == 60)
        #expect(specs[1].mechanism == .directory)

        #expect(specs[2].url.path == homeDir.appendingPathComponent(".claude.json.lock").path)
        #expect(specs[2].staleTimeoutSeconds == 10)
        #expect(specs[2].mechanism == .directory)

        let recorder = EventRecorder()
        let manager = CrossProcessLockManager(
            clock: { Date(timeIntervalSince1970: 1_800_000_000) },
            pidIsAlive: { _ in true },
            currentPID: { 61_001 },
            onEvent: { recorder.record($0) }
        )

        let result = try await manager.withOrderedLocks(specs) {
            for spec in specs {
                #expect(FileManager.default.fileExists(atPath: spec.url.path))
            }
            return "switched"
        }
        #expect(result == "switched")

        for spec in specs {
            #expect(!FileManager.default.fileExists(atPath: spec.url.path))
        }

        let expectedEvents: [LockEvent] = [
            LockEvent(url: specs[0].url, mechanism: .directory, kind: .acquired),
            LockEvent(url: specs[1].url, mechanism: .directory, kind: .acquired),
            LockEvent(url: specs[2].url, mechanism: .directory, kind: .acquired),
            LockEvent(url: specs[2].url, mechanism: .directory, kind: .released),
            LockEvent(url: specs[1].url, mechanism: .directory, kind: .released),
            LockEvent(url: specs[0].url, mechanism: .directory, kind: .released),
        ]
        #expect(recorder.events == expectedEvents)

        // Also verify reverse release when operation throws.
        let throwRecorder = EventRecorder()
        let throwManager = CrossProcessLockManager(
            clock: { Date(timeIntervalSince1970: 1_800_000_000) },
            pidIsAlive: { _ in true },
            currentPID: { 61_002 },
            onEvent: { throwRecorder.record($0) }
        )

        do {
            _ = try await throwManager.withOrderedLocks(specs) { () async throws -> Int in
                throw SampleOperationError()
            }
            Issue.record("Expected SampleOperationError")
        } catch is SampleOperationError {
            // expected
        }

        #expect(throwRecorder.events == expectedEvents)
        for spec in specs {
            #expect(!FileManager.default.fileExists(atPath: spec.url.path))
        }
    }

    @Test("Claude 3-lock acquisition rolls back previously held locks in reverse order when lock #2 or #3 times out")
    func claudeThreeLockRollbackOnTimeout() async throws {
        let homeDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: homeDir) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let baseSpecs = ProviderLockHierarchy.claudeSwitchLocks(homeDirectory: homeDir)
        let fastSpecs = baseSpecs.map {
            LockSpec(
                url: $0.url,
                mechanism: $0.mechanism,
                staleTimeoutSeconds: $0.staleTimeoutSeconds,
                waitTimeoutSeconds: 0.10,
                retryBaseNanoseconds: 5_000_000
            )
        }

        // Case 1: Lock #2 (.claude.lock) is already held by another live process.
        let externalHolder = CrossProcessLockManager(
            clock: { now },
            pidIsAlive: { _ in true },
            currentPID: { 71_001 }
        )
        let heldLock2 = try await externalHolder.acquire(fastSpecs[1])

        let recorder1 = EventRecorder()
        let contender1 = CrossProcessLockManager(
            clock: { now },
            pidIsAlive: { _ in true },
            currentPID: { 71_002 },
            onEvent: { recorder1.record($0) }
        )

        do {
            _ = try await contender1.acquireOrdered(fastSpecs)
            Issue.record("Expected timeout on lock #2")
        } catch let error as CrossProcessLockError {
            if case let .timedOut(path, _) = error {
                #expect(path == fastSpecs[1].url.standardizedFileURL.path)
            } else {
                Issue.record("Expected .timedOut on lock #2, got \(error)")
            }
        }

        // Lock #1 must have been acquired and then released during rollback; lock #3 never touched.
        #expect(recorder1.events == [
            LockEvent(url: fastSpecs[0].url, mechanism: .directory, kind: .acquired),
            LockEvent(url: fastSpecs[0].url, mechanism: .directory, kind: .released),
        ])
        #expect(!FileManager.default.fileExists(atPath: fastSpecs[0].url.path))
        #expect(FileManager.default.fileExists(atPath: fastSpecs[1].url.path))
        #expect(!FileManager.default.fileExists(atPath: fastSpecs[2].url.path))
        #expect(try readOwnerMetadata(in: fastSpecs[1].url).pid == 71_001)

        heldLock2.release()

        // Case 2: Lock #3 (.claude.json.lock) is held -> lock #2 then lock #1 rolled back in reverse order.
        let heldLock3 = try await externalHolder.acquire(fastSpecs[2])
        defer { heldLock3.release() }

        let recorder2 = EventRecorder()
        let contender2 = CrossProcessLockManager(
            clock: { now },
            pidIsAlive: { _ in true },
            currentPID: { 71_003 },
            onEvent: { recorder2.record($0) }
        )

        do {
            _ = try await contender2.acquireOrdered(fastSpecs)
            Issue.record("Expected timeout on lock #3")
        } catch let error as CrossProcessLockError {
            if case let .timedOut(path, _) = error {
                #expect(path == fastSpecs[2].url.standardizedFileURL.path)
            } else {
                Issue.record("Expected .timedOut on lock #3, got \(error)")
            }
        }

        #expect(recorder2.events == [
            LockEvent(url: fastSpecs[0].url, mechanism: .directory, kind: .acquired),
            LockEvent(url: fastSpecs[1].url, mechanism: .directory, kind: .acquired),
            LockEvent(url: fastSpecs[1].url, mechanism: .directory, kind: .released),
            LockEvent(url: fastSpecs[0].url, mechanism: .directory, kind: .released),
        ])
        #expect(!FileManager.default.fileExists(atPath: fastSpecs[0].url.path))
        #expect(!FileManager.default.fileExists(atPath: fastSpecs[1].url.path))
        #expect(FileManager.default.fileExists(atPath: fastSpecs[2].url.path))
    }

    @Test("ProviderLockHierarchy builds expected lock specs for Claude refresh, Codex, and Antigravity")
    func providerLockHierarchyHelpers() throws {
        let homeDir = URL(fileURLWithPath: "/tmp/turna-home")
        let locksDir = URL(fileURLWithPath: "/tmp/turna-locks")

        let claudeRefresh = ProviderLockHierarchy.claudeRefreshLocks(homeDirectory: homeDir)
        #expect(claudeRefresh.count == 2)
        #expect(claudeRefresh[0].url.path == "/tmp/turna-home/.claude/.oauth_refresh.lock")
        #expect(claudeRefresh[0].mechanism == .directory)
        #expect(claudeRefresh[0].staleTimeoutSeconds == 60)
        #expect(claudeRefresh[1].url.path == "/tmp/turna-home/.claude.lock")
        #expect(claudeRefresh[1].mechanism == .directory)
        #expect(claudeRefresh[1].staleTimeoutSeconds == 60)

        let codex = ProviderLockHierarchy.codexSwitchLocks(locksDirectory: locksDir)
        #expect(codex.count == 1)
        #expect(codex[0].url.path == "/tmp/turna-locks/codex-switch.lock")
        #expect(codex[0].mechanism == .directory)
        #expect(codex[0].staleTimeoutSeconds == 60)

        let antigravity = ProviderLockHierarchy.antigravitySwitchLocks(locksDirectory: locksDir)
        #expect(antigravity.count == 1)
        #expect(antigravity[0].url.path == "/tmp/turna-locks/antigravity-switch.lock")
        #expect(antigravity[0].mechanism == .directory)
        #expect(antigravity[0].staleTimeoutSeconds == 60)
    }

    @Test("POSIX flock mode acquires, blocks contenders, releases cleanly, and leaks zero FDs")
    func flockAcquireReleaseWithZeroLeakedFDs() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let lockURL = tempDir.appendingPathComponent("flock/test.lock")
        let lockPath = lockURL.standardizedFileURL.path
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let manager = CrossProcessLockManager(
            clock: { now },
            pidIsAlive: { _ in true },
            currentPID: { 81_001 }
        )

        let spec = LockSpec(
            url: lockURL,
            mechanism: .flock,
            staleTimeoutSeconds: 60,
            waitTimeoutSeconds: 0.08,
            retryBaseNanoseconds: 5_000_000
        )

        // Acquire exclusive flock and verify exactly 1 FD is open for this file.
        let held = try await manager.acquire(spec)
        #expect(openFDCount(matchingInodeAtPath: lockPath) == 1)

        // Verify metadata written to the flock file.
        let rawData = try Data(contentsOf: lockURL)
        let metadata = try JSONDecoder().decode(LockOwnerMetadata.self, from: rawData)
        #expect(metadata.pid == 81_001)
        #expect(abs(metadata.createdAtUnix - now.timeIntervalSince1970) < 1e-3)

        // Contending acquire must time out AND not leak any FD.
        do {
            _ = try await manager.acquire(spec)
            Issue.record("Expected flock contention timeout")
        } catch let error as CrossProcessLockError {
            if case let .timedOut(path, _) = error {
                #expect(path == lockPath)
            } else {
                Issue.record("Expected .timedOut, got \(error)")
            }
        }
        #expect(openFDCount(matchingInodeAtPath: lockPath) == 1)

        // Release and verify 0 FDs remain open; double release is idempotent.
        held.release()
        held.release()
        #expect(openFDCount(matchingInodeAtPath: lockPath) == 0)

        // Repeated acquire/release + contention cycles must end with 0 leaked FDs.
        for cycle in 0..<25 {
            let cycleLock = try await manager.acquire(spec)
            #expect(openFDCount(matchingInodeAtPath: lockPath) == 1)
            if cycle % 5 == 0 {
                let quickContend = LockSpec(
                    url: lockURL,
                    mechanism: .flock,
                    staleTimeoutSeconds: 60,
                    waitTimeoutSeconds: 0.02,
                    retryBaseNanoseconds: 5_000_000
                )
                do {
                    _ = try await manager.acquire(quickContend)
                    Issue.record("Expected timeout during cycle \(cycle)")
                } catch is CrossProcessLockError {
                    // expected
                }
                #expect(openFDCount(matchingInodeAtPath: lockPath) == 1)
            }
            cycleLock.release()
            #expect(openFDCount(matchingInodeAtPath: lockPath) == 0)
        }
    }
}
