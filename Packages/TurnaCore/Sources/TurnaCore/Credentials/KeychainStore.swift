import Darwin
import Foundation
import Security

/// Canonical macOS Keychain service and account constants used by Turna.
public enum TurnaKeychainConstants: Sendable {
    public static let ownService = "io.github.elijah7x.Turna"
    public static let claudeSharedService = "Claude Code-credentials"
    public static let claudeSwapService = "claude-swap"
    public static let antigravityService = "gemini"
    public static let antigravityAccount = "antigravity"
    public static let antigravityUnifiedAccount = "antigravity-unified"
}

// MARK: - Typed Credential Payloads

public struct ClaudeOAuthCredentials: Codable, Equatable, Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var accessToken: String
    public var refreshToken: String
    public var expiresAt: Date?
    public var scopes: [String]
    public var subscriptionType: String?
    public var rateLimitTier: String?
    public var refreshTokenExpiresAt: Date?
    public var rawOAuthObjectJSON: String?
    public var oauthAccountSnapshotJSON: String?
    public var rawRootSiblingsJSON: String?

    public init(
        accessToken: String,
        refreshToken: String,
        expiresAt: Date? = nil,
        scopes: [String] = [],
        subscriptionType: String? = nil,
        rateLimitTier: String? = nil,
        refreshTokenExpiresAt: Date? = nil,
        rawOAuthObjectJSON: String? = nil,
        oauthAccountSnapshotJSON: String? = nil,
        rawRootSiblingsJSON: String? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.scopes = scopes
        self.subscriptionType = subscriptionType
        self.rateLimitTier = rateLimitTier
        self.refreshTokenExpiresAt = refreshTokenExpiresAt
        self.rawOAuthObjectJSON = rawOAuthObjectJSON
        self.oauthAccountSnapshotJSON = oauthAccountSnapshotJSON
        self.rawRootSiblingsJSON = rawRootSiblingsJSON
    }

    private enum CodingKeys: String, CodingKey {
        case accessToken
        case refreshToken
        case expiresAt
        case scopes
        case subscriptionType
        case rateLimitTier
        case refreshTokenExpiresAt
        case rawOAuthObjectJSON
        case oauthAccountSnapshotJSON
        case rawRootSiblingsJSON
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.accessToken = try container.decode(String.self, forKey: .accessToken)
        self.refreshToken = try container.decode(String.self, forKey: .refreshToken)
        self.expiresAt = try container.decodeIfPresent(Date.self, forKey: .expiresAt)
        self.scopes = try container.decodeIfPresent([String].self, forKey: .scopes) ?? []
        self.subscriptionType = try container.decodeIfPresent(String.self, forKey: .subscriptionType)
        self.rateLimitTier = try container.decodeIfPresent(String.self, forKey: .rateLimitTier)
        self.refreshTokenExpiresAt = try container.decodeIfPresent(Date.self, forKey: .refreshTokenExpiresAt)
        self.rawOAuthObjectJSON = try container.decodeIfPresent(String.self, forKey: .rawOAuthObjectJSON)
        self.oauthAccountSnapshotJSON = try container.decodeIfPresent(String.self, forKey: .oauthAccountSnapshotJSON)
        self.rawRootSiblingsJSON = try container.decodeIfPresent(String.self, forKey: .rawRootSiblingsJSON)
    }

    public var description: String {
        let expiresDisplay = expiresAt.map { "\($0)" } ?? "nil"
        let refreshExpiresDisplay = refreshTokenExpiresAt.map { "\($0)" } ?? "nil"
        let rawOAuthDisplay = rawOAuthObjectJSON == nil ? "nil" : "<REDACTED>"
        let snapshotDisplay = oauthAccountSnapshotJSON == nil ? "nil" : "<REDACTED>"
        let rawSiblingsDisplay = rawRootSiblingsJSON == nil ? "nil" : "<REDACTED>"
        return "ClaudeOAuthCredentials(accessToken: <REDACTED>, refreshToken: <REDACTED>, expiresAt: \(expiresDisplay), refreshTokenExpiresAt: \(refreshExpiresDisplay), scopes: \(scopes), subscriptionType: \(subscriptionType ?? "nil"), rateLimitTier: \(rateLimitTier ?? "nil"), rawOAuthObjectJSON: \(rawOAuthDisplay), oauthAccountSnapshotJSON: \(snapshotDisplay), rawRootSiblingsJSON: \(rawSiblingsDisplay))"
    }

    public var debugDescription: String {
        description
    }
}

