import Darwin
import Foundation

public enum AtomicFileStoreError: Error, LocalizedError, Equatable, Sendable {
    case invalidPath(String)
    case createDirectoryFailed(path: String, underlyingError: String)
    case posixFailure(operation: String, path: String, errnoCode: Int32, message: String)
    case transactionAlreadyFinalized
    case rollbackFailed(errors: [String])

    public var errorDescription: String? {
        switch self {
        case let .invalidPath(path):
            return "Invalid file URL path: \(path)"
        case let .createDirectoryFailed(path, underlyingError):
            return "Failed to create directory at \(path): \(underlyingError)"
        case let .posixFailure(operation, path, errnoCode, message):
            return "POSIX \(operation) failed for \(path) (errno \(errnoCode)): \(message)"
        case .transactionAlreadyFinalized:
            return "AtomicFileTransaction has already been committed or rolled back."
        case let .rollbackFailed(errors):
            return "AtomicFileTransaction rollback encountered errors: \(errors.joined(separator: "; "))"
        }
    }

    /// True when `writeData` already completed `rename(tempPath, targetPath)` before throwing
    /// during parent-directory synchronization, meaning the target file on disk was replaced.
    public var targetFileWasReplaced: Bool {
        if case let .posixFailure(operation, _, _, _) = self {
            return operation == "open-dir" || operation == "fsync-dir"
        }
        return false
    }
}

public struct AtomicFileStore: Sendable {
    public typealias BeforeRenameHook = @Sendable (URL) throws -> Void

    private let beforeRenameHook: BeforeRenameHook?

    public init(beforeRenameHook: BeforeRenameHook? = nil) {
        self.beforeRenameHook = beforeRenameHook
    }

    public func writeData(
        _ data: Data,
        to targetURL: URL,
        permissions: mode_t = 0o600,
        directoryPermissions: mode_t = 0o700,
        refreshModificationDate: Bool = false
    ) throws {
        let normalizedTarget = targetURL.standardizedFileURL
        guard normalizedTarget.isFileURL, !normalizedTarget.lastPathComponent.isEmpty else {
            throw AtomicFileStoreError.invalidPath(targetURL.absoluteString)
        }

        let resolvedTarget = resolveTargetFileURL(normalizedTarget)
        let parentURL = resolvedTarget.deletingLastPathComponent()
        try ensureDirectoryExists(at: parentURL, permissions: directoryPermissions)

        let tempFileName = ".\(resolvedTarget.lastPathComponent).turna-tmp.\(Darwin.getpid()).\(UUID().uuidString.lowercased())"
        let tempURL = parentURL.appendingPathComponent(tempFileName, isDirectory: false)
        let tempPath = tempURL.path
        let targetPath = resolvedTarget.path

        // O_CLOEXEC: the in-flight temp file must never leak into a concurrently spawned child (e.g. `security`, `agy`).
        let fd = Darwin.open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, permissions)
        guard fd >= 0 else {
            let err = errno
            throw AtomicFileStoreError.posixFailure(
                operation: "open",
                path: tempPath,
                errnoCode: err,
                message: Self.errnoMessage(err)
            )
        }

        var fdOpen = true
        var tempFileExists = true
        defer {
            if fdOpen {
                _ = Darwin.close(fd)
            }
            if tempFileExists {
                _ = Darwin.unlink(tempPath)
            }
        }

        if Darwin.fchmod(fd, permissions) != 0 {
            let err = errno
            throw AtomicFileStoreError.posixFailure(
                operation: "fchmod",
                path: tempPath,
                errnoCode: err,
                message: Self.errnoMessage(err)
            )
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress, !rawBuffer.isEmpty else {
                return
            }
            var totalWritten = 0
            let totalBytes = rawBuffer.count
            while totalWritten < totalBytes {
                let pointer = baseAddress.advanced(by: totalWritten)
                let written = Darwin.write(fd, pointer, totalBytes - totalWritten)
                if written < 0 {
                    let err = errno
                    if err == EINTR {
                        continue
                    }
                    throw AtomicFileStoreError.posixFailure(
                        operation: "write",
                        path: tempPath,
                        errnoCode: err,
                        message: Self.errnoMessage(err)
                    )
                }
                if written == 0 {
                    throw AtomicFileStoreError.posixFailure(
                        operation: "write",
                        path: tempPath,
                        errnoCode: EIO,
                        message: "Unexpected zero-byte write"
                    )
                }
                totalWritten += written
            }
        }

        while Darwin.fsync(fd) != 0 {
            let err = errno
            if err == EINTR {
                continue
            }
            throw AtomicFileStoreError.posixFailure(
                operation: "fsync",
                path: tempPath,
                errnoCode: err,
                message: Self.errnoMessage(err)
            )
        }

        fdOpen = false
        if Darwin.close(fd) != 0 {
            let err = errno
            throw AtomicFileStoreError.posixFailure(
                operation: "close",
                path: tempPath,
                errnoCode: err,
                message: Self.errnoMessage(err)
            )
        }

