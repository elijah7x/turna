import CryptoKit
import Foundation

/// Strictly read-only importer for legacy `Antigravity Tools` data (`~/.antigravity_tools/`)
/// and the local live `agy` CLI state (`gemini/antigravity` Keychain + `~/.gemini/*` + `storage.json`).
///
/// Discards all proxy/gateway/port/routing/weight/blacklist/statistics fields from `Antigravity Tools`.
/// Never modifies source files or Keychain entries; defaults missing `oauth_client_key` to `.enterprise`
/// (marked inferred in stored credentials so refresh may try the alternate client once if needed).
public struct AntigravityToolsImporter: RichLegacyAccountImporter, Sendable {
    private static let antigravityUnifiedAccount = "antigravity-unified"

    public let sourceName: String = "Antigravity Tools"
    public let supportedProviders: [ProviderID] = [.antigravity]

    private let environment: AntigravityEnvironment
    private let sharedKeychainBridge: SharedKeychainBridge
    private let logger: TurnaLogger

    public init(
        environment: AntigravityEnvironment = .live(),
        sharedKeychainBridge: SharedKeychainBridge = SharedKeychainBridge(),
        logger: TurnaLogger = .shared
    ) {
        self.environment = environment
        self.sharedKeychainBridge = sharedKeychainBridge
        self.logger = logger
    }

    public func scanCandidates(now: Date = Date()) async throws -> [DiscoveredImportCandidate] {
        var mergedRecords: [MergedRecord] = []
        var indexBySub: [String: Int] = [:]
        var indexByEmail: [String: Int] = [:]

        // 1. Strictly read-only scan of ~/.antigravity_tools/accounts.json and accounts/<UUID>.json
        let toolsRecords = scanAntigravityToolsDirectory()
        for record in toolsRecords {
            mergeRecord(
                record,
                into: &mergedRecords,
                indexBySub: &indexBySub,
                indexByEmail: &indexByEmail
            )
        }

        // 2. Strictly read-only scan of live agy CLI state
        if let liveRecord = await scanLiveAgyState(preferAuthoritativeKeychain: false) {
            mergeRecord(
                liveRecord,
                into: &mergedRecords,
                indexBySub: &indexBySub,
                indexByEmail: &indexByEmail
            )
        }

        // 3. Finalize candidates with strict oauth_client_key integrity checks
        let candidates = mergedRecords.map { record in
            finalizeCandidate(from: record, now: now)
        }

        logger.info(
            category: "antigravity.importer",
            "Read-only scan discovered \(candidates.count) Antigravity account candidate(s)."
        )
        return candidates
    }

    /// Strictly read-only scan of ONLY the currently active local `agy` CLI login
    /// (`gemini/antigravity` or `gemini/antigravity-unified` Keychain + `~/.gemini/*` + `storage.json`),
    /// without scanning `~/.antigravity_tools/`.
    ///
    /// When `preferAuthoritativeKeychain` is `true` (default), always reads macOS Keychain first and
    /// anchors identity to the highest-priority valid `agy` token source (`priority 0` Keychain >
    /// `priority 1` `antigravity-cli/antigravity-oauth-token` > `priority 2` `jetski-standalone-oauth-token`),
    /// ignoring stale Gemini CLI `~/.gemini/google_accounts.json` / `~/.gemini/oauth_creds.json` entries.
    public func scanLiveCandidateOnly(
        now: Date = Date(),
        preferAuthoritativeKeychain: Bool = true
    ) async -> DiscoveredImportCandidate? {
        guard let liveRecord = await scanLiveAgyState(
            preferAuthoritativeKeychain: preferAuthoritativeKeychain
        ) else {
            return nil
        }
        return finalizeCandidate(from: liveRecord, now: now)
    }

    // MARK: - Antigravity Tools Scan (Read-Only)

    private struct IndexEntry: Sendable {
        let uuid: String
        let email: String?
        let sub: String?
        let label: String?
        let isActive: Bool
        let inlineCredentials: AntigravityOAuthCredentials?
        let oauthClientKey: AntigravityOAuthClientKey?
        let deviceProfile: AntigravityDeviceProfile?
        let projectID: String?
        let tier: SubscriptionTier
        let rawTier: String?
        let isDisabled: Bool
        let isBanned: Bool
        let isValidationBlocked: Bool
        let statusReason: String?
    }

    private func scanAntigravityToolsDirectory() -> [MergedRecord] {
        let toolsDir = environment.antigravityToolsDirURL
        let indexURL = toolsDir.appendingPathComponent("accounts.json", isDirectory: false)
        let accountsDirURL = toolsDir.appendingPathComponent("accounts", isDirectory: true)

        let (indexedEntries, activeRef) = parseAccountsIndex(at: indexURL)
        var entriesByUUID: [String: IndexEntry] = [:]
        var orderedUUIDs: [String] = []
        var seenUUIDs: Set<String> = []

        for entry in indexedEntries {
            let key = entry.uuid.lowercased()
            entriesByUUID[key] = entry
            if seenUUIDs.insert(key).inserted {
                orderedUUIDs.append(entry.uuid)
            }
        }

        // Also discover any per-account <UUID>.json files directly in ~/.antigravity_tools/accounts/
        if let fileURLs = try? FileManager.default.contentsOfDirectory(
            at: accountsDirURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            let jsonFiles = fileURLs
                .filter { $0.pathExtension.lowercased() == "json" }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            for fileURL in jsonFiles {
                let stem = fileURL.deletingPathExtension().lastPathComponent
                let key = stem.lowercased()
                if !stem.isEmpty, seenUUIDs.insert(key).inserted {
                    orderedUUIDs.append(stem)
                }
            }
        }

        var results: [MergedRecord] = []
        results.reserveCapacity(orderedUUIDs.count)

        for rawUUID in orderedUUIDs {
            let lowerUUID = rawUUID.lowercased()
            let indexEntry = entriesByUUID[lowerUUID]
            let accountFileURL = accountsDirURL.appendingPathComponent("\(rawUUID).json", isDirectory: false)
            let fileDict = readJSONObjectIfExists(at: accountFileURL)

            guard indexEntry != nil || fileDict != nil else { continue }

            if let record = buildRecordFromTools(
                uuid: rawUUID,
                indexEntry: indexEntry,
                fileDict: fileDict,
                activeRef: activeRef
            ) {
                results.append(record)
            }
        }

        return results
    }

