import CryptoKit
import Darwin
import Foundation

// MARK: - HTTP Transport Contract

public enum HTTPMethod: String, Sendable, Equatable {
    case get = "GET"
    case post = "POST"
}

public struct HTTPRequest: Sendable, Equatable {
    public var url: URL
    public var method: HTTPMethod
    public var headers: [String: String]
    public var body: Data?
    public var timeoutSeconds: TimeInterval

    public init(
        url: URL,
        method: HTTPMethod = .get,
        headers: [String: String] = [:],
        body: Data? = nil,
        timeoutSeconds: TimeInterval = 15.0
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeoutSeconds = timeoutSeconds
    }
}

public struct HTTPResponse: Sendable, Equatable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data

    public init(
        statusCode: Int,
        headers: [String: String] = [:],
        body: Data = Data()
    ) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    public func headerValue(for name: String) -> String? {
        if let exact = headers[name] {
            return exact
        }
        let target = name.lowercased()
        for (key, value) in headers {
            if key.lowercased() == target {
                return value
            }
        }
        return nil
    }
}

public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

public struct URLSessionHTTPTransport: HTTPTransport, Sendable {
    private let session: URLSession

    /// - Parameter session: Defaults to a private ephemeral, no-store session built by
    ///   ``makeEphemeralNoCacheSession()``. Avoid passing `URLSession.shared`: its on-disk `URLCache`
    ///   persists provider responses (which carry account emails / project IDs) in CFNetwork's `Cache.db`.
    public init(session: URLSession = Self.makeEphemeralNoCacheSession()) {
        self.session = session
    }

    /// Builds a hardened, process-private `URLSession` for provider traffic:
    /// - no `URLCache`, cookies, cookie acceptance or credential storage (nothing can reach the on-disk `Cache.db`);
    /// - `reloadIgnoringLocalAndRemoteCacheData` as the session-wide request policy;
    /// - a task delegate that refuses HTTPS → HTTP downgrade redirects and strips account-scoped
    ///   `Authorization` / `ChatGPT-Account-Id` headers whenever a redirect crosses hosts.
    ///
    /// Each call returns a distinct session; create one and share it for the process lifetime instead of
    /// constructing one per request, because delegate-backed sessions are only torn down by invalidation.
    public static func makeEphemeralNoCacheSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(
            configuration: configuration,
            delegate: RedirectGuardSessionDelegate(),
            delegateQueue: nil
        )
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(url: request.url, timeoutInterval: request.timeoutSeconds)
        urlRequest.httpMethod = request.method.rawValue
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }
        urlRequest.httpBody = request.body

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: urlRequest)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ProviderAdapterError.transientNetwork(message: error.localizedDescription)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw ProviderAdapterError.invalidResponse(message: "Expected HTTPURLResponse from URLSession.")
        }

        var responseHeaders: [String: String] = [:]
        responseHeaders.reserveCapacity(httpResponse.allHeaderFields.count)
        for (key, value) in httpResponse.allHeaderFields {
            responseHeaders[String(describing: key)] = String(describing: value)
        }

        return HTTPResponse(
            statusCode: httpResponse.statusCode,
            headers: responseHeaders,
            body: data
        )
    }
}