public struct CodexAuthCredentials: Codable, Equatable, Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var authMode: String
    public var openAIAPIKey: String?
    public var idToken: String?
    public var accessToken: String
    public var refreshToken: String
    public var accountID: String?
    public var lastRefresh: Date?
    public var userID: String?
    public var rawTokensExtraJSON: String?
    public var pendingLiveSyncFromRefreshToken: String?

    public init(
        authMode: String = "chatgpt",
        openAIAPIKey: String? = nil,
        idToken: String? = nil,
        accessToken: String,
        refreshToken: String,
        accountID: String? = nil,
        lastRefresh: Date? = nil,
        userID: String? = nil,
        rawTokensExtraJSON: String? = nil,
        pendingLiveSyncFromRefreshToken: String? = nil
    ) {
        self.authMode = authMode
        self.openAIAPIKey = openAIAPIKey
        self.idToken = idToken
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.accountID = accountID
        self.lastRefresh = lastRefresh
        self.userID = userID
        self.rawTokensExtraJSON = rawTokensExtraJSON
        self.pendingLiveSyncFromRefreshToken = pendingLiveSyncFromRefreshToken
    }

    private enum CodingKeys: String, CodingKey {
        case authMode
        case openAIAPIKey
        case idToken
        case accessToken
        case refreshToken
        case accountID
        case lastRefresh
        case userID
        case rawTokensExtraJSON
        case pendingLiveSyncFromRefreshToken
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.authMode = try container.decodeIfPresent(String.self, forKey: .authMode) ?? "chatgpt"
        self.openAIAPIKey = try container.decodeIfPresent(String.self, forKey: .openAIAPIKey)
        self.idToken = try container.decodeIfPresent(String.self, forKey: .idToken)
        self.accessToken = try container.decodeIfPresent(String.self, forKey: .accessToken) ?? ""
        self.refreshToken = try container.decodeIfPresent(String.self, forKey: .refreshToken) ?? ""
        self.accountID = try container.decodeIfPresent(String.self, forKey: .accountID)
        self.lastRefresh = try container.decodeIfPresent(Date.self, forKey: .lastRefresh)
        self.userID = try container.decodeIfPresent(String.self, forKey: .userID)
        self.rawTokensExtraJSON = try container.decodeIfPresent(String.self, forKey: .rawTokensExtraJSON)
        self.pendingLiveSyncFromRefreshToken = try container.decodeIfPresent(String.self, forKey: .pendingLiveSyncFromRefreshToken)
    }

    public var description: String {
        let apiKeyDisplay = openAIAPIKey == nil ? "nil" : "<REDACTED>"
        let idTokenDisplay = idToken == nil ? "nil" : "<REDACTED>"
        let lastRefreshDisplay = lastRefresh.map { "\($0)" } ?? "nil"
        let extraDisplay = rawTokensExtraJSON == nil ? "nil" : "<REDACTED>"
        let pendingDisplay = pendingLiveSyncFromRefreshToken == nil ? "nil" : "<REDACTED>"
        return "CodexAuthCredentials(authMode: \(authMode), openAIAPIKey: \(apiKeyDisplay), idToken: \(idTokenDisplay), accessToken: <REDACTED>, refreshToken: <REDACTED>, accountID: \(accountID ?? "nil"), userID: \(userID ?? "nil"), lastRefresh: \(lastRefreshDisplay), rawTokensExtraJSON: \(extraDisplay), pendingLiveSyncFromRefreshToken: \(pendingDisplay))"
    }

    public var debugDescription: String {
        description
    }
}

public struct AntigravitySeenLiveToken: Codable, Equatable, Hashable, Sendable {
    public var digest: String
    public var expiresAt: Date?

    public init(digest: String, expiresAt: Date? = nil) {
        self.digest = digest
        self.expiresAt = expiresAt
    }
}

public struct AntigravityOAuthCredentials: Codable, Equatable, Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var accessToken: String
    public var refreshToken: String
    public var idToken: String?
    public var tokenType: String
    public var scope: String?
    public var expiresAt: Date?
    public var oauthClientKey: String
    /// Floor `expiresAt` watermark for tokens that have appeared on live `~/.gemini/*` files.
    /// Private standby vault refreshes (`isActive == false`) and skipped active syncs never advance this floor,
    /// while smallest-expiry eviction from `seenLiveTokens` monotonically advances it so evicted tokens remain unreplayable.
    public var preSwitchLiveExpiresAt: Date?
    /// Bounded `(digest, expiresAt)` records of `accessToken`s that have appeared on live disk above `preSwitchLiveExpiresAt`.
    public var seenLiveTokens: [AntigravitySeenLiveToken]

    private enum CodingKeys: String, CodingKey {
        case accessToken
        case refreshToken
        case idToken
        case tokenType
        case scope
        case expiresAt
        case oauthClientKey
        case preSwitchLiveExpiresAt
        case seenLiveTokens
        case seenLiveAccessTokenDigests
    }

    public init(
        accessToken: String,
        refreshToken: String,
        idToken: String? = nil,
        tokenType: String = "Bearer",
        scope: String? = nil,
        expiresAt: Date? = nil,
        oauthClientKey: String,
        preSwitchLiveExpiresAt: Date? = nil,
        seenLiveTokens: [AntigravitySeenLiveToken] = []
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.idToken = idToken
        self.tokenType = tokenType
        self.scope = scope
        self.expiresAt = expiresAt
        self.oauthClientKey = oauthClientKey
        self.preSwitchLiveExpiresAt = preSwitchLiveExpiresAt
        self.seenLiveTokens = seenLiveTokens
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.accessToken = try container.decode(String.self, forKey: .accessToken)
        self.refreshToken = try container.decode(String.self, forKey: .refreshToken)
        self.idToken = try container.decodeIfPresent(String.self, forKey: .idToken)
        self.tokenType = try container.decodeIfPresent(String.self, forKey: .tokenType) ?? "Bearer"
        self.scope = try container.decodeIfPresent(String.self, forKey: .scope)
        self.expiresAt = try container.decodeIfPresent(Date.self, forKey: .expiresAt)
        self.oauthClientKey = try container.decode(String.self, forKey: .oauthClientKey)
        self.preSwitchLiveExpiresAt = try container.decodeIfPresent(Date.self, forKey: .preSwitchLiveExpiresAt)
        if let tokens = try container.decodeIfPresent([AntigravitySeenLiveToken].self, forKey: .seenLiveTokens) {
            self.seenLiveTokens = tokens
        } else if let legacyDigests = try container.decodeIfPresent([String].self, forKey: .seenLiveAccessTokenDigests) {
            self.seenLiveTokens = legacyDigests.map { AntigravitySeenLiveToken(digest: $0, expiresAt: nil) }
        } else {
            self.seenLiveTokens = []
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(accessToken, forKey: .accessToken)
        try container.encode(refreshToken, forKey: .refreshToken)
        try container.encodeIfPresent(idToken, forKey: .idToken)
        try container.encode(tokenType, forKey: .tokenType)
        try container.encodeIfPresent(scope, forKey: .scope)
        try container.encodeIfPresent(expiresAt, forKey: .expiresAt)
        try container.encode(oauthClientKey, forKey: .oauthClientKey)
        try container.encodeIfPresent(preSwitchLiveExpiresAt, forKey: .preSwitchLiveExpiresAt)
        if !seenLiveTokens.isEmpty {
            try container.encode(seenLiveTokens, forKey: .seenLiveTokens)
        }
    }

    public func containsSeenLiveAccessTokenDigest(_ digest: String) -> Bool {
        guard !digest.isEmpty else { return false }
        return seenLiveTokens.contains { $0.digest == digest }
    }

    public var description: String {
        let idTokenDisplay = idToken == nil ? "nil" : "<REDACTED>"
        let expiresDisplay = expiresAt.map { "\($0)" } ?? "nil"
        return "AntigravityOAuthCredentials(accessToken: <REDACTED>, refreshToken: <REDACTED>, idToken: \(idTokenDisplay), tokenType: \(tokenType), scope: \(scope ?? "nil"), expiresAt: \(expiresDisplay), oauthClientKey: \(oauthClientKey))"
    }

    public var debugDescription: String {
        description
    }
}

