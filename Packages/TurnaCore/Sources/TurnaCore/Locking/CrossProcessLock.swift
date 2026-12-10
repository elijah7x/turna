import CryptoKit
import Darwin
import Dispatch
import Foundation

private func posixFlock(_ fd: Int32, _ operation: Int32) -> Int32 {
    flock(fd, operation)
}

public enum LockMechanism: Sendable, Equatable, Hashable {
    case directory
    case flock
}

public struct LockSpec: Sendable, Equatable, Hashable {
    public let url: URL
    public let mechanism: LockMechanism
    public let staleTimeoutSeconds: TimeInterval
    public let waitTimeoutSeconds: TimeInterval
    public let retryBaseNanoseconds: UInt64

    public init(
        url: URL,
        mechanism: LockMechanism = .directory,
        staleTimeoutSeconds: TimeInterval = 60,
        waitTimeoutSeconds: TimeInterval = 15,
        retryBaseNanoseconds: UInt64 = 15_000_000
    ) {
        self.url = url
        self.mechanism = mechanism
        self.staleTimeoutSeconds = staleTimeoutSeconds
        self.waitTimeoutSeconds = waitTimeoutSeconds
        self.retryBaseNanoseconds = retryBaseNanoseconds
    }
}

public enum CrossProcessLockError: Error, Sendable, Equatable, LocalizedError {
    case timedOut(path: String, waitedSeconds: TimeInterval)
    case ioFailure(path: String, errnoCode: Int32, message: String)
    case invalidLockState(String)

    public var errorDescription: String? {
        switch self {
        case let .timedOut(path, waitedSeconds):
            let formatted = String(format: "%.3f", waitedSeconds)
            return "Timed out waiting for lock at \(path) after \(formatted)s."
        case let .ioFailure(path, errnoCode, message):
            return "Lock I/O failure at \(path) (errno \(errnoCode)): \(message)"
        case let .invalidLockState(message):
            return "Invalid lock state: \(message)"
        }
    }
}

public struct LockOwnerMetadata: Codable, Sendable, Equatable {
    public let pid: Int32
    public let createdAtUnix: Double
    public let deviceID: Int64?
    public let inode: UInt64?

    public init(
        pid: Int32,
        createdAtUnix: Double,
        deviceID: Int64? = nil,
        inode: UInt64? = nil
    ) {
        self.pid = pid
        self.createdAtUnix = createdAtUnix
        self.deviceID = deviceID
        self.inode = inode
    }
}

public enum LockEventKind: Sendable, Equatable {
    case acquired
    case released
}

public struct LockEvent: Sendable, Equatable {
    public let url: URL
    public let mechanism: LockMechanism
    public let kind: LockEventKind

    public init(url: URL, mechanism: LockMechanism, kind: LockEventKind) {
        self.url = url
        self.mechanism = mechanism
        self.kind = kind
    }
}

private final class SynchronizedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ initialValue: Value) {
        self.value = initialValue
    }

    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}

private final class DirectoryLockHeartbeat: @unchecked Sendable {
    private static let sharedQueue = DispatchQueue(
        label: "io.github.elijah7x.Turna.lock.heartbeat",
        qos: .utility
    )
    private static let intervalMilliseconds = 2_500

    private let lock = NSLock()
    private var timer: DispatchSourceTimer?

    init(lockPath: String, deviceID: Int64?, inode: UInt64?) {
        let source = DispatchSource.makeTimerSource(flags: [], queue: Self.sharedQueue)
        source.schedule(
            deadline: .now() + .milliseconds(Self.intervalMilliseconds),
            repeating: .milliseconds(Self.intervalMilliseconds),
            leeway: .milliseconds(250)
        )
        source.setEventHandler {
            var st = Darwin.stat()
            guard Darwin.lstat(lockPath, &st) == 0 else {
                return
            }
            if let deviceID, Int64(st.st_dev) != deviceID {
                return
            }
            if let inode, UInt64(st.st_ino) != inode {
                return
            }
            _ = Darwin.utimes(lockPath, nil)
        }
        self.timer = source
        source.resume()
    }

    func cancel() {
        let active: DispatchSourceTimer? = lock.withLock {
            let current = timer
            timer = nil
            return current
        }
        active?.setEventHandler(handler: nil)
        active?.cancel()
    }

    deinit {
        cancel()
    }
}

public final class HeldLock: Sendable {
    private enum Storage: Sendable {
        case directory(
            lockPath: String,
            sidecarOwnerPath: String,
            ownerPID: Int32,
            createdAtUnix: Double,
            deviceID: Int64?,
            inode: UInt64?,
            heartbeat: DirectoryLockHeartbeat
        )
        case flock(fileDescriptor: Int32)
        case released
    }