    private func parseAccountsIndex(at indexURL: URL) -> (entries: [IndexEntry], activeRef: String?) {
        guard let data = try? Data(contentsOf: indexURL),
              let rawJSON = try? JSONSerialization.jsonObject(with: data, options: [])
        else {
            return ([], nil)
        }

        var activeRef: String?
        var rawItems: [(fallbackUUID: String?, dict: [String: Any])] = []

        if let rootDict = rawJSON as? [String: Any] {
            activeRef = AntigravityJSONHelpers.firstNonEmptyString(
                rootDict,
                keys: [
                    "current_agy_account_id",
                    "currentAgyAccountId",
                    "active_account_id",
                    "activeAccountId",
                    "current_account_id",
                    "currentAccountId",
                    "active_id",
                    "activeId",
                    "active_email",
                    "activeEmail",
                    "active",
                ]
            )

            if let accountsArray = rootDict["accounts"] as? [[String: Any]] {
                for item in accountsArray {
                    rawItems.append((nil, item))
                }
            } else if let accountsMap = rootDict["accounts"] as? [String: Any] {
                for key in accountsMap.keys.sorted() {
                    if let dict = accountsMap[key] as? [String: Any] {
                        rawItems.append((key, dict))
                    }
                }
            }
        } else if let rootArray = rawJSON as? [[String: Any]] {
            for item in rootArray {
                rawItems.append((nil, item))
            }
        }

        var entries: [IndexEntry] = []
        entries.reserveCapacity(rawItems.count)

        for (fallbackUUID, dict) in rawItems {
            let uuid = AntigravityJSONHelpers.firstNonEmptyString(
                dict,
                keys: ["id", "uuid", "account_id", "accountId"]
            ) ?? fallbackUUID
            guard let uuid, !uuid.isEmpty else { continue }

            let email = extractEmail(from: dict)
            let sub = AntigravityJSONHelpers.firstNonEmptyString(
                dict,
                keys: ["sub", "google_sub", "google_id", "user_id", "provider_account_id", "providerAccountId"]
            )
            let label = extractLabel(from: dict)
            let explicitActive = (dict["is_active"] as? Bool)
                ?? (dict["isActive"] as? Bool)
                ?? (dict["active"] as? Bool)
                ?? false
            let matchesActiveRef: Bool = {
                guard let activeRef else { return false }
                let normalizedRef = activeRef.lowercased()
                if normalizedRef == uuid.lowercased() { return true }
                if let email, normalizedRef == email.lowercased() { return true }
                return false
            }()

            let inlineCredentials = AntigravityJSONHelpers.parseOAuthTokenObject(dict)
            let oauthClientKey = extractExplicitClientKey(from: dict)
            let deviceProfile = extractDeviceProfile(from: dict)
            let projectID = extractProjectID(from: dict)
            let (tier, rawTier) = extractTier(from: dict)
            let flags = extractStatusFlags(from: dict)

            entries.append(
                IndexEntry(
                    uuid: uuid,
                    email: email,
                    sub: sub,
                    label: label,
                    isActive: explicitActive || matchesActiveRef,
                    inlineCredentials: inlineCredentials,
                    oauthClientKey: oauthClientKey,
                    deviceProfile: deviceProfile,
                    projectID: projectID,
                    tier: tier,
                    rawTier: rawTier,
                    isDisabled: flags.isDisabled,
                    isBanned: flags.isBanned,
                    isValidationBlocked: flags.isValidationBlocked,
                    statusReason: flags.reason
                )
            )
        }

        return (entries, activeRef)
    }

    private func buildRecordFromTools(
        uuid: String,
        indexEntry: IndexEntry?,
        fileDict: [String: Any]?,
        activeRef: String?
    ) -> MergedRecord? {
        // Extract ONLY allowed account fields; all proxy/gateway/port/weight/blacklist/stats keys are discarded.
        let fileCredentials = fileDict.flatMap { AntigravityJSONHelpers.parseOAuthTokenObject($0) }
        let credentials = selectFresherCredentials(primary: fileCredentials, secondary: indexEntry?.inlineCredentials)

        let jwtClaims = AntigravityJSONHelpers.parseJWTPayloadClaims(from: credentials?.idToken)

        let email = fileDict.flatMap { extractEmail(from: $0) }
            ?? indexEntry?.email
            ?? jwtClaims.email

        let sub = fileDict.flatMap {
            AntigravityJSONHelpers.firstNonEmptyString(
                $0,
                keys: ["sub", "google_sub", "google_id", "user_id", "provider_account_id", "providerAccountId"]
            )
        } ?? indexEntry?.sub ?? jwtClaims.sub

        let label = fileDict.flatMap { extractLabel(from: $0) }
            ?? indexEntry?.label
            ?? jwtClaims.name

        let oauthClientKey = fileDict.flatMap { extractExplicitClientKey(from: $0) }
            ?? indexEntry?.oauthClientKey
            ?? credentials.flatMap { AntigravityJSONHelpers.parseOAuthClientKey($0.oauthClientKey) }

        let deviceProfile = fileDict.flatMap { extractDeviceProfile(from: $0) }
            ?? indexEntry?.deviceProfile

        let projectID = fileDict.flatMap { extractProjectID(from: $0) }
            ?? indexEntry?.projectID

        let fileTierInfo = fileDict.map { extractTier(from: $0) } ?? (.unknown, nil)
        let tier = fileTierInfo.0 != .unknown ? fileTierInfo.0 : (indexEntry?.tier ?? .unknown)
        let rawTier = fileTierInfo.1 ?? indexEntry?.rawTier

        let fileFlags = fileDict.map { extractStatusFlags(from: $0) }
            ?? StatusFlags(isDisabled: false, isBanned: false, isValidationBlocked: false, reason: nil)
        let isDisabled = fileFlags.isDisabled || (indexEntry?.isDisabled ?? false)
        let isBanned = fileFlags.isBanned || (indexEntry?.isBanned ?? false)
        let isValidationBlocked = fileFlags.isValidationBlocked || (indexEntry?.isValidationBlocked ?? false)
        let statusReason = fileFlags.reason ?? indexEntry?.statusReason

        let fileActive = (fileDict?["is_active"] as? Bool)
            ?? (fileDict?["isActive"] as? Bool)
            ?? (fileDict?["active"] as? Bool)
            ?? false
        let matchesActiveRef: Bool = {
            guard let activeRef else { return false }
            let lowerRef = activeRef.lowercased()
            if lowerRef == uuid.lowercased() { return true }
            if let email, lowerRef == email.lowercased() { return true }
            return false
        }()
        let isActive = fileActive || (indexEntry?.isActive ?? false) || matchesActiveRef

        guard email != nil || sub != nil || credentials != nil else {
            return nil
        }

        let normalizedCredentials = credentials.map { creds in
            AntigravityOAuthCredentials(
                accessToken: creds.accessToken,
                refreshToken: creds.refreshToken,
                idToken: creds.idToken,
                tokenType: creds.tokenType,
                scope: creds.scope,
                expiresAt: creds.expiresAt,
                oauthClientKey: oauthClientKey?.rawValue ?? ""
            )
        }

        return MergedRecord(
            toolsUUID: uuid,
            sub: sub,
            email: email,
            label: label,
            oauthClientKey: oauthClientKey,
            hasConflictingClientKey: false,
            deviceProfile: deviceProfile,
            projectID: projectID,
            tier: tier,
            rawTier: rawTier,
            credentials: normalizedCredentials,
            importSource: .antigravityTools,
            isCurrentlyActiveInSource: isActive,
            isDisabled: isDisabled,
            isBanned: isBanned,
            isValidationBlocked: isValidationBlocked,
            statusReason: statusReason
        )
    }

