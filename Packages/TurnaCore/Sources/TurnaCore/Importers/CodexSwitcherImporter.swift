import Foundation

/// Strictly read-only importer for `Codex Account Switcher` and live `~/.codex/auth.json`.
public struct CodexSwitcherImporter: RichLegacyAccountImporter, Sendable {
    public let sourceName = "Codex Account Switcher"
    public let supportedProviders: [ProviderID] = [.codex]

    private let explicitSwitcherDirectoryURL: URL?
    private let primarySwitcherDirectoryURL: URL
    private let liteSwitcherDirectoryURL: URL
    private let liveAuthFileURL: URL

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        switcherDirectoryURL: URL? = nil,
        liveAuthFileURL: URL? = nil,
        codexHomeEnvironmentProvider: (@Sendable () -> String?)? = nil
    ) {
        let normalizedHome = homeDirectory.standardizedFileURL
        let appSupport = normalizedHome
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
        self.explicitSwitcherDirectoryURL = switcherDirectoryURL?.standardizedFileURL
        self.primarySwitcherDirectoryURL = appSupport
            .appendingPathComponent("Codex Account Switcher", isDirectory: true)
            .standardizedFileURL
        self.liteSwitcherDirectoryURL = appSupport
            .appendingPathComponent("Codex Account Switcher Lite", isDirectory: true)
            .standardizedFileURL

        if let liveAuthFileURL {
            self.liveAuthFileURL = liveAuthFileURL.standardizedFileURL
        } else {
            let envCodexHome: String?
            if let codexHomeEnvironmentProvider {
                envCodexHome = codexHomeEnvironmentProvider()
            } else if normalizedHome == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL {
                envCodexHome = ProcessInfo.processInfo.environment["CODEX_HOME"]
            } else {
                envCodexHome = nil
            }
            self.liveAuthFileURL = CodexAuthCodec.resolveCodexHomeDirectory(
                homeDirectory: normalizedHome,
                environmentCodexHome: envCodexHome
            ).appendingPathComponent("auth.json", isDirectory: false)
        }
    }

    private func resolveSwitcherDirectoryURL() -> URL {
        if let explicitSwitcherDirectoryURL {
            return explicitSwitcherDirectoryURL
        }
        if hasSwitcherData(at: primarySwitcherDirectoryURL) {
            return primarySwitcherDirectoryURL
        }
        if hasSwitcherData(at: liteSwitcherDirectoryURL) {
            return liteSwitcherDirectoryURL
        }
        return primarySwitcherDirectoryURL
    }

    private func hasSwitcherData(at directoryURL: URL) -> Bool {
        let indexURL = directoryURL.appendingPathComponent("accounts.json", isDirectory: false)
        if FileManager.default.fileExists(atPath: indexURL.path) {
            return true
        }
        let accountsRootURL = directoryURL.appendingPathComponent("accounts", isDirectory: true)
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: accountsRootURL.path),
           entries.contains(where: { !$0.hasPrefix(".") })
        {
            return true
        }
        return false
    }

    public func scanCandidates(now: Date = Date()) async throws -> [DiscoveredImportCandidate] {
        var collected: [DiscoveredImportCandidate] = []
        var visitedSubdirIDs = Set<String>()

        let switcherDirectoryURL = resolveSwitcherDirectoryURL()
        let accountsIndexURL = switcherDirectoryURL.appendingPathComponent("accounts.json", isDirectory: false)
        let accountsRootURL = switcherDirectoryURL.appendingPathComponent("accounts", isDirectory: true)

        let index = readAccountsIndex(at: accountsIndexURL)
        let anyDirectoryMatchedActiveID = index.activeID.map { activeID in
            index.entries.contains { $0.directoryID == activeID }
        } ?? false

        for (idx, entry) in index.entries.enumerated() {
            visitedSubdirIDs.insert(entry.directoryID)
            let authURL = accountsRootURL
                .appendingPathComponent(entry.directoryID, isDirectory: true)
                .appendingPathComponent("auth.json", isDirectory: false)

            let parsedAuth = readAuthFile(at: authURL)
            let normalizedIndexActiveID = CodexAuthCodec.normalizedLowercase(index.activeID)
            let isActive = entry.isActive
                || (index.activeID != nil && (
                    index.activeID == entry.directoryID
                        || (!anyDirectoryMatchedActiveID
                            && normalizedIndexActiveID != nil
                            && normalizedIndexActiveID == CodexAuthCodec.normalizedLowercase(entry.accountID))
                ))
            let priority = entry.priority ?? (100 + idx * 10)
            let candidate = buildCandidate(
                idHint: entry.directoryID,
                labelHint: entry.label,
                emailHint: entry.email,
                accountIDHint: entry.accountID,
                userIDHint: entry.userID,
                planHint: entry.plan,
                priority: priority,
                importSource: .codexSwitcher,
                isActive: isActive,
                parsedAuth: parsedAuth,
                missingAuthMessage: parsedAuth == nil
                    ? "Codex Account Switcher entry '\(entry.label ?? entry.directoryID)' is missing readable auth.json."
                    : nil,
                now: now
            )
            collected.append(candidate)
        }

        // Also scan any unindexed `<UUID>/auth.json` subdirectories in read-only mode.
        if let dirNames = try? FileManager.default.contentsOfDirectory(atPath: accountsRootURL.path) {
            for dirName in dirNames.sorted() where !dirName.hasPrefix(".") && !visitedSubdirIDs.contains(dirName) {
                let authURL = accountsRootURL
                    .appendingPathComponent(dirName, isDirectory: true)
                    .appendingPathComponent("auth.json", isDirectory: false)
                guard let parsedAuth = readAuthFile(at: authURL) else { continue }
                let normalizedIndexActiveID = CodexAuthCodec.normalizedLowercase(index.activeID)
                let isActive = index.activeID != nil
                    && (index.activeID == dirName
                        || (!anyDirectoryMatchedActiveID
                            && normalizedIndexActiveID != nil
                            && normalizedIndexActiveID == CodexAuthCodec.normalizedLowercase(parsedAuth.effectiveAccountID)))
                let candidate = buildCandidate(
                    idHint: dirName,
                    labelHint: nil,
                    emailHint: nil,
                    accountIDHint: nil,
                    userIDHint: nil,
                    planHint: nil,
                    priority: 500,
                    importSource: .codexSwitcher,
                    isActive: isActive,
                    parsedAuth: parsedAuth,
                    missingAuthMessage: nil,
                    now: now
                )
                collected.append(candidate)
            }
        }

        // Live `auth.json` fallback (also provides freshest token & authoritative active signal).
        let liveAuth = readAuthFile(at: liveAuthFileURL)
        if let liveAuth {
            let liveCandidate = buildCandidate(
                idHint: nil,
                labelHint: nil,
                emailHint: nil,
                accountIDHint: nil,
                userIDHint: nil,
                planHint: nil,
                priority: 100,
                importSource: .liveDetected,
                isActive: true,
                parsedAuth: liveAuth,
                missingAuthMessage: nil,
                now: now
            )
            collected.append(liveCandidate)
        }

        var deduplicated = deduplicate(collected)

        // When live auth.json is readable, clear stale Switcher active flags on non-matching entries.
        if let liveAuth {
            for idx in deduplicated.indices {
                let profile = deduplicated[idx].profile
                let matchesLive = CodexAuthCodec.matchesIdentity(
                    parsed: liveAuth,
                    accountID: profile.providerAccountID,
                    userID: profile.providerUserID,
                    email: profile.email
                )
                deduplicated[idx].isCurrentlyActiveInSource = matchesLive
            }
        }

        return deduplicated.sorted { lhs, rhs in
            if lhs.profile.priority != rhs.profile.priority {
                return lhs.profile.priority < rhs.profile.priority
            }
            if lhs.profile.label != rhs.profile.label {
                return lhs.profile.label.localizedCaseInsensitiveCompare(rhs.profile.label) == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    // MARK: - Accounts Index Parsing

    private struct IndexedAccountEntry {
        let directoryID: String
        let label: String?
        let email: String?
        let accountID: String?
        let userID: String?
        let plan: String?
        let priority: Int?
        let isActive: Bool
    }

    private struct ParsedAccountsIndex {
        var activeID: String?
        var entries: [IndexedAccountEntry]
    }

    private func readAccountsIndex(at url: URL) -> ParsedAccountsIndex {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONDecoder().decode(JSONValue.self, from: data)
        else {
            return ParsedAccountsIndex(activeID: nil, entries: [])
        }

        switch root {
        case let .array(items):
            let entries = items.enumerated().compactMap { parseIndexEntry($0.element, fallbackID: nil, fallbackIndex: $0.offset) }
            return ParsedAccountsIndex(activeID: nil, entries: entries)

        case let .object(dict):
            let activeID = CodexAuthCodec.nonEmpty(dict["activeAccountID"]?.stringValue)
                ?? CodexAuthCodec.nonEmpty(dict["activeAccountId"]?.stringValue)
                ?? CodexAuthCodec.nonEmpty(dict["active_account_id"]?.stringValue)
                ?? CodexAuthCodec.nonEmpty(dict["currentAccountID"]?.stringValue)
                ?? CodexAuthCodec.nonEmpty(dict["currentAccountId"]?.stringValue)
                ?? CodexAuthCodec.nonEmpty(dict["activeID"]?.stringValue)
                ?? CodexAuthCodec.nonEmpty(dict["activeId"]?.stringValue)

            let explicitOrder: [String]
            if case let .array(orderArr)? = dict["order"] ?? dict["sequence"] {
                explicitOrder = orderArr.compactMap(\.stringValue)
            } else {
                explicitOrder = []
            }

            var entries: [IndexedAccountEntry] = []
            if case let .array(arr)? = dict["accounts"] {
                entries = arr.enumerated().compactMap { parseIndexEntry($0.element, fallbackID: nil, fallbackIndex: $0.offset) }
            } else if case let .object(map)? = dict["accounts"] {
                let orderedKeys = explicitOrder.filter { map[$0] != nil }
                    + map.keys.filter { !explicitOrder.contains($0) }.sorted()
                entries = orderedKeys.enumerated().compactMap { idx, key in
                    map[key].flatMap { parseIndexEntry($0, fallbackID: key, fallbackIndex: idx) }
                }
            }

            return ParsedAccountsIndex(activeID: activeID, entries: entries)

        default:
            return ParsedAccountsIndex(activeID: nil, entries: [])
        }
    }

    private func parseIndexEntry(_ value: JSONValue, fallbackID: String?, fallbackIndex: Int) -> IndexedAccountEntry? {
        guard let obj = value.objectValue else { return nil }
        let directoryID = CodexAuthCodec.nonEmpty(obj["uuid"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["id"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["dir"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["folder"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(fallbackID)
        guard let directoryID else { return nil }

        let label = CodexAuthCodec.nonEmpty(obj["note"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["label"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["displayName"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["display_name"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["name"]?.stringValue)
        let email = CodexAuthCodec.nonEmpty(obj["email"]?.stringValue)
        let accountID = CodexAuthCodec.nonEmpty(obj["accountID"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["account_id"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["accountId"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["chatgptAccountID"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["chatgptAccountId"]?.stringValue)
        let userID = CodexAuthCodec.nonEmpty(obj["userID"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["user_id"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["userId"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["chatgptUserID"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["chatgpt_user_id"]?.stringValue)
        let plan = CodexAuthCodec.nonEmpty(obj["planType"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["plan_type"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["plan"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["subscriptionTier"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["subscription_tier"]?.stringValue)
            ?? CodexAuthCodec.nonEmpty(obj["tier"]?.stringValue)
        let priority = obj["priority"]?.intValue ?? obj["sortOrder"]?.intValue ?? obj["order"]?.intValue
        let isActive = obj["isActive"]?.boolValue ?? obj["active"]?.boolValue ?? false

        return IndexedAccountEntry(
            directoryID: directoryID,
            label: label,
            email: email,
            accountID: accountID,
            userID: userID,
            plan: plan,
            priority: priority ?? (100 + fallbackIndex * 10),
            isActive: isActive
        )
    }

    // MARK: - Candidate Construction & Deduplication

    private func readAuthFile(at url: URL) -> CodexParsedAuthFile? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return CodexAuthCodec.parseAuthFile(from: data)
    }

    private func buildCandidate(
        idHint: String?,
        labelHint: String?,
        emailHint: String?,
        accountIDHint: String?,
        userIDHint: String?,
        planHint: String?,
        priority: Int,
        importSource: AccountImportSource,
        isActive: Bool,
        parsedAuth: CodexParsedAuthFile?,
        missingAuthMessage: String?,
        now: Date
    ) -> DiscoveredImportCandidate {
        let claims = parsedAuth?.idTokenClaims
        let accessClaims = parsedAuth?.accessTokenClaims
        let providerAccountID = CodexAuthCodec.nonEmpty(parsedAuth?.effectiveAccountID) ?? CodexAuthCodec.nonEmpty(accountIDHint)
        let providerUserID = CodexAuthCodec.nonEmpty(parsedAuth?.effectiveUserID) ?? CodexAuthCodec.nonEmpty(userIDHint)
        let email = CodexAuthCodec.nonEmpty(parsedAuth?.effectiveEmail) ?? CodexAuthCodec.nonEmpty(emailHint)
        let rawPlan = CodexAuthCodec.nonEmpty(claims?.chatgptPlanType)
            ?? CodexAuthCodec.nonEmpty(accessClaims?.chatgptPlanType)
            ?? CodexAuthCodec.nonEmpty(planHint)
        let tier = CodexAdapter.parseSubscriptionTier(rawPlan)
        let label = CodexAuthCodec.nonEmpty(labelHint) ?? email ?? providerAccountID ?? idHint ?? "Codex Account"
        let profileID: AccountID = {
            if let dirID = CodexAuthCodec.nonEmpty(idHint) {
                return AccountID(dirID)
            }
            return CodexAuthCodec.deterministicAccountID(
                accountID: providerAccountID,
                userID: providerUserID,
                email: email
            )
        }()

        let profile = AccountProfile(
            id: profileID,
            provider: .codex,
            label: label,
            email: email,
            plan: rawPlan,
            providerAccountID: providerAccountID,
            organizationID: claims?.organizationID ?? accessClaims?.organizationID,
            organizationName: claims?.organizationName ?? accessClaims?.organizationName,
            organizationRole: claims?.organizationRole ?? accessClaims?.organizationRole,
            subscriptionTier: tier,
            rawTier: rawPlan,
            health: parsedAuth == nil ? .degraded : .ready,
            priority: priority,
            importSource: importSource,
            tokenExpiresAt: parsedAuth?.effectiveExpiresAt,
            lastRefreshedAt: parsedAuth?.credentials.lastRefresh,
            createdAt: now,
            updatedAt: now,
            providerUserID: providerUserID
        )

        return DiscoveredImportCandidate(
            id: profile.deduplicationKey,
            profile: profile,
            credentials: parsedAuth.map { .codex($0.credentials) },
            sourceName: sourceName,
            isCurrentlyActiveInSource: isActive,
            attentionMessage: missingAuthMessage
        )
    }

    private func deduplicate(_ candidates: [DiscoveredImportCandidate]) -> [DiscoveredImportCandidate] {
        var byKey: [String: DiscoveredImportCandidate] = [:]
        for candidate in candidates {
            let key = candidate.profile.deduplicationKey
            guard let existing = byKey[key] else {
                byKey[key] = candidate
                continue
            }
            byKey[key] = mergeDuplicate(existing: existing, incoming: candidate)
        }
        return Array(byKey.values)
    }

    private func mergeDuplicate(
        existing: DiscoveredImportCandidate,
        incoming: DiscoveredImportCandidate
    ) -> DiscoveredImportCandidate {
        let existingRefresh = extractLastRefresh(from: existing)
        let incomingRefresh = extractLastRefresh(from: incoming)

        let incomingWinsCredentials: Bool
        switch (existing.credentials, incoming.credentials) {
        case (nil, _?):
            incomingWinsCredentials = true
        case (_?, nil):
            incomingWinsCredentials = false
        case (_?, _?):
            switch (existingRefresh, incomingRefresh) {
            case let (e?, i?): incomingWinsCredentials = i > e
            case (nil, _?): incomingWinsCredentials = true
            default: incomingWinsCredentials = false
            }
        case (nil, nil):
            incomingWinsCredentials = false
        }

        var winningCreds = incomingWinsCredentials ? incoming.credentials : existing.credentials
        let losingCreds = incomingWinsCredentials ? existing.credentials : incoming.credentials
        if case var .codex(win) = winningCreds,
           case let .codex(lose)? = losingCreds
        {
            if win.userID == nil { win.userID = lose.userID }
            if win.accountID == nil { win.accountID = lose.accountID }
            win.rawTokensExtraJSON = CodexAuthCodec.mergeRawTokensExtraJSON(
                primary: win.rawTokensExtraJSON,
                fallback: lose.rawTokensExtraJSON
            )
            winningCreds = .codex(win)
        }
        var mergedProfile = existing.profile

        // Prefer explicit Switcher label/priority over live fallback defaults when present.
        if existing.profile.importSource == .liveDetected && incoming.profile.importSource == .codexSwitcher {
            mergedProfile.label = incoming.profile.label
            mergedProfile.priority = incoming.profile.priority
            mergedProfile.importSource = .codexSwitcher
        } else if mergedProfile.label.isEmpty && !incoming.profile.label.isEmpty {
            mergedProfile.label = incoming.profile.label
        }

        if mergedProfile.providerAccountID == nil { mergedProfile.providerAccountID = incoming.profile.providerAccountID }
        if mergedProfile.providerUserID == nil { mergedProfile.providerUserID = incoming.profile.providerUserID }
        if mergedProfile.email == nil { mergedProfile.email = incoming.profile.email }
        if mergedProfile.organizationID == nil { mergedProfile.organizationID = incoming.profile.organizationID }
        if mergedProfile.organizationName == nil { mergedProfile.organizationName = incoming.profile.organizationName }
        if mergedProfile.organizationRole == nil { mergedProfile.organizationRole = incoming.profile.organizationRole }
        if incomingWinsCredentials && incoming.profile.subscriptionTier != .unknown {
            mergedProfile.subscriptionTier = incoming.profile.subscriptionTier
            if let incomingRawTier = incoming.profile.rawTier {
                mergedProfile.rawTier = incomingRawTier
            }
            if let incomingPlan = incoming.profile.plan {
                mergedProfile.plan = incomingPlan
            }
        } else if mergedProfile.subscriptionTier == .unknown && incoming.profile.subscriptionTier != .unknown {
            mergedProfile.subscriptionTier = incoming.profile.subscriptionTier
        }
        if mergedProfile.rawTier == nil { mergedProfile.rawTier = incoming.profile.rawTier }
        if mergedProfile.plan == nil { mergedProfile.plan = incoming.profile.plan }

        if incomingWinsCredentials {
            mergedProfile.tokenExpiresAt = incoming.profile.tokenExpiresAt ?? mergedProfile.tokenExpiresAt
            mergedProfile.lastRefreshedAt = incoming.profile.lastRefreshedAt ?? mergedProfile.lastRefreshedAt
            if mergedProfile.health == .degraded && incoming.profile.health == .ready {
                mergedProfile.health = .ready
            }
        }

        return DiscoveredImportCandidate(
            id: mergedProfile.deduplicationKey,
            profile: mergedProfile,
            credentials: winningCreds,
            sourceName: sourceName,
            isCurrentlyActiveInSource: existing.isCurrentlyActiveInSource || incoming.isCurrentlyActiveInSource,
            attentionMessage: winningCreds == nil ? (existing.attentionMessage ?? incoming.attentionMessage) : nil
        )
    }

    private func extractLastRefresh(from candidate: DiscoveredImportCandidate) -> Date? {
        if case let .codex(codex)? = candidate.credentials, let refresh = codex.lastRefresh {
            return refresh
        }
        return candidate.profile.lastRefreshedAt
    }
}