    public let spec: LockSpec
    public let acquiredAt: Date
    public let ownerPID: pid_t

    private let onEvent: (@Sendable (LockEvent) -> Void)?
    private let state: SynchronizedBox<Storage>

    fileprivate static func directory(
        spec: LockSpec,
        lockPath: String,
        sidecarOwnerPath: String,
        acquiredAt: Date,
        ownerPID: pid_t,
        deviceID: Int64?,
        inode: UInt64?,
        onEvent: (@Sendable (LockEvent) -> Void)?
    ) -> HeldLock {
        let heartbeat = DirectoryLockHeartbeat(
            lockPath: lockPath,
            deviceID: deviceID,
            inode: inode
        )
        return HeldLock(
            spec: spec,
            acquiredAt: acquiredAt,
            ownerPID: ownerPID,
            onEvent: onEvent,
            storage: .directory(
                lockPath: lockPath,
                sidecarOwnerPath: sidecarOwnerPath,
                ownerPID: ownerPID,
                createdAtUnix: acquiredAt.timeIntervalSince1970,
                deviceID: deviceID,
                inode: inode,
                heartbeat: heartbeat
            )
        )
    }

    fileprivate static func flock(
        spec: LockSpec,
        fileDescriptor: Int32,
        acquiredAt: Date,
        ownerPID: pid_t,
        onEvent: (@Sendable (LockEvent) -> Void)?
    ) -> HeldLock {
        HeldLock(
            spec: spec,
            acquiredAt: acquiredAt,
            ownerPID: ownerPID,
            onEvent: onEvent,
            storage: .flock(fileDescriptor: fileDescriptor)
        )
    }

    private init(
        spec: LockSpec,
        acquiredAt: Date,
        ownerPID: pid_t,
        onEvent: (@Sendable (LockEvent) -> Void)?,
        storage: Storage
    ) {
        self.spec = spec
        self.acquiredAt = acquiredAt
        self.ownerPID = ownerPID
        self.onEvent = onEvent
        self.state = SynchronizedBox(storage)
    }

    public var isReleased: Bool {
        state.withLock { storage in
            if case .released = storage {
                return true
            }
            return false
        }
    }

    /// Releases the held lock. Safe to call multiple times; subsequent calls are no-ops.
    public func release() {
        let previous: Storage = state.withLock { storage in
            let current = storage
            storage = .released
            return current
        }

        switch previous {
        case .released:
            return

        case let .directory(lockPath, sidecarOwnerPath, expectedPID, expectedCreatedAtUnix, expectedDeviceID, expectedInode, heartbeat):
            heartbeat.cancel()
            Self.releaseDirectoryLock(
                at: lockPath,
                sidecarOwnerPath: sidecarOwnerPath,
                expectedPID: expectedPID,
                expectedCreatedAtUnix: expectedCreatedAtUnix,
                expectedDeviceID: expectedDeviceID,
                expectedInode: expectedInode
            )
            onEvent?(LockEvent(url: spec.url, mechanism: .directory, kind: .released))

        case let .flock(fd):
            if fd >= 0 {
                _ = posixFlock(fd, LOCK_UN)
                _ = Darwin.close(fd)
            }
            onEvent?(LockEvent(url: spec.url, mechanism: .flock, kind: .released))
        }
    }

    deinit {
        release()
    }

    private static func releaseDirectoryLock(
        at lockPath: String,
        sidecarOwnerPath: String,
        expectedPID: Int32,
        expectedCreatedAtUnix: Double,
        expectedDeviceID: Int64?,
        expectedInode: UInt64?
    ) {
        // Guard against removing a lock directory that another process legitimately took over.
        var st = Darwin.stat()
        if Darwin.lstat(lockPath, &st) == 0 {
            if let expectedDeviceID, Int64(st.st_dev) != expectedDeviceID {
                return
            }
            if let expectedInode, UInt64(st.st_ino) != expectedInode {
                return
            }
        }

        if let data = try? Data(contentsOf: URL(fileURLWithPath: sidecarOwnerPath)),
           let existing = try? JSONDecoder().decode(LockOwnerMetadata.self, from: data)
        {
            let matchesPID = existing.pid == expectedPID
            let matchesTimestamp = abs(existing.createdAtUnix - expectedCreatedAtUnix) < 1e-3
            let matchesDevice = existing.deviceID == nil || expectedDeviceID == nil || existing.deviceID == expectedDeviceID
            let matchesInode = existing.inode == nil || expectedInode == nil || existing.inode == expectedInode
            if matchesPID && matchesTimestamp && matchesDevice && matchesInode {
                _ = Darwin.unlink(sidecarOwnerPath)
            } else {
                return
            }
        }

        if Darwin.rmdir(lockPath) != 0 {
            let err = errno
            if err == ENOTEMPTY {
                try? FileManager.default.removeItem(atPath: lockPath)
            }
        }
    }
}