    // MARK: - Live agy CLI State Scan (Read-Only)

    private struct LiveTokenCandidate: Sendable {
        let credentials: AntigravityOAuthCredentials
        let email: String?
        let sub: String?
        let name: String?
        let hasConflictingEmailMetadata: Bool
        let sourcePriority: Int
        let isAgySource: Bool
    }

    private func scanLiveAgyState(
        preferAuthoritativeKeychain: Bool = false
    ) async -> MergedRecord? {
        var tokenCandidates: [LiveTokenCandidate] = []

        @discardableResult
        func appendCandidate(from data: Data, priority: Int, isAgySource: Bool) -> Bool {
            guard let parsed = AntigravityJSONHelpers.parseOAuthTokenPayloadWithIdentity(data) else {
                return false
            }
            let claims = AntigravityJSONHelpers.parseJWTPayloadClaims(from: parsed.credentials.idToken)
            let candidateEmail = normalizedNonEmpty(parsed.email)
            let candidateSub = normalizedNonEmpty(parsed.sub) ?? normalizedNonEmpty(claims.sub)
            let candidateName = normalizedNonEmpty(claims.name)
            tokenCandidates.append(
                LiveTokenCandidate(
                    credentials: parsed.credentials,
                    email: candidateEmail,
                    sub: candidateSub,
                    name: candidateName,
                    hasConflictingEmailMetadata: parsed.hasConflictingEmailMetadata,
                    sourcePriority: priority,
                    isAgySource: isAgySource
                )
            )
            return !parsed.hasConflictingEmailMetadata
        }

        // Determine `agy`'s active slotted storage (`antigravity-oauth-token-unified-session` flag file):
        // when present, `agy` reads/writes `gemini/antigravity-unified` and `antigravity-oauth-token-unified`;
        // otherwise it uses the standard `gemini/antigravity` and `antigravity-oauth-token` slot.
        let isUnifiedSessionActive = FileManager.default.fileExists(
            atPath: environment.agyUnifiedSessionFlagURL.path
        )
        let primaryKeychainAccount = isUnifiedSessionActive
            ? Self.antigravityUnifiedAccount
            : TurnaKeychainConstants.antigravityAccount
        let fallbackKeychainAccount = isUnifiedSessionActive
            ? TurnaKeychainConstants.antigravityAccount
            : Self.antigravityUnifiedAccount
        let primaryAgyDiskURL = isUnifiedSessionActive
            ? environment.agyUnifiedOAuthTokenURL
            : environment.agyOAuthTokenURL
        let fallbackAgyDiskURL = isUnifiedSessionActive
            ? environment.agyOAuthTokenURL
            : environment.agyUnifiedOAuthTokenURL

        // 1. Disk token files first (strictly read-only; zero Keychain decrypt prompts on disk-backed setups).
        // 1a. Active `agy` slot disk file (`antigravity-oauth-token` or `-unified`)
        var hasValidPrimaryAgyDisk = false
        if let tokenData = try? Data(contentsOf: primaryAgyDiskURL) {
            hasValidPrimaryAgyDisk = appendCandidate(from: tokenData, priority: 1, isAgySource: true)
        }

        // 1b. Inactive `agy` slot disk file (fallback only when active disk file has no valid candidate)
        if !hasValidPrimaryAgyDisk, let fallbackDiskData = try? Data(contentsOf: fallbackAgyDiskURL) {
            appendCandidate(from: fallbackDiskData, priority: 3, isAgySource: true)
        }

        // 1c. ~/.gemini/jetski-standalone-oauth-token (optional, strictly read-only)
        if let standaloneData = try? Data(contentsOf: environment.jetskiStandaloneOAuthTokenURL) {
            appendCandidate(from: standaloneData, priority: 4, isAgySource: true)
        }

        if !preferAuthoritativeKeychain {
            // 1d. ~/.gemini/oauth_creds.json (Gemini CLI; excluded from explicit `agy` CLI sync so
            //     `agy logout` never falls back to or adopts an unrelated Gemini CLI login).
            if let credsData = try? Data(contentsOf: environment.oauthCredsURL) {
                appendCandidate(from: credsData, priority: 5, isAgySource: false)
            }

            // 1e. ~/.gemini/antigravity/antigravity-oauth-token (legacy directory, strictly read-only)
            if let legacyTokenData = try? Data(contentsOf: environment.legacyAgyOAuthTokenURL) {
                appendCandidate(from: legacyTokenData, priority: 6, isAgySource: false)
            }
        }

        // 1f. ~/.gemini/google_accounts.json (read before Keychain fallback so stale disk files
        //     from a different account do not suppress Keychain lookup for the active account).
        let googleAccountsDict = readJSONObjectIfExists(at: environment.googleAccountsURL)
        let activeEmail = googleAccountsDict.flatMap {
            AntigravityJSONHelpers.firstNonEmptyString($0, keys: ["active"])
        }
        let normalizedActiveEmail = normalizedNonEmpty(activeEmail)
        let activeLower = normalizedActiveEmail?.lowercased()
        let hasMatchingDiskCandidate: Bool = {
            if let activeLower {
                return tokenCandidates.contains { $0.email?.lowercased() == activeLower }
            }
            return !tokenCandidates.isEmpty
        }()

        // 2. Keychain svce='gemini', active slot (`antigravity-unified` when unified session flag exists,
        //    else `antigravity`), falling back to the alternate slot only when the active slot has neither
        //    Keychain nor valid disk credentials.
        if preferAuthoritativeKeychain || !hasMatchingDiskCandidate {
            do {
                if let keychainData = try await sharedKeychainBridge.readSecret(
                    service: TurnaKeychainConstants.antigravityService,
                    account: primaryKeychainAccount,
                    allowInteractivePrompt: preferAuthoritativeKeychain
                ) {
                    appendCandidate(from: keychainData, priority: 0, isAgySource: true)
                } else if !hasValidPrimaryAgyDisk,
                          let fallbackData = try await sharedKeychainBridge.readSecret(
                              service: TurnaKeychainConstants.antigravityService,
                              account: fallbackKeychainAccount,
                              allowInteractivePrompt: preferAuthoritativeKeychain
                          )
                {
                    appendCandidate(from: fallbackData, priority: 2, isAgySource: true)
                }
            } catch {
                logger.warning(
                    category: "antigravity.importer",
                    "Read-only Keychain lookup for live agy state failed: \(error.localizedDescription)"
                )
            }
        }

        // 6. ~/Library/Application Support/antigravity/User/globalStorage/storage.json
        let storageDict = readJSONObjectIfExists(at: environment.storageJSONURL)
        let liveDeviceProfile = storageDict.flatMap { AntigravityJSONHelpers.parseDeviceProfile(from: $0) }

        let sortedByPriority = tokenCandidates.sorted { $0.sourcePriority < $1.sourcePriority }

        let anchorEmail: String?
        let anchorSub: String?
        let sameAccountCandidates: [LiveTokenCandidate]

        if preferAuthoritativeKeychain {
            // `agy login` / `agy logout` only manage `agy`'s own storage slots (Keychain `gemini/antigravity`
            // or `gemini/antigravity-unified`, `antigravity-cli/antigravity-oauth-token`[`-unified`], and
            // `jetski-standalone-oauth-token`) and never update Gemini CLI's `google_accounts.json` or
            // `oauth_creds.json`. Require a valid `agy` token source and never assign unverified
            // `google_accounts.json` email when the token carries no embedded identity.
            let validCandidates = sortedByPriority.filter {
                !$0.hasConflictingEmailMetadata && $0.isAgySource
            }
            let resolvedAnchor = validCandidates.first

            if let resolvedAnchor {
                let anchorHasExplicitIdentity = (resolvedAnchor.email != nil || resolvedAnchor.sub != nil)

                if anchorHasExplicitIdentity {
                    let resolvedAnchorEmail = resolvedAnchor.email
                        ?? resolvedAnchor.sub.flatMap { sub in
                            validCandidates.first(where: { $0.sub == sub && $0.email != nil })?.email
                        }
                    let resolvedAnchorLowerEmail = resolvedAnchorEmail?.lowercased()
                    let resolvedAnchorSub = resolvedAnchor.sub
                        ?? resolvedAnchorLowerEmail.flatMap { lowerEmail in
                            validCandidates.first(where: { $0.email?.lowercased() == lowerEmail && $0.sub != nil })?.sub
                        }

                    anchorEmail = resolvedAnchorEmail
                    anchorSub = resolvedAnchorSub

                    let anchorRefreshTokens = Set(
                        validCandidates.compactMap { cand -> String? in
                            guard !cand.credentials.refreshToken.isEmpty else { return nil }
                            if cand.sourcePriority == resolvedAnchor.sourcePriority {
                                return cand.credentials.refreshToken
                            }
                            if let resolvedAnchorLowerEmail, cand.email?.lowercased() == resolvedAnchorLowerEmail {
                                return cand.credentials.refreshToken
                            }
                            if let resolvedAnchorSub, cand.sub == resolvedAnchorSub {
                                return cand.credentials.refreshToken
                            }
                            return nil
                        }
                    )

                    let distinctEmails = Set(sortedByPriority.compactMap { $0.email?.lowercased() })
                    let distinctSubs = Set(sortedByPriority.compactMap(\.sub))
                    let hasConflictingIdentity = distinctEmails.count > 1
                        || distinctSubs.count > 1
                        || sortedByPriority.contains { cand in
                            if cand.hasConflictingEmailMetadata { return true }
                            if let resolvedAnchorLowerEmail,
                               let candLowerEmail = cand.email?.lowercased(),
                               candLowerEmail != resolvedAnchorLowerEmail
                            {
                                return true
                            }
                            if let resolvedAnchorSub,
                               let candSub = cand.sub,
                               candSub != resolvedAnchorSub
                            {
                                return true
                            }
                            return false
                        }

                    sameAccountCandidates = validCandidates.filter { cand in
                        if cand.sourcePriority == resolvedAnchor.sourcePriority {
                            return true
                        }
                        let candLowerEmail = cand.email?.lowercased()
                        let candSub = cand.sub

                        if let resolvedAnchorLowerEmail, let candLowerEmail, candLowerEmail != resolvedAnchorLowerEmail {
                            return false
                        }
                        if let resolvedAnchorSub, let candSub, candSub != resolvedAnchorSub {
                            return false
                        }
                        if let resolvedAnchorLowerEmail, candLowerEmail == resolvedAnchorLowerEmail {
                            return true
                        }
                        if let resolvedAnchorSub, candSub == resolvedAnchorSub {
                            return true
                        }
                        if candLowerEmail == nil && candSub == nil {
                            guard !hasConflictingIdentity else { return false }
                            return !cand.credentials.refreshToken.isEmpty
                                && anchorRefreshTokens.contains(cand.credentials.refreshToken)
                        }
                        return !cand.credentials.refreshToken.isEmpty
                            && anchorRefreshTokens.contains(cand.credentials.refreshToken)
                    }
                } else {
                    // Valid `agy` token without embedded email/sub: only adopt identity from siblings
                    // sharing the exact same refresh_token; leave email unset until verified by userinfo
                    // so stale `google_accounts.json` can never hijack a newly logged-in token.
                    let anchorRefreshToken = resolvedAnchor.credentials.refreshToken
                    let matchingTokenSiblings = validCandidates.filter { cand in
                        cand.sourcePriority != resolvedAnchor.sourcePriority
                            && !anchorRefreshToken.isEmpty
                            && cand.credentials.refreshToken == anchorRefreshToken
                    }
                    anchorEmail = matchingTokenSiblings.compactMap(\.email).first
                    anchorSub = matchingTokenSiblings.compactMap(\.sub).first
                    sameAccountCandidates = [resolvedAnchor] + matchingTokenSiblings
                }
            } else {
                anchorEmail = nil
                anchorSub = nil
                sameAccountCandidates = []
            }
        } else {
            // Anchor live identity to `google_accounts.json` active email (or highest-priority live candidate),
            // and only merge token files confirmed to belong to the same account identity.
            let anchorCandidate: LiveTokenCandidate? = {
                if let activeLower {
                    if let matching = sortedByPriority.first(where: { $0.email?.lowercased() == activeLower }) {
                        return matching
                    }
                    return nil
                }
                return sortedByPriority.first
            }()

            let resolvedAnchorEmail = normalizedActiveEmail ?? anchorCandidate?.email
            let anchorLowerEmail = resolvedAnchorEmail?.lowercased()
            let resolvedAnchorSub = anchorCandidate?.sub ?? anchorLowerEmail.flatMap { lowerEmail in
                sortedByPriority.first(where: { $0.email?.lowercased() == lowerEmail })?.sub
            }

            anchorEmail = resolvedAnchorEmail
            anchorSub = resolvedAnchorSub

            let distinctCandidateEmails = Set(sortedByPriority.compactMap { $0.email?.lowercased() })
            let distinctCandidateSubs = Set(sortedByPriority.compactMap(\.sub))
            let hasConflictingIdentityInCandidates: Bool = distinctCandidateEmails.count > 1
                || distinctCandidateSubs.count > 1
                || sortedByPriority.contains { cand in
                    if cand.hasConflictingEmailMetadata {
                        return true
                    }
                    if let anchorLowerEmail,
                       let candLowerEmail = cand.email?.lowercased(),
                       candLowerEmail != anchorLowerEmail
                    {
                        return true
                    }
                    if let resolvedAnchorSub,
                       let candSub = cand.sub,
                       candSub != resolvedAnchorSub
                    {
                        return true
                    }
                    return false
                }
            let anchorRefreshTokens = Set(
                sortedByPriority.compactMap { cand -> String? in
                    guard !cand.credentials.refreshToken.isEmpty else { return nil }
                    if let anchorLowerEmail, let candEmail = cand.email?.lowercased(), candEmail == anchorLowerEmail {
                        return cand.credentials.refreshToken
                    }
                    if let resolvedAnchorSub, let candSub = cand.sub, candSub == resolvedAnchorSub {
                        return cand.credentials.refreshToken
                    }
                    if anchorLowerEmail == nil && resolvedAnchorSub == nil,
                       let anchorPriority = anchorCandidate?.sourcePriority,
                       cand.sourcePriority == anchorPriority
                    {
                        return cand.credentials.refreshToken
                    }
                    return nil
                }
            )

            sameAccountCandidates = sortedByPriority.filter { cand in
                let candLowerEmail = cand.email?.lowercased()
                let candSub = cand.sub

                // Reject any explicit identity mismatch.
                if let anchorLowerEmail, let candLowerEmail, candLowerEmail != anchorLowerEmail {
                    return false
                }
                if let resolvedAnchorSub, let candSub, candSub != resolvedAnchorSub {
                    return false
                }

                // If an anchor identity is established, require secondary/legacy files to positively confirm
                // the same account (matching email, matching sub, or matching refresh_token; unlabelled candidates
                // are NEVER attached when any disk/Keychain candidate carries a conflicting identity).
                if anchorLowerEmail != nil || resolvedAnchorSub != nil {
                    if let anchorLowerEmail, candLowerEmail == anchorLowerEmail {
                        return true
                    }
                    if let resolvedAnchorSub, candSub == resolvedAnchorSub {
                        return true
                    }
                    if candLowerEmail == nil && candSub == nil {
                        guard !hasConflictingIdentityInCandidates else {
                            return false
                        }
                        if !cand.credentials.refreshToken.isEmpty && anchorRefreshTokens.contains(cand.credentials.refreshToken) {
                            return true
                        }
                        return cand.sourcePriority <= 1 && anchorCandidate == nil
                    }
                    return !cand.credentials.refreshToken.isEmpty && anchorRefreshTokens.contains(cand.credentials.refreshToken)
                }

                // Without an anchor email or sub, never combine arbitrary candidates indiscriminately:
                // keep only the single anchor source or unlabelled candidates sharing the exact same refresh_token.
                guard let anchorCandidate else {
                    return false
                }
                if cand.sourcePriority == anchorCandidate.sourcePriority {
                    return true
                }
                if !cand.hasConflictingEmailMetadata,
                   candLowerEmail == nil,
                   candSub == nil,
                   !cand.credentials.refreshToken.isEmpty,
                   anchorRefreshTokens.contains(cand.credentials.refreshToken)
                {
                    return true
                }
                return false
            }
        }

        let mergedLiveToken = combineLiveTokenCandidates(sameAccountCandidates.map(\.credentials))
        let jwtClaims = AntigravityJSONHelpers.parseJWTPayloadClaims(from: mergedLiveToken?.idToken)
        let matchedName = sameAccountCandidates.compactMap(\.name).first ?? jwtClaims.name

        let resolvedEmail = anchorEmail ?? jwtClaims.email
        let resolvedSub = anchorSub ?? jwtClaims.sub
        let explicitClientKey = mergedLiveToken.flatMap { AntigravityJSONHelpers.parseOAuthClientKey($0.oauthClientKey) }

        if preferAuthoritativeKeychain {
            guard mergedLiveToken != nil else {
                return nil
            }
        } else {
            guard resolvedEmail != nil || resolvedSub != nil || mergedLiveToken != nil else {
                return nil
            }
        }

        return MergedRecord(
            toolsUUID: nil,
            sub: resolvedSub,
            email: resolvedEmail,
            label: matchedName ?? resolvedEmail,
            oauthClientKey: explicitClientKey,
            hasConflictingClientKey: false,
            deviceProfile: liveDeviceProfile,
            projectID: nil,
            tier: .unknown,
            rawTier: nil,
            credentials: mergedLiveToken,
            importSource: .liveDetected,
            isCurrentlyActiveInSource: true,
            isDisabled: false,
            isBanned: false,
            isValidationBlocked: false,
            statusReason: nil
        )
    }

