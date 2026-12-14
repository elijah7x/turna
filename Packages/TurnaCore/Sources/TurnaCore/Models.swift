import Foundation

public enum ProviderID: String, CaseIterable, Codable, Equatable, Hashable, Sendable, CodingKeyRepresentable {
    case claude
    case codex
    case antigravity

    public var displayName: String {
        switch self {
        case .claude:
            return "Claude"
        case .codex:
            return "Codex"
        case .antigravity:
            return "Antigravity"
        }
    }
}

public typealias ProviderKind = ProviderID

public struct AccountID: RawRepresentable, Codable, Equatable, Hashable, Sendable, CustomStringConvertible, CodingKeyRepresentable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String {
        rawValue
    }
}

public enum SubscriptionTier: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case pro
    case max5x = "max_5x"
    case max20x = "max_20x"
    case plus
    case team
    case enterprise
    case ultra
    case ultra5x = "ultra_5x"
    case ultra20x = "ultra_20x"
    case go
    case free
    case unknown

    public func refined(withRawTier rawTier: String?) -> SubscriptionTier {
        guard self == .ultra,
              let lower = rawTier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !lower.isEmpty
        else {
            return self
        }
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
        return self
    }
}

public enum AntigravityOAuthClientKey: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case enterprise = "antigravity_enterprise"
    case gcp = "antigravity_gcp"
}

public enum AccountHealth: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case active
    case ready
    case degraded
    case rateLimited = "rate_limited"
    case quarantined
    case disabled
}

public enum QuarantineReasonCode: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case invalidGrant = "invalid_grant"
    case invalidToken = "invalid_token"
    case revoked
    case oauthClientMismatch = "oauth_client_mismatch"
    case validationBlocked = "validation_blocked"
    case accountSuspended = "account_suspended"
}

public struct QuarantineInfo: Codable, Equatable, Hashable, Sendable {
    public let reasonCode: QuarantineReasonCode
    public let message: String?
    public let quarantinedAt: Date
    /// Optional provider-hosted page the user can open to resolve the quarantine (e.g. re-auth / billing).
    /// Synthesized `Decodable` uses `decodeIfPresent`, so JSON written before this field existed decodes it as `nil`.
    public let actionURL: String?

    public init(
        reasonCode: QuarantineReasonCode,
        message: String? = nil,
        quarantinedAt: Date,
        actionURL: String? = nil
    ) {
        self.reasonCode = reasonCode
        self.message = message
        self.quarantinedAt = quarantinedAt
        self.actionURL = actionURL
    }

    public func resolvedActionURL(accountEmail: String?) -> URL? {
        resolvedVerificationActionURL(rawURL: actionURL, accountEmail: accountEmail)
    }
}

private let verificationQueryValueAllowedCharacters = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
)

public func resolvedVerificationActionURL(rawURL: String?, accountEmail: String?) -> URL? {
    guard let trimmedRaw = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines),
          !trimmedRaw.isEmpty,
          let url = URL(string: trimmedRaw),
          var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let scheme = components.scheme?.lowercased(),
          scheme == "https" || scheme == "http",
          let host = components.host,
          !host.isEmpty
    else {
        return nil
    }

    guard scheme == "https",
          host.lowercased() == "accounts.google.com",
          let trimmedEmail = accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines),
          !trimmedEmail.isEmpty
    else {
        return url
    }

    guard let encodedEmail = trimmedEmail.addingPercentEncoding(
        withAllowedCharacters: verificationQueryValueAllowedCharacters
    ) else {
        return url
    }

    var encodedQueryItems = components.percentEncodedQueryItems ?? []
    var foundAuthUser = false
    var didModify = false

    for index in encodedQueryItems.indices {
        let decodedName = encodedQueryItems[index].name.removingPercentEncoding ?? encodedQueryItems[index].name
        guard decodedName.caseInsensitiveCompare("authuser") == .orderedSame else {
            continue
        }
        foundAuthUser = true
        let decodedValue = encodedQueryItems[index].value?.removingPercentEncoding ?? encodedQueryItems[index].value
        let trimmedValue = decodedValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmedValue.isEmpty {
            encodedQueryItems[index] = URLQueryItem(name: "authuser", value: encodedEmail)
            didModify = true
        }
    }

    if !foundAuthUser {
        encodedQueryItems.append(URLQueryItem(name: "authuser", value: encodedEmail))
        didModify = true
    }

    guard didModify else {
        return url
    }

    components.percentEncodedQueryItems = encodedQueryItems
    return components.url ?? url
}