public final class HeldLockSet: Sendable {
    public let locks: [HeldLock]
    private let released = SynchronizedBox(false)

    public init(locks: [HeldLock]) {
        self.locks = locks
    }

    public var isReleased: Bool {
        released.withLock { $0 }
    }

    /// Releases all locks in strict reverse acquisition order. Idempotent.
    public func releaseAll() {
        let shouldRelease = released.withLock { alreadyReleased -> Bool in
            if alreadyReleased {
                return false
            }
            alreadyReleased = true
            return true
        }
        guard shouldRelease else { return }

        for lock in locks.reversed() {
            lock.release()
        }
    }

    /// Alias for `releaseAll()`.
    public func release() {
        releaseAll()
    }

    deinit {
        releaseAll()
    }
}

public struct CrossProcessLockManager: Sendable {
    public let clock: @Sendable () -> Date
    public let pidIsAlive: @Sendable (pid_t) -> Bool
    public let currentPID: @Sendable () -> pid_t
    private let onEvent: (@Sendable (LockEvent) -> Void)?

    public init(
        clock: @escaping @Sendable () -> Date = { Date() },
        pidIsAlive: @escaping @Sendable (pid_t) -> Bool = CrossProcessLockManager.defaultPIDIsAlive,
        currentPID: @escaping @Sendable () -> pid_t = { Darwin.getpid() },
        onEvent: (@Sendable (LockEvent) -> Void)? = nil
    ) {
        self.clock = clock
        self.pidIsAlive = pidIsAlive
        self.currentPID = currentPID
        self.onEvent = onEvent
    }

    /// Checks whether a process is alive via POSIX `kill(pid, 0)`.
    /// Alive when `ret == 0 || errno == EPERM`; dead when `ret == -1 && errno == ESRCH`.
    public static func defaultPIDIsAlive(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        let ret = Darwin.kill(pid, 0)
        if ret == 0 {
            return true
        }
        let err = errno
        if err == EPERM {
            return true
        }
        if err == ESRCH {
            return false
        }
        return true
    }

    public func acquire(_ spec: LockSpec) async throws -> HeldLock {
        let lockPath = try Self.validatedLockPath(for: spec.url)
        switch spec.mechanism {
        case .directory:
            return try await acquireDirectoryLock(spec, lockPath: lockPath)
        case .flock:
            return try await acquireFlock(spec, lockPath: lockPath)
        }
    }

    public func withLock<T>(
        _ spec: LockSpec,
        operation: () async throws -> T
    ) async throws -> T {
        let held = try await acquire(spec)
        defer {
            held.release()
        }
        return try await operation()
    }

    /// Acquires locks strictly in array order `0..<specs.count`.
    /// If acquisition fails at index `k`, already-held locks `(k - 1)...0` are released in strict reverse order.
    public func acquireOrdered(_ specs: [LockSpec]) async throws -> HeldLockSet {
        var seenPaths = Set<String>()
        seenPaths.reserveCapacity(specs.count)
        for spec in specs {
            let normalizedPath = try Self.validatedLockPath(for: spec.url)
            if !seenPaths.insert(normalizedPath).inserted {
                throw CrossProcessLockError.invalidLockState(
                    "Duplicate lock path in ordered acquisition: \(normalizedPath)"
                )
            }
        }

        var acquired: [HeldLock] = []
        acquired.reserveCapacity(specs.count)

        do {
            for spec in specs {
                let lock = try await acquire(spec)
                acquired.append(lock)
            }
            return HeldLockSet(locks: acquired)
        } catch {
            for lock in acquired.reversed() {
                lock.release()
            }
            throw error
        }
    }

    /// Acquires locks strictly in order `0..<specs.count`, executes `operation`, and ALWAYS releases in strict reverse order.
    public func withOrderedLocks<T>(
        _ specs: [LockSpec],
        operation: () async throws -> T
    ) async throws -> T {
        let held = try await acquireOrdered(specs)
        defer {
            held.releaseAll()
        }
        return try await operation()
    }

    // MARK: - Directory Lock (.directory)

    private enum StaleCheckOutcome {
        case notStale
        case stale(deviceID: dev_t, inode: ino_t)
        case disappeared
    }