    private func combineLiveTokenCandidates(
        _ candidates: [AntigravityOAuthCredentials]
    ) -> AntigravityOAuthCredentials? {
        guard !candidates.isEmpty else { return nil }

        let sorted = candidates.sorted { lhs, rhs in
            let lhsExp = lhs.expiresAt?.timeIntervalSince1970 ?? -.infinity
            let rhsExp = rhs.expiresAt?.timeIntervalSince1970 ?? -.infinity
            if lhsExp != rhsExp {
                return lhsExp > rhsExp
            }
            let lhsCompleteness = (!lhs.accessToken.isEmpty ? 1 : 0) + (!lhs.refreshToken.isEmpty ? 2 : 0)
            let rhsCompleteness = (!rhs.accessToken.isEmpty ? 1 : 0) + (!rhs.refreshToken.isEmpty ? 2 : 0)
            return lhsCompleteness > rhsCompleteness
        }

        var best = sorted[0]
        for fallback in sorted.dropFirst() {
            if best.accessToken.isEmpty && !fallback.accessToken.isEmpty {
                best.accessToken = fallback.accessToken
            }
            if best.refreshToken.isEmpty && !fallback.refreshToken.isEmpty {
                best.refreshToken = fallback.refreshToken
            }
            if best.idToken == nil, let idToken = fallback.idToken {
                best.idToken = idToken
            }
            if best.scope == nil, let scope = fallback.scope {
                best.scope = scope
            }
            if best.expiresAt == nil, let expiresAt = fallback.expiresAt {
                best.expiresAt = expiresAt
            }
            if best.oauthClientKey.isEmpty, !fallback.oauthClientKey.isEmpty {
                best.oauthClientKey = fallback.oauthClientKey
            }
        }
        return best
    }