public enum AccountCredentials: Codable, Equatable, Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    case claude(ClaudeOAuthCredentials)
    case codex(CodexAuthCredentials)
    case antigravity(AntigravityOAuthCredentials)
    case antigravityOAuthClient(AntigravityOAuthClientConfig)

    public var description: String {
        switch self {
        case .claude(let credentials):
            return "AccountCredentials.claude(\(credentials.description))"
        case .codex(let credentials):
            return "AccountCredentials.codex(\(credentials.description))"
        case .antigravity(let credentials):
            return "AccountCredentials.antigravity(\(credentials.description))"
        case .antigravityOAuthClient(let config):
            return "AccountCredentials.antigravityOAuthClient(\(config.description))"
        }
    }

    public var debugDescription: String {
        description
    }
}

// MARK: - Errors

/// Errors thrown by Keychain storage and the shared `/usr/bin/security -i` bridge.
/// Never stores secret plaintext, hex payloads, or raw command buffers in associated values.
public enum KeychainStoreError: Error, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    case invalidIdentifier(field: String)
    case encodingFailed
    case decodingFailed
    case unexpectedDataFormat
    case osStatus(operation: String, status: Int32)
    case subprocessLaunchFailed(operation: String)
    case subprocessFailed(operation: String, exitCode: Int32, timedOut: Bool)
    case rollbackFailed(operation: String, primaryExitCode: Int32, rollbackExitCode: Int32)

    public var description: String {
        switch self {
        case .invalidIdentifier(let field):
            return "KeychainStoreError.invalidIdentifier(field: \(field))"
        case .encodingFailed:
            return "KeychainStoreError.encodingFailed"
        case .decodingFailed:
            return "KeychainStoreError.decodingFailed"
        case .unexpectedDataFormat:
            return "KeychainStoreError.unexpectedDataFormat"
        case .osStatus(let operation, let status):
            return "KeychainStoreError.osStatus(operation: \(operation), status: \(status))"
        case .subprocessLaunchFailed(let operation):
            return "KeychainStoreError.subprocessLaunchFailed(operation: \(operation))"
        case .subprocessFailed(let operation, let exitCode, let timedOut):
            return "KeychainStoreError.subprocessFailed(operation: \(operation), exitCode: \(exitCode), timedOut: \(timedOut))"
        case .rollbackFailed(let operation, let primaryExitCode, let rollbackExitCode):
            return "KeychainStoreError.rollbackFailed(operation: \(operation), primaryExitCode: \(primaryExitCode), rollbackExitCode: \(rollbackExitCode))"
        }
    }

    public var debugDescription: String {
        description
    }
}

// MARK: - KeychainStoring Protocol & Default Extensions

public protocol KeychainStoring: Sendable {
    func readData(service: String, account: String) async throws -> Data?
    func writeData(_ data: Data, service: String, account: String) async throws
    func deleteData(service: String, account: String) async throws
}

public extension KeychainStoring {
    func readCredentials(slotID: String) async throws -> AccountCredentials? {
        try KeychainIdentifierValidator.validate(value: slotID, field: "slotID")
        guard let data = try await readData(service: TurnaKeychainConstants.ownService, account: slotID) else {
            return nil
        }
        let decoder = JSONDecoder()
        do {
            return try decoder.decode(AccountCredentials.self, from: data)
        } catch {
            throw KeychainStoreError.decodingFailed
        }
    }

    func writeCredentials(_ credentials: AccountCredentials, slotID: String) async throws {
        try KeychainIdentifierValidator.validate(value: slotID, field: "slotID")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(credentials)
        } catch {
            throw KeychainStoreError.encodingFailed
        }
        try await writeData(data, service: TurnaKeychainConstants.ownService, account: slotID)
    }

    func deleteCredentials(slotID: String) async throws {
        try KeychainIdentifierValidator.validate(value: slotID, field: "slotID")
        try await deleteData(service: TurnaKeychainConstants.ownService, account: slotID)
    }
}

// MARK: - Identifier Validation

private enum KeychainIdentifierValidator {
    static func validate(service: String, account: String) throws {
        try validate(value: service, field: "service")
        try validate(value: account, field: "account")
    }

    static func validate(value: String, field: String) throws {
        guard !value.isEmpty else {
            throw KeychainStoreError.invalidIdentifier(field: field)
        }
        for scalar in value.unicodeScalars {
            if scalar == "\0" || scalar == "\n" || scalar == "\r" {
                throw KeychainStoreError.invalidIdentifier(field: field)
            }
        }
    }
}

// MARK: - InMemoryKeychainStore

/// Deterministic in-memory Keychain implementation for headless unit testing without OS prompts.
public actor InMemoryKeychainStore: KeychainStoring {
    private struct Key: Hashable, Sendable {
        let service: String
        let account: String
    }

    private var storage: [Key: Data]

    public init(initialEntries: [String: [String: Data]] = [:]) {
        var map: [Key: Data] = [:]
        for (service, accounts) in initialEntries {
            for (account, data) in accounts {
                map[Key(service: service, account: account)] = data
            }
        }
        self.storage = map
    }

    public func readData(service: String, account: String) async throws -> Data? {
        try KeychainIdentifierValidator.validate(service: service, account: account)
        return storage[Key(service: service, account: account)]
    }

    public func writeData(_ data: Data, service: String, account: String) async throws {
        try KeychainIdentifierValidator.validate(service: service, account: account)
        storage[Key(service: service, account: account)] = data
    }

    public func deleteData(service: String, account: String) async throws {
        try KeychainIdentifierValidator.validate(service: service, account: account)
        storage.removeValue(forKey: Key(service: service, account: account))
    }

    public func listAccounts(forService service: String) async throws -> [String] {
        try KeychainIdentifierValidator.validate(value: service, field: "service")
        return storage.keys
            .filter { $0.service == service }
            .map(\.account)
            .sorted()
    }

    public func removeAll() {
        storage.removeAll()
    }
}