public enum AccountImportSource: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case manual
    case liveDetected = "live_detected"
    case claudeSwap = "claude_swap"
    case codexSwitcher = "codex_switcher"
    case antigravityTools = "antigravity_tools"
}

public struct AntigravityDeviceProfile: Codable, Equatable, Hashable, Sendable {
    public let machineId: String
    public let macMachineId: String
    public let devDeviceId: String
    public let sqmId: String
    public let serviceMachineId: String

    public init(
        machineId: String,
        macMachineId: String,
        devDeviceId: String,
        sqmId: String,
        serviceMachineId: String
    ) {
        self.machineId = machineId
        self.macMachineId = macMachineId
        self.devDeviceId = devDeviceId
        self.sqmId = sqmId
        self.serviceMachineId = serviceMachineId
    }

    public static func generateRandom() -> AntigravityDeviceProfile {
        AntigravityDeviceProfile(
            machineId: randomLowercaseHex64(),
            macMachineId: randomLowercaseHex64(),
            devDeviceId: UUID().uuidString.lowercased(),
            sqmId: "{\(UUID().uuidString.uppercased())}",
            serviceMachineId: UUID().uuidString.lowercased()
        )
    }

    private static func randomLowercaseHex64() -> String {
        let hexDigits: [Character] = [
            "0", "1", "2", "3", "4", "5", "6", "7",
            "8", "9", "a", "b", "c", "d", "e", "f",
        ]
        var generator = SystemRandomNumberGenerator()
        var output = String()
        output.reserveCapacity(64)
        for _ in 0..<4 {
            var word = generator.next()
            for _ in 0..<16 {
                output.append(hexDigits[Int(word & 0xF)])
                word >>= 4
            }
        }
        return output
    }
}

public struct ResetCreditsInfo: Codable, Equatable, Hashable, Sendable {
    public let availableCount: Int
    public let expiresAt: Date?
    public let lastConsumedAt: Date?
    public let autoConsumeEligible: Bool
    public let nextCreditID: String?

    public init(
        availableCount: Int,
        expiresAt: Date? = nil,
        lastConsumedAt: Date? = nil,
        autoConsumeEligible: Bool = false,
        nextCreditID: String? = nil
    ) {
        self.availableCount = max(availableCount, 0)
        self.expiresAt = expiresAt
        self.lastConsumedAt = lastConsumedAt
        self.autoConsumeEligible = autoConsumeEligible
        self.nextCreditID = nextCreditID
    }

    private enum CodingKeys: String, CodingKey {
        case availableCount
        case expiresAt
        case lastConsumedAt
        case autoConsumeEligible
        case nextCreditID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.availableCount = max(try container.decode(Int.self, forKey: .availableCount), 0)
        self.expiresAt = try container.decodeIfPresent(Date.self, forKey: .expiresAt)
        self.lastConsumedAt = try container.decodeIfPresent(Date.self, forKey: .lastConsumedAt)
        self.autoConsumeEligible = try container.decodeIfPresent(Bool.self, forKey: .autoConsumeEligible) ?? false
        self.nextCreditID = try container.decodeIfPresent(String.self, forKey: .nextCreditID)
    }
}

public struct ExtraUsageInfo: Codable, Equatable, Hashable, Sendable {
    public let isEnabled: Bool
    public let usedCredits: Double
    public let monthlyLimit: Double
    public let usedPercent: Double
    public let currency: String?
    public let resetsAt: Date?

    public init(
        isEnabled: Bool,
        usedCredits: Double,
        monthlyLimit: Double,
        usedPercent: Double,
        currency: String? = nil,
        resetsAt: Date? = nil
    ) {
        self.isEnabled = isEnabled
        self.usedCredits = usedCredits
        self.monthlyLimit = monthlyLimit
        self.usedPercent = usedPercent
        self.currency = currency
        self.resetsAt = resetsAt
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case usedCredits
        case monthlyLimit
        case usedPercent
        case currency
        case resetsAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        self.usedCredits = try container.decode(Double.self, forKey: .usedCredits)
        self.monthlyLimit = try container.decode(Double.self, forKey: .monthlyLimit)
        self.usedPercent = try container.decode(Double.self, forKey: .usedPercent)
        self.currency = try container.decodeIfPresent(String.self, forKey: .currency)
        self.resetsAt = try container.decodeIfPresent(Date.self, forKey: .resetsAt)
    }
}