    // MARK: - Deduplication & Merge

    private struct MergedRecord: Sendable {
        var toolsUUID: String?
        var sub: String?
        var email: String?
        var label: String?
        var oauthClientKey: AntigravityOAuthClientKey?
        var hasConflictingClientKey: Bool
        var deviceProfile: AntigravityDeviceProfile?
        var projectID: String?
        var tier: SubscriptionTier
        var rawTier: String?
        var credentials: AntigravityOAuthCredentials?
        var importSource: AccountImportSource
        var isCurrentlyActiveInSource: Bool
        var isDisabled: Bool
        var isBanned: Bool
        var isValidationBlocked: Bool
        var statusReason: String?
    }

    private func mergeRecord(
        _ incoming: MergedRecord,
        into records: inout [MergedRecord],
        indexBySub: inout [String: Int],
        indexByEmail: inout [String: Int]
    ) {
        let normalizedSub = normalizedNonEmpty(incoming.sub)
        let normalizedEmail = normalizedNonEmpty(incoming.email)?.lowercased()

        let existingIndex: Int? = {
            if let normalizedSub, let idx = indexBySub[normalizedSub] {
                return idx
            }
            if let normalizedEmail, let idx = indexByEmail[normalizedEmail] {
                return idx
            }
            return nil
        }()

        guard let existingIndex else {
            let newIndex = records.count
            records.append(incoming)
            if let normalizedSub {
                indexBySub[normalizedSub] = newIndex
            }
            if let normalizedEmail {
                indexByEmail[normalizedEmail] = newIndex
            }
            return
        }

        var current = records[existingIndex]
        let wasLiveDetected = (current.importSource == .liveDetected)

        // 1. Preserve Antigravity Tools UUID & importSource precedence.
        if current.toolsUUID == nil, let incomingUUID = incoming.toolsUUID {
            current.toolsUUID = incomingUUID
        }
        if current.importSource != .antigravityTools && incoming.importSource == .antigravityTools {
            current.importSource = .antigravityTools
        }

        // 2. Enrich identity fields without losing existing values.
        if current.sub == nil, let sub = normalizedSub {
            current.sub = sub
        }
        if current.email == nil, let email = incoming.email {
            current.email = email
        }
        if normalizedNonEmpty(current.label) == nil, let label = normalizedNonEmpty(incoming.label) {
            current.label = label
        } else if wasLiveDetected && incoming.importSource == .antigravityTools,
                  let toolsLabel = normalizedNonEmpty(incoming.label)
        {
            current.label = toolsLabel
        }

        // 3. Preserve explicit oauth_client_key strictly; flag conflict without mixing.
        let clientKeysCompatible: Bool
        switch (current.oauthClientKey, incoming.oauthClientKey) {
        case let (existingKey?, incomingKey?):
            if existingKey == incomingKey {
                clientKeysCompatible = true
            } else {
                current.hasConflictingClientKey = true
                clientKeysCompatible = false
            }
        case (_?, nil):
            clientKeysCompatible = true
        case (nil, let incomingKey?):
            current.oauthClientKey = incomingKey
            clientKeysCompatible = true
        case (nil, nil):
            clientKeysCompatible = true
        }

        // 4. Preserve per-account device_profile (Antigravity Tools profile takes priority over live storage.json).
        if current.deviceProfile == nil, let incomingDeviceProfile = incoming.deviceProfile {
            current.deviceProfile = incomingDeviceProfile
        } else if wasLiveDetected && incoming.importSource == .antigravityTools,
                  let toolsDeviceProfile = incoming.deviceProfile
        {
            current.deviceProfile = toolsDeviceProfile
        }

        // 5. Enrich project_id, tier, and account status flags.
        if current.projectID == nil, let projectID = incoming.projectID {
            current.projectID = projectID
        }
        if current.tier == .unknown && incoming.tier != .unknown {
            current.tier = incoming.tier
        }
        if current.rawTier == nil, let rawTier = incoming.rawTier {
            current.rawTier = rawTier
        }
        if incoming.isDisabled {
            current.isDisabled = true
        }
        if incoming.isBanned {
            current.isBanned = true
        }
        if incoming.isValidationBlocked {
            current.isValidationBlocked = true
        }
        if current.statusReason == nil, let reason = incoming.statusReason {
            current.statusReason = reason
        }

        // 6. Keep fresher credentials when oauth_client_key is compatible.
        if clientKeysCompatible {
            current.credentials = mergeCompatibleCredentials(
                existing: current.credentials,
                incoming: incoming.credentials,
                resolvedClientKey: current.oauthClientKey
            )
        } else if let existingCreds = current.credentials {
            var aligned = existingCreds
            aligned.oauthClientKey = current.oauthClientKey?.rawValue ?? ""
            current.credentials = aligned
        }

        // 7. Preserve active flag (live agy active state marks the account active).
        if incoming.isCurrentlyActiveInSource {
            current.isCurrentlyActiveInSource = true
        }

        records[existingIndex] = current

        if let sub = normalizedNonEmpty(current.sub) {
            indexBySub[sub] = existingIndex
        }
        if let email = normalizedNonEmpty(current.email)?.lowercased() {
            indexByEmail[email] = existingIndex
        }
    }

