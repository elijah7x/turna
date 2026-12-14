import CryptoKit
import Darwin
import Dispatch
import Foundation

// MARK: - ClaudeAdapter Configuration & Constants

public struct ClaudeOAuthAuthorizationResult: Equatable, Sendable {
    public let profile: AccountProfile
    public let credentials: ClaudeOAuthCredentials

    public init(profile: AccountProfile, credentials: ClaudeOAuthCredentials) {
        self.profile = profile
        self.credentials = credentials
    }
}

public enum ClaudeAdapterConstants: Sendable {
    public static let oauthAuthorizeEndpoint = URL(string: "https://claude.ai/oauth/authorize")!
    public static let usageEndpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    public static let usageCedarEmberEndpoint = URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1")!
    public static let profileEndpoint = URL(string: "https://api.anthropic.com/api/oauth/profile")!
    public static let tokenRefreshEndpoint = URL(string: "https://platform.claude.com/v1/oauth/token")!
    public static let messagesEndpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    public static let oauthBetaHeaderValue = "oauth-2025-04-20"
    public static let anthropicVersionHeaderValue = "2023-06-01"
    public static let publicOAuthClientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    public static let defaultOAuthScopes: [String] = ["user:inference", "user:profile"]

    public static let defaultClaudeCodeVersion = "2.1.0"
    public static let defaultHaikuModel = "claude-haiku-5-5"
    public static let haikuFallbackModels: [String] = [
        "claude-haiku-4-5-20251001",
        "claude-3-5-haiku-20241022",
    ]
    public static let haikuSystemPrompt = "You are Claude Code, Anthropic's official CLI for Claude."
    public static let claudeCodeLegacyKeychainService = "Claude Code"

    public static let maxUsageRequestsPer60Minutes = 22
    public static let budgetWindowSeconds: TimeInterval = 3600.0
    public static let budgetSoftThrottleCacheMaxAgeSeconds: TimeInterval = 900.0
    public static let tokenRefreshTimeoutSeconds: TimeInterval = 30.0
    public static let profileCacheTTLSeconds: TimeInterval = 21_600.0
    public static let profileFailureBackoffSeconds: TimeInterval = 900.0
    public static let preExpiryFreshenThresholdSeconds: TimeInterval = 600.0
    public static let fetchPreRefreshThresholdSeconds: TimeInterval = 300.0
    public static let haikuProbeCooldownSeconds: TimeInterval = 300.0

    public static let activeBasePollIntervalSeconds: TimeInterval = 240.0
    public static let activeNearThresholdPollIntervalSeconds: TimeInterval = 60.0
    public static let activeTightBudgetPollIntervalSeconds: TimeInterval = 180.0
    public static let candidateBasePollIntervalSeconds: TimeInterval = 420.0
    public static let nearThresholdMinimumRemainingBudget = 6
    public static let exhaustedResetPaddingSeconds: TimeInterval = 15.0
    public static let maxExhaustedCandidatePollIntervalSeconds: TimeInterval = 600.0
    public static let maxRateLimitBackoffSeconds: TimeInterval = 1800.0
    public static let zeroRetryAfterBackoffFloorSeconds: TimeInterval = 300.0
    public static let retryAfterMarginSeconds: TimeInterval = 5.0
    public static let longRetryAfterThresholdSeconds: TimeInterval = 600.0
    public static let longRetryAfterMarginSeconds: TimeInterval = 900.0
    public static let maxRetryAfterBackoffSeconds: TimeInterval = 4500.0
    public static let post429MinimumPollFloorSeconds: TimeInterval = 360.0
    public static let post429FloorDurationSeconds: TimeInterval = 3600.0
    public static let liveAdoptionMinValiditySeconds: TimeInterval = 60.0

    /// Machine-shared top-level keys in `Claude Code-credentials` that must always be preserved.
    public static let machineSharedKeychainKeys: [String] = [
        "mcpOAuth",
        "mcpOAuthClientConfig",
        "mcpXaaIdp",
        "mcpXaaIdpConfig",
        "pluginSecrets",
        "keychainOverflow",
    ]
}

// MARK: - ClaudeAdapter