    private func acquireDirectoryLock(_ spec: LockSpec, lockPath: String) async throws -> HeldLock {
        try Self.ensureParentDirectory(for: spec.url)

        let monotonicStart = ContinuousClock.now
        var attempt = 0

        while true {
            try Task.checkCancellation()

            if Darwin.mkdir(lockPath, mode_t(0o700)) == 0 {
                let acquiredAt = clock()
                let pid = currentPID()
                var st = Darwin.stat()
                let deviceID: Int64?
                let inode: UInt64?
                if Darwin.lstat(lockPath, &st) == 0 {
                    deviceID = Int64(st.st_dev)
                    inode = UInt64(st.st_ino)
                } else {
                    deviceID = nil
                    inode = nil
                }

                let sidecarOwnerPath = Self.sidecarOwnerFilePath(for: lockPath)
                do {
                    try Self.writeDirectoryOwnerMetadata(
                        sidecarOwnerPath: sidecarOwnerPath,
                        pid: pid,
                        createdAt: acquiredAt,
                        deviceID: deviceID,
                        inode: inode
                    )
                } catch {
                    _ = Darwin.rmdir(lockPath)
                    throw error
                }

                let held = HeldLock.directory(
                    spec: spec,
                    lockPath: lockPath,
                    sidecarOwnerPath: sidecarOwnerPath,
                    acquiredAt: acquiredAt,
                    ownerPID: pid,
                    deviceID: deviceID,
                    inode: inode,
                    onEvent: onEvent
                )
                onEvent?(LockEvent(url: spec.url, mechanism: .directory, kind: .acquired))
                return held
            }

            let err = errno
            if err == EINTR {
                continue
            }
            if err != EEXIST {
                throw CrossProcessLockError.ioFailure(
                    path: lockPath,
                    errnoCode: err,
                    message: Self.posixErrorMessage(err)
                )
            }

            switch inspectStaleDirectoryLock(at: lockPath, staleTimeoutSeconds: spec.staleTimeoutSeconds) {
            case .disappeared:
                let elapsed = Self.elapsedSeconds(since: monotonicStart)
                if attempt > 0 && elapsed >= spec.waitTimeoutSeconds {
                    throw CrossProcessLockError.timedOut(path: lockPath, waitedSeconds: elapsed)
                }
                attempt += 1
                continue

            case let .stale(deviceID, inode):
                if tryBreakStaleDirectoryLock(
                    at: lockPath,
                    expectedDeviceID: deviceID,
                    expectedInode: inode,
                    staleTimeoutSeconds: spec.staleTimeoutSeconds
                ) {
                    let elapsed = Self.elapsedSeconds(since: monotonicStart)
                    if attempt > 0 && elapsed >= spec.waitTimeoutSeconds {
                        throw CrossProcessLockError.timedOut(path: lockPath, waitedSeconds: elapsed)
                    }
                    attempt += 1
                    continue
                }

            case .notStale:
                break
            }

            let elapsed = Self.elapsedSeconds(since: monotonicStart)
            if elapsed >= spec.waitTimeoutSeconds {
                throw CrossProcessLockError.timedOut(path: lockPath, waitedSeconds: elapsed)
            }

            let delayNs = Self.backoffNanoseconds(
                base: spec.retryBaseNanoseconds,
                attempt: attempt,
                remainingSeconds: spec.waitTimeoutSeconds - elapsed
            )
            attempt += 1
            try await Task.sleep(nanoseconds: delayNs)
        }
    }

    public static func sidecarOwnerFileURL(for lockURL: URL) -> URL {
        URL(fileURLWithPath: sidecarOwnerFilePath(for: lockURL.standardizedFileURL.path), isDirectory: false)
    }