    private func mergeCompatibleCredentials(
        existing: AntigravityOAuthCredentials?,
        incoming: AntigravityOAuthCredentials?,
        resolvedClientKey: AntigravityOAuthClientKey?
    ) -> AntigravityOAuthCredentials? {
        guard let selected = selectFresherCredentials(primary: existing, secondary: incoming) else {
            return nil
        }
        let other = (selected == existing) ? incoming : existing
        return AntigravityOAuthCredentials(
            accessToken: selected.accessToken.isEmpty ? (other?.accessToken ?? "") : selected.accessToken,
            refreshToken: selected.refreshToken.isEmpty ? (other?.refreshToken ?? "") : selected.refreshToken,
            idToken: selected.idToken ?? other?.idToken,
            tokenType: selected.tokenType,
            scope: selected.scope ?? other?.scope,
            expiresAt: selected.expiresAt ?? other?.expiresAt,
            oauthClientKey: resolvedClientKey?.rawValue ?? ""
        )
    }

    private func selectFresherCredentials(
        primary: AntigravityOAuthCredentials?,
        secondary: AntigravityOAuthCredentials?
    ) -> AntigravityOAuthCredentials? {
        switch (primary, secondary) {
        case (nil, nil):
            return nil
        case let (lhs?, nil):
            return lhs
        case let (nil, rhs?):
            return rhs
        case let (lhs?, rhs?):
            switch (lhs.expiresAt, rhs.expiresAt) {
            case let (lExp?, rExp?):
                return rExp > lExp ? rhs : lhs
            case (nil, _?):
                return rhs
            case (_?, nil):
                return lhs
            case (nil, nil):
                if lhs.refreshToken.isEmpty && !rhs.refreshToken.isEmpty {
                    return rhs
                }
                if lhs.accessToken.isEmpty && !rhs.accessToken.isEmpty {
                    return rhs
                }
                return lhs
            }
        }
    }

