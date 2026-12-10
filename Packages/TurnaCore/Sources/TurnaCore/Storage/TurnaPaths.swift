import Foundation

public struct TurnaPaths: Sendable, Equatable {
    public let applicationSupportDir: URL
    public let accountsFileURL: URL
    public let stateFileURL: URL
    public let locksDirURL: URL
    public let updatesDirURL: URL
    public let cachesDirURL: URL
    public let codexProbesDirURL: URL
    public let logsDirURL: URL
    public let currentLogFileURL: URL
    public let rotatedLogFileURL: URL

    public init(
        applicationSupportDir: URL,
        cachesDirURL: URL,
        logsDirURL: URL
    ) {
        let appSupport = applicationSupportDir.standardizedFileURL
        let caches = cachesDirURL.standardizedFileURL
        let logs = logsDirURL.standardizedFileURL

        self.applicationSupportDir = appSupport
        self.accountsFileURL = appSupport.appendingPathComponent("accounts.json", isDirectory: false)
        self.stateFileURL = appSupport.appendingPathComponent("state.json", isDirectory: false)
        self.locksDirURL = appSupport.appendingPathComponent("locks", isDirectory: true)
        self.updatesDirURL = appSupport.appendingPathComponent("Updates", isDirectory: true)
        self.cachesDirURL = caches
        self.codexProbesDirURL = caches.appendingPathComponent("probe-codex", isDirectory: true)
        self.logsDirURL = logs
        self.currentLogFileURL = logs.appendingPathComponent("turna.log", isDirectory: false)
        self.rotatedLogFileURL = logs.appendingPathComponent("turna.log.1", isDirectory: false)
    }

    public static func live(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> TurnaPaths {
        let libraryDir = homeDirectory.standardizedFileURL
            .appendingPathComponent("Library", isDirectory: true)
        let applicationSupportDir = libraryDir
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Turna", isDirectory: true)
        let cachesDirURL = libraryDir
            .appendingPathComponent("Caches", isDirectory: true)
            .appendingPathComponent("Turna", isDirectory: true)
        let logsDirURL = libraryDir
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("Turna", isDirectory: true)

        return TurnaPaths(
            applicationSupportDir: applicationSupportDir,
            cachesDirURL: cachesDirURL,
            logsDirURL: logsDirURL
        )
    }

    public static func sandbox(rootDirectory: URL) -> TurnaPaths {
        let root = rootDirectory.standardizedFileURL
        return TurnaPaths(
            applicationSupportDir: root.appendingPathComponent("ApplicationSupport", isDirectory: true),
            cachesDirURL: root.appendingPathComponent("Caches", isDirectory: true),
            logsDirURL: root.appendingPathComponent("Logs", isDirectory: true)
        )
    }
}
