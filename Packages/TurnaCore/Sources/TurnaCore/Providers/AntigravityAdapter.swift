import CryptoKit
import Darwin
import Foundation

// MARK: - Environment & Constants

public struct AntigravityEnvironment: Sendable, Equatable {
    public let homeDirectory: URL
    public let turnaPaths: TurnaPaths
    public let agyOAuthTokenURL: URL
    public let legacyAgyOAuthTokenURL: URL
    public let googleAccountsURL: URL
    public let oauthCredsURL: URL
    public let jetskiStandaloneOAuthTokenURL: URL
    public let storageJSONURL: URL
    public let antigravityToolsDirURL: URL
    public let oauthClientConfigFileURL: URL
    public let agyMetadataSearchPaths: [URL]

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        turnaPaths: TurnaPaths? = nil,
        agyOAuthTokenURL: URL? = nil,
        googleAccountsURL: URL? = nil,
        oauthCredsURL: URL? = nil,
        storageJSONURL: URL? = nil,
        antigravityToolsDirURL: URL? = nil,
        oauthClientConfigFileURL: URL? = nil,
        agyMetadataSearchPaths: [URL]? = nil,
        jetskiStandaloneOAuthTokenURL: URL? = nil,
        legacyAgyOAuthTokenURL: URL? = nil
    ) {
        let normalizedHome = homeDirectory.standardizedFileURL
        let resolvedTurnaPaths = turnaPaths ?? TurnaPaths.live(homeDirectory: normalizedHome)
        let geminiDir = normalizedHome.appendingPathComponent(".gemini", isDirectory: true)

        self.homeDirectory = normalizedHome
        self.turnaPaths = resolvedTurnaPaths
        self.agyOAuthTokenURL = (
            agyOAuthTokenURL
                ?? geminiDir
                .appendingPathComponent("antigravity-cli", isDirectory: true)
                .appendingPathComponent("antigravity-oauth-token", isDirectory: false)
        ).standardizedFileURL
        self.legacyAgyOAuthTokenURL = (
            legacyAgyOAuthTokenURL
                ?? geminiDir
                .appendingPathComponent("antigravity", isDirectory: true)
                .appendingPathComponent("antigravity-oauth-token", isDirectory: false)
        ).standardizedFileURL
        self.googleAccountsURL = (
            googleAccountsURL
                ?? geminiDir.appendingPathComponent("google_accounts.json", isDirectory: false)
        ).standardizedFileURL
        self.oauthCredsURL = (
            oauthCredsURL
                ?? geminiDir.appendingPathComponent("oauth_creds.json", isDirectory: false)
        ).standardizedFileURL
        self.jetskiStandaloneOAuthTokenURL = (
            jetskiStandaloneOAuthTokenURL
                ?? geminiDir.appendingPathComponent("jetski-standalone-oauth-token", isDirectory: false)
        ).standardizedFileURL
        self.storageJSONURL = (
            storageJSONURL
                ?? Self.resolveDefaultStorageJSONURL(homeDirectory: normalizedHome)
        ).standardizedFileURL
        self.antigravityToolsDirURL = (
            antigravityToolsDirURL
                ?? normalizedHome.appendingPathComponent(".antigravity_tools", isDirectory: true)
        ).standardizedFileURL
        self.oauthClientConfigFileURL = (
            oauthClientConfigFileURL
                ?? resolvedTurnaPaths.applicationSupportDir
                .appendingPathComponent("antigravity-oauth-clients.json", isDirectory: false)
        ).standardizedFileURL
        self.agyMetadataSearchPaths = (
            agyMetadataSearchPaths
                ?? [
                    geminiDir
                        .appendingPathComponent("antigravity-cli", isDirectory: true)
                        .appendingPathComponent("version.json", isDirectory: false),
                    geminiDir
                        .appendingPathComponent("antigravity-cli", isDirectory: true)
                        .appendingPathComponent("package.json", isDirectory: false),
                    URL(fileURLWithPath: "/opt/homebrew/lib/node_modules/@google/antigravity-cli/package.json", isDirectory: false),
                    URL(fileURLWithPath: "/usr/local/lib/node_modules/@google/antigravity-cli/package.json", isDirectory: false),
                ]
        ).map(\.standardizedFileURL)
    }

    /// Keyring-backed unified session flag file (`~/.gemini/antigravity-unified-session`) created by `agy`
    /// when its active credential slot is macOS Keychain `gemini/antigravity-unified`.
    public var agyKeyringUnifiedSessionFlagURL: URL {
        homeDirectory
            .appendingPathComponent(".gemini", isDirectory: true)
            .appendingPathComponent("antigravity-unified-session", isDirectory: false)
            .standardizedFileURL
    }

    /// Unified-auth file-backed `agy` token path (`<agyOAuthTokenURL>-unified`), used when
    /// `agy`'s slotted token storage has an active unified session.
    public var agyUnifiedOAuthTokenURL: URL {
        URL(fileURLWithPath: agyOAuthTokenURL.path + "-unified", isDirectory: false).standardizedFileURL
    }

    /// Session flag file (`<agyOAuthTokenURL>-unified-session`) created by `agy` when its active
    /// credential slot is `gemini/antigravity-unified` / `antigravity-oauth-token-unified`.
    public var agyUnifiedSessionFlagURL: URL {
        URL(fileURLWithPath: agyOAuthTokenURL.path + "-unified-session", isDirectory: false).standardizedFileURL
    }

    /// All unified session flag file paths checked by `agy`, deduplicated by standardized path while preserving order.
    public var agyUnifiedSessionFlagURLs: [URL] {
        Self.deduplicatedURLs([
            agyKeyringUnifiedSessionFlagURL,
            agyUnifiedSessionFlagURL,
        ])
    }

    /// All unified-slot disk artifacts (session flag files and file-backed unified OAuth token),
    /// deduplicated by standardized path while preserving order.
    public var agyUnifiedArtifactURLs: [URL] {
        Self.deduplicatedURLs([
            agyKeyringUnifiedSessionFlagURL,
            agyUnifiedSessionFlagURL,
            agyUnifiedOAuthTokenURL,
        ])
    }

    /// Returns `true` if any `agy` unified session flag file currently exists on disk.
    public var hasActiveUnifiedSessionFlag: Bool {
        agyUnifiedSessionFlagURLs.contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func deduplicatedURLs(_ urls: [URL]) -> [URL] {
        var seen: Set<String> = []
        var result: [URL] = []
        result.reserveCapacity(urls.count)
        for url in urls {
            let normalized = url.standardizedFileURL
            if seen.insert(normalized.path).inserted {
                result.append(normalized)
            }
        }
        return result
    }

    public static func live(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> AntigravityEnvironment {
        AntigravityEnvironment(homeDirectory: homeDirectory)
    }

    public static func sandbox(rootDirectory: URL) -> AntigravityEnvironment {
        let root = rootDirectory.standardizedFileURL
        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna", isDirectory: true))
        return AntigravityEnvironment(
            homeDirectory: fakeHome,
            turnaPaths: paths,
            agyMetadataSearchPaths: [
                fakeHome
                    .appendingPathComponent(".gemini", isDirectory: true)
                    .appendingPathComponent("antigravity-cli", isDirectory: true)
                    .appendingPathComponent("version.json", isDirectory: false),
            ]
        )
    }

    private static func resolveDefaultStorageJSONURL(homeDirectory: URL) -> URL {
        let appSupport = homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
        let folderCandidates = ["Antigravity", "antigravity"]
        let fm = FileManager.default

        func folderMatchesActualCase(_ dirURL: URL, expectedName: String) -> Bool {
            guard fm.fileExists(atPath: dirURL.path) else { return false }
            if let actualName = try? dirURL.resourceValues(forKeys: [.nameKey]).name {
                return actualName == expectedName
            }
            return true
        }

        for folder in folderCandidates {
            let candidateDir = appSupport.appendingPathComponent(folder, isDirectory: true)
            let candidateFile = candidateDir
                .appendingPathComponent("User", isDirectory: true)
                .appendingPathComponent("globalStorage", isDirectory: true)
                .appendingPathComponent("storage.json", isDirectory: false)
            if folderMatchesActualCase(candidateDir, expectedName: folder),
               fm.fileExists(atPath: candidateFile.path)
            {
                return candidateFile
            }
        }

        for folder in folderCandidates {
            let candidateDir = appSupport.appendingPathComponent(folder, isDirectory: true)
            if folderMatchesActualCase(candidateDir, expectedName: folder) {
                return candidateDir
                    .appendingPathComponent("User", isDirectory: true)
                    .appendingPathComponent("globalStorage", isDirectory: true)
                    .appendingPathComponent("storage.json", isDirectory: false)
            }
        }

        return appSupport
            .appendingPathComponent("Antigravity", isDirectory: true)
            .appendingPathComponent("User", isDirectory: true)
            .appendingPathComponent("globalStorage", isDirectory: true)
            .appendingPathComponent("storage.json", isDirectory: false)
    }
}

public enum AntigravityProtocolConstants: Sendable {
    public static let googleAuthorizationEndpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    public static let googleTokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    public static let googleUserInfoEndpoint = URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!

    public static let cloudCodeEndpoints: [URL] = [
        URL(string: "https://daily-cloudcode-pa.googleapis.com")!,
        URL(string: "https://daily-cloudcode-pa.sandbox.googleapis.com")!,
        URL(string: "https://cloudcode-pa.googleapis.com")!,
    ]

    public static let cloudCodeQuotaEndpoints: [URL] = [
        URL(string: "https://daily-cloudcode-pa.googleapis.com")!,
        URL(string: "https://daily-cloudcode-pa.sandbox.googleapis.com")!,
    ]

    public static let loadCodeAssistPath = "/v1internal:loadCodeAssist"
    public static let retrieveUserQuotaSummaryPath = "/v1internal:retrieveUserQuotaSummary"
    public static let fetchAvailableModelsPath = "/v1internal:fetchAvailableModels"

    #if arch(arm64)
    public static let hubArch = "arm64"
    #else
    public static let hubArch = "amd64"
    #endif

    public static let defaultHubVersion = "2.34.0"
    public static let defaultHubChangelist = "1026637980"
    public static let defaultHubUserAgent = "antigravity/hub/\(defaultHubVersion) (aidev_client; os_type=darwin; arch=\(hubArch); cl=\(defaultHubChangelist))"
    public static let defaultCodeAssistCacheTTL: TimeInterval = 21_600 // 6h
    public static let defaultStickyFallbackDuration: TimeInterval = 720 // 12m
    public static let defaultPreExpiryLeadTime: TimeInterval = 600 // 10m

    public static let defaultScopes: [String] = [
        "openid",
        "https://www.googleapis.com/auth/cloud-platform",
        "https://www.googleapis.com/auth/userinfo.email",
        "https://www.googleapis.com/auth/userinfo.profile",
        "https://www.googleapis.com/auth/cclog",
        "https://www.googleapis.com/auth/experimentsandconfigs",
        "https://www.googleapis.com/auth/aicode",
    ]

    public static let storageDeviceProfileKeys: [String] = [
        "telemetry.machineId",
        "telemetry.macMachineId",
        "telemetry.devDeviceId",
        "telemetry.sqmId",
        "storage.serviceMachineId",
    ]
}

// MARK: - OAuth Client Config & Providers

public struct AntigravityOAuthClientConfig: Codable, Equatable, Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let clientKey: AntigravityOAuthClientKey
    public let clientID: String
    public let clientSecret: String
    public let scopes: [String]

    public init(
        clientKey: AntigravityOAuthClientKey,
        clientID: String,
        clientSecret: String,
        scopes: [String] = AntigravityProtocolConstants.defaultScopes
    ) {
        self.clientKey = clientKey
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.scopes = scopes
    }

    public var description: String {
        "AntigravityOAuthClientConfig(clientKey: \(clientKey.rawValue), clientID: \(clientID), clientSecret: <REDACTED>, scopes: \(scopes))"
    }

    public var debugDescription: String {
        description
    }
}

public protocol AntigravityOAuthClientProviding: Sendable {
    func clientConfig(for key: AntigravityOAuthClientKey) async throws -> AntigravityOAuthClientConfig?
}

public struct InMemoryAntigravityOAuthClientProvider: AntigravityOAuthClientProviding, Sendable {
    private let configs: [AntigravityOAuthClientKey: AntigravityOAuthClientConfig]

    public init(configs: [AntigravityOAuthClientKey: AntigravityOAuthClientConfig] = [:]) {
        self.configs = configs
    }

    public init(_ list: [AntigravityOAuthClientConfig]) {
        var map: [AntigravityOAuthClientKey: AntigravityOAuthClientConfig] = [:]
        for config in list {
            map[config.clientKey] = config
        }
        self.configs = map
    }

    public func clientConfig(for key: AntigravityOAuthClientKey) async throws -> AntigravityOAuthClientConfig? {
        configs[key]
    }
}

public extension AntigravityOAuthClientKey {
    var keychainSlotID: String {
        "oauth-client.\(rawValue)"
    }
}

/// Loads Antigravity OAuth client configurations with explicit priority:
/// 1. `injected` registry (explicit programmatic/test overrides)
/// 2. Turna Keychain (`keychainStore`, user-saved / imported / migrated credentials)
/// 3. `TURNA_ANTIGRAVITY_*` environment variables (read-only fallback)
/// 4. Legacy local `antigravity-oauth-clients.json` (`localConfigFileURL`, read-only fallback)
///
/// Keychain takes precedence over environment variables so edits saved in Turna immediately take effect.
public struct CompositeAntigravityOAuthClientProvider: AntigravityOAuthClientProviding, Sendable {
    private let injected: [AntigravityOAuthClientKey: AntigravityOAuthClientConfig]
    private let keychainStore: (any KeychainStoring)?
    private let environmentVariables: [String: String]
    private let localConfigFileURL: URL?

    public init(
        injected: [AntigravityOAuthClientKey: AntigravityOAuthClientConfig] = [:],
        keychainStore: (any KeychainStoring)? = nil,
        environmentVariables: [String: String] = ProcessInfo.processInfo.environment,
        localConfigFileURL: URL? = nil
    ) {
        self.injected = injected
        self.keychainStore = keychainStore
        self.environmentVariables = environmentVariables
        self.localConfigFileURL = localConfigFileURL?.standardizedFileURL
    }

    public func clientConfig(for key: AntigravityOAuthClientKey) async throws -> AntigravityOAuthClientConfig? {
        if let direct = injected[key], !direct.clientID.isEmpty, !direct.clientSecret.isEmpty {
            return direct
        }

        if let keychainStore,
           let stored = try? await keychainStore.readCredentials(slotID: key.keychainSlotID),
           case let .antigravityOAuthClient(config) = stored,
           !config.clientID.isEmpty,
           !config.clientSecret.isEmpty
        {
            return config
        }

        if let fromEnv = loadFromEnvironment(for: key) {
            return fromEnv
        }

        if let localConfigFileURL, let fromFile = loadFromLocalFile(at: localConfigFileURL, for: key) {
            return fromFile
        }

        return nil
    }

    private func loadFromEnvironment(for key: AntigravityOAuthClientKey) -> AntigravityOAuthClientConfig? {
        let prefix: String
        switch key {
        case .enterprise:
            prefix = "TURNA_ANTIGRAVITY_ENTERPRISE"
        case .gcp:
            prefix = "TURNA_ANTIGRAVITY_GCP"
        }

        guard let clientID = nonEmpty(environmentVariables["\(prefix)_CLIENT_ID"]),
              let clientSecret = nonEmpty(environmentVariables["\(prefix)_CLIENT_SECRET"])
        else {
            return nil
        }

        let scopes: [String]
        if let rawScopes = nonEmpty(environmentVariables["\(prefix)_SCOPES"]) {
            let parsed = rawScopes
                .split(whereSeparator: { $0 == " " || $0 == "," })
                .map(String.init)
                .filter { !$0.isEmpty }
            scopes = parsed.isEmpty ? AntigravityProtocolConstants.defaultScopes : parsed
        } else {
            scopes = AntigravityProtocolConstants.defaultScopes
        }

        return AntigravityOAuthClientConfig(
            clientKey: key,
            clientID: clientID,
            clientSecret: clientSecret,
            scopes: scopes
        )
    }

    private func loadFromLocalFile(at url: URL, for key: AntigravityOAuthClientKey) -> AntigravityOAuthClientConfig? {
        guard let data = try? Data(contentsOf: url),
              let rawObject = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
        else {
            return nil
        }

        return Self.parseConfig(from: rawObject, for: key)
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    internal static func parseConfig(
        from rawObject: [String: Any],
        for key: AntigravityOAuthClientKey
    ) -> AntigravityOAuthClientConfig? {
        let candidates: [Any?] = [
            rawObject[key.rawValue],
            key == .enterprise ? rawObject["enterprise"] : rawObject["gcp"],
            key == .enterprise ? rawObject["consumer"] : nil,
        ]

        func trimmedNonEmpty(_ value: String?) -> String? {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }

        for candidate in candidates {
            guard let dict = candidate as? [String: Any] else { continue }
            let clientID = trimmedNonEmpty(dict["clientID"] as? String)
                ?? trimmedNonEmpty(dict["client_id"] as? String)
            let clientSecret = trimmedNonEmpty(dict["clientSecret"] as? String)
                ?? trimmedNonEmpty(dict["client_secret"] as? String)
            guard let clientID, let clientSecret else { continue }

            let scopes: [String]
            if let array = dict["scopes"] as? [String], !array.isEmpty {
                scopes = array
            } else if let scopeString = trimmedNonEmpty(dict["scope"] as? String) {
                let parsed = scopeString.split(whereSeparator: \.isWhitespace).map(String.init)
                scopes = parsed.isEmpty ? AntigravityProtocolConstants.defaultScopes : parsed
            } else {
                scopes = AntigravityProtocolConstants.defaultScopes
            }

            return AntigravityOAuthClientConfig(
                clientKey: key,
                clientID: clientID,
                clientSecret: clientSecret,
                scopes: scopes
            )
        }

        return nil
    }
}

/// Manages encrypted macOS Keychain persistence, JSON file import, and legacy env/file migration
/// for Antigravity OAuth client configurations. Never writes plaintext secrets to disk.
public struct AntigravityOAuthClientConfigStore: Sendable {
    private let keychainStore: any KeychainStoring
    public let legacyConfigFileURL: URL?
    private let environmentVariables: [String: String]

    public init(
        keychainStore: any KeychainStoring = SystemKeychainStore(),
        legacyConfigFileURL: URL? = AntigravityEnvironment.live().oauthClientConfigFileURL,
        environmentVariables: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.keychainStore = keychainStore
        self.legacyConfigFileURL = legacyConfigFileURL?.standardizedFileURL
        self.environmentVariables = environmentVariables
    }

    public func configuredChannels() async -> Set<AntigravityOAuthClientKey> {
        var result: Set<AntigravityOAuthClientKey> = []
        let rawLegacyObject = readLegacyFileObject()
        for key in AntigravityOAuthClientKey.allCases {
            if await readFromKeychain(for: key) != nil {
                result.insert(key)
                continue
            }
            if environmentConfig(for: key) != nil {
                result.insert(key)
                continue
            }
            if let rawLegacyObject,
               CompositeAntigravityOAuthClientProvider.parseConfig(from: rawLegacyObject, for: key) != nil
            {
                result.insert(key)
            }
        }
        return result
    }

    public func save(_ config: AntigravityOAuthClientConfig) async throws {
        let trimmedID = config.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = config.clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty, !trimmedSecret.isEmpty else {
            throw AntigravityOAuthError.invalidClientConfig(
                "Both Client ID and Client Secret are required."
            )
        }

        let normalized = AntigravityOAuthClientConfig(
            clientKey: config.clientKey,
            clientID: trimmedID,
            clientSecret: trimmedSecret,
            scopes: config.scopes.isEmpty ? AntigravityProtocolConstants.defaultScopes : config.scopes
        )
        try await keychainStore.writeCredentials(
            .antigravityOAuthClient(normalized),
            slotID: normalized.clientKey.keychainSlotID
        )
    }

    public func remove(channel key: AntigravityOAuthClientKey) async throws {
        try await keychainStore.deleteCredentials(slotID: key.keychainSlotID)
    }

    @discardableResult
    public func importFromFile(at sourceURL: URL) async throws -> Set<AntigravityOAuthClientKey> {
        let data: Data
        do {
            data = try Data(contentsOf: sourceURL.standardizedFileURL)
        } catch {
            throw AntigravityOAuthError.invalidClientConfig(
                "Could not read the selected OAuth client configuration file."
            )
        }

        guard let rawObject = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            throw AntigravityOAuthError.invalidClientConfig(
                "Selected file is not a valid JSON object."
            )
        }

        var imported: Set<AntigravityOAuthClientKey> = []
        for key in AntigravityOAuthClientKey.allCases {
            guard let parsed = CompositeAntigravityOAuthClientProvider.parseConfig(from: rawObject, for: key) else {
                continue
            }
            try await save(parsed)
            imported.insert(key)
        }

        guard !imported.isEmpty else {
            throw AntigravityOAuthError.invalidClientConfig(
                "No valid 'antigravity_enterprise' or 'antigravity_gcp' client entries were found."
            )
        }

        return imported
    }

    /// Migrates OAuth client credentials from environment variables or a legacy local JSON file
    /// into encrypted macOS Keychain storage (never writing plaintext secrets to disk),
    /// and securely deletes any migrated legacy plaintext JSON file once persisted in Keychain.
    @discardableResult
    public func migrateToKeychainIfNeeded() async throws -> Set<AntigravityOAuthClientKey> {
        var migrated: Set<AntigravityOAuthClientKey> = []
        let rawLegacyObject = readLegacyFileObject()
        var legacyFileConfigs: [AntigravityOAuthClientKey: AntigravityOAuthClientConfig] = [:]
        if let rawLegacyObject {
            for key in AntigravityOAuthClientKey.allCases {
                if let parsed = CompositeAntigravityOAuthClientProvider.parseConfig(from: rawLegacyObject, for: key) {
                    legacyFileConfigs[key] = parsed
                }
            }
        }

        for key in AntigravityOAuthClientKey.allCases {
            if await readFromKeychain(for: key) != nil {
                continue
            }
            let candidate = environmentConfig(for: key) ?? legacyFileConfigs[key]
            guard let candidate else {
                continue
            }
            try await save(candidate)
            migrated.insert(key)
        }

        if let legacyConfigFileURL, !legacyFileConfigs.isEmpty {
            var allLegacyConfigsPersistedInKeychain = true
            for (key, fileConfig) in legacyFileConfigs {
                guard let stored = await readFromKeychain(for: key),
                      stored.clientID == fileConfig.clientID,
                      stored.clientSecret == fileConfig.clientSecret
                else {
                    allLegacyConfigsPersistedInKeychain = false
                    break
                }
            }
            if allLegacyConfigsPersistedInKeychain {
                secureDeleteLegacyFileIfRegular(at: legacyConfigFileURL)
            }
        }

        return migrated
    }

    private func secureDeleteLegacyFileIfRegular(at url: URL) {
        let path = url.standardizedFileURL.path
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG
        else {
            return
        }

        let fileSize = Int(st.st_size)
        if fileSize > 0 {
            let fd = Darwin.open(path, O_WRONLY | O_NOFOLLOW)
            if fd >= 0 {
                let zeroChunk = [UInt8](repeating: 0, count: min(fileSize, 4096))
                var remaining = fileSize
                zeroChunk.withUnsafeBytes { rawBuffer in
                    guard let base = rawBuffer.baseAddress else { return }
                    while remaining > 0 {
                        let count = min(remaining, zeroChunk.count)
                        let written = Darwin.write(fd, base, count)
                        if written <= 0 { break }
                        remaining -= written
                    }
                }
                _ = Darwin.fsync(fd)
                _ = Darwin.close(fd)
            }
        }

        _ = Darwin.unlink(path)
    }

    private func readFromKeychain(for key: AntigravityOAuthClientKey) async -> AntigravityOAuthClientConfig? {
        guard let stored = try? await keychainStore.readCredentials(slotID: key.keychainSlotID),
              case let .antigravityOAuthClient(config) = stored,
              !config.clientID.isEmpty,
              !config.clientSecret.isEmpty
        else {
            return nil
        }
        return config
    }

    private func environmentConfig(for key: AntigravityOAuthClientKey) -> AntigravityOAuthClientConfig? {
        let prefix = key == .enterprise ? "TURNA_ANTIGRAVITY_ENTERPRISE" : "TURNA_ANTIGRAVITY_GCP"
        guard let clientID = environmentVariables["\(prefix)_CLIENT_ID"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !clientID.isEmpty,
              let clientSecret = environmentVariables["\(prefix)_CLIENT_SECRET"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !clientSecret.isEmpty
        else {
            return nil
        }

        let scopes: [String]
        if let rawScopes = environmentVariables["\(prefix)_SCOPES"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawScopes.isEmpty
        {
            let parsed = rawScopes
                .split(whereSeparator: { $0 == " " || $0 == "," })
                .map(String.init)
                .filter { !$0.isEmpty }
            scopes = parsed.isEmpty ? AntigravityProtocolConstants.defaultScopes : parsed
        } else {
            scopes = AntigravityProtocolConstants.defaultScopes
        }

        return AntigravityOAuthClientConfig(
            clientKey: key,
            clientID: clientID,
            clientSecret: clientSecret,
            scopes: scopes
        )
    }

    private func readLegacyFileObject() -> [String: Any]? {
        guard let legacyConfigFileURL,
              let data = try? Data(contentsOf: legacyConfigFileURL),
              let object = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
        else {
            return nil
        }
        return object
    }
}

// MARK: - OAuth PKCE S256 Loopback Helper

public enum AntigravityOAuthError: Error, LocalizedError, Equatable, Sendable {
    case missingClientConfig(AntigravityOAuthClientKey)
    case invalidClientConfig(String)
    case loopbackSocketFailure(operation: String, errnoCode: Int32)
    case loopbackTimedOut(timeoutSeconds: TimeInterval)
    case loopbackCancelled
    case invalidCallback(String)
    case stateMismatch
    case authorizationDenied(code: String, description: String?)
    case tokenExchangeFailed(statusCode: Int, errorCode: String?, message: String)
    case userInfoFailed(statusCode: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case let .missingClientConfig(key):
            let envPrefix = key == .enterprise ? "TURNA_ANTIGRAVITY_ENTERPRISE" : "TURNA_ANTIGRAVITY_GCP"
            return "Missing OAuth client configuration for Antigravity channel '\(key.rawValue)'. Configure it in Turna's Antigravity settings (stored securely in macOS Keychain) or set \(envPrefix)_CLIENT_ID and \(envPrefix)_CLIENT_SECRET."
        case let .invalidClientConfig(reason):
            return "Invalid Antigravity OAuth client configuration: \(reason)"
        case let .loopbackSocketFailure(operation, errnoCode):
            return "Loopback OAuth listener failed during \(operation) (errno \(errnoCode))."
        case let .loopbackTimedOut(timeoutSeconds):
            return "Timed out waiting for Google OAuth loopback callback after \(Int(timeoutSeconds))s."
        case .loopbackCancelled:
            return "Google OAuth loopback authorization was cancelled."
        case let .invalidCallback(reason):
            return "Invalid Google OAuth loopback callback: \(reason)"
        case .stateMismatch:
            return "Google OAuth callback state parameter did not match the issued session nonce."
        case let .authorizationDenied(code, description):
            if let description, !description.isEmpty {
                return "Google OAuth authorization denied (\(code)): \(description)"
            }
            return "Google OAuth authorization denied (\(code))."
        case let .tokenExchangeFailed(statusCode, errorCode, message):
            let codeSuffix = errorCode.map { " [\($0)]" } ?? ""
            return "Google OAuth token exchange failed (HTTP \(statusCode))\(codeSuffix): \(message)"
        case let .userInfoFailed(statusCode, message):
            return "Google userinfo request failed (HTTP \(statusCode)): \(message)"
        }
    }
}

public struct AntigravityPKCEAuthorizationSession: Equatable, Sendable {
    public let clientKey: AntigravityOAuthClientKey
    public let state: String
    public let codeVerifier: String
    public let codeChallenge: String
    public let redirectURI: URL
    public let authorizationURL: URL

    public init(
        clientKey: AntigravityOAuthClientKey,
        state: String,
        codeVerifier: String,
        codeChallenge: String,
        redirectURI: URL,
        authorizationURL: URL
    ) {
        self.clientKey = clientKey
        self.state = state
        self.codeVerifier = codeVerifier
        self.codeChallenge = codeChallenge
        self.redirectURI = redirectURI
        self.authorizationURL = authorizationURL
    }
}

public struct AntigravityUserInfo: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let email: String
    public let name: String?
    public let verifiedEmail: Bool?

    public init(
        id: String,
        email: String,
        name: String? = nil,
        verifiedEmail: Bool? = nil
    ) {
        self.id = id
        self.email = email
        self.name = name
        self.verifiedEmail = verifiedEmail
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case email
        case name
        case verifiedEmail = "verified_email"
    }
}

public typealias AntigravityOAuthUserInfo = AntigravityUserInfo

public struct AntigravityOAuthAuthorizationResult: Equatable, Sendable {
    public let clientKey: AntigravityOAuthClientKey
    public let credentials: AntigravityOAuthCredentials
    public let userInfo: AntigravityUserInfo

    public init(
        clientKey: AntigravityOAuthClientKey,
        credentials: AntigravityOAuthCredentials,
        userInfo: AntigravityUserInfo
    ) {
        self.clientKey = clientKey
        self.credentials = credentials
        self.userInfo = userInfo
    }
}

/// Google OAuth 2.0 PKCE S256 loopback authorization helper.
/// Only triggered by explicit caller invocation; never starts background listeners automatically.
public struct AntigravityOAuthHelper: Sendable {
    private let httpTransport: any HTTPTransport
    private let clock: @Sendable () -> Date

    public init(
        httpTransport: any HTTPTransport = URLSessionHTTPTransport(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.httpTransport = httpTransport
        self.clock = clock
    }

    /// Computes RFC 7636 PKCE S256 code_challenge: `BASE64URL(SHA256(ASCII(verifier)))`.
    public static func codeChallengeS256(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    /// Generates a cryptographically random URL-safe base64url token.
    public static func generateRandomBase64URL(byteCount: Int = 32) -> String {
        let count = max(16, byteCount)
        var bytes = [UInt8](repeating: 0, count: count)
        var generator = SystemRandomNumberGenerator()
        for idx in 0..<count {
            bytes[idx] = UInt8.random(in: 0...255, using: &generator)
        }
        return base64URLEncode(Data(bytes))
    }

    public func makeAuthorizationSession(
        clientConfig: AntigravityOAuthClientConfig,
        redirectPort: UInt16,
        state: String? = nil,
        codeVerifier: String? = nil
    ) throws -> AntigravityPKCEAuthorizationSession {
        let resolvedState = state ?? Self.generateRandomBase64URL(byteCount: 24)
        let resolvedVerifier = codeVerifier ?? Self.generateRandomBase64URL(byteCount: 48)
        let challenge = Self.codeChallengeS256(for: resolvedVerifier)
        let redirectURI = URL(string: "http://127.0.0.1:\(redirectPort)/callback")!

        guard var components = URLComponents(
            url: AntigravityProtocolConstants.googleAuthorizationEndpoint,
            resolvingAgainstBaseURL: false
        ) else {
            throw AntigravityOAuthError.invalidCallback("Failed to construct Google authorization URL.")
        }

        let scopeString = clientConfig.scopes.joined(separator: " ")
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientConfig.clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI.absoluteString),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopeString),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "include_granted_scopes", value: "true"),
            URLQueryItem(name: "state", value: resolvedState),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]

        guard let authURL = components.url else {
            throw AntigravityOAuthError.invalidCallback("Failed to finalize Google authorization URL.")
        }

        return AntigravityPKCEAuthorizationSession(
            clientKey: clientConfig.clientKey,
            state: resolvedState,
            codeVerifier: resolvedVerifier,
            codeChallenge: challenge,
            redirectURI: redirectURI,
            authorizationURL: authURL
        )
    }

    /// Validates a loopback callback URL (e.g. `http://127.0.0.1:54321/callback?code=...&state=...`)
    /// and extracts the authorization code.
    public func parseCallbackURL(_ callbackURL: URL, expectedState: String) throws -> String {
        guard let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
            throw AntigravityOAuthError.invalidCallback("Malformed callback URL.")
        }
        guard components.path == "/callback" else {
            throw AntigravityOAuthError.invalidCallback("Unexpected callback path '\(components.path)'.")
        }

        let items = components.queryItems ?? []
        let queryMap = Dictionary(
            items.compactMap { item -> (String, String)? in
                guard let value = item.value else { return nil }
                return (item.name, value)
            },
            uniquingKeysWith: { _, latest in latest }
        )

        if let errorCode = queryMap["error"], !errorCode.isEmpty {
            throw AntigravityOAuthError.authorizationDenied(
                code: errorCode,
                description: queryMap["error_description"]
            )
        }

        guard let returnedState = queryMap["state"], returnedState == expectedState else {
            throw AntigravityOAuthError.stateMismatch
        }

        guard let code = queryMap["code"], !code.isEmpty else {
            throw AntigravityOAuthError.invalidCallback("Missing authorization code in callback query.")
        }

        return code
    }

    public func exchangeAuthorizationCode(
        _ code: String,
        session: AntigravityPKCEAuthorizationSession,
        clientConfig: AntigravityOAuthClientConfig,
        now: Date? = nil
    ) async throws -> AntigravityOAuthCredentials {
        let timestamp = now ?? clock()
        let formBody = AntigravityFormEncoding.encode([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("client_id", clientConfig.clientID),
            ("client_secret", clientConfig.clientSecret),
            ("redirect_uri", session.redirectURI.absoluteString),
            ("code_verifier", session.codeVerifier),
        ])

        let request = HTTPRequest(
            url: AntigravityProtocolConstants.googleTokenEndpoint,
            method: .post,
            headers: [
                "Content-Type": "application/x-www-form-urlencoded",
                "Accept": "application/json",
            ],
            body: formBody,
            timeoutSeconds: 15.0
        )

        let response = try await httpTransport.send(request)
        guard (200...299).contains(response.statusCode) else {
            let parsedError = AntigravityJSONHelpers.parseOAuthError(from: response.body)
            throw AntigravityOAuthError.tokenExchangeFailed(
                statusCode: response.statusCode,
                errorCode: parsedError.error,
                message: parsedError.description ?? "Token exchange failed."
            )
        }

        try AntigravityAdapter.guardAgainstCaptivePortalHTML(headers: response.headers, body: response.body)

        guard let tokenResponse = try? JSONDecoder().decode(GoogleTokenResponse.self, from: response.body),
              !tokenResponse.accessToken.isEmpty
        else {
            throw AntigravityOAuthError.tokenExchangeFailed(
                statusCode: response.statusCode,
                errorCode: nil,
                message: "Unable to decode Google token exchange response."
            )
        }

        guard let refreshToken = tokenResponse.refreshToken, !refreshToken.isEmpty else {
            throw AntigravityOAuthError.tokenExchangeFailed(
                statusCode: response.statusCode,
                errorCode: nil,
                message: "Google token exchange did not return a refresh_token."
            )
        }

        let expiresAt = tokenResponse.expiresIn.map { timestamp.addingTimeInterval(TimeInterval($0)) }
        return AntigravityOAuthCredentials(
            accessToken: tokenResponse.accessToken,
            refreshToken: refreshToken,
            idToken: tokenResponse.idToken,
            tokenType: tokenResponse.tokenType ?? "Bearer",
            scope: tokenResponse.scope ?? clientConfig.scopes.joined(separator: " "),
            expiresAt: expiresAt,
            oauthClientKey: clientConfig.clientKey.rawValue
        )
    }

    public func fetchUserInfo(accessToken: String) async throws -> AntigravityUserInfo {
        let request = HTTPRequest(
            url: AntigravityProtocolConstants.googleUserInfoEndpoint,
            method: .get,
            headers: [
                "Authorization": "Bearer \(accessToken)",
                "Accept": "application/json",
            ],
            body: nil,
            timeoutSeconds: 15.0
        )

        let response = try await httpTransport.send(request)
        guard (200...299).contains(response.statusCode) else {
            throw AntigravityOAuthError.userInfoFailed(
                statusCode: response.statusCode,
                message: "Google userinfo returned HTTP \(response.statusCode)."
            )
        }

        guard let userInfo = try? JSONDecoder().decode(AntigravityUserInfo.self, from: response.body),
              !userInfo.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw AntigravityOAuthError.userInfoFailed(
                statusCode: response.statusCode,
                message: "Unable to decode Google userinfo response."
            )
        }

        return userInfo
    }

    /// Runs an explicit interactive loopback PKCE S256 OAuth flow bound to `127.0.0.1:<ephemeralPort>/callback`.
    /// Callers provide `onAuthorizationURL` to launch the user's browser; the temporary loopback socket
    /// is always closed in `defer` upon completion, timeout, or task cancellation.
    public func authorizeInteractive(
        clientConfig: AntigravityOAuthClientConfig,
        timeoutSeconds: TimeInterval = 300,
        onAuthorizationURL: @Sendable (URL) async throws -> Void
    ) async throws -> AntigravityOAuthAuthorizationResult {
        let listener = try EphemeralLoopbackListener()
        defer { listener.close() }

        let session = try makeAuthorizationSession(
            clientConfig: clientConfig,
            redirectPort: listener.port
        )

        try await onAuthorizationURL(session.authorizationURL)

        let callbackTarget = try await listener.awaitSingleCallback(timeoutSeconds: timeoutSeconds)
        guard let callbackURL = URL(string: "http://127.0.0.1:\(listener.port)\(callbackTarget)") else {
            throw AntigravityOAuthError.invalidCallback("Failed to reconstruct callback URL.")
        }

        let code = try parseCallbackURL(callbackURL, expectedState: session.state)
        let credentials = try await exchangeAuthorizationCode(code, session: session, clientConfig: clientConfig)
        let userInfo = try await fetchUserInfo(accessToken: credentials.accessToken)

        return AntigravityOAuthAuthorizationResult(
            clientKey: clientConfig.clientKey,
            credentials: credentials,
            userInfo: userInfo
        )
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

private final class EphemeralLoopbackListener: @unchecked Sendable {
    let port: UInt16
    private let lock = NSLock()
    private var listenFD: Int32

    init() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw AntigravityOAuthError.loopbackSocketFailure(operation: "socket", errnoCode: errno)
        }

        _ = Darwin.fcntl(fd, F_SETFD, FD_CLOEXEC)

        var reuseAddr: Int32 = 1
        _ = Darwin.setsockopt(
            fd,
            SOL_SOCKET,
            SO_REUSEADDR,
            &reuseAddr,
            socklen_t(MemoryLayout<Int32>.size)
        )

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0 // OS-assigned ephemeral port
        addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)

        let bindStatus: Int32 = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindStatus == 0 else {
            let err = errno
            Darwin.close(fd)
            throw AntigravityOAuthError.loopbackSocketFailure(operation: "bind", errnoCode: err)
        }

        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameStatus: Int32 = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(fd, sockPtr, &boundLen)
            }
        }
        guard nameStatus == 0 else {
            let err = errno
            Darwin.close(fd)
            throw AntigravityOAuthError.loopbackSocketFailure(operation: "getsockname", errnoCode: err)
        }

        guard Darwin.listen(fd, 4) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw AntigravityOAuthError.loopbackSocketFailure(operation: "listen", errnoCode: err)
        }

        self.listenFD = fd
        self.port = UInt16(bigEndian: boundAddr.sin_port)
    }

    deinit {
        close()
    }

    func close() {
        lock.withLock {
            if listenFD >= 0 {
                Darwin.close(listenFD)
                listenFD = -1
            }
        }
    }

    func awaitSingleCallback(timeoutSeconds: TimeInterval) async throws -> String {
        let clampedTimeout = max(0.1, timeoutSeconds)
        let deadline = ContinuousClock.now + .milliseconds(Int(clampedTimeout * 1000))

        while true {
            if Task.isCancelled {
                close()
                throw AntigravityOAuthError.loopbackCancelled
            }

            let fd = lock.withLock { listenFD }
            guard fd >= 0 else {
                throw AntigravityOAuthError.loopbackCancelled
            }

            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pollResult = Darwin.poll(&pfd, 1, 50)
            if pollResult > 0 && (pfd.revents & Int16(POLLIN)) != 0 {
                if let callbackTarget = try acceptAndReadRequestTarget(listenFD: fd) {
                    return callbackTarget
                }
                if ContinuousClock.now >= deadline {
                    throw AntigravityOAuthError.loopbackTimedOut(timeoutSeconds: clampedTimeout)
                }
                continue
            }
            if pollResult < 0 && errno != EINTR {
                throw AntigravityOAuthError.loopbackSocketFailure(operation: "poll", errnoCode: errno)
            }

            if ContinuousClock.now >= deadline {
                throw AntigravityOAuthError.loopbackTimedOut(timeoutSeconds: clampedTimeout)
            }

            try await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    private func acceptAndReadRequestTarget(listenFD: Int32) throws -> String? {
        var clientAddr = sockaddr_in()
        var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let clientFD: Int32 = withUnsafeMutablePointer(to: &clientAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.accept(listenFD, sockPtr, &clientLen)
            }
        }
        guard clientFD >= 0 else {
            let err = errno
            if err == EINTR || err == EAGAIN || err == EWOULDBLOCK {
                return nil
            }
            throw AntigravityOAuthError.loopbackSocketFailure(operation: "accept", errnoCode: err)
        }
        defer { Darwin.close(clientFD) }

        _ = Darwin.fcntl(clientFD, F_SETFD, FD_CLOEXEC)

        // Wait briefly for HTTP request bytes; ignore idle/0-byte browser preconnect sockets.
        var clientPoll = pollfd(fd: clientFD, events: Int16(POLLIN), revents: 0)
        let clientReady = Darwin.poll(&clientPoll, 1, 500)
        guard clientReady > 0 && (clientPoll.revents & Int16(POLLIN)) != 0 else {
            return nil
        }

        var buffer = [UInt8](repeating: 0, count: 16_384)
        let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
            guard let base = rawBuffer.baseAddress else { return -1 }
            return Darwin.read(clientFD, base, rawBuffer.count)
        }
        guard bytesRead > 0 else {
            // 0-byte speculative preconnect or immediate EOF: ignore and keep waiting.
            return nil
        }

        let requestText = String(decoding: buffer[0..<bytesRead], as: UTF8.self)
        guard let firstLine = requestText.split(whereSeparator: \.isNewline).first else {
            writeNoContent(to: clientFD)
            return nil
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" else {
            writeNoContent(to: clientFD)
            return nil
        }

        let target = String(parts[1])
        let requestPath = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
        guard requestPath == "/callback" else {
            // Ignore favicon / probe requests cleanly with 204 No Content and keep waiting.
            writeNoContent(to: clientFD)
            return nil
        }

        let responseBody = "<html><body><h3>Turna Authorization Complete</h3><p>You may close this tab and return to Turna.</p></body></html>"
        let httpResponse = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(responseBody.utf8.count)\r\nConnection: close\r\n\r\n\(responseBody)"
        writeString(httpResponse, to: clientFD)
        return target
    }

    private func writeNoContent(to clientFD: Int32) {
        writeString("HTTP/1.1 204 No Content\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", to: clientFD)
    }

    private func writeString(_ text: String, to clientFD: Int32) {
        let responseBytes = Array(text.utf8)
        responseBytes.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            _ = Darwin.write(clientFD, base, rawBuffer.count)
        }
    }
}

private final class ObservedGoogleAuthURLBuffer: @unchecked Sendable {
    private static let maxBufferBytes = 16_384
    private let lock = NSLock()
    private var buffer = Data()
    private var emittedURL: URL?
    private var dispatchTask: Task<Void, Never>?

    func append(
        _ chunk: Data,
        onObservedBrowserURL: (@Sendable (URL) async -> Void)?
    ) {
        guard !chunk.isEmpty else { return }
        lock.withLock {
            guard emittedURL == nil else { return }
            if buffer.count < Self.maxBufferBytes {
                let remaining = Self.maxBufferBytes - buffer.count
                buffer.append(chunk.prefix(remaining))
            }
            let text = String(decoding: buffer, as: UTF8.self)
            let requireTerminator = buffer.count < Self.maxBufferBytes
            guard let extracted = Self.extractGoogleAccountsURL(
                from: text,
                requireTerminator: requireTerminator
            ) else {
                return
            }
            emittedURL = extracted
            if let onObservedBrowserURL {
                dispatchTask = Task {
                    await onObservedBrowserURL(extracted)
                }
            }
        }
    }

    func appendFallbackOutputsIfEmpty(stdout: Data, stderr: Data) {
        lock.withLock {
            guard emittedURL == nil, buffer.isEmpty else { return }
            if !stdout.isEmpty && buffer.count < Self.maxBufferBytes {
                buffer.append(stdout.prefix(Self.maxBufferBytes - buffer.count))
            }
            if !stderr.isEmpty && buffer.count < Self.maxBufferBytes {
                if !buffer.isEmpty && buffer.count < Self.maxBufferBytes {
                    buffer.append(0x0A)
                }
                if buffer.count < Self.maxBufferBytes {
                    buffer.append(stderr.prefix(Self.maxBufferBytes - buffer.count))
                }
            }
        }
    }

    func flushPendingIfNeeded(
        onObservedBrowserURL: (@Sendable (URL) async -> Void)?
    ) async {
        let pendingURL: URL? = lock.withLock {
            guard emittedURL == nil, !buffer.isEmpty else { return nil }
            let text = String(decoding: buffer, as: UTF8.self)
            guard let extracted = Self.extractGoogleAccountsURL(
                from: text,
                requireTerminator: false
            ) else {
                return nil
            }
            emittedURL = extracted
            return extracted
        }
        if let pendingURL, let onObservedBrowserURL {
            await onObservedBrowserURL(pendingURL)
            return
        }
        let existingTask = lock.withLock { dispatchTask }
        await existingTask?.value
    }

    func cancelAndWait() async {
        let existingTask = lock.withLock { dispatchTask }
        existingTask?.cancel()
        await existingTask?.value
    }

    static func extractGoogleAccountsURL(from text: String, requireTerminator: Bool) -> URL? {
        let prefix = "https://accounts.google.com/"
        guard let startRange = text.range(of: prefix) else {
            return nil
        }

        var endIndex = startRange.lowerBound
        var sawTerminator = false
        while endIndex < text.endIndex {
            let ch = text[endIndex]
            let isStopChar = ch.isWhitespace
                || ch == "\""
                || ch == "'"
                || ch == "<"
                || ch == ">"
                || ch == "`"
                || ch.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
            if isStopChar {
                sawTerminator = true
                break
            }
            endIndex = text.index(after: endIndex)
        }

        if requireTerminator && !sawTerminator {
            return nil
        }

        let trailingPunctuation = CharacterSet(charactersIn: ".,;:!?)]}\"'<>`")
        let rawCandidate = String(text[startRange.lowerBound..<endIndex])
        let cleaned = rawCandidate.trimmingCharacters(in: trailingPunctuation)
        guard cleaned.hasPrefix(prefix),
              cleaned.count > prefix.count,
              let url = URL(string: cleaned),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "accounts.google.com"
        else {
            return nil
        }
        return url
    }
}

// MARK: - Running Process Inspection (Strictly Read-Only)

public struct RunningAgyProcess: Equatable, Hashable, Sendable {
    public let pid: Int32
    public let commandLine: String
    public let isACP: Bool

    public init(pid: Int32, commandLine: String, isACP: Bool) {
        self.pid = pid
        self.commandLine = commandLine
        self.isACP = isACP
    }
}

public struct AntigravityCodeAssistMetadata: Sendable, Equatable {
    public let projectID: String?
    public let clearedStaleProjectID: Bool
    public let tier: SubscriptionTier
    public let rawTier: String?
    public let hasIdentifiableTier: Bool
    public let fetchedAt: Date

    public init(
        projectID: String?,
        clearedStaleProjectID: Bool = false,
        tier: SubscriptionTier,
        rawTier: String?,
        hasIdentifiableTier: Bool = true,
        fetchedAt: Date
    ) {
        self.projectID = projectID
        self.clearedStaleProjectID = clearedStaleProjectID
        self.tier = tier
        self.rawTier = rawTier
        self.hasIdentifiableTier = hasIdentifiableTier
        self.fetchedAt = fetchedAt
    }
}

// MARK: - AntigravityAdapter

public actor AntigravityAdapter: ManagedProviderAdapter {
    public nonisolated let providerID: ProviderID = .antigravity
    public static let unifiedSessionExternalLabel = "agy-unified-session"

    private struct CachedCodeAssist: Sendable {
        let projectID: String?
        let clearedStaleProjectID: Bool
        let tier: SubscriptionTier
        let rawTier: String?
        let hasIdentifiableTier: Bool
        let blockingError: ProviderAdapterError?
        let fetchedAt: Date

        init(
            projectID: String?,
            clearedStaleProjectID: Bool = false,
            tier: SubscriptionTier,
            rawTier: String?,
            hasIdentifiableTier: Bool = true,
            blockingError: ProviderAdapterError? = nil,
            fetchedAt: Date
        ) {
            self.projectID = projectID
            self.clearedStaleProjectID = clearedStaleProjectID
            self.tier = tier
            self.rawTier = rawTier
            self.hasIdentifiableTier = hasIdentifiableTier
            self.blockingError = blockingError
            self.fetchedAt = fetchedAt
        }
    }

    private struct CloudCodeResponse: Sendable {
        let statusCode: Int
        let headers: [String: String]
        let body: Data
        let endpoint: URL
    }

    private enum CloudCodeAuthSignal: Error, Sendable {
        case unauthorized(message: String)
        case forbidden(message: String)
    }

    private let environment: AntigravityEnvironment
    private let keychainStore: any KeychainStoring
    private let sharedKeychainBridge: SharedKeychainBridge
    private let httpTransport: any HTTPTransport
    private let oauthClientProvider: any AntigravityOAuthClientProviding
    private let lockManager: CrossProcessLockManager
    private let fileStore: AtomicFileStore
    private let rollbackFileStore: AtomicFileStore
    private let subprocessRunner: any SubprocessRunning
    private let logger: TurnaLogger
    private let clock: @Sendable () -> Date
    private let cloudCodeEndpoints: [URL]
    private let cloudCodeQuotaEndpoints: [URL]
    private let cloudCodeProdFallbackEndpoint: URL?
    private let stickyFallbackDuration: TimeInterval
    private let preExpiryLeadTime: TimeInterval

    private let refreshSingleFlight = SingleFlightCoordinator<AccountID, AccountProfile>()
    private var lockedVaultSlots: Set<String> = []
    private var vaultSlotWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var codeAssistCache: [AccountID: CachedCodeAssist] = [:]
    private var primaryConsecutiveFailures: Int = 0
    private var preferredFallbackEndpoint: URL?
    private var preferredFallbackExpiresAt: Date?
    private var cachedHubUserAgent: String?

    public init(
        environment: AntigravityEnvironment = .live(),
        keychainStore: any KeychainStoring = SystemKeychainStore(),
        sharedKeychainBridge: SharedKeychainBridge? = nil,
        httpTransport: any HTTPTransport = URLSessionHTTPTransport(),
        oauthClientProvider: (any AntigravityOAuthClientProviding)? = nil,
        lockManager: CrossProcessLockManager = CrossProcessLockManager(),
        fileStore: AtomicFileStore = AtomicFileStore(),
        rollbackFileStore: AtomicFileStore = AtomicFileStore(),
        subprocessRunner: any SubprocessRunning = SubprocessRunner(),
        logger: TurnaLogger = .shared,
        clock: @escaping @Sendable () -> Date = { Date() },
        cloudCodeEndpoints: [URL] = AntigravityProtocolConstants.cloudCodeEndpoints,
        stickyFallbackDuration: TimeInterval = AntigravityProtocolConstants.defaultStickyFallbackDuration,
        codeAssistCacheTTL: TimeInterval = AntigravityProtocolConstants.defaultCodeAssistCacheTTL,
        preExpiryLeadTime: TimeInterval = AntigravityProtocolConstants.defaultPreExpiryLeadTime
    ) {
        self.environment = environment
        self.keychainStore = keychainStore
        self.sharedKeychainBridge = sharedKeychainBridge ?? SharedKeychainBridge(subprocessRunner: subprocessRunner)
        self.httpTransport = httpTransport
        self.oauthClientProvider = oauthClientProvider ?? CompositeAntigravityOAuthClientProvider(
            keychainStore: keychainStore,
            localConfigFileURL: environment.oauthClientConfigFileURL
        )
        self.lockManager = lockManager
        self.fileStore = fileStore
        self.rollbackFileStore = rollbackFileStore
        self.subprocessRunner = subprocessRunner
        self.logger = logger
        self.clock = clock
        let resolvedEndpoints = cloudCodeEndpoints.isEmpty
            ? AntigravityProtocolConstants.cloudCodeEndpoints
            : cloudCodeEndpoints
        self.cloudCodeEndpoints = resolvedEndpoints
        let filteredQuotaEndpoints = resolvedEndpoints.filter {
            $0.host?.lowercased() != "cloudcode-pa.googleapis.com"
        }
        self.cloudCodeQuotaEndpoints = filteredQuotaEndpoints.isEmpty
            ? AntigravityProtocolConstants.cloudCodeQuotaEndpoints
            : filteredQuotaEndpoints
        self.cloudCodeProdFallbackEndpoint = resolvedEndpoints.first {
            $0.host?.lowercased() == "cloudcode-pa.googleapis.com"
        }
        self.stickyFallbackDuration = max(0, stickyFallbackDuration)
        _ = codeAssistCacheTTL
        self.preExpiryLeadTime = max(0, preExpiryLeadTime)
    }

    // MARK: - Cached State Management

    public func purgeCachedState(for accountID: AccountID) {
        codeAssistCache.removeValue(forKey: accountID)
    }

    /// Securely scrubs and removes orphaned isolated `agy` CLI refresh staging directories left behind
    /// by an unexpected crash or termination under `TMPDIR`.
    @discardableResult
    public func sweepOrphanRefreshDirectories(
        olderThanSeconds: TimeInterval = 60,
        wallClockNow: Date = Date()
    ) -> Int {
        Self.sweepOrphanRefreshDirectoriesSync(
            olderThanSeconds: olderThanSeconds,
            wallClockNow: wallClockNow
        )
    }

    private static let activeStagingLock = NSLock()
    private static nonisolated(unsafe) var activeStagingDirectoryPaths: Set<String> = []

    private static func registerActiveStagingDirectory(_ dirURL: URL) {
        let normalized = dirURL.standardizedFileURL.path
        activeStagingLock.withLock {
            _ = activeStagingDirectoryPaths.insert(normalized)
        }
    }

    private static func unregisterActiveStagingDirectory(_ dirURL: URL) {
        let normalized = dirURL.standardizedFileURL.path
        activeStagingLock.withLock {
            _ = activeStagingDirectoryPaths.remove(normalized)
        }
    }

    private static func isActiveStagingDirectory(_ dirURL: URL) -> Bool {
        let normalized = dirURL.standardizedFileURL.path
        return activeStagingLock.withLock {
            activeStagingDirectoryPaths.contains(normalized)
        }
    }

    private static var agyRefreshProbesRootURL: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("turna-agy-refresh-probes", isDirectory: true)
    }

    private static func sweepOrphanRefreshDirectoriesSync(
        olderThanSeconds: TimeInterval,
        wallClockNow: Date
    ) -> Int {
        let fm = FileManager.default
        var sweptCount = 0
        let probesRoot = agyRefreshProbesRootURL
        if let entries = try? fm.contentsOfDirectory(
            at: probesRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            for entryURL in entries {
                if isActiveStagingDirectory(entryURL) {
                    continue
                }
                let effectiveThreshold: TimeInterval
                if olderThanSeconds <= 0 {
                    effectiveThreshold = olderThanSeconds
                } else if entryURL.lastPathComponent.hasPrefix("turna-agy-login-") {
                    effectiveThreshold = max(olderThanSeconds, 600)
                } else {
                    effectiveThreshold = olderThanSeconds
                }
                if isDirectoryOlderThan(entryURL, olderThanSeconds: effectiveThreshold, wallClockNow: wallClockNow) {
                    securelyPurgeRefreshStagingDirectory(entryURL)
                    sweptCount += 1
                }
            }
        }

        if let tempEntries = try? fm.contentsOfDirectory(
            at: fm.temporaryDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            for entryURL in tempEntries
                where entryURL.lastPathComponent != probesRoot.lastPathComponent
                && entryURL.lastPathComponent.hasPrefix("turna-agy-refresh-")
                && !isActiveStagingDirectory(entryURL)
                && isDirectoryOlderThan(entryURL, olderThanSeconds: olderThanSeconds, wallClockNow: wallClockNow)
            {
                securelyPurgeRefreshStagingDirectory(entryURL)
                sweptCount += 1
            }
        }
        return sweptCount
    }

    private static func isDirectoryOlderThan(
        _ url: URL,
        olderThanSeconds: TimeInterval,
        wallClockNow: Date
    ) -> Bool {
        if olderThanSeconds <= 0 {
            return true
        }
        var st: Darwin.stat = .init()
        guard stat(url.path, &st) == 0 else { return false }
        let mtime = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
        return wallClockNow.timeIntervalSince1970 - mtime >= olderThanSeconds
    }

    private static func securelyPurgeRefreshStagingDirectory(_ dirURL: URL) {
        let fm = FileManager.default
        if let enumerator = fm.enumerator(
            at: dirURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) {
            var fileURLs: [URL] = []
            for case let itemURL as URL in enumerator {
                let values = try? itemURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                if values?.isSymbolicLink == true {
                    _ = Darwin.unlink(itemURL.path)
                } else if values?.isRegularFile == true {
                    fileURLs.append(itemURL)
                }
            }
            for fileURL in fileURLs {
                scrubAndUnlinkFile(at: fileURL)
            }
        }
        try? fm.removeItem(at: dirURL)
    }

    private static func scrubAndUnlinkFile(at fileURL: URL) {
        let fd = Darwin.open(fileURL.path, O_RDWR | O_NOFOLLOW)
        if fd >= 0 {
            var st: Darwin.stat = .init()
            if Darwin.fstat(fd, &st) == 0, st.st_size > 0 {
                let byteCount = Int(min(st.st_size, 1_048_576))
                let zeroes = [UInt8](repeating: 0, count: byteCount)
                _ = Darwin.lseek(fd, 0, SEEK_SET)
                _ = zeroes.withUnsafeBytes { rawBuf in
                    Darwin.write(fd, rawBuf.baseAddress, rawBuf.count)
                }
                _ = Darwin.fsync(fd)
            }
            _ = Darwin.ftruncate(fd, 0)
            _ = Darwin.fsync(fd)
            _ = Darwin.close(fd)
        } else {
            _ = Darwin.truncate(fileURL.path, 0)
        }
        _ = Darwin.unlink(fileURL.path)
    }

    public func cachedCloudCompanionProjectID(for accountID: AccountID) -> String? {
        codeAssistCache[accountID]?.projectID
    }

    public func cachedCodeAssistMetadata(for accountID: AccountID) -> AntigravityCodeAssistMetadata? {
        guard let cached = codeAssistCache[accountID] else {
            return nil
        }
        return AntigravityCodeAssistMetadata(
            projectID: cached.projectID,
            clearedStaleProjectID: cached.clearedStaleProjectID,
            tier: cached.tier,
            rawTier: cached.rawTier,
            hasIdentifiableTier: cached.hasIdentifiableTier,
            fetchedAt: cached.fetchedAt
        )
    }

    public static func canonicalPlanString(for tier: SubscriptionTier) -> String? {
        switch tier {
        case .unknown:
            return nil
        case .free:
            return "FREE"
        case .pro:
            return "PRO"
        case .ultra:
            return "ULTRA"
        case .ultra5x:
            return "ULTRA_5X"
        case .ultra20x:
            return "ULTRA_20X"
        case .enterprise:
            return "ENTERPRISE"
        case .team:
            return "TEAM"
        case .plus:
            return "PLUS"
        case .go:
            return "GO"
        case .max5x:
            return "MAX_5X"
        case .max20x:
            return "MAX_20X"
        }
    }

    // MARK: - Explicit OAuth PKCE Helper Entry Points

    public func makeOAuthHelper() -> AntigravityOAuthHelper {
        AntigravityOAuthHelper(httpTransport: httpTransport, clock: clock)
    }

    public func canAuthorizeViaLocalAgyCLI() -> Bool {
        Self.locateAgyExecutable(homeDirectory: environment.homeDirectory) != nil
    }

    public func fetchUserInfo(accessToken: String) async throws -> AntigravityOAuthUserInfo {
        try await makeOAuthHelper().fetchUserInfo(accessToken: accessToken)
    }

    public func authorizeAccountInteractive(
        clientKey: AntigravityOAuthClientKey,
        timeoutSeconds: TimeInterval = 300,
        onAuthorizationURL: @Sendable (URL) async throws -> Void,
        onObservedBrowserURL: (@Sendable (URL) async -> Void)? = nil
    ) async throws -> AntigravityOAuthAuthorizationResult {
        if let config = try await oauthClientProvider.clientConfig(for: clientKey) {
            let helper = makeOAuthHelper()
            return try await helper.authorizeInteractive(
                clientConfig: config,
                timeoutSeconds: timeoutSeconds,
                onAuthorizationURL: onAuthorizationURL
            )
        }
        if clientKey == .enterprise,
           let agyPath = Self.locateAgyExecutable(homeDirectory: environment.homeDirectory)
        {
            return try await authorizeViaLocalAgyCLI(
                agyPath: agyPath,
                timeoutSeconds: timeoutSeconds,
                onObservedBrowserURL: onObservedBrowserURL
            )
        }
        throw AntigravityOAuthError.missingClientConfig(clientKey)
    }

    private func authorizeViaLocalAgyCLI(
        agyPath: String,
        timeoutSeconds: TimeInterval,
        onObservedBrowserURL: (@Sendable (URL) async -> Void)?
    ) async throws -> AntigravityOAuthAuthorizationResult {
        _ = Self.sweepOrphanRefreshDirectoriesSync(
            olderThanSeconds: 60,
            wallClockNow: Date()
        )

        let fm = FileManager.default
        var probesRoot = Self.agyRefreshProbesRootURL
        let tempHome = probesRoot
            .appendingPathComponent("turna-agy-login-\(UUID().uuidString.lowercased())", isDirectory: true)
        let tempConfigDir = tempHome.appendingPathComponent(".config", isDirectory: true)
        Self.registerActiveStagingDirectory(tempHome)
        defer {
            Self.securelyPurgeRefreshStagingDirectory(tempHome)
            Self.unregisterActiveStagingDirectory(tempHome)
        }

        do {
            try fm.createDirectory(
                at: probesRoot,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            _ = Darwin.chmod(probesRoot.path, mode_t(0o700))
            var excludedValues = URLResourceValues()
            excludedValues.isExcludedFromBackup = true
            try? probesRoot.setResourceValues(excludedValues)

            try fm.createDirectory(
                at: tempHome,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            _ = Darwin.chmod(tempHome.path, mode_t(0o700))

            try fm.createDirectory(
                at: tempConfigDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            _ = Darwin.chmod(tempConfigDir.path, mode_t(0o700))
        } catch {
            throw AntigravityOAuthError.tokenExchangeFailed(
                statusCode: -1,
                errorCode: "agy_login_staging_failed",
                message: "Failed to prepare isolated staging directory for agy login: \(LogRedactor.redact(error.localizedDescription))"
            )
        }

        let inheritedEnvKeys = [
            "PATH",
            "TMPDIR",
            "USER",
            "LANG",
            "SSL_CERT_FILE",
            "HTTPS_PROXY",
            "HTTP_PROXY",
            "ALL_PROXY",
            "NO_PROXY",
        ]
        let hostEnv = ProcessInfo.processInfo.environment
        var subprocessEnv: [String: String] = [:]
        for key in inheritedEnvKeys {
            if let value = hostEnv[key], !value.isEmpty {
                subprocessEnv[key] = value
            }
        }
        subprocessEnv["HOME"] = tempHome.path
        subprocessEnv["XDG_CONFIG_HOME"] = tempConfigDir.path
        subprocessEnv["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] = "1"
        subprocessEnv["AGY_UNIFIED_LOGIN"] = "0"

        let urlObserver = ObservedGoogleAuthURLBuffer()
        let request = SubprocessRequest(
            executablePath: agyPath,
            arguments: ["login"],
            environment: subprocessEnv,
            workingDirectoryPath: tempHome.path,
            timeoutSeconds: timeoutSeconds
        )

        let result: SubprocessResult
        do {
            result = try await subprocessRunner.run(request) { chunk in
                urlObserver.append(chunk, onObservedBrowserURL: onObservedBrowserURL)
            }
        } catch is CancellationError {
            await urlObserver.cancelAndWait()
            throw CancellationError()
        } catch SubprocessError.cancelled {
            await urlObserver.cancelAndWait()
            throw CancellationError()
        } catch {
            await urlObserver.cancelAndWait()
            throw AntigravityOAuthError.tokenExchangeFailed(
                statusCode: -1,
                errorCode: "agy_login_spawn_failed",
                message: "Failed to launch isolated agy login: \(LogRedactor.redact(error.localizedDescription))"
            )
        }

        if result.timedOut {
            await urlObserver.cancelAndWait()
            throw AntigravityOAuthError.loopbackTimedOut(timeoutSeconds: timeoutSeconds)
        }

        urlObserver.appendFallbackOutputsIfEmpty(stdout: result.stdout, stderr: result.stderr)
        await urlObserver.flushPendingIfNeeded(onObservedBrowserURL: onObservedBrowserURL)

        guard result.exitCode == 0 else {
            let rawStderr = String(decoding: result.stderr, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let rawStdout = String(decoding: result.stdout, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let rawDetail = !rawStderr.isEmpty ? rawStderr : rawStdout
            let redactedDetail = rawDetail.isEmpty
                ? "Isolated agy login exited with status \(result.exitCode)."
                : LogRedactor.redact(String(rawDetail.prefix(400)))
            throw AntigravityOAuthError.tokenExchangeFailed(
                statusCode: Int(result.exitCode),
                errorCode: "agy_login_failed",
                message: redactedDetail
            )
        }

        let tempGeminiDir = tempHome.appendingPathComponent(".gemini", isDirectory: true)
        let tempAgyCLIDir = tempGeminiDir.appendingPathComponent("antigravity-cli", isDirectory: true)
        let tempStandardTokenURL = tempAgyCLIDir.appendingPathComponent("antigravity-oauth-token", isDirectory: false)
        let tempUnifiedTokenURL = tempAgyCLIDir.appendingPathComponent("antigravity-oauth-token-unified", isDirectory: false)
        let tempKeyringUnifiedFlagURL = tempGeminiDir.appendingPathComponent("antigravity-unified-session", isDirectory: false)
        let tempUnifiedFlagURL = tempAgyCLIDir.appendingPathComponent("antigravity-oauth-token-unified-session", isDirectory: false)
        let isTempUnifiedActive = FileManager.default.fileExists(atPath: tempKeyringUnifiedFlagURL.path)
            || FileManager.default.fileExists(atPath: tempUnifiedFlagURL.path)
        let tokenCandidateURLs: [URL] = (isTempUnifiedActive
            ? [tempUnifiedTokenURL, tempStandardTokenURL]
            : [tempStandardTokenURL, tempUnifiedTokenURL])
            + [
                tempGeminiDir
                    .appendingPathComponent("jetski-standalone-oauth-token", isDirectory: false),
                tempGeminiDir
                    .appendingPathComponent("oauth_creds.json", isDirectory: false),
            ]

        let stagingStore = AtomicFileStore()
        var parsedToken: (credentials: AntigravityOAuthCredentials, email: String?, sub: String?, hasConflictingEmailMetadata: Bool)?
        for candidateURL in tokenCandidateURLs {
            guard let data = try? stagingStore.readDataIfExists(at: candidateURL),
                  !data.isEmpty,
                  let parsed = AntigravityJSONHelpers.parseOAuthTokenPayloadWithIdentity(data),
                  !parsed.hasConflictingEmailMetadata
            else {
                continue
            }
            if !parsed.credentials.accessToken.isEmpty || !parsed.credentials.refreshToken.isEmpty {
                parsedToken = parsed
                break
            }
        }

        guard let parsed = parsedToken else {
            throw AntigravityOAuthError.tokenExchangeFailed(
                statusCode: 0,
                errorCode: "agy_login_missing_token",
                message: "Isolated agy login completed without writing valid OAuth credentials."
            )
        }

        var normalizedCreds = parsed.credentials
        normalizedCreds.oauthClientKey = AntigravityOAuthClientKey.enterprise.rawValue

        let jwtClaims = AntigravityJSONHelpers.parseJWTPayloadClaims(from: normalizedCreds.idToken)
        var resolvedEmail = parsed.email?.trimmingCharacters(in: .whitespacesAndNewlines)
        if resolvedEmail?.isEmpty == true {
            resolvedEmail = nil
        }
        if resolvedEmail == nil,
           let jwtEmail = jwtClaims.email?.trimmingCharacters(in: .whitespacesAndNewlines),
           !jwtEmail.isEmpty
        {
            resolvedEmail = jwtEmail
        }

        var resolvedSub = (parsed.sub ?? jwtClaims.sub)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if resolvedSub?.isEmpty == true {
            resolvedSub = nil
        }

        var resolvedName = jwtClaims.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        if resolvedName?.isEmpty == true {
            resolvedName = nil
        }

        var verifiedEmail: Bool?
        let needsEmail = (resolvedEmail == nil)
        let needsSub = (resolvedSub == nil)

        if (needsEmail || needsSub) && !normalizedCreds.accessToken.isEmpty {
            if needsEmail {
                let fetched = try await makeOAuthHelper().fetchUserInfo(accessToken: normalizedCreds.accessToken)
                resolvedEmail = fetched.email.trimmingCharacters(in: .whitespacesAndNewlines)
                if resolvedSub == nil {
                    let fetchedID = fetched.id.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !fetchedID.isEmpty {
                        resolvedSub = fetchedID
                    }
                }
                if resolvedName == nil,
                   let fetchedName = fetched.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !fetchedName.isEmpty
                {
                    resolvedName = fetchedName
                }
                verifiedEmail = fetched.verifiedEmail
            } else if let fetched = try? await makeOAuthHelper().fetchUserInfo(accessToken: normalizedCreds.accessToken) {
                let fetchedID = fetched.id.trimmingCharacters(in: .whitespacesAndNewlines)
                if !fetchedID.isEmpty {
                    resolvedSub = fetchedID
                }
                if resolvedName == nil,
                   let fetchedName = fetched.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !fetchedName.isEmpty
                {
                    resolvedName = fetchedName
                }
                verifiedEmail = fetched.verifiedEmail
            }
        }

        guard let finalEmail = resolvedEmail, !finalEmail.isEmpty else {
            throw AntigravityOAuthError.userInfoFailed(
                statusCode: 0,
                message: "Unable to resolve Google account email from isolated agy login."
            )
        }

        let userInfo = AntigravityOAuthUserInfo(
            id: resolvedSub ?? "",
            email: finalEmail,
            name: resolvedName,
            verifiedEmail: verifiedEmail
        )

        return AntigravityOAuthAuthorizationResult(
            clientKey: .enterprise,
            credentials: normalizedCreds,
            userInfo: userInfo
        )
    }

    // MARK: - Hub User-Agent

    /// Resolves the `antigravity/hub/<VER> (aidev_client; os_type=darwin; arch=arm64; cl=...)` User-Agent string,
    /// probing local `agy` CLI metadata if available and caching the result.
    public func resolvedHubUserAgent() -> String {
        if let cachedHubUserAgent {
            return cachedHubUserAgent
        }
        let probed = Self.probeHubUserAgent(searchPaths: environment.agyMetadataSearchPaths)
        cachedHubUserAgent = probed
        return probed
    }

    public static func probeHubUserAgent(searchPaths: [URL]) -> String {
        for url in searchPaths {
            guard let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
            else {
                continue
            }

            if let explicitUA = AntigravityJSONHelpers.firstNonEmptyString(
                object,
                keys: ["hubUserAgent", "hub_user_agent", "userAgent", "user_agent"]
            ) {
                return explicitUA
            }

            let agyVer = extractSemver(
                object["hubVersion"] as? String
                    ?? object["hub_version"] as? String
                    ?? object["antigravityVersion"] as? String
                    ?? object["antigravity_version"] as? String
                    ?? object["agyVersion"] as? String
                    ?? object["version"] as? String
            )
            let changelist = AntigravityJSONHelpers.firstNonEmptyString(
                object,
                keys: ["cl", "changelist", "buildCl", "build_cl"]
            )

            // NEVER splice a probed version with defaultHubChangelist; require BOTH a 2.x version
            // AND a paired 8-12 digit changelist extracted together from the same metadata file.
            if let agyVer,
               agyVer.hasPrefix("2."),
               let changelist,
               (8...12).contains(changelist.count),
               changelist.allSatisfy(\.isNumber)
            {
                return "antigravity/hub/\(agyVer) (aidev_client; os_type=darwin; arch=\(AntigravityProtocolConstants.hubArch); cl=\(changelist))"
            }
        }
        return AntigravityProtocolConstants.defaultHubUserAgent
    }

    // MARK: - ProviderAdapter

    public func fetchQuota(for account: AccountProfile) async throws -> QuotaSnapshot {
        guard account.provider == .antigravity else {
            throw ProviderAdapterError.mismatchedProvider(expected: .antigravity, actual: account.provider)
        }

        let now = clock()
        let activeAccount = try await refreshCredentialsIfNeeded(
            for: account,
            isActive: false,
            force: false,
            now: now
        )
        var creds = try await loadStoredCredentials(for: activeAccount)

        do {
            return try await fetchQuotaWithAccessToken(
                account: activeAccount,
                accessToken: creds.accessToken,
                now: now
            )
        } catch let authSignal as CloudCodeAuthSignal {
            switch authSignal {
            case .unauthorized:
                logger.info(
                    category: "antigravity.quota",
                    "Cloud Code returned HTTP 401; running single-flight OAuth refresh for account \(activeAccount.id.rawValue)"
                )
                let refreshedAccount = try await refreshCredentialsIfNeeded(
                    for: activeAccount,
                    isActive: false,
                    force: true,
                    now: clock()
                )
                creds = try await loadStoredCredentials(for: refreshedAccount)
                do {
                    return try await fetchQuotaWithAccessToken(
                        account: refreshedAccount,
                        accessToken: creds.accessToken,
                        now: clock()
                    )
                } catch let retrySignal as CloudCodeAuthSignal {
                    switch retrySignal {
                    case .unauthorized:
                        throw ProviderAdapterError.quarantinable(
                            reason: .invalidToken,
                            message: "Antigravity Cloud Code still rejected credentials with HTTP 401 after OAuth refresh."
                        )
                    case let .forbidden(message):
                        throw ProviderAdapterError.invalidResponse(message: message)
                    }
                }
            case let .forbidden(message):
                throw ProviderAdapterError.invalidResponse(message: message)
            }
        }
    }

    public func activate(account: AccountProfile) async throws {
        _ = try await performAtomicSwitch(to: account, knownAccounts: [account], now: clock())
    }

    // MARK: - ManagedProviderAdapter: Strict OAuth Client Refresh

    public func refreshCredentialsIfNeeded(
        for account: AccountProfile,
        isActive: Bool = false,
        force: Bool = false,
        now: Date
    ) async throws -> AccountProfile {
        guard account.provider == .antigravity else {
            throw ProviderAdapterError.mismatchedProvider(expected: .antigravity, actual: account.provider)
        }

        let resolvedClientKey: AntigravityOAuthClientKey
        let allowAlternateClientFallback: Bool
        let stored: AntigravityOAuthCredentials

        if let boundClientKey = account.oauthClientKey {
            stored = try await loadStoredCredentials(for: account)
            if !stored.oauthClientKey.isEmpty,
               stored.oauthClientKey != boundClientKey.rawValue
            {
                throw ProviderAdapterError.quarantinable(
                    reason: .oauthClientMismatch,
                    message: "Stored credential oauth_client_key does not match account's bound channel '\(boundClientKey.rawValue)'."
                )
            }
            resolvedClientKey = boundClientKey
            // Strictly bound accounts have a non-empty stored.oauthClientKey and NEVER cross-retry.
            // Imported/defaulted accounts whose stored.oauthClientKey is empty may try the alternate client once.
            allowAlternateClientFallback = stored.oauthClientKey.isEmpty
        } else {
            // Explicitly unbound manual accounts (or accounts without stored credentials) quarantine immediately.
            guard account.importSource != .manual else {
                throw ProviderAdapterError.quarantinable(
                    reason: .oauthClientMismatch,
                    message: "Antigravity account '\(account.id.rawValue)' is missing a bound oauth_client_key; user confirmation of antigravity_enterprise vs antigravity_gcp is required."
                )
            }
            let existingStored: AntigravityOAuthCredentials
            do {
                existingStored = try await loadStoredCredentials(for: account)
            } catch let error as ProviderAdapterError {
                if case .quarantinable = error {
                    throw error
                }
                throw ProviderAdapterError.quarantinable(
                    reason: .oauthClientMismatch,
                    message: "Antigravity account '\(account.id.rawValue)' is missing a bound oauth_client_key; user confirmation of antigravity_enterprise vs antigravity_gcp is required."
                )
            }
            stored = existingStored
            if let explicitFromStored = AntigravityJSONHelpers.parseOAuthClientKey(stored.oauthClientKey) {
                resolvedClientKey = explicitFromStored
                allowAlternateClientFallback = false
            } else {
                resolvedClientKey = .enterprise
                allowAlternateClientFallback = true
            }
        }

        let effectiveExpiresAt = stored.expiresAt ?? account.tokenExpiresAt
        let needsRefresh: Bool
        if force || stored.accessToken.isEmpty {
            needsRefresh = true
        } else if let effectiveExpiresAt {
            needsRefresh = effectiveExpiresAt.timeIntervalSince(now) <= preExpiryLeadTime
        } else {
            needsRefresh = true
        }

        guard needsRefresh else {
            var unchanged = account
            if unchanged.oauthClientKey == nil {
                unchanged.oauthClientKey = resolvedClientKey
            }
            if unchanged.tokenExpiresAt == nil, let effectiveExpiresAt {
                unchanged.tokenExpiresAt = effectiveExpiresAt
            }
            return unchanged
        }

        return try await refreshSingleFlight.run(for: account.id) {
            try await self.performBoundOAuthRefresh(
                account: account,
                boundClientKey: resolvedClientKey,
                allowAlternateClientFallback: allowAlternateClientFallback,
                isActive: isActive,
                force: force,
                now: now
            )
        }
    }

    private func performBoundOAuthRefresh(
        account: AccountProfile,
        boundClientKey: AntigravityOAuthClientKey,
        allowAlternateClientFallback: Bool,
        isActive: Bool,
        force: Bool,
        now: Date
    ) async throws -> AccountProfile {
        let currentCreds = try await loadStoredCredentials(for: account)

        // Double-check freshness after single-flight entry in case another caller just refreshed.
        if !force,
           let expiresAt = currentCreds.expiresAt,
           !currentCreds.accessToken.isEmpty,
           expiresAt.timeIntervalSince(now) > preExpiryLeadTime
        {
            var fresh = account
            fresh.oauthClientKey = fresh.oauthClientKey ?? boundClientKey
            fresh.tokenExpiresAt = expiresAt
            return fresh
        }

        if isActive && !force {
            if let adopted = try await adoptFresherLiveTokenIfFreshEnough(for: account, now: now) {
                return adopted
            }
        }

        // Check whether a configured OAuth client exists for the bound channel (or the alternate channel
        // only when this account's channel was inferred rather than strictly bound).
        var effectiveClientKey = boundClientKey
        var effectiveAllowAlternate = allowAlternateClientFallback
        var prefetchedClientConfig = try await oauthClientProvider.clientConfig(for: boundClientKey)
        if prefetchedClientConfig == nil && allowAlternateClientFallback {
            let alternateKey: AntigravityOAuthClientKey = (boundClientKey == .enterprise) ? .gcp : .enterprise
            if let alternateConfig = try await oauthClientProvider.clientConfig(for: alternateKey) {
                effectiveClientKey = alternateKey
                effectiveAllowAlternate = false
                prefetchedClientConfig = alternateConfig
            }
        }

        if prefetchedClientConfig == nil {
            // External-user fallback when no private Google OAuth client secret is configured:
            // (a) Sync any fresher live token back from ~/.gemini first.
            let synced = try await syncFresherLiveTokenBackIfApplicable(for: account, now: now)
            let syncedCreds = try await loadStoredCredentials(for: synced)
            if !syncedCreds.accessToken.isEmpty,
               let syncedExp = syncedCreds.expiresAt,
               syncedExp > now.addingTimeInterval(15),
               (!force || syncedCreds.accessToken != currentCreds.accessToken)
            {
                var updated = synced
                updated.oauthClientKey = updated.oauthClientKey ?? boundClientKey
                updated.tokenExpiresAt = syncedExp
                return updated
            }

            // (b) When not forced and the stored access token is still valid (> 15s remaining),
            // do not pre-fail 10 minutes early during preExpiryLeadTime without an OAuth client.
            if !force,
               !currentCreds.accessToken.isEmpty,
               let currentExp = currentCreds.expiresAt,
               currentExp > now.addingTimeInterval(15)
            {
                var stillValid = account
                stillValid.oauthClientKey = stillValid.oauthClientKey ?? boundClientKey
                stillValid.tokenExpiresAt = currentExp
                return stillValid
            }

            guard !syncedCreds.refreshToken.isEmpty else {
                throw ProviderAdapterError.quarantinable(
                    reason: .invalidGrant,
                    message: "Antigravity account '\(account.id.rawValue)' has no refresh_token available."
                )
            }

            // (c) Attempt isolated local `agy` CLI refresh fallback without touching live ~/.gemini.
            if let cliRefreshed = try await refreshViaLocalAgyCLIIfAvailable(
                account: synced,
                currentCreds: syncedCreds,
                boundClientKey: boundClientKey,
                isActive: isActive,
                now: now
            ) {
                return cliRefreshed
            }

            // (d) Neither OAuth client config nor local `agy` CLI refresh yielded a fresh token.
            throw ProviderAdapterError.unsupportedOperation(
                "Antigravity session expired - run 'agy login' in Terminal and sync, or configure an OAuth client in Settings."
            )
        }

        guard !currentCreds.refreshToken.isEmpty else {
            throw ProviderAdapterError.quarantinable(
                reason: .invalidGrant,
                message: "Antigravity account '\(account.id.rawValue)' has no refresh_token available."
            )
        }

        let decoded: GoogleTokenResponse
        let resolvedClientKey: AntigravityOAuthClientKey
        do {
            (decoded, resolvedClientKey) = try await executeOAuthTokenRefresh(
                accountID: account.id,
                refreshToken: currentCreds.refreshToken,
                clientKey: effectiveClientKey,
                allowAlternateClientFallback: effectiveAllowAlternate,
                prefetchedClientConfig: prefetchedClientConfig
            )
        } catch let error as ProviderAdapterError {
            if case .quarantinable(reason: .oauthClientMismatch, _) = error,
               boundClientKey == .enterprise,
               let cliRefreshed = try await refreshViaLocalAgyCLIIfAvailable(
                   account: account,
                   currentCreds: currentCreds,
                   boundClientKey: boundClientKey,
                   isActive: isActive,
                   now: now
               )
            {
                return cliRefreshed
            }
            throw error
        }

        let updatedCreds: AntigravityOAuthCredentials = try await {
            await acquireVaultSlot(account.credentialSlotID)
            defer { releaseVaultSlot(account.credentialSlotID) }

            let latestStored: AntigravityOAuthCredentials
            if let raw = try? await keychainStore.readCredentials(slotID: account.credentialSlotID),
               case let .antigravity(stored) = raw
            {
                latestStored = stored
            } else {
                latestStored = currentCreds
            }

            let newExpiresAt = decoded.expiresIn.map { now.addingTimeInterval(TimeInterval($0)) }
                ?? latestStored.expiresAt
                ?? currentCreds.expiresAt
            let rotatedRefresh = decoded.refreshToken.flatMap { $0.isEmpty ? nil : $0 }
            let effectiveRefreshToken = rotatedRefresh
                ?? (latestStored.refreshToken.isEmpty ? currentCreds.refreshToken : latestStored.refreshToken)

            let shouldAdoptDecodedToken: Bool
            if let newExp = newExpiresAt, let existingExp = latestStored.expiresAt {
                shouldAdoptDecodedToken = newExp >= existingExp || rotatedRefresh != nil
            } else {
                shouldAdoptDecodedToken = true
            }

            // Never advance `preSwitchLiveExpiresAt` or record `decoded.accessToken` as a live-disk token here;
            // live watermarks advance ONLY after `syncRefreshedActiveCredentialsToLiveIfMatching` commits to disk.
            let preservedFloor = latestStored.preSwitchLiveExpiresAt
                ?? Self.earlierDate(latestStored.expiresAt, account.tokenExpiresAt)
            var preservedSeen = latestStored.seenLiveTokens
            if latestStored.preSwitchLiveExpiresAt == nil,
               preservedSeen.isEmpty,
               (account.tokenExpiresAt == nil || latestStored.expiresAt == account.tokenExpiresAt)
            {
                preservedSeen = Self.recordingLiveDiskToken(
                    on: latestStored,
                    liveAccessToken: latestStored.accessToken,
                    liveExpiresAt: preservedFloor,
                    advanceFloorToTokenExpiry: false
                ).seenLiveTokens
            }

            let candidate: AntigravityOAuthCredentials
            if shouldAdoptDecodedToken {
                candidate = AntigravityOAuthCredentials(
                    accessToken: decoded.accessToken,
                    refreshToken: effectiveRefreshToken,
                    idToken: decoded.idToken ?? latestStored.idToken ?? currentCreds.idToken,
                    tokenType: decoded.tokenType ?? latestStored.tokenType,
                    scope: decoded.scope ?? latestStored.scope ?? currentCreds.scope,
                    expiresAt: newExpiresAt,
                    oauthClientKey: resolvedClientKey.rawValue,
                    preSwitchLiveExpiresAt: preservedFloor,
                    seenLiveTokens: preservedSeen
                )
                if decoded.idToken != nil {
                    try Self.verifyCredentialsMatchAccount(candidate, account: account)
                }
            } else {
                candidate = AntigravityOAuthCredentials(
                    accessToken: latestStored.accessToken,
                    refreshToken: effectiveRefreshToken,
                    idToken: latestStored.idToken ?? decoded.idToken ?? currentCreds.idToken,
                    tokenType: latestStored.tokenType,
                    scope: latestStored.scope ?? decoded.scope ?? currentCreds.scope,
                    expiresAt: latestStored.expiresAt,
                    oauthClientKey: resolvedClientKey.rawValue,
                    preSwitchLiveExpiresAt: preservedFloor,
                    seenLiveTokens: preservedSeen
                )
            }

            try await keychainStore.writeCredentials(.antigravity(candidate), slotID: account.credentialSlotID)
            return candidate
        }()

        var updatedAccount = account
        updatedAccount.oauthClientKey = resolvedClientKey
        updatedAccount.tokenExpiresAt = updatedCreds.expiresAt
        updatedAccount.lastRefreshedAt = now
        updatedAccount.updatedAt = now

        if isActive {
            try await syncRefreshedActiveCredentialsToLiveIfMatching(
                account: updatedAccount,
                credentials: updatedCreds,
                now: now
            )
        }

        logger.info(
            category: "antigravity.oauth",
            "Refreshed OAuth credentials for account \(account.id.rawValue) via \(resolvedClientKey.rawValue)"
        )
        return updatedAccount
    }

    private static func locateAgyExecutable(
        homeDirectory: URL,
        processEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        let fm = FileManager.default
        var candidates: [String] = [
            homeDirectory
                .appendingPathComponent(".local", isDirectory: true)
                .appendingPathComponent("bin", isDirectory: true)
                .appendingPathComponent("agy", isDirectory: false)
                .path,
            fm.homeDirectoryForCurrentUser
                .appendingPathComponent(".local", isDirectory: true)
                .appendingPathComponent("bin", isDirectory: true)
                .appendingPathComponent("agy", isDirectory: false)
                .path,
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ]

        if let rawPath = processEnvironment["PATH"], !rawPath.isEmpty {
            for segment in rawPath.split(separator: ":") {
                let trimmed = String(segment).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let candidate = URL(fileURLWithPath: trimmed, isDirectory: true)
                    .appendingPathComponent("agy", isDirectory: false)
                    .path
                candidates.append(candidate)
            }
        }

        var seen: Set<String> = []
        for candidate in candidates {
            let normalized = URL(fileURLWithPath: candidate).standardizedFileURL.path
            guard seen.insert(normalized).inserted else { continue }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: normalized, isDirectory: &isDir),
               !isDir.boolValue,
               fm.isExecutableFile(atPath: normalized)
            {
                return normalized
            }
        }
        return nil
    }

    private func refreshViaLocalAgyCLIIfAvailable(
        account: AccountProfile,
        currentCreds: AntigravityOAuthCredentials,
        boundClientKey: AntigravityOAuthClientKey,
        isActive: Bool,
        now: Date
    ) async throws -> AccountProfile? {
        guard !currentCreds.refreshToken.isEmpty,
              let agyPath = Self.locateAgyExecutable(homeDirectory: environment.homeDirectory)
        else {
            return nil
        }

        _ = Self.sweepOrphanRefreshDirectoriesSync(
            olderThanSeconds: 60,
            wallClockNow: Date()
        )

        let fm = FileManager.default
        var probesRoot = Self.agyRefreshProbesRootURL
        let tempHome = probesRoot
            .appendingPathComponent("turna-agy-refresh-\(UUID().uuidString.lowercased())", isDirectory: true)
        Self.registerActiveStagingDirectory(tempHome)
        defer {
            Self.securelyPurgeRefreshStagingDirectory(tempHome)
            Self.unregisterActiveStagingDirectory(tempHome)
        }
        do {
            try fm.createDirectory(
                at: probesRoot,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            _ = Darwin.chmod(probesRoot.path, mode_t(0o700))
            var excludedValues = URLResourceValues()
            excludedValues.isExcludedFromBackup = true
            try? probesRoot.setResourceValues(excludedValues)

            try fm.createDirectory(
                at: tempHome,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            _ = Darwin.chmod(tempHome.path, mode_t(0o700))
        } catch {
            logger.warning(
                category: "antigravity.oauth",
                "Failed to create isolated temp directory for local agy CLI refresh fallback: \(LogRedactor.redact(error.localizedDescription))"
            )
            return nil
        }

        let tempConfigDir = tempHome.appendingPathComponent(".config", isDirectory: true)
        let tempGeminiDir = tempHome.appendingPathComponent(".gemini", isDirectory: true)
        let tempTokenURL = tempGeminiDir
            .appendingPathComponent("antigravity-cli", isDirectory: true)
            .appendingPathComponent("antigravity-oauth-token", isDirectory: false)
        let tempGoogleAccountsURL = tempGeminiDir
            .appendingPathComponent("google_accounts.json", isDirectory: false)
        let stagingStore = AtomicFileStore()

        do {
            try fm.createDirectory(
                at: tempConfigDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let tokenData = try Self.encodeAgyOAuthTokenFilePayload(
                currentCreds,
                accountClientKey: account.oauthClientKey ?? boundClientKey,
                email: account.email,
                now: now
            )
            try stagingStore.writeData(
                tokenData,
                to: tempTokenURL,
                permissions: 0o600,
                directoryPermissions: 0o700
            )
            if let email = account.email?.trimmingCharacters(in: .whitespacesAndNewlines),
               !email.isEmpty
            {
                let googleAccountsPayload: [String: Any] = [
                    "active": email,
                    "old": [String](),
                ]
                let googleAccountsData = try JSONSerialization.data(
                    withJSONObject: googleAccountsPayload,
                    options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                )
                try stagingStore.writeData(
                    googleAccountsData,
                    to: tempGoogleAccountsURL,
                    permissions: 0o600,
                    directoryPermissions: 0o700
                )
            }
        } catch {
            logger.warning(
                category: "antigravity.oauth",
                "Failed to stage isolated credentials for local agy CLI refresh fallback: \(LogRedactor.redact(error.localizedDescription))"
            )
            return nil
        }

        let inheritedEnvKeys = [
            "PATH",
            "TMPDIR",
            "USER",
            "LANG",
            "SSL_CERT_FILE",
            "HTTPS_PROXY",
            "HTTP_PROXY",
            "ALL_PROXY",
            "NO_PROXY",
        ]
        let hostEnv = ProcessInfo.processInfo.environment
        var subprocessEnv: [String: String] = [:]
        for key in inheritedEnvKeys {
            if let value = hostEnv[key], !value.isEmpty {
                subprocessEnv[key] = value
            }
        }
        subprocessEnv["HOME"] = tempHome.path
        subprocessEnv["XDG_CONFIG_HOME"] = tempConfigDir.path
        subprocessEnv["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] = "1"
        subprocessEnv["AGY_UNIFIED_LOGIN"] = "0"

        let request = SubprocessRequest(
            executablePath: agyPath,
            arguments: ["models"],
            environment: subprocessEnv,
            workingDirectoryPath: tempHome.path,
            timeoutSeconds: 15.0
        )

        let result: SubprocessResult
        do {
            result = try await subprocessRunner.run(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch SubprocessError.cancelled {
            throw CancellationError()
        } catch {
            logger.warning(
                category: "antigravity.oauth",
                "Local agy CLI refresh fallback failed to execute: \(LogRedactor.redact(error.localizedDescription))"
            )
            return nil
        }

        if result.timedOut {
            logger.warning(
                category: "antigravity.oauth",
                "Local agy CLI refresh fallback timed out for account \(account.id.rawValue)."
            )
            return nil
        }

        guard let refreshedData = try? stagingStore.readDataIfExists(at: tempTokenURL),
              !refreshedData.isEmpty,
              let parsed = AntigravityJSONHelpers.parseOAuthTokenPayloadWithIdentity(refreshedData),
              !parsed.hasConflictingEmailMetadata
        else {
            return nil
        }

        let refreshedCreds = parsed.credentials
        guard !refreshedCreds.accessToken.isEmpty,
              refreshedCreds.accessToken != currentCreds.accessToken
        else {
            return nil
        }
        if let exp = refreshedCreds.expiresAt, exp <= now {
            return nil
        }

        let accountEmailLower = account.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parsedEmailLower = parsed.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let accountEmailLower, !accountEmailLower.isEmpty,
           let parsedEmailLower, !parsedEmailLower.isEmpty,
           parsedEmailLower != accountEmailLower
        {
            logger.warning(
                category: "antigravity.oauth",
                "Local agy CLI refresh fallback returned credentials for a different email than account \(account.id.rawValue); ignoring."
            )
            return nil
        }

        if !refreshedCreds.refreshToken.isEmpty,
           refreshedCreds.refreshToken != currentCreds.refreshToken,
           let accountEmailLower, !accountEmailLower.isEmpty,
           parsedEmailLower != accountEmailLower
        {
            logger.warning(
                category: "antigravity.oauth",
                "Local agy CLI refresh fallback rotated refresh_token without matching account identity for \(account.id.rawValue); ignoring."
            )
            return nil
        }

        do {
            try Self.verifyCredentialsMatchAccount(refreshedCreds, account: account)
        } catch {
            logger.warning(
                category: "antigravity.oauth",
                "Local agy CLI refresh fallback failed account identity check for \(account.id.rawValue); ignoring."
            )
            return nil
        }

        let updatedCreds: AntigravityOAuthCredentials = try await {
            await acquireVaultSlot(account.credentialSlotID)
            defer { releaseVaultSlot(account.credentialSlotID) }

            let latestStored: AntigravityOAuthCredentials
            if let raw = try? await keychainStore.readCredentials(slotID: account.credentialSlotID),
               case let .antigravity(stored) = raw
            {
                latestStored = stored
            } else {
                latestStored = currentCreds
            }

            let vaultRefreshChangedConcurrently = !latestStored.refreshToken.isEmpty
                && latestStored.refreshToken != currentCreds.refreshToken
            if vaultRefreshChangedConcurrently {
                return latestStored
            }

            let cliDidRotateRefresh = !refreshedCreds.refreshToken.isEmpty
                && refreshedCreds.refreshToken != currentCreds.refreshToken
            let rotatedRefresh = cliDidRotateRefresh ? refreshedCreds.refreshToken : nil
            let preservedStoredRefresh = latestStored.refreshToken.isEmpty
                ? currentCreds.refreshToken
                : latestStored.refreshToken
            let effectiveRefreshToken = rotatedRefresh ?? preservedStoredRefresh
            let newExpiresAt = refreshedCreds.expiresAt
                ?? ((latestStored.expiresAt.map { $0 > now } ?? false) ? latestStored.expiresAt : nil)

            let shouldAdoptRefreshedToken: Bool
            if let newExp = newExpiresAt, let existingExp = latestStored.expiresAt {
                shouldAdoptRefreshedToken = newExp >= existingExp || rotatedRefresh != nil
            } else {
                shouldAdoptRefreshedToken = true
            }

            let preservedFloor = latestStored.preSwitchLiveExpiresAt
                ?? Self.earlierDate(latestStored.expiresAt, account.tokenExpiresAt)
            var preservedSeen = latestStored.seenLiveTokens
            if latestStored.preSwitchLiveExpiresAt == nil,
               preservedSeen.isEmpty,
               (account.tokenExpiresAt == nil || latestStored.expiresAt == account.tokenExpiresAt)
            {
                preservedSeen = Self.recordingLiveDiskToken(
                    on: latestStored,
                    liveAccessToken: latestStored.accessToken,
                    liveExpiresAt: preservedFloor,
                    advanceFloorToTokenExpiry: false
                ).seenLiveTokens
            }

            let resolvedClientKeyString: String
            if !latestStored.oauthClientKey.isEmpty {
                resolvedClientKeyString = latestStored.oauthClientKey
            } else if !refreshedCreds.oauthClientKey.isEmpty {
                resolvedClientKeyString = refreshedCreds.oauthClientKey
            } else {
                resolvedClientKeyString = (account.oauthClientKey ?? boundClientKey).rawValue
            }

            let candidate: AntigravityOAuthCredentials
            if shouldAdoptRefreshedToken {
                candidate = AntigravityOAuthCredentials(
                    accessToken: refreshedCreds.accessToken,
                    refreshToken: effectiveRefreshToken,
                    idToken: refreshedCreds.idToken ?? latestStored.idToken ?? currentCreds.idToken,
                    tokenType: refreshedCreds.tokenType.isEmpty ? latestStored.tokenType : refreshedCreds.tokenType,
                    scope: refreshedCreds.scope ?? latestStored.scope ?? currentCreds.scope,
                    expiresAt: newExpiresAt,
                    oauthClientKey: resolvedClientKeyString,
                    preSwitchLiveExpiresAt: preservedFloor,
                    seenLiveTokens: preservedSeen
                )
            } else {
                candidate = AntigravityOAuthCredentials(
                    accessToken: latestStored.accessToken,
                    refreshToken: effectiveRefreshToken,
                    idToken: latestStored.idToken ?? refreshedCreds.idToken ?? currentCreds.idToken,
                    tokenType: latestStored.tokenType,
                    scope: latestStored.scope ?? refreshedCreds.scope ?? currentCreds.scope,
                    expiresAt: latestStored.expiresAt,
                    oauthClientKey: resolvedClientKeyString,
                    preSwitchLiveExpiresAt: preservedFloor,
                    seenLiveTokens: preservedSeen
                )
            }

            try await keychainStore.writeCredentials(.antigravity(candidate), slotID: account.credentialSlotID)
            return candidate
        }()

        var updatedAccount = account
        updatedAccount.oauthClientKey = updatedAccount.oauthClientKey ?? boundClientKey
        updatedAccount.tokenExpiresAt = updatedCreds.expiresAt
        updatedAccount.lastRefreshedAt = now
        updatedAccount.updatedAt = now

        if isActive {
            try await syncRefreshedActiveCredentialsToLiveIfMatching(
                account: updatedAccount,
                credentials: updatedCreds,
                now: now
            )
        }

        logger.info(
            category: "antigravity.oauth",
            "Refreshed OAuth credentials for account \(account.id.rawValue) via isolated local agy CLI fallback"
        )
        return updatedAccount
    }

    private func executeOAuthTokenRefresh(
        accountID: AccountID,
        refreshToken: String,
        clientKey: AntigravityOAuthClientKey,
        allowAlternateClientFallback: Bool,
        prefetchedClientConfig: AntigravityOAuthClientConfig? = nil
    ) async throws -> (GoogleTokenResponse, AntigravityOAuthClientKey) {
        let resolvedClientConfig: AntigravityOAuthClientConfig?
        if let prefetchedClientConfig {
            resolvedClientConfig = prefetchedClientConfig
        } else {
            resolvedClientConfig = try await oauthClientProvider.clientConfig(for: clientKey)
        }
        guard let clientConfig = resolvedClientConfig else {
            throw ProviderAdapterError.unsupportedOperation(
                "Antigravity session expired - run 'agy login' in Terminal and sync, or configure an OAuth client in Settings."
            )
        }

        guard clientConfig.clientKey == clientKey else {
            throw ProviderAdapterError.quarantinable(
                reason: .oauthClientMismatch,
                message: "OAuth client provider returned mismatched clientKey for bound channel '\(clientKey.rawValue)'."
            )
        }

        let formBody = AntigravityFormEncoding.encode([
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", clientConfig.clientID),
            ("client_secret", clientConfig.clientSecret),
        ])

        let request = HTTPRequest(
            url: AntigravityProtocolConstants.googleTokenEndpoint,
            method: .post,
            headers: [
                "Content-Type": "application/x-www-form-urlencoded",
                "Accept": "application/json",
            ],
            body: formBody,
            timeoutSeconds: 15.0
        )

        var didRetryInvalidGrant = false
        while true {
            let response: HTTPResponse
            do {
                response = try await httpTransport.send(request)
            } catch let error as ProviderAdapterError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ProviderAdapterError.transientNetwork(
                    message: "Google OAuth refresh transport error: \(error.localizedDescription)"
                )
            }

            if (200...299).contains(response.statusCode) {
                try Self.guardAgainstCaptivePortalHTML(headers: response.headers, body: response.body)
                guard let decoded = try? JSONDecoder().decode(GoogleTokenResponse.self, from: response.body),
                      !decoded.accessToken.isEmpty
                else {
                    throw ProviderAdapterError.invalidResponse(
                        message: "Failed to decode Google OAuth refresh token response."
                    )
                }
                return (decoded, clientKey)
            }

            let oauthError = AntigravityJSONHelpers.parseOAuthError(from: response.body)
            let code = (oauthError.error ?? "").lowercased()
            let detail = oauthError.description ?? "HTTP \(response.statusCode)"

            if code == "unauthorized_client" || code == "invalid_client" {
                if allowAlternateClientFallback {
                    let alternateKey: AntigravityOAuthClientKey = (clientKey == .enterprise) ? .gcp : .enterprise
                    logger.info(
                        category: "antigravity.oauth",
                        "Inferred OAuth channel '\(clientKey.rawValue)' returned \(code) for account \(accountID.rawValue); retrying once with '\(alternateKey.rawValue)'."
                    )
                    return try await executeOAuthTokenRefresh(
                        accountID: accountID,
                        refreshToken: refreshToken,
                        clientKey: alternateKey,
                        allowAlternateClientFallback: false
                    )
                }
                // STRICT INVARIANT: explicitly bound accounts immediately quarantine with .oauthClientMismatch.
                logger.warning(
                    category: "antigravity.oauth",
                    "Quarantining account \(accountID.rawValue): \(code) for bound channel \(clientKey.rawValue)"
                )
                throw ProviderAdapterError.quarantinable(
                    reason: .oauthClientMismatch,
                    message: "Google OAuth rejected refresh for bound channel '\(clientKey.rawValue)' (\(code))."
                )
            }

            if code == "revoked" || code == "token_revoked" {
                throw ProviderAdapterError.quarantinable(
                    reason: .revoked,
                    message: "Google OAuth refresh token has been revoked: \(detail)"
                )
            }

            if code == "invalid_grant" {
                if !didRetryInvalidGrant {
                    didRetryInvalidGrant = true
                    logger.warning(
                        category: "antigravity.oauth",
                        "Google OAuth returned invalid_grant for account \(accountID.rawValue); retrying once after 300ms."
                    )
                    try await Task.sleep(nanoseconds: 300_000_000)
                    continue
                }
                if detail.lowercased().contains("revoked") {
                    throw ProviderAdapterError.quarantinable(
                        reason: .revoked,
                        message: "Google OAuth refresh token was revoked: \(detail)"
                    )
                }
                throw ProviderAdapterError.quarantinable(
                    reason: .invalidGrant,
                    message: "Google OAuth refresh token is invalid or expired (invalid_grant): \(detail)"
                )
            }

            if code == "invalid_token" {
                throw ProviderAdapterError.quarantinable(
                    reason: .invalidToken,
                    message: "Google OAuth token rejected (invalid_token): \(detail)"
                )
            }

            if response.statusCode == 429 {
                let retryAfter = Self.parseRetryAfter(from: response.headers)
                throw ProviderAdapterError.rateLimited(
                    retryAfterSeconds: retryAfter,
                    message: "Google OAuth token endpoint rate limited (HTTP 429)."
                )
            }

            if (500...599).contains(response.statusCode) {
                throw ProviderAdapterError.transientNetwork(
                    message: "Google OAuth refresh returned HTTP \(response.statusCode): \(detail)"
                )
            }

            throw ProviderAdapterError.invalidResponse(
                message: "Google OAuth refresh failed with HTTP \(response.statusCode): \(detail)"
            )
        }
    }

    private func adoptFresherLiveTokenIfFreshEnough(
        for account: AccountProfile,
        now: Date
    ) async throws -> AccountProfile? {
        let synced = try await syncFresherLiveTokenBackIfApplicable(for: account, now: now)
        if let exp = synced.tokenExpiresAt, exp.timeIntervalSince(now) > preExpiryLeadTime {
            return synced
        }
        return nil
    }

    /// One-time repair that rewrites a matching live `gemini/antigravity` Keychain entry via
    /// `/usr/bin/security -i` (`-A`) even while the token is still fresh, restoring the `apple-tool:`
    /// XARA partition immediately on upgrade without triggering any Keychain decrypt prompt.
    public func repairLiveKeychainPartitionIfMatching(
        activeAccount: AccountProfile,
        now: Date = Date()
    ) async throws -> Bool {
        guard activeAccount.provider == .antigravity,
              let accountEmail = activeAccount.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !accountEmail.isEmpty
        else {
            return false
        }

        let lockSpecs = ProviderLockHierarchy.antigravitySwitchLocks(
            locksDirectory: environment.turnaPaths.locksDirURL
        )
        let heldLocks = try await lockManager.acquireOrdered(lockSpecs)
        defer {
            heldLocks.releaseAll()
        }

        guard !hasConflictingLiveDiskEmails() else {
            return false
        }

        let liveEmail = try await readLiveActiveEmailWithFallback(allowKeychainRead: false)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let liveEmail, liveEmail == accountEmail else {
            return false
        }

        let rawDiskCreds = try await readFreshestLiveToken(
            allowKeychainRead: false,
            matchingEmail: accountEmail,
            allowUnlabelledFallback: false
        )
        let diskCreds: AntigravityOAuthCredentials?
        if let rawDiskCreds,
           (try? Self.verifyCredentialsMatchAccount(rawDiskCreds, account: activeAccount)) != nil
        {
            diskCreds = rawDiskCreds
        } else {
            diskCreds = nil
        }
        let vaultCreds = try? await loadStoredCredentials(for: activeAccount)
        let resolvedCreds: AntigravityOAuthCredentials
        if let diskCreds, let vaultCreds {
            resolvedCreds = Self.isLessFresh(diskCreds, than: vaultCreds) ? vaultCreds : diskCreds
        } else if let diskCreds {
            resolvedCreds = diskCreds
        } else if let vaultCreds {
            resolvedCreds = vaultCreds
        } else {
            return false
        }

        let keychainPayload = try Self.encodeAgyKeychainPayload(
            resolvedCreds,
            accountClientKey: activeAccount.oauthClientKey,
            email: activeAccount.email,
            now: now
        )
        let previousKeychainBackup = await readLiveDiskKeychainBackupPayload(
            matchingEmail: accountEmail,
            fallbackAccount: activeAccount,
            now: now
        )
        try await sharedKeychainBridge.writeSecret(
            keychainPayload,
            service: TurnaKeychainConstants.antigravityService,
            account: TurnaKeychainConstants.antigravityAccount,
            allowAllApplications: true,
            skipLiveBackupRead: true,
            rollbackBackupData: previousKeychainBackup
        )
        return true
    }

    private func syncRefreshedActiveCredentialsToLiveIfMatching(
        account: AccountProfile,
        credentials: AntigravityOAuthCredentials,
        now: Date
    ) async throws {
        guard let accountEmail = account.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !accountEmail.isEmpty
        else {
            return
        }

        let lockSpecs = ProviderLockHierarchy.antigravitySwitchLocks(
            locksDirectory: environment.turnaPaths.locksDirURL
        )
        let heldLocks = try await lockManager.acquireOrdered(lockSpecs)
        defer {
            heldLocks.releaseAll()
        }

        guard !hasActiveUnifiedSessionOnDisk(), !hasConflictingLiveDiskEmails() else {
            return
        }

        let liveEmail = try await readLiveActiveEmailWithFallback(allowKeychainRead: false)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let liveEmail, liveEmail == accountEmail else {
            return
        }

        let keychainPayload = try Self.encodeAgyKeychainPayload(
            credentials,
            accountClientKey: account.oauthClientKey,
            email: account.email,
            now: now
        )
        let agyTokenPayload = try Self.encodeAgyOAuthTokenFilePayload(
            credentials,
            accountClientKey: account.oauthClientKey,
            email: account.email,
            now: now
        )
        let oauthCredsPayload = try Self.encodeOAuthCredsPayload(credentials)
        let jetskiStandalonePayload = try Self.encodeJetskiStandalonePayload(
            credentials,
            accountClientKey: account.oauthClientKey,
            email: account.email,
            now: now
        )
        let writeLegacyAgyToken = shouldWriteLegacyAgyOAuthToken()

        var resolvedKeychainBackup = await readLiveDiskKeychainBackupPayload(
            matchingEmail: accountEmail,
            fallbackAccount: nil,
            now: now
        )
        if resolvedKeychainBackup == nil {
            do {
                resolvedKeychainBackup = try await sharedKeychainBridge.readSecret(
                    service: TurnaKeychainConstants.antigravityService,
                    account: TurnaKeychainConstants.antigravityAccount
                )
            } catch {
                throw ProviderAdapterError.switchTransactionFailed(
                    step: "backup-keychain",
                    rolledBack: true,
                    message: "Failed to back up existing Antigravity Keychain entry before active refresh sync: \(error.localizedDescription)"
                )
            }
        }
        let previousKeychainBackup = resolvedKeychainBackup

        try await sharedKeychainBridge.writeSecret(
            keychainPayload,
            service: TurnaKeychainConstants.antigravityService,
            account: TurnaKeychainConstants.antigravityAccount,
            allowAllApplications: true,
            skipLiveBackupRead: true,
            rollbackBackupData: previousKeychainBackup
        )

        let transaction = AtomicFileTransaction(
            fileStore: fileStore,
            rollbackStore: rollbackFileStore
        )

        do {
            try transaction.writeData(
                agyTokenPayload,
                to: environment.agyOAuthTokenURL,
                permissions: 0o600,
                directoryPermissions: 0o700,
                refreshModificationDate: true
            )
            if writeLegacyAgyToken {
                try transaction.writeData(
                    agyTokenPayload,
                    to: environment.legacyAgyOAuthTokenURL,
                    permissions: 0o600,
                    directoryPermissions: 0o700,
                    refreshModificationDate: true
                )
            }
            try transaction.writeData(
                oauthCredsPayload,
                to: environment.oauthCredsURL,
                permissions: 0o600,
                directoryPermissions: 0o700,
                refreshModificationDate: true
            )
            try transaction.writeData(
                jetskiStandalonePayload,
                to: environment.jetskiStandaloneOAuthTokenURL,
                permissions: 0o600,
                directoryPermissions: 0o700,
                refreshModificationDate: true
            )
            transaction.commit()
        } catch {
            try? transaction.rollback()
            if let previousKeychainBackup {
                try? await sharedKeychainBridge.writeSecret(
                    previousKeychainBackup,
                    service: TurnaKeychainConstants.antigravityService,
                    account: TurnaKeychainConstants.antigravityAccount,
                    allowAllApplications: true,
                    skipLiveBackupRead: true,
                    rollbackBackupData: nil
                )
            } else {
                try? await sharedKeychainBridge.deleteSecret(
                    service: TurnaKeychainConstants.antigravityService,
                    account: TurnaKeychainConstants.antigravityAccount
                )
            }
            throw ProviderAdapterError.switchTransactionFailed(
                step: "sync-active-refresh",
                rolledBack: true,
                message: "Failed to sync refreshed active credentials to live storage: \(error.localizedDescription)"
            )
        }

        _ = await stampLiveDiskWatermarkInVault(
            slotID: account.credentialSlotID,
            fallbackCredentials: credentials,
            liveAccessToken: credentials.accessToken,
            liveExpiresAt: credentials.expiresAt,
            advanceFloorToTokenExpiry: true
        )
    }

    // MARK: - ManagedProviderAdapter: 5-Target Atomic Switch

    public func performAtomicSwitch(
        to targetAccount: AccountProfile,
        knownAccounts: [AccountProfile],
        now: Date
    ) async throws -> ProviderSwitchResult {
        guard targetAccount.provider == .antigravity else {
            throw ProviderAdapterError.mismatchedProvider(expected: .antigravity, actual: targetAccount.provider)
        }

        // 1. Pre-switch freshen via bound oauthClientKey if expired or <= 600s (isActive: false to avoid nested lock).
        var refreshedTarget = try await refreshCredentialsIfNeeded(
            for: targetAccount,
            isActive: false,
            force: false,
            now: now
        )
        let targetCreds = try await loadStoredCredentials(for: refreshedTarget)
        let targetEmail = refreshedTarget.email?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !targetEmail.isEmpty else {
            throw ProviderAdapterError.switchTransactionFailed(
                step: "validate-target",
                rolledBack: true,
                message: "Target Antigravity account '\(refreshedTarget.id.rawValue)' has no email address for google_accounts.json."
            )
        }

        // 2. Acquire Antigravity switch mutex lock (60s stale).
        let lockSpecs = ProviderLockHierarchy.antigravitySwitchLocks(
            locksDirectory: environment.turnaPaths.locksDirURL
        )
        let heldLocks = try await lockManager.acquireOrdered(lockSpecs)
        defer {
            heldLocks.releaseAll()
        }

        // 3. Save-before-switch: inspect live state, sync fresher token & missing device_profile back.
        var updatedAccounts: [AccountProfile] = []
        var newlyDetectedAccounts: [AccountProfile] = []

        var liveEmail = try await readLiveActiveEmailWithFallback(allowKeychainRead: false)
        var liveEmailLower = liveEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let liveDeviceProfile = try readLiveStorageDeviceProfile()
        var cachedKeychainLiveData: Data?

        func resolveMatchedPrevious(emailLower: String?) -> AccountProfile? {
            if let emailLower, !emailLower.isEmpty {
                return knownAccounts.first { candidate in
                    guard candidate.provider == .antigravity else { return false }
                    return candidate.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == emailLower
                }
            }
            return knownAccounts.first { candidate in
                candidate.provider == .antigravity && candidate.health == .active && candidate.id != refreshedTarget.id
            }
        }

        var matchedPrevious = resolveMatchedPrevious(emailLower: liveEmailLower)

        // If no disk identity exists and no known previous account matches, probe Keychain once so
        // Keychain-only unmanaged logins are preserved (or switch aborts fail-closed if unreadable).
        if liveEmailLower == nil, matchedPrevious == nil {
            do {
                if let kcData = try await sharedKeychainBridge.readSecret(
                    service: TurnaKeychainConstants.antigravityService,
                    account: TurnaKeychainConstants.antigravityAccount
                ) {
                    cachedKeychainLiveData = kcData
                    if let parsedKC = AntigravityJSONHelpers.parseOAuthTokenPayloadWithEmail(kcData),
                       let kcEmail = parsedKC.email?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !kcEmail.isEmpty
                    {
                        liveEmail = kcEmail
                        liveEmailLower = kcEmail.lowercased()
                        matchedPrevious = resolveMatchedPrevious(emailLower: liveEmailLower)
                    }
                }
            } catch {
                throw ProviderAdapterError.switchTransactionFailed(
                    step: "save-before-switch",
                    rolledBack: true,
                    message: "Failed to inspect Keychain-only live Antigravity login before switch: \(error.localizedDescription)"
                )
            }
        }

        var capturedPreviousProfile: AntigravityDeviceProfile?
        var outgoingPreviousAccount: AccountProfile?
        var outgoingLiveTokenSnapshot: AntigravityOAuthCredentials?
        if var previous = matchedPrevious, previous.id != refreshedTarget.id {
            outgoingLiveTokenSnapshot = await readVerifiedOutgoingLiveToken(
                for: previous,
                cachedKeychainData: cachedKeychainLiveData
            )
            let synced: AccountProfile
            do {
                synced = try await syncFresherLiveTokenBackIfApplicable(for: previous, now: now)
            } catch let error as ProviderAdapterError {
                if case .quarantinable = error {
                    logger.warning(
                        category: "antigravity.switch",
                        "Skipping save-before-switch token sync for outgoing account \(previous.id.rawValue): \(error.localizedDescription)"
                    )
                    synced = previous
                } else {
                    throw error
                }
            }
            var didModify = (synced != previous)
            previous = synced
            if previous.deviceProfile == nil, let liveDeviceProfile {
                previous.deviceProfile = liveDeviceProfile
                previous.updatedAt = now
                didModify = true
            }
            if previous.health == .active {
                previous.health = .ready
                previous.updatedAt = now
                didModify = true
            }
            capturedPreviousProfile = previous.deviceProfile
            outgoingPreviousAccount = previous
            if didModify {
                updatedAccounts.append(previous)
            }
        } else if let liveEmail, !liveEmail.isEmpty,
                  liveEmailLower != targetEmail.lowercased(),
                  matchedPrevious == nil
        {
            // Preserve unknown live login as a newly detected account rather than discarding it.
            // Prefer disk tokens matching `liveEmailLower`; if disk lacks credentials for this
            // unmanaged account, fall back to Keychain and abort fail-closed if unreadable or unsavable.
            var liveToken = try await readFreshestLiveToken(
                allowKeychainRead: false,
                matchingEmail: liveEmailLower
            )
            if liveToken == nil {
                if cachedKeychainLiveData == nil {
                    do {
                        cachedKeychainLiveData = try await sharedKeychainBridge.readSecret(
                            service: TurnaKeychainConstants.antigravityService,
                            account: TurnaKeychainConstants.antigravityAccount
                        )
                    } catch {
                        throw ProviderAdapterError.switchTransactionFailed(
                            step: "save-before-switch",
                            rolledBack: true,
                            message: "Failed to read Keychain credentials for unmanaged live Antigravity account before switch: \(error.localizedDescription)"
                        )
                    }
                }
                if let kcData = cachedKeychainLiveData,
                   let parsedKC = AntigravityJSONHelpers.parseOAuthTokenPayloadWithEmail(kcData)
                {
                    let parsedEmailLower = parsedKC.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if parsedEmailLower == nil || parsedEmailLower == liveEmailLower {
                        liveToken = parsedKC.credentials
                    }
                }
            }
            let detectedClientKey = liveToken.flatMap { AntigravityJSONHelpers.parseOAuthClientKey($0.oauthClientKey) }
            let detectedID = AccountID("antigravity-live-\(UUID().uuidString.lowercased())")
            let detectedProfile = AccountProfile(
                id: detectedID,
                provider: .antigravity,
                label: liveEmail,
                email: liveEmail,
                oauthClientKey: detectedClientKey,
                health: .ready,
                importSource: .liveDetected,
                tokenExpiresAt: liveToken?.expiresAt,
                lastRefreshedAt: now,
                deviceProfile: liveDeviceProfile,
                createdAt: now,
                updatedAt: now
            )
            if let liveToken {
                let watermarkedDetected = Self.recordingLiveDiskToken(
                    on: liveToken,
                    liveAccessToken: liveToken.accessToken,
                    liveExpiresAt: liveToken.expiresAt,
                    advanceFloorToTokenExpiry: true
                )
                do {
                    try await keychainStore.writeCredentials(.antigravity(watermarkedDetected), slotID: detectedProfile.credentialSlotID)
                } catch {
                    throw ProviderAdapterError.switchTransactionFailed(
                        step: "save-before-switch",
                        rolledBack: true,
                        message: "Failed to save unmanaged live Antigravity credentials before switch: \(error.localizedDescription)"
                    )
                }
            }
            newlyDetectedAccounts.append(detectedProfile)
        }

        // 3b. Unified-slot backup & save-before-switch (only when unified disk artifacts exist, preserving
        //     zero-prompt consumer-only switches): back up Keychain `gemini/antigravity-unified` fail-closed,
        //     and preserve any unmanaged unified account into Turna's vault before clearing unified storage.
        let hasUnifiedDiskArtifact = environment.agyUnifiedArtifactURLs.contains {
            FileManager.default.fileExists(atPath: $0.path)
        }
        let previousUnifiedKeychainBackup: Data?
        if hasUnifiedDiskArtifact {
            do {
                previousUnifiedKeychainBackup = try await sharedKeychainBridge.readSecret(
                    service: TurnaKeychainConstants.antigravityService,
                    account: TurnaKeychainConstants.antigravityUnifiedAccount,
                    allowInteractivePrompt: true
                )
            } catch {
                throw ProviderAdapterError.switchTransactionFailed(
                    step: "save-before-switch",
                    rolledBack: true,
                    message: "Failed to back up existing Antigravity unified Keychain login before switch: \(error.localizedDescription)"
                )
            }

            let unifiedDiskData = try? fileStore.readDataIfExists(at: environment.agyUnifiedOAuthTokenURL)
            let unifiedParsed = previousUnifiedKeychainBackup.flatMap {
                AntigravityJSONHelpers.parseOAuthTokenPayloadWithIdentity($0)
            } ?? unifiedDiskData.flatMap {
                AntigravityJSONHelpers.parseOAuthTokenPayloadWithIdentity($0)
            }

            if let unifiedParsed,
               !unifiedParsed.credentials.accessToken.isEmpty || !unifiedParsed.credentials.refreshToken.isEmpty
            {
                let jwtClaims = AntigravityJSONHelpers.parseJWTPayloadClaims(from: unifiedParsed.credentials.idToken)
                var unifiedEmail = unifiedParsed.email?.trimmingCharacters(in: .whitespacesAndNewlines)
                if unifiedEmail?.isEmpty == true { unifiedEmail = nil }
                if unifiedEmail == nil, let jwtEmail = jwtClaims.email?.trimmingCharacters(in: .whitespacesAndNewlines), !jwtEmail.isEmpty {
                    unifiedEmail = jwtEmail
                }
                var unifiedSub = jwtClaims.sub?.trimmingCharacters(in: .whitespacesAndNewlines)
                if unifiedSub?.isEmpty == true { unifiedSub = nil }
                var unifiedName = jwtClaims.name?.trimmingCharacters(in: .whitespacesAndNewlines)
                if unifiedName?.isEmpty == true { unifiedName = nil }

                if unifiedEmail == nil, !unifiedParsed.credentials.accessToken.isEmpty,
                   let fetched = try? await makeOAuthHelper().fetchUserInfo(accessToken: unifiedParsed.credentials.accessToken)
                {
                    let fetchedEmail = fetched.email.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !fetchedEmail.isEmpty { unifiedEmail = fetchedEmail }
                    let fetchedSub = fetched.id.trimmingCharacters(in: .whitespacesAndNewlines)
                    if unifiedSub == nil, !fetchedSub.isEmpty { unifiedSub = fetchedSub }
                    let fetchedName = fetched.name?.trimmingCharacters(in: .whitespacesAndNewlines)
                    if unifiedName == nil, let fetchedName, !fetchedName.isEmpty { unifiedName = fetchedName }
                }

                let unifiedEmailLower = unifiedEmail?.lowercased()
                let allManagedCandidates = knownAccounts + newlyDetectedAccounts + [refreshedTarget]
                var isUnifiedAccountManaged = allManagedCandidates.contains { candidate in
                    guard candidate.provider == .antigravity else { return false }
                    if let unifiedSub,
                       let candidateSub = candidate.providerAccountID?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !candidateSub.isEmpty,
                       candidateSub == unifiedSub
                    {
                        return true
                    }
                    if let unifiedEmailLower,
                       let candidateEmail = candidate.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                       candidateEmail == unifiedEmailLower
                    {
                        return true
                    }
                    return false
                }

                if !isUnifiedAccountManaged, !unifiedParsed.credentials.refreshToken.isEmpty {
                    for candidate in allManagedCandidates where candidate.provider == .antigravity {
                        if let existingCreds = try? await loadStoredCredentials(for: candidate),
                           existingCreds.refreshToken == unifiedParsed.credentials.refreshToken
                        {
                            isUnifiedAccountManaged = true
                            break
                        }
                    }
                }

                if !isUnifiedAccountManaged {
                    let detectedClientKey = AntigravityJSONHelpers.parseOAuthClientKey(unifiedParsed.credentials.oauthClientKey)
                    let detectedID = AccountID("antigravity-live-\(UUID().uuidString.lowercased())")
                    let detectedLabel = unifiedEmail ?? unifiedName ?? "Antigravity (unified)"
                    let detectedProfile = AccountProfile(
                        id: detectedID,
                        provider: .antigravity,
                        label: detectedLabel,
                        email: unifiedEmail,
                        providerAccountID: unifiedSub,
                        oauthClientKey: detectedClientKey,
                        health: .ready,
                        importSource: .liveDetected,
                        tokenExpiresAt: unifiedParsed.credentials.expiresAt,
                        lastRefreshedAt: now,
                        deviceProfile: nil,
                        createdAt: now,
                        updatedAt: now
                    )
                    let watermarkedUnified = Self.recordingLiveDiskToken(
                        on: unifiedParsed.credentials,
                        liveAccessToken: unifiedParsed.credentials.accessToken,
                        liveExpiresAt: unifiedParsed.credentials.expiresAt,
                        advanceFloorToTokenExpiry: true
                    )
                    do {
                        try await keychainStore.writeCredentials(
                            .antigravity(watermarkedUnified),
                            slotID: detectedProfile.credentialSlotID
                        )
                    } catch {
                        throw ProviderAdapterError.switchTransactionFailed(
                            step: "save-before-switch",
                            rolledBack: true,
                            message: "Failed to save unmanaged Antigravity unified credentials before switch: \(error.localizedDescription)"
                        )
                    }
                    newlyDetectedAccounts.append(detectedProfile)
                }
            }
        } else {
            previousUnifiedKeychainBackup = nil
        }

        // Ensure target account has its own unique AntigravityDeviceProfile (never shared across accounts).
        var forbiddenProfiles: [AntigravityDeviceProfile] = knownAccounts.compactMap { candidate in
            guard candidate.provider == .antigravity, candidate.id != refreshedTarget.id else { return nil }
            return candidate.deviceProfile
        }
        if let capturedPreviousProfile {
            forbiddenProfiles.append(capturedPreviousProfile)
        }
        if let liveDeviceProfile, liveEmailLower != targetEmail.lowercased() {
            forbiddenProfiles.append(liveDeviceProfile)
        }

        let targetDeviceProfile = resolveUniqueDeviceProfile(
            existing: refreshedTarget.deviceProfile,
            accountID: refreshedTarget.id,
            forbidden: forbiddenProfiles
        )
        refreshedTarget.deviceProfile = targetDeviceProfile
        refreshedTarget.health = .active
        refreshedTarget.tokenExpiresAt = targetCreds.expiresAt ?? refreshedTarget.tokenExpiresAt
        refreshedTarget.updatedAt = now

        // 4. Prepare payloads for all atomic targets (including unconditional jetski-standalone-oauth-token
        // and optional ~/.gemini/antigravity/antigravity-oauth-token when ~/.gemini/antigravity/ exists).
        let writeLegacyAgyToken = shouldWriteLegacyAgyOAuthToken()
        let keychainPayload: Data
        let agyTokenPayload: Data
        let googleAccountsPayload: Data
        let oauthCredsPayload: Data
        let jetskiStandalonePayload: Data
        let storagePayload: Data
        do {
            keychainPayload = try Self.encodeAgyKeychainPayload(
                targetCreds,
                accountClientKey: refreshedTarget.oauthClientKey,
                email: targetEmail,
                now: now
            )
            agyTokenPayload = try Self.encodeAgyOAuthTokenFilePayload(
                targetCreds,
                accountClientKey: refreshedTarget.oauthClientKey,
                email: targetEmail,
                now: now
            )
            googleAccountsPayload = try buildUpdatedGoogleAccountsPayload(targetEmail: targetEmail)
            oauthCredsPayload = try Self.encodeOAuthCredsPayload(targetCreds)
            jetskiStandalonePayload = try Self.encodeJetskiStandalonePayload(
                targetCreds,
                accountClientKey: refreshedTarget.oauthClientKey,
                email: targetEmail,
                now: now
            )
            storagePayload = try buildUpdatedStorageJSONPayload(deviceProfile: targetDeviceProfile)
        } catch let error as ProviderAdapterError {
            throw error
        } catch {
            throw ProviderAdapterError.switchTransactionFailed(
                step: "prepare-payloads",
                rolledBack: true,
                message: "Failed to prepare Antigravity switch payloads: \(error.localizedDescription)"
            )
        }

        // 5. Capture Keychain backup before mutating Target 1:
        //    - Reuse any Keychain backup already captured in Step 3;
        //    - Otherwise build from the freshest email-matched live disk token or outgoing vault account (zero prompts);
        //    - If neither exists (Keychain-only or email-mismatched stale disk), read the actual Keychain entry and
        //      abort fail-closed if backup fails so we never delete an unbacked Keychain item.
        var resolvedKeychainBackup: Data? = cachedKeychainLiveData
        if resolvedKeychainBackup == nil {
            resolvedKeychainBackup = await readLiveDiskKeychainBackupPayload(
                matchingEmail: liveEmailLower,
                fallbackAccount: matchedPrevious,
                now: now
            )
        }
        if resolvedKeychainBackup == nil {
            do {
                resolvedKeychainBackup = try await sharedKeychainBridge.readSecret(
                    service: TurnaKeychainConstants.antigravityService,
                    account: TurnaKeychainConstants.antigravityAccount
                )
            } catch {
                throw ProviderAdapterError.switchTransactionFailed(
                    step: "backup-keychain",
                    rolledBack: true,
                    message: "Failed to back up existing Antigravity Keychain entry before switch: \(error.localizedDescription)"
                )
            }
        }
        let previousKeychainBackup = resolvedKeychainBackup

        // Target 1: Keychain svce='gemini', acct='antigravity' with -A ACL.
        do {
            try await sharedKeychainBridge.writeSecret(
                keychainPayload,
                service: TurnaKeychainConstants.antigravityService,
                account: TurnaKeychainConstants.antigravityAccount,
                allowAllApplications: true,
                skipLiveBackupRead: true,
                rollbackBackupData: previousKeychainBackup
            )
        } catch {
            logger.error(
                category: "antigravity.switch",
                "Keychain write failed for account \(refreshedTarget.id.rawValue): \(error.localizedDescription)"
            )
            throw ProviderAdapterError.switchTransactionFailed(
                step: "write-keychain",
                rolledBack: true,
                message: "Failed to update Antigravity Keychain entry: \(error.localizedDescription)"
            )
        }

        var preSwitchTargetURLs: [URL] = [
            environment.agyOAuthTokenURL,
        ]
        if writeLegacyAgyToken {
            preSwitchTargetURLs.append(environment.legacyAgyOAuthTokenURL)
        }
        preSwitchTargetURLs.append(contentsOf: [
            environment.googleAccountsURL,
            environment.oauthCredsURL,
            environment.jetskiStandaloneOAuthTokenURL,
            environment.storageJSONURL,
        ])
        preSwitchTargetURLs.append(contentsOf: environment.agyUnifiedArtifactURLs)

        var preSwitchFileSnapshots: [(url: URL, data: Data?, mode: mode_t)] = []
        for targetURL in preSwitchTargetURLs {
            let existingData = try? rollbackFileStore.readDataIfExists(at: targetURL)
            let existingMode = (try? rollbackFileStore.filePermissions(at: targetURL)) ?? 0o600
            preSwitchFileSnapshots.append((url: targetURL, data: existingData, mode: existingMode))
        }

        // Targets 2..6 (+ optional ~/.gemini/antigravity/antigravity-oauth-token) via AtomicFileTransaction with full reverse rollback.
        let transaction = AtomicFileTransaction(
            fileStore: fileStore,
            rollbackStore: rollbackFileStore
        )
        var currentStep = "write-agy-oauth-token"

        do {
            // Target 2: ~/.gemini/antigravity-cli/antigravity-oauth-token (0700 dir, 0600 file)
            try transaction.writeData(
                agyTokenPayload,
                to: environment.agyOAuthTokenURL,
                permissions: 0o600,
                directoryPermissions: 0o700,
                refreshModificationDate: true
            )

            // Conditional Target: ~/.gemini/antigravity/antigravity-oauth-token (if ~/.gemini/antigravity/ exists)
            if writeLegacyAgyToken {
                currentStep = "write-legacy-agy-oauth-token"
                try transaction.writeData(
                    agyTokenPayload,
                    to: environment.legacyAgyOAuthTokenURL,
                    permissions: 0o600,
                    directoryPermissions: 0o700,
                    refreshModificationDate: true
                )
            }

            // Target 3: ~/.gemini/google_accounts.json (0600)
            currentStep = "write-google-accounts"
            try transaction.writeData(
                googleAccountsPayload,
                to: environment.googleAccountsURL,
                permissions: 0o600,
                directoryPermissions: 0o700,
                refreshModificationDate: true
            )

            // Target 4: ~/.gemini/oauth_creds.json (0600)
            currentStep = "write-oauth-creds"
            try transaction.writeData(
                oauthCredsPayload,
                to: environment.oauthCredsURL,
                permissions: 0o600,
                directoryPermissions: 0o700,
                refreshModificationDate: true
            )

            // Target 5: ~/.gemini/jetski-standalone-oauth-token (0600, written unconditionally with full rollback)
            currentStep = "write-jetski-standalone-oauth-token"
            try transaction.writeData(
                jetskiStandalonePayload,
                to: environment.jetskiStandaloneOAuthTokenURL,
                permissions: 0o600,
                directoryPermissions: 0o700,
                refreshModificationDate: true
            )

            // Target 6: ~/Library/Application Support/Antigravity/User/globalStorage/storage.json (0600)
            currentStep = "write-storage-json"
            try transaction.writeData(
                storagePayload,
                to: environment.storageJSONURL,
                permissions: 0o600,
                directoryPermissions: 0o700,
                refreshModificationDate: true
            )

            // Clear unified-slot disk flags/tokens so `agy` resolves the switched standard slot.
            currentStep = "remove-unified-files"
            for url in environment.agyUnifiedArtifactURLs where FileManager.default.fileExists(atPath: url.path) {
                try transaction.removeFile(at: url)
            }

            // Post-write sanity verification before commit.
            currentStep = "verify-post-switch"
            try verifyPostSwitchDiskState(
                expectedEmail: targetEmail,
                expectedDeviceProfile: targetDeviceProfile
            )

            // Clear unified Keychain slot when unified disk artifacts were present (backed up above for rollback).
            if hasUnifiedDiskArtifact {
                currentStep = "clear-unified-keychain"
                try await sharedKeychainBridge.deleteSecret(
                    service: TurnaKeychainConstants.antigravityService,
                    account: TurnaKeychainConstants.antigravityUnifiedAccount
                )
            }

            transaction.commit()
        } catch {
            var rollbackSucceeded = true

            do {
                try transaction.rollback()
            } catch {
                rollbackSucceeded = false
                logger.error(
                    category: "antigravity.switch",
                    "File transaction rollback failed: \(error.localizedDescription)"
                )
            }

            do {
                if let previousKeychainBackup {
                    try await sharedKeychainBridge.writeSecret(
                        previousKeychainBackup,
                        service: TurnaKeychainConstants.antigravityService,
                        account: TurnaKeychainConstants.antigravityAccount,
                        allowAllApplications: true,
                        skipLiveBackupRead: true,
                        rollbackBackupData: nil
                    )
                } else {
                    try await sharedKeychainBridge.deleteSecret(
                        service: TurnaKeychainConstants.antigravityService,
                        account: TurnaKeychainConstants.antigravityAccount
                    )
                }
            } catch {
                rollbackSucceeded = false
                logger.error(
                    category: "antigravity.switch",
                    "Keychain rollback failed: \(error.localizedDescription)"
                )
            }

            logger.error(
                category: "antigravity.switch",
                "Antigravity atomic switch failed at step '\(currentStep)' (rolledBack=\(rollbackSucceeded)): \(error.localizedDescription)"
            )
            throw ProviderAdapterError.switchTransactionFailed(
                step: currentStep,
                rolledBack: rollbackSucceeded,
                message: "Antigravity 5-target atomic switch failed: \(error.localizedDescription)"
            )
        }

        let fingerprints = collectLiveFileFingerprints(
            recordedAccountKey: refreshedTarget.deduplicationKey
        )

        // Stamp live-disk watermarks in Turna's private vault after live commit succeeds, serialized per slot
        // and merging onto the latest vault credentials so concurrent refreshes/rotations are never overwritten.
        if let outgoingPreviousAccount,
           let outgoingLiveTokenSnapshot
        {
            _ = await stampLiveDiskWatermarkInVault(
                slotID: outgoingPreviousAccount.credentialSlotID,
                liveAccessToken: outgoingLiveTokenSnapshot.accessToken,
                liveExpiresAt: outgoingLiveTokenSnapshot.expiresAt,
                advanceFloorToTokenExpiry: true
            )
        }
        if let latestTargetCreds = await stampLiveDiskWatermarkInVault(
            slotID: refreshedTarget.credentialSlotID,
            fallbackCredentials: targetCreds,
            liveAccessToken: targetCreds.accessToken,
            liveExpiresAt: targetCreds.expiresAt,
            advanceFloorToTokenExpiry: true
        ), let latestTargetExp = latestTargetCreds.expiresAt {
            refreshedTarget.tokenExpiresAt = latestTargetExp
        }

        updatedAccounts.removeAll { $0.id == refreshedTarget.id }
        updatedAccounts.insert(refreshedTarget, at: 0)

        logger.info(
            category: "antigravity.switch",
            "Atomically switched Antigravity live credentials to account \(refreshedTarget.id.rawValue)"
        )

        let rollbackLocksDir = environment.turnaPaths.locksDirURL
        let rollbackLockManager = lockManager
        let rollbackStore = rollbackFileStore
        let rollbackBridge = sharedKeychainBridge
        let capturedFileSnapshots = preSwitchFileSnapshots

        let rollbackClosure: @Sendable () async throws -> Void = {
            let locks = ProviderLockHierarchy.antigravitySwitchLocks(locksDirectory: rollbackLocksDir)
            let held = try await rollbackLockManager.acquireOrdered(locks)
            defer { held.releaseAll() }

            for item in capturedFileSnapshots.reversed() {
                if let originalData = item.data {
                    try rollbackStore.writeData(
                        originalData,
                        to: item.url,
                        permissions: item.mode,
                        directoryPermissions: 0o700,
                        refreshModificationDate: true
                    )
                } else {
                    _ = Darwin.unlink(item.url.path)
                }
            }

            if let previousKeychainBackup {
                try await rollbackBridge.writeSecret(
                    previousKeychainBackup,
                    service: TurnaKeychainConstants.antigravityService,
                    account: TurnaKeychainConstants.antigravityAccount,
                    allowAllApplications: true,
                    skipLiveBackupRead: true,
                    rollbackBackupData: nil
                )
            } else {
                try await rollbackBridge.deleteSecret(
                    service: TurnaKeychainConstants.antigravityService,
                    account: TurnaKeychainConstants.antigravityAccount
                )
            }

            if hasUnifiedDiskArtifact, let previousUnifiedKeychainBackup {
                try await rollbackBridge.writeSecret(
                    previousUnifiedKeychainBackup,
                    service: TurnaKeychainConstants.antigravityService,
                    account: TurnaKeychainConstants.antigravityUnifiedAccount,
                    allowAllApplications: true,
                    skipLiveBackupRead: true,
                    rollbackBackupData: nil
                )
            }
        }

        let hasRunningAgy = !(await inspectRunningAgyProcesses()).isEmpty

        return ProviderSwitchResult(
            updatedAccounts: updatedAccounts,
            newlyDetectedAccounts: newlyDetectedAccounts,
            liveFileFingerprints: fingerprints,
            requiresDesktopRestartAdvisory: hasRunningAgy,
            rollbackLiveState: rollbackClosure
        )
    }

    // MARK: - ManagedProviderAdapter: Split-Brain Guard

    /// Captures the current live Antigravity file fingerprints (including any active unified session files)
    /// attributed to `account.deduplicationKey`, e.g. immediately after an explicit live CLI sync adopts
    /// a unified session as the active account.
    public func captureLiveFileFingerprints(for account: AccountProfile) -> [String: FileFingerprint] {
        collectLiveFileFingerprints(recordedAccountKey: account.deduplicationKey)
    }

    public func observeExternalLiveState(
        expectedActive: AccountProfile?,
        knownAccounts: [AccountProfile],
        recordedFingerprints: [String: FileFingerprint],
        now: Date
    ) async throws -> ExternalLiveStateObservation {
        guard !knownAccounts.isEmpty else {
            return .unchanged
        }

        let currentFingerprints = collectLiveFileFingerprints(
            recordedAccountKey: expectedActive?.deduplicationKey
        )

        if hasActiveUnifiedSessionOnDisk() {
            let unifiedFlagPaths = environment.agyUnifiedSessionFlagURLs.map(\.standardizedFileURL.path)
            let expectedKey = expectedActive?.deduplicationKey
            let unifiedAlreadyAdopted: Bool = {
                guard !recordedFingerprints.isEmpty,
                      Self.fingerprintsMatch(recorded: recordedFingerprints, current: currentFingerprints)
                else {
                    return false
                }
                guard let expectedKey else {
                    return true
                }
                let existingFlagPaths = unifiedFlagPaths.filter { currentFingerprints[$0] != nil }
                guard !existingFlagPaths.isEmpty else {
                    return false
                }
                return existingFlagPaths.allSatisfy { path in
                    recordedFingerprints[path]?.recordedAccountKey == expectedKey
                }
            }()

            if unifiedAlreadyAdopted {
                return .unchanged
            }

            logger.warning(
                category: "antigravity.split-brain",
                "Detected active Antigravity unified session flag on disk while Turna manages the standard slot."
            )
            return .switchedExternally(
                matchingAccountID: nil,
                externalLabel: Self.unifiedSessionExternalLabel,
                liveFileFingerprints: collectLiveFileFingerprints(
                    recordedAccountKey: Self.unifiedSessionExternalLabel
                )
            )
        }

        if !recordedFingerprints.isEmpty,
           Self.fingerprintsMatch(recorded: recordedFingerprints, current: currentFingerprints)
        {
            return .unchanged
        }

        let liveEmail = try await resolveObservedLiveActiveEmail(
            recordedFingerprints: recordedFingerprints,
            currentFingerprints: currentFingerprints
        )
        let liveToken = try await readFreshestLiveToken(allowKeychainRead: false)

        guard liveEmail != nil || liveToken != nil else {
            return .missing
        }

        let normalizedLiveEmail = liveEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let detectedKey = normalizedLiveEmail.map { "antigravity:\($0)" }

        let expectedEmail = expectedActive?.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let expectedActive,
           let normalizedLiveEmail,
           let expectedEmail,
           normalizedLiveEmail == expectedEmail
        {
            let syncedProfile = try await syncFresherLiveTokenBackIfApplicable(for: expectedActive, now: now)
            let updatedFingerprints = collectLiveFileFingerprints(
                recordedAccountKey: syncedProfile.deduplicationKey
            )
            if syncedProfile != expectedActive
                || recordedFingerprints.isEmpty
                || !Self.fingerprintsMatch(recorded: recordedFingerprints, current: updatedFingerprints)
            {
                return .sameAccountRefreshed(
                    updatedAccount: syncedProfile,
                    liveFileFingerprints: updatedFingerprints
                )
            }
            return .unchanged
        }

        let matchedAccount = knownAccounts.first { candidate in
            guard candidate.provider == .antigravity else { return false }
            if let normalizedLiveEmail,
               let candidateEmail = candidate.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               candidateEmail == normalizedLiveEmail
            {
                return true
            }
            return false
        }

        if let expectedActive,
           let matchedAccount,
           matchedAccount.id != expectedActive.id,
           normalizedLiveEmail != expectedEmail,
           let healedObservation = try await healStaleAgySessionWritebackIfApplicable(
               expectedActive: expectedActive,
               standbyAccount: matchedAccount,
               now: now
           )
        {
            return healedObservation
        }

        let updatedFingerprints = collectLiveFileFingerprints(
            recordedAccountKey: matchedAccount?.deduplicationKey ?? detectedKey
        )
        let externalLabel = liveEmail ?? matchedAccount?.label

        logger.warning(
            category: "antigravity.split-brain",
            "Detected external Antigravity live account change (matchedKnownAccount=\(matchedAccount != nil))"
        )

        return .switchedExternally(
            matchingAccountID: matchedAccount?.id,
            externalLabel: externalLabel,
            liveFileFingerprints: updatedFingerprints
        )
    }

    private struct ValidatedStaleAgyWriteback: Sendable {
        let parsedAgyCredentials: AntigravityOAuthCredentials
        let parsedAgyEmail: String
        let storedStale: AntigravityOAuthCredentials
        let storedActive: AntigravityOAuthCredentials
    }

    private func validateStaleAgySessionWriteback(
        expectedActive: AccountProfile,
        standbyAccount: AccountProfile,
        expectedEmail: String,
        staleEmail: String,
        now: Date
    ) async -> ValidatedStaleAgyWriteback? {
        guard !hasActiveUnifiedSessionOnDisk() else {
            return nil
        }

        guard let liveGoogleEmail = (try? readLiveActiveEmail())?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
            liveGoogleEmail == expectedEmail
        else {
            return nil
        }

        guard let agyData = try? fileStore.readDataIfExists(at: environment.agyOAuthTokenURL),
              let parsedAgy = AntigravityJSONHelpers.parseOAuthTokenPayloadWithIdentity(agyData),
              !parsedAgy.hasConflictingEmailMetadata,
              let parsedAgyEmail = parsedAgy.email?.trimmingCharacters(in: .whitespacesAndNewlines),
              !parsedAgyEmail.isEmpty,
              parsedAgyEmail.lowercased() == staleEmail,
              !parsedAgy.credentials.accessToken.isEmpty,
              !parsedAgy.credentials.refreshToken.isEmpty
        else {
            return nil
        }

        // Exclude explicit `agy acp --login` writes, which touch `cache/acp-auth-state.json`
        // alongside `antigravity-oauth-token`.
        let acpAuthStateURL = environment.agyOAuthTokenURL
            .deletingLastPathComponent()
            .appendingPathComponent("cache", isDirectory: true)
            .appendingPathComponent("acp-auth-state.json", isDirectory: false)
        if let agyFP = FileFingerprintHelper.fingerprint(for: environment.agyOAuthTokenURL),
           let acpStateFP = FileFingerprintHelper.fingerprint(for: acpAuthStateURL),
           acpStateFP.mtimeNanoseconds >= agyFP.mtimeNanoseconds - 2_000_000_000
        {
            return nil
        }

        guard let storedStale = try? await loadStoredCredentials(for: standbyAccount),
              let storedActive = try? await loadStoredCredentials(for: expectedActive),
              !storedStale.refreshToken.isEmpty,
              !storedActive.accessToken.isEmpty,
              !storedActive.refreshToken.isEmpty
        else {
            return nil
        }

        // Continuity + genuine background refresh proof:
        // 1. Must reuse the standby account's existing refresh_token (excludes OAuth re-logins minting a new refresh_token).
        // 2. Must carry a genuinely refreshed access_token with strictly newer expiry than the vault (or match a prior
        //    vault harvest whose AccountProfile metadata has not yet caught up), excluding external tools that copy/replay
        //    previously saved standby credentials.
        guard parsedAgy.credentials.refreshToken == storedStale.refreshToken,
              (try? Self.verifyCredentialsMatchAccount(parsedAgy.credentials, account: standbyAccount)) != nil
        else {
            return nil
        }

        let liveAccessDigest = Self.liveAccessTokenDigest(for: parsedAgy.credentials.accessToken)
        let isFreshRefreshOverLiveWatermark: Bool = {
            guard parsedAgy.credentials.accessToken != storedStale.accessToken,
                  !liveAccessDigest.isEmpty,
                  !storedStale.containsSeenLiveAccessTokenDigest(liveAccessDigest),
                  let liveExp = parsedAgy.credentials.expiresAt
            else {
                return false
            }
            if let preSwitchExp = storedStale.preSwitchLiveExpiresAt {
                return liveExp > preSwitchExp
            }
            // Legacy pre-upgrade vault entry without `preSwitchLiveExpiresAt`:
            // If a private standby `fetchQuota` already bumped `storedStale.expiresAt` ahead of
            // `standbyAccount.tokenExpiresAt`, compare against the un-bumped profile expiry.
            if let profileExp = standbyAccount.tokenExpiresAt,
               let storedExp = storedStale.expiresAt,
               profileExp < storedExp
            {
                return liveExp > profileExp
            }
            if let storedExp = storedStale.expiresAt {
                if liveExp > storedExp {
                    return true
                }
                return liveExp > now.addingTimeInterval(1_800)
            }
            return true
        }()
        let isMetadataRetryAfterVaultHarvest: Bool = {
            guard parsedAgy.credentials.accessToken == storedStale.accessToken,
                  let liveExp = parsedAgy.credentials.expiresAt,
                  storedStale.expiresAt == liveExp
            else {
                return false
            }
            guard let profileExp = standbyAccount.tokenExpiresAt else {
                return true
            }
            return liveExp > profileExp
        }()
        guard isFreshRefreshOverLiveWatermark || isMetadataRetryAfterVaultHarvest else {
            return nil
        }

        // Exclude multi-file external switchers and require positive active-account sibling credentials on disk.
        let siblingTokenURLs = [
            environment.legacyAgyOAuthTokenURL,
            environment.oauthCredsURL,
            environment.jetskiStandaloneOAuthTokenURL,
        ]
        var sawPositiveActiveSiblingToken = false
        for url in siblingTokenURLs {
            guard let data = try? fileStore.readDataIfExists(at: url),
                  let parsedSibling = AntigravityJSONHelpers.parseOAuthTokenPayloadWithIdentity(data)
            else {
                continue
            }
            if parsedSibling.hasConflictingEmailMetadata {
                return nil
            }
            let siblingEmail = parsedSibling.email?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if let siblingEmail, !siblingEmail.isEmpty, siblingEmail != expectedEmail {
                return nil
            }
            if !parsedSibling.credentials.refreshToken.isEmpty,
               parsedSibling.credentials.refreshToken == storedStale.refreshToken
            {
                return nil
            }
            if siblingEmail == expectedEmail
                || (!parsedSibling.credentials.refreshToken.isEmpty
                    && parsedSibling.credentials.refreshToken == storedActive.refreshToken)
            {
                sawPositiveActiveSiblingToken = true
            }
        }
        guard sawPositiveActiveSiblingToken else {
            return nil
        }

        if let expectedDeviceProfile = expectedActive.deviceProfile,
           let liveDeviceProfile = try? readLiveStorageDeviceProfile()
        {
            guard liveDeviceProfile.machineId == expectedDeviceProfile.machineId,
                  liveDeviceProfile.macMachineId == expectedDeviceProfile.macMachineId,
                  liveDeviceProfile.devDeviceId == expectedDeviceProfile.devDeviceId,
                  liveDeviceProfile.sqmId == expectedDeviceProfile.sqmId
            else {
                return nil
            }
        }

        // Require at least one running `agy` / `agy acp` process so external single-file credential writers
        // without an active CLI session are never misclassified as in-memory session refresh writebacks.
        guard !(await inspectRunningAgyProcesses()).isEmpty else {
            return nil
        }

        return ValidatedStaleAgyWriteback(
            parsedAgyCredentials: parsedAgy.credentials,
            parsedAgyEmail: parsedAgyEmail,
            storedStale: storedStale,
            storedActive: storedActive
        )
    }

    private func resolveFreshestActiveCredentialsUnderLock(
        expectedActive: AccountProfile,
        expectedEmail: String,
        storedActive: AntigravityOAuthCredentials
    ) -> (credentials: AntigravityOAuthCredentials, shouldWriteVault: Bool) {
        var best = storedActive
        var shouldWriteVault = false
        let siblingURLs = [
            environment.legacyAgyOAuthTokenURL,
            environment.jetskiStandaloneOAuthTokenURL,
            environment.oauthCredsURL,
        ]

        for url in siblingURLs {
            guard let data = try? fileStore.readDataIfExists(at: url),
                  let parsed = AntigravityJSONHelpers.parseOAuthTokenPayloadWithIdentity(data),
                  !parsed.hasConflictingEmailMetadata,
                  !parsed.credentials.accessToken.isEmpty
            else {
                continue
            }

            let fileEmail = parsed.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let fileEmail, !fileEmail.isEmpty {
                guard fileEmail == expectedEmail,
                      (try? Self.verifyCredentialsMatchAccount(parsed.credentials, account: expectedActive)) != nil
                else {
                    continue
                }
                if !parsed.credentials.refreshToken.isEmpty,
                   parsed.credentials.refreshToken != storedActive.refreshToken
                {
                    let jwtEmail = AntigravityJSONHelpers.parseJWTPayloadClaims(from: parsed.credentials.idToken)
                        .email?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                    guard jwtEmail == expectedEmail else {
                        continue
                    }
                }
            } else {
                guard !parsed.credentials.refreshToken.isEmpty,
                      parsed.credentials.refreshToken == storedActive.refreshToken,
                      (try? Self.verifyCredentialsMatchAccount(parsed.credentials, account: expectedActive)) != nil
                else {
                    continue
                }
            }

            guard let candExp = parsed.credentials.expiresAt else {
                continue
            }
            let isFresher: Bool
            if let bestExp = best.expiresAt {
                isFresher = candExp > bestExp
                    || (candExp == bestExp && parsed.credentials.accessToken != best.accessToken)
            } else {
                isFresher = true
            }
            guard isFresher else {
                continue
            }

            let boundActiveClientKey: String
            if let accountKey = expectedActive.oauthClientKey?.rawValue, !accountKey.isEmpty {
                boundActiveClientKey = accountKey
            } else if !storedActive.oauthClientKey.isEmpty {
                boundActiveClientKey = storedActive.oauthClientKey
            } else {
                boundActiveClientKey = parsed.credentials.oauthClientKey
            }

            best = AntigravityOAuthCredentials(
                accessToken: parsed.credentials.accessToken,
                refreshToken: parsed.credentials.refreshToken.isEmpty ? storedActive.refreshToken : parsed.credentials.refreshToken,
                idToken: parsed.credentials.idToken ?? best.idToken ?? storedActive.idToken,
                tokenType: parsed.credentials.tokenType.isEmpty ? best.tokenType : parsed.credentials.tokenType,
                scope: parsed.credentials.scope ?? best.scope ?? storedActive.scope,
                expiresAt: candExp,
                oauthClientKey: boundActiveClientKey
            )
            shouldWriteVault = true
        }

        return (best, shouldWriteVault)
    }

    private func healStaleAgySessionWritebackIfApplicable(
        expectedActive: AccountProfile,
        standbyAccount: AccountProfile,
        now: Date
    ) async throws -> ExternalLiveStateObservation? {
        guard expectedActive.provider == .antigravity,
              standbyAccount.provider == .antigravity,
              expectedActive.id != standbyAccount.id,
              let expectedEmail = expectedActive.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let staleEmail = standbyAccount.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !expectedEmail.isEmpty,
              !staleEmail.isEmpty,
              expectedEmail != staleEmail
        else {
            return nil
        }

        // (a) Pre-lock validation (no live shared Keychain read).
        guard await validateStaleAgySessionWriteback(
            expectedActive: expectedActive,
            standbyAccount: standbyAccount,
            expectedEmail: expectedEmail,
            staleEmail: staleEmail,
            now: now
        ) != nil else {
            return nil
        }

        // (b) Acquire Antigravity switch lock and re-verify disk + vault state inside the lock.
        let lockSpecs = ProviderLockHierarchy.antigravitySwitchLocks(
            locksDirectory: environment.turnaPaths.locksDirURL
        )
        let heldLocks = try await lockManager.acquireOrdered(lockSpecs)
        defer {
            heldLocks.releaseAll()
        }

        guard let validated = await validateStaleAgySessionWriteback(
            expectedActive: expectedActive,
            standbyAccount: standbyAccount,
            expectedEmail: expectedEmail,
            staleEmail: staleEmail,
            now: now
        ) else {
            return nil
        }

        let lockedLiveCreds = validated.parsedAgyCredentials
        let storedStale = validated.storedStale
        let storedActive = validated.storedActive

        // (c) Resolve freshest active credentials on disk (in case sibling files hold a newer Bob refresh not yet in vault)
        //     and prepare merged standby credentials BEFORE mutating any vault or live storage.
        let (effectiveActiveCreds, shouldWriteActiveVault) = resolveFreshestActiveCredentialsUnderLock(
            expectedActive: expectedActive,
            expectedEmail: expectedEmail,
            storedActive: storedActive
        )

        // (d) Restore live Keychain (`gemini/antigravity`) and `agyOAuthTokenURL` FIRST so a failed live restore
        //     never leaves `keychainStore` ahead of uncommitted `AccountProfile` metadata.
        let keychainPayload = try Self.encodeAgyKeychainPayload(
            effectiveActiveCreds,
            accountClientKey: expectedActive.oauthClientKey,
            email: expectedActive.email,
            now: now
        )
        let agyTokenPayload = try Self.encodeAgyOAuthTokenFilePayload(
            effectiveActiveCreds,
            accountClientKey: expectedActive.oauthClientKey,
            email: expectedActive.email,
            now: now
        )
        let previousKeychainBackup = try Self.encodeUntrimmedAgyKeychainBackupPayload(
            lockedLiveCreds,
            accountClientKey: AntigravityJSONHelpers.parseOAuthClientKey(lockedLiveCreds.oauthClientKey)
                ?? standbyAccount.oauthClientKey,
            email: validated.parsedAgyEmail,
            now: now
        )

        try await sharedKeychainBridge.writeSecret(
            keychainPayload,
            service: TurnaKeychainConstants.antigravityService,
            account: TurnaKeychainConstants.antigravityAccount,
            allowAllApplications: true,
            skipLiveBackupRead: true,
            rollbackBackupData: previousKeychainBackup
        )

        let transaction = AtomicFileTransaction(
            fileStore: fileStore,
            rollbackStore: rollbackFileStore
        )
        do {
            try transaction.writeData(
                agyTokenPayload,
                to: environment.agyOAuthTokenURL,
                permissions: 0o600,
                directoryPermissions: 0o700,
                refreshModificationDate: true
            )
            transaction.commit()
        } catch {
            var rollbackSucceeded = true
            do {
                try transaction.rollback()
            } catch let rollbackError {
                rollbackSucceeded = false
                logger.error(
                    category: "antigravity.split-brain",
                    "File rollback failed after stale agy writeback heal error: \(rollbackError.localizedDescription)"
                )
            }
            do {
                try await sharedKeychainBridge.writeSecret(
                    previousKeychainBackup,
                    service: TurnaKeychainConstants.antigravityService,
                    account: TurnaKeychainConstants.antigravityAccount,
                    allowAllApplications: true,
                    skipLiveBackupRead: true,
                    rollbackBackupData: nil
                )
            } catch let keychainRollbackError {
                rollbackSucceeded = false
                logger.error(
                    category: "antigravity.split-brain",
                    "Keychain rollback failed after stale agy writeback heal error: \(keychainRollbackError.localizedDescription)"
                )
            }
            logger.error(
                category: "antigravity.split-brain",
                "Failed to restore active Antigravity live credentials after stale session writeback (rolledBack=\(rollbackSucceeded)): \(error.localizedDescription)"
            )
            throw ProviderAdapterError.switchTransactionFailed(
                step: "heal-stale-agy-writeback",
                rolledBack: rollbackSucceeded,
                message: "Failed to restore active Antigravity live credentials after stale session writeback: \(error.localizedDescription)"
            )
        }

        // (e) Commit harvested standby (and any fresher active) credentials to Turna's vault under per-slot serialization
        //     so concurrent refreshes or rotated refresh tokens are merged cleanly without loss.
        let (mergedStale, shouldWriteStaleVault): (AntigravityOAuthCredentials, Bool) = try await {
            await acquireVaultSlot(standbyAccount.credentialSlotID)
            defer { releaseVaultSlot(standbyAccount.credentialSlotID) }

            let latestStale: AntigravityOAuthCredentials
            if let raw = try? await keychainStore.readCredentials(slotID: standbyAccount.credentialSlotID),
               case let .antigravity(stored) = raw
            {
                latestStale = stored
            } else {
                latestStale = storedStale
            }

            let shouldAdoptLiveTokenOverVault: Bool
            switch (lockedLiveCreds.expiresAt, latestStale.expiresAt) {
            case let (liveExp?, storedExp?):
                shouldAdoptLiveTokenOverVault = liveExp > storedExp
                    || (liveExp == storedExp
                        && !lockedLiveCreds.accessToken.isEmpty
                        && lockedLiveCreds.accessToken != latestStale.accessToken)
            case (_?, nil):
                shouldAdoptLiveTokenOverVault = true
            case (nil, _):
                shouldAdoptLiveTokenOverVault = latestStale.accessToken.isEmpty && !lockedLiveCreds.accessToken.isEmpty
            }

            let boundStaleClientKey: String
            if let accountKey = standbyAccount.oauthClientKey?.rawValue, !accountKey.isEmpty {
                boundStaleClientKey = accountKey
            } else if !latestStale.oauthClientKey.isEmpty {
                boundStaleClientKey = latestStale.oauthClientKey
            } else {
                boundStaleClientKey = lockedLiveCreds.oauthClientKey
            }

            let baseFloor: Date?
            if let existingFloor = latestStale.preSwitchLiveExpiresAt {
                baseFloor = existingFloor
            } else if let candidateFloor = Self.earlierDate(latestStale.expiresAt, standbyAccount.tokenExpiresAt),
                      lockedLiveCreds.expiresAt.map({ candidateFloor < $0 }) ?? true
            {
                baseFloor = candidateFloor
            } else {
                baseFloor = nil
            }

            let effectiveRefreshToken: String
            if !latestStale.refreshToken.isEmpty && latestStale.refreshToken != storedStale.refreshToken {
                // Preserve a concurrent rotation that landed while live restore was committing.
                effectiveRefreshToken = latestStale.refreshToken
            } else if shouldAdoptLiveTokenOverVault && !lockedLiveCreds.refreshToken.isEmpty {
                effectiveRefreshToken = lockedLiveCreds.refreshToken
            } else {
                effectiveRefreshToken = latestStale.refreshToken
            }

            let unrecordedMerged: AntigravityOAuthCredentials
            if shouldAdoptLiveTokenOverVault {
                unrecordedMerged = AntigravityOAuthCredentials(
                    accessToken: lockedLiveCreds.accessToken.isEmpty ? latestStale.accessToken : lockedLiveCreds.accessToken,
                    refreshToken: effectiveRefreshToken,
                    idToken: lockedLiveCreds.idToken ?? latestStale.idToken,
                    tokenType: lockedLiveCreds.tokenType.isEmpty ? latestStale.tokenType : lockedLiveCreds.tokenType,
                    scope: lockedLiveCreds.scope ?? latestStale.scope,
                    expiresAt: lockedLiveCreds.expiresAt ?? latestStale.expiresAt,
                    oauthClientKey: boundStaleClientKey,
                    preSwitchLiveExpiresAt: baseFloor,
                    seenLiveTokens: latestStale.seenLiveTokens
                )
            } else {
                unrecordedMerged = AntigravityOAuthCredentials(
                    accessToken: latestStale.accessToken,
                    refreshToken: effectiveRefreshToken,
                    idToken: latestStale.idToken ?? lockedLiveCreds.idToken,
                    tokenType: latestStale.tokenType,
                    scope: latestStale.scope ?? lockedLiveCreds.scope,
                    expiresAt: latestStale.expiresAt,
                    oauthClientKey: boundStaleClientKey,
                    preSwitchLiveExpiresAt: baseFloor,
                    seenLiveTokens: latestStale.seenLiveTokens
                )
            }

            let recordedMerged = Self.recordingLiveDiskToken(
                on: unrecordedMerged,
                liveAccessToken: lockedLiveCreds.accessToken,
                liveExpiresAt: lockedLiveCreds.expiresAt,
                advanceFloorToTokenExpiry: false
            )
            let didChange = (recordedMerged != latestStale)
            if didChange {
                try await keychainStore.writeCredentials(.antigravity(recordedMerged), slotID: standbyAccount.credentialSlotID)
            }
            return (recordedMerged, didChange)
        }()

        var updatedStandby = standbyAccount
        if shouldWriteStaleVault || updatedStandby.tokenExpiresAt != mergedStale.expiresAt {
            updatedStandby.tokenExpiresAt = mergedStale.expiresAt
            updatedStandby.lastRefreshedAt = now
            updatedStandby.updatedAt = now
        }

        var harvestedActiveAccount: AccountProfile?
        if shouldWriteActiveVault {
            let committedActive: AntigravityOAuthCredentials = try await {
                await acquireVaultSlot(expectedActive.credentialSlotID)
                defer { releaseVaultSlot(expectedActive.credentialSlotID) }

                let latestActive: AntigravityOAuthCredentials
                if let raw = try? await keychainStore.readCredentials(slotID: expectedActive.credentialSlotID),
                   case let .antigravity(stored) = raw
                {
                    latestActive = stored
                } else {
                    latestActive = storedActive
                }

                let adoptSiblingOverLatest: Bool
                switch (effectiveActiveCreds.expiresAt, latestActive.expiresAt) {
                case let (sibExp?, latExp?):
                    adoptSiblingOverLatest = sibExp > latExp
                        || (sibExp == latExp && effectiveActiveCreds.accessToken != latestActive.accessToken)
                case (_?, nil):
                    adoptSiblingOverLatest = true
                case (nil, _):
                    adoptSiblingOverLatest = false
                }

                let baseActive: AntigravityOAuthCredentials
                if adoptSiblingOverLatest {
                    baseActive = AntigravityOAuthCredentials(
                        accessToken: effectiveActiveCreds.accessToken,
                        refreshToken: (!latestActive.refreshToken.isEmpty && latestActive.refreshToken != storedActive.refreshToken)
                            ? latestActive.refreshToken
                            : effectiveActiveCreds.refreshToken,
                        idToken: effectiveActiveCreds.idToken ?? latestActive.idToken,
                        tokenType: effectiveActiveCreds.tokenType,
                        scope: effectiveActiveCreds.scope ?? latestActive.scope,
                        expiresAt: effectiveActiveCreds.expiresAt,
                        oauthClientKey: effectiveActiveCreds.oauthClientKey,
                        preSwitchLiveExpiresAt: latestActive.preSwitchLiveExpiresAt,
                        seenLiveTokens: latestActive.seenLiveTokens
                    )
                } else {
                    baseActive = latestActive
                }

                let stampedActive = Self.recordingLiveDiskToken(
                    on: baseActive,
                    liveAccessToken: effectiveActiveCreds.accessToken,
                    liveExpiresAt: effectiveActiveCreds.expiresAt,
                    advanceFloorToTokenExpiry: true
                )
                if stampedActive != latestActive {
                    try await keychainStore.writeCredentials(.antigravity(stampedActive), slotID: expectedActive.credentialSlotID)
                }
                return stampedActive
            }()
            var updatedActive = expectedActive
            updatedActive.tokenExpiresAt = committedActive.expiresAt
            updatedActive.lastRefreshedAt = now
            updatedActive.updatedAt = now
            harvestedActiveAccount = updatedActive
        }

        // (f) Collect restored fingerprints inside the lock and log without sensitive fields.
        let healedFingerprints = collectLiveFileFingerprints(
            recordedAccountKey: expectedActive.deduplicationKey
        )
        logger.info(
            category: "antigravity.split-brain",
            "Healed stale agy session token writeback from standby account \(standbyAccount.id.rawValue); restored active live credentials for \(expectedActive.id.rawValue)."
        )
        return .healedStaleSessionWriteback(
            harvestedStandbyAccount: updatedStandby,
            harvestedActiveAccount: harvestedActiveAccount,
            liveFileFingerprints: healedFingerprints
        )
    }

    // MARK: - Read-Only Process Inspection (IRON RULE: Never Signal/Kill)

    /// Strictly read-only inspection of running `agy` / `agy acp` processes via `/bin/ps` for optional UI display.
    /// NEVER terminates, restarts, or signals any process.
    public func inspectRunningAgyProcesses() async -> [RunningAgyProcess] {
        let request = SubprocessRequest(
            executablePath: "/bin/ps",
            arguments: ["-axo", "pid=,command="],
            environment: nil,
            workingDirectoryPath: nil,
            stdinData: nil,
            timeoutSeconds: 5.0,
            gracePeriodSeconds: 1.0,
            maxOutputBytes: 512 * 1024
        )

        guard let result = try? await subprocessRunner.run(request),
              !result.timedOut,
              result.exitCode == 0
        else {
            return []
        }

        let output = String(decoding: result.stdout, as: UTF8.self)
        return Self.parseRunningAgyProcesses(fromPSOutput: output)
    }

    public static func parseRunningAgyProcesses(fromPSOutput output: String) -> [RunningAgyProcess] {
        var processes: [RunningAgyProcess] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }

            let parts = trimmed.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2,
                  let pid = Int32(parts[0]),
                  pid > 0
            else {
                continue
            }

            let commandLine = String(parts[1]).trimmingCharacters(in: .whitespaces)
            guard !commandLine.isEmpty else { continue }

            let tokens = commandLine.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let executable = tokens.first else { continue }
            let executableName = URL(fileURLWithPath: executable).lastPathComponent

            let isDirectAgy = (executableName == "agy")
                || commandLine.hasSuffix("/agy")
                || commandLine.contains("/agy ")
            let isWrappedAgy: Bool = {
                let runtimes: Set<String> = ["node", "bun", "deno", "env"]
                guard runtimes.contains(executableName) else { return false }
                return tokens.dropFirst().contains { token in
                    let base = URL(fileURLWithPath: token).lastPathComponent
                    return base == "agy" || token.contains("antigravity-cli")
                }
            }()

            guard isDirectAgy || isWrappedAgy else { continue }

            let isACP = tokens.dropFirst().contains("acp")
            processes.append(RunningAgyProcess(pid: pid, commandLine: commandLine, isACP: isACP))
        }
        return processes
    }

    // MARK: - 3-Stage Cloud Code Quota Pipeline

    private enum SummaryFetchOutcome: Sendable {
        case result(QuotaSummaryResult)
        case degraded(String)
        case fatal(any Error)
    }

    private enum ModelsFetchOutcome: Sendable {
        case result(AvailableModelsResult)
        case forbidden(String)
        case fatal(any Error)
    }

    private func fetchAvailableModelsSafely(
        projectID: String?,
        accessToken: String,
        now: Date
    ) async -> ModelsFetchOutcome {
        do {
            let result = try await requestFetchAvailableModels(
                projectID: projectID,
                accessToken: accessToken,
                now: now
            )
            return .result(result)
        } catch let authSignal as CloudCodeAuthSignal {
            switch authSignal {
            case .unauthorized:
                return .fatal(authSignal)
            case let .forbidden(message):
                return .forbidden(message)
            }
        } catch {
            return .fatal(error)
        }
    }

    private func fetchQuotaSummarySafely(
        projectID: String?,
        accessToken: String,
        now: Date
    ) async -> SummaryFetchOutcome {
        do {
            let result = try await requestRetrieveUserQuotaSummary(
                projectID: projectID,
                accessToken: accessToken,
                now: now
            )
            return .result(result)
        } catch let authSignal as CloudCodeAuthSignal {
            switch authSignal {
            case .unauthorized:
                return .fatal(authSignal)
            case let .forbidden(message):
                // Tier 4: generic HTTP 403 on retrieveUserQuotaSummary degrades gracefully to fetchAvailableModels.
                logger.warning(
                    category: "antigravity.quota",
                    "Cloud Code retrieveUserQuotaSummary returned HTTP 403; degrading to fetchAvailableModels: \(LogRedactor.redact(message))"
                )
                return .degraded("retrieveUserQuotaSummary degraded: \(message)")
            }
        } catch is CancellationError {
            return .fatal(CancellationError())
        } catch let error as ProviderAdapterError {
            switch error {
            case .quarantinable, .rateLimited, .unsupportedOperation:
                return .fatal(error)
            default:
                return .degraded("retrieveUserQuotaSummary degraded: \(error.localizedDescription)")
            }
        } catch {
            return .degraded("retrieveUserQuotaSummary degraded: \(error.localizedDescription)")
        }
    }

    private func fetchQuotaWithAccessToken(
        account: AccountProfile,
        accessToken: String,
        now: Date
    ) async throws -> QuotaSnapshot {
        // Stage 1: Always call loadCodeAssist on quota refresh (cached projectID/tier only as fallback on network error).
        var codeAssist = try await resolveCodeAssist(
            for: account,
            accessToken: accessToken,
            allowCachedFallbackOnNetworkError: true,
            now: now
        )

        // Stage 2 & 3: Parallelize retrieveUserQuotaSummary and fetchAvailableModels once projectID is resolved.
        let initialProjectID = codeAssist.projectID
        var effectiveProjectID = initialProjectID
        async let initialModelsTask = fetchAvailableModelsSafely(
            projectID: initialProjectID,
            accessToken: accessToken,
            now: now
        )
        async let initialSummaryTask = fetchQuotaSummarySafely(
            projectID: initialProjectID,
            accessToken: accessToken,
            now: now
        )

        let firstModelsOutcome = await initialModelsTask
        let firstSummaryOutcome = await initialSummaryTask

        func isValidationBlockedFatal(_ error: any Error) -> Bool {
            guard let adapterError = error as? ProviderAdapterError,
                  case let .quarantinable(reason, _) = adapterError,
                  reason == .validationBlocked
            else {
                return false
            }
            return true
        }

        func rethrowImmediateFatalIfNeeded(
            models: ModelsFetchOutcome,
            summary: SummaryFetchOutcome,
            canFallbackToEmptyProject: Bool
        ) throws {
            if case let .fatal(error) = models {
                if !(canFallbackToEmptyProject && isValidationBlockedFatal(error)) {
                    throw error
                }
            }
            if case let .fatal(error) = summary {
                if !(canFallbackToEmptyProject && isValidationBlockedFatal(error)) {
                    throw error
                }
            }
        }

        func modelsHasAuthoritativeData(_ outcome: ModelsFetchOutcome) -> Bool {
            guard case let .result(.loaded(loaded)) = outcome else {
                return false
            }
            return !loaded.buckets.isEmpty
        }

        func summaryHasAuthoritativeData(_ outcome: SummaryFetchOutcome) -> Bool {
            guard case let .result(.parsed(rawSummary?)) = outcome else {
                return false
            }
            let preview = Self.finalizeQuotaSummary(rawSummary, dropThirdPartyBuckets: false)
            return !preview.buckets.isEmpty || preview.primaryWindow != nil
        }

        try rethrowImmediateFatalIfNeeded(
            models: firstModelsOutcome,
            summary: firstSummaryOutcome,
            canFallbackToEmptyProject: initialProjectID != nil
        )

        let modelsNeedsStaleRefresh: Bool
        if case .result(.staleProject) = firstModelsOutcome {
            modelsNeedsStaleRefresh = true
        } else {
            modelsNeedsStaleRefresh = false
        }

        let summaryNeedsStaleRefresh: Bool
        if case .result(.staleProject) = firstSummaryOutcome {
            summaryNeedsStaleRefresh = true
        } else {
            summaryNeedsStaleRefresh = false
        }

        var finalModelsOutcome: ModelsFetchOutcome
        var finalSummaryOutcome: SummaryFetchOutcome

        if modelsNeedsStaleRefresh || summaryNeedsStaleRefresh {
            codeAssistCache.removeValue(forKey: account.id)
            codeAssist = try await resolveCodeAssist(
                for: account,
                accessToken: accessToken,
                allowCachedFallbackOnNetworkError: false,
                allowPersistedProjectFallback: false,
                now: now
            )
            let refreshedProjectID = codeAssist.projectID
            effectiveProjectID = refreshedProjectID

            if (modelsNeedsStaleRefresh && summaryNeedsStaleRefresh) || refreshedProjectID != initialProjectID {
                async let retryModelsTask = fetchAvailableModelsSafely(
                    projectID: refreshedProjectID,
                    accessToken: accessToken,
                    now: now
                )
                async let retrySummaryTask = fetchQuotaSummarySafely(
                    projectID: refreshedProjectID,
                    accessToken: accessToken,
                    now: now
                )
                finalModelsOutcome = await retryModelsTask
                finalSummaryOutcome = await retrySummaryTask
            } else if modelsNeedsStaleRefresh {
                finalModelsOutcome = await fetchAvailableModelsSafely(
                    projectID: refreshedProjectID,
                    accessToken: accessToken,
                    now: now
                )
                finalSummaryOutcome = firstSummaryOutcome
            } else {
                finalModelsOutcome = firstModelsOutcome
                finalSummaryOutcome = await fetchQuotaSummarySafely(
                    projectID: refreshedProjectID,
                    accessToken: accessToken,
                    now: now
                )
            }
        } else {
            finalModelsOutcome = firstModelsOutcome
            finalSummaryOutcome = firstSummaryOutcome
        }

        try rethrowImmediateFatalIfNeeded(
            models: finalModelsOutcome,
            summary: finalSummaryOutcome,
            canFallbackToEmptyProject: effectiveProjectID != nil
        )

        var modelsBlockedByProject = false
        var summaryStaleOnProject = false
        var summaryValidationBlockedOnProject = false
        if effectiveProjectID != nil {
            switch finalModelsOutcome {
            case .result(.staleProject):
                modelsBlockedByProject = true
            case .forbidden:
                modelsBlockedByProject = !summaryHasAuthoritativeData(finalSummaryOutcome)
            case let .fatal(error):
                modelsBlockedByProject = isValidationBlockedFatal(error)
            case .result(.loaded):
                modelsBlockedByProject = false
            }

            switch finalSummaryOutcome {
            case .result(.staleProject):
                summaryStaleOnProject = true
            case let .fatal(error):
                summaryValidationBlockedOnProject = isValidationBlockedFatal(error)
            case .result(.parsed), .result(.emptyOrUnavailable), .degraded:
                break
            }
        }

        if modelsBlockedByProject || summaryValidationBlockedOnProject || summaryStaleOnProject {
            logger.info(
                category: "antigravity.quota",
                "Retrying Cloud Code quota stages without project ID for account \(account.id.rawValue)."
            )
            if !modelsBlockedByProject && !summaryValidationBlockedOnProject && summaryStaleOnProject {
                // Models already succeeded for effectiveProjectID; retry summary without project so authoritative
                // summary windows/credits are not lost when only retrieveUserQuotaSummary rejects the project.
                async let emptyProjectModelsTask = fetchAvailableModelsSafely(
                    projectID: nil,
                    accessToken: accessToken,
                    now: now
                )
                async let emptyProjectSummaryTask = fetchQuotaSummarySafely(
                    projectID: nil,
                    accessToken: accessToken,
                    now: now
                )
                let retryModelsOutcome = await emptyProjectModelsTask
                let retrySummaryOutcome = await emptyProjectSummaryTask

                if case let .fatal(error) = retrySummaryOutcome, !isValidationBlockedFatal(error) {
                    throw error
                }
                if case let .fatal(error) = retryModelsOutcome, !isValidationBlockedFatal(error) {
                    throw error
                }

                let retryModelsAuthoritative = modelsHasAuthoritativeData(retryModelsOutcome)
                let retrySummaryAuthoritative = summaryHasAuthoritativeData(retrySummaryOutcome)

                if retrySummaryAuthoritative {
                    finalSummaryOutcome = retrySummaryOutcome
                    let priorModelsAuthoritative = modelsHasAuthoritativeData(finalModelsOutcome)
                    if retryModelsAuthoritative || !priorModelsAuthoritative {
                        if case .result(.loaded) = retryModelsOutcome {
                            finalModelsOutcome = retryModelsOutcome
                        }
                        let clearedEntry = CachedCodeAssist(
                            projectID: nil,
                            clearedStaleProjectID: true,
                            tier: codeAssist.tier,
                            rawTier: codeAssist.rawTier,
                            hasIdentifiableTier: codeAssist.hasIdentifiableTier,
                            fetchedAt: codeAssist.fetchedAt
                        )
                        codeAssist = clearedEntry
                        codeAssistCache[account.id] = clearedEntry
                    }
                }
            } else {
                async let emptyProjectModelsTask = fetchAvailableModelsSafely(
                    projectID: nil,
                    accessToken: accessToken,
                    now: now
                )
                async let emptyProjectSummaryTask = fetchQuotaSummarySafely(
                    projectID: nil,
                    accessToken: accessToken,
                    now: now
                )
                let retryModelsOutcome = await emptyProjectModelsTask
                let retrySummaryOutcome = await emptyProjectSummaryTask

                if case let .fatal(error) = retryModelsOutcome {
                    throw error
                }
                if case let .fatal(error) = retrySummaryOutcome {
                    throw error
                }

                let retryHasActualQuotaData = modelsHasAuthoritativeData(retryModelsOutcome)
                    || summaryHasAuthoritativeData(retrySummaryOutcome)

                if retryHasActualQuotaData {
                    finalModelsOutcome = retryModelsOutcome
                    finalSummaryOutcome = retrySummaryOutcome
                    let clearedEntry = CachedCodeAssist(
                        projectID: nil,
                        clearedStaleProjectID: true,
                        tier: codeAssist.tier,
                        rawTier: codeAssist.rawTier,
                        hasIdentifiableTier: codeAssist.hasIdentifiableTier,
                        fetchedAt: codeAssist.fetchedAt
                    )
                    codeAssist = clearedEntry
                    codeAssistCache[account.id] = clearedEntry
                }
            }
        }

        if case let .fatal(error) = finalModelsOutcome {
            throw error
        }
        if case let .fatal(error) = finalSummaryOutcome {
            throw error
        }

        var parsedSummary: RawQuotaSummary?
        var partialError: String?
        switch finalSummaryOutcome {
        case let .result(.parsed(summary)):
            parsedSummary = summary
        case .result(.staleProject), .result(.emptyOrUnavailable):
            break
        case let .degraded(message):
            partialError = message
        case let .fatal(error):
            throw error
        }

        let modelsOutcome: AvailableModelsOutcome
        switch finalModelsOutcome {
        case let .result(.loaded(outcome)):
            modelsOutcome = outcome
        case .result(.staleProject):
            throw ProviderAdapterError.invalidResponse(
                message: "Cloud Code fetchAvailableModels rejected refreshed cloudaicompanionProject."
            )
        case let .forbidden(detail):
            logger.warning(
                category: "antigravity.quota",
                "Cloud Code fetchAvailableModels returned HTTP 403 for account \(account.id.rawValue): \(LogRedactor.redact(detail))"
            )
            let summaryPreview = parsedSummary.map {
                Self.finalizeQuotaSummary($0, dropThirdPartyBuckets: false)
            }
            let hasAuthoritativeSummary = summaryPreview.map {
                !$0.buckets.isEmpty || $0.primaryWindow != nil
            } ?? false
            if hasAuthoritativeSummary {
                modelsOutcome = AvailableModelsOutcome(
                    buckets: [],
                    hasNonEmptyModelsMap: false,
                    hasThirdPartyModels: false,
                    excludedModelIDs: []
                )
                partialError = partialError.map { "\($0); \(detail)" } ?? detail
            } else {
                throw CloudCodeAuthSignal.forbidden(message: detail)
            }
        case let .fatal(error):
            throw error
        }

        // [3P ISOLATION]: Drop Claude/GPT/3P summary buckets if fetchAvailableModels returned a non-empty
        // model map containing zero 3P models.
        let dropThirdPartySummaryBuckets = modelsOutcome.hasNonEmptyModelsMap && !modelsOutcome.hasThirdPartyModels
        let authoritativeSummary = parsedSummary.map {
            Self.finalizeQuotaSummary($0, dropThirdPartyBuckets: dropThirdPartySummaryBuckets)
        }
        let isAllowedSummaryBucket: (ModelQuotaBucket) -> Bool = { bucket in
            let trimmedID = bucket.bucketID.trimmingCharacters(in: .whitespacesAndNewlines)
            if modelsOutcome.excludedModelIDs.contains(bucket.bucketID)
                || modelsOutcome.excludedModelIDs.contains(trimmedID)
            {
                return false
            }
            return !Self.isExcludedModelID(
                bucket.bucketID,
                displayName: bucket.displayName,
                excludeAuxiliarySuffixes: true
            )
        }
        let rawNormalizedSummaryBuckets = authoritativeSummary?.normalizedBuckets ?? []
        let filteredSummaryEntries = rawNormalizedSummaryBuckets.filter { isAllowedSummaryBucket($0.bucket) }
        let effectiveSummaryEntries = filteredSummaryEntries.isEmpty
            ? rawNormalizedSummaryBuckets
            : filteredSummaryEntries

        // Legacy flat summary (no bucket array, only top-level primaryWindow): do not synthesize
        // unauthoritative poolQuotas from single-pool or mismatched model buckets, EXCEPT when dual
        // 1P Gemini + 3P model buckets exist and the flat summary matches one of the two pools
        // (matching TurnaFormatting.resolvedAntigravityPools so AutoSwitchEngine and UI stay aligned).
        let isLegacyFlatSummary = (authoritativeSummary?.buckets.isEmpty == true)
            && (authoritativeSummary?.primaryWindow != nil)
        let poolQuotas: [QuotaPoolSnapshot]
        if isLegacyFlatSummary, let flatPrimary = authoritativeSummary?.primaryWindow {
            poolQuotas = Self.buildLegacyFlatDualPoolQuotas(
                flatPrimary: flatPrimary,
                flatSecondary: authoritativeSummary?.secondaryWindow,
                modelBuckets: modelsOutcome.buckets
            )
        } else {
            poolQuotas = Self.buildPoolQuotas(
                summaryBuckets: effectiveSummaryEntries,
                modelBuckets: modelsOutcome.buckets,
                now: now
            )
        }

        let finalBuckets: [ModelQuotaBucket]
        let source: QuotaSource

        if let summary = authoritativeSummary, !summary.buckets.isEmpty {
            if modelsOutcome.buckets.count >= 2 {
                let hasThirdPartyModelBuckets = modelsOutcome.buckets.contains {
                    Self.classifyModelBucketPoolKind($0) == .thirdParty
                }
                if !hasThirdPartyModelBuckets {
                    let survivingThirdPartySummaryBuckets = Self.deduplicateBuckets(
                        effectiveSummaryEntries.compactMap { entry in
                            guard entry.poolKind == .thirdParty else {
                                return nil
                            }
                            return entry.bucket
                        }
                    )
                    finalBuckets = survivingThirdPartySummaryBuckets.isEmpty
                        ? modelsOutcome.buckets
                        : Self.deduplicateBuckets(modelsOutcome.buckets + survivingThirdPartySummaryBuckets)
                } else {
                    finalBuckets = modelsOutcome.buckets
                }
            } else {
                let filteredSummaryBuckets = summary.buckets.filter(isAllowedSummaryBucket)
                finalBuckets = filteredSummaryBuckets.isEmpty ? modelsOutcome.buckets : filteredSummaryBuckets
            }
            source = .cloudcodeSummary
        } else if authoritativeSummary?.primaryWindow != nil {
            finalBuckets = modelsOutcome.buckets
            source = .cloudcodeSummary
        } else if !modelsOutcome.buckets.isEmpty {
            finalBuckets = modelsOutcome.buckets
            source = .cloudcodeModels
        } else {
            finalBuckets = []
            source = .cloudcodeModels
        }

        // Anchor top-level primaryWindow/secondaryWindow on the Gemini pool first (falling back to
        // Third-Party only when no Gemini pool exists) so 3P depletion never pollutes compact
        // summaries or triggers false auto-switches, while poolQuotas retains all pools for detail views.
        let primaryWindow: QuotaWindow
        let secondaryWindow: QuotaWindow?
        if let anchorPool = poolQuotas.first(where: { $0.kind == .gemini }) ?? poolQuotas.first {
            primaryWindow = anchorPool.primaryWindow
            secondaryWindow = anchorPool.secondaryWindow
        } else if let summary = authoritativeSummary, !summary.buckets.isEmpty {
            let effectiveOverallWindows = filteredSummaryEntries.isEmpty
                ? (primary: summary.primaryWindow, secondary: summary.secondaryWindow)
                : Self.selectSummaryWindows(from: effectiveSummaryEntries)
            primaryWindow = effectiveOverallWindows.primary
                ?? summary.primaryWindow
                ?? Self.tightestBucket(in: summary.buckets)!.window
            secondaryWindow = effectiveOverallWindows.secondary
        } else if let summaryWindow = authoritativeSummary?.primaryWindow {
            primaryWindow = summaryWindow
            secondaryWindow = authoritativeSummary?.secondaryWindow
        } else if let tightest = Self.tightestBucket(in: modelsOutcome.buckets) {
            primaryWindow = tightest.window
            secondaryWindow = nil
        } else {
            primaryWindow = QuotaWindow(utilization: 0.0)
            secondaryWindow = nil
        }

        return QuotaSnapshot(
            accountID: account.id,
            provider: .antigravity,
            fetchedAt: now,
            primaryWindow: primaryWindow,
            secondaryWindow: secondaryWindow,
            modelBuckets: finalBuckets,
            poolQuotas: poolQuotas,
            tier: codeAssist.tier,
            rawTier: codeAssist.rawTier,
            resetCredits: authoritativeSummary?.resetCredits,
            extraUsage: nil,
            source: source,
            partialError: partialError
        )
    }

    private func resolveCodeAssist(
        for account: AccountProfile,
        accessToken: String,
        allowCachedFallbackOnNetworkError: Bool,
        allowPersistedProjectFallback: Bool = true,
        now: Date
    ) async throws -> CachedCodeAssist {
        let payload: [String: Any] = [
            "metadata": [
                "ideType": "ANTIGRAVITY",
            ],
        ]
        let body = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])

        let response: CloudCodeResponse
        do {
            response = try await sendCloudCodePOST(
                path: AntigravityProtocolConstants.loadCodeAssistPath,
                body: body,
                accessToken: accessToken,
                endpoints: cloudCodeEndpoints,
                now: now
            )
        } catch let authSignal as CloudCodeAuthSignal {
            if case let .forbidden(detail) = authSignal {
                logger.warning(
                    category: "antigravity.quota",
                    "Cloud Code loadCodeAssist returned HTTP 403 for account \(account.id.rawValue): \(LogRedactor.redact(detail))"
                )
            }
            throw authSignal
        } catch let error as ProviderAdapterError {
            if allowCachedFallbackOnNetworkError,
               case let .transientNetwork(message) = error,
               message != Self.captivePortalHTMLMessage
            {
                if let cached = codeAssistCache[account.id] {
                    if cached.blockingError != nil {
                        throw error
                    }
                    logger.warning(
                        category: "antigravity.quota",
                        "loadCodeAssist hit transient network error; falling back to cached project/tier for account \(account.id.rawValue)."
                    )
                    return cached
                }
                if account.health != .quarantined,
                   let persistedProject = account.cloudCompanionProjectID?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !persistedProject.isEmpty
                {
                    logger.warning(
                        category: "antigravity.quota",
                        "loadCodeAssist hit transient network error; falling back to persisted project/tier for account \(account.id.rawValue)."
                    )
                    let fallbackTier = account.subscriptionTier == .unknown ? .free : account.subscriptionTier
                    let seeded = CachedCodeAssist(
                        projectID: persistedProject,
                        tier: fallbackTier,
                        rawTier: account.rawTier,
                        hasIdentifiableTier: account.subscriptionTier != .unknown,
                        fetchedAt: account.profileFetchedAt ?? now
                    )
                    codeAssistCache[account.id] = seeded
                    return seeded
                }
            }
            throw error
        }

        guard (200...299).contains(response.statusCode) else {
            throw ProviderAdapterError.invalidResponse(
                message: "Cloud Code loadCodeAssist failed with HTTP \(response.statusCode)."
            )
        }

        guard let root = try? JSONSerialization.jsonObject(with: response.body, options: []) as? [String: Any] else {
            throw ProviderAdapterError.invalidResponse(
                message: "Unable to parse Cloud Code loadCodeAssist JSON response."
            )
        }

        let persistedProject = account.cloudCompanionProjectID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedProjectID = Self.parseCloudCompanionProjectID(from: root)
        let projectID: String?
        if let parsedProjectID {
            projectID = parsedProjectID
        } else if allowPersistedProjectFallback {
            projectID = codeAssistCache[account.id]?.projectID
                ?? (persistedProject?.isEmpty == false ? persistedProject : nil)
        } else {
            projectID = nil
        }
        let (tier, rawTier, hasIdentifiableTier) = Self.parseSubscriptionTier(from: root)
        let deferNestedValidationSignals = Self.hasUsableCodeAssistAccess(
            in: root,
            parsedProjectID: parsedProjectID
        )
        do {
            try Self.checkValidationOrSuspensionSignals(
                in: root,
                rawBody: response.body,
                deferNestedValidationSignals: deferNestedValidationSignals
            )
        } catch let blockingError as ProviderAdapterError {
            codeAssistCache[account.id] = CachedCodeAssist(
                projectID: projectID,
                clearedStaleProjectID: !allowPersistedProjectFallback && parsedProjectID == nil,
                tier: tier,
                rawTier: rawTier,
                hasIdentifiableTier: hasIdentifiableTier,
                blockingError: blockingError,
                fetchedAt: now
            )
            throw blockingError
        }

        let entry = CachedCodeAssist(
            projectID: projectID,
            clearedStaleProjectID: !allowPersistedProjectFallback && parsedProjectID == nil,
            tier: tier,
            rawTier: rawTier,
            hasIdentifiableTier: hasIdentifiableTier,
            blockingError: nil,
            fetchedAt: now
        )
        codeAssistCache[account.id] = entry
        return entry
    }

    private struct ParsedSummaryBucket: Sendable, Equatable {
        let bucket: ModelQuotaBucket
        let groupID: String?
        let groupName: String?
        let rawWindowHint: String?
    }

    private struct RawQuotaSummary: Sendable, Equatable {
        let rawBuckets: [ParsedSummaryBucket]
        let fallbackFlatPrimaryWindow: QuotaWindow?
        let resetCredits: ResetCreditsInfo?
    }

    private struct NormalizedSummaryBucket: Sendable, Equatable {
        let bucket: ModelQuotaBucket
        let poolKind: QuotaPoolKind
        let cadence: SummaryWindowCadence
    }

    private struct ParsedQuotaSummary: Sendable, Equatable {
        let primaryWindow: QuotaWindow?
        let secondaryWindow: QuotaWindow?
        let buckets: [ModelQuotaBucket]
        let normalizedBuckets: [NormalizedSummaryBucket]
        let resetCredits: ResetCreditsInfo?
    }

    private enum QuotaSummaryResult: Sendable {
        case parsed(RawQuotaSummary?)
        case staleProject
        case emptyOrUnavailable
    }

    private func requestRetrieveUserQuotaSummary(
        projectID: String?,
        accessToken: String,
        now: Date
    ) async throws -> QuotaSummaryResult {
        let payloadObject: [String: Any] = projectID.map { ["project": $0] } ?? [:]
        let body = try JSONSerialization.data(withJSONObject: payloadObject, options: [.sortedKeys])
        let response = try await sendCloudCodePOST(
            path: AntigravityProtocolConstants.retrieveUserQuotaSummaryPath,
            body: body,
            accessToken: accessToken,
            endpoints: cloudCodeQuotaEndpoints,
            sandbox400FallbackEndpoint: cloudCodeProdFallbackEndpoint,
            now: now
        )

        if response.statusCode == 400 {
            let lowerBody = String(decoding: response.body, as: UTF8.self).lowercased()
            if Self.isLocationUnsupportedText(lowerBody) {
                throw ProviderAdapterError.unsupportedOperation(
                    "Antigravity Cloud Code rejected request due to unsupported user location (HTTP 400)."
                )
            }
            return .staleProject
        }

        if response.statusCode == 404 {
            return .staleProject
        }

        guard (200...299).contains(response.statusCode) else {
            return .emptyOrUnavailable
        }

        guard !response.body.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: response.body, options: []) as? [String: Any]
        else {
            return .emptyOrUnavailable
        }

        try Self.checkValidationOrSuspensionSignals(in: root, rawBody: response.body)

        return .parsed(Self.parseQuotaSummary(from: root))
    }

    private struct AvailableModelsOutcome: Sendable, Equatable {
        let buckets: [ModelQuotaBucket]
        let hasNonEmptyModelsMap: Bool
        let hasThirdPartyModels: Bool
        let excludedModelIDs: Set<String>
    }

    private enum AvailableModelsResult: Sendable {
        case loaded(AvailableModelsOutcome)
        case staleProject
    }

    private func requestFetchAvailableModels(
        projectID: String?,
        accessToken: String,
        now: Date
    ) async throws -> AvailableModelsResult {
        let payloadObject: [String: Any] = projectID.map { ["project": $0] } ?? [:]
        let body = try JSONSerialization.data(withJSONObject: payloadObject, options: [.sortedKeys])
        let response = try await sendCloudCodePOST(
            path: AntigravityProtocolConstants.fetchAvailableModelsPath,
            body: body,
            accessToken: accessToken,
            endpoints: cloudCodeQuotaEndpoints,
            sandbox400FallbackEndpoint: cloudCodeProdFallbackEndpoint,
            now: now
        )

        if response.statusCode == 400 {
            let lowerBody = String(decoding: response.body, as: UTF8.self).lowercased()
            if Self.isLocationUnsupportedText(lowerBody) {
                throw ProviderAdapterError.unsupportedOperation(
                    "Antigravity Cloud Code rejected request due to unsupported user location (HTTP 400)."
                )
            }
            return .staleProject
        }

        if response.statusCode == 404 {
            return .staleProject
        }

        guard (200...299).contains(response.statusCode) else {
            throw ProviderAdapterError.invalidResponse(
                message: "Cloud Code fetchAvailableModels failed with HTTP \(response.statusCode)."
            )
        }

        guard let root = try? JSONSerialization.jsonObject(with: response.body, options: []) as? [String: Any] else {
            throw ProviderAdapterError.invalidResponse(
                message: "Unable to parse Cloud Code fetchAvailableModels JSON response."
            )
        }

        try Self.checkValidationOrSuspensionSignals(in: root, rawBody: response.body)

        guard let modelsDict = root["models"] as? [String: Any] else {
            return .loaded(
                AvailableModelsOutcome(
                    buckets: [],
                    hasNonEmptyModelsMap: false,
                    hasThirdPartyModels: false,
                    excludedModelIDs: Self.extractAuxiliaryExcludedModelIDs(from: root)
                )
            )
        }

        let hasNonEmptyModelsMap = !modelsDict.isEmpty
        let agentVisibleModelIDs = Self.extractModelIDsFromSorts(root["agentModelSorts"])
            .union(Self.extractModelIDsFromSorts(root["agent_model_sorts"]))
        let visibleModelIDs = !agentVisibleModelIDs.isEmpty
            ? agentVisibleModelIDs
            : Self.extractModelIDsFromSorts(root["clientModelSorts"])
                .union(Self.extractModelIDsFromSorts(root["client_model_sorts"]))
        let auxiliaryExcludedModelIDs = Self.extractAuxiliaryExcludedModelIDs(from: root)
        var excludedModelIDs = auxiliaryExcludedModelIDs

        var hasThirdPartyModels = false
        var groupedByFamily: [String: ModelQuotaBucket] = [:]
        groupedByFamily.reserveCapacity(modelsDict.count)

        for (modelID, rawValue) in modelsDict {
            let trimmedModelID = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
            if auxiliaryExcludedModelIDs.contains(modelID) || auxiliaryExcludedModelIDs.contains(trimmedModelID) {
                excludedModelIDs.insert(modelID)
                excludedModelIDs.insert(trimmedModelID)
                continue
            }
            if !visibleModelIDs.isEmpty,
               !visibleModelIDs.contains(modelID),
               !visibleModelIDs.contains(trimmedModelID)
            {
                excludedModelIDs.insert(modelID)
                excludedModelIDs.insert(trimmedModelID)
                continue
            }
            guard let modelObj = rawValue as? [String: Any] else { continue }
            if (modelObj["isInternal"] as? Bool) == true
                || (modelObj["is_internal"] as? Bool) == true
                || (modelObj["deprecated"] as? Bool) == true
                || (modelObj["isDeprecated"] as? Bool) == true
                || (modelObj["is_deprecated"] as? Bool) == true
            {
                excludedModelIDs.insert(modelID)
                excludedModelIDs.insert(trimmedModelID)
                continue
            }
            if let apiProvider = (modelObj["apiProvider"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               apiProvider == "API_PROVIDER_INTERNAL"
            {
                excludedModelIDs.insert(modelID)
                excludedModelIDs.insert(trimmedModelID)
                continue
            }
            if Self.isDisabledFlagSet(in: modelObj) {
                excludedModelIDs.insert(modelID)
                excludedModelIDs.insert(trimmedModelID)
                continue
            }

            let rawDisplay = (modelObj["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.isExcludedModelID(
                modelID,
                displayName: rawDisplay,
                excludeAuxiliarySuffixes: visibleModelIDs.isEmpty
            ) {
                excludedModelIDs.insert(modelID)
                excludedModelIDs.insert(trimmedModelID)
                continue
            }

            let hasDisplayName = (rawDisplay?.isEmpty == false)
            let isRecommended = (modelObj["recommended"] as? Bool) == true
            guard hasDisplayName || isRecommended else {
                continue
            }

            if Self.isThirdPartyModelIdentifier(modelID)
                || (rawDisplay.map(Self.isThirdPartyModelIdentifier) ?? false)
            {
                hasThirdPartyModels = true
            }

            guard let quotaInfo = modelObj["quotaInfo"] as? [String: Any] else {
                continue
            }
            let remainingDict = quotaInfo["remaining"] as? [String: Any]
            let rawResetValue = quotaInfo["resetTime"]
                ?? quotaInfo["reset_time"]
                ?? remainingDict?["resetTime"]
                ?? remainingDict?["reset_time"]
            let resetAt = AntigravityDateParser.parse(rawResetValue)
            let hasResetTime = (resetAt != nil) || Self.isNonEmptyStringValue(rawResetValue)

            let remainingFraction: Double
            if let parsedFraction = Self.extractDouble(
                quotaInfo["remainingFraction"]
                    ?? quotaInfo["remaining_fraction"]
                    ?? remainingDict?["remainingFraction"]
                    ?? remainingDict?["remaining_fraction"]
                    ?? remainingDict?["fraction"]
            ) {
                remainingFraction = parsedFraction
            } else if hasResetTime {
                // Proto3 JSON omits 0.0 default fields when a bucket is depleted.
                remainingFraction = 0.0
            } else {
                continue
            }

            let clampedRemaining = min(max(remainingFraction, 0.0), 1.0)
            let utilization = 1.0 - clampedRemaining
            let explicitWindowSeconds = Self.parseWindowSeconds(
                quotaInfo["window"]
                    ?? quotaInfo["windowSeconds"]
                    ?? quotaInfo["window_seconds"]
                    ?? quotaInfo["duration"]
                    ?? quotaInfo["quotaWindow"]
                    ?? quotaInfo["quota_window"]
                    ?? remainingDict?["window"]
                    ?? remainingDict?["windowSeconds"]
                    ?? remainingDict?["window_seconds"]
            )
            let resolvedWindowSeconds = explicitWindowSeconds
                ?? Self.inferModelWindowSeconds(resetsAt: resetAt, now: now)
            let window = QuotaWindow(
                utilization: utilization,
                resetsAt: resetAt,
                windowSeconds: resolvedWindowSeconds
            )
            let isDepleted = clampedRemaining <= 0.005
            let rawName = hasDisplayName ? rawDisplay! : modelID
            let canonicalDisplayName = Self.canonicalModelFamilyDisplayName(rawName)

            let candidate = ModelQuotaBucket(
                bucketID: modelID,
                displayName: canonicalDisplayName,
                window: window,
                isDepleted: isDepleted
            )
            let familyKey = Self.normalizedBucketDisplayName(canonicalDisplayName)
            if let existing = groupedByFamily[familyKey] {
                groupedByFamily[familyKey] = Self.mergeFamilyBucket(existing: existing, incoming: candidate)
            } else {
                groupedByFamily[familyKey] = candidate
            }
        }

        var buckets = Array(groupedByFamily.values)
        buckets.sort { $0.bucketID < $1.bucketID }
        return .loaded(
            AvailableModelsOutcome(
                buckets: buckets,
                hasNonEmptyModelsMap: hasNonEmptyModelsMap,
                hasThirdPartyModels: hasThirdPartyModels,
                excludedModelIDs: excludedModelIDs
            )
        )
    }

    // MARK: - Cloud Code Endpoint Fallback Chain

    private static func isSandboxEndpoint(_ endpoint: URL) -> Bool {
        guard let host = endpoint.host?.lowercased() else { return false }
        return host == "daily-cloudcode-pa.sandbox.googleapis.com"
            || host == "sandbox-cloudcode-pa.googleapis.com"
            || host.contains(".sandbox.")
            || host.hasPrefix("sandbox-")
    }

    private func sendCloudCodePOST(
        path: String,
        body: Data,
        accessToken: String,
        endpoints: [URL],
        sandbox400FallbackEndpoint: URL? = nil,
        now: Date
    ) async throws -> CloudCodeResponse {
        let baseEndpoints = endpoints.isEmpty ? cloudCodeEndpoints : endpoints
        var endpointsToTry = orderedEndpoints(from: baseEndpoints, at: now)
        let primaryEndpoint = baseEndpoints[0]
        let userAgent = resolvedHubUserAgent()

        var lastTransientError: ProviderAdapterError?
        var lastRateLimitError: ProviderAdapterError?
        var primaryHadTransientFailureInRequest = false
        var appendedSandbox400Fallback = false
        var index = 0

        while index < endpointsToTry.count {
            let endpoint = endpointsToTry[index]
            let isEmergencySandbox400Fallback = appendedSandbox400Fallback
                && endpoint == sandbox400FallbackEndpoint
            index += 1

            let base = endpoint.absoluteString.hasSuffix("/")
                ? String(endpoint.absoluteString.dropLast())
                : endpoint.absoluteString
            guard let requestURL = URL(string: base + path) else {
                continue
            }

            let request = HTTPRequest(
                url: requestURL,
                method: .post,
                headers: [
                    "Authorization": "Bearer \(accessToken)",
                    "Content-Type": "application/json",
                    "Accept": "application/json",
                    "User-Agent": userAgent,
                ],
                body: body,
                timeoutSeconds: 15.0
            )

            let response: HTTPResponse
            do {
                response = try await httpTransport.send(request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if endpoint == primaryEndpoint {
                    primaryConsecutiveFailures += 1
                    primaryHadTransientFailureInRequest = true
                }
                lastTransientError = .transientNetwork(
                    message: "Cloud Code network error at \(endpoint.host ?? endpoint.absoluteString): \(error.localizedDescription)"
                )
                continue
            }

            // NEVER blindly replay HTTP 401 or 403 across fallback endpoints!
            if response.statusCode == 401 {
                throw CloudCodeAuthSignal.unauthorized(
                    message: "Cloud Code returned HTTP 401 Unauthorized."
                )
            }

            if response.statusCode == 403 {
                try Self.classifyForbiddenResponse(body: response.body)
            }

            // Sandbox endpoints reject non-US IPs with HTTP 400 (often INVALID_ARGUMENT / location is not supported).
            // Mark the sandbox endpoint unavailable, clear any sticky sandbox preference, and fall back to the next
            // endpoint (including prod fallback) instead of returning HTTP 400 and amplifying into .staleProject.
            if response.statusCode == 400 && Self.isSandboxEndpoint(endpoint) {
                if let preferred = preferredFallbackEndpoint,
                   preferred == endpoint || Self.isSandboxEndpoint(preferred)
                {
                    preferredFallbackEndpoint = nil
                    preferredFallbackExpiresAt = nil
                }
                let lowerBody = String(decoding: response.body, as: UTF8.self).lowercased()
                let isLocationOrInvalidArg = Self.isLocationUnsupportedText(lowerBody)
                    || lowerBody.contains("invalid_argument")
                lastTransientError = .transientNetwork(
                    message: isLocationOrInvalidArg
                        ? "Cloud Code sandbox endpoint \(endpoint.host ?? endpoint.absoluteString) rejected request with HTTP 400 (location/argument unsupported on sandbox)."
                        : "Cloud Code sandbox endpoint \(endpoint.host ?? endpoint.absoluteString) returned HTTP 400; treating sandbox endpoint as unavailable."
                )
                logger.warning(
                    category: "antigravity.quota",
                    "Cloud Code sandbox endpoint \(endpoint.host ?? endpoint.absoluteString) returned HTTP 400; clearing sandbox sticky preference and falling back."
                )
                if let fallback = sandbox400FallbackEndpoint,
                   !appendedSandbox400Fallback,
                   !endpointsToTry.contains(fallback)
                {
                    endpointsToTry.append(fallback)
                    appendedSandbox400Fallback = true
                }
                continue
            }

            // If we only reached an emergency prod fallback for quota calls after sandbox HTTP 400,
            // never let a prod 400/404 masquerade as .staleProject and trigger loadCodeAssist retries.
            if isEmergencySandbox400Fallback && (response.statusCode == 400 || response.statusCode == 404) {
                lastTransientError = .transientNetwork(
                    message: "Cloud Code fallback endpoint \(endpoint.host ?? endpoint.absoluteString) returned HTTP \(response.statusCode) after sandbox HTTP 400."
                )
                continue
            }

            // Allow HTTP 429 on daily to fall back to sandbox before throwing .rateLimited.
            if response.statusCode == 429 {
                let retryAfter = Self.parseRetryAfter(from: response.headers)
                let rateLimitError = ProviderAdapterError.rateLimited(
                    retryAfterSeconds: retryAfter,
                    message: "Cloud Code returned HTTP 429 Too Many Requests at \(endpoint.host ?? endpoint.absoluteString)."
                )
                let isDailyPrimary = (endpoint == primaryEndpoint)
                    || (endpoint.host?.lowercased() == "daily-cloudcode-pa.googleapis.com")
                let hasNextEndpoint = index < endpointsToTry.count
                if isDailyPrimary && hasNextEndpoint {
                    lastRateLimitError = rateLimitError
                    logger.warning(
                        category: "antigravity.quota",
                        "Cloud Code endpoint \(endpoint.host ?? endpoint.absoluteString) returned HTTP 429; falling back to sandbox."
                    )
                    continue
                }
                throw rateLimitError
            }

            // Fall back on HTTP 5xx (and network errors handled above).
            if (500...599).contains(response.statusCode) {
                if endpoint == primaryEndpoint {
                    primaryConsecutiveFailures += 1
                    primaryHadTransientFailureInRequest = true
                }
                lastTransientError = .transientNetwork(
                    message: "Cloud Code returned HTTP \(response.statusCode) at \(endpoint.host ?? endpoint.absoluteString)."
                )
                continue
            }

            // Guard JSON endpoints against captive-portal HTML 2xx responses before updating endpoint health.
            if (200...299).contains(response.statusCode) {
                try Self.guardAgainstCaptivePortalHTML(headers: response.headers, body: response.body)
            }

            // Success or definitive 4xx (e.g. 400/404 on non-sandbox): update endpoint preference state.
            let isEndpointSuccess = Self.isSandboxEndpoint(endpoint)
                ? (response.statusCode == 200)
                : (200...299).contains(response.statusCode)
            if isEndpointSuccess {
                if endpoint == primaryEndpoint {
                    primaryConsecutiveFailures = 0
                    preferredFallbackEndpoint = nil
                    preferredFallbackExpiresAt = nil
                } else if primaryHadTransientFailureInRequest,
                          primaryConsecutiveFailures >= 2,
                          preferredFallbackEndpoint != endpoint || preferredFallbackExpiresAt == nil
                {
                    preferredFallbackEndpoint = endpoint
                    preferredFallbackExpiresAt = now.addingTimeInterval(stickyFallbackDuration)
                }
            }

            return CloudCodeResponse(
                statusCode: response.statusCode,
                headers: response.headers,
                body: response.body,
                endpoint: endpoint
            )
        }

        throw lastRateLimitError ?? lastTransientError ?? ProviderAdapterError.transientNetwork(
            message: "All Cloud Code endpoints failed."
        )
    }

    private func orderedEndpoints(from baseEndpoints: [URL], at now: Date) -> [URL] {
        if let preferred = preferredFallbackEndpoint,
           let expiresAt = preferredFallbackExpiresAt
        {
            if now < expiresAt {
                if baseEndpoints.contains(preferred) {
                    return [preferred] + baseEndpoints.filter { $0 != preferred }
                }
                return baseEndpoints
            }
            // Sticky window expired: probe primary again.
            preferredFallbackEndpoint = nil
            preferredFallbackExpiresAt = nil
        }
        return baseEndpoints
    }

    // MARK: - Live State & Credential Helpers

    private static func verifyCredentialsMatchAccount(
        _ creds: AntigravityOAuthCredentials,
        account: AccountProfile
    ) throws {
        let claims = AntigravityJSONHelpers.parseJWTPayloadClaims(from: creds.idToken)

        if let jwtEmail = claims.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !jwtEmail.isEmpty,
           let accountEmail = account.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !accountEmail.isEmpty,
           jwtEmail != accountEmail
        {
            throw ProviderAdapterError.quarantinable(
                reason: .invalidToken,
                message: "Antigravity credential identity mismatch for account '\(account.id.rawValue)' - re-authorization required."
            )
        }

        if let jwtSub = claims.sub?.trimmingCharacters(in: .whitespacesAndNewlines),
           !jwtSub.isEmpty,
           let expectedSub = account.providerAccountID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !expectedSub.isEmpty,
           !expectedSub.contains("@"),
           expectedSub != jwtSub
        {
            throw ProviderAdapterError.quarantinable(
                reason: .invalidToken,
                message: "Antigravity credential identity mismatch for account '\(account.id.rawValue)' - re-authorization required."
            )
        }
    }

    private func loadStoredCredentials(for account: AccountProfile) async throws -> AntigravityOAuthCredentials {
        guard let stored = try await keychainStore.readCredentials(slotID: account.credentialSlotID) else {
            throw ProviderAdapterError.missingCredentials(account.id)
        }
        switch stored {
        case let .antigravity(creds):
            try Self.verifyCredentialsMatchAccount(creds, account: account)
            return creds
        case .claude:
            throw ProviderAdapterError.mismatchedProvider(expected: .antigravity, actual: .claude)
        case .codex:
            throw ProviderAdapterError.mismatchedProvider(expected: .antigravity, actual: .codex)
        case .antigravityOAuthClient:
            throw ProviderAdapterError.missingCredentials(account.id)
        }
    }

    private func syncFresherLiveTokenBackIfApplicable(
        for currentAccount: AccountProfile,
        now: Date
    ) async throws -> AccountProfile {
        guard !hasConflictingLiveDiskEmails() else {
            return currentAccount
        }

        guard let liveEmail = try await readLiveActiveEmailWithFallback(allowKeychainRead: false)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let currentEmail = currentAccount.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !liveEmail.isEmpty,
              liveEmail == currentEmail
        else {
            return currentAccount
        }

        guard let liveToken = try await readFreshestLiveToken(
            allowKeychainRead: false,
            matchingEmail: currentEmail,
            allowUnlabelledFallback: false
        ) else {
            return currentAccount
        }

        try Self.verifyCredentialsMatchAccount(liveToken, account: currentAccount)

        await acquireVaultSlot(currentAccount.credentialSlotID)
        defer { releaseVaultSlot(currentAccount.credentialSlotID) }

        let stored = try? await loadStoredCredentials(for: currentAccount)
        if let stored,
           !stored.refreshToken.isEmpty,
           !liveToken.refreshToken.isEmpty,
           liveToken.refreshToken != stored.refreshToken
        {
            let liveJWTEmail = AntigravityJSONHelpers.parseJWTPayloadClaims(from: liveToken.idToken)
                .email?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard liveJWTEmail == currentEmail else {
                logger.warning(
                    category: "antigravity.oauth",
                    "Refusing to overwrite stored refresh_token for account \(currentAccount.id.rawValue) with a different live refresh_token lacking a matching signed id_token JWT."
                )
                return currentAccount
            }
        }

        let shouldWriteBack: Bool
        if let stored {
            switch (liveToken.expiresAt, stored.expiresAt) {
            case let (liveExp?, storedExp?):
                shouldWriteBack = liveExp > storedExp
            case (_?, nil):
                shouldWriteBack = true
            case (nil, _):
                shouldWriteBack = stored.accessToken.isEmpty && !liveToken.accessToken.isEmpty
            }
        } else {
            shouldWriteBack = true
        }

        guard shouldWriteBack else {
            return currentAccount
        }

        let boundClientKey = currentAccount.oauthClientKey?.rawValue
            ?? stored?.oauthClientKey
            ?? liveToken.oauthClientKey
        let resolvedLiveExp = liveToken.expiresAt ?? stored?.expiresAt
        let unrecordedMerged = AntigravityOAuthCredentials(
            accessToken: liveToken.accessToken,
            refreshToken: liveToken.refreshToken.isEmpty ? (stored?.refreshToken ?? "") : liveToken.refreshToken,
            idToken: liveToken.idToken ?? stored?.idToken,
            tokenType: liveToken.tokenType,
            scope: liveToken.scope ?? stored?.scope,
            expiresAt: resolvedLiveExp,
            oauthClientKey: boundClientKey,
            preSwitchLiveExpiresAt: stored?.preSwitchLiveExpiresAt,
            seenLiveTokens: stored?.seenLiveTokens ?? []
        )
        let merged = Self.recordingLiveDiskToken(
            on: unrecordedMerged,
            liveAccessToken: liveToken.accessToken,
            liveExpiresAt: resolvedLiveExp,
            advanceFloorToTokenExpiry: true
        )

        try await keychainStore.writeCredentials(.antigravity(merged), slotID: currentAccount.credentialSlotID)

        var updated = currentAccount
        updated.tokenExpiresAt = merged.expiresAt
        updated.lastRefreshedAt = now
        updated.updatedAt = now
        return updated
    }

    private func shouldWriteLegacyAgyOAuthToken() -> Bool {
        var isDir: ObjCBool = false
        let parentDir = environment.legacyAgyOAuthTokenURL.deletingLastPathComponent()
        return FileManager.default.fileExists(atPath: parentDir.path, isDirectory: &isDir) && isDir.boolValue
    }

    private func readLiveActiveEmail() throws -> String? {
        guard let data = try fileStore.readDataIfExists(at: environment.googleAccountsURL),
              let object = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
              let active = (object["active"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !active.isEmpty
        else {
            return nil
        }
        return active
    }

    private func readAgyOAuthTokenEmail() -> String? {
        guard let tokenData = try? fileStore.readDataIfExists(at: environment.agyOAuthTokenURL),
              let email = AntigravityJSONHelpers.parseOAuthTokenPayloadWithIdentity(tokenData)?.email?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !email.isEmpty
        else {
            return nil
        }
        return email
    }

    private func hasActiveUnifiedSessionOnDisk() -> Bool {
        environment.hasActiveUnifiedSessionFlag
    }

    private func hasConflictingLiveDiskEmails() -> Bool {
        guard let googleEmail = (try? readLiveActiveEmail())?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !googleEmail.isEmpty,
              let agyEmail = readAgyOAuthTokenEmail()?.lowercased(),
              !agyEmail.isEmpty
        else {
            return false
        }
        return googleEmail != agyEmail
    }

    private func resolveObservedLiveActiveEmail(
        recordedFingerprints: [String: FileFingerprint],
        currentFingerprints: [String: FileFingerprint]
    ) async throws -> String? {
        let googleEmail = try readLiveActiveEmail()
        let agyEmail = readAgyOAuthTokenEmail()

        if let googleEmail, let agyEmail {
            if googleEmail.lowercased() == agyEmail.lowercased() {
                return agyEmail
            }
            if !recordedFingerprints.isEmpty {
                let googlePath = environment.googleAccountsURL.standardizedFileURL.path
                let agyPath = environment.agyOAuthTokenURL.standardizedFileURL.path
                let googleChanged = !Self.singleFingerprintMatches(
                    recorded: recordedFingerprints[googlePath],
                    current: currentFingerprints[googlePath]
                )
                let agyChanged = !Self.singleFingerprintMatches(
                    recorded: recordedFingerprints[agyPath],
                    current: currentFingerprints[agyPath]
                )
                if agyChanged && !googleChanged {
                    return agyEmail
                }
                if googleChanged && !agyChanged {
                    return googleEmail
                }
            }
            return agyEmail
        }

        if let agyEmail {
            return agyEmail
        }
        if let googleEmail {
            return googleEmail
        }
        return try await readLiveActiveEmailWithFallback(allowKeychainRead: false)
    }

    private func readLiveActiveEmailWithFallback(allowKeychainRead: Bool = false) async throws -> String? {
        if let agyEmail = readAgyOAuthTokenEmail() {
            return agyEmail
        }
        if let active = try readLiveActiveEmail() {
            return active
        }
        if let legacyTokenData = try? fileStore.readDataIfExists(at: environment.legacyAgyOAuthTokenURL),
           let email = AntigravityJSONHelpers.parseOAuthTokenPayloadWithIdentity(legacyTokenData)?.email
        {
            return email
        }
        if let standaloneData = try? fileStore.readDataIfExists(at: environment.jetskiStandaloneOAuthTokenURL),
           let email = AntigravityJSONHelpers.parseOAuthTokenPayloadWithIdentity(standaloneData)?.email
        {
            return email
        }
        if allowKeychainRead,
           let keychainData = try? await sharedKeychainBridge.readSecret(
               service: TurnaKeychainConstants.antigravityService,
               account: TurnaKeychainConstants.antigravityAccount
           ),
           let email = AntigravityJSONHelpers.parseOAuthTokenPayloadWithIdentity(keychainData)?.email
        {
            return email
        }
        return nil
    }

    private func readLiveDiskKeychainBackupPayload(
        matchingEmail: String?,
        fallbackAccount: AccountProfile?,
        now: Date
    ) async -> Data? {
        let normalizedTarget = matchingEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let activeDiskEmail = (try? readLiveActiveEmail())?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let candidateURLs = [
            environment.agyOAuthTokenURL,
            environment.legacyAgyOAuthTokenURL,
            environment.jetskiStandaloneOAuthTokenURL,
            environment.oauthCredsURL,
        ]

        var matchedCandidates: [(creds: AntigravityOAuthCredentials, email: String?, clientKey: AntigravityOAuthClientKey?)] = []
        var unlabelledCandidates: [(creds: AntigravityOAuthCredentials, email: String?, clientKey: AntigravityOAuthClientKey?)] = []
        var sawMismatchedDiskEmail = false

        for url in candidateURLs {
            guard let data = try? fileStore.readDataIfExists(at: url),
                  let parsed = AntigravityJSONHelpers.parseOAuthTokenPayloadWithIdentity(data)
            else {
                continue
            }
            if parsed.hasConflictingEmailMetadata {
                sawMismatchedDiskEmail = true
            }
            let parsedEmail = parsed.email?.trimmingCharacters(in: .whitespacesAndNewlines)
            let parsedEmailLower = parsedEmail?.lowercased()
            let clientKey = AntigravityJSONHelpers.parseOAuthClientKey(parsed.credentials.oauthClientKey)

            if let normalizedTarget, !normalizedTarget.isEmpty {
                if parsedEmailLower == normalizedTarget {
                    matchedCandidates.append((parsed.credentials, parsedEmail, clientKey))
                } else if let parsedEmailLower, !parsedEmailLower.isEmpty {
                    sawMismatchedDiskEmail = true
                } else if !parsed.hasConflictingEmailMetadata, parsedEmailLower == nil, activeDiskEmail == normalizedTarget {
                    unlabelledCandidates.append((parsed.credentials, parsedEmail ?? activeDiskEmail, clientKey))
                }
            } else {
                matchedCandidates.append((parsed.credentials, parsedEmail ?? activeDiskEmail, clientKey))
            }
        }

        let diskPool = !matchedCandidates.isEmpty
            ? matchedCandidates
            : (sawMismatchedDiskEmail ? [] : unlabelledCandidates)
        let pool: [(creds: AntigravityOAuthCredentials, email: String?, clientKey: AntigravityOAuthClientKey?)]
        if !diskPool.isEmpty {
            pool = diskPool
        } else if let fallbackAccount,
                  let stored = try? await loadStoredCredentials(for: fallbackAccount)
        {
            let accountEmail = fallbackAccount.email?.trimmingCharacters(in: .whitespacesAndNewlines)
            if normalizedTarget == nil || accountEmail?.lowercased() == normalizedTarget {
                pool = [(stored, accountEmail, fallbackAccount.oauthClientKey)]
            } else {
                pool = []
            }
        } else {
            pool = []
        }
        guard let freshest = pool.max(by: { lhs, rhs in
            Self.isLessFresh(lhs.creds, than: rhs.creds)
        }) else {
            return nil
        }

        return try? Self.encodeUntrimmedAgyKeychainBackupPayload(
            freshest.creds,
            accountClientKey: freshest.clientKey ?? fallbackAccount?.oauthClientKey,
            email: freshest.email ?? fallbackAccount?.email ?? matchingEmail,
            now: now
        )
    }

    private static func isLessFresh(
        _ lhs: AntigravityOAuthCredentials,
        than rhs: AntigravityOAuthCredentials
    ) -> Bool {
        let lTime = lhs.expiresAt?.timeIntervalSince1970 ?? -.infinity
        let rTime = rhs.expiresAt?.timeIntervalSince1970 ?? -.infinity
        if lTime != rTime {
            return lTime < rTime
        }
        let lScore = (!lhs.accessToken.isEmpty ? 1 : 0) + (!lhs.refreshToken.isEmpty ? 2 : 0)
        let rScore = (!rhs.accessToken.isEmpty ? 1 : 0) + (!rhs.refreshToken.isEmpty ? 2 : 0)
        return lScore < rScore
    }

    private func readFreshestLiveToken(
        allowKeychainRead: Bool = false,
        matchingEmail: String? = nil,
        allowUnlabelledFallback: Bool = true
    ) async throws -> AntigravityOAuthCredentials? {
        let normalizedTarget = matchingEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let activeDiskEmail = (try? readLiveActiveEmail())?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let diskURLs = [
            environment.agyOAuthTokenURL,
            environment.legacyAgyOAuthTokenURL,
            environment.jetskiStandaloneOAuthTokenURL,
            environment.oauthCredsURL,
        ]

        var matchedCandidates: [AntigravityOAuthCredentials] = []
        var unlabelledCandidates: [AntigravityOAuthCredentials] = []
        var sawMismatchedDiskEmail = false

        for url in diskURLs {
            guard let data = try? fileStore.readDataIfExists(at: url),
                  let parsed = AntigravityJSONHelpers.parseOAuthTokenPayloadWithIdentity(data)
            else {
                continue
            }
            if parsed.hasConflictingEmailMetadata {
                sawMismatchedDiskEmail = true
            }
            let parsedEmailLower = parsed.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let normalizedTarget, !normalizedTarget.isEmpty {
                if parsedEmailLower == normalizedTarget {
                    matchedCandidates.append(parsed.credentials)
                } else if let parsedEmailLower, !parsedEmailLower.isEmpty {
                    sawMismatchedDiskEmail = true
                } else if allowUnlabelledFallback,
                          !parsed.hasConflictingEmailMetadata,
                          parsedEmailLower == nil,
                          activeDiskEmail == normalizedTarget
                {
                    unlabelledCandidates.append(parsed.credentials)
                }
            } else {
                matchedCandidates.append(parsed.credentials)
            }
        }

        var candidates = !matchedCandidates.isEmpty
            ? matchedCandidates
            : ((allowUnlabelledFallback && !sawMismatchedDiskEmail) ? unlabelledCandidates : [])

        if allowKeychainRead,
           candidates.isEmpty,
           let keychainData = try? await sharedKeychainBridge.readSecret(
               service: TurnaKeychainConstants.antigravityService,
               account: TurnaKeychainConstants.antigravityAccount
           ),
           let parsed = AntigravityJSONHelpers.parseOAuthTokenPayloadWithIdentity(keychainData)
        {
            let parsedEmailLower = parsed.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalizedTarget == nil
                || parsedEmailLower == normalizedTarget
                || (allowUnlabelledFallback
                    && !parsed.hasConflictingEmailMetadata
                    && parsedEmailLower == nil
                    && activeDiskEmail == normalizedTarget
                    && !sawMismatchedDiskEmail)
            {
                candidates.append(parsed.credentials)
            }
        }

        return candidates.max { lhs, rhs in
            Self.isLessFresh(lhs, than: rhs)
        }
    }

    private func readLiveStorageDeviceProfile() throws -> AntigravityDeviceProfile? {
        guard let data = try fileStore.readDataIfExists(at: environment.storageJSONURL),
              let dict = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
        else {
            return nil
        }
        return AntigravityJSONHelpers.parseDeviceProfile(from: dict)
    }

    private func resolveUniqueDeviceProfile(
        existing: AntigravityDeviceProfile?,
        accountID: AccountID,
        forbidden: [AntigravityDeviceProfile]
    ) -> AntigravityDeviceProfile {
        if let existing, !forbidden.contains(existing) {
            return existing
        }
        var salt = 0
        var generated = Self.deterministicDeviceProfile(forSeed: accountID.rawValue, salt: salt)
        while forbidden.contains(generated) && salt < 16 {
            salt += 1
            generated = Self.deterministicDeviceProfile(forSeed: accountID.rawValue, salt: salt)
        }
        return generated
    }

    internal static func deterministicDeviceProfile(
        forSeed seed: String,
        salt: Int = 0
    ) -> AntigravityDeviceProfile {
        let suffix = salt == 0 ? "" : ":\(salt)"
        let machineId = sha256Hex("turna:antigravity:machineId:\(seed)\(suffix)")
        let macMachineId = sha256Hex("turna:antigravity:macMachineId:\(seed)\(suffix)")
        let devDeviceId = deterministicUUIDv4("turna:antigravity:devDeviceId:\(seed)\(suffix)").lowercased()
        let sqmId = "{\(deterministicUUIDv4("turna:antigravity:sqmId:\(seed)\(suffix)").uppercased())}"
        let serviceMachineId = devDeviceId
        return AntigravityDeviceProfile(
            machineId: machineId,
            macMachineId: macMachineId,
            devDeviceId: devDeviceId,
            sqmId: sqmId,
            serviceMachineId: serviceMachineId
        )
    }

    private static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func acquireVaultSlot(_ slotID: String) async {
        guard lockedVaultSlots.contains(slotID) else {
            lockedVaultSlots.insert(slotID)
            return
        }
        await withCheckedContinuation { continuation in
            vaultSlotWaiters[slotID, default: []].append(continuation)
        }
    }

    private func releaseVaultSlot(_ slotID: String) {
        if var queue = vaultSlotWaiters[slotID], !queue.isEmpty {
            let next = queue.removeFirst()
            if queue.isEmpty {
                vaultSlotWaiters.removeValue(forKey: slotID)
            } else {
                vaultSlotWaiters[slotID] = queue
            }
            next.resume()
        } else {
            vaultSlotWaiters.removeValue(forKey: slotID)
            lockedVaultSlots.remove(slotID)
        }
    }

    @discardableResult
    private func stampLiveDiskWatermarkInVault(
        slotID: String,
        fallbackCredentials: AntigravityOAuthCredentials? = nil,
        liveAccessToken: String,
        liveExpiresAt: Date?,
        advanceFloorToTokenExpiry: Bool
    ) async -> AntigravityOAuthCredentials? {
        await acquireVaultSlot(slotID)
        defer { releaseVaultSlot(slotID) }

        let current: AntigravityOAuthCredentials?
        if let raw = try? await keychainStore.readCredentials(slotID: slotID),
           case let .antigravity(stored) = raw
        {
            current = stored
        } else {
            current = fallbackCredentials
        }
        guard let current else { return nil }

        let stamped = Self.recordingLiveDiskToken(
            on: current,
            liveAccessToken: liveAccessToken,
            liveExpiresAt: liveExpiresAt,
            advanceFloorToTokenExpiry: advanceFloorToTokenExpiry
        )
        if stamped != current {
            try? await keychainStore.writeCredentials(.antigravity(stamped), slotID: slotID)
        }
        return stamped
    }

    private func readVerifiedOutgoingLiveToken(
        for account: AccountProfile,
        cachedKeychainData: Data?
    ) async -> AntigravityOAuthCredentials? {
        let accountEmailLower = account.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let activeDiskEmail = (try? readLiveActiveEmail())?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let stored = try? await loadStoredCredentials(for: account)
        let diskURLs = [
            environment.agyOAuthTokenURL,
            environment.legacyAgyOAuthTokenURL,
            environment.jetskiStandaloneOAuthTokenURL,
            environment.oauthCredsURL,
        ]

        var rawPayloads: [Data] = diskURLs.compactMap { try? fileStore.readDataIfExists(at: $0) }
        if let cachedKeychainData {
            rawPayloads.append(cachedKeychainData)
        }

        var matchedLabelled: [AntigravityOAuthCredentials] = []
        var matchedUnlabelled: [AntigravityOAuthCredentials] = []
        var sawMismatchedEmail = false

        for data in rawPayloads {
            guard let parsed = AntigravityJSONHelpers.parseOAuthTokenPayloadWithIdentity(data),
                  !parsed.credentials.accessToken.isEmpty
            else {
                continue
            }
            if parsed.hasConflictingEmailMetadata {
                sawMismatchedEmail = true
                continue
            }
            let parsedEmailLower = parsed.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let parsedEmailLower, !parsedEmailLower.isEmpty {
                guard let accountEmailLower, parsedEmailLower == accountEmailLower else {
                    sawMismatchedEmail = true
                    continue
                }
                guard (try? Self.verifyCredentialsMatchAccount(parsed.credentials, account: account)) != nil else {
                    continue
                }
                if let stored,
                   !stored.refreshToken.isEmpty,
                   !parsed.credentials.refreshToken.isEmpty,
                   parsed.credentials.refreshToken != stored.refreshToken
                {
                    let jwtEmail = AntigravityJSONHelpers.parseJWTPayloadClaims(from: parsed.credentials.idToken)
                        .email?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                    guard jwtEmail == accountEmailLower else {
                        continue
                    }
                }
                matchedLabelled.append(parsed.credentials)
            } else {
                guard (try? Self.verifyCredentialsMatchAccount(parsed.credentials, account: account)) != nil else {
                    continue
                }
                if let stored, !stored.refreshToken.isEmpty {
                    guard !parsed.credentials.refreshToken.isEmpty,
                          parsed.credentials.refreshToken == stored.refreshToken
                    else {
                        continue
                    }
                    matchedUnlabelled.append(parsed.credentials)
                } else if let accountEmailLower,
                          !accountEmailLower.isEmpty,
                          activeDiskEmail == accountEmailLower
                {
                    matchedUnlabelled.append(parsed.credentials)
                }
            }
        }

        let candidates: [AntigravityOAuthCredentials]
        if !matchedLabelled.isEmpty {
            candidates = matchedLabelled + matchedUnlabelled.filter { unlabelled in
                guard let stored, !stored.refreshToken.isEmpty else { return false }
                return unlabelled.refreshToken == stored.refreshToken
            }
        } else if !sawMismatchedEmail {
            candidates = matchedUnlabelled
        } else {
            candidates = matchedUnlabelled.filter { unlabelled in
                guard let stored, !stored.refreshToken.isEmpty else { return false }
                return unlabelled.refreshToken == stored.refreshToken
            }
        }

        return candidates.max { lhs, rhs in
            Self.isLessFresh(lhs, than: rhs)
        }
    }

    private static let maxSeenLiveTokens = 32
    private static let maxUndatedSeenLiveTokens = 4

    private static func liveAccessTokenDigest(for accessToken: String) -> String {
        let trimmed = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return sha256Hex("turna:antigravity:live-access:\(trimmed)")
    }

    private static func recordingLiveDiskToken(
        on credentials: AntigravityOAuthCredentials,
        liveAccessToken: String,
        liveExpiresAt: Date?,
        advanceFloorToTokenExpiry: Bool,
        maxCount: Int = maxSeenLiveTokens
    ) -> AntigravityOAuthCredentials {
        var copy = credentials
        var floor = copy.preSwitchLiveExpiresAt
        if advanceFloorToTokenExpiry, let liveExpiresAt {
            if let existingFloor = floor {
                floor = max(existingFloor, liveExpiresAt)
            } else {
                floor = liveExpiresAt
            }
        }

        let digest = liveAccessTokenDigest(for: liveAccessToken)
        var tokens = copy.seenLiveTokens
        if !digest.isEmpty {
            if let existingIndex = tokens.firstIndex(where: { $0.digest == digest }) {
                let mergedExp = laterDate(tokens[existingIndex].expiresAt, liveExpiresAt)
                tokens.remove(at: existingIndex)
                tokens.append(AntigravitySeenLiveToken(digest: digest, expiresAt: mergedExp))
            } else {
                tokens.append(AntigravitySeenLiveToken(digest: digest, expiresAt: liveExpiresAt))
            }
        }

        let undatedIndices = tokens.indices.filter { tokens[$0].expiresAt == nil }
        let undatedCap = min(maxUndatedSeenLiveTokens, max(1, maxCount / 2))
        if undatedIndices.count > undatedCap {
            let dropCount = undatedIndices.count - undatedCap
            for idx in undatedIndices.prefix(dropCount).reversed() {
                tokens.remove(at: idx)
            }
        }

        while tokens.count > maxCount {
            guard let minExp = tokens.compactMap(\.expiresAt).min() else { break }
            let raisedFloor: Date
            if let existingFloor = floor {
                raisedFloor = max(existingFloor, minExp)
            } else {
                raisedFloor = minExp
            }
            floor = raisedFloor
            let countBefore = tokens.count
            tokens.removeAll { item in
                guard let exp = item.expiresAt else { return false }
                return exp <= raisedFloor
            }
            if tokens.count == countBefore {
                break
            }
        }

        copy.preSwitchLiveExpiresAt = floor
        copy.seenLiveTokens = tokens
        return copy
    }

    private static func laterDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case let (l?, r?):
            return max(l, r)
        case let (l?, nil):
            return l
        case let (nil, r?):
            return r
        case (nil, nil):
            return nil
        }
    }

    private static func earlierDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case let (l?, r?):
            return min(l, r)
        case let (l?, nil):
            return l
        case let (nil, r?):
            return r
        case (nil, nil):
            return nil
        }
    }

    private static func deterministicUUIDv4(_ input: String) -> String {
        let digestBytes = Array(SHA256.hash(data: Data(input.utf8)))
        var bytes = Array(digestBytes.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let uuid = UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
        return uuid.uuidString
    }

    private func buildUpdatedGoogleAccountsPayload(targetEmail: String) throws -> Data {
        var root: [String: Any] = [:]
        var previousActive: String?
        var existingOld: [String] = []

        if let data = try fileStore.readDataIfExists(at: environment.googleAccountsURL), !data.isEmpty {
            guard let parsed = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
                throw ProviderAdapterError.invalidResponse(
                    message: "Existing google_accounts.json is not a JSON object."
                )
            }
            root = parsed
            previousActive = (parsed["active"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let oldArray = parsed["old"] as? [String] {
                existingOld = oldArray
            }
        }

        let targetLower = targetEmail.lowercased()
        var seen: Set<String> = [targetLower]
        var deduplicatedOld: [String] = []

        for entry in existingOld {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            if seen.insert(lower).inserted {
                deduplicatedOld.append(trimmed)
            }
        }

        if let previousActive, !previousActive.isEmpty {
            let prevLower = previousActive.lowercased()
            if seen.insert(prevLower).inserted {
                deduplicatedOld.append(previousActive)
            }
        }

        root["active"] = targetEmail
        root["old"] = deduplicatedOld

        return try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    private func buildUpdatedStorageJSONPayload(deviceProfile: AntigravityDeviceProfile) throws -> Data {
        var root: [String: Any] = [:]

        if let data = try fileStore.readDataIfExists(at: environment.storageJSONURL), !data.isEmpty {
            guard let parsed = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
                throw ProviderAdapterError.invalidResponse(
                    message: "Existing storage.json is not a valid JSON object; refusing to overwrite."
                )
            }
            root = parsed
        }

        // Write BOTH flat telemetry.* keys AND nested telemetry object, plus storage.serviceMachineId = devDeviceId,
        // while preserving every other top-level & nested key intact.
        root["telemetry.machineId"] = deviceProfile.machineId
        root["telemetry.macMachineId"] = deviceProfile.macMachineId
        root["telemetry.devDeviceId"] = deviceProfile.devDeviceId
        root["telemetry.sqmId"] = deviceProfile.sqmId
        root["storage.serviceMachineId"] = deviceProfile.devDeviceId

        var nestedTelemetry = (root["telemetry"] as? [String: Any]) ?? [:]
        nestedTelemetry["machineId"] = deviceProfile.machineId
        nestedTelemetry["macMachineId"] = deviceProfile.macMachineId
        nestedTelemetry["devDeviceId"] = deviceProfile.devDeviceId
        nestedTelemetry["sqmId"] = deviceProfile.sqmId
        root["telemetry"] = nestedTelemetry

        return try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    private func verifyPostSwitchDiskState(
        expectedEmail: String,
        expectedDeviceProfile: AntigravityDeviceProfile
    ) throws {
        guard let activeEmail = try readLiveActiveEmail(),
              activeEmail.lowercased() == expectedEmail.lowercased()
        else {
            throw ProviderAdapterError.invalidResponse(
                message: "Post-switch verification failed: google_accounts.json active email mismatch."
            )
        }

        guard let persistedProfile = try readLiveStorageDeviceProfile(),
              persistedProfile.machineId == expectedDeviceProfile.machineId,
              persistedProfile.macMachineId == expectedDeviceProfile.macMachineId,
              persistedProfile.devDeviceId == expectedDeviceProfile.devDeviceId,
              persistedProfile.sqmId == expectedDeviceProfile.sqmId,
              persistedProfile.serviceMachineId == expectedDeviceProfile.devDeviceId
        else {
            throw ProviderAdapterError.invalidResponse(
                message: "Post-switch verification failed: storage.json device_profile mismatch."
            )
        }

        if environment.agyUnifiedArtifactURLs.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            throw ProviderAdapterError.invalidResponse(
                message: "Post-switch verification failed: stale Antigravity unified session artifact still present on disk."
            )
        }
    }

    private func collectLiveFileFingerprints(
        recordedAccountKey: String?
    ) -> [String: FileFingerprint] {
        let urls = [
            environment.agyOAuthTokenURL,
            environment.legacyAgyOAuthTokenURL,
            environment.googleAccountsURL,
            environment.oauthCredsURL,
            environment.jetskiStandaloneOAuthTokenURL,
            environment.storageJSONURL,
        ] + environment.agyUnifiedArtifactURLs

        var map: [String: FileFingerprint] = [:]
        for url in urls {
            if let fp = FileFingerprintHelper.fingerprint(for: url, recordedAccountKey: recordedAccountKey) {
                map[url.standardizedFileURL.path] = fp
            }
        }
        return map
    }

    private static func singleFingerprintMatches(
        recorded: FileFingerprint?,
        current: FileFingerprint?
    ) -> Bool {
        switch (recorded, current) {
        case (nil, nil):
            return true
        case let (rec?, cur?):
            return cur.sha256Hex == rec.sha256Hex && cur.mtimeNanoseconds == rec.mtimeNanoseconds
        default:
            return false
        }
    }

    private static func fingerprintsMatch(
        recorded: [String: FileFingerprint],
        current: [String: FileFingerprint]
    ) -> Bool {
        guard recorded.count == current.count else { return false }
        for (path, rec) in recorded {
            guard let cur = current[path],
                  cur.sha256Hex == rec.sha256Hex,
                  cur.mtimeNanoseconds == rec.mtimeNanoseconds
            else {
                return false
            }
        }
        return true
    }

    // MARK: - Payload Encoders

    private static func agyAuthMethod(
        for _: AntigravityOAuthCredentials,
        accountClientKey _: AntigravityOAuthClientKey?
    ) -> String {
        // Matches Antigravity-Manager (integration.rs:1944, 2220): agy CLI expects "consumer".
        "consumer"
    }

    private static func buildAgyNestedTokenDictionary(
        _ creds: AntigravityOAuthCredentials,
        accountClientKey: AntigravityOAuthClientKey?,
        email: String?,
        now: Date,
        includeIDToken: Bool
    ) -> [String: Any] {
        var tokenDict: [String: Any] = [
            "access_token": creds.accessToken,
            "token_type": creds.tokenType.isEmpty ? "Bearer" : creds.tokenType,
            "refresh_token": creds.refreshToken,
        ]
        if let expiresAt = creds.expiresAt {
            tokenDict["expiry"] = AntigravityDateParser.formatISO8601(expiresAt)
            tokenDict["expires_in"] = max(0, Int(expiresAt.timeIntervalSince(now).rounded()))
        } else {
            tokenDict["expires_in"] = 0
        }

        var root: [String: Any] = [
            "token": tokenDict,
            "auth_method": agyAuthMethod(for: creds, accountClientKey: accountClientKey),
        ]

        let rawJWTEmail = AntigravityJSONHelpers.parseJWTPayloadClaims(from: creds.idToken)
            .email?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let jwtEmail = (rawJWTEmail?.isEmpty == false) ? rawJWTEmail : nil
        let rawTrimmedEmail = email?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEmail = (rawTrimmedEmail?.isEmpty == false) ? rawTrimmedEmail : nil
        let resolvedEmail = jwtEmail ?? trimmedEmail
        if let resolvedEmail, !resolvedEmail.isEmpty {
            root["id_token_email"] = resolvedEmail
        }

        if includeIDToken, let idToken = creds.idToken, !idToken.isEmpty {
            root["id_token"] = idToken
        }

        return root
    }

    private static let maxAgyKeychainPayloadBytes = 3_700

    private static func encodeUntrimmedAgyKeychainBackupPayload(
        _ creds: AntigravityOAuthCredentials,
        accountClientKey: AntigravityOAuthClientKey? = nil,
        email: String? = nil,
        now: Date = Date()
    ) throws -> Data {
        let dict = buildAgyNestedTokenDictionary(
            creds,
            accountClientKey: accountClientKey,
            email: email,
            now: now,
            includeIDToken: true
        )
        let jsonData = try JSONSerialization.data(
            withJSONObject: dict,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
        let encoded = "go-keyring-base64:" + jsonData.base64EncodedString()
        return Data(encoded.utf8)
    }

    private static func encodeAgyKeychainPayload(
        _ creds: AntigravityOAuthCredentials,
        accountClientKey: AntigravityOAuthClientKey? = nil,
        email: String? = nil,
        now: Date = Date()
    ) throws -> Data {
        func encode(includeIDToken: Bool) throws -> Data {
            let dict = buildAgyNestedTokenDictionary(
                creds,
                accountClientKey: accountClientKey,
                email: email,
                now: now,
                includeIDToken: includeIDToken
            )
            let jsonData = try JSONSerialization.data(
                withJSONObject: dict,
                options: [.sortedKeys, .withoutEscapingSlashes]
            )
            let encoded = "go-keyring-base64:" + jsonData.base64EncodedString()
            return Data(encoded.utf8)
        }

        let fullPayload = try encode(includeIDToken: true)
        if fullPayload.count <= maxAgyKeychainPayloadBytes,
           SharedKeychainBridge.canWriteViaSecurityInteractive(
               fullPayload,
               service: TurnaKeychainConstants.antigravityService,
               account: TurnaKeychainConstants.antigravityAccount,
               allowAllApplications: true
           )
        {
            return fullPayload
        }

        // Keep `gemini/antigravity` safely under `security -i`'s 4KB line budget so writes never
        // spill into in-process `SecItemAdd` (which breaks `apple-tool:` XARA partition matching).
        let reducedPayload = try encode(includeIDToken: false)
        guard reducedPayload.count <= maxAgyKeychainPayloadBytes,
              SharedKeychainBridge.canWriteViaSecurityInteractive(
                  reducedPayload,
                  service: TurnaKeychainConstants.antigravityService,
                  account: TurnaKeychainConstants.antigravityAccount,
                  allowAllApplications: true
              )
        else {
            throw ProviderAdapterError.switchTransactionFailed(
                step: "encode-keychain-payload",
                rolledBack: true,
                message: "Antigravity Keychain payload exceeds /usr/bin/security interactive command limit; refusing in-process write."
            )
        }
        return reducedPayload
    }

    private static func encodeAgyOAuthTokenFilePayload(
        _ creds: AntigravityOAuthCredentials,
        accountClientKey: AntigravityOAuthClientKey? = nil,
        email: String? = nil,
        now: Date = Date()
    ) throws -> Data {
        let dict = buildAgyNestedTokenDictionary(
            creds,
            accountClientKey: accountClientKey,
            email: email,
            now: now,
            includeIDToken: true
        )
        return try JSONSerialization.data(
            withJSONObject: dict,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    private static func encodeJetskiStandalonePayload(
        _ creds: AntigravityOAuthCredentials,
        accountClientKey: AntigravityOAuthClientKey? = nil,
        email: String? = nil,
        now: Date = Date()
    ) throws -> Data {
        let dict = buildAgyNestedTokenDictionary(
            creds,
            accountClientKey: accountClientKey,
            email: email,
            now: now,
            includeIDToken: true
        )
        return try JSONSerialization.data(
            withJSONObject: dict,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    private static func encodeOAuthCredsPayload(_ creds: AntigravityOAuthCredentials) throws -> Data {
        var dict: [String: Any] = [
            "access_token": creds.accessToken,
            "refresh_token": creds.refreshToken,
            "token_type": creds.tokenType.isEmpty ? "Bearer" : creds.tokenType,
        ]
        if let scope = creds.scope?.trimmingCharacters(in: .whitespacesAndNewlines), !scope.isEmpty {
            dict["scope"] = scope
        } else {
            dict["scope"] = AntigravityProtocolConstants.defaultScopes.joined(separator: " ")
        }
        if let idToken = creds.idToken, !idToken.isEmpty {
            dict["id_token"] = idToken
        }
        if let expiresAt = creds.expiresAt {
            dict["expiry_date"] = Int64((expiresAt.timeIntervalSince1970 * 1000.0).rounded())
        }
        return try JSONSerialization.data(
            withJSONObject: dict,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    // MARK: - Cloud Code Parsing Helpers

    internal static func parseCloudCompanionProjectID(from root: [String: Any]) -> String? {
        if let stringProject = root["cloudaicompanionProject"] as? String {
            let trimmed = stringProject.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        if let objectProject = root["cloudaicompanionProject"] as? [String: Any] {
            for key in ["id", "projectId", "project_id", "name"] {
                if let value = objectProject[key] as? String {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        return trimmed
                    }
                }
            }
        }
        return nil
    }

    private static func parseSubscriptionTier(
        from root: [String: Any]
    ) -> (SubscriptionTier, String?, hasIdentifiableTier: Bool) {
        var fallbackRaw: String?

        func resolveTierCandidate(_ candidate: Any?) -> (SubscriptionTier, String?)? {
            if let dict = candidate as? [String: Any] {
                let id = (dict["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = (dict["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let raw = (id?.isEmpty == false ? id : nil) ?? (name?.isEmpty == false ? name : nil)
                if let raw {
                    if fallbackRaw == nil { fallbackRaw = raw }
                    let normalized = AntigravityJSONHelpers.normalizeSubscriptionTier(raw: raw, fallbackName: name)
                    if normalized != .unknown {
                        return (normalized, raw)
                    }
                }
            } else if let str = candidate as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    if fallbackRaw == nil { fallbackRaw = trimmed }
                    let normalized = AntigravityJSONHelpers.normalizeSubscriptionTier(raw: trimmed, fallbackName: nil)
                    if normalized != .unknown {
                        return (normalized, trimmed)
                    }
                }
            }
            return nil
        }

        let hasUnsupportedClient = hasUnsupportedClientIneligibleTier(in: root)
        let hasParsedProject = parseCloudCompanionProjectID(from: root) != nil

        var genericUltraMatch: (SubscriptionTier, String?)?
        var primaryCandidates: [Any?] = [root["paidTier"], root["g1Tier"], root["g1_tier"]]
        if let currentTier = root["currentTier"],
           !(hasUnsupportedClient && !hasParsedProject && isStandardTierFallback(currentTier))
        {
            primaryCandidates.append(currentTier)
        }

        for candidate in primaryCandidates {
            if let matched = resolveTierCandidate(candidate) {
                if matched.0 == .ultra {
                    if genericUltraMatch == nil {
                        genericUltraMatch = matched
                    }
                    continue
                }
                if let generic = genericUltraMatch {
                    if matched.0 == .ultra5x || matched.0 == .ultra20x {
                        return (matched.0, matched.1, true)
                    }
                    return (generic.0, generic.1, true)
                }
                return (matched.0, matched.1, true)
            }
        }
        if let generic = genericUltraMatch {
            return (generic.0, generic.1, true)
        }

        if let allowedTiers = root["allowedTiers"] as? [[String: Any]] {
            // Only adopt entries explicitly marked isDefault / is_default, or id == "free-tier".
            // NEVER fall back unconditionally to the first allowedTier (which often lists upgrade targets
            // like standard-tier or g1-pro-tier for free/restricted accounts).
            for entry in allowedTiers {
                let isDefault = (entry["isDefault"] as? Bool) ?? (entry["is_default"] as? Bool) ?? false
                guard isDefault else { continue }
                if hasUnsupportedClient && isStandardTierFallback(entry) {
                    continue
                }
                if let matched = resolveTierCandidate(entry) {
                    return (matched.0, matched.1, true)
                }
            }
            for entry in allowedTiers {
                let entryID = (entry["id"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if entryID == "free-tier" {
                    if let matched = resolveTierCandidate(entry) {
                        return (matched.0, matched.1, true)
                    }
                    let rawID = (entry["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    return (.free, rawID ?? fallbackRaw, true)
                }
            }
        }

        // Default fallback for loadCodeAssist when no paid/current/allowed tier matches is .free,
        // flagged as unidentifiable so error/fallback paths never clobber a known stored account tier.
        return (.free, fallbackRaw, false)
    }

    /// 5-tier HTTP 403 classification (strict precedence):
    /// 1. `location_unsupported` -> non-quarantining `.unsupportedOperation`
    /// 2. TOS / ban / suspension -> `.quarantinable(.accountSuspended)`
    /// 3. Validation challenge -> `.quarantinable(.validationBlocked)` (with https validation/appeal URL when present)
    /// 4/5. Generic 403 -> `CloudCodeAuthSignal.forbidden` (degrades gracefully on summary; fails elsewhere)
    private static func classifyForbiddenResponse(body: Data) throws -> Never {
        let rawBodyText = String(decoding: body, as: UTF8.self)
        let lowerBody = rawBodyText.lowercased()

        // Tier 1: Geo/location restriction (non-quarantining).
        if isLocationUnsupportedText(lowerBody) {
            throw ProviderAdapterError.unsupportedOperation(
                "Antigravity Cloud Code rejected request due to unsupported user location (HTTP 403)."
            )
        }

        var extractedActionURL: String?
        let parsedJSONRoot = try? JSONSerialization.jsonObject(with: body, options: []) as? [String: Any]

        if let root = parsedJSONRoot {
            extractedActionURL = extractHTTPSValidationOrAppealURL(from: root)

            if let ineligible = root["ineligibleTiers"] as? [[String: Any]] {
                for tierEntry in ineligible {
                    let reasonCode = (tierEntry["reasonCode"] as? String ?? "").lowercased()
                    let reasonMessage = (tierEntry["reasonMessage"] as? String ?? "").lowercased()
                    if isLocationUnsupportedText(reasonCode) || isLocationUnsupportedText(reasonMessage) {
                        throw ProviderAdapterError.unsupportedOperation(
                            "Antigravity Cloud Code reported unsupported user location."
                        )
                    }
                }
            }

            // Tier 2: TOS / ban / suspension.
            if isAccountSuspendedText(lowerBody) {
                throw ProviderAdapterError.quarantinable(
                    reason: .accountSuspended,
                    message: "Antigravity Cloud Code rejected account due to suspension/TOS violation (HTTP 403)."
                )
            }
            if let ineligible = root["ineligibleTiers"] as? [[String: Any]] {
                for tierEntry in ineligible {
                    let reasonCode = (tierEntry["reasonCode"] as? String ?? "").lowercased()
                    let reasonMessage = (tierEntry["reasonMessage"] as? String ?? "").lowercased()
                    if isAccountSuspendedText(reasonCode)
                        || isAccountSuspendedText(reasonMessage)
                        || reasonCode.contains("suspend")
                        || reasonCode.contains("ban")
                        || reasonCode.contains("abuse")
                    {
                        throw ProviderAdapterError.quarantinable(
                            reason: .accountSuspended,
                            message: "Antigravity account is suspended or banned (HTTP 403)."
                        )
                    }
                }
            }

            // Tier 3: Validation challenge.
            try checkStructuredValidationSignals(in: root)

            if hasUnsupportedClientIneligibleTier(in: root) {
                throw ProviderAdapterError.quarantinable(
                    reason: .oauthClientMismatch,
                    message: "Antigravity sign-in channel does not support consumer quota checks (HTTP 403); re-authorize via Sign in with Browser."
                )
            }
        } else {
            // Tier 2 on non-JSON body.
            if isAccountSuspendedText(lowerBody) {
                throw ProviderAdapterError.quarantinable(
                    reason: .accountSuspended,
                    message: "Antigravity Cloud Code rejected account due to suspension/TOS violation (HTTP 403)."
                )
            }
            extractedActionURL = extractHTTPSValidationOrAppealURLFromRawText(rawBodyText)
        }

        // Tier 3 on raw body text.
        if isValidationChallengeText(lowerBody) || extractedActionURL != nil {
            throw ProviderAdapterError.quarantinable(
                reason: .validationBlocked,
                message: validationBlockedMessage(
                    base: "Antigravity account requires interactive verification (HTTP 403).",
                    actionURL: extractedActionURL
                )
            )
        }

        // Tier 4/5: Generic HTTP 403 Forbidden.
        throw CloudCodeAuthSignal.forbidden(
            message: formatGenericForbiddenMessage(from: parsedJSONRoot)
        )
    }

    internal static let captivePortalHTMLMessage =
        "Received HTML instead of JSON from Antigravity endpoint (possible captive portal)."

    internal static func isHTMLResponse(headers: [String: String], body: Data) -> Bool {
        for (key, value) in headers where key.lowercased() == "content-type" {
            if value.lowercased().contains("text/html") {
                return true
            }
        }
        guard !body.isEmpty else { return false }
        let prefixSlice = body.prefix(4096)
        var leading = String(decoding: prefixSlice, as: UTF8.self)
        if leading.hasPrefix("\u{FEFF}") {
            leading.removeFirst()
        }
        let trimmedLower = leading.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmedLower.hasPrefix("<!doctype html") || trimmedLower.hasPrefix("<html")
    }

    internal static func guardAgainstCaptivePortalHTML(headers: [String: String], body: Data) throws {
        if isHTMLResponse(headers: headers, body: body) {
            throw ProviderAdapterError.transientNetwork(message: captivePortalHTMLMessage)
        }
    }

    private static func formatGenericForbiddenMessage(from root: [String: Any]?) -> String {
        let fallback = "Cloud Code returned HTTP 403 Forbidden."
        guard let root,
              let errorDict = root["error"] as? [String: Any]
        else {
            return fallback
        }

        let status: String? = (errorDict["status"] as? String).flatMap { raw in
            let cleaned = LogRedactor.redact(raw)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : cleaned
        }

        var reason: String?
        if let details = errorDict["details"] as? [[String: Any]] {
            for entry in details {
                if let rawReason = entry["reason"] as? String {
                    let cleaned = LogRedactor.redact(rawReason)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty {
                        reason = cleaned
                        break
                    }
                }
            }
        }

        let redactedMessage: String? = (errorDict["message"] as? String).flatMap { raw in
            let redacted = LogRedactor.redact(raw)
            let collapsed = redacted
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            guard !collapsed.isEmpty else { return nil }
            if collapsed.count <= 140 {
                return collapsed
            }
            let prefix = String(collapsed.prefix(137)).trimmingCharacters(in: .whitespaces)
            return "\(prefix)..."
        }

        var codeParts: [String] = []
        if let status {
            codeParts.append(status)
        }
        if let reason, status?.caseInsensitiveCompare(reason) != .orderedSame {
            codeParts.append(reason)
        }
        let codeHeader = codeParts.isEmpty ? nil : codeParts.joined(separator: "/")

        let detailText: String?
        switch (codeHeader, redactedMessage) {
        case let (code?, msg?):
            detailText = "\(code): \(msg)"
        case let (code?, nil):
            detailText = code
        case let (nil, msg?):
            detailText = msg
        case (nil, nil):
            detailText = nil
        }

        guard let detailText else {
            return fallback
        }
        return "Cloud Code returned HTTP 403 Forbidden (\(detailText))."
    }

    private static func isLocationUnsupportedText(_ lower: String) -> Bool {
        lower.contains("location_unsupported")
            || lower.contains("unsupported_location")
            || lower.contains("user location is not supported")
            || lower.contains("location is not supported")
            || lower.contains("location not supported")
            || lower.contains("location not allowed")
    }

    private static func isAccountSuspendedText(_ lower: String) -> Bool {
        lower.contains("tos_violation")
            || lower.contains("terms_of_service_violation")
            || lower.contains("policy_violation")
            || lower.contains("abuse_detected")
            || lower.contains("account_banned")
            || lower.contains("account_suspended")
            || lower.contains("user_disabled")
            || lower.contains("account_disabled")
            || lower.contains("service has been disabled")
    }

    private static func isStandardTierFallback(_ candidate: Any?) -> Bool {
        let rawID: String?
        if let dict = candidate as? [String: Any] {
            rawID = (dict["id"] as? String) ?? (dict["name"] as? String)
        } else if let str = candidate as? String {
            rawID = str
        } else {
            rawID = nil
        }
        guard let lower = rawID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !lower.isEmpty
        else {
            return false
        }
        let isFreeTier = lower.contains("free-tier") || lower == "free"
        return !isFreeTier
            && (lower.contains("standard-tier")
                || lower.contains("standard_tier")
                || lower == "standard")
    }

    private static func isUnsupportedClientReasonCode(_ lower: String) -> Bool {
        lower == "google_tos_not_supported_by_client" || lower == "unsupported_client"
    }

    private static func hasUnsupportedClientIneligibleTier(in root: [String: Any]) -> Bool {
        guard let ineligible = root["ineligibleTiers"] as? [[String: Any]] else {
            return false
        }
        return ineligible.contains { tierEntry in
            let rawCode = (tierEntry["reasonCode"] as? String)
                ?? (tierEntry["reason_code"] as? String)
                ?? ""
            let reasonCode = rawCode
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return isUnsupportedClientReasonCode(reasonCode)
        }
    }

    private static func isValidationChallengeText(_ lower: String) -> Bool {
        lower.contains("validation_required")
            || lower.contains("validation_blocked")
            || lower.contains("verify your account")
            || lower.contains("further action is required")
    }

    private static let validationActionURLKeys: [String] = [
        "validationUrl",
        "validation_url",
        "appealUrl",
        "appeal_url",
    ]

    private static func validatedHTTPSURLString(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty
        else {
            return nil
        }
        return trimmed
    }

    private static func extractHTTPSValidationOrAppealURL(from object: Any, depth: Int = 0) -> String? {
        guard depth <= 8 else { return nil }
        if let dict = object as? [String: Any] {
            for key in validationActionURLKeys {
                if let valid = validatedHTTPSURLString(dict[key] as? String) {
                    return valid
                }
            }
            for key in dict.keys.sorted() {
                if let value = dict[key],
                   let nested = extractHTTPSValidationOrAppealURL(from: value, depth: depth + 1)
                {
                    return nested
                }
            }
        } else if let array = object as? [Any] {
            for item in array {
                if let nested = extractHTTPSValidationOrAppealURL(from: item, depth: depth + 1) {
                    return nested
                }
            }
        }
        return nil
    }

    private static func extractHTTPSValidationOrAppealURLFromRawText(_ rawText: String) -> String? {
        let lower = rawText.lowercased()
        let hasTargetKey = validationActionURLKeys.contains { lower.contains($0.lowercased()) }
        guard hasTargetKey else { return nil }

        var searchStart = rawText.startIndex
        while let httpsRange = rawText.range(of: "https://", options: [.caseInsensitive], range: searchStart..<rawText.endIndex) {
            var end = httpsRange.upperBound
            while end < rawText.endIndex {
                let ch = rawText[end]
                if ch.isWhitespace || ch == "\"" || ch == "'" || ch == ")" || ch == "]" || ch == "}" || ch == "," || ch == "<" || ch == ">" {
                    break
                }
                end = rawText.index(after: end)
            }
            let candidate = String(rawText[httpsRange.lowerBound..<end])
            if let valid = validatedHTTPSURLString(candidate) {
                return valid
            }
            searchStart = end
        }
        return nil
    }

    private static func validationBlockedMessage(base: String, actionURL: String?) -> String {
        guard let actionURL, !actionURL.isEmpty else {
            return base
        }
        return "\(base) \(actionURL)"
    }

    private static func hasUsableCodeAssistAccess(in root: [String: Any], parsedProjectID: String?) -> Bool {
        if let parsedProjectID,
           !parsedProjectID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return true
        }

        func hasNonEmptyTierValue(_ candidate: Any?) -> Bool {
            if let str = candidate as? String {
                return !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if let dict = candidate as? [String: Any] {
                if let id = dict["id"] as? String,
                   !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    return true
                }
                if let name = dict["name"] as? String,
                   !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    return true
                }
            }
            return false
        }

        let hasUnsupportedClient = hasUnsupportedClientIneligibleTier(in: root)
        if hasNonEmptyTierValue(root["paidTier"])
            || hasNonEmptyTierValue(root["g1Tier"])
            || hasNonEmptyTierValue(root["g1_tier"])
        {
            return true
        }
        if hasNonEmptyTierValue(root["currentTier"]),
           !(hasUnsupportedClient && isStandardTierFallback(root["currentTier"]))
        {
            return true
        }

        if let allowedTiers = root["allowedTiers"] as? [[String: Any]] {
            for entry in allowedTiers {
                if let id = (entry["id"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased(),
                   id.contains("free-tier") || id == "free"
                {
                    return true
                }
                if !hasUnsupportedClient,
                   (entry["isDefault"] as? Bool) == true || (entry["is_default"] as? Bool) == true
                {
                    return true
                }
            }
        }

        return false
    }

    private static func checkStructuredValidationSignals(
        in root: [String: Any],
        ignoreNestedSignals: Bool = false
    ) throws {
        let directTopLevelURL = validationActionURLKeys.compactMap { key -> String? in
            guard let str = root[key] as? String else { return nil }
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }.first
        let rootActionURL: String? = ignoreNestedSignals
            ? validatedHTTPSURLString(directTopLevelURL)
            : extractHTTPSValidationOrAppealURL(from: root)

        if let blocked = root["validationBlocked"] as? Bool, blocked {
            throw ProviderAdapterError.quarantinable(
                reason: .validationBlocked,
                message: validationBlockedMessage(
                    base: "Antigravity account requires interactive validation (validation_blocked).",
                    actionURL: rootActionURL ?? extractHTTPSValidationOrAppealURL(from: root)
                )
            )
        }
        if let blocked = root["validation_blocked"] as? Bool, blocked {
            throw ProviderAdapterError.quarantinable(
                reason: .validationBlocked,
                message: validationBlockedMessage(
                    base: "Antigravity account requires interactive validation (validation_blocked).",
                    actionURL: rootActionURL ?? extractHTTPSValidationOrAppealURL(from: root)
                )
            )
        }
        if let rawDirectURL = directTopLevelURL {
            throw ProviderAdapterError.quarantinable(
                reason: .validationBlocked,
                message: validationBlockedMessage(
                    base: "Antigravity account requires interactive verification.",
                    actionURL: validatedHTTPSURLString(rawDirectURL) ?? rootActionURL
                )
            )
        }

        guard !ignoreNestedSignals else {
            return
        }

        if let ineligible = root["ineligibleTiers"] as? [[String: Any]] {
            for tierEntry in ineligible {
                let reasonCode = (tierEntry["reasonCode"] as? String ?? "").lowercased()
                let reasonMessage = (tierEntry["reasonMessage"] as? String ?? "").lowercased()
                let rawTierActionURL = validationActionURLKeys.compactMap({ key -> String? in
                    guard let str = tierEntry[key] as? String else { return nil }
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? nil : trimmed
                }).first
                let tierActionURL = validatedHTTPSURLString(rawTierActionURL)
                    ?? extractHTTPSValidationOrAppealURL(from: tierEntry)
                    ?? rootActionURL

                if rawTierActionURL != nil
                    || reasonCode.contains("validation")
                    || reasonCode.contains("verify")
                    || isValidationChallengeText(reasonMessage)
                {
                    throw ProviderAdapterError.quarantinable(
                        reason: .validationBlocked,
                        message: validationBlockedMessage(
                            base: "Antigravity account ineligible due to validation requirement.",
                            actionURL: tierActionURL
                        )
                    )
                }
            }
        }
        if let rootActionURL {
            throw ProviderAdapterError.quarantinable(
                reason: .validationBlocked,
                message: validationBlockedMessage(
                    base: "Antigravity account requires interactive verification.",
                    actionURL: rootActionURL
                )
            )
        }
    }

    private static func checkValidationOrSuspensionSignals(
        in root: [String: Any],
        rawBody: Data,
        deferNestedValidationSignals: Bool = false
    ) throws {
        let rawText = String(decoding: rawBody, as: UTF8.self)
        let lowerBody = rawText.lowercased()

        if let ineligible = root["ineligibleTiers"] as? [[String: Any]] {
            for tierEntry in ineligible {
                let reasonCode = (tierEntry["reasonCode"] as? String ?? "").lowercased()
                let reasonMessage = (tierEntry["reasonMessage"] as? String ?? "").lowercased()
                if isLocationUnsupportedText(reasonCode) || isLocationUnsupportedText(reasonMessage) {
                    throw ProviderAdapterError.unsupportedOperation(
                        "Antigravity account is ineligible due to unsupported user location."
                    )
                }
                if reasonCode.contains("suspend")
                    || reasonCode.contains("ban")
                    || reasonCode.contains("abuse")
                    || isAccountSuspendedText(reasonCode)
                    || isAccountSuspendedText(reasonMessage)
                {
                    throw ProviderAdapterError.quarantinable(
                        reason: .accountSuspended,
                        message: "Antigravity account is suspended."
                    )
                }
            }
        }

        try checkStructuredValidationSignals(
            in: root,
            ignoreNestedSignals: deferNestedValidationSignals
        )
        let actionURL: String? = deferNestedValidationSignals
            ? nil
            : (extractHTTPSValidationOrAppealURL(from: root)
                ?? extractHTTPSValidationOrAppealURLFromRawText(rawText))
        try checkRawBodyValidationOrSuspension(
            lowerBody,
            actionURL: actionURL,
            ignoreValidationSignals: deferNestedValidationSignals
        )
        if !deferNestedValidationSignals && hasUnsupportedClientIneligibleTier(in: root) {
            throw ProviderAdapterError.quarantinable(
                reason: .oauthClientMismatch,
                message: "Antigravity sign-in channel does not support consumer quota checks (GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT); re-authorize via Sign in with Browser."
            )
        }
    }

    private static func checkRawBodyValidationOrSuspension(
        _ lower: String,
        actionURL: String? = nil,
        ignoreValidationSignals: Bool = false
    ) throws {
        if isLocationUnsupportedText(lower) {
            throw ProviderAdapterError.unsupportedOperation(
                "Antigravity Cloud Code reported unsupported user location."
            )
        }
        if isAccountSuspendedText(lower) {
            throw ProviderAdapterError.quarantinable(
                reason: .accountSuspended,
                message: "Antigravity Cloud Code reported account suspension/ban."
            )
        }
        if !ignoreValidationSignals,
           lower.contains("validation_blocked") || lower.contains("validation_required")
        {
            throw ProviderAdapterError.quarantinable(
                reason: .validationBlocked,
                message: validationBlockedMessage(
                    base: "Antigravity Cloud Code reported validation_blocked.",
                    actionURL: actionURL
                )
            )
        }
    }

    private static func parseQuotaSummary(from root: [String: Any]) -> RawQuotaSummary? {
        // Unwrap optional outer `response` and/or `summary` envelopes while preserving top-level bankedResets.
        var payload = root
        var totalBankedResets = 0
        var hasBankedResetsField = false
        var earliestResetCreditExpiry: Date?

        func recordBankedResets(from dict: [String: Any]) {
            if let banked = parseBankedResets(dict["bankedResets"] ?? dict["banked_resets"]) {
                hasBankedResetsField = true
                totalBankedResets += banked.count
                if let exp = banked.expiresAt {
                    earliestResetCreditExpiry = earliestDate(earliestResetCreditExpiry, exp)
                }
            }
        }

        recordBankedResets(from: root)
        if let responseObj = payload["response"] as? [String: Any] {
            payload = responseObj
            recordBankedResets(from: payload)
        }
        if let summaryObj = payload["summary"] as? [String: Any] {
            payload = summaryObj
            recordBankedResets(from: payload)
        }

        var rawEntries: [(groupName: String?, groupID: String?, dict: [String: Any])] = []

        let groupArrays: [[[String: Any]]] = [
            payload["groups"] as? [[String: Any]] ?? [],
            payload["quotaGroups"] as? [[String: Any]] ?? [],
            payload["quota_groups"] as? [[String: Any]] ?? [],
        ]
        for groups in groupArrays {
            for group in groups {
                if isDisabledFlagSet(in: group) {
                    continue
                }
                recordBankedResets(from: group)
                let groupName = AntigravityJSONHelpers.firstNonEmptyString(
                    group,
                    keys: ["displayName", "display_name", "name"]
                )
                let groupID = AntigravityJSONHelpers.firstNonEmptyString(
                    group,
                    keys: ["groupId", "group_id", "id"]
                )
                let groupBuckets = (group["buckets"] as? [[String: Any]])
                    ?? (group["quotaBuckets"] as? [[String: Any]])
                    ?? (group["quota_buckets"] as? [[String: Any]])
                    ?? []
                for bucket in groupBuckets {
                    rawEntries.append((groupName, groupID, bucket))
                }
            }
        }

        let topLevelBucketArrays: [[[String: Any]]] = [
            payload["buckets"] as? [[String: Any]] ?? [],
            payload["quotaBuckets"] as? [[String: Any]] ?? [],
            payload["quota_buckets"] as? [[String: Any]] ?? [],
        ]
        for topLevelBuckets in topLevelBucketArrays {
            for bucket in topLevelBuckets {
                rawEntries.append((nil, nil, bucket))
            }
        }

        var parsedBuckets: [ParsedSummaryBucket] = []

        for (index, entry) in rawEntries.enumerated() {
            let dict = entry.dict
            if isDisabledFlagSet(in: dict) {
                continue
            }
            recordBankedResets(from: dict)

            let quotaInfo = dict["quotaInfo"] as? [String: Any]
            let remainingDict = (dict["remaining"] as? [String: Any])
                ?? (quotaInfo?["remaining"] as? [String: Any])

            let rawResetValue = dict["resetTime"]
                ?? dict["reset_time"]
                ?? dict["resetsAt"]
                ?? dict["resets_at"]
                ?? quotaInfo?["resetTime"]
                ?? quotaInfo?["reset_time"]
                ?? remainingDict?["resetTime"]
                ?? remainingDict?["reset_time"]
            let resetAt = AntigravityDateParser.parse(rawResetValue)
            let hasResetTime = (resetAt != nil) || isNonEmptyStringValue(rawResetValue)

            let rawWindowValue = dict["window"]
                ?? dict["windowSeconds"]
                ?? dict["window_seconds"]
                ?? dict["duration"]
                ?? dict["quotaWindow"]
                ?? dict["quota_window"]
                ?? quotaInfo?["window"]
                ?? quotaInfo?["windowSeconds"]
            let windowSeconds = parseWindowSeconds(rawWindowValue)
            let rawWindowHint = (rawWindowValue as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasWindow = (windowSeconds != nil) || isNonEmptyStringValue(rawWindowValue)

            let explicitBucketID = AntigravityJSONHelpers.firstNonEmptyString(
                dict,
                keys: ["bucketId", "bucket_id", "id"]
            )

            let remainingFraction: Double
            if let directRemaining = extractDouble(
                dict["remainingFraction"]
                    ?? dict["remaining_fraction"]
                    ?? remainingDict?["remainingFraction"]
                    ?? remainingDict?["remaining_fraction"]
                    ?? remainingDict?["fraction"]
                    ?? quotaInfo?["remainingFraction"]
                    ?? quotaInfo?["remaining_fraction"]
            ) {
                remainingFraction = directRemaining
            } else if let usedPercent = extractDouble(dict["usedPercent"] ?? dict["used_percent"]) {
                remainingFraction = 1.0 - (usedPercent / 100.0)
            } else if let utilization = extractDouble(dict["utilization"]) {
                remainingFraction = 1.0 - utilization
            } else if hasResetTime || (explicitBucketID != nil && hasWindow) {
                // Proto3 omits 0.0 default fields when a bucket is depleted.
                remainingFraction = 0.0
            } else {
                continue
            }

            let clampedRemaining = min(max(remainingFraction, 0.0), 1.0)
            let rawBucketDisplayName = AntigravityJSONHelpers.firstNonEmptyString(
                dict,
                keys: ["displayName", "display_name", "name"]
            )
            let bucketID = explicitBucketID ?? entry.groupID ?? rawBucketDisplayName ?? "summary-bucket-\(index)"
            let resolvedDisplayName = Self.cleanSummaryBucketDisplayName(
                rawDisplayName: rawBucketDisplayName,
                groupName: entry.groupName,
                bucketID: bucketID,
                windowSeconds: windowSeconds
            )

            let window = QuotaWindow(
                utilization: 1.0 - clampedRemaining,
                resetsAt: resetAt,
                windowSeconds: windowSeconds
            )
            let modelBucket = ModelQuotaBucket(
                bucketID: bucketID,
                displayName: resolvedDisplayName,
                window: window,
                isDepleted: clampedRemaining <= 0.005
            )
            parsedBuckets.append(
                ParsedSummaryBucket(
                    bucket: modelBucket,
                    groupID: entry.groupID,
                    groupName: entry.groupName,
                    rawWindowHint: rawWindowHint
                )
            )
        }

        let resetCredits: ResetCreditsInfo? = hasBankedResetsField
            ? ResetCreditsInfo(
                availableCount: totalBankedResets,
                expiresAt: earliestResetCreditExpiry
            )
            : nil

        if !parsedBuckets.isEmpty {
            return RawQuotaSummary(
                rawBuckets: parsedBuckets,
                fallbackFlatPrimaryWindow: nil,
                resetCredits: resetCredits
            )
        }

        // Legacy flat summary fields fallback.
        let flatRemainingDict = payload["remaining"] as? [String: Any]
        let flatWindowSeconds = parseWindowSeconds(
            payload["window"] ?? payload["windowSeconds"] ?? payload["window_seconds"]
        )
        let flatResetAt = AntigravityDateParser.parse(
            payload["resetTime"]
                ?? payload["reset_time"]
                ?? payload["resetsAt"]
                ?? payload["resets_at"]
                ?? flatRemainingDict?["resetTime"]
                ?? flatRemainingDict?["reset_time"]
        )
        if let remainingFraction = extractDouble(
            payload["remainingFraction"]
                ?? payload["remaining_fraction"]
                ?? flatRemainingDict?["remainingFraction"]
                ?? flatRemainingDict?["remaining_fraction"]
        ) {
            let clamped = min(max(remainingFraction, 0.0), 1.0)
            return RawQuotaSummary(
                rawBuckets: [],
                fallbackFlatPrimaryWindow: QuotaWindow(
                    utilization: 1.0 - clamped,
                    resetsAt: flatResetAt,
                    windowSeconds: flatWindowSeconds
                ),
                resetCredits: resetCredits
            )
        }

        if let usedPercent = extractDouble(payload["usedPercent"] ?? payload["used_percent"]) {
            return RawQuotaSummary(
                rawBuckets: [],
                fallbackFlatPrimaryWindow: QuotaWindow(
                    utilization: usedPercent / 100.0,
                    resetsAt: flatResetAt,
                    windowSeconds: flatWindowSeconds
                ),
                resetCredits: resetCredits
            )
        }

        if resetCredits != nil {
            return RawQuotaSummary(
                rawBuckets: [],
                fallbackFlatPrimaryWindow: nil,
                resetCredits: resetCredits
            )
        }

        return nil
    }

    private enum SummaryWindowCadence: Sendable, Equatable {
        case fiveHour
        case shortOther
        case weekly
        case unknown
    }

    private static func classifySummaryCadence(_ entry: ParsedSummaryBucket) -> SummaryWindowCadence {
        if let secs = entry.bucket.window.windowSeconds {
            if secs >= 3 * 86_400 {
                return .weekly
            }
            if secs <= 6 * 3600 {
                return .fiveHour
            }
            return .shortOther
        }

        let hint = [entry.rawWindowHint, entry.bucket.bucketID, entry.bucket.displayName]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")

        if hint.contains("7d")
            || hint.contains("7_day")
            || hint.contains("seven_day")
            || hint.contains("weekly")
            || hint.contains("1w")
        {
            return .weekly
        }
        if hint.contains("5h")
            || hint.contains("5_hour")
            || hint.contains("five_hour")
            || hint.contains("5hr")
        {
            return .fiveHour
        }
        if hint.contains("24h") || hint.contains("1d") || hint.contains("daily") {
            return .shortOther
        }
        return .unknown
    }

    private static func windowWithInferredCadence(
        _ window: QuotaWindow,
        cadence: SummaryWindowCadence
    ) -> QuotaWindow {
        if let secs = window.windowSeconds, secs > 0 {
            return window
        }
        let inferredSeconds: Int?
        switch cadence {
        case .fiveHour:
            inferredSeconds = 18_000
        case .shortOther:
            inferredSeconds = 86_400
        case .weekly:
            inferredSeconds = 604_800
        case .unknown:
            inferredSeconds = nil
        }
        guard let inferredSeconds else {
            return window
        }
        return QuotaWindow(
            utilization: window.utilization,
            resetsAt: window.resetsAt,
            windowSeconds: inferredSeconds
        )
    }

    private static func classifySummaryPoolKind(_ entry: ParsedSummaryBucket) -> QuotaPoolKind {
        let is3P = isThirdPartyModelIdentifier(entry.bucket.bucketID)
            || isThirdPartyModelIdentifier(entry.bucket.displayName)
            || (entry.groupID.map(isThirdPartyModelIdentifier) ?? false)
            || (entry.groupName.map(isThirdPartyModelIdentifier) ?? false)
        return is3P ? .thirdParty : .gemini
    }

    private static func classifyModelBucketPoolKind(_ bucket: ModelQuotaBucket) -> QuotaPoolKind {
        let is3P = isThirdPartyModelIdentifier(bucket.bucketID)
            || isThirdPartyModelIdentifier(bucket.displayName)
        return is3P ? .thirdParty : .gemini
    }

    private static func selectSummaryWindows(
        from entries: [NormalizedSummaryBucket]
    ) -> (primary: QuotaWindow?, secondary: QuotaWindow?) {
        var fiveHourBuckets: [ModelQuotaBucket] = []
        var shortOtherBuckets: [ModelQuotaBucket] = []
        var weeklyBuckets: [ModelQuotaBucket] = []
        var unknownCadenceBuckets: [ModelQuotaBucket] = []

        for entry in entries {
            switch entry.cadence {
            case .fiveHour:
                fiveHourBuckets.append(entry.bucket)
            case .shortOther:
                shortOtherBuckets.append(entry.bucket)
            case .weekly:
                weeklyBuckets.append(entry.bucket)
            case .unknown:
                unknownCadenceBuckets.append(entry.bucket)
            }
        }

        // Explicit window cadence selection (5h primary, 7d secondary — NEVER `secs > primarySecs`).
        let primaryWindow: QuotaWindow?
        let primaryCameFromWeekly: Bool
        if let tight5h = tightestBucket(in: fiveHourBuckets) {
            primaryWindow = tight5h.window
            primaryCameFromWeekly = false
        } else if let tightShort = tightestBucket(in: shortOtherBuckets) {
            primaryWindow = tightShort.window
            primaryCameFromWeekly = false
        } else if let tightUnknown = tightestBucket(in: unknownCadenceBuckets) {
            primaryWindow = tightUnknown.window
            primaryCameFromWeekly = false
        } else if let tightWeekly = tightestBucket(in: weeklyBuckets) {
            primaryWindow = tightWeekly.window
            primaryCameFromWeekly = true
        } else {
            primaryWindow = nil
            primaryCameFromWeekly = false
        }

        let secondaryWindow: QuotaWindow? = primaryCameFromWeekly
            ? nil
            : tightestBucket(in: weeklyBuckets)?.window

        return (primaryWindow, secondaryWindow)
    }

    private static func deduplicateBuckets(_ buckets: [ModelQuotaBucket]) -> [ModelQuotaBucket] {
        var byID: [String: ModelQuotaBucket] = [:]
        byID.reserveCapacity(buckets.count)
        for bucket in buckets {
            if let existing = byID[bucket.bucketID] {
                if isTighterBucket(bucket, than: existing) {
                    byID[bucket.bucketID] = bucket
                }
            } else {
                byID[bucket.bucketID] = bucket
            }
        }
        return byID.values.sorted { $0.bucketID < $1.bucketID }
    }

    private static func canPairModelWindowWithWeeklySummary(
        modelWindow: QuotaWindow,
        weeklySummary: QuotaWindow,
        now: Date
    ) -> Bool {
        if let secs = modelWindow.windowSeconds, secs > 0 {
            return secs < 3 * 86_400
        }
        if let modelReset = modelWindow.resetsAt {
            if modelReset.timeIntervalSince(now) >= 2 * 86_400 {
                return false
            }
            if let weeklyReset = weeklySummary.resetsAt,
               abs(weeklyReset.timeIntervalSince(modelReset)) <= 3_600
            {
                return false
            }
            return true
        }
        return abs(modelWindow.utilization - weeklySummary.utilization) > 0.005
    }

    private static func buildPoolQuotas(
        summaryBuckets: [NormalizedSummaryBucket],
        modelBuckets: [ModelQuotaBucket],
        now: Date
    ) -> [QuotaPoolSnapshot] {
        let summaryByPool = Dictionary(grouping: summaryBuckets, by: \.poolKind)
        let modelsByPool = Dictionary(grouping: modelBuckets, by: classifyModelBucketPoolKind)

        let orderedPools: [(kind: QuotaPoolKind, displayName: String)] = [
            (.gemini, "Gemini"),
            (.thirdParty, "Third-Party"),
        ]

        var pools: [QuotaPoolSnapshot] = []
        pools.reserveCapacity(orderedPools.count)

        for entry in orderedPools {
            let poolSummary = summaryByPool[entry.kind] ?? []
            let poolModels = modelsByPool[entry.kind] ?? []
            guard !poolSummary.isEmpty || !poolModels.isEmpty else {
                continue
            }

            let summaryWindows = selectSummaryWindows(from: poolSummary)
            var primaryWindow: QuotaWindow
            let secondaryWindow: QuotaWindow?
            if let summaryPrimary = summaryWindows.primary {
                let summaryIsWeeklyOnly = summaryWindows.secondary == nil
                    && (summaryPrimary.windowSeconds ?? 0) >= 3 * 86_400
                if summaryIsWeeklyOnly,
                   let tightestModel = tightestBucket(in: poolModels),
                   canPairModelWindowWithWeeklySummary(
                       modelWindow: tightestModel.window,
                       weeklySummary: summaryPrimary,
                       now: now
                   )
                {
                    primaryWindow = tightestModel.window
                    secondaryWindow = summaryPrimary
                } else {
                    primaryWindow = summaryPrimary
                    secondaryWindow = summaryWindows.secondary
                }
            } else if let tightestModel = tightestBucket(in: poolModels) {
                primaryWindow = tightestModel.window
                secondaryWindow = nil
            } else {
                continue
            }

            // If all visible models in this pool from fetchAvailableModels are depleted (remainingFraction <= 0.005),
            // cap the pool's primary window remaining to 0% even when summary still reports a positive value.
            if !poolModels.isEmpty,
               poolModels.allSatisfy({ $0.window.remainingFraction <= 0.005 }),
               primaryWindow.remainingFraction > 0.0
            {
                let earliestModelReset = poolModels.compactMap(\.window.resetsAt).min()
                primaryWindow = QuotaWindow(
                    utilization: 1.0,
                    resetsAt: primaryWindow.resetsAt ?? earliestModelReset,
                    windowSeconds: primaryWindow.windowSeconds
                        ?? tightestBucket(in: poolModels)?.window.windowSeconds
                )
            }

            let memberModels = Array(
                Set(
                    poolModels
                        .map { $0.displayName.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                )
            ).sorted()

            pools.append(
                QuotaPoolSnapshot(
                    kind: entry.kind,
                    displayName: entry.displayName,
                    primaryWindow: primaryWindow,
                    secondaryWindow: secondaryWindow,
                    memberModels: memberModels
                )
            )
        }

        return pools
    }

    private static func buildLegacyFlatDualPoolQuotas(
        flatPrimary: QuotaWindow,
        flatSecondary: QuotaWindow?,
        modelBuckets: [ModelQuotaBucket]
    ) -> [QuotaPoolSnapshot] {
        var geminiBuckets: [ModelQuotaBucket] = []
        var thirdPartyBuckets: [ModelQuotaBucket] = []
        for bucket in modelBuckets {
            if classifyModelBucketPoolKind(bucket) == .thirdParty {
                thirdPartyBuckets.append(bucket)
            } else {
                geminiBuckets.append(bucket)
            }
        }
        guard !geminiBuckets.isEmpty,
              !thirdPartyBuckets.isEmpty,
              let geminiTightest = tightestBucket(in: geminiBuckets)?.window,
              let thirdPartyTightest = tightestBucket(in: thirdPartyBuckets)?.window
        else {
            return []
        }

        let geminiMatchesFlat = windowsApproximatelyMatchForFlatPoolDerivation(geminiTightest, flatPrimary)
        let thirdPartyMatchesFlat = windowsApproximatelyMatchForFlatPoolDerivation(thirdPartyTightest, flatPrimary)
        guard geminiMatchesFlat || thirdPartyMatchesFlat else {
            return []
        }

        let resolvedGeminiPrimary: QuotaWindow
        if geminiMatchesFlat {
            resolvedGeminiPrimary = flatPrimary
        } else if geminiBuckets.allSatisfy({ $0.window.remainingFraction <= 0.005 }) {
            resolvedGeminiPrimary = QuotaWindow(
                utilization: 1.0,
                resetsAt: geminiTightest.resetsAt,
                windowSeconds: geminiTightest.windowSeconds
            )
        } else {
            resolvedGeminiPrimary = geminiTightest
        }

        let resolvedThirdPartyPrimary: QuotaWindow
        if thirdPartyTightest.windowSeconds == nil, thirdPartyMatchesFlat {
            resolvedThirdPartyPrimary = QuotaWindow(
                utilization: thirdPartyTightest.utilization,
                resetsAt: thirdPartyTightest.resetsAt ?? flatPrimary.resetsAt,
                windowSeconds: flatPrimary.windowSeconds
            )
        } else if thirdPartyMatchesFlat {
            resolvedThirdPartyPrimary = flatPrimary
        } else {
            resolvedThirdPartyPrimary = thirdPartyTightest
        }

        let geminiMembers = Array(
            Set(geminiBuckets.map { $0.displayName.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        ).sorted()
        let thirdPartyMembers = Array(
            Set(thirdPartyBuckets.map { $0.displayName.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        ).sorted()

        return [
            QuotaPoolSnapshot(
                kind: .gemini,
                displayName: "Gemini",
                primaryWindow: resolvedGeminiPrimary,
                secondaryWindow: geminiMatchesFlat ? flatSecondary : nil,
                memberModels: geminiMembers
            ),
            QuotaPoolSnapshot(
                kind: .thirdParty,
                displayName: "Third-Party",
                primaryWindow: resolvedThirdPartyPrimary,
                secondaryWindow: (!geminiMatchesFlat && thirdPartyMatchesFlat) ? flatSecondary : nil,
                memberModels: thirdPartyMembers
            ),
        ]
    }

    private static func windowsApproximatelyMatchForFlatPoolDerivation(
        _ lhs: QuotaWindow,
        _ rhs: QuotaWindow
    ) -> Bool {
        let leftClamp = lhs.remainingFraction.isNaN ? 0.0 : min(max(lhs.remainingFraction, 0.0), 1.0)
        let rightClamp = rhs.remainingFraction.isNaN ? 0.0 : min(max(rhs.remainingFraction, 0.0), 1.0)
        let leftPct = Int((leftClamp * 100.0).rounded())
        let rightPct = Int((rightClamp * 100.0).rounded())
        guard leftPct == rightPct else {
            return false
        }
        switch (lhs.resetsAt, rhs.resetsAt) {
        case (nil, nil):
            return true
        case let (leftDate?, rightDate?):
            return abs(leftDate.timeIntervalSince(rightDate)) <= 120.0
        default:
            return false
        }
    }

    private static func finalizeQuotaSummary(
        _ summary: RawQuotaSummary,
        dropThirdPartyBuckets: Bool
    ) -> ParsedQuotaSummary {
        let filteredEntries: [ParsedSummaryBucket]
        if dropThirdPartyBuckets {
            filteredEntries = summary.rawBuckets.filter { entry in
                classifySummaryPoolKind(entry) != .thirdParty
            }
        } else {
            filteredEntries = summary.rawBuckets
        }

        guard !filteredEntries.isEmpty else {
            return ParsedQuotaSummary(
                primaryWindow: summary.fallbackFlatPrimaryWindow,
                secondaryWindow: nil,
                buckets: [],
                normalizedBuckets: [],
                resetCredits: summary.resetCredits
            )
        }

        var classifiedBuckets: [NormalizedSummaryBucket] = []
        classifiedBuckets.reserveCapacity(filteredEntries.count)
        var normalizedBuckets: [ModelQuotaBucket] = []
        normalizedBuckets.reserveCapacity(filteredEntries.count)

        for entry in filteredEntries {
            let cadence = classifySummaryCadence(entry)
            let poolKind = classifySummaryPoolKind(entry)
            let resolvedWindow = windowWithInferredCadence(entry.bucket.window, cadence: cadence)
            let normalizedBucket = ModelQuotaBucket(
                bucketID: entry.bucket.bucketID,
                displayName: entry.bucket.displayName,
                window: resolvedWindow,
                isDepleted: entry.bucket.isDepleted
            )
            normalizedBuckets.append(normalizedBucket)
            classifiedBuckets.append(
                NormalizedSummaryBucket(
                    bucket: normalizedBucket,
                    poolKind: poolKind,
                    cadence: cadence
                )
            )
        }

        let overallWindows = selectSummaryWindows(from: classifiedBuckets)
        let sortedBuckets = deduplicateBuckets(normalizedBuckets)

        return ParsedQuotaSummary(
            primaryWindow: overallWindows.primary,
            secondaryWindow: overallWindows.secondary,
            buckets: sortedBuckets,
            normalizedBuckets: classifiedBuckets,
            resetCredits: summary.resetCredits
        )
    }

    private static func parseBankedResets(_ raw: Any?) -> (count: Int, expiresAt: Date?)? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return nil
            }
            return (max(number.intValue, 0), nil)
        }
        if let intVal = raw as? Int {
            return (max(intVal, 0), nil)
        }
        if let int64Val = raw as? Int64 {
            return (max(Int(int64Val), 0), nil)
        }
        if let array = raw as? [Any] {
            var earliest: Date?
            for item in array {
                if let itemDict = item as? [String: Any],
                   let exp = AntigravityDateParser.parse(
                       itemDict["expiresAt"] ?? itemDict["expires_at"] ?? itemDict["expireTime"] ?? itemDict["expire_time"]
                   )
                {
                    earliest = earliestDate(earliest, exp)
                }
            }
            return (array.count, earliest)
        }
        if let dict = raw as? [String: Any] {
            let countDouble = extractDouble(
                dict["availableCount"]
                    ?? dict["available_count"]
                    ?? dict["count"]
                    ?? dict["remaining"]
                    ?? dict["remainingCount"]
                    ?? dict["remaining_count"]
            )
            let count = countDouble.map { max(Int($0.rounded(.towardZero)), 0) } ?? 0
            let expiresAt = AntigravityDateParser.parse(
                dict["expiresAt"] ?? dict["expires_at"] ?? dict["expireTime"] ?? dict["expire_time"]
            )
            return (count, expiresAt)
        }
        return nil
    }

    private static func inferModelWindowSeconds(resetsAt: Date?, now: Date) -> Int? {
        guard let resetsAt else { return nil }
        let delta = resetsAt.timeIntervalSince(now)
        guard delta > 0 else { return nil }
        if delta <= 8 * 3_600 {
            return 18_000
        }
        if delta >= 24 * 3_600 {
            return 604_800
        }
        return nil
    }

    private static func parseWindowSeconds(_ raw: Any?) -> Int? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let dict = raw as? [String: Any] {
            return parseWindowSeconds(
                dict["windowSeconds"]
                    ?? dict["window_seconds"]
                    ?? dict["seconds"]
                    ?? dict["durationSeconds"]
                    ?? dict["duration_seconds"]
                    ?? dict["duration"]
            )
        }
        if let numeric = extractDouble(raw) {
            let secs = Int(numeric.rounded(.towardZero))
            return secs > 0 ? secs : nil
        }
        guard let rawString = raw as? String else { return nil }
        let normalized = rawString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }

        switch normalized {
        case "5h", "5_hour", "5_hours", "five_hour", "five_hours", "5hr", "pt5h", "quota_window_5_hours", "window_5h":
            return 5 * 3600
        case "1d", "24h", "daily", "1_day", "one_day", "24_hours", "p1d", "pt24h", "quota_window_1_day", "quota_window_24_hours":
            return 86_400
        case "7d", "1w", "weekly", "7_day", "7_days", "seven_day", "seven_days", "p7d", "p1w", "quota_window_7_days", "quota_window_weekly", "window_7d":
            return 7 * 86_400
        default:
            break
        }

        if normalized.contains("5_hour") || normalized.contains("five_hour") {
            return 5 * 3600
        }
        if normalized.contains("7_day") || normalized.contains("seven_day") || normalized.contains("weekly") {
            return 7 * 86_400
        }
        if normalized.contains("24_hour") || normalized.contains("1_day") || normalized.contains("daily") {
            return 86_400
        }

        // ISO-8601 duration (e.g. "p7d", "pt5h", "pt18000s") or compact suffix ("5h", "30m", "18000s", "7d", "2w")
        var body = normalized
        if body.hasPrefix("pt") {
            body = String(body.dropFirst(2))
        } else if body.hasPrefix("p") {
            body = String(body.dropFirst(1))
        }
        let unit = body.last
        let numberPart = String(body.dropLast()).trimmingCharacters(in: .whitespaces)
        if let value = Double(numberPart), value > 0, let unit {
            switch unit {
            case "s":
                return Int(value.rounded(.towardZero))
            case "m":
                return Int((value * 60.0).rounded(.towardZero))
            case "h":
                return Int((value * 3600.0).rounded(.towardZero))
            case "d":
                return Int((value * 86_400.0).rounded(.towardZero))
            case "w":
                return Int((value * 7.0 * 86_400.0).rounded(.towardZero))
            default:
                break
            }
        }
        return nil
    }

    private static func isDisabledFlagSet(in dict: [String: Any]) -> Bool {
        if let flag = dict["disabled"] as? Bool, flag {
            return true
        }
        if let flag = dict["isDisabled"] as? Bool, flag {
            return true
        }
        if let flag = dict["is_disabled"] as? Bool, flag {
            return true
        }
        return false
    }

    private static func isNonEmptyStringValue(_ raw: Any?) -> Bool {
        guard let str = raw as? String else { return false }
        return !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func isThirdPartyModelIdentifier(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if lower.contains("claude")
            || lower.contains("gpt")
            || lower.contains("openai")
            || lower.contains("anthropic")
            || lower.contains("third_party")
            || lower.contains("thirdparty")
            || lower.contains("third-party")
            || lower.contains("third party")
            || lower.contains("3p")
        {
            return true
        }
        if lower == "oss"
            || lower.contains("-oss")
            || lower.contains("_oss")
            || lower.contains(" oss")
            || lower.contains("/oss")
            || lower.contains("(oss")
        {
            return true
        }
        let tokens = lower.split { !($0.isLetter || $0.isNumber) }
        return tokens.contains("oss")
    }

    private static func cleanSummaryBucketDisplayName(
        rawDisplayName: String?,
        groupName: String?,
        bucketID: String,
        windowSeconds: Int?
    ) -> String {
        let trimmedRaw = rawDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGroup = groupName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerRaw = trimmedRaw?.lowercased() ?? ""

        if lowerRaw.contains("limit remaining") {
            let cadenceSuffix: String
            if let secs = windowSeconds {
                cadenceSuffix = secs >= 3 * 86_400 ? "7d" : (secs <= 6 * 3600 ? "5h" : "24h")
            } else if lowerRaw.contains("weekly") || lowerRaw.contains("seven") {
                cadenceSuffix = "7d"
            } else if lowerRaw.contains("five") || lowerRaw.contains("5") {
                cadenceSuffix = "5h"
            } else {
                cadenceSuffix = ""
            }

            let familyPrefix: String?
            if let group = trimmedGroup, !group.isEmpty {
                familyPrefix = group
            } else if bucketID.lowercased().contains("claude") {
                familyPrefix = "Claude"
            } else if bucketID.lowercased().contains("gemini") {
                familyPrefix = "Gemini"
            } else {
                familyPrefix = nil
            }

            if let familyPrefix {
                return cadenceSuffix.isEmpty ? familyPrefix : "\(familyPrefix) (\(cadenceSuffix))"
            }
            return cadenceSuffix.isEmpty ? (trimmedRaw ?? bucketID) : "\(cadenceSuffix) Limit"
        }

        if let raw = trimmedRaw, !raw.isEmpty {
            return raw
        }
        if let group = trimmedGroup, !group.isEmpty {
            return group
        }
        return bucketID
    }

    private static func extractTrimmedStringIDs(_ raw: Any?) -> [String] {
        guard let items = raw as? [Any] else { return [] }
        var result: [String] = []
        result.reserveCapacity(items.count)
        for item in items {
            guard let rawString = item as? String else { continue }
            let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                result.append(trimmed)
            }
        }
        return result
    }

    private static func extractModelIDsFromSorts(_ rawSorts: Any?) -> Set<String> {
        guard let sortEntries = rawSorts as? [Any] else { return [] }
        var ids: Set<String> = []
        for rawEntry in sortEntries {
            guard let entry = rawEntry as? [String: Any] else { continue }
            ids.formUnion(extractTrimmedStringIDs(entry["modelIds"]))
            ids.formUnion(extractTrimmedStringIDs(entry["model_ids"]))
            if let groups = entry["groups"] as? [Any] {
                for rawGroup in groups {
                    guard let group = rawGroup as? [String: Any] else { continue }
                    ids.formUnion(extractTrimmedStringIDs(group["modelIds"]))
                    ids.formUnion(extractTrimmedStringIDs(group["model_ids"]))
                }
            }
        }
        return ids
    }

    private static func extractAuxiliaryExcludedModelIDs(from root: [String: Any]) -> Set<String> {
        let exclusionKeys = [
            "imageGenerationModelIds",
            "tabModelIds",
            "commandModelIds",
            "webSearchModelIds",
            "deprecatedModelIds",
            "tieredModelIds",
            "image_generation_model_ids",
            "tab_model_ids",
            "command_model_ids",
            "web_search_model_ids",
            "deprecated_model_ids",
            "tiered_model_ids",
        ]
        var excluded: Set<String> = []
        for key in exclusionKeys {
            excluded.formUnion(extractTrimmedStringIDs(root[key]))
        }
        return excluded
    }

    private static func isExcludedModelID(
        _ modelID: String,
        displayName: String?,
        excludeAuxiliarySuffixes: Bool = false
    ) -> Bool {
        let lowerID = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let strippedID = lowerID.hasPrefix("models/") ? String(lowerID.dropFirst("models/".count)) : lowerID

        if strippedID.hasPrefix("tab_") || strippedID.hasPrefix("chat_") {
            return true
        }
        if strippedID.contains("-disabled") || strippedID.contains("_disabled") {
            return true
        }
        if strippedID == "gemini-flash-worker-agy" || strippedID.contains("gemini-flash-worker-agy") {
            return true
        }
        if strippedID.contains("-exp") || strippedID.contains("-agent") {
            return true
        }
        if excludeAuxiliarySuffixes {
            let auxiliarySuffixes = ["-image", "_image", "-sonar", "_sonar", "-tiered", "_tiered"]
            if auxiliarySuffixes.contains(where: { suffix in
                strippedID.hasSuffix(suffix)
                    || strippedID.contains("\(suffix)-")
                    || strippedID.contains("\(suffix)_")
            }) {
                return true
            }
        }
        if isLegacyGeminiVersion(strippedID, displayName: displayName) {
            return true
        }
        return false
    }

    private static func isLegacyGeminiVersion(_ strippedLowerID: String, displayName: String?) -> Bool {
        let legacyPrefixes = ["gemini-1", "gemini-2", "gemini_1", "gemini_2"]
        for prefix in legacyPrefixes where strippedLowerID.hasPrefix(prefix) {
            let nextIndex = strippedLowerID.index(strippedLowerID.startIndex, offsetBy: prefix.count)
            if nextIndex == strippedLowerID.endIndex || !strippedLowerID[nextIndex].isNumber {
                return true
            }
        }
        if let displayLower = displayName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            for prefix in ["gemini 1", "gemini 2"] where displayLower.hasPrefix(prefix) {
                let nextIndex = displayLower.index(displayLower.startIndex, offsetBy: prefix.count)
                if nextIndex == displayLower.endIndex || !displayLower[nextIndex].isNumber {
                    return true
                }
            }
        }
        return false
    }

    internal static func canonicalModelFamilyDisplayName(_ rawName: String) -> String {
        let collapsed = rawName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return rawName }

        let noisyVariantTokens: Set<String> = [
            "low",
            "medium",
            "high",
            "xhigh",
            "x-high",
            "tiered",
            "thinking",
        ]

        var current = collapsed
        while current.hasSuffix(")"), let openIdx = current.lastIndex(of: "(") {
            let innerStart = current.index(after: openIdx)
            let innerEnd = current.index(before: current.endIndex)
            guard innerStart <= innerEnd else { break }
            let inner = String(current[innerStart..<innerEnd])
            let tokens = inner
                .lowercased()
                .split { ch in ch.isWhitespace || ch == "," || ch == "/" || ch == ";" }
                .map(String.init)
                .filter { !$0.isEmpty }
            guard !tokens.isEmpty, tokens.allSatisfy({ noisyVariantTokens.contains($0) }) else {
                break
            }
            let prefix = current[..<openIdx].trimmingCharacters(in: .whitespacesAndNewlines)
            if prefix.isEmpty {
                break
            }
            current = prefix
        }

        return current
    }

    private static func mergeFamilyBucket(
        existing: ModelQuotaBucket,
        incoming: ModelQuotaBucket
    ) -> ModelQuotaBucket {
        let tighter = isTighterBucket(incoming, than: existing) ? incoming : existing
        let minRemaining = min(existing.window.remainingFraction, incoming.window.remainingFraction)
        let earliestReset: Date?
        switch (existing.window.resetsAt, incoming.window.resetsAt) {
        case let (lhs?, rhs?):
            earliestReset = lhs <= rhs ? lhs : rhs
        case let (lhs?, nil):
            earliestReset = lhs
        case let (nil, rhs?):
            earliestReset = rhs
        case (nil, nil):
            earliestReset = nil
        }

        let mergedWindow = QuotaWindow(
            utilization: 1.0 - minRemaining,
            resetsAt: earliestReset,
            windowSeconds: tighter.window.windowSeconds ?? existing.window.windowSeconds ?? incoming.window.windowSeconds
        )
        return ModelQuotaBucket(
            bucketID: tighter.bucketID,
            displayName: tighter.displayName,
            window: mergedWindow,
            isDepleted: minRemaining <= 0.005
        )
    }

    private static func earliestDate(_ lhs: Date?, _ rhs: Date) -> Date {
        guard let lhs else { return rhs }
        return rhs < lhs ? rhs : lhs
    }

    private static func normalizedBucketDisplayName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
    }

    private static func isTighterBucket(_ lhs: ModelQuotaBucket, than rhs: ModelQuotaBucket) -> Bool {
        if abs(lhs.window.remainingFraction - rhs.window.remainingFraction) > 1e-9 {
            return lhs.window.remainingFraction < rhs.window.remainingFraction
        }
        switch (lhs.window.resetsAt, rhs.window.resetsAt) {
        case let (l?, r?) where l != r:
            return l < r
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        default:
            return lhs.bucketID < rhs.bucketID
        }
    }

    private static func tightestBucket(in buckets: [ModelQuotaBucket]) -> ModelQuotaBucket? {
        buckets.min { lhs, rhs in
            isTighterBucket(lhs, than: rhs)
        }
    }

    private static func extractDouble(_ value: Any?) -> Double? {
        guard let value, !(value is NSNull) else { return nil }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return nil
            }
            return number.doubleValue
        }
        if let doubleValue = value as? Double {
            return doubleValue
        }
        if let intValue = value as? Int {
            return Double(intValue)
        }
        if let stringValue = value as? String {
            return Double(stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func extractSemver(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "^~>=<vV "))
        let components = cleaned.split(separator: ".")
        guard components.count >= 2 else { return nil }
        var numericParts: [String] = []
        for part in components.prefix(3) {
            let digits = part.prefix { $0.isNumber }
            guard !digits.isEmpty else { return nil }
            numericParts.append(String(digits))
        }
        if numericParts.count == 2 {
            numericParts.append("0")
        }
        return numericParts.joined(separator: ".")
    }

    private static func parseRetryAfter(from headers: [String: String]) -> TimeInterval? {
        for (key, value) in headers where key.caseInsensitiveCompare("Retry-After") == .orderedSame {
            if let seconds = TimeInterval(value.trimmingCharacters(in: .whitespacesAndNewlines)), seconds >= 0 {
                return seconds
            }
        }
        return nil
    }
}

// MARK: - Internal Shared Parsing & Encoding Helpers

private struct GoogleTokenResponse: Decodable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int?
    let tokenType: String?
    let scope: String?
    let idToken: String?

    private enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case tokenType = "token_type"
        case scope
        case idToken = "id_token"
    }
}

internal enum AntigravityFormEncoding: Sendable {
    private static let unreservedAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func encode(_ items: [(String, String)]) -> Data {
        let encoded = items.map { key, value in
            "\(escape(key))=\(escape(value))"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    private static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreservedAllowed) ?? value
    }
}

internal enum AntigravityDateParser: Sendable {
    static func formatISO8601(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    static func parse(_ raw: Any?) -> Date? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let string = raw as? String {
            if let iso = parseISO8601(string) {
                return iso
            }
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if let numeric = Double(trimmed) {
                return dateFromUnixNumber(numeric)
            }
            return nil
        }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return nil
            }
            return dateFromUnixNumber(number.doubleValue)
        }
        if let intVal = raw as? Int64 {
            return dateFromUnixNumber(Double(intVal))
        }
        if let intVal = raw as? Int {
            return dateFromUnixNumber(Double(intVal))
        }
        if let doubleVal = raw as? Double {
            return dateFromUnixNumber(doubleVal)
        }
        return nil
    }

    static func parseISO8601(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(trimmed),
           date.timeIntervalSince1970 > 0
        {
            return date
        }
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(trimmed),
           date.timeIntervalSince1970 > 0
        {
            return date
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: trimmed), date.timeIntervalSince1970 > 0 {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: trimmed), date.timeIntervalSince1970 > 0 {
            return date
        }
        return nil
    }

    private static func dateFromUnixNumber(_ value: Double) -> Date? {
        guard value.isFinite, value > 0 else { return nil }
        // Heuristic: values >= 1e12 represent milliseconds since Unix epoch.
        if value >= 1_000_000_000_000 {
            return Date(timeIntervalSince1970: value / 1000.0)
        }
        return Date(timeIntervalSince1970: value)
    }
}

internal enum AntigravityJSONHelpers: Sendable {
    static func parseOAuthError(from body: Data) -> (error: String?, description: String?) {
        guard let object = try? JSONSerialization.jsonObject(with: body, options: []) as? [String: Any] else {
            return (nil, nil)
        }
        let errorCode = object["error"] as? String
        let description = (object["error_description"] as? String) ?? (object["message"] as? String)
        return (errorCode, description)
    }

    static func parseOAuthClientKey(_ raw: String?) -> AntigravityOAuthClientKey? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty
        else {
            return nil
        }
        if let direct = AntigravityOAuthClientKey(rawValue: trimmed) {
            return direct
        }
        switch trimmed {
        case "enterprise", "consumer", "antigravity_personal", "personal":
            return .enterprise
        case "gcp", "vertex":
            return .gcp
        default:
            return nil
        }
    }

    static func parseDeviceProfile(from dict: [String: Any]) -> AntigravityDeviceProfile? {
        let telemetryDict = dict["telemetry"] as? [String: Any]
        let storageDict = dict["storage"] as? [String: Any]

        let machineId = firstNonEmptyString(dict, keys: ["telemetry.machineId", "machineId", "machine_id"])
            ?? telemetryDict.flatMap { firstNonEmptyString($0, keys: ["machineId", "machine_id"]) }
        let macMachineId = firstNonEmptyString(dict, keys: ["telemetry.macMachineId", "macMachineId", "mac_machine_id"])
            ?? telemetryDict.flatMap { firstNonEmptyString($0, keys: ["macMachineId", "mac_machine_id"]) }
        let devDeviceId = firstNonEmptyString(dict, keys: ["telemetry.devDeviceId", "devDeviceId", "dev_device_id"])
            ?? telemetryDict.flatMap { firstNonEmptyString($0, keys: ["devDeviceId", "dev_device_id"]) }
        let sqmId = firstNonEmptyString(dict, keys: ["telemetry.sqmId", "sqmId", "sqm_id"])
            ?? telemetryDict.flatMap { firstNonEmptyString($0, keys: ["sqmId", "sqm_id"]) }

        guard let machineId, let macMachineId, let devDeviceId, let sqmId else {
            return nil
        }

        let serviceMachineId = firstNonEmptyString(
            dict,
            keys: ["storage.serviceMachineId", "serviceMachineId", "service_machine_id"]
        ) ?? storageDict.flatMap {
            firstNonEmptyString($0, keys: ["serviceMachineId", "service_machine_id"])
        } ?? devDeviceId

        return AntigravityDeviceProfile(
            machineId: machineId,
            macMachineId: macMachineId,
            devDeviceId: devDeviceId,
            sqmId: sqmId,
            serviceMachineId: serviceMachineId
        )
    }

    static func decodeAgyPayloadJSONObject(_ data: Data) -> [String: Any]? {
        if let text = String(data: data, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let prefix = "go-keyring-base64:"
            if trimmed.hasPrefix(prefix) {
                var base64Body = String(trimmed.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let remainder = base64Body.count % 4
                if remainder != 0 {
                    base64Body.append(String(repeating: "=", count: 4 - remainder))
                }
                guard let decoded = Data(base64Encoded: base64Body, options: [.ignoreUnknownCharacters]),
                      let dict = try? JSONSerialization.jsonObject(with: decoded, options: []) as? [String: Any]
                else {
                    return nil
                }
                return dict
            }
        }
        return try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
    }

    static func parseOAuthTokenPayload(_ data: Data) -> AntigravityOAuthCredentials? {
        guard let dict = decodeAgyPayloadJSONObject(data) else {
            return nil
        }
        return parseOAuthTokenObject(dict)
    }

    internal static func parseOAuthTokenPayloadWithIdentity(
        _ data: Data
    ) -> (credentials: AntigravityOAuthCredentials, email: String?, sub: String?, hasConflictingEmailMetadata: Bool)? {
        guard let dict = decodeAgyPayloadJSONObject(data),
              let credentials = parseOAuthTokenObject(dict)
        else {
            return nil
        }

        let jwtClaims = parseJWTPayloadClaims(from: credentials.idToken)
        let rawJWTEmail = jwtClaims.email?.trimmingCharacters(in: .whitespacesAndNewlines)
        let jwtEmail = (rawJWTEmail?.isEmpty == false) ? rawJWTEmail : nil
        let rawJWTSub = jwtClaims.sub?.trimmingCharacters(in: .whitespacesAndNewlines)
        let jwtSub = (rawJWTSub?.isEmpty == false) ? rawJWTSub : nil

        let rawOuterEmail = firstNonEmptyString(
            dict,
            keys: ["id_token_email", "idTokenEmail", "email"]
        )?.trimmingCharacters(in: .whitespacesAndNewlines)
        let outerEmail = (rawOuterEmail?.isEmpty == false) ? rawOuterEmail : nil

        let resolvedEmail: String?
        let hasConflictingEmailMetadata: Bool
        if let jwtEmail {
            resolvedEmail = jwtEmail
            hasConflictingEmailMetadata = (outerEmail != nil && outerEmail!.lowercased() != jwtEmail.lowercased())
        } else {
            resolvedEmail = outerEmail
            hasConflictingEmailMetadata = false
        }

        return (credentials, resolvedEmail, jwtSub, hasConflictingEmailMetadata)
    }

    static func parseOAuthTokenPayloadWithEmail(
        _ data: Data
    ) -> (credentials: AntigravityOAuthCredentials, email: String?)? {
        guard let parsed = parseOAuthTokenPayloadWithIdentity(data) else {
            return nil
        }
        return (parsed.credentials, parsed.email)
    }

    static func parseOAuthTokenObject(_ dict: [String: Any]) -> AntigravityOAuthCredentials? {
        let tokenContainer = (dict["token"] as? [String: Any]) ?? dict
        let accessToken = firstNonEmptyString(tokenContainer, keys: ["access_token", "accessToken"])
            ?? firstNonEmptyString(dict, keys: ["access_token", "accessToken"])
            ?? ""
        let refreshToken = firstNonEmptyString(tokenContainer, keys: ["refresh_token", "refreshToken"])
            ?? firstNonEmptyString(dict, keys: ["refresh_token", "refreshToken"])
            ?? ""

        guard !accessToken.isEmpty || !refreshToken.isEmpty else {
            return nil
        }

        let idToken = firstNonEmptyString(tokenContainer, keys: ["id_token", "idToken"])
            ?? firstNonEmptyString(dict, keys: ["id_token", "idToken"])
        let tokenType = firstNonEmptyString(tokenContainer, keys: ["token_type", "tokenType"])
            ?? firstNonEmptyString(dict, keys: ["token_type", "tokenType"])
            ?? "Bearer"
        let scope = firstNonEmptyString(tokenContainer, keys: ["scope"])
            ?? firstNonEmptyString(dict, keys: ["scope"])
        let expiryCandidates: [Any?] = [
            tokenContainer["expiry_timestamp"],
            tokenContainer["expiryTimestamp"],
            tokenContainer["expiry_date"],
            tokenContainer["expires_at"],
            tokenContainer["expiry"],
            tokenContainer["expiresAt"],
            dict["expiry_timestamp"],
            dict["expiryTimestamp"],
            dict["expires_at"],
            dict["expiry_date"],
            dict["expiry"],
            dict["expiresAt"],
        ]
        let expiresAt = expiryCandidates.lazy.compactMap { AntigravityDateParser.parse($0) }.first

        let rawClientKey = firstNonEmptyString(
            dict,
            keys: ["oauth_client_key", "oauthClientKey", "auth_method", "authMethod"]
        ) ?? firstNonEmptyString(
            tokenContainer,
            keys: ["oauth_client_key", "oauthClientKey", "auth_method", "authMethod"]
        )
        let normalizedClientKey = parseOAuthClientKey(rawClientKey)?.rawValue ?? ""

        return AntigravityOAuthCredentials(
            accessToken: accessToken,
            refreshToken: refreshToken,
            idToken: idToken,
            tokenType: tokenType,
            scope: scope,
            expiresAt: expiresAt,
            oauthClientKey: normalizedClientKey
        )
    }

    /// Locally decodes non-cryptographic JWT payload claims (e.g., `sub`, `email`, `name`)
    /// from an `id_token` without network calls.
    static func parseJWTPayloadClaims(from idToken: String?) -> (sub: String?, email: String?, name: String?) {
        guard let idToken else { return (nil, nil, nil) }
        let segments = idToken.split(separator: ".")
        guard segments.count >= 2 else { return (nil, nil, nil) }

        var base64 = String(segments[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }

        guard let payloadData = Data(base64Encoded: base64),
              let dict = try? JSONSerialization.jsonObject(with: payloadData, options: []) as? [String: Any]
        else {
            return (nil, nil, nil)
        }

        let sub = firstNonEmptyString(dict, keys: ["sub"])
        let email = firstNonEmptyString(dict, keys: ["email"])
        let name = firstNonEmptyString(dict, keys: ["name"])
        return (sub, email, name)
    }

    static func normalizeSubscriptionTier(raw: String?, fallbackName: String?) -> SubscriptionTier {
        let primary = raw.flatMap { classifyTierToken($0) }
        let secondary = fallbackName.flatMap { classifyTierToken($0) }
        if primary == .ultra,
           let secondary,
           secondary == .ultra5x || secondary == .ultra20x
        {
            return secondary
        }
        if let primary {
            return primary
        }
        if let secondary {
            return secondary
        }
        return .unknown
    }

    private static func classifyTierToken(_ value: String) -> SubscriptionTier? {
        let lower = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }

        if lower.contains("g1-ultra-lite")
            || lower.contains("g1_ultra_lite")
            || (lower.contains("ultra") && (lower.contains("lite") || lower.contains("5x") || lower.contains("5×")))
        {
            return .ultra5x
        }
        if lower.contains("g1-ultra-tier")
            || lower.contains("g1_ultra_tier")
            || (lower.contains("ultra") && (lower.contains("20x") || lower.contains("20×")))
        {
            return .ultra20x
        }
        if lower.contains("ultra") || lower.contains("helium") {
            return .ultra
        }
        if lower.contains("standard-tier")
            || lower.contains("standard_tier")
            || lower == "standard"
            || lower.contains("enterprise")
            || lower.contains("gcp_")
            || lower.hasPrefix("gcp")
            || lower.contains("vertex")
        {
            return .enterprise
        }
        if lower.contains("team") || lower.contains("business") {
            return .team
        }
        if lower.contains("pro")
            || lower.contains("premium")
            || lower.contains("advanced")
        {
            return .pro
        }
        if lower == "plus"
            || lower.contains("g1-plus-tier")
            || lower.contains("g1_plus_tier")
            || lower.contains("plus")
        {
            return .plus
        }
        if lower == "go"
            || lower.contains("g1-go-tier")
            || lower.contains("g1_go_tier")
            || lower.contains("go-tier")
            || lower.contains("go_tier")
            || lower.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).contains("go")
        {
            return .go
        }
        if lower.contains("free")
            || lower.contains("legacy")
            || lower.contains("starter")
        {
            return .free
        }
        return nil
    }

    static func firstNonEmptyString(_ dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = dict[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }
}