    private func finalizeCandidate(from record: MergedRecord, now: Date) -> DiscoveredImportCandidate {
        let accountID = makeAccountID(from: record)
        let displayLabel = normalizedNonEmpty(record.label)
            ?? normalizedNonEmpty(record.email)
            ?? normalizedNonEmpty(record.sub)
            ?? accountID.rawValue

        // Default missing oauth_client_key to .enterprise while leaving stored credential oauthClientKey
        // empty ("") so AntigravityAdapter recognizes it as inferred and may retry .gcp once on unauthorized_client.
        let resolvedProfileClientKey: AntigravityOAuthClientKey = record.oauthClientKey ?? .enterprise
        let storedCredentialClientKey: String = record.oauthClientKey?.rawValue ?? ""

        let isEnabled: Bool
        let health: AccountHealth
        let quarantine: QuarantineInfo?

        if record.isBanned {
            isEnabled = !record.isDisabled
            health = .quarantined
            quarantine = QuarantineInfo(
                reasonCode: .accountSuspended,
                message: record.statusReason ?? "Account is flagged as banned/suspended in Antigravity Tools.",
                quarantinedAt: now
            )
        } else if record.isValidationBlocked {
            isEnabled = !record.isDisabled
            health = .quarantined
            quarantine = QuarantineInfo(
                reasonCode: .validationBlocked,
                message: record.statusReason ?? "Account requires verification in Antigravity Tools.",
                quarantinedAt: now
            )
        } else if record.isDisabled {
            isEnabled = false
            health = .disabled
            quarantine = nil
        } else {
            isEnabled = true
            health = record.isCurrentlyActiveInSource ? .active : .ready
            quarantine = nil
        }

        let effectiveIsActiveInSource = record.isCurrentlyActiveInSource
            && !record.isDisabled
            && !record.isBanned
            && !record.isValidationBlocked

        let profile = AccountProfile(
            id: accountID,
            provider: .antigravity,
            label: displayLabel,
            email: normalizedNonEmpty(record.email),
            plan: record.rawTier,
            isEnabled: isEnabled,
            providerAccountID: normalizedNonEmpty(record.sub),
            subscriptionTier: record.tier,
            rawTier: record.rawTier,
            oauthClientKey: resolvedProfileClientKey,
            health: health,
            quarantine: quarantine,
            importSource: record.importSource,
            tokenExpiresAt: record.credentials?.expiresAt,
            deviceProfile: record.deviceProfile,
            cloudCompanionProjectID: record.projectID,
            createdAt: now,
            updatedAt: now
        )

        var attentionMessages: [String] = []
        if record.hasConflictingClientKey {
            attentionMessages.append(
                "Account '\(displayLabel)' uses different sign-in channels in Antigravity Tools and local agy; confirm whether it belongs to Enterprise or GCP."
            )
        }
        let attentionMessage = attentionMessages.isEmpty ? nil : attentionMessages.joined(separator: " ")

        let wrappedCredentials: AccountCredentials? = record.credentials.map { creds in
            var aligned = creds
            aligned.oauthClientKey = storedCredentialClientKey
            return .antigravity(aligned)
        }

        return DiscoveredImportCandidate(
            id: profile.deduplicationKey,
            profile: profile,
            credentials: wrappedCredentials,
            sourceName: sourceName,
            isCurrentlyActiveInSource: effectiveIsActiveInSource,
            attentionMessage: attentionMessage
        )
    }

    private func makeAccountID(from record: MergedRecord) -> AccountID {
        if let uuid = normalizedNonEmpty(record.toolsUUID) {
            return AccountID("antigravity-\(uuid.lowercased())")
        }
        let seed = normalizedNonEmpty(record.sub)
            ?? normalizedNonEmpty(record.email)?.lowercased()
            ?? normalizedNonEmpty(record.credentials?.refreshToken)
            ?? normalizedNonEmpty(record.credentials?.accessToken)
            ?? "live-unknown"
        let digest = SHA256.hash(data: Data(seed.utf8))
        let hexPrefix = digest.prefix(6).map { String(format: "%02x", $0) }.joined()
        return AccountID("antigravity-live-\(hexPrefix)")
    }

    // MARK: - JSON Extraction Helpers (Strictly Read-Only, Proxy Fields Discarded)

    private func readJSONObjectIfExists(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
        else {
            return nil
        }
        return object
    }

    private struct StatusFlags: Sendable {
        let isDisabled: Bool
        let isBanned: Bool
        let isValidationBlocked: Bool
        let reason: String?
    }

    private func extractEmail(from dict: [String: Any]) -> String? {
        if let direct = AntigravityJSONHelpers.firstNonEmptyString(
            dict,
            keys: ["email", "account_email", "user_email", "id_token_email", "idTokenEmail"]
        ) {
            return direct
        }
        if let token = dict["token"] as? [String: Any] {
            return AntigravityJSONHelpers.firstNonEmptyString(
                token,
                keys: ["email", "id_token_email", "idTokenEmail", "account_email", "user_email"]
            )
        }
        return nil
    }

    private func extractLabel(from dict: [String: Any]) -> String? {
        AntigravityJSONHelpers.firstNonEmptyString(
            dict,
            keys: ["custom_label", "customLabel", "label", "display_name", "displayName", "name", "remark", "note"]
        )
    }