/// Session-level `URLSessionTaskDelegate` mounted by `URLSessionHTTPTransport.makeEphemeralNoCacheSession()`.
/// Stateless and thread-safe; only redirect handling is customized.
package final class RedirectGuardSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    /// Lowercased names of account-scoped headers that must never survive a cross-host redirect.
    private static let accountScopedHeaderNames: Set<String> = ["authorization", "chatgpt-account-id"]

    package static func sanitizeRedirectRequest(
        sourceURL: URL,
        originalRequest: URLRequest?,
        newRequest: URLRequest
    ) -> URLRequest? {
        guard let destinationURL = newRequest.url else {
            return nil
        }

        // 1. Never follow an HTTPS downgrade (to HTTP or any other non-HTTPS scheme):
        //    the request, including its bearer headers and body, would travel in clear text.
        if sourceURL.scheme?.lowercased() == "https", destinationURL.scheme?.lowercased() != "https" {
            return nil
        }

        // 2. Cross-host redirect: reject any request carrying a body (or non-GET/HEAD method / body-bearing
        //    original request such as OAuth `POST` token exchanges carrying `refresh_token` or `client_secret`),
        //    and strip account-scoped headers on bodyless GET/HEAD redirects.
        if sourceURL.host?.lowercased() != destinationURL.host?.lowercased() {
            let method = (newRequest.httpMethod ?? "GET").uppercased()
            let hasRedirectBody = newRequest.httpBody != nil || newRequest.httpBodyStream != nil
            let hadOriginalBody = originalRequest?.httpBody != nil || originalRequest?.httpBodyStream != nil
            if hasRedirectBody || hadOriginalBody || (method != "GET" && method != "HEAD") {
                return nil
            }

            var sanitized = newRequest
            if let headerFields = newRequest.allHTTPHeaderFields {
                for name in headerFields.keys where accountScopedHeaderNames.contains(name.lowercased()) {
                    sanitized.setValue(nil, forHTTPHeaderField: name)
                }
            }
            return sanitized
        }

        return newRequest
    }

    package func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let sourceURL = response.url ?? task.currentRequest?.url ?? task.originalRequest?.url else {
            completionHandler(nil)
            return
        }
        completionHandler(
            Self.sanitizeRedirectRequest(
                sourceURL: sourceURL,
                originalRequest: task.originalRequest,
                newRequest: request
            )
        )
    }
}

// MARK: - Provider Adapter Errors & Switch Contracts

public enum ProviderAdapterError: Error, LocalizedError, Equatable, Sendable {
    case missingCredentials(AccountID)
    case mismatchedProvider(expected: ProviderID, actual: ProviderID)
    case quarantinable(reason: QuarantineReasonCode, message: String)
    case rateLimited(retryAfterSeconds: TimeInterval?, message: String)
    case transientNetwork(message: String)
    case invalidResponse(message: String)
    case binaryNotFound(name: String, message: String)
    case switchTransactionFailed(step: String, rolledBack: Bool, message: String)
    case unsupportedOperation(String)

    public var errorDescription: String? {
        switch self {
        case let .missingCredentials(accountID):
            return "Missing credentials for account \(accountID.rawValue)."
        case let .mismatchedProvider(expected, actual):
            return "Provider mismatch: expected \(expected.rawValue), got \(actual.rawValue)."
        case let .quarantinable(reason, message):
            return "Quarantinable error (\(reason.rawValue)): \(message)"
        case let .rateLimited(retryAfterSeconds, message):
            if let retryAfterSeconds {
                return "Rate limited (retry after \(Int(retryAfterSeconds.rounded(.up)))s): \(message)"
            }
            return "Rate limited: \(message)"
        case let .transientNetwork(message):
            return "Transient network error: \(message)"
        case let .invalidResponse(message):
            return "Invalid provider response: \(message)"
        case let .binaryNotFound(name, message):
            return "Required binary '\(name)' not found: \(message)"
        case let .switchTransactionFailed(step, rolledBack, message):
            let rollbackStatus = rolledBack ? "rolled back" : "rollback incomplete"
            return "Switch transaction failed at step '\(step)' (\(rollbackStatus)): \(message)"
        case let .unsupportedOperation(message):
            return "Unsupported provider operation: \(message)"
        }
    }
}

public struct ProviderSwitchResult: Equatable, Sendable {
    public var updatedAccounts: [AccountProfile]
    public var newlyDetectedAccounts: [AccountProfile]
    public var liveFileFingerprints: [String: FileFingerprint]
    public var requiresDesktopRestartAdvisory: Bool
    /// Reverts the live CLI files and Keychain entries back to the exact pre-switch snapshot
    /// if a downstream Turna persistence step fails after `performAtomicSwitch` succeeded.
    public var rollbackLiveState: (@Sendable () async throws -> Void)?

    public init(
        updatedAccounts: [AccountProfile] = [],
        newlyDetectedAccounts: [AccountProfile] = [],
        liveFileFingerprints: [String: FileFingerprint] = [:],
        requiresDesktopRestartAdvisory: Bool = false,
        rollbackLiveState: (@Sendable () async throws -> Void)? = nil
    ) {
        self.updatedAccounts = updatedAccounts
        self.newlyDetectedAccounts = newlyDetectedAccounts
        self.liveFileFingerprints = liveFileFingerprints
        self.requiresDesktopRestartAdvisory = requiresDesktopRestartAdvisory
        self.rollbackLiveState = rollbackLiveState
    }