    internal static func sidecarOwnerFilePath(for lockPath: String) -> String {
        let digest = SHA256.hash(data: Data(lockPath.utf8))
        let hexAlphabet: [UInt8] = Array("0123456789abcdef".utf8)
        var hexBytes = [UInt8]()
        hexBytes.reserveCapacity(64)
        for byte in digest {
            hexBytes.append(hexAlphabet[Int(byte >> 4)])
            hexBytes.append(hexAlphabet[Int(byte & 0x0F)])
        }
        let hashHex = String(decoding: hexBytes, as: UTF8.self)
        let dirURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("io.github.elijah7x.Turna.lock-owners", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dirURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: Int(0o700))]
        )
        return dirURL.appendingPathComponent("\(hashHex).json", isDirectory: false).path
    }

    private func inspectStaleDirectoryLock(
        at lockPath: String,
        staleTimeoutSeconds: TimeInterval
    ) -> StaleCheckOutcome {
        var st = Darwin.stat()
        guard Darwin.lstat(lockPath, &st) == 0 else {
            return errno == ENOENT ? .disappeared : .notStale
        }

        let dirMtimeUnix = Double(st.st_mtimespec.tv_sec)
            + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
        let nowUnix = clock().timeIntervalSince1970
        let currentDeviceID = Int64(st.st_dev)
        let currentInode = UInt64(st.st_ino)

        // Primary metadata source: Turna's sidecar owner record (keeps `<lockPath>` an empty directory).
        let sidecarPath = Self.sidecarOwnerFilePath(for: lockPath)
        if let sidecarData = try? Data(contentsOf: URL(fileURLWithPath: sidecarPath)),
           let metadata = try? JSONDecoder().decode(LockOwnerMetadata.self, from: sidecarData),
           (metadata.deviceID == nil || metadata.deviceID == currentDeviceID),
           (metadata.inode == nil || metadata.inode == currentInode)
        {
            let lockTimestamp = (metadata.createdAtUnix.isFinite && metadata.createdAtUnix > 0)
                ? metadata.createdAtUnix
                : dirMtimeUnix
            let age = nowUnix - lockTimestamp
            guard age > staleTimeoutSeconds else {
                return .notStale
            }
            if metadata.pid > 0 {
                return pidIsAlive(metadata.pid)
                    ? .notStale
                    : .stale(deviceID: st.st_dev, inode: st.st_ino)
            }
            return .stale(deviceID: st.st_dev, inode: st.st_ino)
        }

        // Read-only compatibility fallback: external `<lockPath>/owner.json`.
        let ownerPath = (lockPath as NSString).appendingPathComponent("owner.json")
        if let ownerData = try? Data(contentsOf: URL(fileURLWithPath: ownerPath)),
           let metadata = try? JSONDecoder().decode(LockOwnerMetadata.self, from: ownerData)
        {
            let lockTimestamp = (metadata.createdAtUnix.isFinite && metadata.createdAtUnix > 0)
                ? metadata.createdAtUnix
                : dirMtimeUnix
            let age = nowUnix - lockTimestamp
            guard age > staleTimeoutSeconds else {
                return .notStale
            }
            if metadata.pid > 0 {
                return pidIsAlive(metadata.pid)
                    ? .notStale
                    : .stale(deviceID: st.st_dev, inode: st.st_ino)
            }
            // Corrupt/invalid PID with age > staleTimeoutSeconds: treat as stale.
            return .stale(deviceID: st.st_dev, inode: st.st_ino)
        }

        // Read-only compatibility fallback: external plain-text `<lockPath>/pid`.
        let pidFilePath = (lockPath as NSString).appendingPathComponent("pid")
        if let pidContents = try? String(contentsOfFile: pidFilePath, encoding: .utf8) {
            let trimmed = pidContents.trimmingCharacters(in: .whitespacesAndNewlines)
            if let parsedPID = Int32(trimmed), parsedPID > 0 {
                let age = nowUnix - dirMtimeUnix
                guard age > staleTimeoutSeconds else {
                    return .notStale
                }
                return pidIsAlive(parsedPID)
                    ? .notStale
                    : .stale(deviceID: st.st_dev, inode: st.st_ino)
            }
        }

        // Owner metadata missing or corrupt: treat as stale only when age > staleTimeoutSeconds.
        let age = nowUnix - dirMtimeUnix
        return age > staleTimeoutSeconds
            ? .stale(deviceID: st.st_dev, inode: st.st_ino)
            : .notStale
    }

    private static func breakerLockFilePath(for lockPath: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in lockPath.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        let dirURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("io.github.elijah7x.Turna.lock-breakers", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dirURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: Int(0o700))]
        )
        return dirURL.appendingPathComponent(String(format: "%016llx.flock", hash), isDirectory: false).path
    }

    private func tryBreakStaleDirectoryLock(
        at lockPath: String,
        expectedDeviceID: dev_t,
        expectedInode: ino_t,
        staleTimeoutSeconds: TimeInterval
    ) -> Bool {
        let breakerPath = Self.breakerLockFilePath(for: lockPath)
        let breakerFD = Darwin.open(breakerPath, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(0o600))
        guard breakerFD >= 0 else {
            return false
        }
        guard posixFlock(breakerFD, LOCK_EX | LOCK_NB) == 0 else {
            _ = Darwin.close(breakerFD)
            return false
        }
        defer {
            _ = posixFlock(breakerFD, LOCK_UN)
            _ = Darwin.close(breakerFD)
        }

        // Re-verify under the breaker mutex that the lock at `lockPath` is STILL the exact
        // stale directory instance (`st_dev`, `st_ino`) we inspected before taking over.
        guard case let .stale(currentDev, currentIno) = inspectStaleDirectoryLock(
            at: lockPath,
            staleTimeoutSeconds: staleTimeoutSeconds
        ),
            currentDev == expectedDeviceID,
            currentIno == expectedInode
        else {
            return false
        }

        let stalePath = "\(lockPath).stale.\(UUID().uuidString)"
        guard Darwin.rename(lockPath, stalePath) == 0 else {
            return false
        }

        // Confirm the renamed directory is still the exact stale inode; if an external process
        // raced `mkdir` without `.breaker`, put the newly created lock back untouched.
        var renamedStat = Darwin.stat()
        if Darwin.lstat(stalePath, &renamedStat) != 0
            || renamedStat.st_dev != expectedDeviceID
            || renamedStat.st_ino != expectedInode
        {
            _ = Darwin.renameatx_np(AT_FDCWD, stalePath, AT_FDCWD, lockPath, UInt32(RENAME_EXCL))
            return false
        }

        try? FileManager.default.removeItem(atPath: stalePath)
        let sidecarPath = Self.sidecarOwnerFilePath(for: lockPath)
        if let sidecarData = try? Data(contentsOf: URL(fileURLWithPath: sidecarPath)),
           let metadata = try? JSONDecoder().decode(LockOwnerMetadata.self, from: sidecarData),
           (metadata.deviceID == nil || metadata.deviceID == Int64(expectedDeviceID)),
           (metadata.inode == nil || metadata.inode == UInt64(expectedInode))
        {
            _ = Darwin.unlink(sidecarPath)
        }
        return true
    }

    private static func writeDirectoryOwnerMetadata(
        sidecarOwnerPath: String,
        pid: pid_t,
        createdAt: Date,
        deviceID: Int64?,
        inode: UInt64?
    ) throws {
        let metadata = LockOwnerMetadata(
            pid: pid,
            createdAtUnix: createdAt.timeIntervalSince1970,
            deviceID: deviceID,
            inode: inode
        )
        let encoded: Data
        do {
            encoded = try JSONEncoder().encode(metadata)
        } catch {
            throw CrossProcessLockError.invalidLockState(
                "Failed to encode directory lock owner metadata: \(error.localizedDescription)"
            )
        }

        let sidecarDir = (sidecarOwnerPath as NSString).deletingLastPathComponent
        let tempPath = (sidecarDir as NSString).appendingPathComponent(".owner.\(UUID().uuidString).tmp")

        let fd = Darwin.open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o600))
        if fd < 0 {
            let err = errno
            throw CrossProcessLockError.ioFailure(
                path: tempPath,
                errnoCode: err,
                message: posixErrorMessage(err)
            )
        }

        var closed = false
        defer {
            if !closed {
                _ = Darwin.close(fd)
            }
        }

        do {
            try writeAll(encoded, to: fd, path: tempPath)
        } catch {
            _ = Darwin.close(fd)
            closed = true
            _ = Darwin.unlink(tempPath)
            throw error
        }

        if Darwin.close(fd) != 0 {
            let err = errno
            closed = true
            _ = Darwin.unlink(tempPath)
            throw CrossProcessLockError.ioFailure(
                path: tempPath,
                errnoCode: err,
                message: posixErrorMessage(err)
            )
        }
        closed = true

        if Darwin.rename(tempPath, sidecarOwnerPath) != 0 {
            let err = errno
            _ = Darwin.unlink(tempPath)
            throw CrossProcessLockError.ioFailure(
                path: sidecarOwnerPath,
                errnoCode: err,
                message: posixErrorMessage(err)
            )
        }
    }

    // MARK: - POSIX flock (.flock)

    private func acquireFlock(_ spec: LockSpec, lockPath: String) async throws -> HeldLock {
        try Self.ensureParentDirectory(for: spec.url)

        let monotonicStart = ContinuousClock.now
        var attempt = 0

        while true {
            try Task.checkCancellation()

            let fd = Darwin.open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(0o600))
            if fd < 0 {
                let err = errno
                if err == EINTR {
                    continue
                }
                throw CrossProcessLockError.ioFailure(
                    path: lockPath,
                    errnoCode: err,
                    message: Self.posixErrorMessage(err)
                )
            }

            var flockResult: Int32 = -1
            var flockErrno: Int32 = 0
            repeat {
                flockResult = posixFlock(fd, LOCK_EX | LOCK_NB)
                flockErrno = errno
            } while flockResult != 0 && flockErrno == EINTR

            if flockResult == 0 {
                let acquiredAt = clock()
                let pid = currentPID()
                do {
                    try Self.writeFlockMetadata(fd: fd, pid: pid, createdAt: acquiredAt, path: lockPath)
                } catch {
                    _ = posixFlock(fd, LOCK_UN)
                    _ = Darwin.close(fd)
                    throw error
                }

                let held = HeldLock.flock(
                    spec: spec,
                    fileDescriptor: fd,
                    acquiredAt: acquiredAt,
                    ownerPID: pid,
                    onEvent: onEvent
                )
                onEvent?(LockEvent(url: spec.url, mechanism: .flock, kind: .acquired))
                return held
            }

            // Always close fd immediately on contention or error to guarantee zero FD leaks.
            _ = Darwin.close(fd)

            if flockErrno != EWOULDBLOCK && flockErrno != EAGAIN {
                throw CrossProcessLockError.ioFailure(
                    path: lockPath,
                    errnoCode: flockErrno,
                    message: Self.posixErrorMessage(flockErrno)
                )
            }

            let elapsed = Self.elapsedSeconds(since: monotonicStart)
            if elapsed >= spec.waitTimeoutSeconds {
                throw CrossProcessLockError.timedOut(path: lockPath, waitedSeconds: elapsed)
            }

            let delayNs = Self.backoffNanoseconds(
                base: spec.retryBaseNanoseconds,
                attempt: attempt,
                remainingSeconds: spec.waitTimeoutSeconds - elapsed
            )
            attempt += 1
            try await Task.sleep(nanoseconds: delayNs)
        }
    }

    private static func writeFlockMetadata(
        fd: Int32,
        pid: pid_t,
        createdAt: Date,
        path: String
    ) throws {
        let metadata = LockOwnerMetadata(pid: pid, createdAtUnix: createdAt.timeIntervalSince1970)
        let encoded: Data
        do {
            encoded = try JSONEncoder().encode(metadata)
        } catch {
            throw CrossProcessLockError.invalidLockState(
                "Failed to encode flock metadata: \(error.localizedDescription)"
            )
        }

        if Darwin.lseek(fd, 0, SEEK_SET) < 0 {
            let err = errno
            throw CrossProcessLockError.ioFailure(
                path: path,
                errnoCode: err,
                message: posixErrorMessage(err)
            )
        }
        if Darwin.ftruncate(fd, 0) != 0 {
            let err = errno
            throw CrossProcessLockError.ioFailure(
                path: path,
                errnoCode: err,
                message: posixErrorMessage(err)
            )
        }
        try writeAll(encoded, to: fd, path: path)
    }

    // MARK: - Shared POSIX & Timing Helpers

    private static func validatedLockPath(for url: URL) throws -> String {
        guard url.isFileURL else {
            throw CrossProcessLockError.invalidLockState("Lock URL must be a file URL: \(url.absoluteString)")
        }
        let path = url.standardizedFileURL.path
        guard !path.isEmpty && path != "/" else {
            throw CrossProcessLockError.invalidLockState("Lock path cannot be empty or root.")
        }
        return path
    }

    private static func ensureParentDirectory(for url: URL) throws {
        let parentURL = url.deletingLastPathComponent()
        let parentPath = parentURL.standardizedFileURL.path

        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: parentPath, isDirectory: &isDir) {
            if isDir.boolValue {
                return
            }
            throw CrossProcessLockError.ioFailure(
                path: parentPath,
                errnoCode: ENOTDIR,
                message: posixErrorMessage(ENOTDIR)
            )
        }

        do {
            try FileManager.default.createDirectory(
                at: parentURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch let error as NSError {
            let code: Int32
            if error.domain == NSPOSIXErrorDomain {
                code = Int32(error.code)
            } else if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError,
                      underlying.domain == NSPOSIXErrorDomain
            {
                code = Int32(underlying.code)
            } else {
                code = EIO
            }
            throw CrossProcessLockError.ioFailure(
                path: parentPath,
                errnoCode: code,
                message: error.localizedDescription
            )
        }
    }

    private static func writeAll(_ data: Data, to fd: Int32, path: String) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(
                    fd,
                    baseAddress.advanced(by: totalWritten),
                    rawBuffer.count - totalWritten
                )
                if written < 0 {
                    let err = errno
                    if err == EINTR {
                        continue
                    }
                    throw CrossProcessLockError.ioFailure(
                        path: path,
                        errnoCode: err,
                        message: posixErrorMessage(err)
                    )
                }
                if written == 0 {
                    throw CrossProcessLockError.ioFailure(
                        path: path,
                        errnoCode: EIO,
                        message: "Short write (0 bytes written)"
                    )
                }
                totalWritten += written
            }
        }
    }

    private static func elapsedSeconds(since start: ContinuousClock.Instant) -> TimeInterval {
        let duration = start.duration(to: ContinuousClock.now)
        return Double(duration.components.seconds)
            + Double(duration.components.attoseconds) / 1_000_000_000_000_000_000.0
    }

    private static func backoffNanoseconds(
        base: UInt64,
        attempt: Int,
        remainingSeconds: TimeInterval
    ) -> UInt64 {
        guard remainingSeconds > 0 else { return 1 }

        let effectiveBase = max(base, 1_000_000)
        let shift = min(max(attempt, 0), 4)
        let maxCap = max(effectiveBase, 250_000_000)
        let scaled = effectiveBase.multipliedReportingOverflow(by: UInt64(1) << shift)
        let capped = scaled.overflow ? maxCap : min(scaled.partialValue, maxCap)
        let jittered = UInt64((Double(capped) * Double.random(in: 0.75...1.25)).rounded())

        let remainingNs: UInt64
        if remainingSeconds >= 10.0 {
            remainingNs = 10_000_000_000
        } else {
            remainingNs = UInt64(remainingSeconds * 1_000_000_000.0)
        }
        return max(1, min(max(1_000_000, jittered), remainingNs))
    }

    private static func posixErrorMessage(_ code: Int32) -> String {
        if let cString = Darwin.strerror(code) {
            return String(cString: cString)
        }
        return "POSIX error \(code)"
    }
}