public enum QuotaSource: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case oauthUsageAPI = "oauth_usage_api"
    case haikuHeaderProbe = "haiku_header_probe"
    case codexAppServer = "codex_app_server"
    case codexWhamHTTP = "codex_wham_http"
    case cloudcodeSummary = "cloudcode_summary"
    case cloudcodeModels = "cloudcode_models"
    case cachedFallback = "cached_fallback"
}

public enum CodexAppRestartStrategy: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case notifyOnly = "notify_only"
    case gracefulRestart = "graceful_restart"
}

public enum MenuBarWindowMode: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case off
    case fiveHour = "5h"
    case weekly = "7d"
    case both = "both"
}

public enum CandidateRankingStrategy: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case balanced
    case burnSoonestReset = "burn_soonest_reset"
}

public struct NoReturnRecord: Codable, Equatable, Hashable, Sendable {
    public let switchedOutAt: Date
    public let switchedOutUsedFraction: Double
    public let previousResetsAt: Date?

    public init(
        switchedOutAt: Date,
        switchedOutUsedFraction: Double,
        previousResetsAt: Date? = nil
    ) {
        self.switchedOutAt = switchedOutAt
        self.switchedOutUsedFraction = switchedOutUsedFraction
        self.previousResetsAt = previousResetsAt
    }
}

public struct FileFingerprint: Codable, Equatable, Hashable, Sendable {
    public let path: String
    public let mtimeNanoseconds: Int64
    public let sha256Hex: String
    public let recordedAccountKey: String?

    public init(
        path: String,
        mtimeNanoseconds: Int64,
        sha256Hex: String,
        recordedAccountKey: String? = nil
    ) {
        self.path = path
        self.mtimeNanoseconds = mtimeNanoseconds
        self.sha256Hex = sha256Hex
        self.recordedAccountKey = recordedAccountKey
    }
}

