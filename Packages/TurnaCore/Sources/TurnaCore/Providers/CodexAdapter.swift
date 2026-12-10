import Darwin
import Foundation

// MARK: - Constants & Configuration

public enum CodexAdapterConstants: Sendable {
    public static let oauthTokenEndpoint = URL(string: "https://auth.openai.com/oauth/token")!
    public static let whamUsageEndpoint = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
    public static let whamResetCreditsEndpoint = URL(string: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits")!
    public static let subscriptionsEndpoint = URL(string: "https://chatgpt.com/backend-api/subscriptions")!
    public static let defaultOAuthClientID = "app_EMoamEEZ73f0CkXaXp7hrann"
    public static let directHTTPUserAgent = "Turna/1.0"
    public static let codexAppBundleID = "com.openai.codex"
    public static let codexAppPath = "/Applications/Codex.app"

    public static let subscriptionCacheTTLSeconds: TimeInterval = 21_600.0
    public static let directHTTPPreRefreshThresholdSeconds: TimeInterval = 300.0
    public static let preExpiryFreshenThresholdSeconds: TimeInterval = 600.0
    public static let resetCreditWindowSeconds: TimeInterval = 600.0
    public static let resetCreditMinUsedPercent: Double = 20.0
    public static let resetCreditsTimeoutSeconds: TimeInterval = 4.0
    public static let defaultRPCTimeoutSeconds: TimeInterval = 15.0
    public static let defaultLoginTimeoutSeconds: TimeInterval = 300.0
    public static let defaultOrphanProbeMaxAgeSeconds: TimeInterval = 3_600.0
    public static let defaultDesktopTerminateTimeoutSeconds: TimeInterval = 20.0
    public static let defaultDesktopPollIntervalSeconds: TimeInterval = 0.2
    public static let defaultClientVersion = "1.0.0"
    public static let maxStderrRingBytes = 65_536
    public static let maxStdoutLineBufferBytes = 2 * 1_048_576
}

// MARK: - Sendable JSON Value & RPC Types

public enum JSONValue: Codable, Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let intVal = try? container.decode(Int64.self) {
            self = .number(Double(intVal))
        } else if let doubleVal = try? container.decode(Double.self) {
            self = .number(doubleVal)
        } else if let str = try? container.decode(String.self) {
            self = .string(str)
        } else if let arr = try? container.decode([JSONValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: JSONValue].self) {
            self = .object(obj)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case let .bool(value):
            try container.encode(value)
        case let .number(value):
            if value.isFinite && value.rounded(.towardZero) == value && value >= -9_007_199_254_740_992.0 && value <= 9_007_199_254_740_992.0 {
                try container.encode(Int64(value))
            } else {
                try container.encode(value)
            }
        case let .string(value):
            try container.encode(value)
        case let .array(value):
            try container.encode(value)
        case let .object(value):
            try container.encode(value)
        }
    }

    public var objectValue: [String: JSONValue]? {
        if case let .object(dict) = self { return dict }
        return nil
    }

    public var stringValue: String? {
        if case let .string(str) = self { return str }
        return nil
    }

    public var boolValue: Bool? {
        if case let .bool(val) = self { return val }
        return nil
    }

    public var doubleValue: Double? {
        switch self {
        case let .number(val): return val
        case let .string(str): return Double(str)
        default: return nil
        }
    }

    public var intValue: Int? {
        doubleValue.map { Int($0) }
    }

    public subscript(_ key: String) -> JSONValue? {
        objectValue?[key]
    }
}

public struct CodexJSONRPCError: Error, LocalizedError, Equatable, Sendable {
    public let code: Int
    public let message: String
    public let data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    public var errorDescription: String? {
        "Codex JSON-RPC error (\(code)): \(message)"
    }
}

public struct CodexJSONRPCNotification: Equatable, Sendable {
    public let method: String
    public let params: JSONValue?

    public init(method: String, params: JSONValue? = nil) {
        self.method = method
        self.params = params
    }
}

public protocol CodexAppServerSession: Sendable {
    func sendRequest(method: String, params: JSONValue?, timeoutSeconds: TimeInterval) async throws -> JSONValue
    func sendNotification(method: String, params: JSONValue?) async throws
    func waitForNotification(method: String, timeoutSeconds: TimeInterval) async throws -> CodexJSONRPCNotification
    func close() async
}

public protocol CodexAppServerTransport: Sendable {
    func openSession(
        executablePath: String,
        codexHomeURL: URL,
        environment: [String: String]
    ) async throws -> any CodexAppServerSession
}

// MARK: - Pure Codex Desktop Controller Protocol (Zero AppKit)

public protocol CodexDesktopControlling: Sendable {
    func isCodexAppRunning() async -> Bool
    /// Requests polite termination (e.g. `NSRunningApplication.terminate()`). Never uses `SIGKILL`.
    func requestGracefulTerminate() async -> Bool
    func relaunchCodexApp() async throws
}

public struct NoOpCodexDesktopController: CodexDesktopControlling, Sendable {
    public init() {}
    public func isCodexAppRunning() async -> Bool { false }
    public func requestGracefulTerminate() async -> Bool { false }
    public func relaunchCodexApp() async throws {}
}

// MARK: - Interactive Login & Reset Credit Result Types

public struct CodexInteractiveLoginChallenge: Equatable, Sendable {
    public let loginID: String
    public let authURL: URL

    public init(loginID: String, authURL: URL) {
        self.loginID = loginID
        self.authURL = authURL
    }
}

public struct CodexInteractiveLoginResult: Equatable, Sendable {
    public let profile: AccountProfile
    public let credentials: CodexAuthCredentials

    public init(profile: AccountProfile, credentials: CodexAuthCredentials) {
        self.profile = profile
        self.credentials = credentials
    }
}

public struct CodexResetCreditConsumeResult: Equatable, Sendable {
    public let consumed: Bool
    public let idempotencyKey: String?
    public let updatedSnapshot: QuotaSnapshot?
    public let skipReason: String?

    public init(
        consumed: Bool,
        idempotencyKey: String? = nil,
        updatedSnapshot: QuotaSnapshot? = nil,
        skipReason: String? = nil
    ) {
        self.consumed = consumed
        self.idempotencyKey = idempotencyKey
        self.updatedSnapshot = updatedSnapshot
        self.skipReason = skipReason
    }
}

// MARK: - Auth.json & JWT Codec (Shared with CodexSwitcherImporter)

internal struct CodexJWTClaims: Equatable, Sendable {
    let email: String?
    let subject: String?
    let chatgptAccountID: String?
    let chatgptUserID: String?
    let chatgptPlanType: String?
    let organizationID: String?
    let organizationName: String?
    let organizationRole: String?
    let expiresAt: Date?
}

internal struct CodexParsedAuthFile: Equatable, Sendable {
    let credentials: CodexAuthCredentials
    let idTokenClaims: CodexJWTClaims?
    let accessTokenClaims: CodexJWTClaims?

    var accessTokenExpiresAt: Date? {
        accessTokenClaims?.expiresAt
    }

    var effectiveAccountID: String? {
        CodexAuthCodec.nonEmpty(credentials.accountID)
            ?? CodexAuthCodec.nonEmpty(idTokenClaims?.chatgptAccountID)
            ?? CodexAuthCodec.nonEmpty(accessTokenClaims?.chatgptAccountID)
    }

    var effectiveUserID: String? {
        CodexAuthCodec.nonEmpty(credentials.userID)
            ?? CodexAuthCodec.nonEmpty(idTokenClaims?.chatgptUserID)
            ?? CodexAuthCodec.nonEmpty(accessTokenClaims?.chatgptUserID)
            ?? CodexAuthCodec.nonEmpty(idTokenClaims?.subject)
            ?? CodexAuthCodec.nonEmpty(accessTokenClaims?.subject)
    }

    var effectiveEmail: String? {
        CodexAuthCodec.nonEmpty(idTokenClaims?.email)
            ?? CodexAuthCodec.nonEmpty(accessTokenClaims?.email)
    }

    var effectiveSeatIdentity: String? {
        effectiveUserID ?? effectiveEmail?.lowercased()
    }

    var effectiveExpiresAt: Date? {
        accessTokenClaims?.expiresAt ?? idTokenClaims?.expiresAt
    }
}

internal enum CodexAuthCodec: Sendable {
    private static let knownTopLevelKeys: Set<String> = [
        "auth_mode",
        "authMode",
        "OPENAI_API_KEY",
        "openai_api_key",
        "openAIAPIKey",
        "tokens",
        "last_refresh",
        "lastRefresh",
    ]
    private static let knownTokenKeys: Set<String> = [
        "id_token",
        "idToken",
        "access_token",
        "accessToken",
        "refresh_token",
        "refreshToken",
        "account_id",
        "accountId",
        "accountID",
    ]
    private static let tokensExtraSentinelKey = "__tokens_extra__"

    static func isAPIKeyOnlyAuthFile(_ data: Data) -> Bool {
        guard let decoded = try? JSONDecoder().decode(JSONValue.self, from: data),
              let root = decoded.objectValue
        else {
            return false
        }
        let apiKey = nonEmpty(
            root["OPENAI_API_KEY"]?.stringValue
                ?? root["openai_api_key"]?.stringValue
                ?? root["openAIAPIKey"]?.stringValue
        )
        guard apiKey != nil else {
            return false
        }
        let tokensObj = root["tokens"]?.objectValue
        let accessToken = nonEmpty(
            tokensObj?["access_token"]?.stringValue
                ?? tokensObj?["accessToken"]?.stringValue
        ) ?? ""
        return accessToken.isEmpty
    }

    static func parseAuthFile(from data: Data) -> CodexParsedAuthFile? {
        guard let decoded = try? JSONDecoder().decode(JSONValue.self, from: data),
              let root = decoded.objectValue,
              let tokensObj = root["tokens"]?.objectValue
        else {
            return nil
        }

        let accessToken = tokensObj["access_token"]?.stringValue
            ?? tokensObj["accessToken"]?.stringValue
            ?? ""
        let refreshToken = tokensObj["refresh_token"]?.stringValue
            ?? tokensObj["refreshToken"]?.stringValue
            ?? ""
        guard !accessToken.isEmpty || !refreshToken.isEmpty else {
            return nil
        }

        let idToken = nonEmpty(tokensObj["id_token"]?.stringValue ?? tokensObj["idToken"]?.stringValue)
        let rawAccountID = nonEmpty(
            tokensObj["account_id"]?.stringValue
                ?? tokensObj["accountId"]?.stringValue
                ?? tokensObj["accountID"]?.stringValue
        )
        let idClaims = idToken.flatMap(decodeJWTClaims)
        let accessClaims = decodeJWTClaims(accessToken)
        let resolvedAccountID = rawAccountID
            ?? nonEmpty(idClaims?.chatgptAccountID)
            ?? nonEmpty(accessClaims?.chatgptAccountID)
        let resolvedUserID = nonEmpty(idClaims?.chatgptUserID)
            ?? nonEmpty(accessClaims?.chatgptUserID)
            ?? nonEmpty(idClaims?.subject)
            ?? nonEmpty(accessClaims?.subject)

        var extraRoot: [String: JSONValue] = [:]
        for (key, value) in root where !knownTopLevelKeys.contains(key) {
            extraRoot[key] = value
        }
        var extraTokens: [String: JSONValue] = [:]
        for (key, value) in tokensObj where !knownTokenKeys.contains(key) {
            extraTokens[key] = value
        }
        if !extraTokens.isEmpty {
            extraRoot[tokensExtraSentinelKey] = .object(extraTokens)
        }
        let rawTokensExtraJSON = encodeExtraJSON(extraRoot)

        let authMode = nonEmpty(root["auth_mode"]?.stringValue ?? root["authMode"]?.stringValue) ?? "chatgpt"
        let openAIAPIKey = root["OPENAI_API_KEY"]?.stringValue
            ?? root["openai_api_key"]?.stringValue
            ?? root["openAIAPIKey"]?.stringValue
        let lastRefresh = parseFlexibleDate(root["last_refresh"] ?? root["lastRefresh"])

        let creds = CodexAuthCredentials(
            authMode: authMode,
            openAIAPIKey: openAIAPIKey,
            idToken: idToken,
            accessToken: accessToken,
            refreshToken: refreshToken,
            accountID: resolvedAccountID,
            lastRefresh: lastRefresh,
            userID: resolvedUserID,
            rawTokensExtraJSON: rawTokensExtraJSON
        )
        return CodexParsedAuthFile(
            credentials: creds,
            idTokenClaims: idClaims,
            accessTokenClaims: accessClaims
        )
    }

    static func encodeAuthFile(_ credentials: CodexAuthCredentials) throws -> Data {
        let extraRoot = decodeExtraJSON(credentials.rawTokensExtraJSON) ?? [:]

        var tokensDict: [String: JSONValue] = extraRoot[tokensExtraSentinelKey]?.objectValue ?? [:]
        if let idToken = credentials.idToken {
            tokensDict["id_token"] = .string(idToken)
        } else {
            tokensDict.removeValue(forKey: "id_token")
        }
        tokensDict["access_token"] = .string(credentials.accessToken)
        tokensDict["refresh_token"] = .string(credentials.refreshToken)
        if let accountID = credentials.accountID {
            tokensDict["account_id"] = .string(accountID)
        } else {
            tokensDict.removeValue(forKey: "account_id")
        }

        var rootDict: [String: JSONValue] = [:]
        for (key, value) in extraRoot where key != tokensExtraSentinelKey && !knownTopLevelKeys.contains(key) {
            rootDict[key] = value
        }
        rootDict["auth_mode"] = .string(credentials.authMode)
        if let openAIAPIKey = credentials.openAIAPIKey {
            rootDict["OPENAI_API_KEY"] = .string(openAIAPIKey)
        } else {
            rootDict["OPENAI_API_KEY"] = .null
        }
        rootDict["tokens"] = .object(tokensDict)
        if let lastRefresh = credentials.lastRefresh {
            rootDict["last_refresh"] = .string(formatISO8601(lastRefresh))
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(JSONValue.object(rootDict))
    }

    static func extractOAuthClientID(from rawTokensExtraJSON: String?) -> String? {
        guard let extra = decodeExtraJSON(rawTokensExtraJSON) else { return nil }
        if let topProvenance = nonEmpty(extra["oauth_provenance"]?["client_id"]?.stringValue) {
            return topProvenance
        }
        if let nestedProvenance = nonEmpty(extra[tokensExtraSentinelKey]?["oauth_provenance"]?["client_id"]?.stringValue) {
            return nestedProvenance
        }
        if let directClientID = nonEmpty(extra["client_id"]?.stringValue) {
            return directClientID
        }
        return nil
    }

    static func mergeRawTokensExtraJSON(primary: String?, fallback: String?) -> String? {
        guard let fallbackDict = decodeExtraJSON(fallback), !fallbackDict.isEmpty else {
            return primary
        }
        guard let primaryDict = decodeExtraJSON(primary), !primaryDict.isEmpty else {
            return fallback
        }

        var merged = fallbackDict
        for (key, value) in primaryDict {
            if key == tokensExtraSentinelKey,
               var mergedTokens = merged[tokensExtraSentinelKey]?.objectValue,
               let primaryTokens = value.objectValue
            {
                for (tk, tv) in primaryTokens {
                    mergedTokens[tk] = tv
                }
                merged[tokensExtraSentinelKey] = .object(mergedTokens)
            } else {
                merged[key] = value
            }
        }
        return encodeExtraJSON(merged)
    }

    static func deterministicAccountID(accountID: String?, userID: String?, email: String?) -> AccountID {
        let normAccount = normalizedLowercase(accountID)
        let normSeat = normalizedLowercase(email) ?? normalizedLowercase(userID)

        if let normAccount, let normSeat {
            if normAccount == normSeat {
                return AccountID("codex:\(normAccount)")
            }
            return AccountID("codex:\(normAccount):\(normSeat)")
        }
        if let normAccount {
            return AccountID("codex:\(normAccount)")
        }
        if let normSeat {
            return AccountID("codex:\(normSeat)")
        }
        return AccountID(UUID().uuidString.lowercased())
    }

    private static func decodeExtraJSON(_ raw: String?) -> [String: JSONValue]? {
        guard let raw = nonEmpty(raw),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(JSONValue.self, from: data),
              let obj = decoded.objectValue
        else {
            return nil
        }
        return obj
    }

    private static func encodeExtraJSON(_ dict: [String: JSONValue]) -> String? {
        guard !dict.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(JSONValue.object(dict)) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decodeJWTClaims(_ token: String) -> CodexJWTClaims? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2,
              let payloadData = base64URLDecode(String(parts[1])),
              let json = try? JSONDecoder().decode(JSONValue.self, from: payloadData),
              let root = json.objectValue
        else {
            return nil
        }

        let authNS = root["https://api.openai.com/auth"]?.objectValue
        let profileNS = root["https://api.openai.com/profile"]?.objectValue
        var orgID: String?
        var orgName: String?
        var orgRole: String?
        if case let .array(orgs)? = authNS?["organizations"] {
            let selected = orgs.first(where: { $0["is_default"]?.boolValue == true }) ?? orgs.first
            orgID = nonEmpty(selected?["id"]?.stringValue)
            orgName = nonEmpty(selected?["title"]?.stringValue) ?? nonEmpty(selected?["name"]?.stringValue)
            orgRole = nonEmpty(selected?["role"]?.stringValue)
        }

        let exp = root["exp"]?.doubleValue.map { Date(timeIntervalSince1970: $0) }
        return CodexJWTClaims(
            email: nonEmpty(root["email"]?.stringValue) ?? nonEmpty(profileNS?["email"]?.stringValue),
            subject: nonEmpty(root["sub"]?.stringValue),
            chatgptAccountID: nonEmpty(authNS?["chatgpt_account_id"]?.stringValue)
                ?? nonEmpty(root["chatgpt_account_id"]?.stringValue),
            chatgptUserID: nonEmpty(authNS?["chatgpt_user_id"]?.stringValue)
                ?? nonEmpty(authNS?["user_id"]?.stringValue)
                ?? nonEmpty(root["chatgpt_user_id"]?.stringValue)
                ?? nonEmpty(root["user_id"]?.stringValue),
            chatgptPlanType: nonEmpty(authNS?["chatgpt_plan_type"]?.stringValue)
                ?? nonEmpty(root["chatgpt_plan_type"]?.stringValue),
            organizationID: orgID,
            organizationName: orgName,
            organizationRole: orgRole,
            expiresAt: exp
        )
    }

    static func base64URLDecode(_ input: String) -> Data? {
        var base64 = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: base64)
    }

    static func mapPlanTier(_ raw: String?) -> SubscriptionTier {
        guard let normalized = nonEmpty(raw)?.lowercased() else { return .unknown }
        let tokens = Set(
            normalized
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init)
        )