    public static func == (lhs: ProviderSwitchResult, rhs: ProviderSwitchResult) -> Bool {
        lhs.updatedAccounts == rhs.updatedAccounts
            && lhs.newlyDetectedAccounts == rhs.newlyDetectedAccounts
            && lhs.liveFileFingerprints == rhs.liveFileFingerprints
            && lhs.requiresDesktopRestartAdvisory == rhs.requiresDesktopRestartAdvisory
    }
}

public enum ExternalLiveStateObservation: Equatable, Sendable {
    case unchanged
    case missing
    case sameAccountRefreshed(
        updatedAccount: AccountProfile,
        liveFileFingerprints: [String: FileFingerprint]
    )
    case healedStaleSessionWriteback(
        harvestedStandbyAccount: AccountProfile,
        harvestedActiveAccount: AccountProfile? = nil,
        liveFileFingerprints: [String: FileFingerprint]
    )
    case switchedExternally(
        matchingAccountID: AccountID?,
        externalLabel: String?,
        liveFileFingerprints: [String: FileFingerprint]
    )
}

public protocol ManagedProviderAdapter: ProviderAdapter {
    func refreshCredentialsIfNeeded(
        for account: AccountProfile,
        isActive: Bool,
        force: Bool,
        now: Date
    ) async throws -> AccountProfile

    func performAtomicSwitch(
        to targetAccount: AccountProfile,
        knownAccounts: [AccountProfile],
        now: Date
    ) async throws -> ProviderSwitchResult

    func observeExternalLiveState(
        expectedActive: AccountProfile?,
        knownAccounts: [AccountProfile],
        recordedFingerprints: [String: FileFingerprint],
        now: Date
    ) async throws -> ExternalLiveStateObservation
}

public extension ManagedProviderAdapter {
    func activate(account: AccountProfile) async throws {
        _ = try await performAtomicSwitch(to: account, knownAccounts: [account], now: Date())
    }
}

// MARK: - Rich Legacy Importer Contracts

public struct DiscoveredImportCandidate: Equatable, Sendable, Identifiable {
    public let id: String
    public var profile: AccountProfile
    public var credentials: AccountCredentials?
    public var sourceName: String
    public var isCurrentlyActiveInSource: Bool
    public var attentionMessage: String?

    public init(
        id: String? = nil,
        profile: AccountProfile,
        credentials: AccountCredentials?,
        sourceName: String,
        isCurrentlyActiveInSource: Bool = false,
        attentionMessage: String? = nil
    ) {
        self.id = id ?? profile.deduplicationKey
        self.profile = profile
        self.credentials = credentials
        self.sourceName = sourceName
        self.isCurrentlyActiveInSource = isCurrentlyActiveInSource
        self.attentionMessage = attentionMessage
    }
}

public struct LegacyImportSummary: Codable, Equatable, Sendable {
    public var importedCount: Int
    public var updatedCount: Int
    public var skippedDuplicateCount: Int
    public var requiresAttentionCount: Int
    public var attentionItems: [String]

    public init(
        importedCount: Int = 0,
        updatedCount: Int = 0,
        skippedDuplicateCount: Int = 0,
        requiresAttentionCount: Int = 0,
        attentionItems: [String] = []
    ) {
        self.importedCount = importedCount
        self.updatedCount = updatedCount
        self.skippedDuplicateCount = skippedDuplicateCount
        self.requiresAttentionCount = requiresAttentionCount
        self.attentionItems = attentionItems
    }
}

public protocol RichLegacyAccountImporter: LegacyAccountImporter {
    func scanCandidates(now: Date) async throws -> [DiscoveredImportCandidate]
}

public extension RichLegacyAccountImporter {
    func discoverAccounts() async throws -> [AccountProfile] {
        try await scanCandidates(now: Date()).map(\.profile)
    }
}

// MARK: - File Fingerprint Helper

public enum FileFingerprintHelper: Sendable {
    public static func fingerprint(
        for fileURL: URL,
        recordedAccountKey: String? = nil
    ) -> FileFingerprint? {
        let normalized = fileURL.standardizedFileURL
        guard normalized.isFileURL else {
            return nil
        }

        var st: Darwin.stat = .init()
        guard stat(normalized.path, &st) == 0 else {
            return nil
        }

        guard let data = try? Data(contentsOf: normalized) else {
            return nil
        }

        let mtimeNanoseconds = Int64(st.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_mtimespec.tv_nsec)
        let sha256Hex = sha256HexString(for: data)

        return FileFingerprint(
            path: normalized.path,
            mtimeNanoseconds: mtimeNanoseconds,
            sha256Hex: sha256Hex,
            recordedAccountKey: recordedAccountKey
        )
    }