public struct AccountProfile: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: AccountID
    public let provider: ProviderID
    public var label: String
    public var email: String?
    public var plan: String?
    public var isEnabled: Bool
    public var quarantinedUntil: Date?
    public var providerAccountID: String?
    public var organizationID: String?
    public var organizationName: String?
    public var organizationRole: String?
    public var workspaceRole: String?
    public var subscriptionTier: SubscriptionTier
    public var rawTier: String?
    public var oauthClientKey: AntigravityOAuthClientKey?
    public var credentialSlotID: String
    public var health: AccountHealth
    public var quarantine: QuarantineInfo?
    public var priority: Int
    public var autoSwitchEligible: Bool
    public var importSource: AccountImportSource
    public var tokenExpiresAt: Date?
    public var lastRefreshedAt: Date?
    public var lastSwitchedOutAt: Date?
    public var deviceProfile: AntigravityDeviceProfile?
    public var cloudCompanionProjectID: String?
    public var profileFetchedAt: Date?
    public var createdAt: Date
    public var updatedAt: Date
    public var providerUserID: String?

    public init(
        id: AccountID,
        provider: ProviderID,
        label: String,
        email: String? = nil,
        plan: String? = nil,
        isEnabled: Bool = true,
        quarantinedUntil: Date? = nil,
        providerAccountID: String? = nil,
        organizationID: String? = nil,
        organizationName: String? = nil,
        organizationRole: String? = nil,
        workspaceRole: String? = nil,
        subscriptionTier: SubscriptionTier = .unknown,
        rawTier: String? = nil,
        oauthClientKey: AntigravityOAuthClientKey? = nil,
        credentialSlotID: String? = nil,
        health: AccountHealth = .ready,
        quarantine: QuarantineInfo? = nil,
        priority: Int = 100,
        autoSwitchEligible: Bool = true,
        importSource: AccountImportSource = .manual,
        tokenExpiresAt: Date? = nil,
        lastRefreshedAt: Date? = nil,
        lastSwitchedOutAt: Date? = nil,
        deviceProfile: AntigravityDeviceProfile? = nil,
        cloudCompanionProjectID: String? = nil,
        profileFetchedAt: Date? = nil,
        createdAt: Date = Date(timeIntervalSince1970: 0),
        updatedAt: Date = Date(timeIntervalSince1970: 0),
        providerUserID: String? = nil
    ) {
        self.id = id
        self.provider = provider
        self.label = label
        self.email = email
        self.plan = plan
        self.isEnabled = isEnabled
        self.quarantinedUntil = quarantinedUntil
        self.providerAccountID = providerAccountID
        self.organizationID = organizationID
        self.organizationName = organizationName
        self.organizationRole = organizationRole
        self.workspaceRole = workspaceRole
        self.subscriptionTier = subscriptionTier
        self.rawTier = rawTier
        self.oauthClientKey = oauthClientKey
        self.credentialSlotID = credentialSlotID ?? "\(provider.rawValue):\(id.rawValue)"
        self.health = health
        self.quarantine = quarantine
        self.priority = priority
        self.autoSwitchEligible = autoSwitchEligible
        self.importSource = importSource
        self.tokenExpiresAt = tokenExpiresAt
        self.lastRefreshedAt = lastRefreshedAt
        self.lastSwitchedOutAt = lastSwitchedOutAt
        self.deviceProfile = deviceProfile
        self.cloudCompanionProjectID = cloudCompanionProjectID
        self.profileFetchedAt = profileFetchedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.providerUserID = providerUserID
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case provider
        case label
        case email
        case plan
        case isEnabled
        case quarantinedUntil
        case providerAccountID
        case providerUserID
        case organizationID
        case organizationName
        case organizationRole
        case workspaceRole
        case subscriptionTier
        case rawTier
        case oauthClientKey
        case credentialSlotID
        case health
        case quarantine
        case priority
        case autoSwitchEligible
        case importSource
        case tokenExpiresAt
        case lastRefreshedAt
        case lastSwitchedOutAt
        case deviceProfile
        case cloudCompanionProjectID
        case profileFetchedAt
        case createdAt
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(AccountID.self, forKey: .id)
        let provider = try container.decode(ProviderID.self, forKey: .provider)
        self.id = id
        self.provider = provider
        self.label = try container.decode(String.self, forKey: .label)
        self.email = try container.decodeIfPresent(String.self, forKey: .email)
        self.plan = try container.decodeIfPresent(String.self, forKey: .plan)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.quarantinedUntil = try container.decodeIfPresent(Date.self, forKey: .quarantinedUntil)
        self.providerAccountID = try container.decodeIfPresent(String.self, forKey: .providerAccountID)
        self.providerUserID = try container.decodeIfPresent(String.self, forKey: .providerUserID)
        self.organizationID = try container.decodeIfPresent(String.self, forKey: .organizationID)
        self.organizationName = try container.decodeIfPresent(String.self, forKey: .organizationName)
        self.organizationRole = try container.decodeIfPresent(String.self, forKey: .organizationRole)
        self.workspaceRole = try container.decodeIfPresent(String.self, forKey: .workspaceRole)
        self.subscriptionTier = try container.decodeIfPresent(SubscriptionTier.self, forKey: .subscriptionTier) ?? .unknown
        self.rawTier = try container.decodeIfPresent(String.self, forKey: .rawTier)
        self.oauthClientKey = try container.decodeIfPresent(AntigravityOAuthClientKey.self, forKey: .oauthClientKey)
        self.credentialSlotID = try container.decodeIfPresent(String.self, forKey: .credentialSlotID) ?? "\(provider.rawValue):\(id.rawValue)"
        self.health = try container.decodeIfPresent(AccountHealth.self, forKey: .health) ?? .ready
        self.quarantine = try container.decodeIfPresent(QuarantineInfo.self, forKey: .quarantine)
        self.priority = try container.decodeIfPresent(Int.self, forKey: .priority) ?? 100
        self.autoSwitchEligible = try container.decodeIfPresent(Bool.self, forKey: .autoSwitchEligible) ?? true
        self.importSource = try container.decodeIfPresent(AccountImportSource.self, forKey: .importSource) ?? .manual
        self.tokenExpiresAt = try container.decodeIfPresent(Date.self, forKey: .tokenExpiresAt)
        self.lastRefreshedAt = try container.decodeIfPresent(Date.self, forKey: .lastRefreshedAt)
        self.lastSwitchedOutAt = try container.decodeIfPresent(Date.self, forKey: .lastSwitchedOutAt)
        self.deviceProfile = try container.decodeIfPresent(AntigravityDeviceProfile.self, forKey: .deviceProfile)
        self.cloudCompanionProjectID = try container.decodeIfPresent(String.self, forKey: .cloudCompanionProjectID)
        self.profileFetchedAt = try container.decodeIfPresent(Date.self, forKey: .profileFetchedAt)
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date(timeIntervalSince1970: 0)
    }

    public func isQuarantined(at now: Date) -> Bool {
        if let quarantinedUntil, quarantine == nil || quarantine?.reasonCode == .validationBlocked {
            return quarantinedUntil > now
        }
        return health == .quarantined || quarantine != nil
    }

    public func isEligible(at now: Date) -> Bool {
        isEnabled && autoSwitchEligible && health != .disabled && !isQuarantined(at: now)
    }

    /// Cross-import deduplication key aligned with `docs/providers.md` section 1.1.2.
    public var deduplicationKey: String {
        let normalizedProviderAccountID = Self.normalizedIdentifier(providerAccountID)
        let normalizedEmail = Self.normalizedIdentifier(email)?.lowercased()
        let normalizedOrganizationID = Self.normalizedIdentifier(organizationID)

        switch provider {
        case .claude:
            if let normalizedProviderAccountID {
                if let normalizedOrganizationID {
                    return "claude:\(normalizedProviderAccountID):\(normalizedOrganizationID)"
                }
                return "claude:\(normalizedProviderAccountID)"
            }
            if let normalizedEmail {
                if let normalizedOrganizationID {
                    return "claude:\(normalizedEmail):\(normalizedOrganizationID)"
                }
                return "claude:\(normalizedEmail):"
            }
            return "claude:id:\(id.rawValue)"

        case .codex:
            let normalizedCodexAccountID = Self.normalizedIdentifier(providerAccountID)?.lowercased()
            let normalizedProviderUserID = Self.normalizedIdentifier(providerUserID)?.lowercased()
            if let normalizedCodexAccountID {
                if let normalizedEmail {
                    return "codex:\(normalizedCodexAccountID):\(normalizedEmail)"
                }
                if let normalizedProviderUserID {
                    return "codex:\(normalizedCodexAccountID):\(normalizedProviderUserID)"
                }
                return "codex:\(normalizedCodexAccountID)"
            }
            if let normalizedEmail {
                return "codex:\(normalizedEmail)"
            }
            return "codex:id:\(id.rawValue)"

        case .antigravity:
            if let normalizedProviderAccountID {
                return "antigravity:\(normalizedProviderAccountID)"
            }
            if let normalizedEmail {
                return "antigravity:\(normalizedEmail)"
            }
            return "antigravity:id:\(id.rawValue)"
        }
    }

    private static func normalizedIdentifier(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

public struct QuotaWindow: Codable, Equatable, Hashable, Sendable {
    /// Consumed fraction normalized to `[0.0, 1.0]`.
    public let utilization: Double
    /// Timestamp when this quota window resets, if reported by the provider.
    public let resetsAt: Date?
    /// Length of the quota window in seconds (e.g. 18000 for 5h, 604800 for 7d), when known.
    public let windowSeconds: Int?

    public init(utilization: Double, resetsAt: Date? = nil, windowSeconds: Int? = nil) {
        self.utilization = Self.clampUnit(utilization)
        self.resetsAt = resetsAt
        self.windowSeconds = windowSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case utilization
        case resetsAt
        case windowSeconds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawUtilization = try container.decode(Double.self, forKey: .utilization)
        self.utilization = Self.clampUnit(rawUtilization)
        self.resetsAt = try container.decodeIfPresent(Date.self, forKey: .resetsAt)
        self.windowSeconds = try container.decodeIfPresent(Int.self, forKey: .windowSeconds)
    }

    /// Remaining fraction normalized to `[0.0, 1.0]`.
    public var remainingFraction: Double {
        Self.clampUnit(1.0 - utilization)
    }

    /// Consumed percentage normalized to `[0.0, 100.0]`.
    public var usedPercent: Double {
        utilization * 100.0
    }

    /// Remaining percentage normalized to `[0.0, 100.0]`.
    public var remainingPercent: Double {
        remainingFraction * 100.0
    }

    public var isExhausted: Bool {
        remainingFraction <= 0.0
    }

    private static func clampUnit(_ value: Double) -> Double {
        if value.isNaN { return 1.0 }
        return min(max(value, 0.0), 1.0)
    }
}

public struct ModelQuotaBucket: Codable, Equatable, Hashable, Sendable {
    public let bucketID: String
    public let displayName: String
    public let window: QuotaWindow
    public let isDepleted: Bool

    public init(
        bucketID: String,
        displayName: String,
        window: QuotaWindow,
        isDepleted: Bool? = nil
    ) {
        self.bucketID = bucketID
        self.displayName = displayName
        self.window = window
        self.isDepleted = isDepleted ?? (window.remainingFraction <= 0.005)
    }

    private enum CodingKeys: String, CodingKey {
        case bucketID
        case displayName
        case window
        case isDepleted
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.bucketID = try container.decode(String.self, forKey: .bucketID)
        self.displayName = try container.decode(String.self, forKey: .displayName)
        let window = try container.decode(QuotaWindow.self, forKey: .window)
        self.window = window
        self.isDepleted = try container.decodeIfPresent(Bool.self, forKey: .isDepleted) ?? (window.remainingFraction <= 0.005)
    }
}

public enum QuotaPoolKind: String, Codable, Sendable, Hashable {
    case gemini
    case thirdParty = "third_party"
}

public struct QuotaPoolSnapshot: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let kind: QuotaPoolKind
    public let displayName: String
    public let primaryWindow: QuotaWindow
    public let secondaryWindow: QuotaWindow?
    public let memberModels: [String]

    public var id: String { kind.rawValue }

    public init(
        kind: QuotaPoolKind,
        displayName: String,
        primaryWindow: QuotaWindow,
        secondaryWindow: QuotaWindow? = nil,
        memberModels: [String] = []
    ) {
        self.kind = kind
        self.displayName = displayName
        self.primaryWindow = primaryWindow
        self.secondaryWindow = secondaryWindow
        self.memberModels = memberModels
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case displayName
        case primaryWindow
        case secondaryWindow
        case memberModels
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = try container.decode(QuotaPoolKind.self, forKey: .kind)
        self.displayName = try container.decode(String.self, forKey: .displayName)
        self.primaryWindow = try container.decode(QuotaWindow.self, forKey: .primaryWindow)
        self.secondaryWindow = try container.decodeIfPresent(QuotaWindow.self, forKey: .secondaryWindow)
        self.memberModels = try container.decodeIfPresent([String].self, forKey: .memberModels) ?? []
    }
}