        if refreshModificationDate {
            if Darwin.utimensat(AT_FDCWD, tempPath, nil, 0) != 0 {
                let err = errno
                throw AtomicFileStoreError.posixFailure(
                    operation: "utimensat",
                    path: tempPath,
                    errnoCode: err,
                    message: Self.errnoMessage(err)
                )
            }
        }

        if let beforeRenameHook {
            try beforeRenameHook(tempURL)
        }

        if Darwin.rename(tempPath, targetPath) != 0 {
            let err = errno
            throw AtomicFileStoreError.posixFailure(
                operation: "rename",
                path: targetPath,
                errnoCode: err,
                message: Self.errnoMessage(err)
            )
        }
        tempFileExists = false

        try syncDirectory(at: parentURL)
    }

    public func readDataIfExists(at targetURL: URL) throws -> Data? {
        let normalizedTarget = targetURL.standardizedFileURL
        guard normalizedTarget.isFileURL else {
            throw AtomicFileStoreError.invalidPath(targetURL.absoluteString)
        }

        do {
            return try Data(contentsOf: normalizedTarget)
        } catch let error as NSError
            where (error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError)
            || (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT))
        {
            return nil
        } catch let error as POSIXError where error.code == .ENOENT {
            return nil
        }
    }

    public func filePermissions(at targetURL: URL) throws -> mode_t? {
        let normalizedTarget = targetURL.standardizedFileURL
        guard normalizedTarget.isFileURL else {
            throw AtomicFileStoreError.invalidPath(targetURL.absoluteString)
        }

        var fileStat: Darwin.stat = .init()
        if stat(normalizedTarget.path, &fileStat) != 0 {
            let err = errno
            if err == ENOENT {
                return nil
            }
            throw AtomicFileStoreError.posixFailure(
                operation: "stat",
                path: normalizedTarget.path,
                errnoCode: err,
                message: Self.errnoMessage(err)
            )
        }
        return fileStat.st_mode & 0o7777
    }

    private func resolveTargetFileURL(_ normalizedTarget: URL) -> URL {
        var currentURL = normalizedTarget
        for _ in 0..<40 {
            var fileStat = Darwin.stat()
            guard Darwin.lstat(currentURL.path, &fileStat) == 0,
                  (fileStat.st_mode & S_IFMT) == S_IFLNK
            else {
                return currentURL
            }
            if let resolvedCString = Darwin.realpath(currentURL.path, nil) {
                let resolvedPath = String(cString: resolvedCString)
                Darwin.free(resolvedCString)
                return URL(fileURLWithPath: resolvedPath).standardizedFileURL
            }
            guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: currentURL.path) else {
                return currentURL
            }
            if destination.hasPrefix("/") {
                currentURL = URL(fileURLWithPath: destination).standardizedFileURL
            } else {
                currentURL = currentURL
                    .deletingLastPathComponent()
                    .appendingPathComponent(destination)
                    .standardizedFileURL
            }
        }
        return currentURL
    }

    private func ensureDirectoryExists(at directoryURL: URL, permissions: mode_t) throws {
        var isDirectory: ObjCBool = false
        let path = directoryURL.path
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) {
            if !isDirectory.boolValue {
                throw AtomicFileStoreError.createDirectoryFailed(
                    path: path,
                    underlyingError: "Path exists and is not a directory"
                )
            }
            return
        }

        do {
            try FileManager.default.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: Int(permissions))]
            )
        } catch {
            throw AtomicFileStoreError.createDirectoryFailed(
                path: path,
                underlyingError: error.localizedDescription
            )
        }

        if Darwin.chmod(path, permissions) != 0 {
            let err = errno
            throw AtomicFileStoreError.posixFailure(
                operation: "chmod",
                path: path,
                errnoCode: err,
                message: Self.errnoMessage(err)
            )
        }
    }

    private func syncDirectory(at directoryURL: URL) throws {
        let dirPath = directoryURL.path
        let dirFD = Darwin.open(dirPath, O_RDONLY)
        guard dirFD >= 0 else {
            let err = errno
            throw AtomicFileStoreError.posixFailure(
                operation: "open-dir",
                path: dirPath,
                errnoCode: err,
                message: Self.errnoMessage(err)
            )
        }
        defer { _ = Darwin.close(dirFD) }

        while Darwin.fsync(dirFD) != 0 {
            let err = errno
            if err == EINTR {
                continue
            }
            if err == EINVAL || err == ENOTSUP {
                break
            }
            throw AtomicFileStoreError.posixFailure(
                operation: "fsync-dir",
                path: dirPath,
                errnoCode: err,
                message: Self.errnoMessage(err)
            )
        }
    }

    fileprivate static func errnoMessage(_ code: Int32) -> String {
        guard let cString = Darwin.strerror(code) else {
            return "Unknown errno \(code)"
        }
        return String(cString: cString)
    }
}

public final class AtomicFileTransaction: @unchecked Sendable {
    private struct SnapshotEntry {
        let url: URL
        let existed: Bool
        let originalData: Data?
        let originalPermissions: mode_t
        let directoryPermissions: mode_t
    }