    private func extractStatusFlags(from dict: [String: Any]) -> StatusFlags {
        let quota = dict["quota"] as? [String: Any]

        let isDisabled = (dict["disabled"] as? Bool == true)
            || (dict["is_disabled"] as? Bool == true)
            || (dict["isDisabled"] as? Bool == true)

        var isBanned = (dict["banned"] as? Bool == true)
            || (dict["is_banned"] as? Bool == true)
            || (dict["isBanned"] as? Bool == true)
            || (dict["suspended"] as? Bool == true)
            || (dict["account_suspended"] as? Bool == true)
            || (quota?["is_forbidden"] as? Bool == true)

        let validationURL = AntigravityJSONHelpers.firstNonEmptyString(
            dict,
            keys: ["validation_url", "validationUrl"]
        ) ?? quota.flatMap { AntigravityJSONHelpers.firstNonEmptyString($0, keys: ["validation_url", "validationUrl"]) }

        var isValidationBlocked = (dict["validation_blocked"] as? Bool == true)
            || (dict["validationBlocked"] as? Bool == true)
            || (quota?["validation_blocked"] as? Bool == true)
            || (quota?["validationBlocked"] as? Bool == true)
            || (validationURL != nil)

        let reason = AntigravityJSONHelpers.firstNonEmptyString(
            dict,
            keys: ["ban_reason", "banReason", "disabled_reason", "disabledReason", "validation_reason", "validationReason"]
        )

        if let lowerReason = reason?.lowercased() {
            if lowerReason.contains("validation") || lowerReason.contains("verify") {
                isValidationBlocked = true
            }
            if lowerReason.contains("ban") || lowerReason.contains("suspend") || lowerReason.contains("tos") {
                isBanned = true
            }
        }

        return StatusFlags(
            isDisabled: isDisabled,
            isBanned: isBanned,
            isValidationBlocked: isValidationBlocked,
            reason: reason
        )
    }

    private func extractExplicitClientKey(from dict: [String: Any]) -> AntigravityOAuthClientKey? {
        if let raw = AntigravityJSONHelpers.firstNonEmptyString(
            dict,
            keys: ["oauth_client_key", "oauthClientKey", "auth_method", "authMethod"]
        ),
           let parsed = AntigravityJSONHelpers.parseOAuthClientKey(raw)
        {
            return parsed
        }
        if let tokenDict = dict["token"] as? [String: Any],
           let raw = AntigravityJSONHelpers.firstNonEmptyString(
               tokenDict,
               keys: ["oauth_client_key", "oauthClientKey", "auth_method", "authMethod"]
           ),
           let parsed = AntigravityJSONHelpers.parseOAuthClientKey(raw)
        {
            return parsed
        }
        return nil
    }

    private func extractDeviceProfile(from dict: [String: Any]) -> AntigravityDeviceProfile? {
        if let nested = (dict["device_profile"] as? [String: Any])
            ?? (dict["deviceProfile"] as? [String: Any]),
           let parsed = AntigravityJSONHelpers.parseDeviceProfile(from: nested)
        {
            return parsed
        }
        return AntigravityJSONHelpers.parseDeviceProfile(from: dict)
    }

    private func extractProjectID(from dict: [String: Any]) -> String? {
        if let direct = AntigravityJSONHelpers.firstNonEmptyString(
            dict,
            keys: ["project_id", "projectId", "cloudCompanionProjectID", "cloud_companion_project_id"]
        ) {
            return direct
        }
        if let token = dict["token"] as? [String: Any],
           let nested = AntigravityJSONHelpers.firstNonEmptyString(
               token,
               keys: ["project_id", "projectId", "cloudCompanionProjectID", "cloud_companion_project_id"]
           )
        {
            return nested
        }
        if let project = AntigravityAdapter.parseCloudCompanionProjectID(from: dict) {
            return project
        }
        if let quota = dict["quota"] as? [String: Any],
           let nested = AntigravityJSONHelpers.firstNonEmptyString(
               quota,
               keys: ["project_id", "projectId"]
           )
        {
            return nested
        }
        return nil
    }

    private func extractTier(from dict: [String: Any]) -> (SubscriptionTier, String?) {
        let candidateKeys = [
            "tier",
            "subscription_tier",
            "subscriptionTier",
            "raw_tier",
            "rawTier",
            "plan",
            "paid_tier",
            "paidTier",
            "current_tier",
            "currentTier",
        ]
        var fallbackRaw: String?

        for key in candidateKeys {
            if let str = dict[key] as? String,
               let trimmed = normalizedNonEmpty(str)
            {
                if fallbackRaw == nil { fallbackRaw = trimmed }
                let normalized = AntigravityJSONHelpers.normalizeSubscriptionTier(raw: trimmed, fallbackName: nil)
                if normalized != .unknown {
                    return (normalized, trimmed)
                }
            } else if let obj = dict[key] as? [String: Any] {
                let id = AntigravityJSONHelpers.firstNonEmptyString(obj, keys: ["id"])
                let name = AntigravityJSONHelpers.firstNonEmptyString(obj, keys: ["name"])
                if let raw = id ?? name {
                    if fallbackRaw == nil { fallbackRaw = raw }
                    let normalized = AntigravityJSONHelpers.normalizeSubscriptionTier(raw: raw, fallbackName: name)
                    if normalized != .unknown {
                        return (normalized, raw)
                    }
                }
            }
        }

        if let quota = dict["quota"] as? [String: Any] {
            let quotaRawTier = AntigravityJSONHelpers.firstNonEmptyString(
                quota,
                keys: ["raw_tier", "rawTier"]
            )
            let quotaTier = AntigravityJSONHelpers.firstNonEmptyString(
                quota,
                keys: ["subscription_tier", "subscriptionTier", "tier"]
            )
            if let primaryRaw = quotaRawTier ?? quotaTier {
                if fallbackRaw == nil { fallbackRaw = primaryRaw }
                let normalized = AntigravityJSONHelpers.normalizeSubscriptionTier(
                    raw: quotaRawTier ?? quotaTier,
                    fallbackName: quotaTier
                )
                if normalized != .unknown {
                    return (normalized, primaryRaw)
                }
            }
            if let quotaTier {
                if fallbackRaw == nil { fallbackRaw = quotaTier }
                let normalized = AntigravityJSONHelpers.normalizeSubscriptionTier(raw: quotaTier, fallbackName: nil)
                if normalized != .unknown {
                    return (normalized, quotaRawTier ?? quotaTier)
                }
            }
        }

        return (.unknown, fallbackRaw)
    }

    private func normalizedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