// MARK: - SystemKeychainStore

/// Security.framework Keychain store for Turna's own credential vault (`io.github.elijah7x.Turna`).
public struct SystemKeychainStore: KeychainStoring {
    public init() {}

    public func readData(service: String, account: String) async throws -> Data? {
        try KeychainIdentifierValidator.validate(service: service, account: account)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true,
        ]

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else {
                throw KeychainStoreError.unexpectedDataFormat
            }
            return data
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainStoreError.osStatus(operation: "SecItemCopyMatching", status: status)
        }
    }

    public func writeData(_ data: Data, service: String, account: String) async throws {
        try KeychainIdentifierValidator.validate(service: service, account: account)

        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data,
        ]

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return
        }

        if addStatus == errSecDuplicateItem {
            let matchQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ]
            let attributesToUpdate: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]
            let updateStatus = SecItemUpdate(matchQuery as CFDictionary, attributesToUpdate as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw KeychainStoreError.osStatus(operation: "SecItemUpdate", status: updateStatus)
            }
            return
        }

        throw KeychainStoreError.osStatus(operation: "SecItemAdd", status: addStatus)
    }

    public func deleteData(service: String, account: String) async throws {
        try KeychainIdentifierValidator.validate(service: service, account: account)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]

        let status = SecItemDelete(query as CFDictionary)
        switch status {
        case errSecSuccess, errSecItemNotFound:
            return
        default:
            throw KeychainStoreError.osStatus(operation: "SecItemDelete", status: status)
        }
    }
}

// MARK: - SharedKeychainBridge

/// Thread-safe in-memory emergency backup buffer retaining deleted shared Keychain items
/// if a rollback restore fails (e.g. during cancellation or transient Keychain lock).
private final class SharedKeychainRecoveryVault: @unchecked Sendable {
    private struct SlotKey: Hashable {
        let service: String
        let account: String
    }

    private let lock = NSLock()
    private var entries: [SlotKey: Data] = [:]

    func store(_ data: Data, service: String, account: String) {
        lock.withLock {
            entries[SlotKey(service: service, account: account)] = data
        }
    }

    func load(service: String, account: String) -> Data? {
        lock.withLock {
            entries[SlotKey(service: service, account: account)]
        }
    }

    func clear(service: String, account: String) {
        lock.withLock {
            _ = entries.removeValue(forKey: SlotKey(service: service, account: account))
        }
    }
}

/// Accesses cross-tool shared Keychain entries without ever exposing secret bytes in process `argv`.
///
/// Security invariants:
/// - Subprocess calls use `executablePath = "/usr/bin/security"` with `arguments = ["-i"]` ONLY (stdin pipe).
/// - Commands `<= 3_900` UTF-8 bytes use interactive stdin: `-X "<HEX>"` when hex fits, or `-w "<ESCAPED_UTF8>"`
///   for printable non-control UTF-8 payloads (e.g. 2.0–3.8KB `go-keyring-base64:` tokens) so macOS Keychain items
///   keep the `apple-tool:` XARA partition expected by `/usr/bin/security` and `go-keyring`.
/// - Payloads that cannot fit in `3_900` bytes (exceeding macOS `security -i`'s 4KB line buffer) or contain
///   control bytes write directly in-process via `Security.framework` (`SecItemUpdate` / `SecItemAdd` with
///   `dlsym`-resolved ACLs) so secrets never appear in `argv`.
public struct SharedKeychainBridge: Sendable {
    public typealias LargeSecretWriter = @Sendable (
        _ secretData: Data,
        _ service: String,
        _ account: String,
        _ allowAllApplications: Bool
    ) async throws -> Void

    public static let securityExecutablePath = "/usr/bin/security"
    public static let securityArguments = ["-i"]

    private static let itemNotFoundExitCode: Int32 = 44
    private static let dumpMaxOutputBytes = 8 * 1_048_576
    private static let maxInteractiveCommandBytes = 3_900
    private static let interactivePromptTimeoutFloorSeconds: TimeInterval = 45.0

    private let subprocessRunner: any SubprocessRunning
    private let timeoutSeconds: TimeInterval
    private let largeSecretWriter: LargeSecretWriter
    private let recoveryVault = SharedKeychainRecoveryVault()

    public init(
        subprocessRunner: any SubprocessRunning = SubprocessRunner(),
        timeoutSeconds: TimeInterval = 8.0,
        largeSecretWriter: LargeSecretWriter? = nil
    ) {
        self.subprocessRunner = subprocessRunner
        self.timeoutSeconds = timeoutSeconds
        self.largeSecretWriter = largeSecretWriter ?? { data, service, account, allowAll in
            try Self.writeLargeSecretInProcess(
                data,
                service: service,
                account: account,
                allowAllApplications: allowAll
            )
        }
    }

    /// Returns any retained emergency backup for `(service, account)` after a failed rollback restore.
    public func recoverableBackup(service: String, account: String) -> Data? {
        recoveryVault.load(service: service, account: account)
    }

    public func readSecret(
        service: String,
        account: String,
        allowInteractivePrompt: Bool = false
    ) async throws -> Data? {
        try KeychainIdentifierValidator.validate(service: service, account: account)

        let escapedService = Self.escapeInteractiveArgument(service)
        let escapedAccount = Self.escapeInteractiveArgument(account)
        let command = "find-generic-password -w -s \"\(escapedService)\" -a \"\(escapedAccount)\"\n"
        let effectiveTimeout = allowInteractivePrompt
            ? max(timeoutSeconds, Self.interactivePromptTimeoutFloorSeconds)
            : timeoutSeconds

        let result = try await runSecurityInteractive(
            command: command,
            operation: "find-generic-password",
            timeoutSeconds: effectiveTimeout
        )
        if result.timedOut {
            throw KeychainStoreError.subprocessFailed(
                operation: "find-generic-password",
                exitCode: result.exitCode,
                timedOut: true
            )
        }

        if Self.isItemNotFound(result) {
            return recoveryVault.load(service: service, account: account)
        }

        guard result.exitCode == 0 else {
            throw KeychainStoreError.subprocessFailed(
                operation: "find-generic-password",
                exitCode: result.exitCode,
                timedOut: false
            )
        }

        let trimmed = Self.trimSingleTrailingNewline(result.stdout)
        return Self.decodeSecurityReadOutput(trimmed)
    }