    private let lock = NSLock()
    private let fileStore: AtomicFileStore
    private let rollbackStore: AtomicFileStore
    private var entries: [SnapshotEntry] = []
    private var recordedPaths: Set<String> = []
    private var isFinalized = false

    public init(
        fileStore: AtomicFileStore = AtomicFileStore(),
        rollbackStore: AtomicFileStore = AtomicFileStore()
    ) {
        self.fileStore = fileStore
        self.rollbackStore = rollbackStore
    }

    public func snapshotOriginal(
        at targetURL: URL,
        directoryPermissions: mode_t = 0o700
    ) throws {
        let normalizedTarget = targetURL.standardizedFileURL
        guard normalizedTarget.isFileURL else {
            throw AtomicFileStoreError.invalidPath(targetURL.absoluteString)
        }

        try lock.withLock {
            guard !isFinalized else {
                throw AtomicFileStoreError.transactionAlreadyFinalized
            }
            try recordSnapshotIfNeededLocked(
                at: normalizedTarget,
                directoryPermissions: directoryPermissions
            )
        }
    }

    public func writeData(
        _ data: Data,
        to targetURL: URL,
        permissions: mode_t = 0o600,
        directoryPermissions: mode_t = 0o700,
        refreshModificationDate: Bool = false
    ) throws {
        let normalizedTarget = targetURL.standardizedFileURL
        guard normalizedTarget.isFileURL else {
            throw AtomicFileStoreError.invalidPath(targetURL.absoluteString)
        }

        try lock.withLock {
            guard !isFinalized else {
                throw AtomicFileStoreError.transactionAlreadyFinalized
            }
            try recordSnapshotIfNeededLocked(
                at: normalizedTarget,
                directoryPermissions: directoryPermissions
            )
            try fileStore.writeData(
                data,
                to: normalizedTarget,
                permissions: permissions,
                directoryPermissions: directoryPermissions,
                refreshModificationDate: refreshModificationDate
            )
        }
    }

    public func removeFile(at targetURL: URL) throws {
        let normalizedTarget = targetURL.standardizedFileURL
        guard normalizedTarget.isFileURL else {
            throw AtomicFileStoreError.invalidPath(targetURL.absoluteString)
        }

        try lock.withLock {
            guard !isFinalized else {
                throw AtomicFileStoreError.transactionAlreadyFinalized
            }
            try recordSnapshotIfNeededLocked(at: normalizedTarget, directoryPermissions: 0o700)
            if Darwin.unlink(normalizedTarget.path) != 0 {
                let err = errno
                if err != ENOENT {
                    throw AtomicFileStoreError.posixFailure(
                        operation: "unlink",
                        path: normalizedTarget.path,
                        errnoCode: err,
                        message: AtomicFileStore.errnoMessage(err)
                    )
                }
            }
        }
    }

    public func commit() {
        lock.withLock {
            isFinalized = true
            entries.removeAll(keepingCapacity: false)
            recordedPaths.removeAll(keepingCapacity: false)
        }
    }

    public func rollback() throws {
        let entriesToRestore: [SnapshotEntry] = lock.withLock {
            guard !isFinalized else {
                return []
            }
            isFinalized = true
            let snapshot = entries
            entries.removeAll(keepingCapacity: false)
            recordedPaths.removeAll(keepingCapacity: false)
            return snapshot
        }

        var errors: [String] = []
        for entry in entriesToRestore.reversed() {
            if entry.existed {
                do {
                    try rollbackStore.writeData(
                        entry.originalData ?? Data(),
                        to: entry.url,
                        permissions: entry.originalPermissions,
                        directoryPermissions: entry.directoryPermissions
                    )
                } catch {
                    errors.append("\(entry.url.path): \(error.localizedDescription)")
                }
            } else {
                if Darwin.unlink(entry.url.path) != 0 {
                    let err = errno
                    if err != ENOENT {
                        errors.append(
                            "\(entry.url.path): unlink failed (\(err): \(AtomicFileStore.errnoMessage(err)))"
                        )
                    }
                }
            }
        }

        if !errors.isEmpty {
            throw AtomicFileStoreError.rollbackFailed(errors: errors)
        }
    }

    private func recordSnapshotIfNeededLocked(
        at normalizedTarget: URL,
        directoryPermissions: mode_t
    ) throws {
        let path = normalizedTarget.path
        if recordedPaths.contains(path) {
            return
        }

        let existingPermissions = try rollbackStore.filePermissions(at: normalizedTarget)
        let existingData = try rollbackStore.readDataIfExists(at: normalizedTarget)
        let existed = existingPermissions != nil && existingData != nil

        entries.append(
            SnapshotEntry(
                url: normalizedTarget,
                existed: existed,
                originalData: existingData,
                originalPermissions: existingPermissions ?? 0o600,
                directoryPermissions: directoryPermissions
            )
        )
        recordedPaths.insert(path)
    }
}