public actor ClaudeAdapter: ManagedProviderAdapter {
    public nonisolated var providerID: ProviderID { .claude }

    private struct RateLimitState: Sendable {
        var consecutiveCount: Int
        var backoffUntil: Date
    }

    private struct CachedProfileState: Sendable {
        var fetchedAt: Date
        var providerAccountID: String?
        var email: String?
        var displayName: String?
        var organizationID: String?
        var organizationName: String?
        var subscriptionTier: SubscriptionTier
        var rawTier: String?
        var plan: String?
    }

    private let httpTransport: any HTTPTransport
    private let keychain: any KeychainStoring
    private let sharedKeychainBridge: SharedKeychainBridge
    private let lockManager: CrossProcessLockManager
    private let atomicFileStore: AtomicFileStore
    private let rollbackFileStore: AtomicFileStore
    private let logger: TurnaLogger
    private let homeDirectory: URL
    private let macOSUsername: String
    private let clock: @Sendable () -> Date
    private let claudeCodeVersion: String
    private let enableHaikuFallback: Bool
    private let haikuModel: String
    private let jitterProvider: @Sendable () -> Double

    private struct InFlightRefreshEntry {
        let id: UUID
        let task: Task<AccountProfile, Error>
        let isActive: Bool
        let force: Bool
    }

    private struct LiveClaudeState: Sendable {
        var credentials: ClaudeOAuthCredentials?
        var oauthAccount: ClaudeOAuthAccountMetadata?
        var oauthAccountSnapshotJSON: String?
        var degradedFallback: Bool = false
        var keychainReadFailed: Bool = false
    }

    private struct LiveAccountMatch: Sendable {
        let matches: Bool
        let explicitlyDifferentAccount: Bool
    }

    private var usageRequestTimestamps: [AccountID: [Date]] = [:]
    private var rateLimitStates: [AccountID: RateLimitState] = [:]
    private var lastRateLimitedAt: [AccountID: Date] = [:]
    private var lastSnapshots: [AccountID: QuotaSnapshot] = [:]
    private var lastGoodQuotaSnapshots: [AccountID: QuotaSnapshot] = [:]
    private var profileCache: [AccountID: CachedProfileState] = [:]
    private var profileFailureBackoffUntil: [AccountID: Date] = [:]
    private var lastHaikuProbeAt: [AccountID: Date] = [:]
    private var resolvedHaikuModels: [AccountID: String] = [:]
    private var inFlightRefreshes: [AccountID: InFlightRefreshEntry] = [:]
    private var inFlightCredentialMutations: [AccountID: (id: UUID, task: Task<Void, Never>)] = [:]

    public init(
        httpTransport: any HTTPTransport = URLSessionHTTPTransport(),
        keychain: any KeychainStoring = SystemKeychainStore(),
        sharedKeychainBridge: SharedKeychainBridge = SharedKeychainBridge(),
        lockManager: CrossProcessLockManager = CrossProcessLockManager(),
        atomicFileStore: AtomicFileStore = AtomicFileStore(),
        logger: TurnaLogger = .shared,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        macOSUsername: String = NSUserName(),
        clock: @escaping @Sendable () -> Date = { Date() },
        claudeCodeVersion: String = ClaudeAdapterConstants.defaultClaudeCodeVersion,
        enableHaikuFallback: Bool = false,
        haikuModel: String = ClaudeAdapterConstants.defaultHaikuModel,
        jitterProvider: @escaping @Sendable () -> Double = { Double.random(in: -0.1...0.1) }
    ) {
        self.httpTransport = httpTransport
        self.keychain = keychain
        self.sharedKeychainBridge = sharedKeychainBridge
        self.lockManager = lockManager
        self.atomicFileStore = atomicFileStore
        self.rollbackFileStore = AtomicFileStore()
        self.logger = logger
        self.homeDirectory = homeDirectory.standardizedFileURL
        self.macOSUsername = macOSUsername
        self.clock = clock
        self.claudeCodeVersion = claudeCodeVersion
        self.enableHaikuFallback = enableHaikuFallback
        self.haikuModel = haikuModel
        self.jitterProvider = jitterProvider
    }

    // MARK: - Per-Account Cache Management

    /// Purges all in-memory per-account caches (budget ledger, rate-limit backoff, profile cache,
    /// Haiku cooldown, and recent quota snapshots) for `accountID`.
    public func purgeCachedState(for accountID: AccountID) {
        usageRequestTimestamps.removeValue(forKey: accountID)
        rateLimitStates.removeValue(forKey: accountID)
        lastRateLimitedAt.removeValue(forKey: accountID)
        lastSnapshots.removeValue(forKey: accountID)
        lastGoodQuotaSnapshots.removeValue(forKey: accountID)
        profileCache.removeValue(forKey: accountID)
        profileFailureBackoffUntil.removeValue(forKey: accountID)
        lastHaikuProbeAt.removeValue(forKey: accountID)
        resolvedHaikuModels.removeValue(forKey: accountID)
    }

    // MARK: - Explicit User-Initiated OAuth PKCE Loopback Login

    public func authorizeAccountInteractive(
        timeoutSeconds: TimeInterval = 300.0,
        now: Date? = nil,
        onAuthorizationURL: @Sendable (URL) async throws -> Void
    ) async throws -> ClaudeOAuthAuthorizationResult {
        let listener = try ClaudeLoopbackListener()
        defer { listener.close() }

        let state = Self.randomBase64URL(byteCount: 24)
        let codeVerifier = Self.randomBase64URL(byteCount: 48)
        let codeChallenge = Self.pkceChallengeS256(for: codeVerifier)
        let redirectURI = "http://localhost:\(listener.port)/callback"

        guard var components = URLComponents(url: ClaudeAdapterConstants.oauthAuthorizeEndpoint, resolvingAgainstBaseURL: false) else {
            throw ProviderAdapterError.invalidResponse(message: "Failed to build Claude authorization URL.")
        }
        components.queryItems = [
            URLQueryItem(name: "code", value: "true"),
            URLQueryItem(name: "client_id", value: ClaudeAdapterConstants.publicOAuthClientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: ClaudeAdapterConstants.defaultOAuthScopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
        ]
        guard let authURL = components.url else {
            throw ProviderAdapterError.invalidResponse(message: "Failed to finalize Claude authorization URL.")
        }

        try await onAuthorizationURL(authURL)

        let callbackTarget = try await listener.awaitSingleCallback(timeoutSeconds: timeoutSeconds)
        guard let callbackURL = URL(string: "http://localhost:\(listener.port)\(callbackTarget)"),
              let cbComponents = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)
        else {
            throw ProviderAdapterError.invalidResponse(message: "Malformed Claude OAuth callback URL.")
        }
        let query = Dictionary(
            (cbComponents.queryItems ?? []).compactMap { item -> (String, String)? in
                guard let value = item.value else { return nil }
                return (item.name, value)
            },
            uniquingKeysWith: { _, latest in latest }
        )
        if let err = query["error"], !err.isEmpty {
            let desc = query["error_description"] ?? err
            throw ProviderAdapterError.invalidResponse(message: "Claude authorization was declined: \(desc)")
        }
        guard query["state"] == state, let code = query["code"], !code.isEmpty else {
            throw ProviderAdapterError.invalidResponse(message: "Claude OAuth callback state mismatch or missing code.")
        }

        let tokenBody: [String: String] = [
            "grant_type": "authorization_code",
            "code": code,
            "state": state,
            "client_id": ClaudeAdapterConstants.publicOAuthClientID,
            "redirect_uri": redirectURI,
            "code_verifier": codeVerifier,
        ]
        let encodedBody = try JSONSerialization.data(withJSONObject: tokenBody, options: [.sortedKeys])
        let tokenResponse = try await httpTransport.send(
            HTTPRequest(
                url: ClaudeAdapterConstants.tokenRefreshEndpoint,
                method: .post,
                headers: [
                    "Content-Type": "application/json",
                    "Accept": "application/json",
                ],
                body: encodedBody,
                timeoutSeconds: ClaudeAdapterConstants.tokenRefreshTimeoutSeconds
            )
        )
        guard (200...299).contains(tokenResponse.statusCode) else {
            throw classifyAuthError(statusCode: tokenResponse.statusCode, body: tokenResponse.body, context: "oauth-exchange")
        }
        if Self.isCaptivePortalHTMLResponse(tokenResponse) {
            throw ProviderAdapterError.transientNetwork(
                message: "Claude OAuth token endpoint returned HTML (possible captive portal or proxy)."
            )
        }

        let completedAt = now ?? clock()
        let parsedToken = try ClaudePayloadCodec.parseTokenRefreshResponse(data: tokenResponse.body)
        let expiresAt = parsedToken.expiresIn.map { completedAt.addingTimeInterval($0) }
        let refreshTokenExpiresAt: Date?
        if let explicit = parsedToken.refreshTokenExpiresAt {
            refreshTokenExpiresAt = explicit
        } else if let relSeconds = parsedToken.refreshTokenExpiresIn, relSeconds > 0 {
            refreshTokenExpiresAt = completedAt.addingTimeInterval(relSeconds)
        } else {
            refreshTokenExpiresAt = nil
        }
        let scopes: [String]
        if let scopeRaw = parsedToken.scope?.trimmingCharacters(in: .whitespacesAndNewlines), !scopeRaw.isEmpty {
            scopes = scopeRaw.split(whereSeparator: \.isWhitespace).map(String.init)
        } else {
            scopes = ClaudeAdapterConstants.defaultOAuthScopes
        }
        let rawOAuthJSON = ClaudePayloadCodec.updatedRawOAuthObjectJSON(
            existingRawJSON: nil,
            accessToken: parsedToken.accessToken,
            refreshToken: parsedToken.refreshToken ?? "",
            expiresAt: expiresAt,
            scopes: scopes,
            subscriptionType: nil,
            rateLimitTier: nil,
            refreshTokenExpiresAt: refreshTokenExpiresAt
        )
        var credentials = ClaudeOAuthCredentials(
            accessToken: parsedToken.accessToken,
            refreshToken: parsedToken.refreshToken ?? "",
            expiresAt: expiresAt,
            scopes: scopes,
            refreshTokenExpiresAt: refreshTokenExpiresAt,
            rawOAuthObjectJSON: rawOAuthJSON
        )

        var profile = AccountProfile(
            id: AccountID("claude-\(UUID().uuidString.lowercased())"),
            provider: .claude,
            label: "Claude Account",
            health: .ready,
            importSource: .manual,
            tokenExpiresAt: expiresAt,
            lastRefreshedAt: completedAt,
            createdAt: completedAt,
            updatedAt: completedAt
        )

        if let profileResp = try? await httpTransport.send(
            HTTPRequest(
                url: ClaudeAdapterConstants.profileEndpoint,
                method: .get,
                headers: [
                    "Authorization": "Bearer \(credentials.accessToken)",
                    "anthropic-beta": ClaudeAdapterConstants.oauthBetaHeaderValue,
                    "Accept": "application/json",
                ]
            )
        ), (200...299).contains(profileResp.statusCode),
           !Self.isCaptivePortalHTMLResponse(profileResp),
           let parsedProfile = try? ClaudePayloadCodec.parseProfileResponse(data: profileResp.body)
        {
            let tier = ClaudePayloadCodec.inferSubscriptionTier(
                subscriptionType: nil,
                rateLimitTier: parsedProfile.rateLimitTier,
                organizationType: parsedProfile.organizationType,
                hasClaudeMax: parsedProfile.hasClaudeMax,
                hasClaudePro: parsedProfile.hasClaudePro,
                planDisplayName: parsedProfile.planDisplayName,
                subscriptionStatus: parsedProfile.subscriptionStatus
            )
            profile.providerAccountID = parsedProfile.accountUUID
            profile.email = parsedProfile.email
            profile.label = parsedProfile.displayName ?? parsedProfile.fullName ?? parsedProfile.email ?? profile.label
            profile.organizationID = parsedProfile.organizationUUID
            profile.organizationName = parsedProfile.organizationName
            let subStatusLower = parsedProfile.subscriptionStatus?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isExplicitlyCanceled = subStatusLower == "canceled" || subStatusLower == "cancelled"
            let hasAuthoritativeProfileTier = parsedProfile.organizationType != nil
                || parsedProfile.hasClaudeMax != nil
                || parsedProfile.hasClaudePro != nil
                || parsedProfile.planDisplayName != nil
                || isExplicitlyCanceled
            profile.subscriptionTier = tier
            profile.rawTier = parsedProfile.rateLimitTier ?? parsedProfile.organizationType
            profile.plan = (tier == .free && hasAuthoritativeProfileTier)
                ? "claude_free"
                : parsedProfile.organizationType
            profile.profileFetchedAt = completedAt

            let inferredSubscriptionType = ClaudePayloadCodec.subscriptionTypeString(
                fromOrganizationType: parsedProfile.organizationType,
                tier: tier
            )
            credentials.subscriptionType = inferredSubscriptionType
            credentials.rateLimitTier = parsedProfile.rateLimitTier
            credentials.rawOAuthObjectJSON = ClaudePayloadCodec.updatedRawOAuthObjectJSON(
                existingRawJSON: credentials.rawOAuthObjectJSON,
                accessToken: credentials.accessToken,
                refreshToken: credentials.refreshToken,
                expiresAt: credentials.expiresAt,
                scopes: credentials.scopes,
                subscriptionType: credentials.subscriptionType,
                rateLimitTier: credentials.rateLimitTier,
                refreshTokenExpiresAt: credentials.refreshTokenExpiresAt
            )
            var oauthAccountDict: [String: Any] = [:]
            if let uuid = parsedProfile.accountUUID { oauthAccountDict["accountUuid"] = uuid }
            if let email = parsedProfile.email { oauthAccountDict["emailAddress"] = email }
            if let orgUUID = parsedProfile.organizationUUID { oauthAccountDict["organizationUuid"] = orgUUID }
            if let orgName = parsedProfile.organizationName { oauthAccountDict["organizationName"] = orgName }
            if let displayName = parsedProfile.displayName ?? parsedProfile.fullName {
                oauthAccountDict["displayName"] = displayName
            }
            if let billingType = parsedProfile.billingType {
                oauthAccountDict["billingType"] = billingType
            }
            if !oauthAccountDict.isEmpty {
                credentials.oauthAccountSnapshotJSON = ClaudePayloadCodec.serializeJSONObject(oauthAccountDict)
            }
        }

        try await keychain.writeCredentials(.claude(credentials), slotID: profile.credentialSlotID)
        return ClaudeOAuthAuthorizationResult(profile: profile, credentials: credentials)
    }

    private nonisolated static func randomBase64URL(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: max(16, byteCount))
        var rng = SystemRandomNumberGenerator()
        for idx in bytes.indices {
            bytes[idx] = UInt8.random(in: 0...255, using: &rng)
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private nonisolated static func pkceChallengeS256(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - Quota Polling (`GET /api/oauth/usage` + Optional Haiku Fallback)

    public func fetchQuota(for account: AccountProfile) async throws -> QuotaSnapshot {
        try validateProvider(account)
        let now = clock()
        var credentials = try await requireClaudeCredentials(for: account)

        // Inference-only setup-tokens lack `user:profile` / `/api/oauth/usage` access and have no refresh token.
        if Self.isInferenceOnlySetupToken(credentials) {
            guard enableHaikuFallback else {
                throw ProviderAdapterError.unsupportedOperation(
                    "Inference-only Claude setup-token cannot call /api/oauth/usage; enable Haiku header probe to query quota."
                )
            }
            if let lastProbe = lastHaikuProbeAt[account.id] {
                let elapsed = now.timeIntervalSince(lastProbe)
                if elapsed < ClaudeAdapterConstants.haikuProbeCooldownSeconds {
                    let remaining = ClaudeAdapterConstants.haikuProbeCooldownSeconds - elapsed
                    throw ProviderAdapterError.rateLimited(
                        retryAfterSeconds: remaining,
                        message: "Haiku header probe cooldown active (\(Int(remaining.rounded(.up)))s remaining)."
                    )
                }
            }
            return try await executeHaikuHeaderProbe(for: account, credentials: credentials, now: now)
        }

        // Respect active HTTP 429 / Retry-After backoff window without issuing concurrent retries.
        if let rlState = rateLimitStates[account.id], rlState.backoffUntil > now {
            let remaining = rlState.backoffUntil.timeIntervalSince(now)
            if enableHaikuFallback {
                if let refreshed = try? await preRefreshIfNeededForFetch(
                    account: account,
                    credentials: credentials,
                    now: now
                ) {
                    credentials = refreshed
                }
                if let fallback = try await attemptHaikuFallbackIfAllowed(
                    for: account,
                    credentials: credentials,
                    now: now
                ) {
                    return fallback
                }
            }
            throw ProviderAdapterError.rateLimited(
                retryAfterSeconds: remaining,
                message: "Claude usage API in 429 backoff window."
            )
        }

        // Enforce per-account 60-minute sliding budget ledger (cap <= 22 req/60m).
        pruneUsageTimestamps(for: account.id, now: now)
        let timestamps = usageRequestTimestamps[account.id] ?? []
        if timestamps.count >= ClaudeAdapterConstants.maxUsageRequestsPer60Minutes {
            // Soft throttle: when local budget is full (without an active server 429) and we hold
            // a real snapshot <= 15m old, return it as `.cachedFallback` preserving its real `fetchedAt`
            // instead of flashing a false rate-limit warning or spending a Haiku probe.
            if let cached = lastGoodQuotaSnapshots[account.id],
               cached.staleness(at: now) <= ClaudeAdapterConstants.budgetSoftThrottleCacheMaxAgeSeconds
            {
                return QuotaSnapshot(
                    accountID: cached.accountID,
                    provider: cached.provider,
                    fetchedAt: cached.fetchedAt,
                    primaryWindow: cached.primaryWindow,
                    secondaryWindow: cached.secondaryWindow,
                    modelBuckets: cached.modelBuckets,
                    poolQuotas: cached.poolQuotas,
                    tier: cached.tier,
                    rawTier: cached.rawTier,
                    resetCredits: cached.resetCredits,
                    extraUsage: cached.extraUsage,
                    source: .cachedFallback,
                    partialError: cached.partialError
                )
            }
            let oldest = timestamps.first ?? now
            let retryAfter = max(
                1.0,
                oldest.addingTimeInterval(ClaudeAdapterConstants.budgetWindowSeconds).timeIntervalSince(now)
            )
            if enableHaikuFallback {
                if let refreshed = try? await preRefreshIfNeededForFetch(
                    account: account,
                    credentials: credentials,
                    now: now
                ) {
                    credentials = refreshed
                }
                if let fallback = try await attemptHaikuFallbackIfAllowed(
                    for: account,
                    credentials: credentials,
                    now: now
                ) {
                    return fallback
                }
            }
            throw ProviderAdapterError.rateLimited(
                retryAfterSeconds: retryAfter,
                message: "Claude usage 60-minute sliding budget reached (\(ClaudeAdapterConstants.maxUsageRequestsPer60Minutes) req/60m)."
            )
        }

        // Only pre-refresh if access token is already expired (`expiresAt <= now`);
        // otherwise try `/api/oauth/usage` first and refresh only on HTTP 401 so grants are never spent needlessly.
        credentials = try await preRefreshIfNeededForFetch(
            account: account,
            credentials: credentials,
            now: now
        )

        var didRetryAfter401 = false
        var useCedarEmberQuery = true
        while true {
            let requestTime = clock()
            usageRequestTimestamps[account.id, default: []].append(requestTime)

            let requestURL = useCedarEmberQuery
                ? ClaudeAdapterConstants.usageCedarEmberEndpoint
                : ClaudeAdapterConstants.usageEndpoint

            let request = HTTPRequest(
                url: requestURL,
                method: .get,
                headers: [
                    "Authorization": "Bearer \(credentials.accessToken)",
                    "anthropic-beta": ClaudeAdapterConstants.oauthBetaHeaderValue,
                    "Accept": "application/json",
                    "User-Agent": "claude-code/\(claudeCodeVersion)",
                ]
            )

            let response: HTTPResponse
            do {
                response = try await httpTransport.send(request)
            } catch let error as ProviderAdapterError {
                if enableHaikuFallback,
                   case .transientNetwork = error,
                   let fallback = try await attemptHaikuFallbackIfAllowed(
                       for: account,
                       credentials: credentials,
                       now: requestTime
                   )
                {
                    return fallback
                }
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if enableHaikuFallback, let fallback = try await attemptHaikuFallbackIfAllowed(
                    for: account,
                    credentials: credentials,
                    now: requestTime
                ) {
                    return fallback
                }
                throw ProviderAdapterError.transientNetwork(message: error.localizedDescription)
            }

            let observedAt = clock()

            switch response.statusCode {
            case 200...299:
                if Self.isCaptivePortalHTMLResponse(response) {
                    throw ProviderAdapterError.transientNetwork(
                        message: "Claude usage API returned HTML (possible captive portal or proxy)."
                    )
                }
                rateLimitStates.removeValue(forKey: account.id)
                let snapshot = try ClaudePayloadCodec.parseUsageSnapshot(
                    data: response.body,
                    account: account,
                    credentials: credentials,
                    observedAt: observedAt
                )
                lastSnapshots[account.id] = snapshot
                lastGoodQuotaSnapshots[account.id] = snapshot
                return snapshot

            case 429:
                let delay = recordRateLimit(for: account.id, response: response, now: observedAt)
                if enableHaikuFallback, let fallback = try await attemptHaikuFallbackIfAllowed(
                    for: account,
                    credentials: credentials,
                    now: observedAt
                ) {
                    return fallback
                }
                throw ProviderAdapterError.rateLimited(
                    retryAfterSeconds: delay,
                    message: "Claude usage API returned HTTP 429."
                )

            case 401:
                if !didRetryAfter401 && !credentials.refreshToken.isEmpty {
                    didRetryAfter401 = true
                    _ = try await refreshCredentialsIfNeeded(
                        for: account,
                        isActive: account.health == .active,
                        force: true,
                        now: observedAt
                    )
                    credentials = try await requireClaudeCredentials(for: account)
                    continue
                }
                throw classifyAuthError(
                    statusCode: response.statusCode,
                    body: response.body,
                    context: "usage",
                    allowBare401Quarantine: credentials.refreshToken.isEmpty
                )

            case 400, 403:
                let classified = classifyAuthError(
                    statusCode: response.statusCode,
                    body: response.body,
                    context: "usage",
                    allowBare401Quarantine: false
                )
                if useCedarEmberQuery,
                   shouldFallbackFromCedarEmber(
                       statusCode: response.statusCode,
                       body: response.body,
                       classifiedError: classified
                   )
                {
                    useCedarEmberQuery = false
                    continue
                }
                throw classified

            case 500...599:
                let retryAfterDelay = recordServerRetryAfterIfPresent(
                    for: account.id,
                    response: response,
                    now: observedAt
                )
                if enableHaikuFallback, let fallback = try await attemptHaikuFallbackIfAllowed(
                    for: account,
                    credentials: credentials,
                    now: observedAt
                ) {
                    return fallback
                }
                if let retryAfterDelay {
                    throw ProviderAdapterError.rateLimited(
                        retryAfterSeconds: retryAfterDelay,
                        message: "Claude usage API returned HTTP \(response.statusCode) with Retry-After."
                    )
                }
                throw ProviderAdapterError.transientNetwork(
                    message: "Claude usage API returned HTTP \(response.statusCode)."
                )

            default:
                throw ProviderAdapterError.invalidResponse(
                    message: "Unexpected HTTP \(response.statusCode) from Claude usage API."
                )
            }
        }
    }

    // MARK: - Optional 1-Token Haiku Header Probe

    /// Explicitly runs the optional 1-token Haiku header probe when `enableHaikuFallback == true`
    /// and the per-account 300-second cooldown has elapsed.
    public func probeQuotaViaHaikuHeaders(
        for account: AccountProfile,
        now: Date? = nil
    ) async throws -> QuotaSnapshot {
        try validateProvider(account)
        guard enableHaikuFallback else {
            throw ProviderAdapterError.unsupportedOperation(
                "Haiku header probe is disabled unless enableHaikuFallback is true."
            )
        }

        let currentTime = now ?? clock()
        if let lastProbe = lastHaikuProbeAt[account.id] {
            let elapsed = currentTime.timeIntervalSince(lastProbe)
            if elapsed < ClaudeAdapterConstants.haikuProbeCooldownSeconds {
                let remaining = ClaudeAdapterConstants.haikuProbeCooldownSeconds - elapsed
                throw ProviderAdapterError.rateLimited(
                    retryAfterSeconds: remaining,
                    message: "Haiku header probe cooldown active (\(Int(remaining.rounded(.up)))s remaining)."
                )
            }
        }

        var credentials = try await requireClaudeCredentials(for: account)
        if !Self.isInferenceOnlySetupToken(credentials) {
            credentials = try await preRefreshIfNeededForFetch(
                account: account,
                credentials: credentials,
                now: currentTime
            )
        }
        return try await executeHaikuHeaderProbe(for: account, credentials: credentials, now: currentTime)
    }

    private func attemptHaikuFallbackIfAllowed(
        for account: AccountProfile,
        credentials: ClaudeOAuthCredentials,
        now: Date
    ) async throws -> QuotaSnapshot? {
        guard enableHaikuFallback else {
            return nil
        }
        if let lastProbe = lastHaikuProbeAt[account.id],
           now.timeIntervalSince(lastProbe) < ClaudeAdapterConstants.haikuProbeCooldownSeconds
        {
            return nil
        }
        do {
            return try await executeHaikuHeaderProbe(for: account, credentials: credentials, now: now)
        } catch let error as ProviderAdapterError {
            if case .quarantinable = error {
                throw error
            }
            return nil
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    private func executeHaikuHeaderProbe(
        for account: AccountProfile,
        credentials: ClaudeOAuthCredentials,
        now: Date
    ) async throws -> QuotaSnapshot {
        var candidateModels: [String] = []
        if let accountPreferred = resolvedHaikuModels[account.id], !accountPreferred.isEmpty {
            candidateModels.append(accountPreferred)
        }
        if !candidateModels.contains(haikuModel) {
            candidateModels.append(haikuModel)
        }
        for fallbackModel in ClaudeAdapterConstants.haikuFallbackModels where !candidateModels.contains(fallbackModel) {
            candidateModels.append(fallbackModel)
        }

        var modelIndex = 0
        var activeCredentials = credentials
        var didRetryAfter401 = false

        while true {
            let activeModel = candidateModels[modelIndex]
            let payload: [String: Any] = [
                "model": activeModel,
                "max_tokens": 1,
                "system": ClaudeAdapterConstants.haikuSystemPrompt,
                "messages": [
                    [
                        "role": "user",
                        "content": ".",
                    ],
                ],
            ]
            let bodyData = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])

            let request = HTTPRequest(
                url: ClaudeAdapterConstants.messagesEndpoint,
                method: .post,
                headers: [
                    "Authorization": "Bearer \(activeCredentials.accessToken)",
                    "anthropic-version": ClaudeAdapterConstants.anthropicVersionHeaderValue,
                    "anthropic-beta": ClaudeAdapterConstants.oauthBetaHeaderValue,
                    "Content-Type": "application/json",
                    "Accept": "application/json",
                    "User-Agent": "claude-code/\(claudeCodeVersion)",
                ],
                body: bodyData
            )

            lastHaikuProbeAt[account.id] = now

            let response: HTTPResponse
            do {
                response = try await httpTransport.send(request)
            } catch let error as ProviderAdapterError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ProviderAdapterError.transientNetwork(message: error.localizedDescription)
            }
            let observedAt = clock()

            if response.statusCode == 401 {
                if !didRetryAfter401 && !activeCredentials.refreshToken.isEmpty {
                    didRetryAfter401 = true
                    _ = try await refreshCredentialsIfNeeded(
                        for: account,
                        isActive: account.health == .active,
                        force: true,
                        now: observedAt
                    )
                    activeCredentials = try await requireClaudeCredentials(for: account)
                    continue
                }
                throw classifyAuthError(
                    statusCode: response.statusCode,
                    body: response.body,
                    context: "haiku-probe",
                    allowBare401Quarantine: activeCredentials.refreshToken.isEmpty
                        && !Self.isInferenceOnlySetupToken(activeCredentials)
                )
            }

            if Self.isHaikuModelNotFound(statusCode: response.statusCode, body: response.body),
               modelIndex + 1 < candidateModels.count
            {
                let nextModel = candidateModels[modelIndex + 1]
                logger.info(
                    category: "claude.haiku",
                    "Haiku probe model '\(activeModel)' rejected (HTTP \(response.statusCode)); retrying with '\(nextModel)'."
                )
                modelIndex += 1
                continue
            }

            if response.statusCode == 400 || response.statusCode == 403 {
                throw classifyAuthError(
                    statusCode: response.statusCode,
                    body: response.body,
                    context: "haiku-probe",
                    allowBare401Quarantine: false
                )
            }

            if (200...299).contains(response.statusCode), Self.isCaptivePortalHTMLResponse(response) {
                throw ProviderAdapterError.transientNetwork(
                    message: "Claude Haiku probe endpoint returned HTML (possible captive portal or proxy)."
                )
            }

            // Anthropic includes `anthropic-ratelimit-unified-*` headers on 200 and often 429 responses.
            if let snapshot = ClaudePayloadCodec.parseHaikuHeaderSnapshot(
                response: response,
                account: account,
                credentials: activeCredentials,
                observedAt: observedAt
            ) {
                if activeModel == haikuModel {
                    resolvedHaikuModels.removeValue(forKey: account.id)
                } else {
                    resolvedHaikuModels[account.id] = activeModel
                }
                lastSnapshots[account.id] = snapshot
                lastGoodQuotaSnapshots[account.id] = snapshot
                return snapshot
            }

            if response.statusCode == 429 {
                let delay = ClaudePayloadCodec.computeRetryAfterDelay(
                    header: response.headerValue(for: "Retry-After"),
                    now: observedAt,
                    enforce429Floors: true
                )
                throw ProviderAdapterError.rateLimited(
                    retryAfterSeconds: delay,
                    message: "Haiku header probe returned HTTP 429 without unified ratelimit headers."
                )
            }

            if (500...599).contains(response.statusCode) {
                if let delay = ClaudePayloadCodec.computeRetryAfterDelay(
                    header: response.headerValue(for: "Retry-After"),
                    now: observedAt,
                    enforce429Floors: false
                ) {
                    throw ProviderAdapterError.rateLimited(
                        retryAfterSeconds: delay,
                        message: "Haiku header probe returned HTTP \(response.statusCode) with Retry-After."
                    )
                }
                throw ProviderAdapterError.transientNetwork(
                    message: "Haiku header probe returned HTTP \(response.statusCode)."
                )
            }

            throw ProviderAdapterError.invalidResponse(
                message: "Haiku header probe response (HTTP \(response.statusCode)) did not contain unified ratelimit headers."
            )
        }
    }

    // MARK: - Budget Ledger & Poll Interval Recommendation

    public func usageBudgetRemaining(for accountID: AccountID, now: Date? = nil) -> Int {
        let currentTime = now ?? clock()
        pruneUsageTimestamps(for: accountID, now: currentTime)
        let used = usageRequestTimestamps[accountID]?.count ?? 0
        return max(0, ClaudeAdapterConstants.maxUsageRequestsPer60Minutes - used)
    }

    public func recommendedPollInterval(
        for account: AccountProfile,
        isActive: Bool,
        triggerRemainingFraction: Double = 0.10,
        now: Date? = nil
    ) -> TimeInterval {
        recommendedPollInterval(
            for: account.id,
            isActive: isActive,
            triggerRemainingFraction: triggerRemainingFraction,
            now: now
        )
    }

    public func recommendedPollInterval(
        for accountID: AccountID,
        isActive: Bool,
        triggerRemainingFraction: Double = 0.10,
        now: Date? = nil
    ) -> TimeInterval {
        let currentTime = now ?? clock()

        // 1. Active 429 backoff takes strict precedence.
        if let rlState = rateLimitStates[accountID], rlState.backoffUntil > currentTime {
            return rlState.backoffUntil.timeIntervalSince(currentTime)
        }

        // 2. Respect 60-minute sliding budget cap (<= 22 req/60m).
        pruneUsageTimestamps(for: accountID, now: currentTime)
        let timestamps = usageRequestTimestamps[accountID] ?? []
        let remainingBudget = max(0, ClaudeAdapterConstants.maxUsageRequestsPer60Minutes - timestamps.count)
        if remainingBudget == 0, let oldest = timestamps.first {
            return max(
                1.0,
                oldest.addingTimeInterval(ClaudeAdapterConstants.budgetWindowSeconds).timeIntervalSince(currentTime)
            )
        }

        let snapshot = lastSnapshots[accountID]
        let rawInterval: TimeInterval

        if isActive {
            // Near-threshold check: usedPercent >= triggerUsed - 15% <=> remainingFraction <= triggerRemaining + 0.15
            if let snapshot {
                let clampedTrigger = min(max(triggerRemainingFraction, 0.0), 1.0)
                let nearThresholdRemaining = min(1.0, clampedTrigger + 0.15)
                if snapshot.effectiveRemainingFraction <= nearThresholdRemaining + 1e-9 {
                    if remainingBudget >= ClaudeAdapterConstants.nearThresholdMinimumRemainingBudget {
                        rawInterval = ClaudeAdapterConstants.activeNearThresholdPollIntervalSeconds
                    } else {
                        rawInterval = ClaudeAdapterConstants.activeTightBudgetPollIntervalSeconds
                    }
                } else {
                    let jitter = min(max(jitterProvider(), -0.10), 0.10)
                    rawInterval = ClaudeAdapterConstants.activeBasePollIntervalSeconds * (1.0 + jitter)
                }
            } else {
                let jitter = min(max(jitterProvider(), -0.10), 0.10)
                rawInterval = ClaudeAdapterConstants.activeBasePollIntervalSeconds * (1.0 + jitter)
            }
        } else {
            // Candidate account: if known exhausted with future reset, skip intermediate polls until resetsAt + 15s (capped at 600s).
            if let snapshot,
               snapshot.effectiveRemainingFraction <= 0.005,
               let resetDate = earliestRelevantResetDate(from: snapshot),
               resetDate > currentTime
            {
                let untilReset = resetDate.timeIntervalSince(currentTime) + ClaudeAdapterConstants.exhaustedResetPaddingSeconds
                rawInterval = min(untilReset, ClaudeAdapterConstants.maxExhaustedCandidatePollIntervalSeconds)
            } else {
                rawInterval = ClaudeAdapterConstants.candidateBasePollIntervalSeconds
            }
        }

        // Enforce 1-hour post-429 minimum poll floor (360s).
        if let last429 = lastRateLimitedAt[accountID] {
            if currentTime.timeIntervalSince(last429) < ClaudeAdapterConstants.post429FloorDurationSeconds {
                return max(rawInterval, ClaudeAdapterConstants.post429MinimumPollFloorSeconds)
            } else {
                lastRateLimitedAt.removeValue(forKey: accountID)
            }
        }

        return rawInterval
    }

    // MARK: - Profile Fetch (`GET /api/oauth/profile`, 6-Hour Cache + 15-Minute Failure Backoff)

    public func fetchProfileIfNeeded(
        for account: AccountProfile,
        force: Bool = false,
        now: Date? = nil
    ) async throws -> AccountProfile {
        try validateProvider(account)
        let currentTime = now ?? clock()

        if !force {
            let inferredPlanTier = ClaudePayloadCodec.inferSubscriptionTier(
                subscriptionType: nil,
                rateLimitTier: account.rawTier,
                organizationType: account.plan,
                hasClaudeMax: nil,
                hasClaudePro: nil
            )
            let appearsPoisoned = (account.subscriptionTier == .free || account.subscriptionTier == .unknown)
                && inferredPlanTier != .unknown
                && inferredPlanTier != .free

            if !appearsPoisoned {
                if let cached = profileCache[account.id],
                   currentTime.timeIntervalSince(cached.fetchedAt) < ClaudeAdapterConstants.profileCacheTTLSeconds
                {
                    return applyCachedProfile(cached, to: account)
                }
                if let fetchedAt = account.profileFetchedAt,
                   currentTime.timeIntervalSince(fetchedAt) < ClaudeAdapterConstants.profileCacheTTLSeconds
                {
                    return account
                }
            }
            if let backoffUntil = profileFailureBackoffUntil[account.id] {
                if backoffUntil > currentTime {
                    return account
                } else {
                    profileFailureBackoffUntil.removeValue(forKey: account.id)
                }
            }
        }

        let credentials = try await requireClaudeCredentials(for: account)
        if Self.isInferenceOnlySetupToken(credentials) {
            throw ProviderAdapterError.unsupportedOperation(
                "Inference-only Claude setup-token cannot query /api/oauth/profile."
            )
        }

        // Never spend a single-use OAuth refresh token solely to fetch `/api/oauth/profile`.
        let request = HTTPRequest(
            url: ClaudeAdapterConstants.profileEndpoint,
            method: .get,
            headers: [
                "Authorization": "Bearer \(credentials.accessToken)",
                "anthropic-beta": ClaudeAdapterConstants.oauthBetaHeaderValue,
                "Accept": "application/json",
                "User-Agent": "claude-code/\(claudeCodeVersion)",
            ]
        )

        let response: HTTPResponse
        do {
            response = try await httpTransport.send(request)
        } catch let error as ProviderAdapterError {
            recordProfileFailureBackoff(for: account.id, now: now ?? clock())
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            recordProfileFailureBackoff(for: account.id, now: now ?? clock())
            throw ProviderAdapterError.transientNetwork(message: error.localizedDescription)
        }
        let observedAt = now ?? clock()

        switch response.statusCode {
        case 200...299:
            if Self.isCaptivePortalHTMLResponse(response) {
                recordProfileFailureBackoff(for: account.id, now: observedAt)
                throw ProviderAdapterError.transientNetwork(
                    message: "Claude profile API returned HTML (possible captive portal or proxy)."
                )
            }
            let parsed: ClaudeProfilePayload
            do {
                parsed = try ClaudePayloadCodec.parseProfileResponse(data: response.body)
            } catch {
                recordProfileFailureBackoff(for: account.id, now: observedAt)
                throw error
            }

            // Verify `account.uuid` and `organization.uuid` (when both present) match before mutating.
            if let expectedUUID = ClaudePayloadCodec.nonEmptyString(account.providerAccountID),
               let fetchedUUID = ClaudePayloadCodec.nonEmptyString(parsed.accountUUID),
               expectedUUID.caseInsensitiveCompare(fetchedUUID) != .orderedSame
            {
                recordProfileFailureBackoff(for: account.id, now: observedAt)
                throw ProviderAdapterError.invalidResponse(
                    message: "Claude profile account.uuid mismatch; refusing to mutate account metadata."
                )
            }
            if let expectedOrgID = ClaudePayloadCodec.nonEmptyString(account.organizationID),
               let fetchedOrgID = ClaudePayloadCodec.nonEmptyString(parsed.organizationUUID),
               expectedOrgID.caseInsensitiveCompare(fetchedOrgID) != .orderedSame
            {
                recordProfileFailureBackoff(for: account.id, now: observedAt)
                throw ProviderAdapterError.invalidResponse(
                    message: "Claude profile organization.uuid mismatch; refusing to mutate account metadata."
                )
            }

            profileFailureBackoffUntil.removeValue(forKey: account.id)
            return await serializeFetchedProfileCommit(
                for: account,
                parsed: parsed,
                fallbackCredentials: credentials,
                observedAt: observedAt
            )

        case 401:
            recordProfileFailureBackoff(for: account.id, now: observedAt)
            throw classifyAuthError(
                statusCode: response.statusCode,
                body: response.body,
                context: "profile",
                allowBare401Quarantine: false
            )

        case 400, 403:
            recordProfileFailureBackoff(for: account.id, now: observedAt)
            throw classifyAuthError(
                statusCode: response.statusCode,
                body: response.body,
                context: "profile",
                allowBare401Quarantine: false
            )

        case 429:
            let retryAfter = ClaudePayloadCodec.computeRetryAfterDelay(
                header: response.headerValue(for: "Retry-After"),
                now: observedAt,
                enforce429Floors: true
            )
            recordProfileFailureBackoff(
                for: account.id,
                now: observedAt,
                minimumSeconds: max(ClaudeAdapterConstants.profileFailureBackoffSeconds, retryAfter ?? 0.0)
            )
            throw ProviderAdapterError.rateLimited(
                retryAfterSeconds: retryAfter,
                message: "Claude profile API returned HTTP 429."
            )

        case 500...599:
            if let retryAfter = ClaudePayloadCodec.computeRetryAfterDelay(
                header: response.headerValue(for: "Retry-After"),
                now: observedAt,
                enforce429Floors: false
            ) {
                recordProfileFailureBackoff(
                    for: account.id,
                    now: observedAt,
                    minimumSeconds: max(ClaudeAdapterConstants.profileFailureBackoffSeconds, retryAfter)
                )
                throw ProviderAdapterError.rateLimited(
                    retryAfterSeconds: retryAfter,
                    message: "Claude profile API returned HTTP \(response.statusCode) with Retry-After."
                )
            }
            recordProfileFailureBackoff(for: account.id, now: observedAt)
            throw ProviderAdapterError.transientNetwork(
                message: "Claude profile API returned HTTP \(response.statusCode)."
            )

        default:
            recordProfileFailureBackoff(for: account.id, now: observedAt)
            throw ProviderAdapterError.invalidResponse(
                message: "Unexpected HTTP \(response.statusCode) from Claude profile API."
            )
        }
    }

    private func serializeFetchedProfileCommit(
        for account: AccountProfile,
        parsed: ClaudeProfilePayload,
        fallbackCredentials: ClaudeOAuthCredentials,
        observedAt: Date
    ) async -> AccountProfile {
        while true {
            if let pendingMutation = inFlightCredentialMutations[account.id] {
                await pendingMutation.task.value
                if inFlightCredentialMutations[account.id]?.id == pendingMutation.id {
                    inFlightCredentialMutations.removeValue(forKey: account.id)
                }
                continue
            }
            if let existingRefresh = inFlightRefreshes[account.id] {
                _ = try? await existingRefresh.task.value
                if inFlightRefreshes[account.id]?.id == existingRefresh.id {
                    inFlightRefreshes.removeValue(forKey: account.id)
                }
                continue
            }
            break
        }

        let mutationID = UUID()
        let workTask = Task<AccountProfile, Never> { [self] in
            await self.commitFetchedProfileState(
                for: account,
                parsed: parsed,
                fallbackCredentials: fallbackCredentials,
                observedAt: observedAt
            )
        }
        let barrierTask = Task<Void, Never> {
            _ = await workTask.value
        }
        inFlightCredentialMutations[account.id] = (id: mutationID, task: barrierTask)
        defer {
            if inFlightCredentialMutations[account.id]?.id == mutationID {
                inFlightCredentialMutations.removeValue(forKey: account.id)
            }
        }
        return await workTask.value
    }

    private func commitFetchedProfileState(
        for account: AccountProfile,
        parsed: ClaudeProfilePayload,
        fallbackCredentials: ClaudeOAuthCredentials,
        observedAt: Date
    ) async -> AccountProfile {
        let latestCredentials = (try? await requireClaudeCredentials(for: account)) ?? fallbackCredentials
        let existingCache = profileCache[account.id]
        let subStatusLower = parsed.subscriptionStatus?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isExplicitlyCanceled = subStatusLower == "canceled" || subStatusLower == "cancelled"
        let hasAuthoritativeTierMetadata = parsed.organizationType != nil
            || parsed.hasClaudeMax != nil
            || parsed.hasClaudePro != nil
            || parsed.planDisplayName != nil
            || isExplicitlyCanceled

        let inferredTier = ClaudePayloadCodec.inferSubscriptionTier(
            subscriptionType: parsed.organizationType == nil ? latestCredentials.subscriptionType : nil,
            rateLimitTier: parsed.rateLimitTier ?? (
                (parsed.organizationType == nil || parsed.organizationType?.lowercased().contains("max") == true)
                    ? latestCredentials.rateLimitTier
                    : nil
            ),
            organizationType: parsed.organizationType ?? (isExplicitlyCanceled ? nil : (existingCache?.plan ?? account.plan)),
            hasClaudeMax: parsed.hasClaudeMax,
            hasClaudePro: parsed.hasClaudePro,
            planDisplayName: parsed.planDisplayName,
            subscriptionStatus: parsed.subscriptionStatus
        )
        let existingPaidTier: SubscriptionTier? = {
            if let cachedTier = existingCache?.subscriptionTier,
               cachedTier != .unknown && cachedTier != .free
            {
                return cachedTier
            }
            if account.subscriptionTier != .unknown && account.subscriptionTier != .free {
                return account.subscriptionTier
            }
            let planTier = ClaudePayloadCodec.inferSubscriptionTier(
                subscriptionType: nil,
                rateLimitTier: account.rawTier,
                organizationType: account.plan,
                hasClaudeMax: nil,
                hasClaudePro: nil
            )
            if planTier != .unknown && planTier != .free {
                return planTier
            }
            return nil
        }()
        let tier: SubscriptionTier
        if !hasAuthoritativeTierMetadata,
           (inferredTier == .free || inferredTier == .unknown),
           let existingPaidTier
        {
            tier = existingPaidTier
        } else if inferredTier != .unknown {
            tier = inferredTier
        } else if let cachedTier = existingCache?.subscriptionTier, cachedTier != .unknown {
            tier = cachedTier
        } else {
            tier = account.subscriptionTier
        }

        let inferredSubType = ClaudePayloadCodec.subscriptionTypeString(
            fromOrganizationType: parsed.organizationType,
            tier: tier
        )
        let shouldUpdateSubType: Bool = {
            guard let inferredSubType, inferredSubType != latestCredentials.subscriptionType else {
                return false
            }
            return hasAuthoritativeTierMetadata || inferredSubType.lowercased() != "free"
        }()
        let nextRateLimitTier = parsed.rateLimitTier ?? latestCredentials.rateLimitTier
        if shouldUpdateSubType || nextRateLimitTier != latestCredentials.rateLimitTier {
            let nextSubscriptionType = shouldUpdateSubType
                ? (inferredSubType ?? latestCredentials.subscriptionType)
                : latestCredentials.subscriptionType
            var healedCreds = latestCredentials
            healedCreds.subscriptionType = nextSubscriptionType
            healedCreds.rateLimitTier = nextRateLimitTier
            healedCreds.rawOAuthObjectJSON = ClaudePayloadCodec.updatedRawOAuthObjectJSON(
                existingRawJSON: latestCredentials.rawOAuthObjectJSON,
                accessToken: latestCredentials.accessToken,
                refreshToken: latestCredentials.refreshToken,
                expiresAt: latestCredentials.expiresAt,
                scopes: latestCredentials.scopes,
                subscriptionType: nextSubscriptionType,
                rateLimitTier: nextRateLimitTier,
                refreshTokenExpiresAt: latestCredentials.refreshTokenExpiresAt
            )
            try? await keychain.writeCredentials(.claude(healedCreds), slotID: account.credentialSlotID)
        }

        let resolvedPlan: String?
        if tier == .free && hasAuthoritativeTierMetadata {
            resolvedPlan = "claude_free"
        } else {
            resolvedPlan = parsed.organizationType ?? existingCache?.plan
        }
        let cached = CachedProfileState(
            fetchedAt: observedAt,
            providerAccountID: parsed.accountUUID,
            email: parsed.email,
            displayName: parsed.displayName ?? parsed.fullName,
            organizationID: parsed.organizationUUID,
            organizationName: parsed.organizationName,
            subscriptionTier: tier,
            rawTier: parsed.rateLimitTier ?? parsed.organizationType ?? existingCache?.rawTier,
            plan: resolvedPlan
        )
        profileCache[account.id] = cached
        var updated = applyCachedProfile(cached, to: account)
        updated.profileFetchedAt = observedAt
        updated.updatedAt = observedAt
        return updated
    }

    // MARK: - OAuth Token Refresh (`POST https://platform.claude.com/v1/oauth/token`)

    public func refreshCredentialsIfNeeded(
        for account: AccountProfile,
        isActive: Bool,
        force: Bool,
        now: Date
    ) async throws -> AccountProfile {
        try validateProvider(account)

        while true {
            if let pendingMutation = inFlightCredentialMutations[account.id] {
                await pendingMutation.task.value
                if inFlightCredentialMutations[account.id]?.id == pendingMutation.id {
                    inFlightCredentialMutations.removeValue(forKey: account.id)
                }
                continue
            }
            if let existing = inFlightRefreshes[account.id] {
                let canCoalesce = (!force || existing.force) && (!isActive || existing.isActive)
                if canCoalesce {
                    return try await existing.task.value
                }
                // Wait for the weaker in-flight refresh to finish before starting a stronger
                // `force: true` or `isActive: true` refresh so single-use refresh tokens are never double-spent.
                _ = try? await existing.task.value
                if inFlightRefreshes[account.id]?.id == existing.id {
                    inFlightRefreshes.removeValue(forKey: account.id)
                }
                continue
            }
            break
        }

        let entryID = UUID()
        let task = Task<AccountProfile, Error> { [self] in
            try await self.performRefreshSingleFlight(
                for: account,
                isActive: isActive,
                force: force,
                now: now
            )
        }
        inFlightRefreshes[account.id] = InFlightRefreshEntry(
            id: entryID,
            task: task,
            isActive: isActive,
            force: force
        )
        defer {
            if inFlightRefreshes[account.id]?.id == entryID {
                inFlightRefreshes.removeValue(forKey: account.id)
            }
        }

        return try await task.value
    }

    private func performRefreshSingleFlight(
        for account: AccountProfile,
        isActive: Bool,
        force: Bool,
        now: Date
    ) async throws -> AccountProfile {
        let stored = try await requireClaudeCredentials(for: account)
        let effectiveExpiry = stored.expiresAt ?? account.tokenExpiresAt

        if !force {
            if let effectiveExpiry {
                if effectiveExpiry.timeIntervalSince(now) > ClaudeAdapterConstants.preExpiryFreshenThresholdSeconds {
                    var unchanged = account
                    unchanged.tokenExpiresAt = effectiveExpiry
                    return unchanged
                }
            } else if !stored.accessToken.isEmpty {
                return account
            }
        }

        if Self.isInferenceOnlySetupToken(stored) {
            throw ProviderAdapterError.unsupportedOperation(
                "Inference-only Claude setup-token has no refresh_token and cannot be refreshed."
            )
        }

        // Before ANY refresh (active, inactive, or pre-switch), inspect live Keychain / `.credentials.json`
        // so we never double-spend a refresh token shared with or rotated by live Claude Code.
        let initialLiveState = await readLiveClaudeState()
        let initialMatch = doesLiveMatchAccount(initialLiveState, account: account, stored: stored)

        if isActive || initialMatch.matches {
            let refreshLocks = ProviderLockHierarchy.claudeRefreshLocks(homeDirectory: homeDirectory)
            let oauthRefreshLockSpec = refreshLocks[0]
            let claudeSwitchLockSpecs = Array(refreshLocks.dropFirst())

            // Hold #1 (`~/.claude/.oauth_refresh.lock`, 60s stale) across the full OAuth rotation so
            // cooperating refreshers never double-spend the single-use `refresh_token`, while acquiring
            // and releasing #2 (`~/.claude.lock`) only briefly for Phase (a) pre-read and Phase (c)
            // CAS/writeback (strict 1 -> 2 hierarchy; `~/.claude.lock` is never held during HTTP I/O).
            let oauthRefreshHeld = try await lockManager.acquireOrdered([oauthRefreshLockSpec])
            defer {
                oauthRefreshHeld.releaseAll()
            }

            let preRefreshInput: ClaudeOAuthCredentials
            let baselineLiveRefreshToken: String?
            let preLockMatchedLive: Bool
            let preLockExplicitlyDifferent: Bool

            // Phase (a): Briefly acquire `#2 ~/.claude.lock` to read latest vault & live state,
            // adopt any fresher live token, and release `#2` BEFORE remote I/O.
            do {
                let heldSwitchLocks = try await lockManager.acquireOrdered(claudeSwitchLockSpecs)
                defer {
                    heldSwitchLocks.releaseAll()
                }

                let lockedStored = (try? await requireClaudeCredentials(for: account)) ?? stored
                if !force,
                   let lockedExpiry = lockedStored.expiresAt,
                   lockedExpiry.timeIntervalSince(now) > ClaudeAdapterConstants.preExpiryFreshenThresholdSeconds
                {
                    var unchanged = account
                    unchanged.tokenExpiresAt = lockedExpiry
                    return unchanged
                }

                let lockedLiveState = await readLiveClaudeState()
                let lockedMatch = doesLiveMatchAccount(lockedLiveState, account: account, stored: lockedStored)

                // Keychain degraded read-only guard: never spend a stale `.credentials.json` refresh_token
                // or risk false `invalid_grant` while macOS Keychain is locked/inaccessible.
                if lockedLiveState.degradedFallback
                    || (lockedLiveState.keychainReadFailed && (isActive || lockedMatch.matches))
                {
                    logger.warning(
                        category: "claude.refresh",
                        "Deferring OAuth refresh for account \(account.id.rawValue): live Keychain read failed (degraded fallback)."
                    )
                    throw ProviderAdapterError.transientNetwork(
                        message: "Claude live Keychain is inaccessible (degraded fallback); deferring OAuth refresh."
                    )
                }

                if lockedMatch.matches,
                   let liveCreds = lockedLiveState.credentials,
                   let adopted = try await adoptLiveCredentialsIfFreshAndNewer(
                       liveState: lockedLiveState,
                       liveCreds: liveCreds,
                       account: account,
                       stored: lockedStored,
                       isActive: isActive,
                       force: force,
                       now: now
                   )
                {
                    return adopted
                }

                // If live rotated and still needs refresh, refresh using `liveCreds.refreshToken`
                // (strictly gated on non-degraded Keychain read).
                if lockedMatch.matches,
                   !lockedLiveState.degradedFallback,
                   !lockedLiveState.keychainReadFailed,
                   let liveCreds = lockedLiveState.credentials,
                   !liveCreds.refreshToken.isEmpty,
                   liveCreds.refreshToken != lockedStored.refreshToken
                {
                    var merged = liveCreds
                    if lockedLiveState.oauthAccount.map({ matchesAccount($0, account: account) }) == true,
                       let liveSnapshot = lockedLiveState.oauthAccountSnapshotJSON
                    {
                        merged.oauthAccountSnapshotJSON = liveSnapshot
                    } else if merged.oauthAccountSnapshotJSON == nil {
                        merged.oauthAccountSnapshotJSON = lockedStored.oauthAccountSnapshotJSON
                    }
                    if merged.rawRootSiblingsJSON == nil {
                        merged.rawRootSiblingsJSON = lockedStored.rawRootSiblingsJSON
                    }
                    preRefreshInput = merged
                } else {
                    preRefreshInput = lockedStored
                }

                baselineLiveRefreshToken = lockedLiveState.credentials?.refreshToken
                preLockMatchedLive = lockedMatch.matches
                preLockExplicitlyDifferent = lockedMatch.explicitlyDifferentAccount
            }

            // Phase (b): Execute remote `POST /v1/oauth/token` while holding `#1 .oauth_refresh.lock`
            // (preventing concurrent OAuth refreshers) but NOT `#2 .claude.lock` (30.0s timeout).
            let remoteResult = try await executeRemoteOAuthRefresh(
                for: account,
                stored: preRefreshInput,
                now: now,
                persistToVaultImmediately: false,
                allowConcurrentWritebackSettle: true
            )

            // Phase (c): Re-acquire `#2 ~/.claude.lock` briefly for CAS check and atomic writeback.
            let postHeldSwitchLocks: HeldLockSet
            do {
                postHeldSwitchLocks = try await lockManager.acquireOrdered(claudeSwitchLockSpecs)
            } catch {
                // Never lose a newly rotated single-use refresh_token if re-locking fails.
                try? await keychain.writeCredentials(.claude(remoteResult.credentials), slotID: account.credentialSlotID)
                throw error
            }
            defer {
                postHeldSwitchLocks.releaseAll()
            }

            let postLockedStored = (try? await requireClaudeCredentials(for: account)) ?? preRefreshInput
            let postLiveState = await readLiveClaudeState()
            let postMatch = doesLiveMatchAccount(postLiveState, account: account, stored: postLockedStored)
            let liveStillMatchesAccount = postMatch.matches
                || (isActive && !postMatch.explicitlyDifferentAccount && preLockMatchedLive)

            // CAS: if Claude Code independently rotated live storage to another valid refresh_token
            // while we were unlocked, adopt the fresher live token for this active/matching account.
            if !postLiveState.degradedFallback,
               !postLiveState.keychainReadFailed,
               liveStillMatchesAccount,
               let liveCreds = postLiveState.credentials,
               !liveCreds.accessToken.isEmpty,
               !liveCreds.refreshToken.isEmpty,
               liveCreds.refreshToken != preRefreshInput.refreshToken,
               liveCreds.refreshToken != baselineLiveRefreshToken,
               liveCreds.refreshToken != remoteResult.credentials.refreshToken,
               let liveExpiresAt = liveCreds.expiresAt,
               liveExpiresAt > now.addingTimeInterval(ClaudeAdapterConstants.liveAdoptionMinValiditySeconds)
            {
                var adoptedCreds = liveCreds
                if postLiveState.oauthAccount.map({ matchesAccount($0, account: account) }) == true,
                   let liveSnapshot = postLiveState.oauthAccountSnapshotJSON
                {
                    adoptedCreds.oauthAccountSnapshotJSON = liveSnapshot
                } else if adoptedCreds.oauthAccountSnapshotJSON == nil {
                    adoptedCreds.oauthAccountSnapshotJSON = remoteResult.credentials.oauthAccountSnapshotJSON
                        ?? postLockedStored.oauthAccountSnapshotJSON
                }
                if adoptedCreds.rawRootSiblingsJSON == nil {
                    adoptedCreds.rawRootSiblingsJSON = remoteResult.credentials.rawRootSiblingsJSON
                        ?? postLockedStored.rawRootSiblingsJSON
                }
                try await keychain.writeCredentials(.claude(adoptedCreds), slotID: account.credentialSlotID)
                logger.info(
                    category: "claude.refresh",
                    "CAS detected independent live token rotation during unlocked refresh for account \(account.id.rawValue); adopting fresher live credentials."
                )

                var adoptedProfile = remoteResult.profile
                adoptedProfile.tokenExpiresAt = liveExpiresAt
                adoptedProfile.lastRefreshedAt = now
                adoptedProfile.updatedAt = now
                if adoptedProfile.health == .quarantined {
                    adoptedProfile.health = isActive ? .active : .ready
                    adoptedProfile.quarantine = nil
                    adoptedProfile.quarantinedUntil = nil
                }
                return adoptedProfile
            }

            try await keychain.writeCredentials(.claude(remoteResult.credentials), slotID: account.credentialSlotID)

            let shouldSyncLive = !postLiveState.degradedFallback
                && !postLiveState.keychainReadFailed
                && (postMatch.matches
                    || (isActive && !postMatch.explicitlyDifferentAccount && (preLockMatchedLive || !preLockExplicitlyDifferent)))
            if shouldSyncLive {
                try await syncActiveCredentialsToLiveStorage(remoteResult.credentials)
            }
            return remoteResult.profile
        } else {
            let refreshed = try await executeRemoteOAuthRefresh(
                for: account,
                stored: stored,
                now: now,
                persistToVaultImmediately: true
            )
            return refreshed.profile
        }
    }

    private func readLiveClaudeState() async -> LiveClaudeState {
        let liveKeychainData: Data?
        let keychainReadFailed: Bool
        do {
            liveKeychainData = try await sharedKeychainBridge.readSecret(
                service: TurnaKeychainConstants.claudeSharedService,
                account: macOSUsername
            )
            keychainReadFailed = false
        } catch {
            liveKeychainData = nil
            keychainReadFailed = true
            logger.warning(
                category: "claude.keychain",
                "Failed to read live Claude Keychain entry; marking fallback read as degraded."
            )
        }
        let keychainCreds = liveKeychainData.flatMap(ClaudePayloadCodec.parseClaudeCredentials(from:))
        let fileCreds: ClaudeOAuthCredentials?
        if keychainCreds == nil, Self.pathExists(credentialsFileURL),
           let fileData = try? atomicFileStore.readDataIfExists(at: credentialsFileURL)
        {
            fileCreds = ClaudePayloadCodec.parseClaudeCredentials(from: fileData)
        } else {
            fileCreds = nil
        }

        let degradedFallback = keychainReadFailed && keychainCreds == nil && fileCreds != nil

        let configURL = activeClaudeConfigURL
        let configData = try? atomicFileStore.readDataIfExists(at: configURL)
        let oauthAccount = configData.flatMap(ClaudePayloadCodec.parseOAuthAccount(from:))
        let snapshotJSON = configData.flatMap(ClaudePayloadCodec.extractOAuthAccountSnapshotJSON(from:))

        return LiveClaudeState(
            credentials: keychainCreds ?? fileCreds,
            oauthAccount: oauthAccount,
            oauthAccountSnapshotJSON: snapshotJSON,
            degradedFallback: degradedFallback,
            keychainReadFailed: keychainReadFailed
        )
    }

    private func doesLiveMatchAccount(
        _ liveState: LiveClaudeState,
        account: AccountProfile,
        stored: ClaudeOAuthCredentials
    ) -> LiveAccountMatch {
        if let liveCreds = liveState.credentials,
           !liveCreds.accessToken.isEmpty,
           !stored.refreshToken.isEmpty,
           !liveCreds.refreshToken.isEmpty,
           liveCreds.refreshToken == stored.refreshToken
        {
            return LiveAccountMatch(matches: true, explicitlyDifferentAccount: false)
        }

        if let liveOAuth = liveState.oauthAccount {
            let isMatch = matchesAccount(liveOAuth, account: account)
            return LiveAccountMatch(matches: isMatch, explicitlyDifferentAccount: !isMatch)
        }

        if let liveCreds = liveState.credentials,
           let embedded = ClaudePayloadCodec.parseEmbeddedAccountMetadata(from: liveCreds)
        {
            let isMatch = matchesAccount(embedded, account: account)
            return LiveAccountMatch(matches: isMatch, explicitlyDifferentAccount: !isMatch)
        }

        return LiveAccountMatch(matches: false, explicitlyDifferentAccount: false)
    }

    private func adoptLiveCredentialsIfFreshAndNewer(
        liveState: LiveClaudeState,
        liveCreds: ClaudeOAuthCredentials,
        account: AccountProfile,
        stored: ClaudeOAuthCredentials,
        isActive: Bool,
        force: Bool,
        now: Date
    ) async throws -> AccountProfile? {
        guard !liveCreds.accessToken.isEmpty,
              let liveExpiresAt = liveCreds.expiresAt,
              liveExpiresAt > now.addingTimeInterval(ClaudeAdapterConstants.liveAdoptionMinValiditySeconds)
        else {
            return nil
        }

        // Require live token to be newer or rotated relative to stored credentials
        // (especially under `force: true` after a 401 so we never re-adopt the exact failing token).
        let isNewerOrRotated: Bool
        if let storedExpiry = stored.expiresAt {
            isNewerOrRotated = liveExpiresAt > storedExpiry
                || (!liveCreds.refreshToken.isEmpty && liveCreds.refreshToken != stored.refreshToken)
                || (liveCreds.accessToken != stored.accessToken && liveExpiresAt >= storedExpiry)
        } else {
            isNewerOrRotated = liveCreds.accessToken != stored.accessToken
                || (!liveCreds.refreshToken.isEmpty && liveCreds.refreshToken != stored.refreshToken)
                || !force
        }

        guard isNewerOrRotated else {
            return nil
        }

        var adoptedCreds = liveCreds
        if liveState.oauthAccount.map({ matchesAccount($0, account: account) }) == true,
           let liveSnapshot = liveState.oauthAccountSnapshotJSON
        {
            adoptedCreds.oauthAccountSnapshotJSON = liveSnapshot
        } else if adoptedCreds.oauthAccountSnapshotJSON == nil {
            adoptedCreds.oauthAccountSnapshotJSON = stored.oauthAccountSnapshotJSON
        }
        if adoptedCreds.rawRootSiblingsJSON == nil {
            adoptedCreds.rawRootSiblingsJSON = stored.rawRootSiblingsJSON
        }

        try await keychain.writeCredentials(.claude(adoptedCreds), slotID: account.credentialSlotID)
        logger.info(
            category: "claude.refresh",
            "Skipped remote OAuth refresh for account \(account.id.rawValue): live storage already holds a fresher token."
        )

        var updated = account
        updated.tokenExpiresAt = liveExpiresAt
        updated.lastRefreshedAt = now
        updated.updatedAt = now
        if updated.health == .quarantined {
            updated.health = isActive ? .active : .ready
            updated.quarantine = nil
            updated.quarantinedUntil = nil
        }
        return updated
    }

    private func didRefreshTokenChangeMidFlight(
        for account: AccountProfile,
        usedRefreshToken: String,
        usedAccessToken: String? = nil,
        baselineExpiresAt: Date? = nil,
        allowConcurrentWritebackSettle: Bool = false
    ) async -> Bool {
        if await checkOnceIfCredentialsRotated(
            for: account,
            usedRefreshToken: usedRefreshToken,
            usedAccessToken: usedAccessToken,
            baselineExpiresAt: baselineExpiresAt
        ) {
            return true
        }

        guard allowConcurrentWritebackSettle else {
            return false
        }

        // If an external Claude Code CLI process consumed the single-use refresh_token concurrently
        // without acquiring `.oauth_refresh.lock`, its HTTP 200 writeback to Keychain / `.credentials.json`
        // may finish a few hundred milliseconds after our HTTP 400 `invalid_grant` arrives. Wait briefly
        // and coordinate under `~/.claude.lock` before classifying the account as permanently revoked.
        let settleSwitchLocks = Array(
            ProviderLockHierarchy.claudeRefreshLocks(
                homeDirectory: homeDirectory,
                waitTimeoutSeconds: 2
            ).dropFirst()
        )
        for delayMs in [150, 300, 550] {
            try? await Task.sleep(for: .milliseconds(delayMs))
            if Task.isCancelled {
                return false
            }
            let held = try? await lockManager.acquireOrdered(settleSwitchLocks)
            let rotated = await checkOnceIfCredentialsRotated(
                for: account,
                usedRefreshToken: usedRefreshToken,
                usedAccessToken: usedAccessToken,
                baselineExpiresAt: baselineExpiresAt
            )
            held?.releaseAll()
            if rotated {
                return true
            }
        }

        return false
    }

    private func checkOnceIfCredentialsRotated(
        for account: AccountProfile,
        usedRefreshToken: String,
        usedAccessToken: String?,
        baselineExpiresAt: Date?
    ) async -> Bool {
        if case let .claude(latestVault) = try? await keychain.readCredentials(slotID: account.credentialSlotID) {
            if !latestVault.refreshToken.isEmpty && latestVault.refreshToken != usedRefreshToken {
                return true
            }
            if let usedAccessToken,
               !latestVault.accessToken.isEmpty,
               latestVault.accessToken != usedAccessToken,
               let latestExp = latestVault.expiresAt,
               latestExp > (baselineExpiresAt ?? .distantPast)
            {
                return true
            }
        }

        let liveState = await readLiveClaudeState()
        guard !liveState.degradedFallback && !liveState.keychainReadFailed else {
            return false
        }
        if let liveCreds = liveState.credentials {
            let tokenRotated = (!liveCreds.refreshToken.isEmpty && liveCreds.refreshToken != usedRefreshToken)
                || (usedAccessToken != nil
                    && !liveCreds.accessToken.isEmpty
                    && liveCreds.accessToken != usedAccessToken
                    && (liveCreds.expiresAt ?? .distantPast) > (baselineExpiresAt ?? .distantPast))
            if tokenRotated {
                if let liveOAuth = liveState.oauthAccount,
                   matchesAccount(liveOAuth, account: account)
                {
                    return true
                }
                if let embedded = ClaudePayloadCodec.parseEmbeddedAccountMetadata(from: liveCreds),
                   matchesAccount(embedded, account: account)
                {
                    return true
                }
            }
        }

        return false
    }

    private func executeRemoteOAuthRefresh(
        for account: AccountProfile,
        stored: ClaudeOAuthCredentials,
        now: Date,
        persistToVaultImmediately: Bool = true,
        allowConcurrentWritebackSettle: Bool = false
    ) async throws -> (profile: AccountProfile, credentials: ClaudeOAuthCredentials) {
        guard !stored.refreshToken.isEmpty else {
            throw ProviderAdapterError.quarantinable(
                reason: .invalidGrant,
                message: "Stored Claude credentials have an empty refresh_token."
            )
        }

        let usedRefreshToken = stored.refreshToken
        let requestBody: [String: String] = [
            "grant_type": "refresh_token",
            "refresh_token": usedRefreshToken,
            "client_id": ClaudeAdapterConstants.publicOAuthClientID,
        ]
        let encodedBody = try JSONSerialization.data(withJSONObject: requestBody, options: [.sortedKeys])

        let request = HTTPRequest(
            url: ClaudeAdapterConstants.tokenRefreshEndpoint,
            method: .post,
            headers: [
                "Content-Type": "application/json",
                "Accept": "application/json",
            ],
            body: encodedBody,
            timeoutSeconds: ClaudeAdapterConstants.tokenRefreshTimeoutSeconds
        )

        let response: HTTPResponse
        do {
            response = try await httpTransport.send(request)
        } catch let error as ProviderAdapterError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ProviderAdapterError.transientNetwork(message: error.localizedDescription)
        }

        switch response.statusCode {
        case 200...299:
            if Self.isCaptivePortalHTMLResponse(response) {
                throw ProviderAdapterError.transientNetwork(
                    message: "Claude OAuth token endpoint returned HTML (possible captive portal or proxy)."
                )
            }
            let parsed = try ClaudePayloadCodec.parseTokenRefreshResponse(data: response.body)
            let newExpiresAt = parsed.expiresIn.map { now.addingTimeInterval($0) } ?? stored.expiresAt
            let newRefreshTokenExpiresAt: Date?
            if let explicit = parsed.refreshTokenExpiresAt {
                newRefreshTokenExpiresAt = explicit
            } else if let relSeconds = parsed.refreshTokenExpiresIn, relSeconds > 0 {
                newRefreshTokenExpiresAt = now.addingTimeInterval(relSeconds)
            } else {
                newRefreshTokenExpiresAt = stored.refreshTokenExpiresAt
            }
            let updatedScopes: [String]
            if let scopeString = parsed.scope?.trimmingCharacters(in: .whitespacesAndNewlines),
               !scopeString.isEmpty
            {
                updatedScopes = scopeString.split(whereSeparator: \.isWhitespace).map(String.init)
            } else {
                updatedScopes = stored.scopes
            }
            let newRefreshToken = (parsed.refreshToken?.isEmpty == false) ? parsed.refreshToken! : usedRefreshToken

            var updatedProfile = account
            var updatedSubscriptionType = stored.subscriptionType
            var updatedRateLimitTier = stored.rateLimitTier

            // Zero-cost profile enrichment: if the token refresh JSON includes optional `account` /
            // `organization` metadata, verify identity agreement and populate `profileCache` directly
            // to avoid redundant `/api/oauth/profile` calls.
            if let embedded = parsed.embeddedProfile {
                let uuidMatches: Bool = {
                    guard let expected = ClaudePayloadCodec.nonEmptyString(account.providerAccountID),
                          let fetched = ClaudePayloadCodec.nonEmptyString(embedded.accountUUID)
                    else {
                        return true
                    }
                    return expected.caseInsensitiveCompare(fetched) == .orderedSame
                }()
                let orgMatches: Bool = {
                    guard let expected = ClaudePayloadCodec.nonEmptyString(account.organizationID),
                          let fetched = ClaudePayloadCodec.nonEmptyString(embedded.organizationUUID)
                    else {
                        return true
                    }
                    return expected.caseInsensitiveCompare(fetched) == .orderedSame
                }()

                if uuidMatches && orgMatches {
                    let existingCache = profileCache[account.id]
                    let embeddedStatusLower = embedded.subscriptionStatus?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let isEmbeddedCanceled = embeddedStatusLower == "canceled" || embeddedStatusLower == "cancelled"
                    let hasAuthoritativeTierMetadata = embedded.organizationType != nil
                        || embedded.hasClaudeMax != nil
                        || embedded.hasClaudePro != nil
                        || embedded.planDisplayName != nil
                        || isEmbeddedCanceled
                    let inferredTier = ClaudePayloadCodec.inferSubscriptionTier(
                        subscriptionType: embedded.organizationType == nil ? stored.subscriptionType : nil,
                        rateLimitTier: embedded.rateLimitTier ?? (
                            (embedded.organizationType == nil || embedded.organizationType?.lowercased().contains("max") == true)
                                ? stored.rateLimitTier
                                : nil
                        ),
                        organizationType: embedded.organizationType ?? (isEmbeddedCanceled ? nil : (existingCache?.plan ?? account.plan)),
                        hasClaudeMax: embedded.hasClaudeMax,
                        hasClaudePro: embedded.hasClaudePro,
                        planDisplayName: embedded.planDisplayName,
                        subscriptionStatus: embedded.subscriptionStatus
                    )
                    let existingPaidTier: SubscriptionTier? = {
                        if let cachedTier = existingCache?.subscriptionTier,
                           cachedTier != .unknown && cachedTier != .free
                        {
                            return cachedTier
                        }
                        if account.subscriptionTier != .unknown && account.subscriptionTier != .free {
                            return account.subscriptionTier
                        }
                        return nil
                    }()
                    let resolvedTier: SubscriptionTier
                    if !hasAuthoritativeTierMetadata,
                       inferredTier == .free,
                       let existingPaidTier
                    {
                        resolvedTier = existingPaidTier
                    } else if inferredTier != .unknown {
                        resolvedTier = inferredTier
                    } else if let cachedTier = existingCache?.subscriptionTier, cachedTier != .unknown {
                        resolvedTier = cachedTier
                    } else {
                        resolvedTier = account.subscriptionTier
                    }
                    let previousProfileFetchedAt = updatedProfile.profileFetchedAt
                    let cached = CachedProfileState(
                        fetchedAt: embedded.organizationType != nil
                            ? now
                            : (existingCache?.fetchedAt ?? previousProfileFetchedAt ?? .distantPast),
                        providerAccountID: embedded.accountUUID ?? existingCache?.providerAccountID,
                        email: embedded.email ?? existingCache?.email,
                        displayName: embedded.displayName ?? embedded.fullName ?? existingCache?.displayName,
                        organizationID: embedded.organizationUUID ?? existingCache?.organizationID,
                        organizationName: embedded.organizationName ?? existingCache?.organizationName,
                        subscriptionTier: resolvedTier,
                        rawTier: embedded.rateLimitTier ?? embedded.organizationType ?? existingCache?.rawTier,
                        plan: (resolvedTier == .free && hasAuthoritativeTierMetadata)
                            ? "claude_free"
                            : (embedded.organizationType ?? existingCache?.plan)
                    )
                    if embedded.organizationType != nil || (resolvedTier == .free && isEmbeddedCanceled) {
                        profileCache[account.id] = cached
                        profileFailureBackoffUntil.removeValue(forKey: account.id)
                    } else if existingCache != nil {
                        profileCache[account.id] = cached
                    }
                    updatedProfile = applyCachedProfile(cached, to: updatedProfile)
                    if embedded.organizationType != nil || (resolvedTier == .free && isEmbeddedCanceled) {
                        updatedProfile.profileFetchedAt = now
                    } else {
                        updatedProfile.profileFetchedAt = previousProfileFetchedAt
                    }

                    if embedded.organizationType != nil || resolvedTier != .unknown {
                        if let candidateSubType = ClaudePayloadCodec.subscriptionTypeString(
                            fromOrganizationType: embedded.organizationType,
                            tier: resolvedTier
                        ), hasAuthoritativeTierMetadata || candidateSubType.lowercased() != "free" {
                            updatedSubscriptionType = candidateSubType
                        }
                    }
                    if let newRateLimitTier = embedded.rateLimitTier {
                        updatedRateLimitTier = newRateLimitTier
                    }
                } else {
                    logger.warning(
                        category: "claude.refresh",
                        "Ignored embedded profile metadata in token refresh response for account \(account.id.rawValue): UUID/organization mismatch."
                    )
                }
            }

            let updatedRawOAuthJSON = ClaudePayloadCodec.updatedRawOAuthObjectJSON(
                existingRawJSON: stored.rawOAuthObjectJSON,
                accessToken: parsed.accessToken,
                refreshToken: newRefreshToken,
                expiresAt: newExpiresAt,
                scopes: updatedScopes,
                subscriptionType: updatedSubscriptionType,
                rateLimitTier: updatedRateLimitTier,
                refreshTokenExpiresAt: newRefreshTokenExpiresAt
            )

            let updatedCreds = ClaudeOAuthCredentials(
                accessToken: parsed.accessToken,
                refreshToken: newRefreshToken,
                expiresAt: newExpiresAt,
                scopes: updatedScopes,
                subscriptionType: updatedSubscriptionType,
                rateLimitTier: updatedRateLimitTier,
                refreshTokenExpiresAt: newRefreshTokenExpiresAt,
                rawOAuthObjectJSON: updatedRawOAuthJSON,
                oauthAccountSnapshotJSON: stored.oauthAccountSnapshotJSON,
                rawRootSiblingsJSON: stored.rawRootSiblingsJSON
            )

            if persistToVaultImmediately {
                // Immediately persist rotated refresh_token to Turna's Keychain vault.
                try await keychain.writeCredentials(.claude(updatedCreds), slotID: account.credentialSlotID)
            }

            updatedProfile.tokenExpiresAt = newExpiresAt
            updatedProfile.lastRefreshedAt = now
            updatedProfile.updatedAt = now
            return (updatedProfile, updatedCreds)

        case 400, 401, 403:
            let classified = classifyAuthError(
                statusCode: response.statusCode,
                body: response.body,
                context: "oauth-refresh",
                allowBare401Quarantine: false
            )
            if case .quarantinable(reason: .invalidGrant, _) = classified,
               await didRefreshTokenChangeMidFlight(
                   for: account,
                   usedRefreshToken: usedRefreshToken,
                   usedAccessToken: stored.accessToken,
                   baselineExpiresAt: stored.expiresAt,
                   allowConcurrentWritebackSettle: allowConcurrentWritebackSettle
               )
            {
                logger.warning(
                    category: "claude.refresh",
                    "Detected mid-flight refresh_token rotation after invalid_grant for account \(account.id.rawValue); treating as transient instead of quarantining."
                )
                throw ProviderAdapterError.transientNetwork(
                    message: "Claude refresh_token changed in live/vault storage mid-flight; retry required."
                )
            }
            throw classified

        case 429:
            let retryAfter = ClaudePayloadCodec.computeRetryAfterDelay(
                header: response.headerValue(for: "Retry-After"),
                now: now,
                enforce429Floors: true
            )
            throw ProviderAdapterError.rateLimited(
                retryAfterSeconds: retryAfter,
                message: "Claude OAuth refresh returned HTTP 429."
            )

        case 500...599:
            if let retryAfter = ClaudePayloadCodec.computeRetryAfterDelay(
                header: response.headerValue(for: "Retry-After"),
                now: now,
                enforce429Floors: false
            ) {
                throw ProviderAdapterError.rateLimited(
                    retryAfterSeconds: retryAfter,
                    message: "Claude OAuth refresh returned HTTP \(response.statusCode) with Retry-After."
                )
            }
            throw ProviderAdapterError.transientNetwork(
                message: "Claude OAuth refresh returned HTTP \(response.statusCode)."
            )

        default:
            throw ProviderAdapterError.invalidResponse(
                message: "Unexpected HTTP \(response.statusCode) from Claude OAuth refresh."
            )
        }
    }

    private func syncActiveCredentialsToLiveStorage(_ credentials: ClaudeOAuthCredentials) async throws {
        let existingKeychainData = try await sharedKeychainBridge.readSecret(
            service: TurnaKeychainConstants.claudeSharedService,
            account: macOSUsername
        )
        let mergedData = try ClaudePayloadCodec.mergeKeychainCredentialsJSON(
            existingData: existingKeychainData,
            newCredentials: credentials
        )
        try await sharedKeychainBridge.writeSecret(
            mergedData,
            service: TurnaKeychainConstants.claudeSharedService,
            account: macOSUsername,
            allowAllApplications: false
        )

        if Self.pathExists(credentialsFileURL) {
            try atomicFileStore.writeData(
                mergedData,
                to: credentialsFileURL,
                permissions: 0o600,
                refreshModificationDate: true
            )
        }
    }

    // MARK: - Zero-Restart 3-Lock Atomic Switch (`performAtomicSwitch`)

    public func performAtomicSwitch(
        to targetAccount: AccountProfile,
        knownAccounts: [AccountProfile],
        now: Date
    ) async throws -> ProviderSwitchResult {
        try validateProvider(targetAccount)

        // Step 1: Pre-switch freshen target account (isActive: false so refresh does not nest switch locks).
        let freshTarget = try await refreshCredentialsIfNeeded(
            for: targetAccount,
            isActive: false,
            force: false,
            now: now
        )
        let targetCredentials = try await requireClaudeCredentials(for: freshTarget)

        // Step 2: Acquire 3 locks strictly 1 -> 2 -> 3, always releasing 3 -> 2 -> 1.
        let switchLocks = ProviderLockHierarchy.claudeSwitchLocks(homeDirectory: homeDirectory)
        let heldLocks = try await lockManager.acquireOrdered(switchLocks)
        defer {
            heldLocks.releaseAll()
        }

        return try await executeLockedSwitchTransaction(
            targetAccount: freshTarget,
            targetCredentials: targetCredentials,
            knownAccounts: knownAccounts,
            now: now
        )
    }

    private func executeLockedSwitchTransaction(
        targetAccount: AccountProfile,
        targetCredentials: ClaudeOAuthCredentials,
        knownAccounts: [AccountProfile],
        now: Date
    ) async throws -> ProviderSwitchResult {
        // Capture pre-switch state for save-before-switch and full reverse rollback.
        let originalKeychainData: Data?
        do {
            originalKeychainData = try await sharedKeychainBridge.readSecret(
                service: TurnaKeychainConstants.claudeSharedService,
                account: macOSUsername
            )
        } catch {
            throw ProviderAdapterError.switchTransactionFailed(
                step: "read-live-keychain",
                rolledBack: true,
                message: error.localizedDescription
            )
        }

        // Best-effort read of legacy `"Claude Code"` Keychain item so ACL/errors never block OAuth switching.
        let originalLegacyKeychainData: Data?
        do {
            originalLegacyKeychainData = try await sharedKeychainBridge.readSecret(
                service: ClaudeAdapterConstants.claudeCodeLegacyKeychainService,
                account: macOSUsername
            )
        } catch {
            logger.warning(
                category: "claude.switch",
                "Best-effort read of legacy 'Claude Code' Keychain item failed; continuing switch."
            )
            originalLegacyKeychainData = nil
        }

        let targetConfigURL = activeClaudeConfigURL
        let credentialsFileExisted = Self.pathExists(credentialsFileURL)
        let originalCredentialsFileData: Data?
        let originalCredentialsPermissions: mode_t
        if credentialsFileExisted {
            do {
                originalCredentialsFileData = try atomicFileStore.readDataIfExists(at: credentialsFileURL)
                originalCredentialsPermissions = try atomicFileStore.filePermissions(at: credentialsFileURL) ?? 0o600
            } catch {
                throw ProviderAdapterError.switchTransactionFailed(
                    step: "read-credentials-file",
                    rolledBack: true,
                    message: error.localizedDescription
                )
            }
        } else {
            originalCredentialsFileData = nil
            originalCredentialsPermissions = 0o600
        }

        let claudeJSONExisted = Self.pathExists(targetConfigURL)
        let originalClaudeJSONData: Data?
        let originalClaudeJSONPermissions: mode_t
        if claudeJSONExisted {
            do {
                originalClaudeJSONData = try atomicFileStore.readDataIfExists(at: targetConfigURL)
                originalClaudeJSONPermissions = try atomicFileStore.filePermissions(at: targetConfigURL) ?? 0o600
            } catch {
                throw ProviderAdapterError.switchTransactionFailed(
                    step: "read-claude-json",
                    rolledBack: true,
                    message: error.localizedDescription
                )
            }
        } else {
            originalClaudeJSONData = nil
            originalClaudeJSONPermissions = 0o600
        }

        // Step 3: Save-before-switch — preserve any fresher live token back to the previous account slot.
        var updatedAccounts: [AccountProfile] = []
        var newlyDetectedAccounts: [AccountProfile] = []

        let liveCreds = originalKeychainData.flatMap(ClaudePayloadCodec.parseClaudeCredentials(from:))
            ?? originalCredentialsFileData.flatMap(ClaudePayloadCodec.parseClaudeCredentials(from:))
        let liveOAuthAccount = originalClaudeJSONData.flatMap(ClaudePayloadCodec.parseOAuthAccount(from:))
        let liveOAuthAccountSnapshotJSON = originalClaudeJSONData.flatMap(ClaudePayloadCodec.extractOAuthAccountSnapshotJSON(from:))

        if let liveCreds, !liveCreds.accessToken.isEmpty {
            if let liveOAuthAccount,
               let matchedPrevious = knownAccounts.first(where: { $0.provider == .claude && matchesAccount(liveOAuthAccount, account: $0) })
            {
                if matchedPrevious.id != targetAccount.id {
                    let ownershipAgreed = verifyLiveOwnershipAgreement(
                        liveCreds: liveCreds,
                        liveOAuthAccount: liveOAuthAccount,
                        account: matchedPrevious
                    )
                    let tokenBelongsToOther = await isRefreshTokenOwnedByOtherAccount(
                        liveCreds.refreshToken,
                        excluding: matchedPrevious.id,
                        knownAccounts: knownAccounts
                    )
                    if !ownershipAgreed || tokenBelongsToOther {
                        logger.warning(
                            category: "claude.switch",
                            "Skipped save-before-switch for account \(matchedPrevious.id.rawValue): live credentials ownership/refreshToken conflict."
                        )
                    } else {
                        let storedPrevious: AccountCredentials?
                        do {
                            storedPrevious = try await keychain.readCredentials(slotID: matchedPrevious.credentialSlotID)
                        } catch {
                            throw ProviderAdapterError.switchTransactionFailed(
                                step: "save-before-switch",
                                rolledBack: true,
                                message: error.localizedDescription
                            )
                        }
                        let storedPrev: ClaudeOAuthCredentials?
                        if case let .claude(prevCreds) = storedPrevious {
                            storedPrev = prevCreds
                        } else {
                            storedPrev = nil
                        }

                        // Require `liveExp > prevExp` (or `prevExp == nil`) so stale live tokens never overwrite fresher vault tokens.
                        let isLiveFresher: Bool
                        if let storedPrev {
                            if let prevExp = storedPrev.expiresAt {
                                isLiveFresher = liveCreds.expiresAt.map { $0 > prevExp } ?? false
                            } else {
                                isLiveFresher = liveCreds.expiresAt != nil
                                    || liveCreds.accessToken != storedPrev.accessToken
                                    || (!liveCreds.refreshToken.isEmpty && liveCreds.refreshToken != storedPrev.refreshToken)
                            }
                        } else {
                            isLiveFresher = true
                        }

                        let snapshotChanged = liveOAuthAccountSnapshotJSON != nil
                            && liveOAuthAccountSnapshotJSON != storedPrev?.oauthAccountSnapshotJSON
                        let siblingsChanged = liveCreds.rawRootSiblingsJSON != nil
                            && liveCreds.rawRootSiblingsJSON != storedPrev?.rawRootSiblingsJSON

                        if isLiveFresher || snapshotChanged || siblingsChanged {
                            let credsToSave: ClaudeOAuthCredentials
                            if isLiveFresher {
                                var merged = liveCreds
                                if let liveOAuthAccountSnapshotJSON {
                                    merged.oauthAccountSnapshotJSON = liveOAuthAccountSnapshotJSON
                                } else if merged.oauthAccountSnapshotJSON == nil {
                                    merged.oauthAccountSnapshotJSON = storedPrev?.oauthAccountSnapshotJSON
                                }
                                if merged.rawRootSiblingsJSON == nil {
                                    merged.rawRootSiblingsJSON = storedPrev?.rawRootSiblingsJSON
                                }
                                credsToSave = merged
                            } else if var existing = storedPrev {
                                if let liveOAuthAccountSnapshotJSON {
                                    existing.oauthAccountSnapshotJSON = liveOAuthAccountSnapshotJSON
                                }
                                if let liveSiblings = liveCreds.rawRootSiblingsJSON {
                                    existing.rawRootSiblingsJSON = liveSiblings
                                }
                                credsToSave = existing
                            } else {
                                var merged = liveCreds
                                merged.oauthAccountSnapshotJSON = liveOAuthAccountSnapshotJSON
                                credsToSave = merged
                            }

                            do {
                                try await keychain.writeCredentials(.claude(credsToSave), slotID: matchedPrevious.credentialSlotID)
                            } catch {
                                throw ProviderAdapterError.switchTransactionFailed(
                                    step: "save-before-switch",
                                    rolledBack: true,
                                    message: error.localizedDescription
                                )
                            }

                            if isLiveFresher {
                                var updatedPrev = matchedPrevious
                                updatedPrev.tokenExpiresAt = liveCreds.expiresAt ?? updatedPrev.tokenExpiresAt
                                updatedPrev.lastRefreshedAt = now
                                updatedPrev.updatedAt = now
                                if updatedPrev.health == .active {
                                    updatedPrev.health = .ready
                                }
                                updatedAccounts.append(updatedPrev)
                            }
                        }
                    }
                }
            } else if let liveOAuthAccount,
                      (liveOAuthAccount.accountUUID != nil || liveOAuthAccount.emailAddress != nil)
            {
                let detectedID = AccountID("claude-live-\(UUID().uuidString.lowercased())")
                let label = liveOAuthAccount.displayName
                    ?? liveOAuthAccount.emailAddress
                    ?? liveOAuthAccount.accountUUID
                    ?? "Claude Live"
                let tier = ClaudePayloadCodec.inferSubscriptionTier(
                    subscriptionType: liveCreds.subscriptionType,
                    rateLimitTier: liveCreds.rateLimitTier,
                    organizationType: nil,
                    hasClaudeMax: nil,
                    hasClaudePro: nil
                )
                let detectedProfile = AccountProfile(
                    id: detectedID,
                    provider: .claude,
                    label: label,
                    email: liveOAuthAccount.emailAddress,
                    plan: liveCreds.subscriptionType,
                    providerAccountID: liveOAuthAccount.accountUUID,
                    organizationID: liveOAuthAccount.organizationUUID,
                    organizationName: liveOAuthAccount.organizationName,
                    organizationRole: liveOAuthAccount.organizationRole,
                    workspaceRole: liveOAuthAccount.workspaceRole,
                    subscriptionTier: tier,
                    rawTier: liveCreds.rateLimitTier ?? liveCreds.subscriptionType,
                    health: .ready,
                    importSource: .liveDetected,
                    tokenExpiresAt: liveCreds.expiresAt,
                    lastRefreshedAt: now,
                    createdAt: now,
                    updatedAt: now
                )
                var detectedCreds = liveCreds
                if let liveOAuthAccountSnapshotJSON {
                    detectedCreds.oauthAccountSnapshotJSON = liveOAuthAccountSnapshotJSON
                }
                do {
                    try await keychain.writeCredentials(.claude(detectedCreds), slotID: detectedProfile.credentialSlotID)
                } catch {
                    throw ProviderAdapterError.switchTransactionFailed(
                        step: "save-before-switch",
                        rolledBack: true,
                        message: error.localizedDescription
                    )
                }
                newlyDetectedAccounts.append(detectedProfile)
            }
        }

        // Step 4: Merge Keychain JSON from target `claudeAiOauth` and ONLY the 5 allowlisted machine-shared keys.
        let mergedKeychainData: Data
        do {
            mergedKeychainData = try ClaudePayloadCodec.mergeKeychainCredentialsJSON(
                existingData: originalKeychainData,
                newCredentials: targetCredentials
            )
        } catch {
            throw ProviderAdapterError.switchTransactionFailed(
                step: "merge-keychain-json",
                rolledBack: true,
                message: error.localizedDescription
            )
        }

        // Prepare `~/.claude.json` preserving all unknown keys, restoring full `oauthAccount` snapshot, and removing conflicting `primaryApiKey`.
        let mergedClaudeJSONData: Data
        let removedPrimaryAPIKeyDigestPrefix: String?
        do {
            let mergeOutcome = try ClaudePayloadCodec.mergeClaudeConfigJSON(
                existingData: originalClaudeJSONData,
                targetAccount: targetAccount,
                oauthAccountSnapshotJSON: targetCredentials.oauthAccountSnapshotJSON
            )
            mergedClaudeJSONData = mergeOutcome.data
            removedPrimaryAPIKeyDigestPrefix = mergeOutcome.removedPrimaryAPIKeyDigestPrefix
        } catch {
            throw ProviderAdapterError.switchTransactionFailed(
                step: "merge-claude-json",
                rolledBack: true,
                message: error.localizedDescription
            )
        }

        if let digestPrefix = removedPrimaryAPIKeyDigestPrefix {
            logger.warning(
                category: "claude.switch",
                "Removed conflicting top-level primaryApiKey from ~/.claude.json before OAuth switch (sha256Prefix: \(digestPrefix))."
            )
        }

        // Steps 5–9: Commit writes with strict reverse rollback on any failure.
        var wroteKeychain = false
        var deletedLegacyKeychain = false
        var wroteCredentialsFile = false
        var wroteClaudeJSON = false
        var currentStep = "write-keychain"

        do {
            // Step 5a: Write merged JSON to macOS Keychain via `/usr/bin/security -i` stdin.
            try await sharedKeychainBridge.writeSecret(
                mergedKeychainData,
                service: TurnaKeychainConstants.claudeSharedService,
                account: macOSUsername,
                allowAllApplications: false
            )
            wroteKeychain = true

            // Step 5b: Best-effort delete of legacy Keychain service `"Claude Code"` if present (with rollback restore).
            if originalLegacyKeychainData != nil {
                do {
                    try await sharedKeychainBridge.deleteSecret(
                        service: ClaudeAdapterConstants.claudeCodeLegacyKeychainService,
                        account: macOSUsername
                    )
                    deletedLegacyKeychain = true
                } catch {
                    logger.warning(
                        category: "claude.switch",
                        "Best-effort delete of legacy 'Claude Code' Keychain item failed; continuing switch."
                    )
                }
            }

            // Step 6: Update `~/.claude/.credentials.json` ONLY if it already exists (never create it).
            if credentialsFileExisted {
                currentStep = "write-credentials-file"
                try atomicFileStore.writeData(
                    mergedKeychainData,
                    to: credentialsFileURL,
                    permissions: 0o600,
                    refreshModificationDate: true
                )
                wroteCredentialsFile = true
            }

            // Step 7 & 8: Atomically replace active Claude config (`~/.claude.json` or fallback `~/.claude/.config.json`) with `0600` permissions.
            currentStep = "write-claude-json"
            try atomicFileStore.writeData(
                mergedClaudeJSONData,
                to: targetConfigURL,
                permissions: 0o600,
                refreshModificationDate: false
            )
            wroteClaudeJSON = true

            // Step 9: Post-write verification.
            currentStep = "verify-claude-json"
            guard let verifiedData = try atomicFileStore.readDataIfExists(at: targetConfigURL),
                  let verifiedAccount = ClaudePayloadCodec.parseOAuthAccount(from: verifiedData)
            else {
                throw ProviderAdapterError.invalidResponse(
                    message: "Post-write verification of Claude config JSON failed."
                )
            }
            if let expectedUUID = ClaudePayloadCodec.nonEmptyString(targetAccount.providerAccountID),
               verifiedAccount.accountUUID?.caseInsensitiveCompare(expectedUUID) != .orderedSame
            {
                throw ProviderAdapterError.invalidResponse(
                    message: "Post-write verification mismatch on Claude config oauthAccount.accountUuid."
                )
            }
            if let expectedOrgID = ClaudePayloadCodec.nonEmptyString(targetAccount.organizationID),
               let verifiedOrgID = ClaudePayloadCodec.nonEmptyString(verifiedAccount.organizationUUID),
               verifiedOrgID.caseInsensitiveCompare(expectedOrgID) != .orderedSame
            {
                throw ProviderAdapterError.invalidResponse(
                    message: "Post-write verification mismatch on Claude config oauthAccount.organizationUuid."
                )
            }
        } catch {
            var rollbackSucceeded = true
            let replacedAfterRename = (error as? AtomicFileStoreError)?.targetFileWasReplaced == true
            let shouldRollbackClaudeJSON = wroteClaudeJSON || (currentStep == "write-claude-json" && replacedAfterRename)
            let shouldRollbackCredentialsFile = wroteCredentialsFile || (currentStep == "write-credentials-file" && replacedAfterRename)

            if shouldRollbackClaudeJSON {
                do {
                    if claudeJSONExisted, let originalClaudeJSONData {
                        try rollbackFileStore.writeData(
                            originalClaudeJSONData,
                            to: targetConfigURL,
                            permissions: originalClaudeJSONPermissions,
                            refreshModificationDate: false
                        )
                    } else {
                        _ = Darwin.unlink(targetConfigURL.path)
                    }
                } catch {
                    rollbackSucceeded = false
                }
            }

            if shouldRollbackCredentialsFile {
                do {
                    if let originalCredentialsFileData {
                        try rollbackFileStore.writeData(
                            originalCredentialsFileData,
                            to: credentialsFileURL,
                            permissions: originalCredentialsPermissions,
                            refreshModificationDate: true
                        )
                    }
                } catch {
                    rollbackSucceeded = false
                }
            }

            if deletedLegacyKeychain, let originalLegacyKeychainData {
                do {
                    try await sharedKeychainBridge.writeSecret(
                        originalLegacyKeychainData,
                        service: ClaudeAdapterConstants.claudeCodeLegacyKeychainService,
                        account: macOSUsername,
                        allowAllApplications: false
                    )
                } catch {
                    rollbackSucceeded = false
                }
            }

            if wroteKeychain {
                do {
                    if let originalKeychainData {
                        try await sharedKeychainBridge.writeSecret(
                            originalKeychainData,
                            service: TurnaKeychainConstants.claudeSharedService,
                            account: macOSUsername,
                            allowAllApplications: false
                        )
                    } else {
                        try await sharedKeychainBridge.deleteSecret(
                            service: TurnaKeychainConstants.claudeSharedService,
                            account: macOSUsername
                        )
                    }
                } catch {
                    rollbackSucceeded = false
                }
            }

            logger.error(
                category: "claude.switch",
                "Claude atomic switch failed at step '\(currentStep)' (rolledBack: \(rollbackSucceeded))."
            )

            throw ProviderAdapterError.switchTransactionFailed(
                step: currentStep,
                rolledBack: rollbackSucceeded,
                message: error.localizedDescription
            )
        }

        // Compute post-switch semantic fingerprints for Split-Brain Guard.
        let fingerprints = computeCurrentFingerprints(
            configURL: targetConfigURL,
            liveKeychainData: mergedKeychainData,
            recordedAccountKey: targetAccount.deduplicationKey
        )

        var activatedTarget = targetAccount
        activatedTarget.health = .active
        activatedTarget.tokenExpiresAt = targetCredentials.expiresAt ?? activatedTarget.tokenExpiresAt
        activatedTarget.updatedAt = now
        updatedAccounts.removeAll { $0.id == activatedTarget.id }
        updatedAccounts.insert(activatedTarget, at: 0)

        logger.notice(
            category: "claude.switch",
            "Completed zero-restart Claude atomic switch to account \(activatedTarget.id.rawValue)."
        )

        let rollbackHomeDir = homeDirectory
        let rollbackLockManager = lockManager
        let rollbackStore = rollbackFileStore
        let rollbackBridge = sharedKeychainBridge
        let rollbackUsername = macOSUsername
        let rollbackClaudeJSONURL = targetConfigURL
        let rollbackCredentialsFileURL = credentialsFileURL
        let didDeleteLegacyKeychain = deletedLegacyKeychain

        let rollbackClosure: @Sendable () async throws -> Void = {
            let locks = ProviderLockHierarchy.claudeSwitchLocks(homeDirectory: rollbackHomeDir)
            let held = try await rollbackLockManager.acquireOrdered(locks)
            defer { held.releaseAll() }

            if claudeJSONExisted, let originalClaudeJSONData {
                try rollbackStore.writeData(
                    originalClaudeJSONData,
                    to: rollbackClaudeJSONURL,
                    permissions: originalClaudeJSONPermissions,
                    refreshModificationDate: false
                )
            } else {
                _ = Darwin.unlink(rollbackClaudeJSONURL.path)
            }

            if credentialsFileExisted, let originalCredentialsFileData {
                try rollbackStore.writeData(
                    originalCredentialsFileData,
                    to: rollbackCredentialsFileURL,
                    permissions: originalCredentialsPermissions,
                    refreshModificationDate: true
                )
            }

            if didDeleteLegacyKeychain, let originalLegacyKeychainData {
                try await rollbackBridge.writeSecret(
                    originalLegacyKeychainData,
                    service: ClaudeAdapterConstants.claudeCodeLegacyKeychainService,
                    account: rollbackUsername,
                    allowAllApplications: false
                )
            }

            if let originalKeychainData {
                try await rollbackBridge.writeSecret(
                    originalKeychainData,
                    service: TurnaKeychainConstants.claudeSharedService,
                    account: rollbackUsername,
                    allowAllApplications: false
                )
            } else {
                try await rollbackBridge.deleteSecret(
                    service: TurnaKeychainConstants.claudeSharedService,
                    account: rollbackUsername
                )
            }
        }

        return ProviderSwitchResult(
            updatedAccounts: updatedAccounts,
            newlyDetectedAccounts: newlyDetectedAccounts,
            liveFileFingerprints: fingerprints,
            requiresDesktopRestartAdvisory: false,
            rollbackLiveState: rollbackClosure
        )
    }

    // MARK: - Split-Brain Guard (`observeExternalLiveState`)

    public func observeExternalLiveState(
        expectedActive: AccountProfile?,
        knownAccounts: [AccountProfile],
        recordedFingerprints: [String: FileFingerprint],
        now: Date
    ) async throws -> ExternalLiveStateObservation {
        guard !knownAccounts.isEmpty,
              knownAccounts.contains(where: { $0.provider == .claude })
        else {
            return .unchanged
        }

        let targetConfigURL = activeClaudeConfigURL
        let liveKeychainData = try await sharedKeychainBridge.readSecret(
            service: TurnaKeychainConstants.claudeSharedService,
            account: macOSUsername
        )
        let claudeJSONData = try atomicFileStore.readDataIfExists(at: targetConfigURL)
        let credentialsFileData = Self.pathExists(credentialsFileURL)
            ? try atomicFileStore.readDataIfExists(at: credentialsFileURL)
            : nil

        let liveCreds = liveKeychainData.flatMap(ClaudePayloadCodec.parseClaudeCredentials(from:))
            ?? credentialsFileData.flatMap(ClaudePayloadCodec.parseClaudeCredentials(from:))
        let liveOAuthAccount = claudeJSONData.flatMap(ClaudePayloadCodec.parseOAuthAccount(from:))
        let liveOAuthAccountSnapshotJSON = claudeJSONData.flatMap(ClaudePayloadCodec.extractOAuthAccountSnapshotJSON(from:))

        if liveCreds == nil && liveOAuthAccount == nil {
            return .missing
        }

        // Compare semantic fingerprints (parsed `oauthAccount` + parsed credentials) rather than
        // raw `~/.claude.json` SHA-256 so routine Claude Code edits (`numStartups`, `projects`)
        // never trigger spurious `.sameAccountRefreshed`.
        let currentFingerprints = computeCurrentFingerprints(
            configURL: targetConfigURL,
            liveKeychainData: liveKeychainData,
            recordedAccountKey: expectedActive?.deduplicationKey
        )

        let fingerprintsUnchanged = !recordedFingerprints.isEmpty && recordedFingerprints.allSatisfy { key, recorded in
            guard let current = currentFingerprints[key] else {
                return false
            }
            return current.sha256Hex == recorded.sha256Hex
        } && currentFingerprints.count == recordedFingerprints.count

        if fingerprintsUnchanged {
            return .unchanged
        }

        // Check if live identity matches expectedActive.
        // Never assume `isSameAccount = true` when `oauthAccount` is nil: verify embedded `claudeAiOauth`
        // accountUuid/organizationUuid or refresh-token lineage against vault.
        if let expectedActive {
            let stored = try? await keychain.readCredentials(slotID: expectedActive.credentialSlotID)
            let storedClaude: ClaudeOAuthCredentials?
            if case let .claude(existing) = stored {
                storedClaude = existing
            } else {
                storedClaude = nil
            }

            let isSameAccount: Bool
            if let liveOAuthAccount {
                if let liveCreds {
                    isSameAccount = verifyLiveOwnershipAgreement(
                        liveCreds: liveCreds,
                        liveOAuthAccount: liveOAuthAccount,
                        account: expectedActive
                    )
                } else {
                    isSameAccount = matchesAccount(liveOAuthAccount, account: expectedActive)
                }
            } else if let liveCreds {
                if let embedded = ClaudePayloadCodec.parseEmbeddedAccountMetadata(from: liveCreds) {
                    isSameAccount = matchesAccount(embedded, account: expectedActive)
                } else if let storedClaude {
                    let sameRefresh = !liveCreds.refreshToken.isEmpty
                        && !storedClaude.refreshToken.isEmpty
                        && liveCreds.refreshToken == storedClaude.refreshToken
                    let sameAccess = !liveCreds.accessToken.isEmpty
                        && liveCreds.accessToken == storedClaude.accessToken
                    isSameAccount = sameRefresh || sameAccess
                } else {
                    isSameAccount = false
                }
            } else {
                isSameAccount = false
            }

            if isSameAccount {
                var updatedAccount = expectedActive
                var credentialsChanged = false

                if let liveCreds, !liveCreds.accessToken.isEmpty {
                    let tokenBelongsToOther = await isRefreshTokenOwnedByOtherAccount(
                        liveCreds.refreshToken,
                        excluding: expectedActive.id,
                        knownAccounts: knownAccounts
                    )
                    if tokenBelongsToOther {
                        logger.warning(
                            category: "claude.splitbrain",
                            "Refused to save live credentials into expectedActive \(expectedActive.id.rawValue): refresh_token belongs to another managed account."
                        )
                    } else {
                        // Require `liveExp > storedExp` (or `storedExp == nil`) before overwriting vault tokens.
                        let shouldSyncToken: Bool
                        if let storedClaude {
                            if let storedExp = storedClaude.expiresAt {
                                shouldSyncToken = liveCreds.expiresAt.map { $0 > storedExp } ?? false
                            } else {
                                shouldSyncToken = liveCreds.expiresAt != nil
                                    || liveCreds.accessToken != storedClaude.accessToken
                                    || (!liveCreds.refreshToken.isEmpty && liveCreds.refreshToken != storedClaude.refreshToken)
                            }
                        } else {
                            shouldSyncToken = true
                        }

                        let snapshotChanged = liveOAuthAccountSnapshotJSON != nil
                            && liveOAuthAccountSnapshotJSON != storedClaude?.oauthAccountSnapshotJSON
                        let siblingsChanged = liveCreds.rawRootSiblingsJSON != nil
                            && liveCreds.rawRootSiblingsJSON != storedClaude?.rawRootSiblingsJSON

                        if shouldSyncToken || snapshotChanged || siblingsChanged {
                            let credsToWrite: ClaudeOAuthCredentials
                            if shouldSyncToken {
                                var merged = liveCreds
                                if let liveOAuthAccountSnapshotJSON {
                                    merged.oauthAccountSnapshotJSON = liveOAuthAccountSnapshotJSON
                                } else if merged.oauthAccountSnapshotJSON == nil {
                                    merged.oauthAccountSnapshotJSON = storedClaude?.oauthAccountSnapshotJSON
                                }
                                if merged.rawRootSiblingsJSON == nil {
                                    merged.rawRootSiblingsJSON = storedClaude?.rawRootSiblingsJSON
                                }
                                credsToWrite = merged
                            } else if var existing = storedClaude {
                                if let liveOAuthAccountSnapshotJSON {
                                    existing.oauthAccountSnapshotJSON = liveOAuthAccountSnapshotJSON
                                }
                                if let liveSiblings = liveCreds.rawRootSiblingsJSON {
                                    existing.rawRootSiblingsJSON = liveSiblings
                                }
                                credsToWrite = existing
                            } else {
                                var merged = liveCreds
                                merged.oauthAccountSnapshotJSON = liveOAuthAccountSnapshotJSON
                                credsToWrite = merged
                            }
                            try await keychain.writeCredentials(.claude(credsToWrite), slotID: expectedActive.credentialSlotID)
                            if shouldSyncToken {
                                updatedAccount.tokenExpiresAt = liveCreds.expiresAt ?? updatedAccount.tokenExpiresAt
                                updatedAccount.lastRefreshedAt = now
                            }
                            updatedAccount.updatedAt = now
                            credentialsChanged = true
                        }
                    }
                }

                if credentialsChanged || !recordedFingerprints.isEmpty {
                    let refreshedFingerprints = computeCurrentFingerprints(
                        configURL: targetConfigURL,
                        liveKeychainData: liveKeychainData,
                        recordedAccountKey: updatedAccount.deduplicationKey
                    )
                    return .sameAccountRefreshed(
                        updatedAccount: updatedAccount,
                        liveFileFingerprints: refreshedFingerprints
                    )
                }

                return .unchanged
            }
        }

        // External writer switched to a different account (or expectedActive was nil).
        var matchedKnown = liveOAuthAccount.flatMap { liveAccount in
            knownAccounts.first { $0.provider == .claude && matchesAccount(liveAccount, account: $0) }
        }
        if matchedKnown == nil, let liveCreds,
           let embedded = ClaudePayloadCodec.parseEmbeddedAccountMetadata(from: liveCreds)
        {
            matchedKnown = knownAccounts.first { $0.provider == .claude && matchesAccount(embedded, account: $0) }
        }
        if matchedKnown == nil, let liveCreds, !liveCreds.refreshToken.isEmpty {
            for candidate in knownAccounts where candidate.provider == .claude {
                if case let .claude(storedCandidate) = try? await keychain.readCredentials(slotID: candidate.credentialSlotID),
                   !storedCandidate.refreshToken.isEmpty,
                   storedCandidate.refreshToken == liveCreds.refreshToken
                {
                    matchedKnown = candidate
                    break
                }
            }
        }

        let externalLabel = liveOAuthAccount?.displayName
            ?? liveOAuthAccount?.emailAddress
            ?? liveOAuthAccount?.accountUUID
            ?? matchedKnown?.label

        let updatedFingerprints = computeCurrentFingerprints(
            configURL: targetConfigURL,
            liveKeychainData: liveKeychainData,
            recordedAccountKey: matchedKnown?.deduplicationKey
        )

        logger.warning(
            category: "claude.splitbrain",
            "Detected external Claude live credential switch (matchedKnown: \(matchedKnown?.id.rawValue ?? "none"))."
        )

        return .switchedExternally(
            matchingAccountID: matchedKnown?.id,
            externalLabel: externalLabel,
            liveFileFingerprints: updatedFingerprints
        )
    }

    // MARK: - Private Helpers

    private var claudeDirURL: URL {
        homeDirectory.appendingPathComponent(".claude", isDirectory: true)
    }

    private var credentialsFileURL: URL {
        claudeDirURL.appendingPathComponent(".credentials.json", isDirectory: false)
    }

    private var claudeJSONURL: URL {
        homeDirectory.appendingPathComponent(".claude.json", isDirectory: false)
    }

    private var claudeFallbackConfigURL: URL {
        claudeDirURL.appendingPathComponent(".config.json", isDirectory: false)
    }

    private var activeClaudeConfigURL: URL {
        if Self.isRegularNonEmptyFile(claudeFallbackConfigURL),
           let data = try? atomicFileStore.readDataIfExists(at: claudeFallbackConfigURL),
           ClaudePayloadCodec.hasOAuthAccountObject(in: data)
        {
            return claudeFallbackConfigURL
        }
        if Self.pathExists(claudeJSONURL) {
            return claudeJSONURL
        }
        if Self.isRegularNonEmptyFile(claudeFallbackConfigURL) {
            return claudeFallbackConfigURL
        }
        return claudeJSONURL
    }

    private var keychainFingerprintKey: String {
        "keychain:\(TurnaKeychainConstants.claudeSharedService):\(macOSUsername)"
    }

    private func validateProvider(_ account: AccountProfile) throws {
        guard account.provider == .claude else {
            throw ProviderAdapterError.mismatchedProvider(expected: .claude, actual: account.provider)
        }
    }

    private func requireClaudeCredentials(for account: AccountProfile) async throws -> ClaudeOAuthCredentials {
        guard let stored = try await keychain.readCredentials(slotID: account.credentialSlotID) else {
            throw ProviderAdapterError.missingCredentials(account.id)
        }
        guard case let .claude(credentials) = stored else {
            throw ProviderAdapterError.missingCredentials(account.id)
        }
        return credentials
    }

    private func pruneUsageTimestamps(for accountID: AccountID, now: Date) {
        guard var timestamps = usageRequestTimestamps[accountID] else {
            return
        }
        let cutoff = now.addingTimeInterval(-ClaudeAdapterConstants.budgetWindowSeconds)
        timestamps.removeAll { $0 <= cutoff }
        if timestamps.isEmpty {
            usageRequestTimestamps.removeValue(forKey: accountID)
        } else {
            usageRequestTimestamps[accountID] = timestamps
        }
    }

    private static func isInferenceOnlySetupToken(_ credentials: ClaudeOAuthCredentials) -> Bool {
        credentials.refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && credentials.scopes == ["user:inference"]
    }

    private nonisolated static func isCaptivePortalHTMLResponse(_ response: HTTPResponse) -> Bool {
        if let contentType = response.headerValue(for: "Content-Type")?.lowercased(),
           contentType.contains("text/html")
        {
            return true
        }
        guard !response.body.isEmpty else {
            return false
        }
        var prefix = String(decoding: response.body.prefix(256), as: UTF8.self)
        if prefix.hasPrefix("\u{FEFF}") {
            prefix.removeFirst()
        }
        let trimmedLower = prefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmedLower.hasPrefix("<!doctype html") || trimmedLower.hasPrefix("<html")
    }

    private nonisolated static func isHaikuModelNotFound(statusCode: Int, body: Data) -> Bool {
        if statusCode == 404 {
            return true
        }
        guard statusCode == 400 else {
            return false
        }
        let parsed = ClaudePayloadCodec.parseOAuthErrorBody(body)
        let codes = [
            parsed.topLevelError,
            parsed.errorType,
            parsed.errorCode,
            parsed.detailsErrorCode,
        ].compactMap { $0?.lowercased() }
        if codes.contains(where: { $0 == "not_found_error" || $0 == "model_not_found" }) {
            return true
        }
        if let message = parsed.message?.lowercased() {
            if message.contains("not_found_error") || message.contains("model_not_found") {
                return true
            }
            if message.contains("model") && (
                message.contains("not found")
                    || message.contains("does not exist")
                    || message.contains("unsupported")
                    || message.contains("invalid")
                    || message.contains("unknown")
                    || message.contains("deprecated")
            ) {
                return true
            }
        }
        return false
    }

    private func shouldFallbackFromCedarEmber(
        statusCode: Int,
        body: Data,
        classifiedError: ProviderAdapterError
    ) -> Bool {
        if case .quarantinable = classifiedError {
            return false
        }
        if statusCode == 400 {
            return true
        }
        if statusCode == 403 {
            return !Self.isScopePermission403(body: body)
        }
        return false
    }

    private static func isScopePermission403(body: Data) -> Bool {
        let parsed = ClaudePayloadCodec.parseOAuthErrorBody(body)
        let codeFields = [
            parsed.topLevelError,
            parsed.errorCode,
            parsed.detailsErrorCode,
            parsed.errorType,
        ].compactMap { $0?.lowercased() }
        if codeFields.contains(where: { $0.contains("scope") }) {
            return true
        }
        if let msg = parsed.message?.lowercased(),
           msg.contains("user:profile")
               || msg.contains("scope")
               || msg.contains("oauth_not_allowed")
        {
            return true
        }
        return false
    }

    private func preRefreshIfNeededForFetch(
        account: AccountProfile,
        credentials: ClaudeOAuthCredentials,
        now: Date
    ) async throws -> ClaudeOAuthCredentials {
        guard !credentials.refreshToken.isEmpty else {
            return credentials
        }
        let effectiveExpiry = credentials.expiresAt ?? account.tokenExpiresAt
        // Only pre-refresh when already expired (`expiresAt <= now`);
        // otherwise try `/api/oauth/usage` first and refresh only on HTTP 401.
        guard let effectiveExpiry, effectiveExpiry <= now else {
            return credentials
        }
        _ = try await refreshCredentialsIfNeeded(
            for: account,
            isActive: account.health == .active,
            force: true,
            now: now
        )
        return try await requireClaudeCredentials(for: account)
    }

    private func recordProfileFailureBackoff(
        for accountID: AccountID,
        now: Date,
        minimumSeconds: TimeInterval = ClaudeAdapterConstants.profileFailureBackoffSeconds
    ) {
        let candidateUntil = now.addingTimeInterval(max(ClaudeAdapterConstants.profileFailureBackoffSeconds, minimumSeconds))
        if let existing = profileFailureBackoffUntil[accountID], existing > candidateUntil {
            return
        }
        profileFailureBackoffUntil[accountID] = candidateUntil
    }

    private func recordRateLimit(for accountID: AccountID, response: HTTPResponse, now: Date) -> TimeInterval {
        let nextCount = (rateLimitStates[accountID]?.consecutiveCount ?? 0) + 1
        let delay: TimeInterval

        if let retryAfterDelay = ClaudePayloadCodec.computeRetryAfterDelay(
            header: response.headerValue(for: "Retry-After"),
            now: now,
            enforce429Floors: true
        ) {
            delay = retryAfterDelay
        } else {
            let baseSequence: [TimeInterval] = [60.0, 120.0, 240.0, 480.0, 900.0]
            let rawBase: TimeInterval
            if nextCount <= baseSequence.count {
                rawBase = baseSequence[nextCount - 1]
            } else {
                rawBase = ClaudeAdapterConstants.maxRateLimitBackoffSeconds
            }
            let cappedBase = min(rawBase, ClaudeAdapterConstants.maxRateLimitBackoffSeconds)
            let positiveJitter = min(max(abs(jitterProvider()), 0.0), 0.10)
            delay = min(
                ClaudeAdapterConstants.maxRateLimitBackoffSeconds,
                cappedBase * (1.0 + positiveJitter)
            )
        }

        let backoffUntil = now.addingTimeInterval(delay)
        lastRateLimitedAt[accountID] = max(now, backoffUntil)
        rateLimitStates[accountID] = RateLimitState(
            consecutiveCount: nextCount,
            backoffUntil: backoffUntil
        )
        return delay
    }

    private func recordServerRetryAfterIfPresent(
        for accountID: AccountID,
        response: HTTPResponse,
        now: Date
    ) -> TimeInterval? {
        guard let delay = ClaudePayloadCodec.computeRetryAfterDelay(
            header: response.headerValue(for: "Retry-After"),
            now: now,
            enforce429Floors: false
        ) else {
            return nil
        }
        let nextCount = (rateLimitStates[accountID]?.consecutiveCount ?? 0) + 1
        rateLimitStates[accountID] = RateLimitState(
            consecutiveCount: nextCount,
            backoffUntil: now.addingTimeInterval(delay)
        )
        return delay
    }

    private func classifyAuthError(
        statusCode: Int,
        body: Data,
        context: String,
        allowBare401Quarantine: Bool = false
    ) -> ProviderAdapterError {
        let parsed = ClaudePayloadCodec.parseOAuthErrorBody(body)
        let topError = parsed.topLevelError?.lowercased()
        let detailsCode = parsed.detailsErrorCode?.lowercased()
        let nestedCode = parsed.errorCode?.lowercased()
        let nestedType = parsed.errorType?.lowercased()

        // Exact RFC 6749 `"invalid_client"` must never quarantine an account.
        if topError == "invalid_client" || detailsCode == "invalid_client" || nestedCode == "invalid_client" {
            return .transientNetwork(
                message: "Claude \(context) rejected with invalid_client (HTTP \(statusCode))."
            )
        }

        // Exact RFC 6749 `"invalid_grant"`.
        if topError == "invalid_grant" || detailsCode == "invalid_grant" || nestedCode == "invalid_grant" {
            return .quarantinable(
                reason: .invalidGrant,
                message: "Claude \(context) rejected with invalid_grant (HTTP \(statusCode))."
            )
        }

        // Exact HTTP 403 `oauth_not_allowed_for_organization`.
        if statusCode == 403 && (
            detailsCode == "oauth_not_allowed_for_organization"
                || topError == "oauth_not_allowed_for_organization"
                || nestedCode == "oauth_not_allowed_for_organization"
        ) {
            return .quarantinable(
                reason: .validationBlocked,
                message: "Claude \(context) blocked: oauth_not_allowed_for_organization (HTTP 403)."
            )
        }

        if topError == "token_revoked"
            || detailsCode == "token_revoked"
            || nestedCode == "token_revoked"
            || topError == "revoked"
            || detailsCode == "revoked"
            || nestedCode == "revoked"
        {
            return .quarantinable(
                reason: .revoked,
                message: "Claude \(context) token was revoked (HTTP \(statusCode))."
            )
        }

        if topError == "account_suspended"
            || detailsCode == "account_suspended"
            || nestedCode == "account_suspended"
            || nestedType == "account_suspended"
        {
            return .quarantinable(
                reason: .accountSuspended,
                message: "Claude account suspended (HTTP \(statusCode))."
            )
        }

        if statusCode == 401 {
            if allowBare401Quarantine {
                return .quarantinable(
                    reason: .invalidToken,
                    message: "Claude \(context) unauthorized (HTTP 401) with no refresh token."
                )
            }
            return .transientNetwork(
                message: "Claude \(context) returned HTTP 401 without permanent auth failure code."
            )
        }

        return .invalidResponse(
            message: "Claude \(context) failed with HTTP \(statusCode)."
        )
    }

    private func applyCachedProfile(_ cached: CachedProfileState, to account: AccountProfile) -> AccountProfile {
        var updated = account
        if let providerAccountID = cached.providerAccountID, !providerAccountID.isEmpty {
            updated.providerAccountID = providerAccountID
        }
        if let email = cached.email, !email.isEmpty {
            updated.email = email
        }
        if let displayName = cached.displayName, !displayName.isEmpty {
            let trimmedLabel = updated.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchesExistingEmail = account.email.map {
                trimmedLabel.caseInsensitiveCompare($0.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
            } ?? false
            let matchesUpdatedEmail = cached.email.map {
                trimmedLabel.caseInsensitiveCompare($0.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
            } ?? false
            if trimmedLabel.isEmpty || matchesExistingEmail || matchesUpdatedEmail {
                updated.label = displayName
            }
        }
        if let organizationID = cached.organizationID, !organizationID.isEmpty {
            updated.organizationID = organizationID
        }
        if let organizationName = cached.organizationName, !organizationName.isEmpty {
            updated.organizationName = organizationName
        }
        if cached.subscriptionTier != .unknown {
            updated.subscriptionTier = cached.subscriptionTier
        }
        if let rawTier = cached.rawTier, !rawTier.isEmpty {
            updated.rawTier = rawTier
        }
        if let plan = cached.plan, !plan.isEmpty {
            updated.plan = plan
        }
        updated.profileFetchedAt = cached.fetchedAt
        return updated
    }

    private func earliestRelevantResetDate(from snapshot: QuotaSnapshot) -> Date? {
        if snapshot.primaryWindow.remainingFraction <= 0.005, let reset = snapshot.primaryWindow.resetsAt {
            return reset
        }
        if let secondary = snapshot.secondaryWindow,
           secondary.remainingFraction <= 0.005,
           let reset = secondary.resetsAt
        {
            return reset
        }
        return snapshot.primaryWindow.resetsAt ?? snapshot.secondaryWindow?.resetsAt
    }

    private func matchesAccount(
        _ liveAccount: ClaudeOAuthAccountMetadata,
        account: AccountProfile
    ) -> Bool {
        if let liveUUID = ClaudePayloadCodec.nonEmptyString(liveAccount.accountUUID),
           let accountUUID = ClaudePayloadCodec.nonEmptyString(account.providerAccountID)
        {
            guard liveUUID.caseInsensitiveCompare(accountUUID) == .orderedSame else {
                return false
            }
            if let liveOrg = ClaudePayloadCodec.nonEmptyString(liveAccount.organizationUUID),
               let accountOrg = ClaudePayloadCodec.nonEmptyString(account.organizationID)
            {
                return liveOrg.caseInsensitiveCompare(accountOrg) == .orderedSame
            }
            return true
        }
        if let liveEmail = ClaudePayloadCodec.nonEmptyString(liveAccount.emailAddress)?.lowercased(),
           let accountEmail = ClaudePayloadCodec.nonEmptyString(account.email)?.lowercased()
        {
            guard liveEmail == accountEmail else {
                return false
            }
            if let liveOrg = ClaudePayloadCodec.nonEmptyString(liveAccount.organizationUUID),
               let accountOrg = ClaudePayloadCodec.nonEmptyString(account.organizationID)
            {
                return liveOrg.caseInsensitiveCompare(accountOrg) == .orderedSame
            }
            return true
        }
        return false
    }

    private func verifyLiveOwnershipAgreement(
        liveCreds: ClaudeOAuthCredentials,
        liveOAuthAccount: ClaudeOAuthAccountMetadata?,
        account: AccountProfile
    ) -> Bool {
        var confirmedIdentity = false

        if let liveOAuthAccount {
            guard matchesAccount(liveOAuthAccount, account: account) else {
                return false
            }
            confirmedIdentity = true
        }

        if let embedded = ClaudePayloadCodec.parseEmbeddedAccountMetadata(from: liveCreds) {
            if let liveOAuthAccount {
                if let embUUID = ClaudePayloadCodec.nonEmptyString(embedded.accountUUID),
                   let liveUUID = ClaudePayloadCodec.nonEmptyString(liveOAuthAccount.accountUUID),
                   embUUID.caseInsensitiveCompare(liveUUID) != .orderedSame
                {
                    return false
                }
                if let embOrg = ClaudePayloadCodec.nonEmptyString(embedded.organizationUUID),
                   let liveOrg = ClaudePayloadCodec.nonEmptyString(liveOAuthAccount.organizationUUID),
                   embOrg.caseInsensitiveCompare(liveOrg) != .orderedSame
                {
                    return false
                }
            }
            guard matchesAccount(embedded, account: account) else {
                return false
            }
            confirmedIdentity = true
        }

        return confirmedIdentity
    }

    private func isRefreshTokenOwnedByOtherAccount(
        _ refreshToken: String,
        excluding accountID: AccountID,
        knownAccounts: [AccountProfile]
    ) async -> Bool {
        guard !refreshToken.isEmpty else {
            return false
        }
        for other in knownAccounts where other.provider == .claude && other.id != accountID {
            if case let .claude(otherCreds) = try? await keychain.readCredentials(slotID: other.credentialSlotID),
               !otherCreds.refreshToken.isEmpty,
               otherCreds.refreshToken == refreshToken
            {
                return true
            }
        }
        return false
    }

    private func computeCurrentFingerprints(
        configURL: URL,
        liveKeychainData: Data?,
        recordedAccountKey: String?
    ) -> [String: FileFingerprint] {
        var result: [String: FileFingerprint] = [:]

        if let configData = try? atomicFileStore.readDataIfExists(at: configURL) {
            let semanticOAuth = ClaudePayloadCodec.extractOAuthAccountSnapshotJSON(from: configData) ?? "null"
            result[configURL.path] = FileFingerprint(
                path: configURL.path,
                mtimeNanoseconds: 0,
                sha256Hex: FileFingerprintHelper.sha256HexString(for: Data(semanticOAuth.utf8)),
                recordedAccountKey: recordedAccountKey
            )
        }

        if Self.pathExists(credentialsFileURL),
           let credsData = try? atomicFileStore.readDataIfExists(at: credentialsFileURL)
        {
            let semanticData = ClaudePayloadCodec.canonicalCredentialsFingerprintData(from: credsData) ?? credsData
            result[credentialsFileURL.path] = FileFingerprint(
                path: credentialsFileURL.path,
                mtimeNanoseconds: 0,
                sha256Hex: FileFingerprintHelper.sha256HexString(for: semanticData),
                recordedAccountKey: recordedAccountKey
            )
        }

        if let liveKeychainData {
            let semanticData = ClaudePayloadCodec.canonicalCredentialsFingerprintData(from: liveKeychainData) ?? liveKeychainData
            result[keychainFingerprintKey] = FileFingerprint(
                path: keychainFingerprintKey,
                mtimeNanoseconds: 0,
                sha256Hex: FileFingerprintHelper.sha256HexString(for: semanticData),
                recordedAccountKey: recordedAccountKey
            )
        }

        return result
    }

    private static func pathExists(_ url: URL) -> Bool {
        var st: Darwin.stat = .init()
        return stat(url.standardizedFileURL.path, &st) == 0
    }

    private static func isRegularNonEmptyFile(_ url: URL) -> Bool {
        var st: Darwin.stat = .init()
        guard stat(url.standardizedFileURL.path, &st) == 0 else {
            return false
        }
        let isRegular = (st.st_mode & S_IFMT) == S_IFREG
        return isRegular && st.st_size > 0
    }
}

// MARK: - Internal Shared Claude JSON Codec

internal struct ClaudeOAuthAccountMetadata: Equatable, Sendable {
    var accountUUID: String?
    var emailAddress: String?
    var organizationUUID: String?
    var organizationRole: String?
    var workspaceRole: String?
    var organizationName: String?
    var displayName: String?
}

internal struct ClaudeProfilePayload: Equatable, Sendable {
    var accountUUID: String?
    var email: String?
    var fullName: String?
    var displayName: String?
    var hasClaudeMax: Bool?
    var hasClaudePro: Bool?
    var organizationUUID: String?
    var organizationName: String?
    var organizationType: String?
    var billingType: String?
    var rateLimitTier: String?
    var planDisplayName: String?
    var subscriptionStatus: String? = nil
}

internal struct ClaudeTokenRefreshPayload: Equatable, Sendable {
    var accessToken: String
    var refreshToken: String?
    var expiresIn: TimeInterval?
    var scope: String?
    var refreshTokenExpiresIn: TimeInterval?
    var refreshTokenExpiresAt: Date?
    var embeddedProfile: ClaudeProfilePayload? = nil
}

internal struct ClaudeParsedAPIError: Equatable, Sendable {
    var topLevelError: String?
    var errorType: String?
    var errorCode: String?
    var detailsErrorCode: String?
    var message: String?
}

internal struct ClaudeConfigMergeOutcome: Sendable {
    var data: Data
    var removedPrimaryAPIKeyDigestPrefix: String?
}

internal enum ClaudePayloadCodec: Sendable {
    // MARK: Usage JSON Parsing

    private enum ParsedBucketResult {
        case window(QuotaWindow)
        case nullUtilization(resetsAt: Date?)
        case absent
        case malformed(String)
    }

    static func parseUsageSnapshot(
        data: Data,
        account: AccountProfile,
        credentials: ClaudeOAuthCredentials,
        observedAt: Date
    ) throws -> QuotaSnapshot {
        let jsonObject: Any
        do {
            jsonObject = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw ProviderAdapterError.invalidResponse(
                message: "Failed to decode Claude usage JSON: \(error.localizedDescription)"
            )
        }

        guard let root = jsonObject as? [String: Any] else {
            throw ProviderAdapterError.invalidResponse(
                message: "Expected JSON object from Claude usage endpoint."
            )
        }

        var malformedIssues: [String] = []

        let fiveHourResult = parseQuotaBucketResult(
            root["five_hour"],
            key: "five_hour",
            defaultWindowSeconds: 18_000
        )
        let sevenDayResult = parseQuotaBucketResult(
            root["seven_day"],
            key: "seven_day",
            defaultWindowSeconds: 604_800
        )

        let sevenDayWindow: QuotaWindow?
        switch sevenDayResult {
        case let .window(window):
            sevenDayWindow = window
        case .nullUtilization, .absent:
            sevenDayWindow = nil
        case let .malformed(reason):
            sevenDayWindow = nil
            malformedIssues.append(reason)
        }

        let primaryWindow: QuotaWindow
        let secondaryWindow: QuotaWindow?
        let hasValidFiveHour: Bool
        switch fiveHourResult {
        case let .window(window):
            primaryWindow = window
            secondaryWindow = sevenDayWindow
            hasValidFiveHour = true
        case let .nullUtilization(resetsAt):
            primaryWindow = QuotaWindow(utilization: 0.0, resetsAt: resetsAt, windowSeconds: 18_000)
            secondaryWindow = sevenDayWindow
            hasValidFiveHour = false
        case .absent:
            if let promotedSevenDay = sevenDayWindow {
                // Ultra weekly-only plans return `five_hour: null` (or absent) with `seven_day` present.
                primaryWindow = promotedSevenDay
                secondaryWindow = nil
            } else {
                primaryWindow = QuotaWindow(utilization: 0.0, resetsAt: nil, windowSeconds: 18_000)
                secondaryWindow = nil
            }
            hasValidFiveHour = false
        case let .malformed(reason):
            primaryWindow = QuotaWindow(utilization: 0.0, resetsAt: nil, windowSeconds: 18_000)
            secondaryWindow = sevenDayWindow
            hasValidFiveHour = false
            malformedIssues.append(reason)
        }

        let extraUsage = parseExtraUsage(root["extra_usage"])
        let resetCredits = parseResetCredits(root["cedar_ember"], observedAt: observedAt)

        let knownBucketOrder: [String] = [
            "seven_day_opus",
            "seven_day_sonnet",
            "seven_day_cowork",
            "seven_day_routines",
            "seven_day_claude_routines",
            "seven_day_oauth_apps",
        ]
        let reservedKeys: Set<String> = [
            "five_hour",
            "seven_day",
            "extra_usage",
            "limits",
            "seven_day_breakdown",
            "cedar_ember",
            "iguana_necktie",
        ]

        var buckets: [ModelQuotaBucket] = []
        var seenBucketIDs: Set<String> = []
        for (key, value) in root {
            if reservedKeys.contains(key) {
                continue
            }
            let defaultSeconds: Int?
            let isWindowPrefixedKey = key.hasPrefix("seven_day") || key.hasPrefix("five_hour")
            if key.hasPrefix("seven_day") {
                defaultSeconds = 604_800
            } else if key.hasPrefix("five_hour") {
                defaultSeconds = 18_000
            } else {
                defaultSeconds = nil
            }

            let bucketResult = parseQuotaBucketResult(value, key: key, defaultWindowSeconds: defaultSeconds)
            switch bucketResult {
            case let .window(window):
                if seenBucketIDs.insert(key).inserted {
                    buckets.append(
                        ModelQuotaBucket(
                            bucketID: key,
                            displayName: displayNameForBucket(key),
                            window: window
                        )
                    )
                }
            case .nullUtilization, .absent:
                break
            case let .malformed(reason):
                if isWindowPrefixedKey || (value as? [String: Any])?["utilization"] != nil {
                    malformedIssues.append(reason)
                }
            }
        }

        // Parse `root["limits"]` (`weekly_scoped` model buckets with `percent` and `scope.model.display_name`).
        if let rawLimits = root["limits"], !(rawLimits is NSNull) {
            if let limitsArray = rawLimits as? [Any] {
                for (index, rawEntry) in limitsArray.enumerated() {
                    guard let entry = rawEntry as? [String: Any] else {
                        malformedIssues.append("limits[\(index)] is not a JSON object")
                        continue
                    }
                    let limitType = (
                        nonEmptyString(entry["type"])
                            ?? nonEmptyString(entry["limit_type"])
                            ?? nonEmptyString(entry["kind"])
                    )?.lowercased()
                    guard limitType == "weekly_scoped" else {
                        continue
                    }

                    let scopeDict = entry["scope"] as? [String: Any]
                    if let rawGroup = nonEmptyString(entry["group"]) ?? nonEmptyString(scopeDict?["group"]),
                       rawGroup.lowercased() != "weekly"
                    {
                        continue
                    }

                    let rawPercent = entry["percent"] ?? entry["utilization"]
                    if rawPercent == nil || rawPercent is NSNull {
                        continue
                    }
                    guard let percent = numericDouble(rawPercent), percent >= 0.0 else {
                        malformedIssues.append("limits[\(index)] has invalid percent")
                        continue
                    }

                    let modelDict = scopeDict?["model"] as? [String: Any]
                    let modelDisplayName = nonEmptyString(modelDict?["display_name"])
                        ?? nonEmptyString(modelDict?["name"])
                    let modelID = nonEmptyString(modelDict?["id"])
                        ?? nonEmptyString(modelDict?["slug"])
                        ?? nonEmptyString(entry["id"])

                    let lowerModelID = modelID?.lowercased()
                    let lowerDisplayName = modelDisplayName?.lowercased()
                    if lowerModelID == "all-models"
                        || lowerModelID == "all_models"
                        || lowerModelID == "all models"
                        || lowerDisplayName == "all models"
                        || lowerDisplayName == "all-models"
                        || lowerDisplayName == "all_models"
                    {
                        continue
                    }

                    guard let rawLabel = modelDisplayName ?? modelID else {
                        continue
                    }

                    let slugBase = modelID ?? rawLabel
                    let bucketID = "weekly_scoped_\(slugifyBucketID(slugBase))"
                    guard seenBucketIDs.insert(bucketID).inserted else {
                        continue
                    }

                    let displayName = rawLabel.lowercased().contains("(7d)")
                        ? rawLabel
                        : "\(rawLabel) (7d)"
                    let resetsAt = (entry["resets_at"] as? String).flatMap(parseISO8601Date)

                    buckets.append(
                        ModelQuotaBucket(
                            bucketID: bucketID,
                            displayName: displayName,
                            window: QuotaWindow(
                                utilization: percent / 100.0,
                                resetsAt: resetsAt,
                                windowSeconds: 604_800
                            )
                        )
                    )
                }
            } else {
                malformedIssues.append("limits is not a JSON array")
            }
        }

        // Reject completely empty/unparseable usage responses so they never masquerade as 0% used.
        let hasValidWindow = hasValidFiveHour || sevenDayWindow != nil
        guard hasValidWindow || !buckets.isEmpty || extraUsage != nil else {
            let detail = malformedIssues.isEmpty
                ? "Claude usage response contained no valid windows, model buckets, or extra_usage."
                : "Claude usage response contained no valid quota data (\(malformedIssues.joined(separator: "; ")))."
            throw ProviderAdapterError.invalidResponse(message: detail)
        }

        buckets.sort { lhs, rhs in
            let lKnown = knownBucketOrder.firstIndex(of: lhs.bucketID)
            let rKnown = knownBucketOrder.firstIndex(of: rhs.bucketID)
            switch (lKnown, rKnown) {
            case let (l?, r?):
                return l < r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.bucketID < rhs.bucketID
            }
        }

        let partialError: String? = malformedIssues.isEmpty
            ? nil
            : malformedIssues.joined(separator: "; ")

        let tier: SubscriptionTier
        if account.subscriptionTier != .unknown {
            tier = account.subscriptionTier
        } else {
            tier = inferSubscriptionTier(
                subscriptionType: credentials.subscriptionType,
                rateLimitTier: credentials.rateLimitTier,
                organizationType: account.plan,
                hasClaudeMax: nil,
                hasClaudePro: nil
            )
        }

        return QuotaSnapshot(
            accountID: account.id,
            provider: .claude,
            fetchedAt: observedAt,
            primaryWindow: primaryWindow,
            secondaryWindow: secondaryWindow,
            modelBuckets: buckets,
            tier: tier,
            rawTier: account.rawTier ?? credentials.rateLimitTier ?? credentials.subscriptionType,
            resetCredits: resetCredits,
            extraUsage: extraUsage,
            source: .oauthUsageAPI,
            partialError: partialError
        )
    }

    private static func parseQuotaBucketResult(
        _ rawValue: Any?,
        key: String,
        defaultWindowSeconds: Int?
    ) -> ParsedBucketResult {
        guard let rawValue, !(rawValue is NSNull) else {
            return .absent
        }
        guard let dict = rawValue as? [String: Any] else {
            return .malformed("\(key) bucket is not a JSON object")
        }
        let resetsAt = (dict["resets_at"] as? String).flatMap(parseISO8601Date)
        let rawUtil = dict["utilization"]
        if rawUtil == nil || rawUtil is NSNull {
            return .nullUtilization(resetsAt: resetsAt)
        }
        guard let utilizationPercent = numericDouble(rawUtil), utilizationPercent >= 0.0 else {
            return .malformed("\(key) bucket has invalid utilization")
        }
        return .window(
            QuotaWindow(
                utilization: utilizationPercent / 100.0,
                resetsAt: resetsAt,
                windowSeconds: defaultWindowSeconds
            )
        )
    }

    private static func parseResetCredits(_ rawValue: Any?, observedAt: Date) -> ResetCreditsInfo? {
        guard let dict = rawValue as? [String: Any] else {
            return nil
        }

        let eligibleBool = strictBool(dict["eligible"])
            ?? strictBool(dict["auto_consume_eligible"])
            ?? strictBool(dict["is_eligible"])
        let rawGrants = dict["grants"] as? [Any]
        let explicitCount = numericDouble(dict["available_count"] ?? dict["remaining"] ?? dict["count"])

        guard eligibleBool != nil || rawGrants != nil || explicitCount != nil else {
            return nil
        }

        var availableGrants: [(id: String?, expiresAt: Date?)] = []
        var lastConsumedAt = parseFlexibleExpiry(dict["last_consumed_at"])

        if let rawGrants {
            for item in rawGrants {
                guard let grant = item as? [String: Any] else {
                    continue
                }
                let grantID = nonEmptyString(grant["id"])
                    ?? nonEmptyString(grant["grant_id"])
                    ?? nonEmptyString(grant["credit_id"])
                let expiresAt = parseFlexibleExpiry(
                    grant["expires_at"] ?? grant["expiration"] ?? grant["valid_until"]
                )
                let consumedAt = parseFlexibleExpiry(
                    grant["consumed_at"] ?? grant["used_at"] ?? grant["redeemed_at"]
                )
                if let consumedAt {
                    if let existingLast = lastConsumedAt {
                        if consumedAt > existingLast { lastConsumedAt = consumedAt }
                    } else {
                        lastConsumedAt = consumedAt
                    }
                }

                let status = nonEmptyString(grant["status"])?.lowercased()
                let isConsumedFlag = strictBool(grant["consumed"])
                    ?? strictBool(grant["is_consumed"])
                    ?? strictBool(grant["used"])
                let isConsumed = consumedAt != nil
                    || isConsumedFlag == true
                    || status == "consumed"
                    || status == "used"
                    || status == "redeemed"
                let isExpired = status == "expired"
                    || (expiresAt.map { $0 <= observedAt } ?? false)
                let isAvailableStatus = status == nil
                    || status == "available"
                    || status == "active"
                    || status == "unused"
                    || status == "valid"

                if !isConsumed && !isExpired && isAvailableStatus {
                    availableGrants.append((id: grantID, expiresAt: expiresAt))
                }
            }
        }

        let sortedAvailable = availableGrants.sorted { lhs, rhs in
            let lDate = lhs.expiresAt ?? .distantFuture
            let rDate = rhs.expiresAt ?? .distantFuture
            if lDate != rDate {
                return lDate < rDate
            }
            return (lhs.id ?? "") < (rhs.id ?? "")
        }

        let availableCount: Int
        if rawGrants != nil {
            availableCount = sortedAvailable.count
        } else if let explicitCount {
            availableCount = max(0, Int(explicitCount))
        } else {
            availableCount = 0
        }

        let nextExpiresAt = sortedAvailable.first?.expiresAt
            ?? parseFlexibleExpiry(dict["expires_at"])
        let nextCreditID = sortedAvailable.first?.id
            ?? nonEmptyString(dict["next_credit_id"])
            ?? nonEmptyString(dict["credit_id"])

        return ResetCreditsInfo(
            availableCount: availableCount,
            expiresAt: nextExpiresAt,
            lastConsumedAt: lastConsumedAt,
            autoConsumeEligible: eligibleBool ?? false,
            nextCreditID: nextCreditID
        )
    }

    private static func parseExtraUsage(_ rawValue: Any?) -> ExtraUsageInfo? {
        guard let dict = rawValue as? [String: Any] else {
            return nil
        }
        guard strictBool(dict["is_enabled"]) == true else {
            return nil
        }
        guard let rawUsedCredits = numericDouble(dict["used_credits"]),
              rawUsedCredits >= 0.0,
              let rawMonthlyLimit = numericDouble(dict["monthly_limit"]),
              rawMonthlyLimit >= 0.0
        else {
            return nil
        }
        let usedPercent: Double
        if let rawUtil = dict["utilization"], !(rawUtil is NSNull) {
            guard let parsedUtil = numericDouble(rawUtil), parsedUtil >= 0.0 else {
                return nil
            }
            usedPercent = parsedUtil
        } else {
            usedPercent = rawMonthlyLimit > 0.0 ? (rawUsedCredits / rawMonthlyLimit) * 100.0 : 0.0
        }
        let currency = nonEmptyString(dict["currency"]) ?? "USD"
        let resetsAt = (dict["resets_at"] as? String).flatMap(parseISO8601Date)

        return ExtraUsageInfo(
            isEnabled: true,
            usedCredits: rawUsedCredits / 100.0,
            monthlyLimit: rawMonthlyLimit / 100.0,
            usedPercent: usedPercent,
            currency: currency,
            resetsAt: resetsAt
        )
    }

    private static func displayNameForBucket(_ key: String) -> String {
        switch key {
        case "seven_day_opus":
            return "Opus (7d)"
        case "seven_day_sonnet":
            return "Sonnet (7d)"
        case "seven_day_oauth_apps":
            return "OAuth Apps (7d)"
        case "seven_day_cowork":
            return "Cowork (7d)"
        case "seven_day_routines", "seven_day_claude_routines":
            return "Routines (7d)"
        default:
            return key
                .split(separator: "_")
                .map { segment in
                    let lower = segment.lowercased()
                    return lower.prefix(1).uppercased() + lower.dropFirst()
                }
                .joined(separator: " ")
        }
    }

    private static func slugifyBucketID(_ value: String) -> String {
        var result = ""
        var previousWasUnderscore = false
        for scalar in value.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                result.unicodeScalars.append(scalar)
                previousWasUnderscore = false
            } else if !previousWasUnderscore && !result.isEmpty {
                result.append("_")
                previousWasUnderscore = true
            }
        }
        while result.hasSuffix("_") {
            result.removeLast()
        }
        return result.isEmpty ? "model" : result
    }

    // MARK: Haiku Unified Header Parsing

    static func parseHaikuHeaderSnapshot(
        response: HTTPResponse,
        account: AccountProfile,
        credentials: ClaudeOAuthCredentials,
        observedAt: Date
    ) -> QuotaSnapshot? {
        var fiveHourUtil = parseHeaderUtilization(
            response.headerValue(for: "anthropic-ratelimit-unified-5h-utilization")
        )
        var fiveHourReset = parseHeaderTimestamp(
            response.headerValue(for: "anthropic-ratelimit-unified-5h-reset")
        )
        var sevenDayUtil = parseHeaderUtilization(
            response.headerValue(for: "anthropic-ratelimit-unified-7d-utilization")
        )
        var sevenDayReset = parseHeaderTimestamp(
            response.headerValue(for: "anthropic-ratelimit-unified-7d-reset")
        )

        let unifiedStatus = response.headerValue(for: "anthropic-ratelimit-unified-status")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let unifiedReset = parseHeaderTimestamp(
            response.headerValue(for: "anthropic-ratelimit-unified-reset")
        )
        let representativeClaim = response.headerValue(for: "anthropic-ratelimit-unified-representative-claim")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        let isSevenDayOverageIncluded = representativeClaim == "seven_day_overage_included"
        let isSevenDayClaim = !isSevenDayOverageIncluded
            && (representativeClaim.map { $0.contains("7d") || $0.contains("seven_day") } ?? false)

        if unifiedStatus == "rejected" {
            if isSevenDayOverageIncluded {
                // Do not mark 7d exhausted on `seven_day_overage_included`; preserve actual header values.
                if sevenDayUtil != nil && sevenDayReset == nil {
                    sevenDayReset = unifiedReset
                }
            } else if isSevenDayClaim {
                sevenDayUtil = 1.0
                if sevenDayReset == nil {
                    sevenDayReset = unifiedReset
                }
            } else {
                fiveHourUtil = 1.0
                if fiveHourReset == nil {
                    fiveHourReset = unifiedReset
                }
            }
        } else if fiveHourUtil != nil && fiveHourReset == nil && !isSevenDayClaim && !isSevenDayOverageIncluded {
            fiveHourReset = unifiedReset
        } else if sevenDayUtil != nil && sevenDayReset == nil && (isSevenDayClaim || isSevenDayOverageIncluded) {
            sevenDayReset = unifiedReset
        }

        guard fiveHourUtil != nil || sevenDayUtil != nil else {
            return nil
        }

        let primaryWindow: QuotaWindow
        let secondaryWindow: QuotaWindow?
        if let fiveHourUtil {
            primaryWindow = QuotaWindow(
                utilization: fiveHourUtil,
                resetsAt: fiveHourReset,
                windowSeconds: 18_000
            )
            secondaryWindow = sevenDayUtil.map {
                QuotaWindow(utilization: $0, resetsAt: sevenDayReset, windowSeconds: 604_800)
            }
        } else if unifiedStatus == "rejected" && isSevenDayClaim {
            primaryWindow = QuotaWindow(
                utilization: 0.0,
                resetsAt: fiveHourReset,
                windowSeconds: 18_000
            )
            secondaryWindow = QuotaWindow(
                utilization: sevenDayUtil ?? 1.0,
                resetsAt: sevenDayReset,
                windowSeconds: 604_800
            )
        } else {
            primaryWindow = QuotaWindow(
                utilization: sevenDayUtil ?? 0.0,
                resetsAt: sevenDayReset,
                windowSeconds: 604_800
            )
            secondaryWindow = nil
        }

        let tier: SubscriptionTier
        if account.subscriptionTier != .unknown {
            tier = account.subscriptionTier
        } else {
            tier = inferSubscriptionTier(
                subscriptionType: credentials.subscriptionType,
                rateLimitTier: credentials.rateLimitTier,
                organizationType: account.plan,
                hasClaudeMax: nil,
                hasClaudePro: nil
            )
        }

        return QuotaSnapshot(
            accountID: account.id,
            provider: .claude,
            fetchedAt: observedAt,
            primaryWindow: primaryWindow,
            secondaryWindow: secondaryWindow,
            modelBuckets: [],
            tier: tier,
            rawTier: account.rawTier ?? credentials.rateLimitTier ?? credentials.subscriptionType,
            resetCredits: nil,
            extraUsage: nil,
            source: .haikuHeaderProbe,
            partialError: nil
        )
    }

    private static func parseHeaderUtilization(_ raw: String?) -> Double? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let value = Double(trimmed),
              value.isFinite,
              value >= 0.0
        else {
            return nil
        }
        // Anthropic unified headers are fractions (0.0...1.0+ when in overage); clamp directly without dividing by 100.
        return min(max(value, 0.0), 1.0)
    }

    private static func parseHeaderTimestamp(_ raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return nil
        }
        if let numeric = Double(trimmed), numeric.isFinite {
            if numeric > 1_000_000_000_000 {
                return Date(timeIntervalSince1970: numeric / 1000.0)
            }
            return Date(timeIntervalSince1970: numeric)
        }
        return parseISO8601Date(trimmed)
    }

    // MARK: Profile & OAuth Token Parsing

    static func parseProfileResponse(data: Data) throws -> ClaudeProfilePayload {
        let jsonObject: Any
        do {
            jsonObject = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw ProviderAdapterError.invalidResponse(
                message: "Failed to decode Claude profile JSON: \(error.localizedDescription)"
            )
        }

        guard let root = jsonObject as? [String: Any] else {
            throw ProviderAdapterError.invalidResponse(
                message: "Expected JSON object from Claude profile endpoint."
            )
        }

        let accountDict = root["account"] as? [String: Any]
        let orgDict = root["organization"] as? [String: Any]

        return ClaudeProfilePayload(
            accountUUID: nonEmptyString(accountDict?["uuid"]),
            email: nonEmptyString(accountDict?["email"]) ?? nonEmptyString(accountDict?["email_address"]),
            fullName: nonEmptyString(accountDict?["full_name"]),
            displayName: nonEmptyString(accountDict?["display_name"]),
            hasClaudeMax: strictBool(accountDict?["has_claude_max"]),
            hasClaudePro: strictBool(accountDict?["has_claude_pro"]),
            organizationUUID: nonEmptyString(orgDict?["uuid"]),
            organizationName: nonEmptyString(orgDict?["name"]),
            organizationType: nonEmptyString(orgDict?["organization_type"]),
            billingType: nonEmptyString(orgDict?["billing_type"]),
            rateLimitTier: nonEmptyString(orgDict?["rate_limit_tier"]),
            planDisplayName: nonEmptyString(orgDict?["plan_display_name"]),
            subscriptionStatus: nonEmptyString(orgDict?["subscription_status"])
                ?? nonEmptyString(orgDict?["subscriptionStatus"])
                ?? nonEmptyString(accountDict?["subscription_status"])
                ?? nonEmptyString(root["subscription_status"])
        )
    }

    static func parseTokenRefreshResponse(data: Data) throws -> ClaudeTokenRefreshPayload {
        let jsonObject: Any
        do {
            jsonObject = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw ProviderAdapterError.invalidResponse(
                message: "Failed to decode Claude token refresh JSON: \(error.localizedDescription)"
            )
        }

        guard let root = jsonObject as? [String: Any],
              let accessToken = nonEmptyString(root["access_token"])
        else {
            throw ProviderAdapterError.invalidResponse(
                message: "Claude token refresh response missing access_token."
            )
        }

        return ClaudeTokenRefreshPayload(
            accessToken: accessToken,
            refreshToken: nonEmptyString(root["refresh_token"]),
            expiresIn: numericDouble(root["expires_in"]),
            scope: nonEmptyString(root["scope"]),
            refreshTokenExpiresIn: numericDouble(root["refresh_token_expires_in"]),
            refreshTokenExpiresAt: parseFlexibleExpiry(root["refresh_token_expires_at"]),
            embeddedProfile: parseOptionalEmbeddedProfile(from: root)
        )
    }

    private static func parseOptionalEmbeddedProfile(from root: [String: Any]) -> ClaudeProfilePayload? {
        let accountDict = root["account"] as? [String: Any]
        let orgDict = root["organization"] as? [String: Any]
        guard accountDict != nil || orgDict != nil else {
            return nil
        }

        let payload = ClaudeProfilePayload(
            accountUUID: nonEmptyString(accountDict?["uuid"])
                ?? nonEmptyString(accountDict?["account_uuid"])
                ?? nonEmptyString(accountDict?["accountUuid"]),
            email: nonEmptyString(accountDict?["email"])
                ?? nonEmptyString(accountDict?["email_address"])
                ?? nonEmptyString(accountDict?["emailAddress"]),
            fullName: nonEmptyString(accountDict?["full_name"])
                ?? nonEmptyString(accountDict?["fullName"]),
            displayName: nonEmptyString(accountDict?["display_name"])
                ?? nonEmptyString(accountDict?["displayName"]),
            hasClaudeMax: strictBool(accountDict?["has_claude_max"])
                ?? strictBool(accountDict?["hasClaudeMax"]),
            hasClaudePro: strictBool(accountDict?["has_claude_pro"])
                ?? strictBool(accountDict?["hasClaudePro"]),
            organizationUUID: nonEmptyString(orgDict?["uuid"])
                ?? nonEmptyString(orgDict?["organization_uuid"])
                ?? nonEmptyString(orgDict?["organizationUuid"]),
            organizationName: nonEmptyString(orgDict?["name"])
                ?? nonEmptyString(orgDict?["organization_name"])
                ?? nonEmptyString(orgDict?["organizationName"]),
            organizationType: nonEmptyString(orgDict?["organization_type"])
                ?? nonEmptyString(orgDict?["organizationType"]),
            billingType: nonEmptyString(orgDict?["billing_type"])
                ?? nonEmptyString(orgDict?["billingType"]),
            rateLimitTier: nonEmptyString(orgDict?["rate_limit_tier"])
                ?? nonEmptyString(orgDict?["rateLimitTier"])
                ?? nonEmptyString(root["rate_limit_tier"])
                ?? nonEmptyString(root["rateLimitTier"]),
            planDisplayName: nonEmptyString(orgDict?["plan_display_name"])
                ?? nonEmptyString(orgDict?["planDisplayName"]),
            subscriptionStatus: nonEmptyString(orgDict?["subscription_status"])
                ?? nonEmptyString(orgDict?["subscriptionStatus"])
                ?? nonEmptyString(accountDict?["subscription_status"])
                ?? nonEmptyString(root["subscription_status"])
        )

        let hasAnyField = payload.accountUUID != nil
            || payload.email != nil
            || payload.fullName != nil
            || payload.displayName != nil
            || payload.hasClaudeMax != nil
            || payload.hasClaudePro != nil
            || payload.organizationUUID != nil
            || payload.organizationName != nil
            || payload.organizationType != nil
            || payload.billingType != nil
            || payload.rateLimitTier != nil
            || payload.planDisplayName != nil
            || payload.subscriptionStatus != nil

        return hasAnyField ? payload : nil
    }

    static func parseOAuthErrorBody(_ data: Data) -> ClaudeParsedAPIError {
        guard let root = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] else {
            let raw = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return ClaudeParsedAPIError(message: raw.isEmpty ? nil : raw)
        }
        if let errorDict = root["error"] as? [String: Any] {
            let detailsDict = errorDict["details"] as? [String: Any]
            return ClaudeParsedAPIError(
                topLevelError: nil,
                errorType: nonEmptyString(errorDict["type"]),
                errorCode: nonEmptyString(errorDict["code"]),
                detailsErrorCode: nonEmptyString(detailsDict?["error_code"]),
                message: nonEmptyString(errorDict["message"])
            )
        }
        let detailsDict = root["details"] as? [String: Any]
        return ClaudeParsedAPIError(
            topLevelError: nonEmptyString(root["error"]),
            errorType: nonEmptyString(root["type"]),
            errorCode: nonEmptyString(root["error_code"]) ?? nonEmptyString(root["code"]),
            detailsErrorCode: nonEmptyString(detailsDict?["error_code"]),
            message: nonEmptyString(root["error_description"]) ?? nonEmptyString(root["message"])
        )
    }

    // MARK: Live Keychain & `~/.claude.json` Codecs

    static func parseClaudeCredentials(from data: Data) -> ClaudeOAuthCredentials? {
        guard let root = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] else {
            return nil
        }

        let rootKind = (
            nonEmptyString(root["kind"])
                ?? nonEmptyString(root["type"])
                ?? nonEmptyString(root["authType"])
                ?? nonEmptyString(root["auth_type"])
        )?.lowercased()
        if rootKind == "api_key" || rootKind == "apikey" {
            return nil
        }

        let oauthDict: [String: Any]
        let isWrappedRoot: Bool
        if let nested = root["claudeAiOauth"] as? [String: Any] {
            oauthDict = nested
            isWrappedRoot = true
        } else if root["accessToken"] != nil || root["access_token"] != nil {
            oauthDict = root
            isWrappedRoot = false
        } else {
            return nil
        }

        guard let accessToken = nonEmptyString(oauthDict["accessToken"]) ?? nonEmptyString(oauthDict["access_token"]),
              !accessToken.hasPrefix("sk-ant-api")
        else {
            return nil
        }

        let refreshToken = nonEmptyString(oauthDict["refreshToken"])
            ?? nonEmptyString(oauthDict["refresh_token"])
            ?? ""

        let expiresAt = parseFlexibleExpiry(oauthDict["expiresAt"] ?? oauthDict["expires_at"])
        let refreshTokenExpiresAt = parseFlexibleExpiry(
            oauthDict["refreshTokenExpiresAt"] ?? oauthDict["refresh_token_expires_at"]
        )

        let scopes: [String]
        if let scopeArray = oauthDict["scopes"] as? [String] {
            scopes = scopeArray
        } else if let scopeString = nonEmptyString(oauthDict["scope"]) {
            scopes = scopeString.split(whereSeparator: \.isWhitespace).map(String.init)
        } else {
            scopes = []
        }

        let subscriptionType = nonEmptyString(oauthDict["subscriptionType"])
            ?? nonEmptyString(oauthDict["subscription_type"])
        let rateLimitTier = nonEmptyString(oauthDict["rateLimitTier"])
            ?? nonEmptyString(oauthDict["rate_limit_tier"])

        let rawOAuthObjectJSON: String?
        if let serialized = try? JSONSerialization.data(withJSONObject: oauthDict, options: [.sortedKeys]) {
            rawOAuthObjectJSON = String(data: serialized, encoding: .utf8)
        } else {
            rawOAuthObjectJSON = nil
        }

        let oauthAccountSnapshotJSON = extractOAuthAccountSnapshotJSON(from: data)

        // Capture per-account root siblings (e.g. `trustedDeviceToken`) from wrapped Keychain JSON,
        // strictly excluding `claudeAiOauth`, `oauthAccount`, and machine-shared allowlisted keys.
        var rawRootSiblingsJSON: String? = nil
        if isWrappedRoot {
            let excludedRootKeys = Set(ClaudeAdapterConstants.machineSharedKeychainKeys)
                .union(["claudeAiOauth", "oauthAccount"])
            var siblings: [String: Any] = [:]
            for (key, value) in root where !excludedRootKeys.contains(key) {
                siblings[key] = value
            }
            if !siblings.isEmpty {
                rawRootSiblingsJSON = serializeJSONObject(siblings)
            }
        }

        return ClaudeOAuthCredentials(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: expiresAt,
            scopes: scopes,
            subscriptionType: subscriptionType,
            rateLimitTier: rateLimitTier,
            refreshTokenExpiresAt: refreshTokenExpiresAt,
            rawOAuthObjectJSON: rawOAuthObjectJSON,
            oauthAccountSnapshotJSON: oauthAccountSnapshotJSON,
            rawRootSiblingsJSON: rawRootSiblingsJSON
        )
    }

    static func parseEmbeddedAccountMetadata(from credentials: ClaudeOAuthCredentials) -> ClaudeOAuthAccountMetadata? {
        func parseDictJSON(_ rawJSON: String?) -> ClaudeOAuthAccountMetadata? {
            guard let rawJSON,
                  let data = rawJSON.data(using: .utf8),
                  let dict = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any]
            else {
                return nil
            }
            let meta = parseOAuthAccountDictionary(dict)
            if meta.accountUUID == nil && meta.emailAddress == nil && meta.organizationUUID == nil {
                return nil
            }
            return meta
        }

        let snapMeta = parseDictJSON(credentials.oauthAccountSnapshotJSON)
        let oauthMeta = parseDictJSON(credentials.rawOAuthObjectJSON)
        let siblingMeta = parseDictJSON(credentials.rawRootSiblingsJSON)

        let uuid = snapMeta?.accountUUID ?? oauthMeta?.accountUUID ?? siblingMeta?.accountUUID
        let email = snapMeta?.emailAddress ?? oauthMeta?.emailAddress ?? siblingMeta?.emailAddress
        let orgUUID = snapMeta?.organizationUUID ?? oauthMeta?.organizationUUID ?? siblingMeta?.organizationUUID
        let orgRole = snapMeta?.organizationRole ?? oauthMeta?.organizationRole ?? siblingMeta?.organizationRole
        let wsRole = snapMeta?.workspaceRole ?? oauthMeta?.workspaceRole ?? siblingMeta?.workspaceRole
        let orgName = snapMeta?.organizationName ?? oauthMeta?.organizationName ?? siblingMeta?.organizationName
        let displayName = snapMeta?.displayName ?? oauthMeta?.displayName ?? siblingMeta?.displayName

        guard uuid != nil || email != nil || orgUUID != nil else {
            return nil
        }
        return ClaudeOAuthAccountMetadata(
            accountUUID: uuid,
            emailAddress: email,
            organizationUUID: orgUUID,
            organizationRole: orgRole,
            workspaceRole: wsRole,
            organizationName: orgName,
            displayName: displayName
        )
    }

    static func canonicalCredentialsFingerprintData(from data: Data) -> Data? {
        guard let creds = parseClaudeCredentials(from: data) else {
            return nil
        }
        var dict: [String: Any] = [
            "accessToken": creds.accessToken,
            "refreshToken": creds.refreshToken,
            "scopes": creds.scopes,
        ]
        if let expiresAt = creds.expiresAt {
            dict["expiresAtMs"] = Int64((expiresAt.timeIntervalSince1970 * 1000.0).rounded())
        }
        if let refreshExpiresAt = creds.refreshTokenExpiresAt {
            dict["refreshTokenExpiresAtMs"] = Int64((refreshExpiresAt.timeIntervalSince1970 * 1000.0).rounded())
        }
        if let sub = creds.subscriptionType {
            dict["subscriptionType"] = sub
        }
        if let tier = creds.rateLimitTier {
            dict["rateLimitTier"] = tier
        }
        if let siblings = creds.rawRootSiblingsJSON {
            dict["rawRootSiblingsJSON"] = siblings
        }
        return try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
    }

    static func updatedRawOAuthObjectJSON(
        existingRawJSON: String?,
        accessToken: String,
        refreshToken: String,
        expiresAt: Date?,
        scopes: [String],
        subscriptionType: String?,
        rateLimitTier: String?,
        refreshTokenExpiresAt: Date?
    ) -> String? {
        var oauthDict: [String: Any]
        if let existingRawJSON,
           let rawData = existingRawJSON.data(using: .utf8),
           let decoded = (try? JSONSerialization.jsonObject(with: rawData, options: [])) as? [String: Any]
        {
            oauthDict = decoded
        } else {
            oauthDict = [:]
        }

        oauthDict["accessToken"] = accessToken
        oauthDict["refreshToken"] = refreshToken
        oauthDict["scopes"] = scopes
        if let expiresAt {
            oauthDict["expiresAt"] = Int64((expiresAt.timeIntervalSince1970 * 1000.0).rounded())
        }
        if let subscriptionType {
            oauthDict["subscriptionType"] = subscriptionType
        }
        if let rateLimitTier {
            oauthDict["rateLimitTier"] = rateLimitTier
        }
        if let refreshTokenExpiresAt {
            let ms = Int64((refreshTokenExpiresAt.timeIntervalSince1970 * 1000.0).rounded())
            if oauthDict["refresh_token_expires_at"] != nil && oauthDict["refreshTokenExpiresAt"] == nil {
                oauthDict["refresh_token_expires_at"] = ms
            } else {
                oauthDict["refreshTokenExpiresAt"] = ms
            }
        }

        guard let serialized = try? JSONSerialization.data(withJSONObject: oauthDict, options: [.sortedKeys]) else {
            return existingRawJSON
        }
        return String(data: serialized, encoding: .utf8)
    }

    static func mergeKeychainCredentialsJSON(
        existingData: Data?,
        newCredentials: ClaudeOAuthCredentials
    ) throws -> Data {
        // Start clean and overlay ONLY the allowlisted machine-shared keys from live Keychain
        // so outgoing account-bound keys (e.g. `trustedDeviceToken`) never leak across accounts.
        // Gracefully tolerate non-JSON raw payloads (e.g. raw `sk-ant-...` API keys) without crashing.
        var rootDict: [String: Any] = [:]
        if let existingData, !existingData.isEmpty,
           let decoded = try? JSONSerialization.jsonObject(with: existingData, options: []),
           let existingDict = decoded as? [String: Any]
        {
            for sharedKey in ClaudeAdapterConstants.machineSharedKeychainKeys {
                guard let sharedValue = existingDict[sharedKey] else {
                    continue
                }
                if sharedKey == "keychainOverflow" {
                    guard let overflowDict = sharedValue as? [String: Any],
                          Set(overflowDict.keys).isSubset(of: ["slot", "key"])
                    else {
                        continue
                    }
                }
                rootDict[sharedKey] = sharedValue
            }
        }

        // Restore per-account root sibling keys (e.g. `trustedDeviceToken`) owned by `newCredentials`,
        // without overwriting allowlisted machine-shared keys or `claudeAiOauth`.
        if let siblingsJSON = newCredentials.rawRootSiblingsJSON,
           let siblingsData = siblingsJSON.data(using: .utf8),
           let siblingsDict = (try? JSONSerialization.jsonObject(with: siblingsData, options: [])) as? [String: Any]
        {
            let reservedKeys = Set(ClaudeAdapterConstants.machineSharedKeychainKeys)
                .union(["claudeAiOauth", "oauthAccount"])
            for (key, value) in siblingsDict where !reservedKeys.contains(key) {
                rootDict[key] = value
            }
        }

        // Build `claudeAiOauth` from target's `rawOAuthObjectJSON` (preserving unknown keys & `refreshTokenExpiresAt`).
        var oauthDict: [String: Any]
        if let rawJSON = newCredentials.rawOAuthObjectJSON,
           let rawData = rawJSON.data(using: .utf8),
           let decoded = (try? JSONSerialization.jsonObject(with: rawData, options: [])) as? [String: Any]
        {
            oauthDict = decoded
        } else {
            oauthDict = [:]
        }

        oauthDict["accessToken"] = newCredentials.accessToken
        oauthDict["refreshToken"] = newCredentials.refreshToken
        oauthDict["scopes"] = newCredentials.scopes
        if let expiresAt = newCredentials.expiresAt {
            oauthDict["expiresAt"] = Int64((expiresAt.timeIntervalSince1970 * 1000.0).rounded())
        }
        if let subscriptionType = newCredentials.subscriptionType {
            oauthDict["subscriptionType"] = subscriptionType
        }
        if let rateLimitTier = newCredentials.rateLimitTier {
            oauthDict["rateLimitTier"] = rateLimitTier
        }
        if let refreshTokenExpiresAt = newCredentials.refreshTokenExpiresAt {
            let ms = Int64((refreshTokenExpiresAt.timeIntervalSince1970 * 1000.0).rounded())
            if oauthDict["refresh_token_expires_at"] != nil && oauthDict["refreshTokenExpiresAt"] == nil {
                oauthDict["refresh_token_expires_at"] = ms
            } else {
                oauthDict["refreshTokenExpiresAt"] = ms
            }
        }

        rootDict["claudeAiOauth"] = oauthDict

        return try JSONSerialization.data(withJSONObject: rootDict, options: [.sortedKeys])
    }

    static func hasOAuthAccountObject(in data: Data) -> Bool {
        guard let root = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any],
              root["oauthAccount"] is [String: Any]
        else {
            return false
        }
        return true
    }

    static func parseOAuthAccount(from data: Data) -> ClaudeOAuthAccountMetadata? {
        guard let root = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any],
              let oauthAccount = root["oauthAccount"] as? [String: Any]
        else {
            return nil
        }

        return parseOAuthAccountDictionary(oauthAccount)
    }

    static func parseOAuthAccountDictionary(_ oauthAccount: [String: Any]) -> ClaudeOAuthAccountMetadata {
        ClaudeOAuthAccountMetadata(
            accountUUID: nonEmptyString(oauthAccount["accountUuid"])
                ?? nonEmptyString(oauthAccount["account_uuid"])
                ?? nonEmptyString(oauthAccount["uuid"]),
            emailAddress: nonEmptyString(oauthAccount["emailAddress"])
                ?? nonEmptyString(oauthAccount["email_address"])
                ?? nonEmptyString(oauthAccount["email"]),
            organizationUUID: nonEmptyString(oauthAccount["organizationUuid"])
                ?? nonEmptyString(oauthAccount["organization_uuid"]),
            organizationRole: nonEmptyString(oauthAccount["organizationRole"])
                ?? nonEmptyString(oauthAccount["organization_role"]),
            workspaceRole: nonEmptyString(oauthAccount["workspaceRole"])
                ?? nonEmptyString(oauthAccount["workspace_role"]),
            organizationName: nonEmptyString(oauthAccount["organizationName"])
                ?? nonEmptyString(oauthAccount["organization_name"]),
            displayName: nonEmptyString(oauthAccount["displayName"])
                ?? nonEmptyString(oauthAccount["display_name"])
        )
    }

    static func extractOAuthAccountSnapshotJSON(from data: Data) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any],
              let oauthAccount = root["oauthAccount"] as? [String: Any]
        else {
            return nil
        }
        return serializeJSONObject(oauthAccount)
    }

    static func serializeJSONObject(_ dict: [String: Any]) -> String? {
        guard let serialized = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]) else {
            return nil
        }
        return String(data: serialized, encoding: .utf8)
    }

    static func mergeClaudeConfigJSON(
        existingData: Data?,
        targetAccount: AccountProfile,
        oauthAccountSnapshotJSON: String? = nil
    ) throws -> ClaudeConfigMergeOutcome {
        var rootDict: [String: Any]
        if let existingData, !existingData.isEmpty {
            let decoded = try JSONSerialization.jsonObject(with: existingData, options: [])
            guard let dict = decoded as? [String: Any] else {
                throw ProviderAdapterError.invalidResponse(
                    message: "Existing ~/.claude.json is not a valid JSON object."
                )
            }
            rootDict = dict
        } else {
            rootDict = [:]
        }

        var removedDigestPrefix: String?
        if let conflictingKey = rootDict.removeValue(forKey: "primaryApiKey") {
            let keyDescription = String(describing: conflictingKey)
            let fullDigest = FileFingerprintHelper.sha256HexString(for: Data(keyDescription.utf8))
            removedDigestPrefix = String(fullDigest.prefix(8))
        }

        // Preserve full target `oauthAccount` dictionary when a snapshot is available.
        var oauthAccountDict: [String: Any]
        if let snapshotJSON = oauthAccountSnapshotJSON,
           let snapshotData = snapshotJSON.data(using: .utf8),
           let decoded = (try? JSONSerialization.jsonObject(with: snapshotData, options: [])) as? [String: Any]
        {
            oauthAccountDict = decoded
        } else {
            oauthAccountDict = [:]
        }

        if let accountUUID = targetAccount.providerAccountID {
            oauthAccountDict["accountUuid"] = accountUUID
        }
        if let email = targetAccount.email {
            oauthAccountDict["emailAddress"] = email
        }
        if let organizationID = targetAccount.organizationID {
            oauthAccountDict["organizationUuid"] = organizationID
        }
        if let organizationRole = targetAccount.organizationRole {
            oauthAccountDict["organizationRole"] = organizationRole
        }
        if let workspaceRole = targetAccount.workspaceRole {
            oauthAccountDict["workspaceRole"] = workspaceRole
        } else if oauthAccountDict["workspaceRole"] == nil {
            oauthAccountDict["workspaceRole"] = NSNull()
        }
        if let organizationName = targetAccount.organizationName {
            oauthAccountDict["organizationName"] = organizationName
        }
        if oauthAccountDict["displayName"] == nil && !targetAccount.label.isEmpty {
            oauthAccountDict["displayName"] = targetAccount.label
        }

        rootDict["oauthAccount"] = oauthAccountDict

        let data = try JSONSerialization.data(
            withJSONObject: rootDict,
            options: [.prettyPrinted, .sortedKeys]
        )
        return ClaudeConfigMergeOutcome(
            data: data,
            removedPrimaryAPIKeyDigestPrefix: removedDigestPrefix
        )
    }

    // MARK: Tier & Date Helpers

    static func subscriptionTypeString(
        fromOrganizationType organizationType: String?,
        tier: SubscriptionTier
    ) -> String? {
        switch tier {
        case .ultra, .ultra5x, .ultra20x:
            return "ultra"
        case .enterprise:
            return "enterprise"
        case .team:
            return "team"
        case .max20x, .max5x:
            return "max"
        case .pro:
            return "pro"
        case .free:
            return "free"
        case .plus:
            return "plus"
        case .unknown:
            return nonEmptyString(organizationType)
        default:
            return tier.rawValue
        }
    }

    static func inferSubscriptionTier(
        subscriptionType: String?,
        rateLimitTier: String?,
        organizationType: String?,
        hasClaudeMax: Bool?,
        hasClaudePro: Bool?,
        planDisplayName: String? = nil,
        subscriptionStatus: String? = nil
    ) -> SubscriptionTier {
        let rateLimitTierLower = rateLimitTier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let subStatusLower = subscriptionStatus?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isDefaultClaudeAI = rateLimitTierLower == "default_claude_ai"
        let isCanceled = subStatusLower == "canceled" || subStatusLower == "cancelled"

        // Canceled `default_claude_ai` accounts without active paid flags drop back to `.free` even if organization_type lingers.
        if isDefaultClaudeAI && isCanceled && hasClaudePro != true && hasClaudeMax != true {
            return .free
        }

        let allFieldsLower = [planDisplayName, organizationType, rateLimitTier, subscriptionType]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")

        // 1. Check `ultra` first across plan display name and tier fields.
        if allFieldsLower.contains("ultra") {
            return .ultra
        }

        // 2. Check live `organizationType` BEFORE falling back to `subscriptionType` / `rateLimitTier`.
        if let orgLower = organizationType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !orgLower.isEmpty
        {
            if orgLower == "claude_enterprise" || orgLower.contains("enterprise") {
                return .enterprise
            }
            if orgLower == "claude_team" || orgLower.contains("team") {
                return .team
            }
            if orgLower == "claude_max" || orgLower.contains("max") {
                let tierDetail = [rateLimitTier, planDisplayName, subscriptionType]
                    .compactMap { $0?.lowercased() }
                    .joined(separator: " ")
                if tierDetail.contains("20x") || tierDetail.contains("max_20x") {
                    return .max20x
                }
                return .max5x
            }
            if orgLower == "claude_pro" || orgLower.contains("pro") {
                return .pro
            }
            if orgLower == "claude_free" || orgLower.contains("free") {
                return .free
            }
        }

        // 3. Fallback to `rateLimitTier` / `subscriptionType` / `planDisplayName` / flags.
        let fallback = [rateLimitTier, subscriptionType, planDisplayName]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")

        if fallback.contains("20x") || fallback.contains("max_20x") {
            return .max20x
        }
        if fallback.contains("5x") || fallback.contains("max_5x") {
            return .max5x
        }
        if fallback.contains("enterprise") {
            return .enterprise
        }
        if fallback.contains("team") {
            return .team
        }
        if fallback.contains("max") || hasClaudeMax == true {
            return .max5x
        }
        if fallback.contains("pro") || hasClaudePro == true {
            return .pro
        }
        if fallback.contains("free") || isDefaultClaudeAI {
            return .free
        }
        return .unknown
    }

    static func computeRetryAfterDelay(
        header: String?,
        now: Date,
        enforce429Floors: Bool
    ) -> TimeInterval? {
        guard let parsed = parseRetryAfter(header, now: now) else {
            return nil
        }
        if parsed <= 0.0 {
            return enforce429Floors
                ? ClaudeAdapterConstants.zeroRetryAfterBackoffFloorSeconds
                : ClaudeAdapterConstants.retryAfterMarginSeconds
        }
        let margin: TimeInterval = (enforce429Floors && parsed > ClaudeAdapterConstants.longRetryAfterThresholdSeconds)
            ? ClaudeAdapterConstants.longRetryAfterMarginSeconds
            : ClaudeAdapterConstants.retryAfterMarginSeconds
        let withMargin = min(
            parsed + margin,
            ClaudeAdapterConstants.maxRetryAfterBackoffSeconds
        )
        return enforce429Floors ? max(60.0, withMargin) : withMargin
    }

    static func parseRetryAfter(_ header: String?, now: Date) -> TimeInterval? {
        guard let trimmed = header?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return nil
        }

        if let seconds = Double(trimmed), seconds.isFinite {
            return max(0.0, seconds)
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss 'GMT'"
        if let date = formatter.date(from: trimmed) {
            return max(0.0, date.timeIntervalSince(now))
        }

        return nil
    }

    static func parseISO8601Date(_ string: String) -> Date? {
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractionalFormatter.date(from: string) {
            return date
        }

        let standardFormatter = ISO8601DateFormatter()
        standardFormatter.formatOptions = [.withInternetDateTime]
        return standardFormatter.date(from: string)
    }

    static func parseFlexibleExpiry(_ raw: Any?) -> Date? {
        if let number = numericDouble(raw), number > 0 {
            if number > 1_000_000_000_000 {
                return Date(timeIntervalSince1970: number / 1000.0)
            }
            return Date(timeIntervalSince1970: number)
        }
        if let string = nonEmptyString(raw) {
            if let number = Double(string), number.isFinite, number > 0 {
                if number > 1_000_000_000_000 {
                    return Date(timeIntervalSince1970: number / 1000.0)
                }
                return Date(timeIntervalSince1970: number)
            }
            return parseISO8601Date(string)
        }
        return nil
    }

    static func numericDouble(_ raw: Any?) -> Double? {
        guard let raw, !(raw is NSNull) else {
            return nil
        }
        // Check NSNumber + CFBooleanGetTypeID FIRST to avoid macOS `__NSCFNumber` -> `Bool` bridging
        // where JSON `0`, `0.0`, `1`, `1.0` match `raw is Bool` / `raw as? Bool`.
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return nil
            }
            let val = number.doubleValue
            return val.isFinite ? val : nil
        }
        if let doubleVal = raw as? Double {
            return doubleVal.isFinite ? doubleVal : nil
        }
        if let intVal = raw as? Int {
            return Double(intVal)
        }
        if let int64Val = raw as? Int64 {
            return Double(int64Val)
        }
        return nil
    }

    static func strictBool(_ raw: Any?) -> Bool? {
        guard let raw, !(raw is NSNull) else {
            return nil
        }
        if let number = raw as? NSNumber {
            guard CFGetTypeID(number) == CFBooleanGetTypeID() else {
                return nil
            }
            return number.boolValue
        }
        return raw as? Bool
    }

    static func nonEmptyString(_ raw: Any?) -> String? {
        guard let str = raw as? String else {
            return nil
        }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private final class ClaudeLoopbackListener: @unchecked Sendable {
    let port: UInt16
    private let queue = DispatchQueue(label: "io.github.elijah7x.Turna.claude-oauth-loopback", qos: .userInitiated)
    private let lock = NSLock()
    private var listenFD4: Int32
    private var listenFD6: Int32
    private var wakeReadFD: Int32
    private var wakeWriteFD: Int32
    private var isClosed = false
    private var isPolling = false

    init() throws {
        let fd4 = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd4 >= 0 else {
            throw ProviderAdapterError.transientNetwork(message: "Failed to open Claude loopback OAuth socket (errno \(errno)).")
        }
        _ = Darwin.fcntl(fd4, F_SETFD, FD_CLOEXEC)
        let flags4 = Darwin.fcntl(fd4, F_GETFL, 0)
        if flags4 >= 0 {
            _ = Darwin.fcntl(fd4, F_SETFL, flags4 | O_NONBLOCK)
        }

        var reuseAddr: Int32 = 1
        _ = Darwin.setsockopt(fd4, SOL_SOCKET, SO_REUSEADDR, &reuseAddr, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)

        let bindStatus: Int32 = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd4, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindStatus == 0 else {
            let err = errno
            Darwin.close(fd4)
            throw ProviderAdapterError.transientNetwork(message: "Failed to bind Claude loopback OAuth socket (errno \(err)).")
        }

        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameStatus: Int32 = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(fd4, sockPtr, &boundLen)
            }
        }
        guard nameStatus == 0, Darwin.listen(fd4, 8) == 0 else {
            let err = errno
            Darwin.close(fd4)
            throw ProviderAdapterError.transientNetwork(message: "Failed to listen on Claude loopback OAuth socket (errno \(err)).")
        }

        // Best-effort second non-blocking IPv6 socket on `::1` with the same port (`IPV6_V6ONLY = 1`)
        // so `http://localhost:<port>/callback` works whether `localhost` resolves to `::1` or `127.0.0.1`.
        var fd6: Int32 = -1
        let candidate6 = Darwin.socket(AF_INET6, SOCK_STREAM, 0)
        if candidate6 >= 0 {
            _ = Darwin.fcntl(candidate6, F_SETFD, FD_CLOEXEC)
            let flags6 = Darwin.fcntl(candidate6, F_GETFL, 0)
            if flags6 >= 0 {
                _ = Darwin.fcntl(candidate6, F_SETFL, flags6 | O_NONBLOCK)
            }
            var reuseAddr6: Int32 = 1
            _ = Darwin.setsockopt(candidate6, SOL_SOCKET, SO_REUSEADDR, &reuseAddr6, socklen_t(MemoryLayout<Int32>.size))
            var v6Only: Int32 = 1
            let v6OnlyStatus = Darwin.setsockopt(candidate6, IPPROTO_IPV6, IPV6_V6ONLY, &v6Only, socklen_t(MemoryLayout<Int32>.size))

            var addr6 = sockaddr_in6()
            addr6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            addr6.sin6_family = sa_family_t(AF_INET6)
            addr6.sin6_port = boundAddr.sin_port
            let ptonStatus = Darwin.inet_pton(AF_INET6, "::1", &addr6.sin6_addr)

            let bind6Status: Int32 = withUnsafePointer(to: &addr6) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.bind(candidate6, sockPtr, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
            if v6OnlyStatus == 0 && ptonStatus == 1 && bind6Status == 0 && Darwin.listen(candidate6, 8) == 0 {
                fd6 = candidate6
            } else {
                Darwin.close(candidate6)
            }
        }

        var pipeFDs: [Int32] = [-1, -1]
        if Darwin.pipe(&pipeFDs) == 0 {
            for pipeFD in pipeFDs {
                _ = Darwin.fcntl(pipeFD, F_SETFD, FD_CLOEXEC)
                let pFlags = Darwin.fcntl(pipeFD, F_GETFL, 0)
                if pFlags >= 0 {
                    _ = Darwin.fcntl(pipeFD, F_SETFL, pFlags | O_NONBLOCK)
                }
            }
        } else {
            pipeFDs = [-1, -1]
        }

        self.listenFD4 = fd4
        self.listenFD6 = fd6
        self.wakeReadFD = pipeFDs[0]
        self.wakeWriteFD = pipeFDs[1]
        self.port = UInt16(bigEndian: boundAddr.sin_port)
    }

    deinit { close() }

    func close() {
        lock.withLock {
            isClosed = true
            if wakeWriteFD >= 0 {
                var signalByte: UInt8 = 1
                _ = Darwin.write(wakeWriteFD, &signalByte, 1)
            }
            if !isPolling {
                closeAllFDsLocked()
            }
        }
    }

    func awaitSingleCallback(timeoutSeconds: TimeInterval) async throws -> String {
        let deadline = ContinuousClock.now + .milliseconds(Int(max(0.1, timeoutSeconds) * 1000))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldStart: Bool = lock.withLock {
                    guard !isClosed, listenFD4 >= 0 else {
                        return false
                    }
                    isPolling = true
                    return true
                }
                guard shouldStart else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                queue.async {
                    defer {
                        self.lock.withLock {
                            self.isPolling = false
                            if self.isClosed {
                                self.closeAllFDsLocked()
                            }
                        }
                    }
                    do {
                        let target = try self.runBlockingAcceptLoop(deadline: deadline)
                        continuation.resume(returning: target)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            self.close()
        }
    }

    private func closeAllFDsLocked() {
        if listenFD4 >= 0 {
            Darwin.close(listenFD4)
            listenFD4 = -1
        }
        if listenFD6 >= 0 {
            Darwin.close(listenFD6)
            listenFD6 = -1
        }
        if wakeReadFD >= 0 {
            Darwin.close(wakeReadFD)
            wakeReadFD = -1
        }
        if wakeWriteFD >= 0 {
            Darwin.close(wakeWriteFD)
            wakeWriteFD = -1
        }
    }

    private func isClosedLocked() -> Bool {
        lock.withLock { isClosed }
    }

    private func runBlockingAcceptLoop(deadline: ContinuousClock.Instant) throws -> String {
        let (fd4, fd6, wakeFD) = lock.withLock { (listenFD4, listenFD6, wakeReadFD) }
        guard fd4 >= 0 else {
            throw CancellationError()
        }

        while true {
            if isClosedLocked() {
                throw CancellationError()
            }
            let remainingMs = Self.remainingMilliseconds(until: deadline)
            if remainingMs <= 0 {
                throw ProviderAdapterError.transientNetwork(message: "Timed out waiting for Claude browser sign-in.")
            }

            var pfds: [pollfd] = []
            pfds.reserveCapacity(3)
            var listenIndices: [Int] = []
            if wakeFD >= 0 {
                pfds.append(pollfd(fd: wakeFD, events: Int16(POLLIN), revents: 0))
            }
            listenIndices.append(pfds.count)
            pfds.append(pollfd(fd: fd4, events: Int16(POLLIN), revents: 0))
            if fd6 >= 0 {
                listenIndices.append(pfds.count)
                pfds.append(pollfd(fd: fd6, events: Int16(POLLIN), revents: 0))
            }

            let pollTimeoutMs = min(Int32(200), remainingMs)
            let pollRes = Darwin.poll(&pfds, nfds_t(pfds.count), pollTimeoutMs)
            if isClosedLocked() {
                throw CancellationError()
            }
            if pollRes < 0 {
                if errno == EINTR {
                    continue
                }
                throw ProviderAdapterError.transientNetwork(message: "Claude loopback OAuth poll failed (errno \(errno)).")
            }
            if pollRes == 0 {
                continue
            }

            for idx in listenIndices {
                guard (pfds[idx].revents & Int16(POLLIN)) != 0 else {
                    continue
                }
                let readyFD = pfds[idx].fd
                var clientAddr = sockaddr_storage()
                var clientLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let clientFD: Int32 = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        Darwin.accept(readyFD, sockPtr, &clientLen)
                    }
                }
                if clientFD < 0 {
                    let err = errno
                    if err == EAGAIN || err == EWOULDBLOCK || err == EINTR || err == ECONNABORTED {
                        continue
                    }
                    if isClosedLocked() {
                        throw CancellationError()
                    }
                    throw ProviderAdapterError.transientNetwork(message: "Failed to accept Claude OAuth callback (errno \(err)).")
                }

                if let target = try handleAcceptedClient(
                    clientFD: clientFD,
                    wakeReadFD: wakeFD,
                    deadline: deadline
                ) {
                    return target
                }
            }
        }
    }

    private func handleAcceptedClient(
        clientFD: Int32,
        wakeReadFD: Int32,
        deadline: ContinuousClock.Instant
    ) throws -> String? {
        defer { Darwin.close(clientFD) }
        _ = Darwin.fcntl(clientFD, F_SETFD, FD_CLOEXEC)
        let clientFlags = Darwin.fcntl(clientFD, F_GETFL, 0)
        if clientFlags >= 0 {
            _ = Darwin.fcntl(clientFD, F_SETFL, clientFlags | O_NONBLOCK)
        }
        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let remainingMs = Self.remainingMilliseconds(until: deadline)
        if remainingMs <= 0 {
            return nil
        }

        // Guard against Chrome/Safari speculative idle TCP preconnects: poll for `POLLIN` up to 500ms.
        let clientTimeoutMs = min(Int32(500), remainingMs)
        var clientPFDs: [pollfd] = [pollfd(fd: clientFD, events: Int16(POLLIN), revents: 0)]
        if wakeReadFD >= 0 {
            clientPFDs.append(pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0))
        }

        var clientPollRes: Int32 = 0
        repeat {
            clientPollRes = Darwin.poll(&clientPFDs, nfds_t(clientPFDs.count), clientTimeoutMs)
        } while clientPollRes < 0 && errno == EINTR

        if isClosedLocked() {
            throw CancellationError()
        }
        guard clientPollRes > 0, (clientPFDs[0].revents & Int16(POLLIN)) != 0 else {
            return nil
        }

        var buffer = [UInt8](repeating: 0, count: 16_384)
        let bytesRead = buffer.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return Darwin.read(clientFD, base, raw.count)
        }
        guard bytesRead > 0 else {
            return nil
        }

        let text = String(decoding: buffer[0..<bytesRead], as: UTF8.self)
        guard let firstLine = text.split(whereSeparator: \.isNewline).first else {
            let badReq = "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            Array(badReq.utf8).withUnsafeBytes { raw in
                if let base = raw.baseAddress { _ = Darwin.write(clientFD, base, raw.count) }
            }
            return nil
        }
        let parts = firstLine.split(separator: " ")
        let requestTarget = parts.count >= 2 ? String(parts[1]) : ""
        let requestPath = requestTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? requestTarget

        // Ignore non-`/callback` requests (e.g. browser `/favicon.ico` probes) and keep waiting.
        guard parts.count >= 2, parts[0] == "GET", requestPath == "/callback" else {
            let notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            Array(notFound.utf8).withUnsafeBytes { raw in
                if let base = raw.baseAddress { _ = Darwin.write(clientFD, base, raw.count) }
            }
            return nil
        }

        let body = "<html><body><h3>Turna Claude Authorization Complete</h3><p>You may close this tab and return to Turna.</p></body></html>"
        let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        Array(response.utf8).withUnsafeBytes { raw in
            if let base = raw.baseAddress { _ = Darwin.write(clientFD, base, raw.count) }
        }
        return requestTarget
    }

    private static func remainingMilliseconds(until deadline: ContinuousClock.Instant) -> Int32 {
        let remaining = ContinuousClock.now.duration(to: deadline)
        if remaining <= .zero {
            return 0
        }
        let comps = remaining.components
        let millis = (Double(comps.seconds) * 1000.0) + (Double(comps.attoseconds) / 1e15)
        if millis <= 0 {
            return 0
        }
        if millis >= Double(Int32.max) {
            return Int32.max
        }
        return Int32(max(1, Int(millis.rounded(.up))))
    }
}