public struct QuotaSnapshot: Codable, Equatable, Hashable, Sendable {
    public let accountID: AccountID
    public let provider: ProviderID
    public let fetchedAt: Date
    public let primaryWindow: QuotaWindow
    public let secondaryWindow: QuotaWindow?
    public let modelBuckets: [ModelQuotaBucket]
    public let poolQuotas: [QuotaPoolSnapshot]
    public let tier: SubscriptionTier
    public let rawTier: String?
    public let resetCredits: ResetCreditsInfo?
    public let extraUsage: ExtraUsageInfo?
    public let source: QuotaSource
    public let partialError: String?

    public init(
        accountID: AccountID,
        provider: ProviderID,
        fetchedAt: Date,
        primaryWindow: QuotaWindow,
        secondaryWindow: QuotaWindow? = nil,
        modelBuckets: [ModelQuotaBucket] = [],
        poolQuotas: [QuotaPoolSnapshot] = [],
        tier: SubscriptionTier = .unknown,
        rawTier: String? = nil,
        resetCredits: ResetCreditsInfo? = nil,
        extraUsage: ExtraUsageInfo? = nil,
        source: QuotaSource = .oauthUsageAPI,
        partialError: String? = nil
    ) {
        self.accountID = accountID
        self.provider = provider
        self.fetchedAt = fetchedAt
        self.primaryWindow = primaryWindow
        self.secondaryWindow = secondaryWindow
        self.modelBuckets = modelBuckets
        self.poolQuotas = poolQuotas
        self.tier = tier
        self.rawTier = rawTier
        self.resetCredits = resetCredits
        self.extraUsage = extraUsage
        self.source = source
        self.partialError = partialError
    }