    internal static func sha256HexString(for data: Data) -> String {
        let digest = SHA256.hash(data: data)
        let hexAlphabet: [UInt8] = Array("0123456789abcdef".utf8)
        var bytes = [UInt8]()
        bytes.reserveCapacity(64)
        for byte in digest {
            bytes.append(hexAlphabet[Int(byte >> 4)])
            bytes.append(hexAlphabet[Int(byte & 0x0F)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

// MARK: - Legacy Import Merger

public enum LegacyImportMerger: Sendable {
    public static func merge(
        candidates: [DiscoveredImportCandidate],
        existingAccounts: [AccountProfile],
        into keychain: any KeychainStoring,
        now: Date = Date(),
        repairLegacyDisabledQuarantined: Bool = false
    ) async throws -> (
        accounts: [AccountProfile],
        suggestedActiveIDs: [ProviderID: AccountID],
        summary: LegacyImportSummary
    ) {
        var mergedAccounts = existingAccounts
        var keyToIndex: [String: Int] = [:]
        keyToIndex.reserveCapacity(existingAccounts.count + candidates.count)
        for (index, account) in mergedAccounts.enumerated() {
            keyToIndex[account.deduplicationKey] = index
        }

        var suggestedActiveIDs: [ProviderID: AccountID] = [:]
        var summary = LegacyImportSummary()

        for candidate in candidates {
            let dedupKey = candidate.profile.deduplicationKey
            let candidateExpiry = effectiveExpiry(profile: candidate.profile, credentials: candidate.credentials)

            let matchedIndex = keyToIndex[dedupKey] ?? fallbackMatchingIndex(for: candidate.profile, in: mergedAccounts)

            if let existingIndex = matchedIndex {
                let original = mergedAccounts[existingIndex]
                let oldKey = original.deduplicationKey
                var updated = original
                var didWriteCredentials = false

                if repairLegacyDisabledQuarantined,
                   updated.importSource == .claudeSwap,
                   !candidate.profile.isEnabled,
                   updated.isQuarantined(at: now)
                {
                    updated.isEnabled = false
                    updated.health = .disabled
                    updated.quarantine = nil
                    updated.quarantinedUntil = nil
                }

                let existingStoredCredentials = try await keychain.readCredentials(slotID: updated.credentialSlotID)
                let existingExpiry = effectiveExpiry(profile: updated, credentials: existingStoredCredentials)

                if let candidateCredentials = candidate.credentials {
                    let shouldAdoptCredentials: Bool
                    if existingStoredCredentials == nil {
                        shouldAdoptCredentials = true
                    } else if updated.isQuarantined(at: now) && candidate.profile.health != .quarantined {
                        shouldAdoptCredentials = true
                    } else if let cExp = candidateExpiry {
                        if let eExp = existingExpiry {
                            shouldAdoptCredentials = cExp > eExp
                        } else {
                            shouldAdoptCredentials = true
                        }
                    } else {
                        shouldAdoptCredentials = false
                    }

                    let mergedCredentials = mergeCredentials(
                        existing: existingStoredCredentials,
                        candidate: candidateCredentials,
                        preferCandidateTokens: shouldAdoptCredentials
                    )
                    let credentialsChanged = (existingStoredCredentials != mergedCredentials)
                    if shouldAdoptCredentials || credentialsChanged {
                        try await keychain.writeCredentials(mergedCredentials, slotID: updated.credentialSlotID)
                        didWriteCredentials = true
                    }

                    if shouldAdoptCredentials {
                        if let cRefreshed = candidate.profile.lastRefreshedAt {
                            updated.lastRefreshedAt = maxDate(updated.lastRefreshedAt, cRefreshed)
                        }
                        if updated.isQuarantined(at: now) && candidate.profile.health != .quarantined {
                            updated.health = updated.isEnabled ? .ready : .disabled
                            updated.quarantine = nil
                            updated.quarantinedUntil = nil
                        }
                    }
                }

                updated.tokenExpiresAt = maxDate(updated.tokenExpiresAt, candidateExpiry)

                // Preserve non-nil oauthClientKey and deviceProfile across merges.
                if updated.oauthClientKey == nil, let candidateClientKey = candidate.profile.oauthClientKey {
                    updated.oauthClientKey = candidateClientKey
                }
                if updated.deviceProfile == nil, let candidateDeviceProfile = candidate.profile.deviceProfile {
                    updated.deviceProfile = candidateDeviceProfile
                }

                // Enrich missing metadata fields without clobbering existing values.
                if updated.providerAccountID == nil {
                    updated.providerAccountID = candidate.profile.providerAccountID
                }
                updated.providerUserID = updated.providerUserID ?? candidate.profile.providerUserID
                if updated.email == nil {
                    updated.email = candidate.profile.email
                }
                if updated.organizationID == nil {
                    updated.organizationID = candidate.profile.organizationID
                }
                if updated.organizationName == nil {
                    updated.organizationName = candidate.profile.organizationName
                }
                if updated.organizationRole == nil {
                    updated.organizationRole = candidate.profile.organizationRole
                }
                if updated.workspaceRole == nil {
                    updated.workspaceRole = candidate.profile.workspaceRole
                }
                if updated.cloudCompanionProjectID == nil {
                    updated.cloudCompanionProjectID = candidate.profile.cloudCompanionProjectID
                }
                if updated.subscriptionTier == .unknown && candidate.profile.subscriptionTier != .unknown {
                    updated.subscriptionTier = candidate.profile.subscriptionTier
                }
                if updated.rawTier == nil {
                    updated.rawTier = candidate.profile.rawTier
                }
                if updated.plan == nil {
                    updated.plan = candidate.profile.plan
                }

                let trimmedCandidateLabel = candidate.profile.label.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedCandidateLabel.isEmpty {
                    let existingLabelIsEmpty = updated.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    let existingLabelEqualsEmail = updated.label.caseInsensitiveCompare(updated.email ?? "") == .orderedSame
                    let candidateLabelDiffersFromEmail = candidate.profile.label.caseInsensitiveCompare(candidate.profile.email ?? "") != .orderedSame
                    if existingLabelIsEmpty || (existingLabelEqualsEmail && candidateLabelDiffersFromEmail) {
                        updated.label = candidate.profile.label
                    }
                }

                if !updated.isEnabled {
                    updated.health = .disabled
                }

                if didWriteCredentials || updated != original {
                    updated.updatedAt = now
                    mergedAccounts[existingIndex] = updated
                    let newKey = updated.deduplicationKey
                    if newKey != oldKey {
                        if keyToIndex[oldKey] == existingIndex {
                            keyToIndex.removeValue(forKey: oldKey)
                        }
                        keyToIndex[newKey] = existingIndex
                    }
                    summary.updatedCount += 1
                } else {
                    summary.skippedDuplicateCount += 1
                }

                if candidate.isCurrentlyActiveInSource && updated.isEnabled {
                    suggestedActiveIDs[updated.provider] = updated.id
                }

                let hasCredentialsNow = didWriteCredentials || existingStoredCredentials != nil
                if let attention = candidate.attentionMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !attention.isEmpty,
                   !hasCredentialsNow || candidate.credentials != nil
                {
                    summary.requiresAttentionCount += 1
                    summary.attentionItems.append(attention)
                }
            } else {
                var newProfile = candidate.profile
                if !newProfile.isEnabled {
                    newProfile.health = .disabled
                }
                if newProfile.tokenExpiresAt == nil, let candidateExpiry {
                    newProfile.tokenExpiresAt = candidateExpiry
                }
                if newProfile.createdAt == Date(timeIntervalSince1970: 0) {
                    newProfile.createdAt = now
                }
                newProfile.updatedAt = now

                if let candidateCredentials = candidate.credentials {
                    try await keychain.writeCredentials(candidateCredentials, slotID: newProfile.credentialSlotID)
                }

                mergedAccounts.append(newProfile)
                keyToIndex[newProfile.deduplicationKey] = mergedAccounts.count - 1
                summary.importedCount += 1

                if candidate.isCurrentlyActiveInSource && newProfile.isEnabled {
                    suggestedActiveIDs[newProfile.provider] = newProfile.id
                }

                if let attention = candidate.attentionMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !attention.isEmpty
                {
                    summary.requiresAttentionCount += 1
                    summary.attentionItems.append(attention)
                }
            }
        }

        return (
            accounts: mergedAccounts,
            suggestedActiveIDs: suggestedActiveIDs,
            summary: summary
        )
    }

    public static func matchesExistingAccount(
        _ candidate: AccountProfile,
        in accounts: [AccountProfile]
    ) -> Bool {
        let dedupKey = candidate.deduplicationKey
        if accounts.contains(where: { $0.deduplicationKey == dedupKey }) {
            return true
        }
        return fallbackMatchingIndex(for: candidate, in: accounts) != nil
    }

    public static func mergeCredentials(
        existing: AccountCredentials?,
        candidate: AccountCredentials,
        preferCandidateTokens: Bool
    ) -> AccountCredentials {
        guard let existing else {
            return candidate
        }

        switch (existing, candidate) {
        case let (.claude(existingClaude), .claude(candidateClaude)):
            if preferCandidateTokens {
                var merged = candidateClaude
                if merged.scopes.isEmpty && !existingClaude.scopes.isEmpty {
                    merged.scopes = existingClaude.scopes
                }
                merged.subscriptionType = merged.subscriptionType ?? existingClaude.subscriptionType
                merged.rateLimitTier = merged.rateLimitTier ?? existingClaude.rateLimitTier
                merged.refreshTokenExpiresAt = merged.refreshTokenExpiresAt ?? existingClaude.refreshTokenExpiresAt
                merged.rawOAuthObjectJSON = merged.rawOAuthObjectJSON ?? existingClaude.rawOAuthObjectJSON
                merged.oauthAccountSnapshotJSON = merged.oauthAccountSnapshotJSON ?? existingClaude.oauthAccountSnapshotJSON
                merged.rawRootSiblingsJSON = merged.rawRootSiblingsJSON ?? existingClaude.rawRootSiblingsJSON
                return .claude(merged)
            } else {
                var merged = existingClaude
                if merged.scopes.isEmpty && !candidateClaude.scopes.isEmpty {
                    merged.scopes = candidateClaude.scopes
                }
                merged.subscriptionType = merged.subscriptionType ?? candidateClaude.subscriptionType
                merged.rateLimitTier = merged.rateLimitTier ?? candidateClaude.rateLimitTier
                merged.refreshTokenExpiresAt = merged.refreshTokenExpiresAt ?? candidateClaude.refreshTokenExpiresAt
                merged.rawOAuthObjectJSON = merged.rawOAuthObjectJSON ?? candidateClaude.rawOAuthObjectJSON
                merged.oauthAccountSnapshotJSON = merged.oauthAccountSnapshotJSON ?? candidateClaude.oauthAccountSnapshotJSON
                merged.rawRootSiblingsJSON = merged.rawRootSiblingsJSON ?? candidateClaude.rawRootSiblingsJSON
                return .claude(merged)
            }

        case let (.codex(existingCodex), .codex(candidateCodex)):
            if preferCandidateTokens {
                var merged = candidateCodex
                merged.openAIAPIKey = merged.openAIAPIKey ?? existingCodex.openAIAPIKey
                merged.idToken = merged.idToken ?? existingCodex.idToken
                merged.accountID = merged.accountID ?? existingCodex.accountID
                merged.userID = merged.userID ?? existingCodex.userID
                merged.rawTokensExtraJSON = merged.rawTokensExtraJSON ?? existingCodex.rawTokensExtraJSON
                return .codex(merged)
            } else {
                var merged = existingCodex
                merged.openAIAPIKey = merged.openAIAPIKey ?? candidateCodex.openAIAPIKey
                merged.idToken = merged.idToken ?? candidateCodex.idToken
                merged.accountID = merged.accountID ?? candidateCodex.accountID
                merged.userID = merged.userID ?? candidateCodex.userID
                merged.rawTokensExtraJSON = merged.rawTokensExtraJSON ?? candidateCodex.rawTokensExtraJSON
                return .codex(merged)
            }

        case let (.antigravity(existingAgy), .antigravity(candidateAgy)):
            if preferCandidateTokens {
                var merged = candidateAgy
                merged.idToken = merged.idToken ?? existingAgy.idToken
                merged.scope = merged.scope ?? existingAgy.scope
                return .antigravity(merged)
            } else {
                var merged = existingAgy
                merged.idToken = merged.idToken ?? candidateAgy.idToken
                merged.scope = merged.scope ?? candidateAgy.scope
                return .antigravity(merged)
            }

        default:
            return preferCandidateTokens ? candidate : existing
        }
    }

    private static func fallbackMatchingIndex(
        for candidate: AccountProfile,
        in accounts: [AccountProfile]
    ) -> Int? {
        switch candidate.provider {
        case .claude:
            guard let candidateAccountID = normalizedIdentifier(candidate.providerAccountID) else {
                return nil
            }
            let candidateOrgID = normalizedIdentifier(candidate.organizationID)
            for (index, existing) in accounts.enumerated() where existing.provider == .claude {
                guard normalizedIdentifier(existing.providerAccountID) == candidateAccountID else {
                    continue
                }
                let existingOrgID = normalizedIdentifier(existing.organizationID)
                // Match only when at least one side is missing organizationID;
                // never merge two distinct non-nil organization slots.
                if existingOrgID == nil || candidateOrgID == nil {
                    return index
                }
            }
            return nil

        case .codex:
            guard let candidateAccountID = normalizedIdentifier(candidate.providerAccountID) else {
                return nil
            }
            let normalizedCandidateAccountID = candidateAccountID.lowercased()
            let candidateUserID = normalizedIdentifier(candidate.providerUserID)?.lowercased()
            let candidateEmail = normalizedIdentifier(candidate.email)?.lowercased()
            for (index, existing) in accounts.enumerated() where existing.provider == .codex {
                guard normalizedIdentifier(existing.providerAccountID)?.lowercased() == normalizedCandidateAccountID else {
                    continue
                }
                let existingUserID = normalizedIdentifier(existing.providerUserID)?.lowercased()
                let existingEmail = normalizedIdentifier(existing.email)?.lowercased()

                // Never merge two Codex Team seats with conflicting userIDs or emails.
                if let existingUserID, let candidateUserID, existingUserID != candidateUserID {
                    continue
                }
                if let existingEmail, let candidateEmail, existingEmail != candidateEmail {
                    continue
                }

                let oneSideMissingSeatIdentity =
                    (existingUserID == nil && existingEmail == nil)
                    || (candidateUserID == nil && candidateEmail == nil)
                let sameEmailMissingUserID =
                    existingEmail != nil
                    && existingEmail == candidateEmail
                    && (existingUserID == nil || candidateUserID == nil)
                let sameUserIDMissingEmail =
                    existingUserID != nil
                    && existingUserID == candidateUserID
                    && (existingEmail == nil || candidateEmail == nil)

                if oneSideMissingSeatIdentity || sameEmailMissingUserID || sameUserIDMissingEmail {
                    return index
                }
            }
            return nil

        case .antigravity:
            guard let candidateEmail = normalizedIdentifier(candidate.email)?.lowercased() else {
                return nil
            }
            let candidateAccountID = normalizedIdentifier(candidate.providerAccountID)
            for (index, existing) in accounts.enumerated() where existing.provider == .antigravity {
                guard normalizedIdentifier(existing.email)?.lowercased() == candidateEmail else {
                    continue
                }
                let existingAccountID = normalizedIdentifier(existing.providerAccountID)
                // Reconcile by verified email when at least one side lacks a Google sub;
                // never merge two distinct non-nil Google sub IDs.
                if existingAccountID == nil || candidateAccountID == nil {
                    return index
                }
            }
            return nil
        }
    }

    private static func normalizedIdentifier(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func effectiveExpiry(
        profile: AccountProfile,
        credentials: AccountCredentials?
    ) -> Date? {
        let credentialDate: Date?
        switch credentials {
        case let .claude(claude):
            credentialDate = claude.expiresAt
        case let .codex(codex):
            credentialDate = codex.lastRefresh
        case let .antigravity(antigravity):
            credentialDate = antigravity.expiresAt
        case .antigravityOAuthClient, nil:
            credentialDate = nil
        }
        return maxDate(profile.tokenExpiresAt, credentialDate)
    }

    private static func maxDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case let (l?, r?):
            return l >= r ? l : r
        case let (l?, nil):
            return l
        case let (nil, r?):
            return r
        case (nil, nil):
            return nil
        }
    }
}