    public func writeSecret(
        _ secretData: Data,
        service: String,
        account: String,
        allowAllApplications: Bool = false
    ) async throws {
        try await writeSecret(
            secretData,
            service: service,
            account: account,
            allowAllApplications: allowAllApplications,
            skipLiveBackupRead: false,
            rollbackBackupData: nil
        )
    }

    public func writeSecret(
        _ secretData: Data,
        service: String,
        account: String,
        allowAllApplications: Bool,
        skipLiveBackupRead: Bool,
        rollbackBackupData: Data?
    ) async throws {
        try KeychainIdentifierValidator.validate(service: service, account: account)

        let escapedService = Self.escapeInteractiveArgument(service)
        let escapedAccount = Self.escapeInteractiveArgument(account)

        if !allowAllApplications {
            guard let command = Self.makeInteractiveAddCommand(
                secretData: secretData,
                escapedService: escapedService,
                escapedAccount: escapedAccount,
                allowAllApplications: false
            ) else {
                try await largeSecretWriter(secretData, service, account, false)
                recoveryVault.clear(service: service, account: account)
                return
            }

            let result = try await runSecurityInteractive(command: command, operation: "add-generic-password")
            guard !result.timedOut, result.exitCode == 0 else {
                throw KeychainStoreError.subprocessFailed(
                    operation: "add-generic-password",
                    exitCode: result.exitCode,
                    timedOut: result.timedOut
                )
            }
            recoveryVault.clear(service: service, account: account)
            return
        }

        // For shared entries requiring `-A` (e.g. Antigravity `gemini/antigravity`),
        // back up the previous item in memory (skipping live Keychain decryption when `skipLiveBackupRead` is set
        // and falling back to caller-supplied `rollbackBackupData` or any retained recovery snapshot),
        // delete to reset stale ACLs, then add with `-A`.
        let previousBackup: Data?
        if skipLiveBackupRead {
            previousBackup = rollbackBackupData ?? recoveryVault.load(service: service, account: account)
        } else {
            let liveBackup = try await readSecret(service: service, account: account)
            previousBackup = liveBackup ?? rollbackBackupData ?? recoveryVault.load(service: service, account: account)
        }
        if let previousBackup {
            recoveryVault.store(previousBackup, service: service, account: account)
        }
        try await deleteSecret(service: service, account: account)

        do {
            guard let addCommand = Self.makeInteractiveAddCommand(
                secretData: secretData,
                escapedService: escapedService,
                escapedAccount: escapedAccount,
                allowAllApplications: true
            ) else {
                try await largeSecretWriter(secretData, service, account, true)
                recoveryVault.clear(service: service, account: account)
                return
            }

            let addResult = try await runSecurityInteractive(command: addCommand, operation: "add-generic-password")
            if !addResult.timedOut, addResult.exitCode == 0 {
                recoveryVault.clear(service: service, account: account)
                return
            }

            let primaryError = KeychainStoreError.subprocessFailed(
                operation: "add-generic-password",
                exitCode: addResult.exitCode,
                timedOut: addResult.timedOut
            )
            try await restoreBackupIfNeeded(
                previousBackup,
                service: service,
                account: account,
                escapedService: escapedService,
                escapedAccount: escapedAccount,
                primaryExitCode: addResult.exitCode
            )
            throw primaryError
        } catch is CancellationError {
            if let previousBackup {
                let rollbackOutcome: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                    do {
                        try await self.restoreBackupIfNeeded(
                            previousBackup,
                            service: service,
                            account: account,
                            escapedService: escapedService,
                            escapedAccount: escapedAccount,
                            primaryExitCode: -1
                        )
                        return .success(())
                    } catch {
                        return .failure(error)
                    }
                }.value
                if case let .failure(rollbackError) = rollbackOutcome {
                    throw rollbackError
                }
            }
            throw CancellationError()
        } catch let error as KeychainStoreError {
            if case .rollbackFailed = error {
                throw error
            }
            switch error {
            case .subprocessLaunchFailed, .osStatus:
                try await restoreBackupIfNeeded(
                    previousBackup,
                    service: service,
                    account: account,
                    escapedService: escapedService,
                    escapedAccount: escapedAccount,
                    primaryExitCode: -1
                )
            default:
                break
            }
            throw error
        } catch {
            try await restoreBackupIfNeeded(
                previousBackup,
                service: service,
                account: account,
                escapedService: escapedService,
                escapedAccount: escapedAccount,
                primaryExitCode: -1
            )
            throw KeychainStoreError.subprocessLaunchFailed(operation: "add-generic-password")
        }
    }

    public func deleteSecret(service: String, account: String) async throws {
        try KeychainIdentifierValidator.validate(service: service, account: account)

        let escapedService = Self.escapeInteractiveArgument(service)
        let escapedAccount = Self.escapeInteractiveArgument(account)
        let command = "delete-generic-password -s \"\(escapedService)\" -a \"\(escapedAccount)\"\n"

        let result = try await runSecurityInteractive(command: command, operation: "delete-generic-password")
        if result.timedOut {
            throw KeychainStoreError.subprocessFailed(
                operation: "delete-generic-password",
                exitCode: result.exitCode,
                timedOut: true
            )
        }

        if result.exitCode == 0 || Self.isItemNotFound(result) {
            return
        }

        throw KeychainStoreError.subprocessFailed(
            operation: "delete-generic-password",
            exitCode: result.exitCode,
            timedOut: false
        )
    }

    /// Lists unique generic-password account names belonging to `service` without decrypting any secrets.
    public func listAccountNames(
        forService service: String,
        allowInteractivePrompt: Bool = false
    ) async throws -> [String] {
        try KeychainIdentifierValidator.validate(value: service, field: "service")

        let effectiveTimeout = allowInteractivePrompt
            ? max(timeoutSeconds, Self.interactivePromptTimeoutFloorSeconds)
            : timeoutSeconds

        // `dump-keychain` without `-d` outputs item metadata only (zero secret values).
        let result = try await runSecurityInteractive(
            command: "dump-keychain\n",
            operation: "dump-keychain",
            maxOutputBytes: Self.dumpMaxOutputBytes,
            timeoutSeconds: effectiveTimeout
        )
        guard !result.timedOut, result.exitCode == 0 else {
            throw KeychainStoreError.subprocessFailed(
                operation: "dump-keychain",
                exitCode: result.exitCode,
                timedOut: result.timedOut
            )
        }

        let output = String(decoding: result.stdout, as: UTF8.self)
        return Self.parseDumpKeychainAccounts(output, matchingService: service)
    }

    // MARK: - Private Helpers

    private func restoreBackupIfNeeded(
        _ backup: Data?,
        service: String,
        account: String,
        escapedService: String,
        escapedAccount: String,
        primaryExitCode: Int32
    ) async throws {
        guard let backup else { return }

        recoveryVault.store(backup, service: service, account: account)

        // Best-effort delete first so `add-generic-password -A` (without `-U`) cleanly restores the item & ACL.
        try? await deleteSecret(service: service, account: account)

        do {
            guard let rollbackCommand = Self.makeInteractiveAddCommand(
                secretData: backup,
                escapedService: escapedService,
                escapedAccount: escapedAccount,
                allowAllApplications: true
            ) else {
                try await largeSecretWriter(backup, service, account, true)
                recoveryVault.clear(service: service, account: account)
                return
            }

            let rollbackResult = try await runSecurityInteractive(
                command: rollbackCommand,
                operation: "add-generic-password-rollback"
            )
            if rollbackResult.timedOut || rollbackResult.exitCode != 0 {
                throw KeychainStoreError.rollbackFailed(
                    operation: "add-generic-password",
                    primaryExitCode: primaryExitCode,
                    rollbackExitCode: rollbackResult.exitCode
                )
            }
            recoveryVault.clear(service: service, account: account)
        } catch let error as KeychainStoreError {
            if case .rollbackFailed = error {
                throw error
            }
            throw KeychainStoreError.rollbackFailed(
                operation: "add-generic-password",
                primaryExitCode: primaryExitCode,
                rollbackExitCode: -1
            )
        } catch {
            throw KeychainStoreError.rollbackFailed(
                operation: "add-generic-password",
                primaryExitCode: primaryExitCode,
                rollbackExitCode: -1
            )
        }
    }

    private static func writeLargeSecretInProcess(
        _ secretData: Data,
        service: String,
        account: String,
        allowAllApplications: Bool
    ) throws {
        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]

        if !allowAllApplications {
            let updateStatus = SecItemUpdate(
                matchQuery as CFDictionary,
                [kSecValueData as String: secretData] as CFDictionary
            )
            if updateStatus == errSecSuccess {
                return
            }
            if updateStatus != errSecItemNotFound {
                throw KeychainStoreError.osStatus(operation: "SecItemUpdate", status: updateStatus)
            }
        } else {
            _ = SecItemDelete(matchQuery as CFDictionary)
        }

        let access = try DynamicLegacySecAccess.makeAccess(
            descriptor: service,
            allowAllApplications: allowAllApplications
        )
        var addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: service,
            kSecValueData as String: secretData,
        ]
        if let access {
            addQuery[kSecAttrAccess as String] = access
        }

        var addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            _ = SecItemDelete(matchQuery as CFDictionary)
            addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        }
        guard addStatus == errSecSuccess else {
            throw KeychainStoreError.osStatus(operation: "SecItemAdd", status: addStatus)
        }
    }

    private enum DynamicLegacySecAccess {
        private typealias TrustedAppCreateFn = @convention(c) (
            UnsafePointer<CChar>?,
            UnsafeMutablePointer<Unmanaged<SecTrustedApplication>?>
        ) -> OSStatus

        private typealias AccessCreateFn = @convention(c) (
            CFString,
            CFArray?,
            UnsafeMutablePointer<Unmanaged<SecAccess>?>
        ) -> OSStatus

        private typealias CopyMatchingACLListFn = @convention(c) (
            SecAccess,
            CFTypeRef
        ) -> Unmanaged<CFArray>?

        private typealias ACLSetContentsFn = @convention(c) (
            SecACL,
            CFArray?,
            CFString,
            SecKeychainPromptSelector
        ) -> OSStatus

        static func makeAccess(descriptor: String, allowAllApplications: Bool) throws -> SecAccess? {
            guard let handle = Darwin.dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY) else {
                return nil
            }
            defer { Darwin.dlclose(handle) }

            guard let accessCreateSym = Darwin.dlsym(handle, "SecAccessCreate") else {
                return nil
            }
            let accessCreate = unsafeBitCast(accessCreateSym, to: AccessCreateFn.self)

            if allowAllApplications {
                var unmanagedAccess: Unmanaged<SecAccess>?
                let createStatus = accessCreate(descriptor as CFString, [] as CFArray, &unmanagedAccess)
                guard createStatus == errSecSuccess, let access = unmanagedAccess?.takeRetainedValue() else {
                    throw KeychainStoreError.osStatus(operation: "SecAccessCreate", status: createStatus)
                }
                if let copySym = Darwin.dlsym(handle, "SecAccessCopyMatchingACLList"),
                   let setSym = Darwin.dlsym(handle, "SecACLSetContents")
                {
                    let copyACLs = unsafeBitCast(copySym, to: CopyMatchingACLListFn.self)
                    let setContents = unsafeBitCast(setSym, to: ACLSetContentsFn.self)
                    if let aclArray = copyACLs(access, kSecACLAuthorizationDecrypt)?.takeRetainedValue() as? [SecACL] {
                        for acl in aclArray {
                            let setStatus = setContents(acl, nil, descriptor as CFString, SecKeychainPromptSelector())
                            guard setStatus == errSecSuccess else {
                                throw KeychainStoreError.osStatus(operation: "SecACLSetContents", status: setStatus)
                            }
                        }
                    }
                }
                return access
            }

            var trustedApps: [SecTrustedApplication] = []
            if let trustedSym = Darwin.dlsym(handle, "SecTrustedApplicationCreateFromPath") {
                let createTrusted = unsafeBitCast(trustedSym, to: TrustedAppCreateFn.self)
                var selfRef: Unmanaged<SecTrustedApplication>?
                if createTrusted(nil, &selfRef) == errSecSuccess, let app = selfRef?.takeRetainedValue() {
                    trustedApps.append(app)
                }
                let basePaths = [
                    "/usr/bin/security",
                    "/opt/homebrew/bin/claude",
                    "/usr/local/bin/claude",
                    FileManager.default.homeDirectoryForCurrentUser
                        .appendingPathComponent(".local/bin/claude")
                        .path,
                ]
                var trustedPaths: [String] = []
                var seenPaths: Set<String> = []
                for path in basePaths {
                    if seenPaths.insert(path).inserted {
                        trustedPaths.append(path)
                    }
                    let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                    if !resolvedPath.isEmpty, seenPaths.insert(resolvedPath).inserted {
                        trustedPaths.append(resolvedPath)
                    }
                }
                for toolPath in trustedPaths {
                    var toolRef: Unmanaged<SecTrustedApplication>?
                    let status = toolPath.withCString { createTrusted($0, &toolRef) }
                    if status == errSecSuccess, let app = toolRef?.takeRetainedValue() {
                        trustedApps.append(app)
                    }
                }
            }

            var unmanagedAccess: Unmanaged<SecAccess>?
            let createStatus = accessCreate(
                descriptor as CFString,
                trustedApps.isEmpty ? nil : (trustedApps as CFArray),
                &unmanagedAccess
            )
            guard createStatus == errSecSuccess, let access = unmanagedAccess?.takeRetainedValue() else {
                throw KeychainStoreError.osStatus(operation: "SecAccessCreate", status: createStatus)
            }
            return access
        }
    }

    private func runSecurityInteractive(
        command: String,
        operation: String,
        maxOutputBytes: Int = 1_048_576,
        timeoutSeconds overrideTimeoutSeconds: TimeInterval? = nil
    ) async throws -> SubprocessResult {
        let request = SubprocessRequest(
            executablePath: Self.securityExecutablePath,
            arguments: Self.securityArguments,
            environment: nil,
            workingDirectoryPath: nil,
            stdinData: Data(command.utf8),
            timeoutSeconds: overrideTimeoutSeconds ?? timeoutSeconds,
            maxOutputBytes: maxOutputBytes
        )

        do {
            return try await subprocessRunner.run(request)
        } catch {
            if error is CancellationError {
                throw error
            }
            if let keychainError = error as? KeychainStoreError {
                throw keychainError
            }
            throw KeychainStoreError.subprocessLaunchFailed(operation: operation)
        }
    }

    /// Returns `true` when `secretData` can be written via `/usr/bin/security -i` (preserving `apple-tool:` XARA partition)
    /// without falling back to in-process `SecItemAdd`.
    public static func canWriteViaSecurityInteractive(
        _ secretData: Data,
        service: String,
        account: String,
        allowAllApplications: Bool
    ) -> Bool {
        guard (try? KeychainIdentifierValidator.validate(service: service, account: account)) != nil else {
            return false
        }
        let escapedService = escapeInteractiveArgument(service)
        let escapedAccount = escapeInteractiveArgument(account)
        return makeInteractiveAddCommand(
            secretData: secretData,
            escapedService: escapedService,
            escapedAccount: escapedAccount,
            allowAllApplications: allowAllApplications
        ) != nil
    }

    private static func makeInteractiveAddCommand(
        secretData: Data,
        escapedService: String,
        escapedAccount: String,
        allowAllApplications: Bool
    ) -> String? {
        let flag = allowAllApplications ? "-A" : "-U"
        let hexCommand = "add-generic-password \(flag) -s \"\(escapedService)\" -a \"\(escapedAccount)\" -X \"\(hexEncode(secretData))\"\n"
        if hexCommand.utf8.count <= maxInteractiveCommandBytes {
            return hexCommand
        }

        // Preserve `/usr/bin/security -i` (and its `apple-tool:` XARA partition) for 2.0–3.8KB
        // printable UTF-8 payloads (e.g. `go-keyring-base64:` tokens) via `-w`, rejecting control
        // bytes (`< 0x20` or `0x7F`) that could disrupt `security -i` readline tokenization.
        guard !secretData.contains(where: { $0 < 0x20 || $0 == 0x7F }),
              let plainSecret = String(data: secretData, encoding: .utf8)
        else {
            return nil
        }

        let escapedSecret = escapeInteractiveArgument(plainSecret)
        let plainCommand = "add-generic-password \(flag) -s \"\(escapedService)\" -a \"\(escapedAccount)\" -w \"\(escapedSecret)\"\n"
        guard plainCommand.utf8.count <= maxInteractiveCommandBytes else {
            return nil
        }
        return plainCommand
    }

    private static func escapeInteractiveArgument(_ value: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(value.count)
        for char in value {
            switch char {
            case "\\":
                escaped.append("\\\\")
            case "\"":
                escaped.append("\\\"")
            default:
                escaped.append(char)
            }
        }
        return escaped
    }

    private static func isItemNotFound(_ result: SubprocessResult) -> Bool {
        if result.exitCode == itemNotFoundExitCode {
            return true
        }
        guard !result.stderr.isEmpty else {
            return false
        }
        let stderrLower = String(decoding: result.stderr, as: UTF8.self).lowercased()
        let matchesNotFoundMessage =
            stderrLower.contains("could not be found in the keychain")
            || stderrLower.contains("item could not be found")
            || stderrLower.contains("errsecitemnotfound")
            || stderrLower.contains("-25300")
        if matchesNotFoundMessage {
            return result.exitCode != 0 || result.stdout.isEmpty
        }
        return false
    }

    private static func trimSingleTrailingNewline(_ data: Data) -> Data {
        guard data.last == 0x0A else {
            return data
        }
        let withoutLF = data.dropLast()
        if withoutLF.last == 0x0D {
            return Data(withoutLF.dropLast())
        }
        return Data(withoutLF)
    }

    private static func decodeSecurityReadOutput(_ trimmed: Data) -> Data {
        guard !trimmed.isEmpty else {
            return trimmed
        }

        // Explicit `0x` / `0X` prefix always signals hex output.
        if trimmed.count >= 4,
           trimmed[trimmed.startIndex] == 0x30,
           (trimmed[trimmed.index(after: trimmed.startIndex)] == 0x78
            || trimmed[trimmed.index(after: trimmed.startIndex)] == 0x58)
        {
            let body = trimmed.dropFirst(2)
            if let decoded = hexDecode(body) {
                return decoded
            }
        }

        // macOS `security find-generic-password -w` automatically hex-encodes payloads containing
        // non-printable bytes (e.g. `\n`, `\t`, NUL) or non-ASCII UTF-8 bytes.
        if let decoded = hexDecode(trimmed),
           String(data: decoded, encoding: .utf8) != nil,
           containsByteRequiringSecurityHex(decoded) || looksLikeJSONContainer(decoded)
        {
            return decoded
        }

        return trimmed
    }

    private static func containsByteRequiringSecurityHex(_ data: Data) -> Bool {
        data.contains { byte in
            byte < 0x20 || byte >= 0x7F
        }
    }

    private static func looksLikeJSONContainer(_ data: Data) -> Bool {
        guard let first = data.first(where: { !isASCIIWhitespace($0) }),
              let last = data.last(where: { !isASCIIWhitespace($0) })
        else {
            return false
        }
        return (first == 0x7B && last == 0x7D) || (first == 0x5B && last == 0x5D)
    }

    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    internal static func hexEncode(_ data: Data) -> String {
        let hexAlphabet: [UInt8] = Array("0123456789abcdef".utf8)
        var encoded = [UInt8]()
        encoded.reserveCapacity(data.count * 2)
        for byte in data {
            encoded.append(hexAlphabet[Int(byte >> 4)])
            encoded.append(hexAlphabet[Int(byte & 0x0F)])
        }
        return String(decoding: encoded, as: UTF8.self)
    }

    internal static func hexDecode<C: Collection>(_ bytes: C) -> Data? where C.Element == UInt8 {
        let count = bytes.count
        guard count >= 2, count.isMultiple(of: 2) else {
            return nil
        }

        var output = Data()
        output.reserveCapacity(count / 2)

        var index = bytes.startIndex
        while index < bytes.endIndex {
            let nextIndex = bytes.index(after: index)
            guard let high = hexNibble(bytes[index]),
                  let low = hexNibble(bytes[nextIndex])
            else {
                return nil
            }
            output.append((high << 4) | low)
            index = bytes.index(after: nextIndex)
        }
        return output
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39:
            return byte - 0x30
        case 0x61...0x66:
            return byte - 0x61 + 10
        case 0x41...0x46:
            return byte - 0x41 + 10
        default:
            return nil
        }
    }

    private static func parseDumpKeychainAccounts(_ output: String, matchingService service: String) -> [String] {
        var matchedAccounts: Set<String> = []
        var currentClass: String?
        var currentService: String?
        var currentAccount: String?

        func flushCurrentItem() {
            if currentClass == "genp",
               currentService == service,
               let account = currentAccount,
               !account.isEmpty
            {
                matchedAccounts.insert(account)
            }
            currentClass = nil
            currentService = nil
            currentAccount = nil
        }

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("keychain:") {
                flushCurrentItem()
            } else if trimmed.hasPrefix("class:") {
                if currentClass != nil {
                    flushCurrentItem()
                }
                let valuePart = trimmed.dropFirst("class:".count).trimmingCharacters(in: .whitespaces)
                currentClass = parseDumpAttributeValue(Substring(valuePart))
            } else if trimmed.hasPrefix("\"svce\"<blob>=") {
                let valuePart = trimmed.dropFirst("\"svce\"<blob>=".count)
                currentService = parseDumpAttributeValue(valuePart)
            } else if trimmed.hasPrefix("\"acct\"<blob>=") {
                let valuePart = trimmed.dropFirst("\"acct\"<blob>=".count)
                currentAccount = parseDumpAttributeValue(valuePart)
            }
        }
        flushCurrentItem()

        return matchedAccounts.sorted()
    }

    private static func parseDumpAttributeValue(_ rawValue: Substring) -> String? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != "<NULL>" else {
            return nil
        }

        if trimmed.hasPrefix("\"") {
            return parseQuotedDumpString(Substring(trimmed))
        }

        if trimmed.hasPrefix("0x") || trimmed.hasPrefix("0X") {
            let hexPart = trimmed.dropFirst(2).prefix { byteChar in
                byteChar.asciiValue.flatMap(hexNibble) != nil
            }
            if let decoded = hexDecode(Array(hexPart.utf8)) {
                let cleanData = decoded.last == 0x00 ? Data(decoded.dropLast()) : decoded
                if let text = String(data: cleanData, encoding: .utf8) {
                    return text
                }
            }
            if let quoteStart = trimmed.firstIndex(of: "\"") {
                return parseQuotedDumpString(trimmed[quoteStart...])
            }
        }

        return trimmed
    }

    private static func parseQuotedDumpString(_ quoted: Substring) -> String? {
        guard quoted.first == "\"" else {
            return nil
        }

        var result = ""
        var index = quoted.index(after: quoted.startIndex)
        while index < quoted.endIndex {
            let ch = quoted[index]
            if ch == "\"" {
                return result
            }
            if ch == "\\" {
                let next = quoted.index(after: index)
                guard next < quoted.endIndex else {
                    break
                }
                let escaped = quoted[next]
                switch escaped {
                case "\\", "\"":
                    result.append(escaped)
                    index = quoted.index(after: next)
                case "n":
                    result.append("\n")
                    index = quoted.index(after: next)
                case "r":
                    result.append("\r")
                    index = quoted.index(after: next)
                case "t":
                    result.append("\t")
                    index = quoted.index(after: next)
                default:
                    result.append(escaped)
                    index = quoted.index(after: next)
                }
            } else {
                result.append(ch)
                index = quoted.index(after: index)
            }
        }
        return result
    }
}