    private enum CodingKeys: String, CodingKey {
        case accountID
        case provider
        case fetchedAt
        case primaryWindow
        case secondaryWindow
        case modelBuckets
        case poolQuotas
        case tier
        case rawTier
        case resetCredits
        case extraUsage
        case source
        case partialError
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.accountID = try container.decode(AccountID.self, forKey: .accountID)
        self.provider = try container.decode(ProviderID.self, forKey: .provider)
        self.fetchedAt = try container.decode(Date.self, forKey: .fetchedAt)
        self.primaryWindow = try container.decode(QuotaWindow.self, forKey: .primaryWindow)
        self.secondaryWindow = try container.decodeIfPresent(QuotaWindow.self, forKey: .secondaryWindow)
        self.modelBuckets = try container.decodeIfPresent([ModelQuotaBucket].self, forKey: .modelBuckets) ?? []
        self.poolQuotas = try container.decodeIfPresent([QuotaPoolSnapshot].self, forKey: .poolQuotas) ?? []
        self.tier = try container.decodeIfPresent(SubscriptionTier.self, forKey: .tier) ?? .unknown
        self.rawTier = try container.decodeIfPresent(String.self, forKey: .rawTier)
        self.resetCredits = try container.decodeIfPresent(ResetCreditsInfo.self, forKey: .resetCredits)
        self.extraUsage = try container.decodeIfPresent(ExtraUsageInfo.self, forKey: .extraUsage)
        self.source = try container.decodeIfPresent(QuotaSource.self, forKey: .source) ?? .oauthUsageAPI
        self.partialError = try container.decodeIfPresent(String.self, forKey: .partialError)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(accountID, forKey: .accountID)
        try container.encode(provider, forKey: .provider)
        try container.encode(fetchedAt, forKey: .fetchedAt)
        try container.encode(primaryWindow, forKey: .primaryWindow)
        try container.encodeIfPresent(secondaryWindow, forKey: .secondaryWindow)
        try container.encode(modelBuckets, forKey: .modelBuckets)
        try container.encode(poolQuotas, forKey: .poolQuotas)
        try container.encode(tier, forKey: .tier)
        try container.encodeIfPresent(rawTier, forKey: .rawTier)
        try container.encodeIfPresent(resetCredits, forKey: .resetCredits)
        try container.encodeIfPresent(extraUsage, forKey: .extraUsage)
        try container.encode(source, forKey: .source)
        try container.encodeIfPresent(partialError, forKey: .partialError)
    }

