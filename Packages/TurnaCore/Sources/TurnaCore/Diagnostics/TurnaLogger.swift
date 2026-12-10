import Darwin
import Foundation
import OSLog

public enum LogLevel: String, Codable, Equatable, Hashable, Sendable, CaseIterable, Comparable {
    case debug
    case info
    case notice
    case warning
    case error

    private var sortOrder: Int {
        switch self {
        case .debug:
            return 0
        case .info:
            return 1
        case .notice:
            return 2
        case .warning:
            return 3
        case .error:
            return 4
        }
    }

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.sortOrder < rhs.sortOrder
    }
}

public struct LogEntry: Codable, Equatable, Hashable, Sendable {
    public let timestamp: Date
    public let level: LogLevel
    public let category: String
    public let message: String

    public init(timestamp: Date, level: LogLevel, category: String, message: String) {
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.message = message
    }
}

public final class TurnaLogger: @unchecked Sendable {
    public static let defaultSubsystem = "io.github.elijah7x.Turna"
    public static let defaultMaxBytesPerFile = 1_048_576
    public static let defaultMaxEntries = 256
    public static let defaultMinimumDiskLevel: LogLevel = .info

    public static var defaultLogFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Turna/turna.log", isDirectory: false)
    }

    public static let shared = TurnaLogger()

    public let subsystem: String
    public let logFileURL: URL?
    public let backupLogFileURL: URL?
    public let maxBytesPerFile: Int
    public let maxEntries: Int
    public let minimumDiskLevel: LogLevel

    public var logsDirectoryURL: URL? {
        logFileURL?.deletingLastPathComponent()
    }

    private let stateLock = NSLock()
    private var ringBuffer: [LogEntry] = []
    private var ringHead = 0
    private var osLoggers: [String: Logger] = [:]

    private let writerQueue: DispatchQueue
    private var fileDescriptor: Int32 = -1
    private var currentFileSize: Int = 0

    public init(
        subsystem: String = TurnaLogger.defaultSubsystem,
        logFileURL: URL? = TurnaLogger.defaultLogFileURL,
        maxBytesPerFile: Int = TurnaLogger.defaultMaxBytesPerFile,
        maxEntries: Int = TurnaLogger.defaultMaxEntries,
        minimumDiskLevel: LogLevel = TurnaLogger.defaultMinimumDiskLevel
    ) {
        self.subsystem = subsystem
        self.logFileURL = logFileURL
        self.backupLogFileURL = logFileURL.map { URL(fileURLWithPath: $0.path + ".1", isDirectory: false) }
        self.maxBytesPerFile = max(16, maxBytesPerFile)
        self.maxEntries = max(1, maxEntries)
        self.minimumDiskLevel = minimumDiskLevel
        self.writerQueue = DispatchQueue(
            label: "io.github.elijah7x.Turna.logger.writer",
            qos: .utility
        )
    }

    deinit {
        if fileDescriptor >= 0 {
            Darwin.close(fileDescriptor)
            fileDescriptor = -1
        }
    }

    // MARK: - Logging API

    public func log(
        _ level: LogLevel,
        category: String,
        _ message: String,
        timestamp: Date = Date()
    ) {
        let redactedCategory = LogRedactor.redact(category)
        let redactedMessage = LogRedactor.redact(message)
        let entry = LogEntry(
            timestamp: timestamp,
            level: level,
            category: redactedCategory,
            message: redactedMessage
        )

        let osLogger = stateLock.withLock { () -> Logger in
            appendToRingBufferLocked(entry)
            return loggerLocked(for: redactedCategory)
        }

        switch level {
        case .debug:
            osLogger.debug("\(redactedMessage, privacy: .private)")
        case .info:
            osLogger.info("\(redactedMessage, privacy: .private)")
        case .notice:
            osLogger.notice("\(redactedMessage, privacy: .private)")
        case .warning:
            osLogger.warning("\(redactedMessage, privacy: .private)")
        case .error:
            osLogger.error("\(redactedMessage, privacy: .private)")
        }

        if level >= minimumDiskLevel, logFileURL != nil {
            let lineData = Self.formatLineBytes(entry: entry, maxBytes: maxBytesPerFile)
            writerQueue.async { [weak self] in
                self?.appendLineToDisk(lineData)
            }
        }
    }

    public func debug(category: String, _ message: String) {
        log(.debug, category: category, message)
    }

    public func info(category: String, _ message: String) {
        log(.info, category: category, message)
    }

    public func notice(category: String, _ message: String) {
        log(.notice, category: category, message)
    }

    public func warning(category: String, _ message: String) {
        log(.warning, category: category, message)
    }

    public func error(category: String, _ message: String) {
        log(.error, category: category, message)
    }

    // MARK: - Inspection & Lifecycle

    public func recentEntries() async -> [LogEntry] {
        stateLock.withLock {
            snapshotRingBufferLocked()
        }
    }

    public func exportDiagnosticLog() async -> String {
        await withCheckedContinuation { continuation in
            writerQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: "")
                    return
                }
                self.flushDescriptorIfOpen()

                if let primaryURL = self.logFileURL {
                    var combined = Data()
                    if let backupURL = self.backupLogFileURL,
                       let backupData = try? Data(contentsOf: backupURL)
                    {
                        combined.append(backupData)
                    }
                    if let primaryData = try? Data(contentsOf: primaryURL) {
                        combined.append(primaryData)
                    }
                    if !combined.isEmpty {
                        continuation.resume(returning: String(decoding: combined, as: UTF8.self))
                        return
                    }
                }

                let entries = self.stateLock.withLock { self.snapshotRingBufferLocked() }
                let fallback = entries.map { entry in
                    String(decoding: Self.formatLineBytes(entry: entry, maxBytes: self.maxBytesPerFile), as: UTF8.self)
                }.joined()
                continuation.resume(returning: fallback)
            }
        }
    }

    public func flushAndClose() async {
        await withCheckedContinuation { continuation in
            writerQueue.async { [weak self] in
                self?.flushAndCloseDescriptor()
                continuation.resume()
            }
        }
    }

    public func clearLogs() async {
        stateLock.withLock {
            ringBuffer.removeAll(keepingCapacity: false)
            ringHead = 0
        }

        await withCheckedContinuation { continuation in
            writerQueue.async { [weak self] in
                self?.clearDiskLogs()
                continuation.resume()
            }
        }
    }

    public func currentDiskBytes() async -> Int {
        await withCheckedContinuation { continuation in
            writerQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: 0)
                    return
                }
                self.flushDescriptorIfOpen()
                var total = 0
                for url in [self.logFileURL, self.backupLogFileURL].compactMap({ $0 }) {
                    var st: stat = .init()
                    if stat(url.path, &st) == 0 {
                        total += Int(st.st_size)
                    }
                }
                continuation.resume(returning: total)
            }
        }
    }

    // MARK: - Ring Buffer & OSLog Cache (stateLock held)

    private func appendToRingBufferLocked(_ entry: LogEntry) {
        if ringBuffer.count < maxEntries {
            ringBuffer.append(entry)
        } else {
            ringBuffer[ringHead] = entry
            ringHead = (ringHead + 1) % maxEntries
        }
    }

    private func snapshotRingBufferLocked() -> [LogEntry] {
        guard !ringBuffer.isEmpty else { return [] }
        if ringBuffer.count < maxEntries || ringHead == 0 {
            return ringBuffer
        }
        return Array(ringBuffer[ringHead...]) + Array(ringBuffer[..<ringHead])
    }

    private func loggerLocked(for category: String) -> Logger {
        if let existing = osLoggers[category] {
            return existing
        }
        let created = Logger(subsystem: subsystem, category: category)
        if osLoggers.count < 64 {
            osLoggers[category] = created
        }
        return created
    }

    // MARK: - Serial Rotating File Writer (writerQueue only)

    private func appendLineToDisk(_ lineData: Data) {
        guard let logFileURL, let backupLogFileURL else { return }
        guard ensureFileOpen(at: logFileURL) else { return }

        if currentFileSize + lineData.count > maxBytesPerFile {
            rotateLogFile(primaryURL: logFileURL, backupURL: backupLogFileURL)
            guard ensureFileOpen(at: logFileURL) else { return }
        }

        let written = Self.writeAll(lineData, to: fileDescriptor)
        if written > 0 {
            currentFileSize += written
        }
    }

    private func ensureFileOpen(at url: URL) -> Bool {
        if fileDescriptor >= 0 {
            return true
        }

        let parentDir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: parentDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            _ = Darwin.chmod(parentDir.path, mode_t(0o700))
        } catch {
            return false
        }

        let fd = Darwin.open(
            url.path,
            O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC,
            mode_t(0o600)
        )
        guard fd >= 0 else { return false }

        _ = Darwin.fchmod(fd, mode_t(0o600))

        var st: stat = .init()
        if Darwin.fstat(fd, &st) == 0 {
            currentFileSize = Int(st.st_size)
        } else {
            currentFileSize = 0
        }
        fileDescriptor = fd
        return true
    }

    private func rotateLogFile(primaryURL: URL, backupURL: URL) {
        if fileDescriptor >= 0 {
            if currentFileSize > maxBytesPerFile {
                _ = Darwin.ftruncate(fileDescriptor, off_t(maxBytesPerFile))
            }
            _ = Darwin.fsync(fileDescriptor)
            Darwin.close(fileDescriptor)
            fileDescriptor = -1
        }

        if currentFileSize > 0 {
            if Darwin.rename(primaryURL.path, backupURL.path) == 0 {
                _ = Darwin.chmod(backupURL.path, mode_t(0o600))
            } else {
                _ = Darwin.unlink(primaryURL.path)
            }
        }

        let fd = Darwin.open(
            primaryURL.path,
            O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC,
            mode_t(0o600)
        )
        if fd >= 0 {
            _ = Darwin.fchmod(fd, mode_t(0o600))
            fileDescriptor = fd
            currentFileSize = 0
        } else {
            currentFileSize = 0
        }
    }

    private func flushDescriptorIfOpen() {
        if fileDescriptor >= 0 {
            _ = Darwin.fsync(fileDescriptor)
        }
    }

    private func flushAndCloseDescriptor() {
        if fileDescriptor >= 0 {
            _ = Darwin.fsync(fileDescriptor)
            Darwin.close(fileDescriptor)
            fileDescriptor = -1
        }
    }

    private func clearDiskLogs() {
        if fileDescriptor >= 0 {
            Darwin.close(fileDescriptor)
            fileDescriptor = -1
        }
        for url in [logFileURL, backupLogFileURL].compactMap({ $0 }) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch let error as NSError where
                (error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError)
                || (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT))
            {
                // Ignore missing file.
            } catch {
                _ = Darwin.unlink(url.path)
            }
        }
        currentFileSize = 0
    }

    // MARK: - Formatting & Truncation

    private static func formatLineBytes(entry: LogEntry, maxBytes: Int) -> Data {
        let timestampText = formatUTCTimestamp(entry.timestamp)
        let safeCategory = singleLine(entry.category)
        let safeMessage = singleLine(entry.message)
        let line = "\(timestampText) [\(entry.level.rawValue.uppercased())] [\(safeCategory)] \(safeMessage)\n"
        var bytes = Array(line.utf8)

        if bytes.count <= maxBytes {
            return Data(bytes)
        }

        guard maxBytes > 1 else {
            return Data([0x0A])
        }

        // Truncate cleanly on a UTF-8 character boundary, reserving 1 byte for trailing newline.
        var cutIndex = maxBytes - 1
        while cutIndex > 0 && (bytes[cutIndex] & 0xC0) == 0x80 {
            cutIndex -= 1
        }
        bytes = Array(bytes[..<cutIndex])
        bytes.append(0x0A)
        return Data(bytes)
    }

    private static func singleLine(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }

    private static func formatUTCTimestamp(_ date: Date) -> String {
        let interval = date.timeIntervalSince1970
        let wholeSeconds = floor(interval)
        let millis = max(0, min(999, Int(((interval - wholeSeconds) * 1000.0).rounded(.down))))
        var timeValue = time_t(wholeSeconds)
        var utcTime: tm = .init()
        Darwin.gmtime_r(&timeValue, &utcTime)
        let year = Int(utcTime.tm_year) + 1900
        let month = Int(utcTime.tm_mon) + 1
        let day = Int(utcTime.tm_mday)
        let hour = Int(utcTime.tm_hour)
        let minute = Int(utcTime.tm_min)
        let second = Int(utcTime.tm_sec)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
            year, month, day, hour, minute, second, millis
        )
    }

    private static func writeAll(_ data: Data, to fd: Int32) -> Int {
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return 0 }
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
            return offset
        }
    }
}