public enum ProviderLockHierarchy {
    /// Claude OAuth refresh locks: `[~/.claude/.oauth_refresh.lock, ~/.claude.lock]` (directory locks, 60s stale).
    public static func claudeRefreshLocks(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        waitTimeoutSeconds: TimeInterval = 15
    ) -> [LockSpec] {
        let claudeDir = homeDirectory.appendingPathComponent(".claude", isDirectory: true)
        return [
            LockSpec(
                url: claudeDir.appendingPathComponent(".oauth_refresh.lock", isDirectory: false),
                mechanism: .directory,
                staleTimeoutSeconds: 60,
                waitTimeoutSeconds: waitTimeoutSeconds
            ),
            LockSpec(
                url: homeDirectory.appendingPathComponent(".claude.lock", isDirectory: false),
                mechanism: .directory,
                staleTimeoutSeconds: 60,
                waitTimeoutSeconds: waitTimeoutSeconds
            ),
        ]
    }

    /// Claude deadlock-free 3-lock hierarchy (docs/providers.md §2.2.1):
    /// 1. `~/.claude/.oauth_refresh.lock` (60s stale)
    /// 2. `~/.claude.lock` (60s stale)
    /// 3. `~/.claude.json.lock` (10s stale)
    public static func claudeSwitchLocks(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        waitTimeoutSeconds: TimeInterval = 15
    ) -> [LockSpec] {
        let claudeDir = homeDirectory.appendingPathComponent(".claude", isDirectory: true)
        return [
            LockSpec(
                url: claudeDir.appendingPathComponent(".oauth_refresh.lock", isDirectory: false),
                mechanism: .directory,
                staleTimeoutSeconds: 60,
                waitTimeoutSeconds: waitTimeoutSeconds
            ),
            LockSpec(
                url: homeDirectory.appendingPathComponent(".claude.lock", isDirectory: false),
                mechanism: .directory,
                staleTimeoutSeconds: 60,
                waitTimeoutSeconds: waitTimeoutSeconds
            ),
            LockSpec(
                url: homeDirectory.appendingPathComponent(".claude.json.lock", isDirectory: false),
                mechanism: .directory,
                staleTimeoutSeconds: 10,
                waitTimeoutSeconds: waitTimeoutSeconds
            ),
        ]
    }

    /// Codex switch mutex lock (docs/providers.md §3.3.2):
    /// `<locksDirectory>/codex-switch.lock` (directory lock, 60s stale).
    public static func codexSwitchLocks(
        locksDirectory: URL,
        waitTimeoutSeconds: TimeInterval = 15
    ) -> [LockSpec] {
        [
            LockSpec(
                url: locksDirectory.appendingPathComponent("codex-switch.lock", isDirectory: false),
                mechanism: .directory,
                staleTimeoutSeconds: 60,
                waitTimeoutSeconds: waitTimeoutSeconds
            ),
        ]
    }

    /// Antigravity switch mutex lock (docs/providers.md §4.3.1):
    /// `<locksDirectory>/antigravity-switch.lock` (directory lock, 60s stale).
    public static func antigravitySwitchLocks(
        locksDirectory: URL,
        waitTimeoutSeconds: TimeInterval = 15
    ) -> [LockSpec] {
        [
            LockSpec(
                url: locksDirectory.appendingPathComponent("antigravity-switch.lock", isDirectory: false),
                mechanism: .directory,
                staleTimeoutSeconds: 60,
                waitTimeoutSeconds: waitTimeoutSeconds
            ),
        ]
    }
}