    /// Effective remaining headroom bounded by the tighter of primary and secondary windows.
    public var effectiveRemainingFraction: Double {
        if let secondaryWindow {
            return min(primaryWindow.remainingFraction, secondaryWindow.remainingFraction)
        }
        return primaryWindow.remainingFraction
    }

    /// Elapsed seconds between `fetchedAt` and `now`, clamped to non-negative values.
    public func staleness(at now: Date) -> TimeInterval {
        max(0.0, now.timeIntervalSince(fetchedAt))
    }
}

public struct AutoSwitchPolicy: Codable, Equatable, Hashable, Sendable {
    public var isEnabled: Bool
    /// Auto-switch triggers when the active account's remaining fraction is at or below this threshold.
    public var triggerRemainingFraction: Double
    /// Minimum remaining headroom advantage a candidate must have over the active account.
    public var hysteresisFraction: Double
    /// Minimum elapsed seconds since the last switch before another automatic switch is allowed.
    public var cooldownSeconds: TimeInterval
    /// Secondary (7-day) remaining fraction threshold that triggers auto-switch evaluation.
    public var secondaryTriggerRemainingFraction: Double
    /// Remaining fraction threshold for critical model buckets.
    public var criticalBucketTriggerRemainingFraction: Double
    /// Remaining fraction at or below which an account is considered hard-exhausted.
    public var hardExhaustedRemainingFraction: Double
    /// Remaining fraction required for an account to be considered recovered.
    public var recoverRemainingFraction: Double
    /// Number of consecutive soft-threshold breach samples required before switching.
    public var consecutiveBreachRequired: Int
    /// Minimum remaining fraction required to bypass a no-return bar prior to reset.
    public var noReturnMinRemainingFraction: Double
    /// Minimum elapsed seconds since switching out before an account can be switched back without reset.
    public var noReturnMinDurationSeconds: TimeInterval
    /// Candidate ranking strategy when choosing the next account.
    public var rankingStrategy: CandidateRankingStrategy
    /// Model bucket IDs whose remaining quota triggers auto-switch evaluation.
    public var criticalBucketIDs: [String]