        if normalized.contains("enterprise")
            || normalized.contains("education")
            || tokens.contains("edu")
        {
            return .enterprise
        }
        if normalized.contains("team") || normalized.contains("business") {
            return .team
        }
        if normalized == "pro_lite"
            || normalized == "prolite"
            || normalized.contains("pro_lite")
            || normalized.contains("prolite")
            || tokens.contains("pro")
            || normalized.contains("pro")
        {
            return .pro
        }
        if normalized.contains("plus") {
            return .plus
        }
        if normalized == "go"
            || normalized == "chatgpt_go"
            || normalized == "chatgpt-go"
            || normalized == "chatgptgo"
            || tokens.contains("go")
        {
            return .go
        }
        if normalized.contains("free") {
            return .free
        }
        return .unknown
    }

    static func parseISO8601(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(trimmed) {
            return date
        }
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(trimmed) {
            return date
        }
        return nil
    }

    static func formatISO8601(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    static func parseFlexibleDate(_ value: JSONValue?) -> Date? {
        guard let value else { return nil }
        switch value {
        case let .number(num):
            guard num.isFinite, num > 0 else { return nil }
            if num > 1_000_000_000_000 {
                return Date(timeIntervalSince1970: num / 1000.0)
            }
            return Date(timeIntervalSince1970: num)
        case let .string(str):
            if let num = Double(str) {
                guard num.isFinite, num > 0 else { return nil }
                return num > 1_000_000_000_000
                    ? Date(timeIntervalSince1970: num / 1000.0)
                    : Date(timeIntervalSince1970: num)
            }
            return parseISO8601(str)
        default:
            return nil
        }
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    static func normalizedLowercase(_ value: String?) -> String? {
        nonEmpty(value)?.lowercased()
    }

    static func resolveCodexHomeDirectory(
        homeDirectory: URL,
        environmentCodexHome: String?
    ) -> URL {
        if let raw = nonEmpty(environmentCodexHome) {
            let expanded = (raw as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        }
        return homeDirectory
            .appendingPathComponent(".codex", isDirectory: true)
            .standardizedFileURL
    }

    static func matchesIdentity(
        parsed: CodexParsedAuthFile,
        accountID expectedAccountIDRaw: String?,
        userID expectedUserIDRaw: String?,
        email expectedEmailRaw: String?
    ) -> Bool {
        let liveAccountID = normalizedLowercase(parsed.effectiveAccountID)
        let liveUserID = normalizedLowercase(parsed.effectiveUserID)
        let liveEmail = normalizedLowercase(parsed.effectiveEmail)

        let expectedAccountID = normalizedLowercase(expectedAccountIDRaw)
        let expectedUserID = normalizedLowercase(expectedUserIDRaw)
        let expectedEmail = normalizedLowercase(expectedEmailRaw)

        // Never match a workspace-ID account against an email-only account.
        if (liveAccountID == nil) != (expectedAccountID == nil) {
            return false
        }

        if let liveAccountID, let expectedAccountID {
            guard liveAccountID == expectedAccountID else {
                return false
            }
            if let liveUserID, let expectedUserID, liveUserID != expectedUserID {
                return false
            }
            if let liveEmail, let expectedEmail, liveEmail != expectedEmail {
                return false
            }
            return true
        }

        if let liveUserID, let expectedUserID {
            if liveUserID != expectedUserID {
                return false
            }
            if let liveEmail, let expectedEmail, liveEmail != expectedEmail {
                return false
            }
            return true
        }
        if let liveEmail, let expectedEmail {
            return liveEmail == expectedEmail
        }
        return false
    }
}

// MARK: - Live Stdio NDJSON JSON-RPC 2.0 Transport

public struct LiveCodexAppServerTransport: CodexAppServerTransport, Sendable {
    public init() {}

    public func openSession(
        executablePath: String,
        codexHomeURL: URL,
        environment: [String: String]
    ) async throws -> any CodexAppServerSession {
        try LiveCodexAppServerSession(
            executablePath: executablePath,
            codexHomeURL: codexHomeURL,
            environment: environment
        )
    }
}

private final class LiveCodexAppServerSession: CodexAppServerSession, @unchecked Sendable {
    private let pid: pid_t
    private let lock = NSLock()
    private let stdinWriteLock = NSLock()
    private var stdinWriteFD: Int32
    private var activeStdinWrites: Int = 0
    private let stdoutReadFD: Int32
    private let stderrReadFD: Int32
    private var nextRequestID: Int = 1
    private var pendingRequests: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var bufferedNotifications: [CodexJSONRPCNotification] = []
    private var notificationWaiters: [UUID: (method: String, continuation: CheckedContinuation<CodexJSONRPCNotification, Error>)] = [:]
    private var stderrRing = Data()
    private var isClosed = false
    private var isReaped = false
    private let ioQueue = DispatchQueue(label: "io.github.elijah7x.Turna.codex.rpc.io", attributes: .concurrent)

    init(executablePath: String, codexHomeURL: URL, environment: [String: String]) throws {
        var stdinPipe: [Int32] = [-1, -1]
        var stdoutPipe: [Int32] = [-1, -1]
        var stderrPipe: [Int32] = [-1, -1]

        func closeFD(_ fd: inout Int32) {
            if fd >= 0 { Darwin.close(fd); fd = -1 }
        }
        func closeAll() {
            closeFD(&stdinPipe[0]); closeFD(&stdinPipe[1])
            closeFD(&stdoutPipe[0]); closeFD(&stdoutPipe[1])
            closeFD(&stderrPipe[0]); closeFD(&stderrPipe[1])
        }

        guard Darwin.pipe(&stdinPipe) == 0,
              Darwin.pipe(&stdoutPipe) == 0,
              Darwin.pipe(&stderrPipe) == 0
        else {
            let err = errno
            closeAll()
            throw ProviderAdapterError.transientNetwork(message: "Failed to create pipes for codex app-server (errno \(err)).")
        }

        for fd in [stdinPipe[0], stdinPipe[1], stdoutPipe[0], stdoutPipe[1], stderrPipe[0], stderrPipe[1]] where fd > STDERR_FILENO {
            _ = Darwin.fcntl(fd, F_SETFD, FD_CLOEXEC)
        }
        _ = Darwin.fcntl(stdinPipe[1], F_SETNOSIGPIPE, 1)

        var fileActions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&fileActions) == 0 else {
            closeAll()
            throw ProviderAdapterError.transientNetwork(message: "posix_spawn_file_actions_init failed.")
        }
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        let dups: [(Int32, Int32)] = [(stdinPipe[0], STDIN_FILENO), (stdoutPipe[1], STDOUT_FILENO), (stderrPipe[1], STDERR_FILENO)]
        for (src, dst) in dups {
            if posix_spawn_file_actions_adddup2(&fileActions, src, dst) != 0 {
                closeAll()
                throw ProviderAdapterError.transientNetwork(message: "posix_spawn_file_actions_adddup2 failed.")
            }
        }
        for fd in [stdinPipe[0], stdinPipe[1], stdoutPipe[0], stdoutPipe[1], stderrPipe[0], stderrPipe[1]]
            where fd != STDIN_FILENO && fd != STDOUT_FILENO && fd != STDERR_FILENO
        {
            _ = posix_spawn_file_actions_addclose(&fileActions, fd)
        }

        var attr: posix_spawnattr_t?
        guard posix_spawnattr_init(&attr) == 0 else {
            closeAll()
            throw ProviderAdapterError.transientNetwork(message: "posix_spawnattr_init failed.")
        }
        defer { posix_spawnattr_destroy(&attr) }

        let spawnFlags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
        guard posix_spawnattr_setflags(&attr, spawnFlags) == 0 else {
            closeAll()
            throw ProviderAdapterError.transientNetwork(message: "posix_spawnattr_setflags failed.")
        }
        _ = posix_spawnattr_setpgroup(&attr, 0)

        let argvStrings: [String] = [
            executablePath,
            "-c", "cli_auth_credentials_store=\"file\"",
            "-c", "features.plugins=false",
            "-c", "features.remote_plugin=false",
            "-c", "features.apps=false",
            "-c", "features.shell_snapshot=false",
            "app-server",
        ]
        var argv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
        argv.append(nil)
        defer { argv.forEach { if let p = $0 { free(p) } } }

        let resolvedHome = CodexAuthCodec.nonEmpty(environment["HOME"]) ?? FileManager.default.homeDirectoryForCurrentUser.path
        let executableDir = URL(fileURLWithPath: executablePath).deletingLastPathComponent().path
        let resolvedPATH = CodexAdapter.augmentedProcessPATH(
            basePATH: environment["PATH"],
            homePath: resolvedHome,
            extraDirectories: [executableDir]
        )
        // Strictly whitelist the child environment:
        // - Always pin CODEX_HOME to the isolated probe directory (`codexHomeURL.path`).
        // - Never inherit or forward polluting variables (e.g. OPENAI_API_KEY, CODEX_API_KEY,
        //   CODEX_ACCESS_TOKEN, OPENAI_BASE_URL, CODEX_SQLITE_HOME).
        let minimalEnv: [String: String] = [
            "CODEX_HOME": codexHomeURL.path,
            "PATH": resolvedPATH,
            "HOME": resolvedHome,
            "NO_COLOR": "1",
        ]
        var envp: [UnsafeMutablePointer<CChar>?] = minimalEnv.map { strdup("\($0.key)=\($0.value)") }
        envp.append(nil)
        defer { envp.forEach { if let p = $0 { free(p) } } }

        var childPID: pid_t = 0
        let spawnErr = posix_spawn(&childPID, executablePath, &fileActions, &attr, argv, envp)
        if spawnErr != 0 {
            closeAll()
            if spawnErr == ENOENT {
                throw ProviderAdapterError.binaryNotFound(name: "codex", message: "Executable not found at \(executablePath).")
            }
            throw ProviderAdapterError.transientNetwork(message: "Failed to spawn codex app-server (errno \(spawnErr)).")
        }

        closeFD(&stdinPipe[0])
        closeFD(&stdoutPipe[1])
        closeFD(&stderrPipe[1])

        self.pid = childPID
        self.stdinWriteFD = stdinPipe[1]
        self.stdoutReadFD = stdoutPipe[0]
        self.stderrReadFD = stderrPipe[0]

        startReaders()
    }

    deinit {
        closeSync()
    }

    func sendRequest(method: String, params: JSONValue?, timeoutSeconds: TimeInterval) async throws -> JSONValue {
        try Task.checkCancellation()
        let reqID: Int = lock.withLock {
            let id = nextRequestID
            nextRequestID += 1
            return id
        }

        var payload: [String: JSONValue] = [
            "jsonrpc": .string("2.0"),
            "id": .number(Double(reqID)),
            "method": .string(method),
        ]
        if let params { payload["params"] = params }
        let lineData = try encodeNDJSONLine(.object(payload))

        let timeoutTask = Task { [weak self] in
            let nanos = UInt64(max(0.05, timeoutSeconds) * 1_000_000_000.0)
            try await Task.sleep(nanoseconds: nanos)
            self?.failPendingRequest(
                id: reqID,
                error: ProviderAdapterError.transientNetwork(message: "Codex app-server RPC '\(method)' timed out after \(Int(timeoutSeconds))s.")
            )
        }
        defer { timeoutTask.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let writeFD: Int32 = lock.withLock {
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return -1
                    }
                    if isClosed || stdinWriteFD < 0 {
                        continuation.resume(throwing: ProviderAdapterError.transientNetwork(message: "Codex app-server session is closed."))
                        return -1
                    }
                    pendingRequests[reqID] = continuation
                    activeStdinWrites += 1
                    return stdinWriteFD
                }
                guard writeFD >= 0 else { return }
                if !performSerializedStdinWrite(lineData, to: writeFD) {
                    failPendingRequest(
                        id: reqID,
                        error: ProviderAdapterError.transientNetwork(message: "Failed to write JSON-RPC request '\(method)' to codex app-server.")
                    )
                }
            }
        } onCancel: { [weak self] in
            self?.failPendingRequest(id: reqID, error: CancellationError())
        }
    }

    func sendNotification(method: String, params: JSONValue?) async throws {
        try Task.checkCancellation()
        var payload: [String: JSONValue] = [
            "jsonrpc": .string("2.0"),
            "method": .string(method),
        ]
        if let params { payload["params"] = params }
        let lineData = try encodeNDJSONLine(.object(payload))

        let writeFD: Int32 = lock.withLock {
            guard !isClosed, stdinWriteFD >= 0 else { return -1 }
            activeStdinWrites += 1
            return stdinWriteFD
        }
        guard writeFD >= 0 else {
            throw ProviderAdapterError.transientNetwork(message: "Codex app-server session is closed.")
        }
        guard performSerializedStdinWrite(lineData, to: writeFD) else {
            throw ProviderAdapterError.transientNetwork(message: "Failed to write JSON-RPC notification '\(method)'.")
        }
    }

    func waitForNotification(method: String, timeoutSeconds: TimeInterval) async throws -> CodexJSONRPCNotification {
        try Task.checkCancellation()
        let waiterID = UUID()
        let timeoutTask = Task { [weak self] in
            let nanos = UInt64(max(0.05, timeoutSeconds) * 1_000_000_000.0)
            try await Task.sleep(nanoseconds: nanos)
            self?.failNotificationWaiter(
                id: waiterID,
                error: ProviderAdapterError.transientNetwork(message: "Timed out waiting for '\(method)' notification.")
            )
        }
        defer { timeoutTask.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    if let idx = bufferedNotifications.firstIndex(where: { $0.method == method }) {
                        let matched = bufferedNotifications.remove(at: idx)
                        continuation.resume(returning: matched)
                        return
                    }
                    if isClosed {
                        continuation.resume(throwing: ProviderAdapterError.transientNetwork(message: "Codex app-server closed before '\(method)' arrived."))
                        return
                    }
                    notificationWaiters[waiterID] = (method, continuation)
                }
            }
        } onCancel: { [weak self] in
            self?.failNotificationWaiter(id: waiterID, error: CancellationError())
        }
    }

    func close() async {
        await withCheckedContinuation { continuation in
            ioQueue.async { [weak self] in
                self?.closeSync()
                continuation.resume()
            }
        }
    }

    private func startReaders() {
        let outFD = stdoutReadFD
        ioQueue.async { [weak self] in
            defer { Darwin.close(outFD) }
            var lineBuffer = Data()
            var chunk = [UInt8](repeating: 0, count: 8_192)
            var overflowError: Error?
            while true {
                let count = chunk.withUnsafeMutableBytes { buf -> Int in
                    guard let base = buf.baseAddress else { return 0 }
                    return Darwin.read(outFD, base, buf.count)
                }
                if count > 0 {
                    var sliceStart = 0
                    while sliceStart < count {
                        if let relNewline = chunk[sliceStart..<count].firstIndex(of: 0x0A) {
                            let pieceCount = relNewline - sliceStart
                            if lineBuffer.count + pieceCount > CodexAdapterConstants.maxStdoutLineBufferBytes {
                                lineBuffer.removeAll(keepingCapacity: false)
                                overflowError = ProviderAdapterError.invalidResponse(
                                    message: "Codex app-server stdout line exceeded \(CodexAdapterConstants.maxStdoutLineBufferBytes)-byte limit."
                                )
                                break
                            }
                            if pieceCount > 0 {
                                lineBuffer.append(contentsOf: chunk[sliceStart..<relNewline])
                            }
                            if !lineBuffer.isEmpty {
                                let lineData = lineBuffer
                                lineBuffer = Data()
                                self?.handleStdoutLine(lineData)
                            }
                            sliceStart = relNewline + 1
                        } else {
                            let remaining = count - sliceStart
                            if lineBuffer.count + remaining > CodexAdapterConstants.maxStdoutLineBufferBytes {
                                lineBuffer.removeAll(keepingCapacity: false)
                                overflowError = ProviderAdapterError.invalidResponse(
                                    message: "Codex app-server stdout line exceeded \(CodexAdapterConstants.maxStdoutLineBufferBytes)-byte limit."
                                )
                                break
                            }
                            lineBuffer.append(contentsOf: chunk[sliceStart..<count])
                            break
                        }
                    }
                    if overflowError != nil {
                        break
                    }
                } else if count == 0 {
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            self?.failAllPending(
                error: overflowError ?? ProviderAdapterError.transientNetwork(message: "Codex app-server stdout closed unexpectedly.")
            )
        }

        let errFD = stderrReadFD
        ioQueue.async { [weak self] in
            defer { Darwin.close(errFD) }
            var chunk = [UInt8](repeating: 0, count: 4_096)
            while true {
                let count = chunk.withUnsafeMutableBytes { buf -> Int in
                    guard let base = buf.baseAddress else { return 0 }
                    return Darwin.read(errFD, base, buf.count)
                }
                if count > 0 {
                    self?.appendStderr(Data(chunk[..<count]))
                } else if count == 0 {
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }

    private func handleStdoutLine(_ lineData: Data) {
        guard let decoded = try? JSONDecoder().decode(JSONValue.self, from: lineData),
              let object = decoded.objectValue
        else {
            return
        }

        if let idVal = object["id"]?.intValue {
            let continuation = lock.withLock { pendingRequests.removeValue(forKey: idVal) }
            guard let continuation else { return }
            if let errorObj = object["error"]?.objectValue {
                let code = errorObj["code"]?.intValue ?? -1
                let message = errorObj["message"]?.stringValue ?? "Unknown JSON-RPC error"
                continuation.resume(throwing: CodexJSONRPCError(code: code, message: message, data: errorObj["data"]))
            } else {
                continuation.resume(returning: object["result"] ?? .null)
            }
            return
        }

        if let method = object["method"]?.stringValue {
            let notification = CodexJSONRPCNotification(method: method, params: object["params"])
            let matchedContinuation: CheckedContinuation<CodexJSONRPCNotification, Error>? = lock.withLock {
                if let entry = notificationWaiters.first(where: { $0.value.method == method }) {
                    notificationWaiters.removeValue(forKey: entry.key)
                    return entry.value.continuation
                }
                if bufferedNotifications.count < 64 {
                    bufferedNotifications.append(notification)
                }
                return nil
            }
            matchedContinuation?.resume(returning: notification)
        }
    }

    private func appendStderr(_ data: Data) {
        lock.withLock {
            stderrRing.append(data)
            if stderrRing.count > CodexAdapterConstants.maxStderrRingBytes {
                stderrRing.removeFirst(stderrRing.count - CodexAdapterConstants.maxStderrRingBytes)
            }
        }
    }

    private func failPendingRequest(id: Int, error: Error) {
        let cont = lock.withLock { pendingRequests.removeValue(forKey: id) }
        cont?.resume(throwing: error)
    }

    private func failNotificationWaiter(id: UUID, error: Error) {
        let cont = lock.withLock { notificationWaiters.removeValue(forKey: id)?.continuation }
        cont?.resume(throwing: error)
    }

    private func failAllPending(error: Error) {
        let (reqs, waiters): ([CheckedContinuation<JSONValue, Error>], [CheckedContinuation<CodexJSONRPCNotification, Error>]) = lock.withLock {
            let r = Array(pendingRequests.values)
            let w = notificationWaiters.values.map(\.continuation)
            pendingRequests.removeAll()
            notificationWaiters.removeAll()
            return (r, w)
        }
        reqs.forEach { $0.resume(throwing: error) }
        waiters.forEach { $0.resume(throwing: error) }
    }

    private func performSerializedStdinWrite(_ data: Data, to fd: Int32) -> Bool {
        defer {
            lock.withLock {
                activeStdinWrites -= 1
                if isClosed && activeStdinWrites == 0 && stdinWriteFD >= 0 {
                    Darwin.close(stdinWriteFD)
                    stdinWriteFD = -1
                }
            }
        }
        return stdinWriteLock.withLock {
            let closed = lock.withLock { isClosed }
            if closed { return false }
            return Self.writeAll(data, to: fd)
        }
    }

    private func closeSync() {
        let shouldReap: Bool = lock.withLock {
            isClosed = true
            if activeStdinWrites == 0 && stdinWriteFD >= 0 {
                Darwin.close(stdinWriteFD)
                stdinWriteFD = -1
            }
            if isReaped { return false }
            isReaped = true
            return true
        }
        failAllPending(error: ProviderAdapterError.transientNetwork(message: "Codex app-server session closed."))
        guard shouldReap else { return }

        // Close stdin -> wait up to 2s -> SIGTERM -> wait up to 1s -> SIGKILL -> waitpid reap.
        if waitForExit(maxSeconds: 2.0) { return }
        _ = Darwin.kill(-pid, SIGTERM)
        if waitForExit(maxSeconds: 1.0) { return }
        _ = Darwin.kill(-pid, SIGKILL)
        var status: Int32 = 0
        while Darwin.waitpid(pid, &status, 0) == -1 && errno == EINTR {}
    }

    private func waitForExit(maxSeconds: TimeInterval) -> Bool {
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(maxSeconds * 1_000_000_000.0)
        var status: Int32 = 0
        while true {
            let result = Darwin.waitpid(pid, &status, WNOHANG)
            if result == pid || (result == -1 && errno == ECHILD) {
                return true
            }
            if DispatchTime.now().uptimeNanoseconds >= deadline {
                return false
            }
            Darwin.usleep(25_000)
        }
    }

    private func encodeNDJSONLine(_ value: JSONValue) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    private static func writeAll(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var writtenTotal = 0
            while writtenTotal < raw.count {
                let n = Darwin.write(fd, base.advanced(by: writtenTotal), raw.count - writtenTotal)
                if n > 0 {
                    writtenTotal += n
                } else if n == -1 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }
}

// MARK: - CodexAdapter

public actor CodexAdapter: ManagedProviderAdapter {
    public nonisolated var providerID: ProviderID { .codex }

    private struct CachedBinary: Sendable {
        let path: String
        let mtimeNanoseconds: Int64
    }

    private struct CachedSubscription: Sendable {
        let fetchedAt: Date
        let tier: SubscriptionTier
        let rawTier: String?
    }

    private struct ActiveLoginSession: Sendable {
        let loginID: String
        let probeDir: URL
        let session: any CodexAppServerSession
    }

    private let transport: any CodexAppServerTransport
    private let usesCustomSessionFactory: Bool
    private let httpTransport: any HTTPTransport
    private let keychain: any KeychainStoring
    private let lockManager: CrossProcessLockManager
    private let atomicFileStore: AtomicFileStore
    private let rollbackFileStore: AtomicFileStore
    private let desktopController: any CodexDesktopControlling
    private let paths: TurnaPaths
    private let logger: TurnaLogger
    private let homeDirectory: URL
    private let codexHomeEnvironmentProvider: (@Sendable () -> String?)?
    private let customBinaryPath: String?
    private let includeSystemBinaryPaths: Bool
    private let pathEnvironmentProvider: @Sendable () -> String
    private let clock: @Sendable () -> Date
    private let clientVersion: String
    private let rpcTimeoutSeconds: TimeInterval
    private let loginTimeoutSeconds: TimeInterval
    private let desktopTerminateTimeoutSeconds: TimeInterval
    private let desktopPollIntervalSeconds: TimeInterval

    private var restartStrategy: CodexAppRestartStrategy
    private var cachedBinary: CachedBinary?
    private var subscriptionCache: [AccountID: CachedSubscription] = [:]
    private var inFlightRefreshes: [AccountID: Task<AccountProfile, Error>] = [:]
    private var activeLogins: [String: ActiveLoginSession] = [:]
    private var consumedResetCreditKeys: Set<String> = []
    private var inFlightResetCreditKeys: Set<String> = []

    public init(
        transport: any CodexAppServerTransport = LiveCodexAppServerTransport(),
        httpTransport: any HTTPTransport = URLSessionHTTPTransport(),
        keychain: any KeychainStoring = SystemKeychainStore(),
        lockManager: CrossProcessLockManager = CrossProcessLockManager(),
        atomicFileStore: AtomicFileStore = AtomicFileStore(),
        desktopController: any CodexDesktopControlling = NoOpCodexDesktopController(),
        paths: TurnaPaths = .live(),
        logger: TurnaLogger = .shared,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        customBinaryPath: String? = nil,
        includeSystemBinaryPaths: Bool = true,
        pathEnvironmentProvider: @escaping @Sendable () -> String = { ProcessInfo.processInfo.environment["PATH"] ?? "" },
        codexHomeEnvironmentProvider: (@Sendable () -> String?)? = nil,
        clock: @escaping @Sendable () -> Date = { Date() },
        restartStrategy: CodexAppRestartStrategy = .notifyOnly,
        clientVersion: String = CodexAdapterConstants.defaultClientVersion,
        rpcTimeoutSeconds: TimeInterval = CodexAdapterConstants.defaultRPCTimeoutSeconds,
        loginTimeoutSeconds: TimeInterval = CodexAdapterConstants.defaultLoginTimeoutSeconds,
        desktopTerminateTimeoutSeconds: TimeInterval = CodexAdapterConstants.defaultDesktopTerminateTimeoutSeconds,
        desktopPollIntervalSeconds: TimeInterval = CodexAdapterConstants.defaultDesktopPollIntervalSeconds
    ) {
        self.transport = transport
        self.usesCustomSessionFactory = !(transport is LiveCodexAppServerTransport)
        self.httpTransport = httpTransport
        self.keychain = keychain
        self.lockManager = lockManager
        self.atomicFileStore = atomicFileStore
        self.rollbackFileStore = AtomicFileStore()
        self.desktopController = desktopController
        self.paths = paths
        self.logger = logger
        self.homeDirectory = homeDirectory.standardizedFileURL
        self.codexHomeEnvironmentProvider = codexHomeEnvironmentProvider
        self.customBinaryPath = customBinaryPath
        self.includeSystemBinaryPaths = includeSystemBinaryPaths
        self.pathEnvironmentProvider = pathEnvironmentProvider
        self.clock = clock
        self.restartStrategy = restartStrategy
        self.clientVersion = clientVersion
        self.rpcTimeoutSeconds = rpcTimeoutSeconds
        self.loginTimeoutSeconds = loginTimeoutSeconds
        self.desktopTerminateTimeoutSeconds = desktopTerminateTimeoutSeconds
        self.desktopPollIntervalSeconds = desktopPollIntervalSeconds
    }

    public func setRestartStrategy(_ strategy: CodexAppRestartStrategy) {
        restartStrategy = strategy
    }

    public func purgeCachedState(for accountID: AccountID) {
        subscriptionCache.removeValue(forKey: accountID)
        inFlightRefreshes.removeValue(forKey: accountID)?.cancel()
        let keyPrefix = "\(accountID.rawValue):"
        consumedResetCreditKeys = consumedResetCreditKeys.filter { !$0.hasPrefix(keyPrefix) }
    }

    public static func parseSubscriptionTier(_ raw: String?) -> SubscriptionTier {
        CodexAuthCodec.mapPlanTier(raw)
    }

    private var codexHomeDirectoryURL: URL {
        let envCodexHome: String?
        if let codexHomeEnvironmentProvider {
            envCodexHome = codexHomeEnvironmentProvider()
        } else if homeDirectory == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL {
            envCodexHome = ProcessInfo.processInfo.environment["CODEX_HOME"]
        } else {
            envCodexHome = nil
        }
        return CodexAuthCodec.resolveCodexHomeDirectory(
            homeDirectory: homeDirectory,
            environmentCodexHome: envCodexHome
        )
    }

    private var liveAuthFileURL: URL {
        codexHomeDirectoryURL.appendingPathComponent("auth.json", isDirectory: false)
    }

    private var backupAuthFileURL: URL {
        codexHomeDirectoryURL.appendingPathComponent(".auth.json.turna.bak", isDirectory: false)
    }

    // MARK: - 1. Deterministic Binary Resolver (Zero Interactive Shell)

    public func resolveCodexBinary(forceRefresh: Bool = false) throws -> String {
        if !forceRefresh, let cached = cachedBinary {
            if let currentMtime = Self.executableFileMtimeNanoseconds(at: cached.path),
               currentMtime == cached.mtimeNanoseconds
            {
                return cached.path
            }
            cachedBinary = nil
        }

        let candidates = buildBinaryCandidatePaths()
        for candidate in candidates {
            if let mtime = Self.executableFileMtimeNanoseconds(at: candidate) {
                cachedBinary = CachedBinary(path: candidate, mtimeNanoseconds: mtime)
                return candidate
            }
        }

        throw ProviderAdapterError.binaryNotFound(
            name: "codex",
            message: "Unable to locate executable 'codex' binary in custom path, whitelist, NVM versions, or PATH."
        )
    }

    private func buildBinaryCandidatePaths() -> [String] {
        var result: [String] = []
        var seen = Set<String>()

        func appendUnique(_ path: String) {
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let expanded = (trimmed as NSString).expandingTildeInPath
            if seen.insert(expanded).inserted {
                result.append(expanded)
            }
        }

        if let customBinaryPath {
            appendUnique(customBinaryPath)
        }

        // Fixed high-priority whitelist.
        if includeSystemBinaryPaths {
            appendUnique("/opt/homebrew/bin/codex")
            appendUnique("/usr/local/bin/codex")
        }
        appendUnique(homeDirectory.appendingPathComponent(".local/bin/codex").path)
        appendUnique(homeDirectory.appendingPathComponent(".npm-global/bin/codex").path)
        appendUnique(homeDirectory.appendingPathComponent(".bun/bin/codex").path)
        appendUnique(homeDirectory.appendingPathComponent(".volta/bin/codex").path)

        // Common Node / tool-manager shims and global bin paths absent from minimal GUI PATH.
        appendUnique(homeDirectory.appendingPathComponent(".local/share/mise/shims/codex").path)
        appendUnique(homeDirectory.appendingPathComponent(".asdf/shims/codex").path)
        appendUnique(homeDirectory.appendingPathComponent(".local/share/fnm/aliases/default/bin/codex").path)
        appendUnique(homeDirectory.appendingPathComponent("Library/Application Support/fnm/aliases/default/bin/codex").path)
        appendUnique(homeDirectory.appendingPathComponent("Library/pnpm/codex").path)
        appendUnique(homeDirectory.appendingPathComponent(".local/share/pnpm/codex").path)
        appendUnique(homeDirectory.appendingPathComponent(".nodenv/shims/codex").path)
        appendUnique(homeDirectory.appendingPathComponent(".proto/shims/codex").path)

        // NVM node versions sorted descending by semver.
        let nvmNodeRoot = homeDirectory.appendingPathComponent(".nvm/versions/node", isDirectory: true)
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmNodeRoot.path) {
            let sortedVersions = versions.sorted { Self.compareSemverDescending($0, $1) }
            for version in sortedVersions {
                let candidate = nvmNodeRoot
                    .appendingPathComponent(version, isDirectory: true)
                    .appendingPathComponent("bin/codex", isDirectory: false)
                    .path
                appendUnique(candidate)
            }
        }

        if includeSystemBinaryPaths {
            appendUnique("/Applications/Codex.app/Contents/Resources/codex")
        }

        // PATH split fallback.
        for segment in pathEnvironmentProvider().split(separator: ":") {
            let dir = String(segment)
            guard !dir.isEmpty else { continue }
            appendUnique((dir as NSString).appendingPathComponent("codex"))
        }

        return result
    }

    private static func executableFileMtimeNanoseconds(at path: String) -> Int64? {
        var st: Darwin.stat = .init()
        guard stat(path, &st) == 0 else { return nil }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        guard Darwin.access(path, X_OK) == 0 else { return nil }
        return Int64(st.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_mtimespec.tv_nsec)
    }

    private static func compareSemverDescending(_ lhs: String, _ rhs: String) -> Bool {
        let lParts = parseSemver(lhs)
        let rParts = parseSemver(rhs)
        let count = max(lParts.count, rParts.count)
        for index in 0..<count {
            let l = index < lParts.count ? lParts[index] : 0
            let r = index < rParts.count ? rParts[index] : 0
            if l != r { return l > r }
        }
        return lhs > rhs
    }

    private static func parseSemver(_ raw: String) -> [Int] {
        let stripped = raw.hasPrefix("v") || raw.hasPrefix("V") ? String(raw.dropFirst()) : raw
        return stripped.split(separator: ".").compactMap { segment in
            let digits = segment.prefix(while: \.isNumber)
            return Int(digits)
        }
    }

    // MARK: - 2. Ephemeral Isolated Probe CODEX_HOME & logs_2.sqlite Cleanup

    @discardableResult
    public func sweepOrphanProbeDirectories(
        olderThanSeconds: TimeInterval = CodexAdapterConstants.defaultOrphanProbeMaxAgeSeconds,
        now: Date? = nil
    ) -> Int {
        let currentTime = now ?? clock()
        let root = paths.codexProbesDirURL
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var sweptCount = 0
        for entryURL in entries {
            var st: Darwin.stat = .init()
            guard stat(entryURL.path, &st) == 0 else { continue }
            let mtime = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
            if currentTime.timeIntervalSince1970 - mtime >= olderThanSeconds {
                Self.purgeProbeDirectory(entryURL)
                sweptCount += 1
            }
        }
        return sweptCount
    }

    private func prepareProbeDirectory(credentials: CodexAuthCredentials?) throws -> (dir: URL, initialAuthHash: String?) {
        let probeDir = paths.codexProbesDirURL
            .appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(
            at: probeDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        do {
            _ = Darwin.chmod(probeDir.path, mode_t(0o700))

            let catalogURL = probeDir.appendingPathComponent("switcher-quota-model-catalog.json", isDirectory: false)
            let catalogJSON = """
            {
              "models": [
                {
                  "slug": "gpt-5-codex",
                  "display_name": "GPT-5 Codex",
                  "supported_reasoning_levels": [],
                  "base_instructions": "",
                  "truncation_policy": {
                    "mode": "tokens",
                    "limit": 1
                  },
                  "supported_in_api": false,
                  "priority": 0,
                  "support_verbosity": false,
                  "experimental_supported_tools": [],
                  "shell_type": "disabled",
                  "visibility": "hide",
                  "supports_reasoning_summaries": false,
                  "supports_parallel_tool_calls": false
                }
              ]
            }
            """
            try atomicFileStore.writeData(Data(catalogJSON.utf8), to: catalogURL, permissions: 0o600)

            let escapedCatalogPath = catalogURL.path
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let configTOML = """
            model_catalog_json = "\(escapedCatalogPath)"
            check_for_update_on_startup = false
            """
            try atomicFileStore.writeData(
                Data(configTOML.utf8),
                to: probeDir.appendingPathComponent("config.toml", isDirectory: false),
                permissions: 0o600
            )

            var initialHash: String?
            if let credentials {
                let authData = try CodexAuthCodec.encodeAuthFile(credentials)
                try atomicFileStore.writeData(
                    authData,
                    to: probeDir.appendingPathComponent("auth.json", isDirectory: false),
                    permissions: 0o600
                )
                initialHash = FileFingerprintHelper.sha256HexString(for: authData)
            }
            return (probeDir, initialHash)
        } catch {
            Self.purgeProbeDirectory(probeDir)
            throw error
        }
    }

    private func withIsolatedAppServerSession<T: Sendable>(
        for account: AccountProfile,
        credentials: CodexAuthCredentials,
        operation: @Sendable (any CodexAppServerSession, URL) async throws -> T
    ) async throws -> (value: T, refreshedCredentials: CodexAuthCredentials?) {
        let binaryPath = try resolveCodexBinary()
        let prepared = try prepareProbeDirectory(credentials: credentials)
        let probeDir = prepared.dir
        var session: (any CodexAppServerSession)?

        // Synchronous defer guarantees logs_2.sqlite* and probeDir are ALWAYS removed even on throw/cancellation.
        defer {
            Self.purgeProbeDirectory(probeDir)
        }

        do {
            let env = buildMinimalProcessEnvironment(codexHome: probeDir)
            let opened = try await openSessionWithRetryIfENOENT(
                binaryPath: binaryPath,
                codexHomeURL: probeDir,
                environment: env
            )
            session = opened
            try await performHandshake(on: opened)
            let result = try await operation(opened, probeDir)
            await opened.close()
            session = nil
            let refreshed = try await syncRefreshedProbeAuthIfNeeded(
                probeDir: probeDir,
                initialHash: prepared.initialAuthHash,
                original: credentials,
                slotID: account.credentialSlotID
            )
            return (result, refreshed)
        } catch {
            if let opened = session {
                await opened.close()
                session = nil
            }
            _ = try? await syncRefreshedProbeAuthIfNeeded(
                probeDir: probeDir,
                initialHash: prepared.initialAuthHash,
                original: credentials,
                slotID: account.credentialSlotID
            )
            throw error
        }
    }

    private func openSessionWithRetryIfENOENT(
        binaryPath: String,
        codexHomeURL: URL,
        environment: [String: String]
    ) async throws -> any CodexAppServerSession {
        do {
            return try await transport.openSession(
                executablePath: binaryPath,
                codexHomeURL: codexHomeURL,
                environment: environment
            )
        } catch let error as ProviderAdapterError {
            if case .binaryNotFound = error {
                let reResolved = try resolveCodexBinary(forceRefresh: true)
                return try await transport.openSession(
                    executablePath: reResolved,
                    codexHomeURL: codexHomeURL,
                    environment: environment
                )
            }
            throw error
        }
    }

    private func syncRefreshedProbeAuthIfNeeded(
        probeDir: URL,
        initialHash: String?,
        original: CodexAuthCredentials,
        slotID: String
    ) async throws -> CodexAuthCredentials? {
        let authURL = probeDir.appendingPathComponent("auth.json", isDirectory: false)
        guard let currentData = try? Data(contentsOf: authURL) else { return nil }
        let currentHash = FileFingerprintHelper.sha256HexString(for: currentData)
        guard currentHash != initialHash,
              let parsed = CodexAuthCodec.parseAuthFile(from: currentData)
        else {
            return nil
        }
        guard Self.isFresherOrDistinct(candidate: parsed.credentials, than: original) else {
            return nil
        }
        var merged = parsed.credentials
        if merged.userID == nil {
            merged.userID = original.userID
        }
        merged.accountID = CodexAuthCodec.nonEmpty(original.accountID) ?? merged.accountID
        merged.rawTokensExtraJSON = CodexAuthCodec.mergeRawTokensExtraJSON(
            primary: merged.rawTokensExtraJSON,
            fallback: original.rawTokensExtraJSON
        )
        try await keychain.writeCredentials(.codex(merged), slotID: slotID)
        return merged
    }

    private static func purgeProbeDirectory(_ probeDir: URL) {
        let explicitSQLiteFiles = [
            "logs_2.sqlite",
            "logs_2.sqlite-wal",
            "logs_2.sqlite-shm",
        ]
        for filename in explicitSQLiteFiles {
            let path = probeDir.appendingPathComponent(filename, isDirectory: false).path
            _ = Darwin.truncate(path, 0)
            _ = Darwin.unlink(path)
        }

        if let children = try? FileManager.default.contentsOfDirectory(at: probeDir, includingPropertiesForKeys: nil) {
            for child in children {
                let name = child.lastPathComponent.lowercased()
                if name.contains(".sqlite") || name.hasSuffix(".log") {
                    _ = Darwin.truncate(child.path, 0)
                    _ = Darwin.unlink(child.path)
                }
            }
        }
        try? FileManager.default.removeItem(at: probeDir)
    }

    private func buildMinimalProcessEnvironment(codexHome: URL) -> [String: String] {
        [
            "CODEX_HOME": codexHome.path,
            "PATH": Self.augmentedProcessPATH(
                basePATH: pathEnvironmentProvider(),
                homePath: homeDirectory.path
            ),
            "HOME": homeDirectory.path,
            "NO_COLOR": "1",
        ]
    }

    internal static func augmentedProcessPATH(
        basePATH: String?,
        homePath: String,
        extraDirectories: [String] = []
    ) -> String {
        var segments: [String] = []
        var seen = Set<String>()

        func appendSegment(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if seen.insert(trimmed).inserted {
                segments.append(trimmed)
            }
        }

        if let basePATH, !basePATH.isEmpty {
            for part in basePATH.split(separator: ":") {
                appendSegment(String(part))
            }
        } else {
            appendSegment("/usr/bin")
            appendSegment("/bin")
        }

        let normalizedHome = homePath.hasSuffix("/") ? String(homePath.dropLast()) : homePath
        appendSegment("/opt/homebrew/bin")
        appendSegment("/usr/local/bin")
        appendSegment("\(normalizedHome)/.local/bin")
        appendSegment("\(normalizedHome)/.bun/bin")
        for extra in extraDirectories {
            appendSegment(extra)
        }
        return segments.joined(separator: ":")
    }

    private func performHandshake(on session: any CodexAppServerSession) async throws {
        let params: JSONValue = .object([
            "clientInfo": .object([
                "name": .string("turna"),
                "version": .string(clientVersion),
            ]),
        ])
        do {
            _ = try await session.sendRequest(method: "initialize", params: params, timeoutSeconds: rpcTimeoutSeconds)
            try await session.sendNotification(method: "initialized", params: nil)
        } catch let rpcError as CodexJSONRPCError {
            throw Self.mapRPCError(rpcError, context: "initialize")
        }
    }

    // MARK: - 3. Quota Fetching (Direct HTTP Primary + App-Server Fallback) & Subscription Cache (6h TTL)

    private struct ProbeQuotaPayload: Sendable {
        let accountRead: JSONValue?
        let rateLimits: JSONValue
    }

    private struct WhamForbiddenFallbackError: Error, Sendable {
        let underlyingError: ProviderAdapterError
    }

    private func shouldUseDirectHTTP(for credentials: CodexAuthCredentials) -> Bool {
        guard !usesCustomSessionFactory else { return false }
        let mode = credentials.authMode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard mode != "apikey" else { return false }
        return !credentials.accessToken.isEmpty || !credentials.refreshToken.isEmpty
    }

    public func fetchQuota(for account: AccountProfile) async throws -> QuotaSnapshot {
        try validateProvider(account)
        var credentials = try await requireCodexCredentials(for: account)
        if let pendingPrevToken = credentials.pendingLiveSyncFromRefreshToken {
            credentials = try await syncLiveAuthFileAndClearPending(
                for: account,
                credentials: credentials,
                previousRefreshToken: pendingPrevToken
            )
        }

        if shouldUseDirectHTTP(for: credentials) {
            do {
                return try await fetchQuotaViaWhamHTTP(for: account, credentials: credentials)
            } catch is CancellationError {
                throw CancellationError()
            } catch let forbidden as WhamForbiddenFallbackError {
                if (try? resolveCodexBinary()) != nil {
                    logger.warning(
                        category: "codex.quota",
                        "Direct /wham/usage returned non-quarantinable HTTP 403; falling back to codex app-server."
                    )
                    let latestCreds = (try? await readCodexCredentials(slotID: account.credentialSlotID)) ?? credentials
                    do {
                        return try await fetchQuotaViaAppServer(for: account, credentials: latestCreds)
                    } catch let fallbackError as ProviderAdapterError {
                        if case .binaryNotFound = fallbackError {
                            throw forbidden.underlyingError
                        }
                        throw fallbackError
                    }
                }
                throw forbidden.underlyingError
            } catch let error as ProviderAdapterError {
                switch error {
                case .invalidResponse, .unsupportedOperation:
                    if (try? resolveCodexBinary()) != nil {
                        logger.warning(
                            category: "codex.quota",
                            "Direct /wham/usage unsupported or unparseable (\(error.localizedDescription)); falling back to codex app-server."
                        )
                        let latestCreds = (try? await readCodexCredentials(slotID: account.credentialSlotID)) ?? credentials
                        return try await fetchQuotaViaAppServer(for: account, credentials: latestCreds)
                    }
                    throw error
                case .quarantinable, .rateLimited, .transientNetwork, .missingCredentials, .mismatchedProvider, .binaryNotFound, .switchTransactionFailed:
                    throw error
                }
            } catch {
                // Propagate non-ProviderAdapterError (e.g. raw URLError) without blindly spawning codex app-server.
                throw error
            }
        }

        return try await fetchQuotaViaAppServer(for: account, credentials: credentials)
    }

    private func fetchQuotaViaWhamHTTP(
        for account: AccountProfile,
        credentials initialCredentials: CodexAuthCredentials
    ) async throws -> QuotaSnapshot {
        var activeCreds = initialCredentials
        let preCheckNow = clock()
        let accessTokenExp = CodexAuthCodec.decodeJWTClaims(activeCreds.accessToken)?.expiresAt
        let needsPreRefresh: Bool = {
            guard !activeCreds.refreshToken.isEmpty else { return false }
            if activeCreds.accessToken.isEmpty { return true }
            if let exp = accessTokenExp {
                return exp.timeIntervalSince(preCheckNow) <= CodexAdapterConstants.directHTTPPreRefreshThresholdSeconds
            }
            return false
        }()

        if needsPreRefresh {
            do {
                _ = try await refreshCredentialsIfNeeded(
                    for: account,
                    isActive: account.health == .active,
                    force: true,
                    now: preCheckNow
                )
                activeCreds = try await requireCodexCredentials(for: account)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as ProviderAdapterError {
                if case .quarantinable = error {
                    throw error
                }
                // If access token is already expired or empty we cannot proceed with it.
                if activeCreds.accessToken.isEmpty || (accessTokenExp != nil && accessTokenExp! <= preCheckNow) {
                    throw error
                }
            }
        }

        guard !activeCreds.accessToken.isEmpty else {
            throw ProviderAdapterError.quarantinable(
                reason: .invalidToken,
                message: "Codex account has no usable access_token for /wham/usage."
            )
        }

        var response = try await sendWhamUsageRequest(for: account, credentials: activeCreds)

        if response.statusCode == 401 {
            guard !activeCreds.refreshToken.isEmpty else {
                throw ProviderAdapterError.quarantinable(
                    reason: .invalidToken,
                    message: "Codex /wham/usage returned HTTP 401 and no refresh_token is available."
                )
            }
            // If another concurrent call already refreshed Keychain, reuse it first; otherwise refresh once.
            if let latest = try await readCodexCredentials(slotID: account.credentialSlotID),
               !latest.accessToken.isEmpty,
               latest.accessToken != activeCreds.accessToken
            {
                activeCreds = latest
            } else {
                _ = try await refreshCredentialsIfNeeded(
                    for: account,
                    isActive: account.health == .active,
                    force: true,
                    now: clock()
                )
                activeCreds = try await requireCodexCredentials(for: account)
            }
            response = try await sendWhamUsageRequest(for: account, credentials: activeCreds)
            if response.statusCode == 401 {
                throw ProviderAdapterError.quarantinable(
                    reason: .invalidToken,
                    message: "Codex /wham/usage returned HTTP 401 after OAuth token refresh."
                )
            }
        }

        switch response.statusCode {
        case 200...299:
            break
        case 429:
            throw ProviderAdapterError.rateLimited(
                retryAfterSeconds: Self.parseRetryAfterSeconds(response),
                message: "Codex /wham/usage returned HTTP 429."
            )
        case 403:
            let bodyLower = String(decoding: response.body.prefix(512), as: UTF8.self).lowercased()
            if bodyLower.contains("suspended") || bodyLower.contains("deactivated") || bodyLower.contains("banned") {
                throw ProviderAdapterError.quarantinable(
                    reason: .accountSuspended,
                    message: "Codex /wham/usage returned HTTP 403 (account suspended)."
                )
            }
            if bodyLower.contains("token_revoked") || bodyLower.contains("revoked") {
                throw ProviderAdapterError.quarantinable(
                    reason: .revoked,
                    message: "Codex /wham/usage returned HTTP 403 (token revoked)."
                )
            }
            throw WhamForbiddenFallbackError(
                underlyingError: .transientNetwork(
                    message: "Codex /wham/usage returned HTTP 403."
                )
            )
        case 404, 410:
            throw ProviderAdapterError.unsupportedOperation(
                "Codex /wham/usage returned HTTP \(response.statusCode)."
            )
        default:
            throw ProviderAdapterError.transientNetwork(
                message: "Codex /wham/usage returned HTTP \(response.statusCode)."
            )
        }

        if Self.isHTMLResponse(response) {
            throw ProviderAdapterError.transientNetwork(
                message: "Codex /wham/usage returned an HTML page (possible captive portal or proxy intercept)."
            )
        }

        let observedAt = clock()
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: response.body),
              let root = json.objectValue
        else {
            throw ProviderAdapterError.invalidResponse(
                message: "Codex /wham/usage returned malformed JSON."
            )
        }

        let rateLimitObj = root["rate_limit"]?.objectValue ?? root["rateLimit"]?.objectValue
        let rawPrimary = parseWhamWindow(
            rateLimitObj?["primary_window"] ?? rateLimitObj?["primaryWindow"],
            defaultWindowSeconds: nil,
            observedAt: observedAt
        )
        let rawSecondary = parseWhamWindow(
            rateLimitObj?["secondary_window"] ?? rateLimitObj?["secondaryWindow"],
            defaultWindowSeconds: nil,
            observedAt: observedAt
        )
        guard let normalizedWindows = Self.normalizeQuotaWindows(rawPrimary: rawPrimary, rawSecondary: rawSecondary) else {
            throw ProviderAdapterError.invalidResponse(
                message: "Codex /wham/usage response contained no valid rate limit windows."
            )
        }
        let primaryWindow = normalizedWindows.primary
        let secondaryWindow = normalizedWindows.secondary

        let modelBuckets = parseWhamAdditionalRateLimits(
            root["additional_rate_limits"] ?? root["additionalRateLimits"],
            observedAt: observedAt
        )

        let inlineResetObj = root["rate_limit_reset_credits"] ?? root["rateLimitResetCredits"]
        let inlineLastConsumedAt = CodexAuthCodec.parseFlexibleDate(
            inlineResetObj?["last_consumed_at"] ?? inlineResetObj?["lastConsumedAt"]
        )
        let resetCredits: ResetCreditsInfo?
        switch await fetchWhamResetCredits(for: account, credentials: activeCreds, now: observedAt) {
        case let .parsed(fetched):
            if let fetched {
                resetCredits = ResetCreditsInfo(
                    availableCount: fetched.availableCount,
                    expiresAt: fetched.expiresAt,
                    lastConsumedAt: fetched.lastConsumedAt ?? inlineLastConsumedAt,
                    autoConsumeEligible: fetched.availableCount > 0,
                    nextCreditID: fetched.nextCreditID
                )
            } else {
                resetCredits = nil
            }
        case .unavailable:
            resetCredits = parseResetCredits(
                inlineResetObj,
                now: observedAt
            )
        }

        let rawPlan = CodexAuthCodec.nonEmpty(root["plan_type"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(root["planType"]?.stringValue)
            ?? account.rawTier
        let mappedTier = CodexAuthCodec.mapPlanTier(rawPlan)

        return QuotaSnapshot(
            accountID: account.id,
            provider: .codex,
            fetchedAt: observedAt,
            primaryWindow: primaryWindow,
            secondaryWindow: secondaryWindow,
            modelBuckets: modelBuckets,
            tier: mappedTier == .unknown ? account.subscriptionTier : mappedTier,
            rawTier: rawPlan,
            resetCredits: resetCredits,
            extraUsage: nil,
            source: .codexWhamHTTP,
            partialError: nil
        )
    }

    private func sendWhamUsageRequest(
        for account: AccountProfile,
        credentials: CodexAuthCredentials
    ) async throws -> HTTPResponse {
        var headers: [String: String] = [
            "Authorization": "Bearer \(credentials.accessToken)",
            "Accept": "application/json",
            "User-Agent": CodexAdapterConstants.directHTTPUserAgent,
        ]
        if let chatGPTAccountID = resolvedChatGPTAccountID(for: account, credentials: credentials) {
            headers["ChatGPT-Account-Id"] = chatGPTAccountID
        }
        let request = HTTPRequest(
            url: CodexAdapterConstants.whamUsageEndpoint,
            method: .get,
            headers: headers,
            timeoutSeconds: rpcTimeoutSeconds
        )
        return try await httpTransport.send(request)
    }

    private enum WhamResetCreditsFetchOutcome: Sendable {
        case parsed(ResetCreditsInfo?)
        case unavailable
    }

    private struct ParsedResetCreditItem: Sendable {
        let id: String?
        let expiresAt: Date
    }

    private func fetchWhamResetCredits(
        for account: AccountProfile,
        credentials: CodexAuthCredentials,
        now: Date
    ) async -> WhamResetCreditsFetchOutcome {
        var headers: [String: String] = [
            "Authorization": "Bearer \(credentials.accessToken)",
            "Accept": "application/json",
            "OpenAI-Beta": "codex-1",
            "originator": "Codex Desktop",
            "User-Agent": CodexAdapterConstants.directHTTPUserAgent,
        ]
        if let chatGPTAccountID = resolvedChatGPTAccountID(for: account, credentials: credentials) {
            headers["ChatGPT-Account-ID"] = chatGPTAccountID
        }
        let request = HTTPRequest(
            url: CodexAdapterConstants.whamResetCreditsEndpoint,
            method: .get,
            headers: headers,
            timeoutSeconds: CodexAdapterConstants.resetCreditsTimeoutSeconds
        )
        guard let response = try? await httpTransport.send(request),
              (200...299).contains(response.statusCode),
              let json = try? JSONDecoder().decode(JSONValue.self, from: response.body)
        else {
            return .unavailable
        }
        return .parsed(Self.parseResetCreditsArrayPayload(json, now: now))
    }

    private static func parseResetCreditsArrayPayload(_ json: JSONValue, now: Date) -> ResetCreditsInfo? {
        var rawItems: [JSONValue]?
        var lastConsumedAt: Date?

        switch json {
        case let .array(items):
            rawItems = items
        case let .object(dict):
            lastConsumedAt = CodexAuthCodec.parseFlexibleDate(dict["last_consumed_at"] ?? dict["lastConsumedAt"])
            for key in ["credits", "reset_credits", "resetCredits", "available_credits", "availableCredits", "items", "data"] {
                if case let .array(items)? = dict[key] {
                    rawItems = items
                    break
                }
            }
        default:
            break
        }

        guard let rawItems else { return nil }
        var available: [ParsedResetCreditItem] = []
        for item in rawItems {
            guard let obj = item.objectValue else { continue }
            if obj["consumed"]?.boolValue == true
                || obj["is_consumed"]?.boolValue == true
                || obj["used"]?.boolValue == true
            {
                continue
            }
            guard let status = CodexAuthCodec.nonEmpty(obj["status"]?.stringValue)?.lowercased(),
                  status == "available"
            else {
                continue
            }
            if let resetType = CodexAuthCodec.nonEmpty(
                obj["reset_type"]?.stringValue ?? obj["resetType"]?.stringValue
            )?.lowercased() {
                let matchesCodexRateLimit = resetType.contains("codex")
                    || resetType == "rate_limit"
                    || resetType == "rate_limits"
                guard matchesCodexRateLimit else { continue }
            }
            guard let expiresAt = CodexAuthCodec.parseFlexibleDate(obj["expires_at"] ?? obj["expiresAt"]),
                  expiresAt > now
            else {
                continue
            }
            let creditID = CodexAuthCodec.nonEmpty(
                obj["id"]?.stringValue
                    ?? obj["credit_id"]?.stringValue
                    ?? obj["creditId"]?.stringValue
            )
            available.append(ParsedResetCreditItem(id: creditID, expiresAt: expiresAt))
        }

        guard !available.isEmpty else { return nil }
        available.sort { lhs, rhs in
            if lhs.expiresAt != rhs.expiresAt {
                return lhs.expiresAt < rhs.expiresAt
            }
            return (lhs.id ?? "") < (rhs.id ?? "")
        }
        let earliest = available[0]
        return ResetCreditsInfo(
            availableCount: available.count,
            expiresAt: earliest.expiresAt,
            lastConsumedAt: lastConsumedAt,
            autoConsumeEligible: available.count > 0,
            nextCreditID: earliest.id
        )
    }

    private static func isWeeklyWindowSeconds(_ seconds: Int?) -> Bool {
        guard let seconds else { return false }
        return (518_400...691_200).contains(seconds)
    }

    private static func normalizeQuotaWindows(
        rawPrimary: QuotaWindow?,
        rawSecondary: QuotaWindow?
    ) -> (primary: QuotaWindow, secondary: QuotaWindow?)? {
        switch (rawPrimary, rawSecondary) {
        case (nil, nil):
            return nil

        case let (p?, nil):
            if isWeeklyWindowSeconds(p.windowSeconds) {
                return (
                    primary: QuotaWindow(utilization: p.utilization, resetsAt: p.resetsAt, windowSeconds: 604_800),
                    secondary: nil
                )
            }
            return (
                primary: QuotaWindow(utilization: p.utilization, resetsAt: p.resetsAt, windowSeconds: p.windowSeconds ?? 18_000),
                secondary: nil
            )

        case let (nil, s?):
            let normalizedSeconds: Int
            if isWeeklyWindowSeconds(s.windowSeconds) || s.windowSeconds == nil {
                normalizedSeconds = 604_800
            } else {
                normalizedSeconds = s.windowSeconds!
            }
            return (
                primary: QuotaWindow(utilization: s.utilization, resetsAt: s.resetsAt, windowSeconds: normalizedSeconds),
                secondary: nil
            )

        case let (p?, s?):
            let pIsWeekly = isWeeklyWindowSeconds(p.windowSeconds)
            let sIsWeekly = isWeeklyWindowSeconds(s.windowSeconds)
            if pIsWeekly && !sIsWeekly {
                let normPrimary = QuotaWindow(
                    utilization: s.utilization,
                    resetsAt: s.resetsAt,
                    windowSeconds: s.windowSeconds ?? 18_000
                )
                let normSecondary = QuotaWindow(
                    utilization: p.utilization,
                    resetsAt: p.resetsAt,
                    windowSeconds: 604_800
                )
                return (primary: normPrimary, secondary: normSecondary)
            }
            let normPrimary = QuotaWindow(
                utilization: p.utilization,
                resetsAt: p.resetsAt,
                windowSeconds: pIsWeekly ? 604_800 : (p.windowSeconds ?? 18_000)
            )
            let normSecondary = QuotaWindow(
                utilization: s.utilization,
                resetsAt: s.resetsAt,
                windowSeconds: sIsWeekly ? 604_800 : (s.windowSeconds ?? 604_800)
            )
            return (primary: normPrimary, secondary: normSecondary)
        }
    }

    private static func formatAdditionalBucketDisplayName(
        base: String,
        windowSeconds: Int?,
        fallbackSuffix: String
    ) -> String {
        guard let seconds = windowSeconds, seconds > 0 else {
            return "\(base) (\(fallbackSuffix))"
        }
        if isWeeklyWindowSeconds(seconds) {
            return "\(base) (7d)"
        }
        if seconds == 18_000 {
            return "\(base) (5h)"
        }
        if seconds % 86_400 == 0 {
            return "\(base) (\(seconds / 86_400)d)"
        }
        if seconds % 3_600 == 0 {
            return "\(base) (\(seconds / 3_600)h)"
        }
        return "\(base) (\(fallbackSuffix))"
    }

    private static func appendAdditionalModelBuckets(
        into buckets: inout [ModelQuotaBucket],
        bucketID: String,
        displayName: String,
        rawPrimary: QuotaWindow?,
        rawSecondary: QuotaWindow?
    ) {
        switch (rawPrimary, rawSecondary) {
        case (nil, nil):
            return
        case let (p?, nil):
            let normalized = isWeeklyWindowSeconds(p.windowSeconds)
                ? QuotaWindow(utilization: p.utilization, resetsAt: p.resetsAt, windowSeconds: 604_800)
                : p
            buckets.append(ModelQuotaBucket(bucketID: bucketID, displayName: displayName, window: normalized))
        case let (nil, s?):
            let normalized = isWeeklyWindowSeconds(s.windowSeconds)
                ? QuotaWindow(utilization: s.utilization, resetsAt: s.resetsAt, windowSeconds: 604_800)
                : s
            buckets.append(ModelQuotaBucket(bucketID: bucketID, displayName: displayName, window: normalized))
        case let (p?, s?):
            guard let norm = normalizeQuotaWindows(rawPrimary: p, rawSecondary: s),
                  let secondary = norm.secondary
            else {
                return
            }
            buckets.append(ModelQuotaBucket(
                bucketID: bucketID,
                displayName: formatAdditionalBucketDisplayName(base: displayName, windowSeconds: norm.primary.windowSeconds, fallbackSuffix: "5h"),
                window: norm.primary
            ))
            let secondarySuffix = isWeeklyWindowSeconds(secondary.windowSeconds) ? "7d" : "secondary"
            buckets.append(ModelQuotaBucket(
                bucketID: "\(bucketID)_\(secondarySuffix)",
                displayName: formatAdditionalBucketDisplayName(base: displayName, windowSeconds: secondary.windowSeconds, fallbackSuffix: "7d"),
                window: secondary
            ))
        }
    }

    private func parseWhamWindow(
        _ value: JSONValue?,
        defaultWindowSeconds: Int?,
        observedAt: Date
    ) -> QuotaWindow? {
        guard let obj = value?.objectValue else { return nil }
        guard let usedPercent = obj["used_percent"]?.doubleValue ?? obj["usedPercent"]?.doubleValue else {
            return nil
        }
        let resetAfterDate = (obj["reset_after_seconds"]?.doubleValue ?? obj["resetAfterSeconds"]?.doubleValue)
            .flatMap { secs in (secs.isFinite && secs > 0) ? observedAt.addingTimeInterval(secs) : nil }
        let resetsAt = CodexAuthCodec.parseFlexibleDate(obj["reset_at"] ?? obj["resets_at"] ?? obj["resetsAt"])
            ?? resetAfterDate
        let windowSeconds: Int?
        if let secs = obj["limit_window_seconds"]?.intValue
            ?? obj["limitWindowSeconds"]?.intValue
            ?? obj["window_seconds"]?.intValue
            ?? obj["windowSeconds"]?.intValue,
           secs > 0
        {
            windowSeconds = secs
        } else if let mins = obj["window_duration_mins"]?.intValue ?? obj["windowDurationMins"]?.intValue,
                  mins > 0
        {
            windowSeconds = mins * 60
        } else {
            windowSeconds = defaultWindowSeconds
        }
        return QuotaWindow(utilization: usedPercent / 100.0, resetsAt: resetsAt, windowSeconds: windowSeconds)
    }

    private func parseWhamAdditionalRateLimits(
        _ value: JSONValue?,
        observedAt: Date
    ) -> [ModelQuotaBucket] {
        guard let value else { return [] }
        var buckets: [ModelQuotaBucket] = []

        switch value {
        case let .array(items):
            for item in items {
                guard let obj = item.objectValue else { continue }
                let rawLimitID = CodexAuthCodec.nonEmpty(obj["limit_id"]?.stringValue)
                    ?? CodexAuthCodec.nonEmpty(obj["limitId"]?.stringValue)
                    ?? CodexAuthCodec.nonEmpty(obj["metered_feature"]?.stringValue)
                    ?? CodexAuthCodec.nonEmpty(obj["meteredFeature"]?.stringValue)
                    ?? CodexAuthCodec.nonEmpty(obj["id"]?.stringValue)
                let rawDisplayName = CodexAuthCodec.nonEmpty(obj["limit_name"]?.stringValue)
                    ?? CodexAuthCodec.nonEmpty(obj["limitName"]?.stringValue)
                    ?? CodexAuthCodec.nonEmpty(obj["display_name"]?.stringValue)
                    ?? CodexAuthCodec.nonEmpty(obj["displayName"]?.stringValue)
                    ?? CodexAuthCodec.nonEmpty(obj["name"]?.stringValue)
                guard let bucketID = rawLimitID ?? rawDisplayName else { continue }
                if bucketID.lowercased() == "codex"
                    || obj["metered_feature"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "codex"
                    || obj["limit_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "codex"
                {
                    continue
                }
                let subRateLimit = obj["rate_limit"]?.objectValue ?? obj["rateLimit"]?.objectValue
                let primarySource = subRateLimit?["primary_window"]
                    ?? subRateLimit?["primaryWindow"]
                    ?? obj["primary_window"]
                    ?? obj["primaryWindow"]
                    ?? obj["primary"]
                let secondarySource = subRateLimit?["secondary_window"]
                    ?? subRateLimit?["secondaryWindow"]
                    ?? obj["secondary_window"]
                    ?? obj["secondaryWindow"]
                    ?? obj["secondary"]

                let primaryWindow = parseWhamWindow(
                    primarySource ?? (secondarySource == nil ? item : nil),
                    defaultWindowSeconds: nil,
                    observedAt: observedAt
                )
                let secondaryWindow = parseWhamWindow(
                    secondarySource,
                    defaultWindowSeconds: nil,
                    observedAt: observedAt
                )
                Self.appendAdditionalModelBuckets(
                    into: &buckets,
                    bucketID: bucketID,
                    displayName: rawDisplayName ?? bucketID,
                    rawPrimary: primaryWindow,
                    rawSecondary: secondaryWindow
                )
            }

        case let .object(dict):
            for limitID in dict.keys.sorted() {
                if limitID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "codex" {
                    continue
                }
                guard let entry = dict[limitID] else { continue }
                let subRateLimit = entry["rate_limit"]?.objectValue ?? entry["rateLimit"]?.objectValue
                let primarySource = subRateLimit?["primary_window"]
                    ?? subRateLimit?["primaryWindow"]
                    ?? entry["primary_window"]
                    ?? entry["primaryWindow"]
                    ?? entry["primary"]
                let secondarySource = subRateLimit?["secondary_window"]
                    ?? subRateLimit?["secondaryWindow"]
                    ?? entry["secondary_window"]
                    ?? entry["secondaryWindow"]
                    ?? entry["secondary"]

                let primaryWindow = parseWhamWindow(
                    primarySource ?? (secondarySource == nil ? entry : nil),
                    defaultWindowSeconds: nil,
                    observedAt: observedAt
                )
                let secondaryWindow = parseWhamWindow(
                    secondarySource,
                    defaultWindowSeconds: nil,
                    observedAt: observedAt
                )
                let displayName = CodexAuthCodec.nonEmpty(entry["limit_name"]?.stringValue)
                    ?? CodexAuthCodec.nonEmpty(entry["limitName"]?.stringValue)
                    ?? CodexAuthCodec.nonEmpty(entry["display_name"]?.stringValue)
                    ?? CodexAuthCodec.nonEmpty(entry["displayName"]?.stringValue)
                    ?? CodexAuthCodec.nonEmpty(entry["name"]?.stringValue)
                    ?? limitID
                Self.appendAdditionalModelBuckets(
                    into: &buckets,
                    bucketID: limitID,
                    displayName: displayName,
                    rawPrimary: primaryWindow,
                    rawSecondary: secondaryWindow
                )
            }

        default:
            break
        }

        return buckets
    }

    private func fetchQuotaViaAppServer(
        for account: AccountProfile,
        credentials: CodexAuthCredentials
    ) async throws -> QuotaSnapshot {
        let probeResult = try await withIsolatedAppServerSession(for: account, credentials: credentials) { session, _ in
            let accountRead: JSONValue?
            do {
                accountRead = try await self.callAccountRead(on: session, refreshToken: false)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Do not fail fetchQuota if account/read throws; proceed to account/rateLimits/read.
                accountRead = nil
            }
            let rateLimits = try await self.callRateLimitsRead(on: session)
            return ProbeQuotaPayload(accountRead: accountRead, rateLimits: rateLimits)
        }

        let observedAt = clock()
        let activeCreds = probeResult.refreshedCredentials ?? credentials
        var snapshot = try parseRateLimitsSnapshot(
            payload: probeResult.value.rateLimits,
            accountReadPayload: probeResult.value.accountRead,
            account: account,
            observedAt: observedAt
        )

        // Optional 6-hour cached subscription enrichment (HTTP 403/429 sets partialError without failing).
        let subscriptionOutcome = await fetchOrReadCachedSubscription(
            for: account,
            credentials: activeCreds,
            now: observedAt
        )
        let resolvedTier = subscriptionOutcome.tier != .unknown ? subscriptionOutcome.tier : snapshot.tier
        let resolvedRawTier = subscriptionOutcome.rawTier ?? snapshot.rawTier
        let mergedPartialError = Self.mergePartialErrors(snapshot.partialError, subscriptionOutcome.partialError)

        if resolvedTier != snapshot.tier || resolvedRawTier != snapshot.rawTier || mergedPartialError != snapshot.partialError {
            snapshot = QuotaSnapshot(
                accountID: snapshot.accountID,
                provider: snapshot.provider,
                fetchedAt: snapshot.fetchedAt,
                primaryWindow: snapshot.primaryWindow,
                secondaryWindow: snapshot.secondaryWindow,
                modelBuckets: snapshot.modelBuckets,
                tier: resolvedTier,
                rawTier: resolvedRawTier,
                resetCredits: snapshot.resetCredits,
                extraUsage: snapshot.extraUsage,
                source: snapshot.source,
                partialError: mergedPartialError
            )
        }

        return snapshot
    }

    private func callAccountRead(
        on session: any CodexAppServerSession,
        refreshToken: Bool
    ) async throws -> JSONValue {
        do {
            let response = try await session.sendRequest(
                method: "account/read",
                params: .object(["refreshToken": .bool(refreshToken)]),
                timeoutSeconds: rpcTimeoutSeconds
            )
            if response["requiresOpenaiAuth"]?.boolValue == true,
               response["account"] == nil || response["account"] == .null
            {
                throw ProviderAdapterError.quarantinable(
                    reason: .invalidToken,
                    message: "Codex account/read indicated requiresOpenaiAuth with no active account."
                )
            }
            return response
        } catch let rpcError as CodexJSONRPCError {
            throw Self.mapRPCError(rpcError, context: "account/read")
        }
    }

    private func callRateLimitsRead(on session: any CodexAppServerSession) async throws -> JSONValue {
        do {
            return try await session.sendRequest(
                method: "account/rateLimits/read",
                params: .object([:]),
                timeoutSeconds: rpcTimeoutSeconds
            )
        } catch let rpcError as CodexJSONRPCError {
            throw Self.mapRPCError(rpcError, context: "account/rateLimits/read")
        }
    }

    private func parseRateLimitsSnapshot(
        payload: JSONValue,
        accountReadPayload: JSONValue?,
        account: AccountProfile,
        observedAt: Date
    ) throws -> QuotaSnapshot {
        let legacyRateLimits = payload["rateLimits"]?.objectValue
        let byLimit = payload["rateLimitsByLimitId"]?.objectValue
            ?? legacyRateLimits?["rateLimitsByLimitId"]?.objectValue
            ?? [:]
        let codexByLimit = byLimit["codex"]?.objectValue

        let rateLimitsRoot: [String: JSONValue]
        if let codexByLimit,
           parseWindow(codexByLimit["primary"], defaultWindowSeconds: nil) != nil
               || parseWindow(codexByLimit["secondary"], defaultWindowSeconds: nil) != nil
        {
            rateLimitsRoot = codexByLimit
        } else if let legacyRateLimits {
            rateLimitsRoot = legacyRateLimits
        } else if let codexByLimit {
            rateLimitsRoot = codexByLimit
        } else {
            rateLimitsRoot = payload.objectValue ?? [:]
        }

        let rawPrimary = parseWindow(rateLimitsRoot["primary"], defaultWindowSeconds: nil)
        let rawSecondary = parseWindow(rateLimitsRoot["secondary"], defaultWindowSeconds: nil)
        guard let normalized = Self.normalizeQuotaWindows(rawPrimary: rawPrimary, rawSecondary: rawSecondary) else {
            throw ProviderAdapterError.invalidResponse(message: "Codex rateLimits response missing valid windows.")
        }
        let primary = normalized.primary
        let secondary = normalized.secondary

        var buckets: [ModelQuotaBucket] = []
        for limitID in byLimit.keys.sorted() {
            if limitID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "codex" {
                continue
            }
            guard let entry = byLimit[limitID] else { continue }
            let primarySource = entry["primary"]
            let secondarySource = entry["secondary"]
            let bucketPrimary = parseWindow(primarySource ?? (secondarySource == nil ? entry : nil), defaultWindowSeconds: nil)
            let bucketSecondary = parseWindow(secondarySource, defaultWindowSeconds: nil)
            let displayName = CodexAuthCodec.nonEmpty(entry["limitName"]?.stringValue)
                ?? CodexAuthCodec.nonEmpty(entry["displayName"]?.stringValue)
                ?? CodexAuthCodec.nonEmpty(entry["model"]?.stringValue)
                ?? limitID
            Self.appendAdditionalModelBuckets(
                into: &buckets,
                bucketID: limitID,
                displayName: displayName,
                rawPrimary: bucketPrimary,
                rawSecondary: bucketSecondary
            )
        }

        let resetCreditCandidates: [JSONValue?] = [
            rateLimitsRoot["resetCredits"],
            rateLimitsRoot["resetCredit"],
            rateLimitsRoot["rateLimitResetCredits"],
            rateLimitsRoot["rate_limit_reset_credits"],
            legacyRateLimits?["resetCredits"],
            legacyRateLimits?["resetCredit"],
            legacyRateLimits?["rateLimitResetCredits"],
            legacyRateLimits?["rate_limit_reset_credits"],
            payload["resetCredits"],
            payload["rate_limit_reset_credits"],
            rateLimitsRoot["credits"],
            legacyRateLimits?["credits"],
        ]
        let resetCredits = resetCreditCandidates.lazy
            .compactMap { self.parseResetCredits($0, now: observedAt) }
            .first

        let rawPlan = CodexAuthCodec.nonEmpty(rateLimitsRoot["planType"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(rateLimitsRoot["plan_type"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(legacyRateLimits?["planType"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(legacyRateLimits?["plan_type"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(accountReadPayload?["account"]?["planType"]?.stringValue)
            ?? account.rawTier
        let tier = CodexAuthCodec.mapPlanTier(rawPlan)

        return QuotaSnapshot(
            accountID: account.id,
            provider: .codex,
            fetchedAt: observedAt,
            primaryWindow: primary,
            secondaryWindow: secondary,
            modelBuckets: buckets,
            tier: tier == .unknown ? account.subscriptionTier : tier,
            rawTier: rawPlan,
            resetCredits: resetCredits,
            extraUsage: nil,
            source: .codexAppServer,
            partialError: nil
        )
    }

    private func parseWindow(_ value: JSONValue?, defaultWindowSeconds: Int?) -> QuotaWindow? {
        guard let obj = value?.objectValue else { return nil }
        guard let usedPercent = obj["usedPercent"]?.doubleValue ?? obj["used_percent"]?.doubleValue else {
            return nil
        }
        let resetsAt = CodexAuthCodec.parseFlexibleDate(obj["resetsAt"] ?? obj["resets_at"] ?? obj["reset_at"])
        let windowSeconds: Int?
        if let secs = obj["limitWindowSeconds"]?.intValue
            ?? obj["limit_window_seconds"]?.intValue
            ?? obj["windowSeconds"]?.intValue
            ?? obj["window_seconds"]?.intValue,
           secs > 0
        {
            windowSeconds = secs
        } else if let mins = obj["windowDurationMins"]?.intValue ?? obj["window_duration_mins"]?.intValue,
                  mins > 0
        {
            windowSeconds = mins * 60
        } else {
            windowSeconds = defaultWindowSeconds
        }
        return QuotaWindow(utilization: usedPercent / 100.0, resetsAt: resetsAt, windowSeconds: windowSeconds)
    }

    private func parseResetCredits(
        _ value: JSONValue?,
        now: Date
    ) -> ResetCreditsInfo? {
        guard let value else { return nil }
        if let fromArray = Self.parseResetCreditsArrayPayload(value, now: now) {
            return fromArray
        }
        guard let obj = value.objectValue else { return nil }
        // Only treat summary object as reset credits when `availableCount`/`available_count` is explicitly present;
        // do not misparse paid billing `credits: {hasCredits, unlimited, balance}`.
        guard let count = obj["availableCount"]?.intValue ?? obj["available_count"]?.intValue else {
            return nil
        }
        let expiresAt = CodexAuthCodec.parseFlexibleDate(obj["expiresAt"] ?? obj["expires_at"])
        let lastConsumedAt = CodexAuthCodec.parseFlexibleDate(obj["lastConsumedAt"] ?? obj["last_consumed_at"])
        let nextCreditID = CodexAuthCodec.nonEmpty(
            obj["nextCreditId"]?.stringValue
                ?? obj["next_credit_id"]?.stringValue
                ?? obj["creditId"]?.stringValue
                ?? obj["credit_id"]?.stringValue
                ?? obj["id"]?.stringValue
        )
        let stillValid = expiresAt.map { $0 > now } ?? true
        return ResetCreditsInfo(
            availableCount: count,
            expiresAt: expiresAt,
            lastConsumedAt: lastConsumedAt,
            autoConsumeEligible: count > 0 && stillValid,
            nextCreditID: nextCreditID
        )
    }

    private func fetchOrReadCachedSubscription(
        for account: AccountProfile,
        credentials: CodexAuthCredentials,
        now: Date
    ) async -> (tier: SubscriptionTier, rawTier: String?, partialError: String?) {
        if let cached = subscriptionCache[account.id],
           now.timeIntervalSince(cached.fetchedAt) < CodexAdapterConstants.subscriptionCacheTTLSeconds
        {
            return (cached.tier, cached.rawTier, nil)
        }

        let chatGPTAccountID = resolvedChatGPTAccountID(for: account, credentials: credentials)
        guard let chatGPTAccountID, !credentials.accessToken.isEmpty else {
            return (.unknown, nil, nil)
        }

        let encodedAccountID = Self.formURLEncode(chatGPTAccountID)
        let subscriptionsURL = URL(
            string: "\(CodexAdapterConstants.subscriptionsEndpoint.absoluteString)?account_id=\(encodedAccountID)"
        ) ?? CodexAdapterConstants.subscriptionsEndpoint

        let request = HTTPRequest(
            url: subscriptionsURL,
            method: .get,
            headers: [
                "Authorization": "Bearer \(credentials.accessToken)",
                "ChatGPT-Account-ID": chatGPTAccountID,
                "Accept": "application/json",
            ]
        )

        do {
            let response = try await httpTransport.send(request)
            switch response.statusCode {
            case 200...299:
                guard let json = try? JSONDecoder().decode(JSONValue.self, from: response.body) else {
                    return (.unknown, nil, "Subscriptions response was not valid JSON.")
                }
                let rawPlan = CodexAuthCodec.nonEmpty(json["plan_type"]?.stringValue)
                    ?? CodexAuthCodec.nonEmpty(json["planType"]?.stringValue)
                let tier = CodexAuthCodec.mapPlanTier(rawPlan)
                subscriptionCache[account.id] = CachedSubscription(fetchedAt: now, tier: tier, rawTier: rawPlan)
                return (tier, rawPlan, nil)

            case 403, 429:
                return (.unknown, nil, "Subscriptions endpoint returned HTTP \(response.statusCode) (non-fatal).")

            default:
                return (.unknown, nil, "Subscriptions endpoint returned HTTP \(response.statusCode).")
            }
        } catch {
            return (.unknown, nil, "Subscriptions request degraded: \(error.localizedDescription)")
        }
    }

    // MARK: - 4. Interactive Login (Never Auto-Opens Browser)

    public func startInteractiveLogin(timeoutSeconds: TimeInterval? = nil) async throws -> CodexInteractiveLoginChallenge {
        let binaryPath = try resolveCodexBinary()
        let prepared = try prepareProbeDirectory(credentials: nil)
        let probeDir = prepared.dir
        var session: (any CodexAppServerSession)?

        do {
            let opened = try await openSessionWithRetryIfENOENT(
                binaryPath: binaryPath,
                codexHomeURL: probeDir,
                environment: buildMinimalProcessEnvironment(codexHome: probeDir)
            )
            session = opened
            try await performHandshake(on: opened)
            let response = try await opened.sendRequest(
                method: "account/login/start",
                params: .object(["type": .string("chatgpt")]),
                timeoutSeconds: timeoutSeconds ?? rpcTimeoutSeconds
            )
            guard let authURLString = CodexAuthCodec.nonEmpty(response["authUrl"]?.stringValue ?? response["auth_url"]?.stringValue),
                  let authURL = URL(string: authURLString),
                  let loginID = CodexAuthCodec.nonEmpty(response["loginId"]?.stringValue ?? response["login_id"]?.stringValue)
            else {
                throw ProviderAdapterError.invalidResponse(message: "Codex account/login/start missing authUrl or loginId.")
            }

            activeLogins[loginID] = ActiveLoginSession(loginID: loginID, probeDir: probeDir, session: opened)
            return CodexInteractiveLoginChallenge(loginID: loginID, authURL: authURL)
        } catch let rpcError as CodexJSONRPCError {
            if let opened = session { await opened.close() }
            Self.purgeProbeDirectory(probeDir)
            throw Self.mapRPCError(rpcError, context: "account/login/start")
        } catch {
            if let opened = session { await opened.close() }
            Self.purgeProbeDirectory(probeDir)
            throw error
        }
    }

    public func awaitLoginCompletion(
        loginID: String,
        timeoutSeconds: TimeInterval? = nil,
        now: Date? = nil
    ) async throws -> CodexInteractiveLoginResult {
        guard let active = activeLogins.removeValue(forKey: loginID) else {
            throw ProviderAdapterError.invalidResponse(message: "Unknown or already completed Codex loginId '\(loginID)'.")
        }

        defer {
            Self.purgeProbeDirectory(active.probeDir)
        }

        do {
            let deadlineSeconds = timeoutSeconds ?? loginTimeoutSeconds
            let startInstant = ContinuousClock.now
            var completedNotification: CodexJSONRPCNotification?
            while true {
                let elapsed = startInstant.duration(to: ContinuousClock.now)
                let elapsedSeconds = Double(elapsed.components.seconds)
                    + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000_000.0
                let remaining = max(0.05, deadlineSeconds - elapsedSeconds)
                let note = try await active.session.waitForNotification(
                    method: "account/login/completed",
                    timeoutSeconds: remaining
                )
                let noteLoginID = CodexAuthCodec.nonEmpty(note.params?["loginId"]?.stringValue ?? note.params?["login_id"]?.stringValue)
                if noteLoginID == nil || noteLoginID == loginID {
                    completedNotification = note
                    break
                }
            }

            await active.session.close()

            guard let params = completedNotification?.params,
                  params["success"]?.boolValue == true
            else {
                let errMsg = completedNotification?.params?["error"]?.stringValue ?? "Interactive login did not succeed."
                throw ProviderAdapterError.invalidResponse(message: "Codex login failed: \(errMsg)")
            }

            let authURL = active.probeDir.appendingPathComponent("auth.json", isDirectory: false)
            guard let authData = try? Data(contentsOf: authURL),
                  let parsed = CodexAuthCodec.parseAuthFile(from: authData)
            else {
                throw ProviderAdapterError.invalidResponse(message: "Codex login completed but auth.json was missing or invalid.")
            }

            let timestamp = now ?? clock()
            let profile = Self.makeProfile(from: parsed, importSource: .manual, now: timestamp)
            try await keychain.writeCredentials(.codex(parsed.credentials), slotID: profile.credentialSlotID)
            return CodexInteractiveLoginResult(profile: profile, credentials: parsed.credentials)
        } catch {
            await active.session.close()
            throw error
        }
    }

    public func cancelInteractiveLogin(loginID: String) async {
        guard let active = activeLogins.removeValue(forKey: loginID) else { return }
        await active.session.close()
        Self.purgeProbeDirectory(active.probeDir)
    }

    // MARK: - 5. Reset Credit 4-Gate Idempotent Auto-Consumption

    public static func resetCreditIdempotencyKey(accountID: AccountID, expiresAt: Date) -> String {
        "\(accountID.rawValue):\(Int64(expiresAt.timeIntervalSince1970.rounded()))"
    }

    public func consumeResetCreditIfEligible(
        for account: AccountProfile,
        snapshot: QuotaSnapshot,
        autoConsumeEnabled: Bool,
        minUsedPercent: Double = CodexAdapterConstants.resetCreditMinUsedPercent,
        consumedKeys: Set<String> = [],
        now: Date? = nil
    ) async throws -> CodexResetCreditConsumeResult {
        try validateProvider(account)
        let currentTime = now ?? clock()

        // Gate 1: User setting explicitly enabled.
        guard autoConsumeEnabled else {
            return CodexResetCreditConsumeResult(consumed: false, skipReason: "setting_disabled")
        }

        // Gate 2: availableCount > 0 && 0 < expiresAt - now <= 600s.
        guard let credits = snapshot.resetCredits,
              credits.availableCount > 0,
              let expiresAt = credits.expiresAt
        else {
            return CodexResetCreditConsumeResult(consumed: false, skipReason: "no_available_credit")
        }
        let secondsUntilExpiry = expiresAt.timeIntervalSince(currentTime)
        guard secondsUntilExpiry > 0 && secondsUntilExpiry <= CodexAdapterConstants.resetCreditWindowSeconds else {
            return CodexResetCreditConsumeResult(consumed: false, skipReason: "outside_expiry_window")
        }

        // Gate 3: Healthy account (not quarantined or disabled).
        guard account.isEnabled && account.health != .disabled && !account.isQuarantined(at: currentTime) else {
            return CodexResetCreditConsumeResult(consumed: false, skipReason: "unhealthy_account")
        }

        // Gate 4: Peak window (primary or secondary) substantial usage (>= 20% by default).
        let peakUsedPercent = max(snapshot.primaryWindow.usedPercent, snapshot.secondaryWindow?.usedPercent ?? 0.0)
        guard peakUsedPercent >= minUsedPercent else {
            return CodexResetCreditConsumeResult(consumed: false, skipReason: "insufficient_usage")
        }

        let key = Self.resetCreditIdempotencyKey(accountID: account.id, expiresAt: expiresAt)
        guard !consumedKeys.contains(key),
              !consumedResetCreditKeys.contains(key),
              !inFlightResetCreditKeys.contains(key)
        else {
            return CodexResetCreditConsumeResult(consumed: false, idempotencyKey: key, skipReason: "already_consumed")
        }

        inFlightResetCreditKeys.insert(key)
        defer { inFlightResetCreditKeys.remove(key) }

        let consumeParams: JSONValue
        if let creditID = CodexAuthCodec.nonEmpty(credits.nextCreditID) {
            consumeParams = .object([
                "creditId": .string(creditID),
                "idempotencyKey": .string(key),
            ])
        } else {
            consumeParams = .object([:])
        }

        struct ConsumeRPCPayload: Sendable {
            let consumeResponse: JSONValue
            let rateLimits: JSONValue?
        }

        let credentials = try await requireCodexCredentials(for: account)
        let rpcTimeout = rpcTimeoutSeconds
        let result = try await withIsolatedAppServerSession(for: account, credentials: credentials) { session, _ in
            let consumeResponse: JSONValue
            do {
                consumeResponse = try await session.sendRequest(
                    method: "account/rateLimitResetCredit/consume",
                    params: consumeParams,
                    timeoutSeconds: rpcTimeout
                )
            } catch let rpcError as CodexJSONRPCError {
                throw CodexAdapter.mapRPCError(rpcError, context: "account/rateLimitResetCredit/consume")
            }
            let outcomeLower = CodexAuthCodec.nonEmpty(consumeResponse["outcome"]?.stringValue)?.lowercased()
            let isNonConsumingOutcome = outcomeLower == "nothingtoreset" || outcomeLower == "nothing_to_reset"
            let rateLimits: JSONValue?
            if isNonConsumingOutcome {
                rateLimits = try? await self.callRateLimitsRead(on: session)
            } else {
                rateLimits = try await self.callRateLimitsRead(on: session)
            }
            return ConsumeRPCPayload(consumeResponse: consumeResponse, rateLimits: rateLimits)
        }

        let refreshedAt = clock()
        let outcome = CodexAuthCodec.nonEmpty(result.value.consumeResponse["outcome"]?.stringValue)
        let outcomeLower = outcome?.lowercased()

        if outcomeLower == "nothingtoreset" || outcomeLower == "nothing_to_reset" {
            let readback = result.value.rateLimits.flatMap {
                try? parseRateLimitsSnapshot(
                    payload: $0,
                    accountReadPayload: nil,
                    account: account,
                    observedAt: refreshedAt
                )
            }
            return CodexResetCreditConsumeResult(
                consumed: false,
                idempotencyKey: key,
                updatedSnapshot: readback,
                skipReason: "nothing_to_reset"
            )
        }

        let isExplicitFailureOutcome: Bool = {
            if let outcomeLower {
                return outcomeLower != "reset"
                    && outcomeLower != "alreadyredeemed"
                    && outcomeLower != "already_redeemed"
            }
            return result.value.consumeResponse["ok"]?.boolValue == false
        }()

        guard let readbackPayload = result.value.rateLimits else {
            throw ProviderAdapterError.invalidResponse(message: "Codex reset credit consume missing rateLimits readback.")
        }
        let refreshedSnapshot = try parseRateLimitsSnapshot(
            payload: readbackPayload,
            accountReadPayload: nil,
            account: account,
            observedAt: refreshedAt
        )

        if isExplicitFailureOutcome {
            return CodexResetCreditConsumeResult(
                consumed: false,
                idempotencyKey: key,
                updatedSnapshot: refreshedSnapshot,
                skipReason: outcome ?? "rejected"
            )
        }

        consumedResetCreditKeys.insert(key)
        logger.notice(category: "codex.resetCredit", "Consumed reset credit for account \(account.id.rawValue) (key \(key)).")
        return CodexResetCreditConsumeResult(
            consumed: true,
            idempotencyKey: key,
            updatedSnapshot: refreshedSnapshot,
            skipReason: nil
        )
    }

    // MARK: - 6. Pre-Expiry Freshen (Single-Flight)

    public func refreshCredentialsIfNeeded(
        for account: AccountProfile,
        isActive: Bool,
        force: Bool,
        now: Date
    ) async throws -> AccountProfile {
        try validateProvider(account)

        if let existing = inFlightRefreshes[account.id] {
            return try await existing.value
        }

        let task = Task<AccountProfile, Error> { [self] in
            try await self.performRefreshSingleFlight(for: account, isActive: isActive, force: force, now: now)
        }
        inFlightRefreshes[account.id] = task
        defer { inFlightRefreshes.removeValue(forKey: account.id) }
        return try await task.value
    }

    private func performRefreshSingleFlight(
        for account: AccountProfile,
        isActive: Bool,
        force: Bool,
        now: Date
    ) async throws -> AccountProfile {
        var effectiveStored = try await requireCodexCredentials(for: account)

        // If a previous OAuth refresh persisted rotated tokens to Keychain but failed before syncing
        // live `auth.json` (e.g. lock timeout or transient I/O), retry the live sync BEFORE returning early!
        if let pendingPrevToken = effectiveStored.pendingLiveSyncFromRefreshToken {
            effectiveStored = try await syncLiveAuthFileAndClearPending(
                for: account,
                credentials: effectiveStored,
                previousRefreshToken: pendingPrevToken
            )
        }

        let storedExpiry = effectiveExpiry(for: account, credentials: effectiveStored)

        if !force {
            if let storedExpiry, storedExpiry.timeIntervalSince(now) > CodexAdapterConstants.preExpiryFreshenThresholdSeconds {
                var unchanged = account
                unchanged.tokenExpiresAt = storedExpiry
                return unchanged
            }
            if storedExpiry == nil && !effectiveStored.accessToken.isEmpty {
                return account
            }
        }

        // Before calling /oauth/token (or app-server), inspect live auth.json.
        // If live matches this account and has a fresher accessToken JWT exp or lastRefresh,
        // adopt it into Keychain so we never redeem a stale refresh_token.
        if let liveData = try? atomicFileStore.readDataIfExists(at: liveAuthFileURL),
           !CodexAuthCodec.isAPIKeyOnlyAuthFile(liveData),
           let liveParsed = CodexAuthCodec.parseAuthFile(from: liveData),
           matchesAccount(liveParsed, account: account, stored: effectiveStored),
           Self.isLiveAuthFresher(live: liveParsed, than: effectiveStored)
        {
            var adopted = liveParsed.credentials
            adopted.accountID = CodexAuthCodec.nonEmpty(effectiveStored.accountID) ?? adopted.accountID
            if adopted.userID == nil { adopted.userID = effectiveStored.userID }
            adopted.rawTokensExtraJSON = CodexAuthCodec.mergeRawTokensExtraJSON(
                primary: adopted.rawTokensExtraJSON,
                fallback: effectiveStored.rawTokensExtraJSON
            )
            try await keychain.writeCredentials(.codex(adopted), slotID: account.credentialSlotID)

            let adoptedAccessExp = liveParsed.accessTokenExpiresAt
            let adoptedAccessUsable = !adopted.accessToken.isEmpty
                && adopted.accessToken != effectiveStored.accessToken
                && (adoptedAccessExp == nil || adoptedAccessExp! > now)

            if adoptedAccessUsable {
                var updated = account
                updated.tokenExpiresAt = liveParsed.effectiveExpiresAt ?? effectiveExpiry(for: account, credentials: adopted)
                updated.lastRefreshedAt = adopted.lastRefresh ?? now
                if updated.providerAccountID == nil {
                    updated.providerAccountID = adopted.accountID
                }
                if updated.providerUserID == nil {
                    updated.providerUserID = adopted.userID
                }
                updated.updatedAt = now
                if updated.health == .quarantined {
                    updated.health = isActive ? .active : .ready
                    updated.quarantine = nil
                    updated.quarantinedUntil = nil
                }
                return updated
            }
            effectiveStored = adopted
        }

        let refreshedCreds: CodexAuthCredentials
        let didRefresh: Bool
        var explicitExpiresAt: Date?

        if shouldUseDirectHTTP(for: effectiveStored) {
            let httpRefresh = try await performDirectHTTPOAuthRefresh(
                for: account,
                stored: effectiveStored,
                now: now
            )
            refreshedCreds = httpRefresh.credentials
            explicitExpiresAt = httpRefresh.expiresAt
            didRefresh = true
        } else {
            let probeResult = try await withIsolatedAppServerSession(for: account, credentials: effectiveStored) { session, _ in
                try await self.callAccountRead(on: session, refreshToken: true)
            }
            if var appServerRefreshed = probeResult.refreshedCredentials {
                appServerRefreshed.pendingLiveSyncFromRefreshToken = effectiveStored.pendingLiveSyncFromRefreshToken
                    ?? (effectiveStored.refreshToken.isEmpty ? nil : effectiveStored.refreshToken)
                try await keychain.writeCredentials(.codex(appServerRefreshed), slotID: account.credentialSlotID)
                refreshedCreds = appServerRefreshed
                didRefresh = true
            } else {
                refreshedCreds = effectiveStored
                didRefresh = false
            }
        }

        let refreshedExpiry = explicitExpiresAt ?? effectiveExpiry(for: account, credentials: refreshedCreds)

        var updated = account
        updated.tokenExpiresAt = refreshedExpiry
        updated.lastRefreshedAt = refreshedCreds.lastRefresh ?? now
        if updated.providerAccountID == nil {
            updated.providerAccountID = refreshedCreds.accountID
        }
        if updated.providerUserID == nil {
            updated.providerUserID = refreshedCreds.userID
        }
        updated.updatedAt = now
        if updated.health == .quarantined {
            updated.health = isActive ? .active : .ready
            updated.quarantine = nil
            updated.quarantinedUntil = nil
        }

        // Always sync live auth.json under codexSwitchLocks whenever live matches this account
        // or held the pre-refresh refresh_token, and only clear `pendingLiveSyncFromRefreshToken` once verified.
        if didRefresh {
            let previousRefreshToken = refreshedCreds.pendingLiveSyncFromRefreshToken
                ?? (effectiveStored.refreshToken.isEmpty ? nil : effectiveStored.refreshToken)
            _ = try await syncLiveAuthFileAndClearPending(
                for: account,
                credentials: refreshedCreds,
                previousRefreshToken: previousRefreshToken
            )
        }

        return updated
    }

    private func syncLiveAuthFileAndClearPending(
        for account: AccountProfile,
        credentials: CodexAuthCredentials,
        previousRefreshToken: String?
    ) async throws -> CodexAuthCredentials {
        let locks = ProviderLockHierarchy.codexSwitchLocks(locksDirectory: paths.locksDirURL)
        let heldLocks = try await lockManager.acquireOrdered(locks)
        defer { heldLocks.releaseAll() }

        if let liveData = try? atomicFileStore.readDataIfExists(at: liveAuthFileURL),
           !CodexAuthCodec.isAPIKeyOnlyAuthFile(liveData),
           let liveParsed = CodexAuthCodec.parseAuthFile(from: liveData)
        {
            let matchesLive = matchesAccount(liveParsed, account: account, stored: credentials)
            let heldPreviousRefreshToken = (previousRefreshToken?.isEmpty == false)
                && liveParsed.credentials.refreshToken == previousRefreshToken
            if (matchesLive || heldPreviousRefreshToken) && !Self.isLiveAuthFresher(live: liveParsed, than: credentials) {
                var syncedCreds = credentials
                syncedCreds.pendingLiveSyncFromRefreshToken = nil
                syncedCreds.rawTokensExtraJSON = CodexAuthCodec.mergeRawTokensExtraJSON(
                    primary: credentials.rawTokensExtraJSON,
                    fallback: liveParsed.credentials.rawTokensExtraJSON
                )
                let encoded = try CodexAuthCodec.encodeAuthFile(syncedCreds)
                try atomicFileStore.writeData(encoded, to: liveAuthFileURL, permissions: 0o600)
            }
        }

        var cleared = credentials
        if cleared.pendingLiveSyncFromRefreshToken != nil {
            cleared.pendingLiveSyncFromRefreshToken = nil
            try await keychain.writeCredentials(.codex(cleared), slotID: account.credentialSlotID)
        }
        return cleared
    }

    private func performDirectHTTPOAuthRefresh(
        for account: AccountProfile,
        stored: CodexAuthCredentials,
        now: Date
    ) async throws -> (credentials: CodexAuthCredentials, expiresAt: Date?) {
        guard !stored.refreshToken.isEmpty else {
            throw ProviderAdapterError.quarantinable(
                reason: .invalidGrant,
                message: "Codex account is missing refresh_token for OAuth refresh."
            )
        }

        let clientID = CodexAuthCodec.extractOAuthClientID(from: stored.rawTokensExtraJSON)
            ?? CodexAdapterConstants.defaultOAuthClientID
        let bodyPayload: JSONValue = .object([
            "client_id": .string(clientID),
            "grant_type": .string("refresh_token"),
            "refresh_token": .string(stored.refreshToken),
            "scope": .string("openid profile email"),
        ])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bodyData = try encoder.encode(bodyPayload)

        let request = HTTPRequest(
            url: CodexAdapterConstants.oauthTokenEndpoint,
            method: .post,
            headers: [
                "Content-Type": "application/json",
                "Accept": "application/json",
                "User-Agent": CodexAdapterConstants.directHTTPUserAgent,
            ],
            body: bodyData,
            timeoutSeconds: rpcTimeoutSeconds
        )

        let response = try await httpTransport.send(request)
        guard (200...299).contains(response.statusCode) else {
            throw Self.mapOAuthRefreshHTTPError(response: response)
        }

        if Self.isHTMLResponse(response) {
            throw ProviderAdapterError.transientNetwork(
                message: "Codex OAuth refresh returned an HTML page (possible captive portal or proxy intercept)."
            )
        }

        guard let json = try? JSONDecoder().decode(JSONValue.self, from: response.body),
              let root = json.objectValue,
              let newAccessToken = CodexAuthCodec.nonEmpty(root["access_token"]?.stringValue)
        else {
            throw ProviderAdapterError.invalidResponse(
                message: "Codex OAuth refresh response missing access_token."
            )
        }

        let newRefreshToken = CodexAuthCodec.nonEmpty(root["refresh_token"]?.stringValue) ?? stored.refreshToken
        let newIDToken = CodexAuthCodec.nonEmpty(root["id_token"]?.stringValue) ?? stored.idToken
        let idClaims = newIDToken.flatMap(CodexAuthCodec.decodeJWTClaims)
        let accessClaims = CodexAuthCodec.decodeJWTClaims(newAccessToken)

        // Preserve stored.accountID FIRST so refreshing a Team workspace token never flips accountID back to Personal.
        let resolvedAccountID = CodexAuthCodec.nonEmpty(stored.accountID)
            ?? CodexAuthCodec.nonEmpty(idClaims?.chatgptAccountID)
            ?? CodexAuthCodec.nonEmpty(accessClaims?.chatgptAccountID)
        let resolvedUserID = CodexAuthCodec.nonEmpty(idClaims?.chatgptUserID)
            ?? CodexAuthCodec.nonEmpty(accessClaims?.chatgptUserID)
            ?? CodexAuthCodec.nonEmpty(idClaims?.subject)
            ?? CodexAuthCodec.nonEmpty(accessClaims?.subject)
            ?? stored.userID

        let newCredentials = CodexAuthCredentials(
            authMode: stored.authMode,
            openAIAPIKey: stored.openAIAPIKey,
            idToken: newIDToken,
            accessToken: newAccessToken,
            refreshToken: newRefreshToken,
            accountID: resolvedAccountID,
            lastRefresh: now,
            userID: resolvedUserID,
            rawTokensExtraJSON: stored.rawTokensExtraJSON,
            pendingLiveSyncFromRefreshToken: stored.pendingLiveSyncFromRefreshToken
                ?? (stored.refreshToken.isEmpty ? nil : stored.refreshToken)
        )

        try await keychain.writeCredentials(.codex(newCredentials), slotID: account.credentialSlotID)

        let derivedExpiresAt: Date? = accessClaims?.expiresAt
            ?? root["expires_in"]?.doubleValue.map { now.addingTimeInterval($0) }
            ?? idClaims?.expiresAt

        return (newCredentials, derivedExpiresAt)
    }

    // MARK: - 7. Save-Before-Switch + 0600 Atomic Switch + Rollback + Desktop Strategy

    public func performAtomicSwitch(
        to targetAccount: AccountProfile,
        knownAccounts: [AccountProfile],
        now: Date
    ) async throws -> ProviderSwitchResult {
        try validateProvider(targetAccount)

        var updatedAccounts: [AccountProfile] = []
        var newlyDetectedAccounts: [AccountProfile] = []

        // Step 1 (outside codexSwitchLocks): Pre-Switch Freshen if target token expires within <= 600s.
        var resolvedTarget = targetAccount
        let initialTargetCreds = try await requireCodexCredentials(for: targetAccount)
        if let exp = effectiveExpiry(for: targetAccount, credentials: initialTargetCreds),
           exp.timeIntervalSince(now) <= CodexAdapterConstants.preExpiryFreshenThresholdSeconds
        {
            resolvedTarget = try await refreshCredentialsIfNeeded(
                for: targetAccount,
                isActive: false,
                force: true,
                now: now
            )
            updatedAccounts.append(resolvedTarget)
        }

        // Step 2: Acquire cross-process switch locks, then re-read Keychain & live auth.json under lock.
        let locks = ProviderLockHierarchy.codexSwitchLocks(locksDirectory: paths.locksDirURL)
        let heldLocks = try await lockManager.acquireOrdered(locks)
        defer { heldLocks.releaseAll() }

        func expectedTargetIdentity(
            for creds: CodexAuthCredentials,
            account: AccountProfile
        ) -> (accountID: String?, userID: String?, email: String?) {
            let idClaims = creds.idToken.flatMap(CodexAuthCodec.decodeJWTClaims)
            let accessClaims = CodexAuthCodec.decodeJWTClaims(creds.accessToken)
            let accountID = CodexAuthCodec.normalizedLowercase(creds.accountID)
                ?? CodexAuthCodec.normalizedLowercase(account.providerAccountID)
                ?? CodexAuthCodec.normalizedLowercase(idClaims?.chatgptAccountID)
                ?? CodexAuthCodec.normalizedLowercase(accessClaims?.chatgptAccountID)
            let userID = CodexAuthCodec.normalizedLowercase(creds.userID)
                ?? CodexAuthCodec.normalizedLowercase(account.providerUserID)
                ?? CodexAuthCodec.normalizedLowercase(idClaims?.chatgptUserID)
                ?? CodexAuthCodec.normalizedLowercase(accessClaims?.chatgptUserID)
                ?? CodexAuthCodec.normalizedLowercase(idClaims?.subject)
                ?? CodexAuthCodec.normalizedLowercase(accessClaims?.subject)
            let email = CodexAuthCodec.normalizedLowercase(account.email)
                ?? CodexAuthCodec.normalizedLowercase(idClaims?.email)
                ?? CodexAuthCodec.normalizedLowercase(accessClaims?.email)
            return (accountID, userID, email)
        }

        var targetCreds = try await requireCodexCredentials(for: resolvedTarget)
        let preStopLiveData = try atomicFileStore.readDataIfExists(at: liveAuthFileURL)

        // Step 2a: Refuse to clobber an API-key-only live auth.json before touching Codex.app.
        if let preStopLiveData, CodexAuthCodec.isAPIKeyOnlyAuthFile(preStopLiveData) {
            throw ProviderAdapterError.switchTransactionFailed(
                step: "api_key_guard",
                rolledBack: true,
                message: "Refusing to overwrite API-key-only live Codex auth.json."
            )
        }

        // Step 2b: Short-circuit no-op switch before stopping Codex.app when live auth.json already matches target identically.
        let initialExpectedIdentity = expectedTargetIdentity(for: targetCreds, account: resolvedTarget)
        if let preStopLiveParsed = preStopLiveData.flatMap(CodexAuthCodec.parseAuthFile),
           matchesAccount(preStopLiveParsed, account: resolvedTarget, stored: targetCreds),
           preStopLiveParsed.credentials.accessToken == targetCreds.accessToken,
           preStopLiveParsed.credentials.refreshToken == targetCreds.refreshToken,
           preStopLiveParsed.credentials.idToken == targetCreds.idToken,
           CodexAuthCodec.normalizedLowercase(preStopLiveParsed.effectiveAccountID) == initialExpectedIdentity.accountID
        {
            var fingerprints: [String: FileFingerprint] = [:]
            if let fp = FileFingerprintHelper.fingerprint(
                for: liveAuthFileURL,
                recordedAccountKey: resolvedTarget.deduplicationKey
            ) {
                fingerprints[fp.path] = fp
            }
            return ProviderSwitchResult(
                updatedAccounts: updatedAccounts,
                newlyDetectedAccounts: newlyDetectedAccounts,
                liveFileFingerprints: fingerprints,
                requiresDesktopRestartAdvisory: false,
                rollbackLiveState: nil
            )
        }

        // Step 2c: In .gracefulRestart mode, politely close Codex.app BEFORE Save-Before-Switch
        // so any fresh tokens flushed by Codex.app on exit are preserved (NEVER SIGKILL).
        let codexAppWasRunning = await desktopController.isCodexAppRunning()
        var didGracefullyStopCodexApp = false
        var advisoryRequired = false
        if codexAppWasRunning {
            switch restartStrategy {
            case .notifyOnly:
                advisoryRequired = true

            case .gracefulRestart:
                let terminated = await terminateCodexDesktopGracefullyBeforeWrite()
                guard terminated else {
                    logger.warning(category: "codex.desktop", "Codex.app did not exit before auth.json write; aborting switch without touching disk (no SIGKILL).")
                    throw ProviderAdapterError.switchTransactionFailed(
                        step: "desktop_terminate",
                        rolledBack: true,
                        message: "Codex.app did not exit gracefully before switching; live auth.json was left untouched."
                    )
                }
                didGracefullyStopCodexApp = true
            }
        }

        // Step 3: Re-read live auth.json after Codex.app exits, re-verify API-key guard, then run Save-Before-Switch.
        let existingLiveData: Data?
        if didGracefullyStopCodexApp {
            do {
                existingLiveData = try atomicFileStore.readDataIfExists(at: liveAuthFileURL)
            } catch {
                try? await desktopController.relaunchCodexApp()
                throw ProviderAdapterError.switchTransactionFailed(
                    step: "read_live_after_stop",
                    rolledBack: true,
                    message: "Failed to read live Codex auth.json after stopping Codex.app: \(error.localizedDescription)"
                )
            }
            if let existingLiveData, CodexAuthCodec.isAPIKeyOnlyAuthFile(existingLiveData) {
                try? await desktopController.relaunchCodexApp()
                throw ProviderAdapterError.switchTransactionFailed(
                    step: "api_key_guard",
                    rolledBack: true,
                    message: "Refusing to overwrite API-key-only live Codex auth.json."
                )
            }
        } else {
            existingLiveData = preStopLiveData
        }

        // Save-Before-Switch (anti-cross-contamination + unknown liveDetected capture).
        let existingLiveParsed = existingLiveData.flatMap(CodexAuthCodec.parseAuthFile)
        if let liveParsed = existingLiveParsed {
            do {
                if let matched = findMatchingAccount(for: liveParsed, in: knownAccounts) {
                    let storedForMatched = try await readCodexCredentials(slotID: matched.credentialSlotID)
                    if storedForMatched == nil || Self.isFresherOrDistinct(candidate: liveParsed.credentials, than: storedForMatched!) {
                        var credsToSave = liveParsed.credentials
                        if let storedForMatched {
                            if credsToSave.userID == nil { credsToSave.userID = storedForMatched.userID }
                            credsToSave.accountID = CodexAuthCodec.nonEmpty(storedForMatched.accountID) ?? credsToSave.accountID
                            credsToSave.rawTokensExtraJSON = CodexAuthCodec.mergeRawTokensExtraJSON(
                                primary: credsToSave.rawTokensExtraJSON,
                                fallback: storedForMatched.rawTokensExtraJSON
                            )
                        }
                        try await keychain.writeCredentials(.codex(credsToSave), slotID: matched.credentialSlotID)
                        if matched.id == resolvedTarget.id {
                            targetCreds = credsToSave
                        }
                        var synced = matched
                        synced.lastRefreshedAt = maxDate(synced.lastRefreshedAt, credsToSave.lastRefresh ?? now)
                        synced.tokenExpiresAt = maxDate(synced.tokenExpiresAt, liveParsed.effectiveExpiresAt)
                        if synced.providerUserID == nil { synced.providerUserID = liveParsed.effectiveUserID }
                        if synced.email == nil { synced.email = liveParsed.effectiveEmail }
                        synced.updatedAt = now
                        if let idx = updatedAccounts.firstIndex(where: { $0.id == synced.id }) {
                            updatedAccounts[idx] = synced
                        } else {
                            updatedAccounts.append(synced)
                        }
                    }
                } else {
                    let detected = Self.makeProfile(from: liveParsed, importSource: .liveDetected, now: now)
                    try await keychain.writeCredentials(.codex(liveParsed.credentials), slotID: detected.credentialSlotID)
                    newlyDetectedAccounts.append(detected)
                    logger.info(category: "codex.switch", "Captured unknown live Codex account into vault before switching.")
                }
            } catch {
                if didGracefullyStopCodexApp {
                    try? await desktopController.relaunchCodexApp()
                }
                throw error
            }
        }

        let expectedIdentity = expectedTargetIdentity(for: targetCreds, account: resolvedTarget)
        let expectedTargetAccountID = expectedIdentity.accountID
        let expectedTargetUserID = expectedIdentity.userID
        let expectedTargetEmail = expectedIdentity.email

        // Step 3b: Short-circuit no-op switch when post-save live auth.json already matches target and tokens are identical.
        if let liveParsed = existingLiveParsed,
           matchesAccount(liveParsed, account: resolvedTarget, stored: targetCreds),
           liveParsed.credentials.accessToken == targetCreds.accessToken,
           liveParsed.credentials.refreshToken == targetCreds.refreshToken,
           liveParsed.credentials.idToken == targetCreds.idToken,
           CodexAuthCodec.normalizedLowercase(liveParsed.effectiveAccountID) == expectedTargetAccountID
        {
            var postNoOpAdvisory = false
            if didGracefullyStopCodexApp {
                do {
                    try await desktopController.relaunchCodexApp()
                } catch {
                    logger.warning(category: "codex.desktop", "Failed to relaunch Codex.app after graceful exit: \(error.localizedDescription)")
                    postNoOpAdvisory = true
                }
            }
            var fingerprints: [String: FileFingerprint] = [:]
            if let fp = FileFingerprintHelper.fingerprint(
                for: liveAuthFileURL,
                recordedAccountKey: resolvedTarget.deduplicationKey
            ) {
                fingerprints[fp.path] = fp
            }
            return ProviderSwitchResult(
                updatedAccounts: updatedAccounts,
                newlyDetectedAccounts: newlyDetectedAccounts,
                liveFileFingerprints: fingerprints,
                requiresDesktopRestartAdvisory: postNoOpAdvisory,
                rollbackLiveState: nil
            )
        }

        // Step 4: Write 0600 backup, atomic write 0600 auth.json, verify account_id + seat identity, rollback on failure.
        if let existingLiveData {
            do {
                try rollbackFileStore.writeData(existingLiveData, to: backupAuthFileURL, permissions: 0o600)
            } catch {
                if didGracefullyStopCodexApp {
                    try? await desktopController.relaunchCodexApp()
                }
                throw ProviderAdapterError.switchTransactionFailed(
                    step: "backup",
                    rolledBack: true,
                    message: "Failed to create backup before switching Codex auth.json: \(error.localizedDescription)"
                )
            }
        }

        do {
            let targetData = try CodexAuthCodec.encodeAuthFile(targetCreds)
            try atomicFileStore.writeData(targetData, to: liveAuthFileURL, permissions: 0o600)

            guard let verifiedData = try rollbackFileStore.readDataIfExists(at: liveAuthFileURL),
                  let verifiedParsed = CodexAuthCodec.parseAuthFile(from: verifiedData)
            else {
                throw ProviderAdapterError.invalidResponse(message: "Post-switch verification failed: auth.json unreadable.")
            }
            if let expectedTargetAccountID,
               CodexAuthCodec.normalizedLowercase(verifiedParsed.effectiveAccountID) != expectedTargetAccountID
            {
                throw ProviderAdapterError.invalidResponse(
                    message: "Post-switch verification failed: tokens.account_id mismatch."
                )
            }
            if let expectedTargetUserID,
               let verifiedUserID = CodexAuthCodec.normalizedLowercase(verifiedParsed.effectiveUserID),
               verifiedUserID != expectedTargetUserID
            {
                throw ProviderAdapterError.invalidResponse(
                    message: "Post-switch verification failed: user identity mismatch."
                )
            }
            if let expectedTargetEmail,
               let verifiedEmail = CodexAuthCodec.normalizedLowercase(verifiedParsed.effectiveEmail),
               verifiedEmail != expectedTargetEmail
            {
                throw ProviderAdapterError.invalidResponse(
                    message: "Post-switch verification failed: account email mismatch."
                )
            }
            if verifiedParsed.credentials.accessToken != targetCreds.accessToken {
                throw ProviderAdapterError.invalidResponse(
                    message: "Post-switch verification failed: tokens.access_token mismatch."
                )
            }
        } catch {
            let rolledBack = restoreLiveAuthFromBackup(originalData: existingLiveData)
            _ = Darwin.unlink(backupAuthFileURL.path)
            if didGracefullyStopCodexApp {
                try? await desktopController.relaunchCodexApp()
            }
            throw ProviderAdapterError.switchTransactionFailed(
                step: "write_and_verify",
                rolledBack: rolledBack,
                message: error.localizedDescription
            )
        }

        _ = Darwin.unlink(backupAuthFileURL.path)

        // Step 5: Relaunch Codex.app if we gracefully closed it before writing auth.json.
        if didGracefullyStopCodexApp {
            do {
                try await desktopController.relaunchCodexApp()
                advisoryRequired = false
            } catch {
                logger.warning(category: "codex.desktop", "Failed to relaunch Codex.app after graceful exit: \(error.localizedDescription)")
                advisoryRequired = true
            }
        }

        var fingerprints: [String: FileFingerprint] = [:]
        if let fp = FileFingerprintHelper.fingerprint(
            for: liveAuthFileURL,
            recordedAccountKey: resolvedTarget.deduplicationKey
        ) {
            fingerprints[fp.path] = fp
        }

        let rollbackLocksDir = paths.locksDirURL
        let rollbackLockManager = lockManager
        let rollbackStore = rollbackFileStore
        let rollbackAuthURL = liveAuthFileURL
        let originalAuthBackup = existingLiveData

        let rollbackClosure: @Sendable () async throws -> Void = {
            let locks = ProviderLockHierarchy.codexSwitchLocks(locksDirectory: rollbackLocksDir)
            let held = try await rollbackLockManager.acquireOrdered(locks)
            defer { held.releaseAll() }

            if let originalAuthBackup {
                try rollbackStore.writeData(originalAuthBackup, to: rollbackAuthURL, permissions: 0o600)
            } else {
                _ = Darwin.unlink(rollbackAuthURL.path)
            }
        }

        return ProviderSwitchResult(
            updatedAccounts: updatedAccounts,
            newlyDetectedAccounts: newlyDetectedAccounts,
            liveFileFingerprints: fingerprints,
            requiresDesktopRestartAdvisory: advisoryRequired,
            rollbackLiveState: rollbackClosure
        )
    }

    private func restoreLiveAuthFromBackup(originalData: Data?) -> Bool {
        if let backupData = (try? rollbackFileStore.readDataIfExists(at: backupAuthFileURL)) ?? originalData {
            do {
                try rollbackFileStore.writeData(backupData, to: liveAuthFileURL, permissions: 0o600)
                return true
            } catch {
                return false
            }
        } else {
            return Darwin.unlink(liveAuthFileURL.path) == 0 || errno == ENOENT
        }
    }

    private func terminateCodexDesktopGracefullyBeforeWrite() async -> Bool {
        let requestAccepted = await desktopController.requestGracefulTerminate()
        if !requestAccepted {
            return !(await desktopController.isCodexAppRunning())
        }

        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(0.0, desktopTerminateTimeoutSeconds) * 1_000_000_000.0)
        let pollNanos = UInt64(max(0.005, desktopPollIntervalSeconds) * 1_000_000_000.0)

        var exitedGracefully = !(await desktopController.isCodexAppRunning())
        while !exitedGracefully && DispatchTime.now().uptimeNanoseconds < deadline {
            try? await Task.sleep(nanoseconds: pollNanos)
            exitedGracefully = !(await desktopController.isCodexAppRunning())
        }
        return exitedGracefully
    }

    // MARK: - 8. Split-Brain External Live State Observation

    public func observeExternalLiveState(
        expectedActive: AccountProfile?,
        knownAccounts: [AccountProfile],
        recordedFingerprints: [String: FileFingerprint],
        now: Date
    ) async throws -> ExternalLiveStateObservation {
        guard !knownAccounts.isEmpty else {
            return .unchanged
        }

        guard let currentFP = FileFingerprintHelper.fingerprint(for: liveAuthFileURL) else {
            return .missing
        }

        if let recorded = recordedFingerprints[currentFP.path],
           recorded.sha256Hex == currentFP.sha256Hex,
           recorded.mtimeNanoseconds == currentFP.mtimeNanoseconds
        {
            return .unchanged
        }

        guard let liveData = try atomicFileStore.readDataIfExists(at: liveAuthFileURL),
              let liveParsed = CodexAuthCodec.parseAuthFile(from: liveData)
        else {
            return .missing
        }

        if let expectedActive {
            let stored = try await readCodexCredentials(slotID: expectedActive.credentialSlotID)
            if matchesAccount(liveParsed, account: expectedActive, stored: stored) {
                if stored == nil || Self.isFresherOrDistinct(candidate: liveParsed.credentials, than: stored!) {
                    var credsToSave = liveParsed.credentials
                    if let stored {
                        if credsToSave.userID == nil { credsToSave.userID = stored.userID }
                        credsToSave.accountID = CodexAuthCodec.nonEmpty(stored.accountID) ?? credsToSave.accountID
                        credsToSave.rawTokensExtraJSON = CodexAuthCodec.mergeRawTokensExtraJSON(
                            primary: credsToSave.rawTokensExtraJSON,
                            fallback: stored.rawTokensExtraJSON
                        )
                    }
                    try await keychain.writeCredentials(.codex(credsToSave), slotID: expectedActive.credentialSlotID)
                }
                var updated = expectedActive
                updated.lastRefreshedAt = maxDate(updated.lastRefreshedAt, liveParsed.credentials.lastRefresh ?? now)
                updated.tokenExpiresAt = maxDate(updated.tokenExpiresAt, liveParsed.effectiveExpiresAt)
                if updated.providerUserID == nil { updated.providerUserID = liveParsed.effectiveUserID }
                if updated.email == nil { updated.email = liveParsed.effectiveEmail }
                updated.updatedAt = now
                let taggedFP = FileFingerprint(
                    path: currentFP.path,
                    mtimeNanoseconds: currentFP.mtimeNanoseconds,
                    sha256Hex: currentFP.sha256Hex,
                    recordedAccountKey: updated.deduplicationKey
                )
                return .sameAccountRefreshed(updatedAccount: updated, liveFileFingerprints: [taggedFP.path: taggedFP])
            }
        }

        let matched = findMatchingAccount(for: liveParsed, in: knownAccounts)
        let externalLabel = liveParsed.effectiveEmail ?? liveParsed.effectiveAccountID ?? liveParsed.effectiveUserID
        let taggedFP = FileFingerprint(
            path: currentFP.path,
            mtimeNanoseconds: currentFP.mtimeNanoseconds,
            sha256Hex: currentFP.sha256Hex,
            recordedAccountKey: matched?.deduplicationKey
        )
        return .switchedExternally(
            matchingAccountID: matched?.id,
            externalLabel: externalLabel,
            liveFileFingerprints: [taggedFP.path: taggedFP]
        )
    }

    // MARK: - Internal Helpers

    private func validateProvider(_ account: AccountProfile) throws {
        guard account.provider == .codex else {
            throw ProviderAdapterError.mismatchedProvider(expected: .codex, actual: account.provider)
        }
    }

    private func requireCodexCredentials(for account: AccountProfile) async throws -> CodexAuthCredentials {
        guard let creds = try await readCodexCredentials(slotID: account.credentialSlotID) else {
            throw ProviderAdapterError.missingCredentials(account.id)
        }
        return creds
    }

    private func readCodexCredentials(slotID: String) async throws -> CodexAuthCredentials? {
        guard let stored = try await keychain.readCredentials(slotID: slotID) else { return nil }
        if case let .codex(codex) = stored { return codex }
        return nil
    }

    private func effectiveExpiry(for account: AccountProfile, credentials: CodexAuthCredentials) -> Date? {
        let accessExp = CodexAuthCodec.decodeJWTClaims(credentials.accessToken)?.expiresAt
        let idExp = credentials.idToken.flatMap(CodexAuthCodec.decodeJWTClaims)?.expiresAt
        return accessExp ?? idExp ?? account.tokenExpiresAt
    }

    private func resolvedChatGPTAccountID(
        for account: AccountProfile,
        credentials: CodexAuthCredentials
    ) -> String? {
        CodexAuthCodec.nonEmpty(credentials.accountID)
            ?? CodexAuthCodec.nonEmpty(account.providerAccountID)
            ?? CodexAuthCodec.nonEmpty(credentials.idToken.flatMap(CodexAuthCodec.decodeJWTClaims)?.chatgptAccountID)
            ?? CodexAuthCodec.nonEmpty(CodexAuthCodec.decodeJWTClaims(credentials.accessToken)?.chatgptAccountID)
    }

    private func findMatchingAccount(for parsed: CodexParsedAuthFile, in accounts: [AccountProfile]) -> AccountProfile? {
        let codexAccounts = accounts.filter { $0.provider == .codex }
        let liveAccountID = CodexAuthCodec.normalizedLowercase(parsed.effectiveAccountID)
        let liveUserID = CodexAuthCodec.normalizedLowercase(parsed.effectiveUserID)
        let liveEmail = CodexAuthCodec.normalizedLowercase(parsed.effectiveEmail)

        // Pass 1: Exact (accountID, userID) match — prevents multi-seat Team workspace collisions.
        if let liveAccountID, let liveUserID {
            if let match = codexAccounts.first(where: { account in
                guard CodexAuthCodec.normalizedLowercase(account.providerAccountID) == liveAccountID,
                      CodexAuthCodec.normalizedLowercase(account.providerUserID) == liveUserID
                else {
                    return false
                }
                if let expectedEmail = CodexAuthCodec.normalizedLowercase(account.email),
                   let liveEmail,
                   expectedEmail != liveEmail
                {
                    return false
                }
                return true
            }) {
                return match
            }
        }

        // Pass 2: Exact (accountID, lowercaseEmail) match when providerUserID does not conflict.
        if let liveAccountID, let liveEmail {
            if let match = codexAccounts.first(where: { account in
                guard CodexAuthCodec.normalizedLowercase(account.providerAccountID) == liveAccountID,
                      CodexAuthCodec.normalizedLowercase(account.email) == liveEmail
                else {
                    return false
                }
                if let expectedUserID = CodexAuthCodec.normalizedLowercase(account.providerUserID),
                   let liveUserID,
                   expectedUserID != liveUserID
                {
                    return false
                }
                return true
            }) {
                return match
            }
        }

        // Pass 3: Fallback matching via full seat-aware predicate.
        return codexAccounts.first { matchesAccount(parsed, account: $0, stored: nil) }
    }

    private func matchesAccount(
        _ parsed: CodexParsedAuthFile,
        account: AccountProfile,
        stored: CodexAuthCredentials?
    ) -> Bool {
        let storedIDClaims = stored?.idToken.flatMap(CodexAuthCodec.decodeJWTClaims)
        let storedAccessClaims = stored.flatMap { CodexAuthCodec.decodeJWTClaims($0.accessToken) }

        let expectedAccountID = CodexAuthCodec.nonEmpty(account.providerAccountID)
            ?? CodexAuthCodec.nonEmpty(stored?.accountID)
            ?? CodexAuthCodec.nonEmpty(storedIDClaims?.chatgptAccountID)
            ?? CodexAuthCodec.nonEmpty(storedAccessClaims?.chatgptAccountID)
        let expectedUserID = CodexAuthCodec.nonEmpty(account.providerUserID)
            ?? CodexAuthCodec.nonEmpty(stored?.userID)
            ?? CodexAuthCodec.nonEmpty(storedIDClaims?.chatgptUserID)
            ?? CodexAuthCodec.nonEmpty(storedAccessClaims?.chatgptUserID)
            ?? CodexAuthCodec.nonEmpty(storedIDClaims?.subject)
            ?? CodexAuthCodec.nonEmpty(storedAccessClaims?.subject)
        let expectedEmail = CodexAuthCodec.nonEmpty(account.email)
            ?? CodexAuthCodec.nonEmpty(storedIDClaims?.email)
            ?? CodexAuthCodec.nonEmpty(storedAccessClaims?.email)

        return CodexAuthCodec.matchesIdentity(
            parsed: parsed,
            accountID: expectedAccountID,
            userID: expectedUserID,
            email: expectedEmail
        )
    }

    private static let formURLEncodeAllowed: CharacterSet = {
        var set = CharacterSet()
        set.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return set
    }()

    private static func formURLEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: formURLEncodeAllowed) ?? value
    }

    private static func isHTMLResponse(_ response: HTTPResponse) -> Bool {
        if let contentType = response.headerValue(for: "Content-Type")?.lowercased(),
           contentType.contains("text/html") || contentType.contains("application/xhtml+xml")
        {
            return true
        }
        guard !response.body.isEmpty else { return false }
        let prefix = String(decoding: response.body.prefix(256), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let normalized = prefix.hasPrefix("\u{FEFF}")
            ? String(prefix.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            : prefix
        return normalized.hasPrefix("<!doctype html") || normalized.hasPrefix("<html")
    }

    private static func parseRetryAfterSeconds(_ response: HTTPResponse) -> TimeInterval? {
        guard let raw = response.headerValue(for: "Retry-After")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else {
            return nil
        }
        if let seconds = Double(raw), seconds.isFinite, seconds >= 0 {
            return seconds
        }
        return nil
    }

    private static func mapOAuthRefreshHTTPError(response: HTTPResponse) -> ProviderAdapterError {
        let json = try? JSONDecoder().decode(JSONValue.self, from: response.body)
        let root = json?.objectValue
        let errorObj = root?["error"]?.objectValue

        let code = CodexAuthCodec.nonEmpty(errorObj?["code"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(root?["error"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(root?["error_code"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(root?["code"]?.stringValue)
        let description = CodexAuthCodec.nonEmpty(root?["error_description"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(errorObj?["message"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(root?["message"]?.stringValue)
        let rawSnippet = String(decoding: response.body.prefix(512), as: UTF8.self)
        let combinedLower = [code, description, rawSnippet].compactMap { $0 }.joined(separator: " ").lowercased()

        let terminalInvalidGrantCodes = [
            "refresh_token_expired",
            "refresh_token_reused",
            "refresh_token_invalidated",
            "invalid_grant",
        ]
        if terminalInvalidGrantCodes.contains(where: { combinedLower.contains($0) }) {
            let label = code ?? "invalid_grant"
            let detail = description ?? "Refresh token is no longer valid."
            return .quarantinable(
                reason: .invalidGrant,
                message: "Codex OAuth refresh rejected (\(label)): \(detail)"
            )
        }
        if combinedLower.contains("token_revoked") || combinedLower.contains("revoked") {
            return .quarantinable(
                reason: .revoked,
                message: "Codex OAuth refresh rejected (\(code ?? "revoked")): \(description ?? "Token revoked.")"
            )
        }
        if combinedLower.contains("suspended") || combinedLower.contains("deactivated") || combinedLower.contains("banned") {
            return .quarantinable(
                reason: .accountSuspended,
                message: "Codex OAuth refresh rejected: account suspended."
            )
        }
        if response.statusCode == 401 {
            let label = code ?? "http_401"
            let detail = description ?? "Unauthorized refresh token."
            return .quarantinable(
                reason: .invalidGrant,
                message: "Codex OAuth refresh rejected (\(label)): \(detail)"
            )
        }
        if response.statusCode == 429 {
            return .rateLimited(
                retryAfterSeconds: parseRetryAfterSeconds(response),
                message: "Codex OAuth token refresh rate limited (HTTP 429)."
            )
        }
        return .transientNetwork(
            message: "Codex OAuth token refresh failed (HTTP \(response.statusCode)\(code.map { ", \($0)" } ?? ""))."
        )
    }

    private static func isLiveAuthFresher(live: CodexParsedAuthFile, than stored: CodexAuthCredentials) -> Bool {
        let tokensDiffer = live.credentials.accessToken != stored.accessToken
            || live.credentials.refreshToken != stored.refreshToken
        guard tokensDiffer else { return false }

        let liveAccessExp = live.accessTokenExpiresAt
        let storedAccessExp = CodexAuthCodec.decodeJWTClaims(stored.accessToken)?.expiresAt
        if let liveAccessExp, let storedAccessExp {
            if liveAccessExp > storedAccessExp { return true }
            if liveAccessExp < storedAccessExp { return false }
        } else if liveAccessExp != nil && storedAccessExp == nil {
            return true
        }

        if let liveRefresh = live.credentials.lastRefresh, let storedRefresh = stored.lastRefresh {
            if liveRefresh > storedRefresh { return true }
            if liveRefresh < storedRefresh { return false }
        } else if live.credentials.lastRefresh != nil && stored.lastRefresh == nil {
            return true
        }

        return false
    }

    private static func mapRPCError(_ error: CodexJSONRPCError, context: String) -> ProviderAdapterError {
        let lower = error.message.lowercased()
        if lower.contains("invalid_grant") || lower.contains("refresh_token") && (lower.contains("invalid") || lower.contains("expired") || lower.contains("reused")) {
            return .quarantinable(reason: .invalidGrant, message: "Codex \(context): \(error.message)")
        }
        if lower.contains("revoked") || lower.contains("token_revoked") || lower.contains("signed out") {
            return .quarantinable(reason: .revoked, message: "Codex \(context): \(error.message)")
        }
        if lower.contains("suspended") || lower.contains("deactivated") || lower.contains("banned") {
            return .quarantinable(reason: .accountSuspended, message: "Codex \(context): \(error.message)")
        }
        if lower.contains("invalid_token") || lower.contains("unauthorized") || lower.contains("unauthenticated") || lower.contains("auth required") {
            return .quarantinable(reason: .invalidToken, message: "Codex \(context): \(error.message)")
        }
        if lower.contains("rate limit") || lower.contains("too many requests") || error.code == 429 {
            return .rateLimited(retryAfterSeconds: nil, message: "Codex \(context): \(error.message)")
        }
        return .transientNetwork(message: "Codex \(context) RPC failed (\(error.code)): \(error.message)")
    }

    private static func isFresherOrDistinct(candidate: CodexAuthCredentials, than stored: CodexAuthCredentials) -> Bool {
        if let cRefresh = candidate.lastRefresh, let sRefresh = stored.lastRefresh {
            if cRefresh > sRefresh { return true }
            if cRefresh < sRefresh { return false }
        } else if candidate.lastRefresh != nil && stored.lastRefresh == nil {
            return true
        }
        return candidate.accessToken != stored.accessToken || candidate.refreshToken != stored.refreshToken
    }

    private static func makeProfile(
        from parsed: CodexParsedAuthFile,
        importSource: AccountImportSource,
        now: Date
    ) -> AccountProfile {
        let claims = parsed.idTokenClaims
        let accessClaims = parsed.accessTokenClaims
        let accountID = parsed.effectiveAccountID
        let userID = parsed.effectiveUserID
        let email = parsed.effectiveEmail
        let rawPlan = CodexAuthCodec.nonEmpty(claims?.chatgptPlanType)
            ?? CodexAuthCodec.nonEmpty(accessClaims?.chatgptPlanType)
        let label = email ?? accountID ?? userID ?? "Codex Account"
        let tier = CodexAuthCodec.mapPlanTier(rawPlan)
        return AccountProfile(
            id: CodexAuthCodec.deterministicAccountID(accountID: accountID, userID: userID, email: email),
            provider: .codex,
            label: label,
            email: email,
            plan: rawPlan,
            providerAccountID: accountID,
            organizationID: claims?.organizationID ?? accessClaims?.organizationID,
            organizationName: claims?.organizationName ?? accessClaims?.organizationName,
            organizationRole: claims?.organizationRole ?? accessClaims?.organizationRole,
            subscriptionTier: tier,
            rawTier: rawPlan,
            health: .ready,
            importSource: importSource,
            tokenExpiresAt: parsed.effectiveExpiresAt,
            lastRefreshedAt: parsed.credentials.lastRefresh ?? now,
            createdAt: now,
            updatedAt: now,
            providerUserID: userID
        )
    }

    private func maxDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case let (l?, r?): return l >= r ? l : r
        case let (l?, nil): return l
        case let (nil, r?): return r
        case (nil, nil): return nil
        }
    }

    private static func mergePartialErrors(_ lhs: String?, _ rhs: String?) -> String? {
        switch (lhs, rhs) {
        case let (l?, r?): return "\(l); \(r)"
        case let (l?, nil): return l
        case let (nil, r?): return r
        case (nil, nil): return nil
        }
    }
}