    public init(
        isEnabled: Bool = true,
        triggerRemainingFraction: Double = 0.15,
        hysteresisFraction: Double = 0.10,
        cooldownSeconds: TimeInterval = 300,
        secondaryTriggerRemainingFraction: Double = 0.05,
        criticalBucketTriggerRemainingFraction: Double = 0.05,
        hardExhaustedRemainingFraction: Double = 0.005,
        recoverRemainingFraction: Double = 0.20,
        consecutiveBreachRequired: Int = 2,
        noReturnMinRemainingFraction: Double = 0.25,
        noReturnMinDurationSeconds: TimeInterval = 900,
        rankingStrategy: CandidateRankingStrategy = .balanced,
        criticalBucketIDs: [String] = []
    ) {
        self.isEnabled = isEnabled
        self.triggerRemainingFraction = Self.clampUnit(triggerRemainingFraction)
        self.hysteresisFraction = Self.clampUnit(hysteresisFraction)
        self.cooldownSeconds = max(cooldownSeconds, 0.0)
        self.secondaryTriggerRemainingFraction = Self.clampUnit(secondaryTriggerRemainingFraction)
        self.criticalBucketTriggerRemainingFraction = Self.clampUnit(criticalBucketTriggerRemainingFraction)
        self.hardExhaustedRemainingFraction = Self.clampUnit(hardExhaustedRemainingFraction)
        self.recoverRemainingFraction = Self.clampUnit(recoverRemainingFraction)
        self.consecutiveBreachRequired = max(consecutiveBreachRequired, 1)
        self.noReturnMinRemainingFraction = Self.clampUnit(noReturnMinRemainingFraction)
        self.noReturnMinDurationSeconds = max(noReturnMinDurationSeconds, 0.0)
        self.rankingStrategy = rankingStrategy
        self.criticalBucketIDs = criticalBucketIDs
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case triggerRemainingFraction
        case hysteresisFraction
        case cooldownSeconds
        case secondaryTriggerRemainingFraction
        case criticalBucketTriggerRemainingFraction
        case hardExhaustedRemainingFraction
        case recoverRemainingFraction
        case consecutiveBreachRequired
        case noReturnMinRemainingFraction
        case noReturnMinDurationSeconds
        case rankingStrategy
        case criticalBucketIDs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.triggerRemainingFraction = Self.clampUnit(
            try container.decodeIfPresent(Double.self, forKey: .triggerRemainingFraction) ?? 0.15
        )
        self.hysteresisFraction = Self.clampUnit(
            try container.decodeIfPresent(Double.self, forKey: .hysteresisFraction) ?? 0.10
        )
        self.cooldownSeconds = max(
            try container.decodeIfPresent(TimeInterval.self, forKey: .cooldownSeconds) ?? 300,
            0.0
        )
        self.secondaryTriggerRemainingFraction = Self.clampUnit(
            try container.decodeIfPresent(Double.self, forKey: .secondaryTriggerRemainingFraction) ?? 0.05
        )
        self.criticalBucketTriggerRemainingFraction = Self.clampUnit(
            try container.decodeIfPresent(Double.self, forKey: .criticalBucketTriggerRemainingFraction) ?? 0.05
        )
        self.hardExhaustedRemainingFraction = Self.clampUnit(
            try container.decodeIfPresent(Double.self, forKey: .hardExhaustedRemainingFraction) ?? 0.005
        )
        self.recoverRemainingFraction = Self.clampUnit(
            try container.decodeIfPresent(Double.self, forKey: .recoverRemainingFraction) ?? 0.20
        )
        self.consecutiveBreachRequired = max(
            try container.decodeIfPresent(Int.self, forKey: .consecutiveBreachRequired) ?? 2,
            1
        )
        self.noReturnMinRemainingFraction = Self.clampUnit(
            try container.decodeIfPresent(Double.self, forKey: .noReturnMinRemainingFraction) ?? 0.25
        )
        self.noReturnMinDurationSeconds = max(
            try container.decodeIfPresent(TimeInterval.self, forKey: .noReturnMinDurationSeconds) ?? 900,
            0.0
        )
        self.rankingStrategy = try container.decodeIfPresent(CandidateRankingStrategy.self, forKey: .rankingStrategy) ?? .balanced
        self.criticalBucketIDs = try container.decodeIfPresent([String].self, forKey: .criticalBucketIDs) ?? []
    }

    public static let `default` = AutoSwitchPolicy()

    private static func clampUnit(_ value: Double) -> Double {
        if value.isNaN { return 0.0 }
        return min(max(value, 0.0), 1.0)
    }
}

public enum SwitchReason: String, Codable, Equatable, Hashable, Sendable {
    case manual
    case quotaThreshold
    case accountExhausted
    case accountQuarantined
    case accountDisabled
}

public enum SwitchOutcome: Codable, Equatable, Hashable, Sendable {
    case stay(reason: StayReason)
    case switchAccount(from: AccountID?, to: AccountID, reason: SwitchReason)

    public enum StayReason: String, Codable, Equatable, Hashable, Sendable {
        case policyDisabled
        case aboveThreshold
        case inCooldown
        case noEligibleCandidate
        case insufficientHysteresis
    }
}
