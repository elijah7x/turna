import Darwin
import Foundation

// MARK: - ClaudeSwapImporter

/// Strictly read-only importer for legacy `claude-swap` (CSWAP) backups and current live Claude Code state.
///
/// Scan order:
/// 1. `~/.claude-swap-backup/sequence.json` + macOS Keychain `service = "claude-swap"`.
/// 2. Fallback read-only inspection of `~/.claude-swap-backup/credentials/.creds-<ID>.enc` (grouping primary and
///    backup snapshots by canonical slot and never failing other accounts if undecryptable).
/// 3. Remaining unindexed Keychain slots under `service = "claude-swap"` grouped by canonical primary slot identity
///    (preferring primary slots over `.prev`/`.bak`/`.backup`/`~` backups, and emitting one recoverable candidate
///    when only backup snapshots exist).
/// 4. Live fallback from Keychain `service = "Claude Code-credentials"` (or `~/.claude/.credentials.json`) + `~/.claude.json`,
///    deduplicating by `accountUuid` / lowercase `email` and keeping the fresher `expiresAt`.
///
/// This importer never writes, modifies, or deletes any source file or Keychain item.
public struct ClaudeSwapImporter: RichLegacyAccountImporter, Sendable {
    public typealias KeychainSecretReader = @Sendable (_ service: String, _ account: String) async throws -> Data?
    public typealias KeychainAccountLister = @Sendable (_ service: String) async throws -> [String]
    public typealias EncryptedFileDecryptor = @Sendable (_ fileURL: URL, _ rawData: Data) throws -> Data?

    private typealias PromptAwareKeychainSecretReader = @Sendable (
        _ service: String,
        _ account: String,
        _ allowInteractivePrompt: Bool
    ) async throws -> Data?
    private typealias PromptAwareKeychainAccountLister = @Sendable (
        _ service: String,
        _ allowInteractivePrompt: Bool
    ) async throws -> [String]

    public var sourceName: String { "claude-swap" }
    public var supportedProviders: [ProviderID] { [.claude] }

    private let homeDirectory: URL
    private let macOSUsername: String
    private let keychainReader: PromptAwareKeychainSecretReader
    private let keychainAccountLister: PromptAwareKeychainAccountLister
    private let encryptedFileDecryptor: EncryptedFileDecryptor?
    private let logger: TurnaLogger

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        macOSUsername: String = NSUserName(),
        sharedKeychainBridge: SharedKeychainBridge = SharedKeychainBridge(),
        keychainReader: KeychainSecretReader? = nil,
        keychainAccountLister: KeychainAccountLister? = nil,
        encryptedFileDecryptor: EncryptedFileDecryptor? = nil,
        logger: TurnaLogger = .shared
    ) {
        self.homeDirectory = homeDirectory.standardizedFileURL
        self.macOSUsername = macOSUsername
        if let keychainReader {
            self.keychainReader = { service, account, _ in
                try await keychainReader(service, account)
            }
        } else {
            self.keychainReader = { service, account, allowInteractivePrompt in
                try await sharedKeychainBridge.readSecret(
                    service: service,
                    account: account,
                    allowInteractivePrompt: allowInteractivePrompt
                )
            }
        }
        if let keychainAccountLister {
            self.keychainAccountLister = { service, _ in
                try await keychainAccountLister(service)
            }
        } else {
            self.keychainAccountLister = { service, allowInteractivePrompt in
                try await sharedKeychainBridge.listAccountNames(
                    forService: service,
                    allowInteractivePrompt: allowInteractivePrompt
                )
            }
        }
        self.encryptedFileDecryptor = encryptedFileDecryptor
        self.logger = logger
    }

    public func scanCandidates(now: Date = Date()) async throws -> [DiscoveredImportCandidate] {
        try await scanCandidates(now: now, allowInteractivePrompt: false)
    }

    public func scanCandidates(
        now: Date = Date(),
        allowInteractivePrompt: Bool
    ) async throws -> [DiscoveredImportCandidate] {
        var scannedCandidates: [ScannedCandidate] = []

        let listedSwapAccounts = await safelyListSwapKeychainAccounts(
            allowInteractivePrompt: allowInteractivePrompt
        )
        var consumedSwapAccounts: Set<String> = []
        let encryptedItems = listEncryptedBackupItems()
        var consumedEncryptedPaths: Set<String> = []
        let slotConfigBackups = loadSlotConfigBackups()
        let subscriptionPlans = loadSubscriptionPlans()
        let sessionTokenBackups = loadSessionTokenBackups()

        // 1. Scan `~/.claude-swap-backup/sequence.json` entries and resolve Keychain + `.creds-<ID>.enc` + slot configs + sessions.
        if let sequenceDoc = readSequenceDocument() {
            for (index, entry) in sequenceDoc.entries.enumerated() {
                let isActiveInSequence = (sequenceDoc.activeAccountNumber == entry.accountNumber)
                let priority = max(1, 100 - index)

                var resolvedCredentials: ClaudeOAuthCredentials?
                var embeddedAccountMetadata: ClaudeOAuthAccountMetadata?
                var attentionMessage: String?
                var detectedAPIKey = entry.isAPIKey

                if !entry.isAPIKey {
                    let keychainResolution = await resolveKeychainCredentials(
                        for: entry,
                        listedAccounts: listedSwapAccounts,
                        consumedAccounts: &consumedSwapAccounts,
                        allowInteractivePrompt: allowInteractivePrompt
                    )
                    let encResolution = resolveEncryptedBackup(
                        for: entry,
                        among: encryptedItems,
                        consumedPaths: &consumedEncryptedPaths
                    )

                    if keychainResolution.detectedAPIKey || encResolution?.detectedAPIKey == true {
                        detectedAPIKey = true
                    }

                    switch (keychainResolution.decoded, encResolution?.decoded) {
                    case let (kc?, enc?):
                        if Self.shouldPreferEncryptedOverKeychain(encrypted: enc.credentials, keychain: kc.credentials) {
                            resolvedCredentials = enc.credentials
                            embeddedAccountMetadata = Self.mergeOAuthMetadata(primary: enc.embeddedAccount, fallback: kc.embeddedAccount)
                        } else {
                            resolvedCredentials = kc.credentials
                            embeddedAccountMetadata = Self.mergeOAuthMetadata(primary: kc.embeddedAccount, fallback: enc.embeddedAccount)
                        }
                    case let (kc?, nil):
                        resolvedCredentials = kc.credentials
                        embeddedAccountMetadata = kc.embeddedAccount
                    case let (nil, enc?):
                        resolvedCredentials = enc.credentials
                        embeddedAccountMetadata = enc.embeddedAccount
                    case (nil, nil):
                        if detectedAPIKey {
                            attentionMessage =
                                "Claude API key account ('api_key') in slot #\(entry.accountNumber) is not supported for OAuth quota/switching; Turna requires Claude OAuth accounts."
                        } else if let encResolution {
                            attentionMessage =
                                "Encrypted backup '\(encResolution.representativeURL.lastPathComponent)' could not be decrypted without claude-swap's local secret context; please re-login in Turna."
                        } else {
                            attentionMessage =
                                "No readable claude-swap credentials found for account slot #\(entry.accountNumber); please re-login in Turna."
                        }
                    }
                } else {
                    attentionMessage =
                        "Claude API key account ('api_key') in slot #\(entry.accountNumber) is not supported for OAuth quota/switching; Turna requires Claude OAuth accounts."
                }

                let slotConfig = Self.matchSlotConfig(for: entry, among: slotConfigBackups)
                if let snapshotJSON = slotConfig?.oauthAccountSnapshotJSON {
                    resolvedCredentials?.oauthAccountSnapshotJSON = snapshotJSON
                }

                let mergedAccountUUID = entry.accountUUID
                    ?? slotConfig?.oauthAccount?.accountUUID
                    ?? embeddedAccountMetadata?.accountUUID
                let mergedEmail = Self.normalizeEmail(
                    entry.email
                        ?? slotConfig?.oauthAccount?.emailAddress
                        ?? embeddedAccountMetadata?.emailAddress
                )
                let mergedOrgUUID = entry.organizationUUID
                    ?? slotConfig?.oauthAccount?.organizationUUID
                    ?? embeddedAccountMetadata?.organizationUUID

                // Enrich fresher OAuth tokens from `~/.claude-swap-backup/sessions/` (skipping API key accounts).
                if !detectedAPIKey,
                   let fresherSession = Self.matchFresherSessionToken(
                       slotNumber: entry.accountNumber,
                       accountUUID: mergedAccountUUID,
                       organizationUUID: mergedOrgUUID,
                       email: mergedEmail,
                       current: resolvedCredentials,
                       among: sessionTokenBackups
                   )
                {
                    var adopted = fresherSession.credentials
                    if adopted.oauthAccountSnapshotJSON == nil {
                        adopted.oauthAccountSnapshotJSON = resolvedCredentials?.oauthAccountSnapshotJSON
                            ?? slotConfig?.oauthAccountSnapshotJSON
                    }
                    if adopted.rawRootSiblingsJSON == nil {
                        adopted.rawRootSiblingsJSON = resolvedCredentials?.rawRootSiblingsJSON
                    }
                    resolvedCredentials = adopted
                    embeddedAccountMetadata = Self.mergeOAuthMetadata(
                        primary: embeddedAccountMetadata,
                        fallback: fresherSession.oauthAccount
                    )
                    attentionMessage = nil
                }

                let mergedOrgName = entry.organizationName
                    ?? slotConfig?.oauthAccount?.organizationName
                    ?? embeddedAccountMetadata?.organizationName
                let mergedOrgRole = entry.organizationRole
                    ?? slotConfig?.oauthAccount?.organizationRole
                    ?? embeddedAccountMetadata?.organizationRole
                let mergedWorkspaceRole = entry.workspaceRole
                    ?? slotConfig?.oauthAccount?.workspaceRole
                    ?? embeddedAccountMetadata?.workspaceRole

                let label = entry.alias
                    ?? entry.displayName
                    ?? slotConfig?.oauthAccount?.displayName
                    ?? embeddedAccountMetadata?.displayName
                    ?? mergedEmail
                    ?? mergedOrgName
                    ?? "Claude #\(entry.accountNumber)"

                let planEntry = Self.lookupSubscriptionPlan(
                    accountUUID: mergedAccountUUID,
                    email: mergedEmail,
                    slotNumber: entry.accountNumber,
                    in: subscriptionPlans
                )
                let tier = ClaudePayloadCodec.inferSubscriptionTier(
                    subscriptionType: resolvedCredentials?.subscriptionType ?? slotConfig?.subscriptionType ?? planEntry?.subscriptionType,
                    rateLimitTier: resolvedCredentials?.rateLimitTier ?? slotConfig?.rateLimitTier ?? planEntry?.rateLimitTier,
                    organizationType: slotConfig?.organizationType ?? planEntry?.organizationType,
                    hasClaudeMax: slotConfig?.hasClaudeMax,
                    hasClaudePro: slotConfig?.hasClaudePro,
                    planDisplayName: slotConfig?.planDisplayName ?? planEntry?.planDisplayName,
                    subscriptionStatus: planEntry?.subscriptionStatus
                )

                let isEnabled = !entry.isDisabled
                let health: AccountHealth
                if entry.isDisabled {
                    health = .disabled
                } else if resolvedCredentials != nil {
                    health = .ready
                } else {
                    health = .degraded
                }

                let profile = AccountProfile(
                    id: Self.deterministicAccountID(
                        accountUUID: mergedAccountUUID,
                        email: mergedEmail,
                        organizationID: mergedOrgUUID,
                        fallbackKey: "slot-\(entry.accountNumber)"
                    ),
                    provider: .claude,
                    label: label,
                    email: mergedEmail,
                    plan: resolvedCredentials?.subscriptionType
                        ?? slotConfig?.organizationType
                        ?? slotConfig?.subscriptionType
                        ?? planEntry?.organizationType
                        ?? planEntry?.subscriptionType,
                    isEnabled: isEnabled,
                    providerAccountID: mergedAccountUUID,
                    organizationID: mergedOrgUUID,
                    organizationName: mergedOrgName,
                    organizationRole: mergedOrgRole,
                    workspaceRole: mergedWorkspaceRole,
                    subscriptionTier: tier,
                    rawTier: resolvedCredentials?.rateLimitTier
                        ?? slotConfig?.rateLimitTier
                        ?? planEntry?.rateLimitTier
                        ?? resolvedCredentials?.subscriptionType
                        ?? slotConfig?.subscriptionType
                        ?? slotConfig?.organizationType
                        ?? planEntry?.planDisplayName
                        ?? planEntry?.subscriptionType,
                    health: health,
                    priority: priority,
                    importSource: .claudeSwap,
                    tokenExpiresAt: resolvedCredentials?.expiresAt,
                    createdAt: now,
                    updatedAt: now
                )

                let candidate = DiscoveredImportCandidate(
                    profile: profile,
                    credentials: resolvedCredentials.map { .claude($0) },
                    sourceName: sourceName,
                    isCurrentlyActiveInSource: isActiveInSequence && !detectedAPIKey,
                    attentionMessage: attentionMessage
                )
                Self.mergeCandidate(
                    ScannedCandidate(candidate: candidate, swapSlotNumber: entry.accountNumber),
                    into: &scannedCandidates,
                    overrideActiveFlag: false
                )
            }
        }

        // 2. Scan remaining unconsumed Keychain entries under `service = "claude-swap"`, grouped by canonical primary
        // slot identity. Primary slots are preferred; when no primary exists (or it is corrupt), one recoverable
        // candidate is emitted from the slot's prioritized backup snapshots.
        let unconsumedKeychainGroups = Self.groupKeychainSlotsByCanonicalSlot(
            listedSwapAccounts.filter { !consumedSwapAccounts.contains($0) }
        )

        for group in unconsumedKeychainGroups {
            for slot in group.primarySlots {
                consumedSwapAccounts.insert(slot)
            }
            for slot in group.backupSlots {
                consumedSwapAccounts.insert(slot)
            }

            var resolvedPayload: DecodedBackupPayload?
            for primarySlot in group.primarySlots {
                if let rawData = await safelyReadKeychainSecret(
                    service: TurnaKeychainConstants.claudeSwapService,
                    account: primarySlot,
                    allowInteractivePrompt: allowInteractivePrompt
                ),
                    let credentials = ClaudePayloadCodec.parseClaudeCredentials(from: rawData)
                {
                    resolvedPayload = DecodedBackupPayload(
                        credentials: credentials,
                        embeddedAccount: ClaudePayloadCodec.parseOAuthAccount(from: rawData)
                    )
                    break
                }
            }

            if resolvedPayload == nil {
                for backupSlot in Self.prioritizeBackupSlots(group.backupSlots) {
                    if let rawData = await safelyReadKeychainSecret(
                        service: TurnaKeychainConstants.claudeSwapService,
                        account: backupSlot,
                        allowInteractivePrompt: allowInteractivePrompt
                    ),
                        let credentials = ClaudePayloadCodec.parseClaudeCredentials(from: rawData)
                    {
                        resolvedPayload = DecodedBackupPayload(
                            credentials: credentials,
                            embeddedAccount: ClaudePayloadCodec.parseOAuthAccount(from: rawData)
                        )
                        break
                    }
                }
            }

            guard let resolvedPayload else {
                continue
            }

            var credentials = resolvedPayload.credentials
            let embedded = resolvedPayload.embeddedAccount
            let canonicalSlotName = group.canonicalSlotName
            let inferredEmail = Self.normalizeEmail(embedded?.emailAddress)
                ?? Self.extractEmail(fromCanonicalSlot: canonicalSlotName)
            let slotNumber = Self.extractExplicitSlotNumber(
                fromCanonicalSlot: canonicalSlotName,
                entryEmail: inferredEmail
            )
            let slotConfig = Self.matchSlotConfig(
                slotNumber: slotNumber,
                accountUUID: embedded?.accountUUID,
                email: inferredEmail,
                among: slotConfigBackups
            )
            if let snapshotJSON = slotConfig?.oauthAccountSnapshotJSON,
               credentials.oauthAccountSnapshotJSON == nil
            {
                credentials.oauthAccountSnapshotJSON = snapshotJSON
            }
            let mergedUUID = embedded?.accountUUID ?? slotConfig?.oauthAccount?.accountUUID
            let mergedEmail = inferredEmail ?? Self.normalizeEmail(slotConfig?.oauthAccount?.emailAddress)
            let mergedOrgUUID = embedded?.organizationUUID ?? slotConfig?.oauthAccount?.organizationUUID
            if let fresherSession = Self.matchFresherSessionToken(
                slotNumber: slotNumber,
                accountUUID: mergedUUID,
                organizationUUID: mergedOrgUUID,
                email: mergedEmail,
                current: credentials,
                among: sessionTokenBackups
            ) {
                var adopted = fresherSession.credentials
                if adopted.oauthAccountSnapshotJSON == nil {
                    adopted.oauthAccountSnapshotJSON = credentials.oauthAccountSnapshotJSON
                }
                if adopted.rawRootSiblingsJSON == nil {
                    adopted.rawRootSiblingsJSON = credentials.rawRootSiblingsJSON
                }
                credentials = adopted
            }
            let mergedOrgName = embedded?.organizationName ?? slotConfig?.oauthAccount?.organizationName
            let mergedOrgRole = embedded?.organizationRole ?? slotConfig?.oauthAccount?.organizationRole
            let mergedWorkspaceRole = embedded?.workspaceRole ?? slotConfig?.oauthAccount?.workspaceRole
            let label = ClaudePayloadCodec.nonEmptyString(embedded?.displayName)
                ?? slotConfig?.oauthAccount?.displayName
                ?? mergedEmail
                ?? "Claude Swap (\(canonicalSlotName))"
            let planEntry = Self.lookupSubscriptionPlan(
                accountUUID: mergedUUID,
                email: mergedEmail,
                slotNumber: slotNumber,
                in: subscriptionPlans
            )
            let tier = ClaudePayloadCodec.inferSubscriptionTier(
                subscriptionType: credentials.subscriptionType ?? slotConfig?.subscriptionType ?? planEntry?.subscriptionType,
                rateLimitTier: credentials.rateLimitTier ?? slotConfig?.rateLimitTier ?? planEntry?.rateLimitTier,
                organizationType: slotConfig?.organizationType ?? planEntry?.organizationType,
                hasClaudeMax: slotConfig?.hasClaudeMax,
                hasClaudePro: slotConfig?.hasClaudePro,
                planDisplayName: slotConfig?.planDisplayName ?? planEntry?.planDisplayName,
                subscriptionStatus: planEntry?.subscriptionStatus
            )

            let profile = AccountProfile(
                id: Self.deterministicAccountID(
                    accountUUID: mergedUUID,
                    email: mergedEmail,
                    organizationID: mergedOrgUUID,
                    fallbackKey: "keychain-\(canonicalSlotName)"
                ),
                provider: .claude,
                label: label,
                email: mergedEmail,
                plan: credentials.subscriptionType
                    ?? slotConfig?.organizationType
                    ?? slotConfig?.subscriptionType
                    ?? planEntry?.organizationType
                    ?? planEntry?.subscriptionType,
                providerAccountID: mergedUUID,
                organizationID: mergedOrgUUID,
                organizationName: mergedOrgName,
                organizationRole: mergedOrgRole,
                workspaceRole: mergedWorkspaceRole,
                subscriptionTier: tier,
                rawTier: credentials.rateLimitTier
                    ?? slotConfig?.rateLimitTier
                    ?? planEntry?.rateLimitTier
                    ?? credentials.subscriptionType
                    ?? slotConfig?.subscriptionType
                    ?? slotConfig?.organizationType
                    ?? planEntry?.planDisplayName
                    ?? planEntry?.subscriptionType,
                health: .ready,
                priority: max(1, 100 - scannedCandidates.count),
                importSource: .claudeSwap,
                tokenExpiresAt: credentials.expiresAt,
                createdAt: now,
                updatedAt: now
            )

            let candidate = DiscoveredImportCandidate(
                profile: profile,
                credentials: .claude(credentials),
                sourceName: sourceName,
                isCurrentlyActiveInSource: false,
                attentionMessage: nil
            )
            Self.mergeCandidate(
                ScannedCandidate(candidate: candidate, swapSlotNumber: slotNumber),
                into: &scannedCandidates,
                overrideActiveFlag: false
            )
        }

        // 3. Scan remaining unconsumed `.creds-<ID>.enc` snapshots in `~/.claude-swap-backup/credentials/`,
        // grouped by canonical slot ID so missing primaries still emit one recoverable candidate from backup `.enc` files.
        let unconsumedEncryptedGroups = Self.groupEncryptedItemsByCanonicalSlot(
            encryptedItems.filter { !consumedEncryptedPaths.contains($0.url.path) }
        )

        for group in unconsumedEncryptedGroups {
            for item in group.orderedItems {
                consumedEncryptedPaths.insert(item.url.path)
            }
            guard let representativeItem = group.orderedItems.first else {
                continue
            }

            var decoded: DecodedBackupPayload?
            var detectedAPIKeyEnc = false
            for item in group.orderedItems {
                if let rawData = try? Data(contentsOf: item.url), Self.isAPIKeyPayload(rawData) {
                    detectedAPIKeyEnc = true
                    break
                }
                if let candidateDecoded = decodeEncryptedBackup(at: item.url) {
                    decoded = candidateDecoded
                    break
                }
            }

            let encID = group.canonicalID
            let embedded = decoded?.embeddedAccount
            var credentials = decoded?.credentials
            let inferredEmail = Self.normalizeEmail(embedded?.emailAddress)
                ?? Self.extractEmail(fromCanonicalSlot: encID)
            let slotNumber = Self.extractExplicitSlotNumber(
                fromCanonicalSlot: encID,
                entryEmail: inferredEmail
            )
            let slotConfig = Self.matchSlotConfig(
                slotNumber: slotNumber,
                accountUUID: embedded?.accountUUID,
                email: inferredEmail,
                among: slotConfigBackups
            )
            if let snapshotJSON = slotConfig?.oauthAccountSnapshotJSON,
               credentials?.oauthAccountSnapshotJSON == nil
            {
                credentials?.oauthAccountSnapshotJSON = snapshotJSON
            }
            let mergedUUID = embedded?.accountUUID ?? slotConfig?.oauthAccount?.accountUUID
            let mergedEmail = inferredEmail ?? Self.normalizeEmail(slotConfig?.oauthAccount?.emailAddress)
            let mergedOrgUUID = embedded?.organizationUUID ?? slotConfig?.oauthAccount?.organizationUUID
            if !detectedAPIKeyEnc,
               let fresherSession = Self.matchFresherSessionToken(
                   slotNumber: slotNumber,
                   accountUUID: mergedUUID,
                   organizationUUID: mergedOrgUUID,
                   email: mergedEmail,
                   current: credentials,
                   among: sessionTokenBackups
               )
            {
                var adopted = fresherSession.credentials
                if adopted.oauthAccountSnapshotJSON == nil {
                    adopted.oauthAccountSnapshotJSON = credentials?.oauthAccountSnapshotJSON
                        ?? slotConfig?.oauthAccountSnapshotJSON
                }
                if adopted.rawRootSiblingsJSON == nil {
                    adopted.rawRootSiblingsJSON = credentials?.rawRootSiblingsJSON
                }
                credentials = adopted
            }
            let mergedOrgName = embedded?.organizationName ?? slotConfig?.oauthAccount?.organizationName
            let mergedOrgRole = embedded?.organizationRole ?? slotConfig?.oauthAccount?.organizationRole
            let mergedWorkspaceRole = embedded?.workspaceRole ?? slotConfig?.oauthAccount?.workspaceRole
            let label = embedded?.displayName
                ?? slotConfig?.oauthAccount?.displayName
                ?? mergedEmail
                ?? "Claude Swap (\(encID))"
            let planEntry = Self.lookupSubscriptionPlan(
                accountUUID: mergedUUID,
                email: mergedEmail,
                slotNumber: slotNumber,
                in: subscriptionPlans
            )
            let tier = ClaudePayloadCodec.inferSubscriptionTier(
                subscriptionType: credentials?.subscriptionType ?? slotConfig?.subscriptionType ?? planEntry?.subscriptionType,
                rateLimitTier: credentials?.rateLimitTier ?? slotConfig?.rateLimitTier ?? planEntry?.rateLimitTier,
                organizationType: slotConfig?.organizationType ?? planEntry?.organizationType,
                hasClaudeMax: slotConfig?.hasClaudeMax,
                hasClaudePro: slotConfig?.hasClaudePro,
                planDisplayName: slotConfig?.planDisplayName ?? planEntry?.planDisplayName,
                subscriptionStatus: planEntry?.subscriptionStatus
            )

            let attentionMessage: String?
            if credentials != nil {
                attentionMessage = nil
            } else if detectedAPIKeyEnc {
                attentionMessage =
                    "Claude API key backup '\(representativeItem.url.lastPathComponent)' is not supported for OAuth quota/switching; Turna requires Claude OAuth accounts."
            } else {
                attentionMessage =
                    "Encrypted backup '\(representativeItem.url.lastPathComponent)' could not be decrypted without claude-swap's local secret context; please re-login in Turna."
            }

            let profile = AccountProfile(
                id: Self.deterministicAccountID(
                    accountUUID: mergedUUID,
                    email: mergedEmail,
                    organizationID: mergedOrgUUID,
                    fallbackKey: "enc-\(encID)"
                ),
                provider: .claude,
                label: label,
                email: mergedEmail,
                plan: credentials?.subscriptionType
                    ?? slotConfig?.organizationType
                    ?? slotConfig?.subscriptionType
                    ?? planEntry?.organizationType
                    ?? planEntry?.subscriptionType,
                providerAccountID: mergedUUID,
                organizationID: mergedOrgUUID,
                organizationName: mergedOrgName,
                organizationRole: mergedOrgRole,
                workspaceRole: mergedWorkspaceRole,
                subscriptionTier: tier,
                rawTier: credentials?.rateLimitTier
                    ?? slotConfig?.rateLimitTier
                    ?? planEntry?.rateLimitTier
                    ?? credentials?.subscriptionType
                    ?? slotConfig?.subscriptionType
                    ?? slotConfig?.organizationType
                    ?? planEntry?.planDisplayName
                    ?? planEntry?.subscriptionType,
                health: credentials != nil ? .ready : .degraded,
                priority: max(1, 100 - scannedCandidates.count),
                importSource: .claudeSwap,
                tokenExpiresAt: credentials?.expiresAt,
                createdAt: now,
                updatedAt: now
            )

            let candidate = DiscoveredImportCandidate(
                profile: profile,
                credentials: credentials.map { .claude($0) },
                sourceName: sourceName,
                isCurrentlyActiveInSource: false,
                attentionMessage: attentionMessage
            )
            Self.mergeCandidate(
                ScannedCandidate(candidate: candidate, swapSlotNumber: slotNumber),
                into: &scannedCandidates,
                overrideActiveFlag: false
            )
        }

        // 4. Live fallback from Keychain `Claude Code-credentials` (or `~/.claude/.credentials.json`) + `~/.claude.json` (or `~/.claude/.config.json`).
        if let liveCandidate = await scanLiveFallback(
            now: now,
            subscriptionPlans: subscriptionPlans,
            allowInteractivePrompt: allowInteractivePrompt
        ) {
            Self.mergeCandidate(
                ScannedCandidate(candidate: liveCandidate, swapSlotNumber: nil),
                into: &scannedCandidates,
                overrideActiveFlag: liveCandidate.credentials != nil
            )
        }

        return scannedCandidates.map(\.candidate)
    }

    /// Dedicated fast scan that reads ONLY the currently active live Claude Code login
    /// (`~/.claude.json` / `~/.claude/.config.json` + live `Claude Code-credentials` in Keychain
    /// or `~/.claude/.credentials.json`), without calling `listAccountNames` / `dump-keychain`
    /// and without scanning `~/.claude-swap-backup/sequence.json`.
    public func scanLiveCandidateOnly(
        now: Date = Date(),
        allowInteractivePrompt: Bool = true
    ) async -> [DiscoveredImportCandidate] {
        guard let liveCandidate = await scanLiveFallback(
            now: now,
            subscriptionPlans: [:],
            allowInteractivePrompt: allowInteractivePrompt
        ) else {
            return []
        }
        return [liveCandidate]
    }

    // MARK: - Paths

    private var backupDirectoryURL: URL {
        homeDirectory.appendingPathComponent(".claude-swap-backup", isDirectory: true)
    }

    private var sequenceFileURL: URL {
        backupDirectoryURL.appendingPathComponent("sequence.json", isDirectory: false)
    }

    private var subscriptionPlansFileURL: URL {
        backupDirectoryURL.appendingPathComponent("subscription_plans.json", isDirectory: false)
    }

    private var sessionsDirectoryURL: URL {
        backupDirectoryURL.appendingPathComponent("sessions", isDirectory: true)
    }

    private var encryptedCredentialsDirectoryURL: URL {
        backupDirectoryURL.appendingPathComponent("credentials", isDirectory: true)
    }

    private var configsDirectoryURL: URL {
        backupDirectoryURL.appendingPathComponent("configs", isDirectory: true)
    }

    private var claudeJSONURL: URL {
        homeDirectory.appendingPathComponent(".claude.json", isDirectory: false)
    }

    private var claudeFallbackConfigURL: URL {
        homeDirectory
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent(".config.json", isDirectory: false)
    }

    private var activeClaudeConfigURL: URL {
        var fallbackSt: Darwin.stat = .init()
        if stat(claudeFallbackConfigURL.standardizedFileURL.path, &fallbackSt) == 0,
           (fallbackSt.st_mode & S_IFMT) == S_IFREG,
           fallbackSt.st_size > 0,
           let fallbackData = try? Data(contentsOf: claudeFallbackConfigURL),
           ClaudePayloadCodec.hasOAuthAccountObject(in: fallbackData)
        {
            return claudeFallbackConfigURL
        }
        var st: Darwin.stat = .init()
        if stat(claudeJSONURL.standardizedFileURL.path, &st) == 0 {
            return claudeJSONURL
        }
        if stat(claudeFallbackConfigURL.standardizedFileURL.path, &fallbackSt) == 0,
           (fallbackSt.st_mode & S_IFMT) == S_IFREG,
           fallbackSt.st_size > 0
        {
            return claudeFallbackConfigURL
        }
        return claudeJSONURL
    }

    private var liveCredentialsFileURL: URL {
        homeDirectory
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent(".credentials.json", isDirectory: false)
    }

    // MARK: - Sequence Index Parsing

    private struct SequenceEntry: Sendable {
        let accountNumber: String
        let email: String?
        let accountUUID: String?
        let organizationUUID: String?
        let organizationName: String?
        let organizationRole: String?
        let workspaceRole: String?
        let displayName: String?
        let alias: String?
        let isDisabled: Bool
        let explicitKeychainAccount: String?
        let isAPIKey: Bool
    }

    private struct SequenceDocument: Sendable {
        let activeAccountNumber: String?
        let entries: [SequenceEntry]
    }

    private func readSequenceDocument() -> SequenceDocument? {
        guard let data = try? Data(contentsOf: sequenceFileURL) else {
            return nil
        }

        let jsonObject: Any
        do {
            jsonObject = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            logger.warning(
                category: "claude.importer",
                "Failed to parse claude-swap sequence.json; continuing with Keychain and live fallback."
            )
            return nil
        }

        guard let root = jsonObject as? [String: Any] else {
            return nil
        }

        let activeNumber = Self.stringifiedIdentifier(root["activeAccountNumber"])
        let accountsDict = root["accounts"] as? [String: Any] ?? [:]

        var orderedNumbers: [String] = []
        var seenNumbers: Set<String> = []
        if let rawSequence = root["sequence"] as? [Any] {
            for item in rawSequence {
                if let number = Self.stringifiedIdentifier(item),
                   seenNumbers.insert(number).inserted
                {
                    orderedNumbers.append(number)
                }
            }
        }

        let remainingNumbers = accountsDict.keys
            .filter { !seenNumbers.contains($0) }
            .sorted { lhs, rhs in
                if let lInt = Int(lhs), let rInt = Int(rhs), lInt != rInt {
                    return lInt < rInt
                }
                return lhs < rhs
            }
        orderedNumbers.append(contentsOf: remainingNumbers)

        var entries: [SequenceEntry] = []
        entries.reserveCapacity(orderedNumbers.count)

        for number in orderedNumbers {
            guard let accountDict = accountsDict[number] as? [String: Any] else {
                continue
            }
            let kind = (
                ClaudePayloadCodec.nonEmptyString(accountDict["kind"])
                    ?? ClaudePayloadCodec.nonEmptyString(accountDict["type"])
                    ?? ClaudePayloadCodec.nonEmptyString(accountDict["authType"])
                    ?? ClaudePayloadCodec.nonEmptyString(accountDict["auth_type"])
            )?.lowercased()
            let explicitAPIKey = ClaudePayloadCodec.nonEmptyString(accountDict["apiKey"])
                ?? ClaudePayloadCodec.nonEmptyString(accountDict["api_key"])
            let isAPIKey = kind == "api_key"
                || kind == "apikey"
                || (explicitAPIKey?.hasPrefix("sk-ant-") == true)

            let entry = SequenceEntry(
                accountNumber: number,
                email: ClaudePayloadCodec.nonEmptyString(accountDict["email"])
                    ?? ClaudePayloadCodec.nonEmptyString(accountDict["emailAddress"]),
                accountUUID: ClaudePayloadCodec.nonEmptyString(accountDict["accountUuid"])
                    ?? ClaudePayloadCodec.nonEmptyString(accountDict["uuid"]),
                organizationUUID: ClaudePayloadCodec.nonEmptyString(accountDict["organizationUuid"])
                    ?? ClaudePayloadCodec.nonEmptyString(accountDict["organizationId"]),
                organizationName: ClaudePayloadCodec.nonEmptyString(accountDict["organizationName"]),
                organizationRole: ClaudePayloadCodec.nonEmptyString(accountDict["organizationRole"]),
                workspaceRole: ClaudePayloadCodec.nonEmptyString(accountDict["workspaceRole"]),
                displayName: ClaudePayloadCodec.nonEmptyString(accountDict["displayName"])
                    ?? ClaudePayloadCodec.nonEmptyString(accountDict["label"])
                    ?? ClaudePayloadCodec.nonEmptyString(accountDict["name"]),
                alias: ClaudePayloadCodec.nonEmptyString(accountDict["alias"]),
                isDisabled: ClaudePayloadCodec.strictBool(accountDict["disabled"]) ?? false,
                explicitKeychainAccount: ClaudePayloadCodec.nonEmptyString(accountDict["keychainAccount"])
                    ?? ClaudePayloadCodec.nonEmptyString(accountDict["credentialKey"]),
                isAPIKey: isAPIKey
            )
            entries.append(entry)
        }

        return SequenceDocument(activeAccountNumber: activeNumber, entries: entries)
    }

    // MARK: - Keychain & Encrypted File Resolution

    private struct DecodedBackupPayload: Sendable {
        let credentials: ClaudeOAuthCredentials
        let embeddedAccount: ClaudeOAuthAccountMetadata?
    }

    private struct KeychainSlotGroup: Sendable {
        let canonicalSlotName: String
        var primarySlots: [String]
        var backupSlots: [String]
    }

    private struct EncryptedBackupItem: Sendable {
        let url: URL
        let canonicalID: String
        let isBackup: Bool
        let backupPriority: Int
    }

    private struct EncryptedSlotGroup: Sendable {
        let canonicalID: String
        let orderedItems: [EncryptedBackupItem]
    }

    private struct EncryptedResolutionResult: Sendable {
        let decoded: DecodedBackupPayload?
        let representativeURL: URL
        let detectedAPIKey: Bool
    }

    private struct KeychainResolutionResult: Sendable {
        let decoded: DecodedBackupPayload?
        let detectedAPIKey: Bool
    }

    private struct SubscriptionPlanEntry: Sendable {
        let subscriptionType: String?
        let rateLimitTier: String?
        let organizationType: String?
        let planDisplayName: String?
        let subscriptionStatus: String?
    }

    private struct SessionTokenBackup: Sendable {
        let credentials: ClaudeOAuthCredentials
        let oauthAccount: ClaudeOAuthAccountMetadata?
        let slotNumber: String?
        let emailHint: String?
        let accountUUIDHint: String?
        let organizationUUIDHint: String?
    }

    private struct ScannedCandidate: Sendable {
        var candidate: DiscoveredImportCandidate
        var swapSlotNumber: String?
    }

    private struct SlotConfigBackup: Sendable {
        let url: URL
        let canonicalKey: String
        let slotNumber: String?
        let emailFromName: String?
        let isBackup: Bool
        let backupPriority: Int
        let oauthAccount: ClaudeOAuthAccountMetadata?
        let oauthAccountSnapshotJSON: String?
        let subscriptionType: String?
        let rateLimitTier: String?
        let organizationType: String?
        let hasClaudeMax: Bool?
        let hasClaudePro: Bool?
        let planDisplayName: String?
    }

    private func loadSlotConfigBackups() -> [SlotConfigBackup] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: configsDirectoryURL,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return []
        }

        return urls
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap(Self.parseSlotConfigBackup(url:))
    }

    private static func parseSlotConfigBackup(url: URL) -> SlotConfigBackup? {
        let name = url.lastPathComponent
        guard name.hasPrefix(".claude-config-") else {
            return nil
        }

        let canonicalKey: String
        let isBackup: Bool
        let backupPriority: Int

        if name.hasSuffix(".json") {
            let rawKey = String(name.dropFirst(".claude-config-".count).dropLast(".json".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawKey.isEmpty else { return nil }
            let keyIsBackup = isBackupSlotName(rawKey)
            canonicalKey = keyIsBackup ? canonicalSlotName(for: rawKey) : rawKey
            isBackup = keyIsBackup
            backupPriority = keyIsBackup ? backupSuffixPriority(rawKey) : -1
        } else if isBackupSlotName(name) {
            let strippedName = canonicalSlotName(for: name)
            guard strippedName.hasPrefix(".claude-config-"), strippedName.hasSuffix(".json") else {
                return nil
            }
            let rawKey = String(strippedName.dropFirst(".claude-config-".count).dropLast(".json".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawKey.isEmpty else { return nil }
            canonicalKey = isBackupSlotName(rawKey) ? canonicalSlotName(for: rawKey) : rawKey
            isBackup = true
            backupPriority = backupSuffixPriority(name)
        } else {
            return nil
        }

        guard let data = try? Data(contentsOf: url),
              let root = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any]
        else {
            return nil
        }

        let oauthDict: [String: Any]?
        if let nested = root["oauthAccount"] as? [String: Any] {
            oauthDict = nested
        } else if root["accountUuid"] != nil || root["emailAddress"] != nil || root["email"] != nil {
            oauthDict = root
        } else {
            oauthDict = nil
        }

        let orgDict = root["organization"] as? [String: Any]
        let oauthAccount = oauthDict.map(ClaudePayloadCodec.parseOAuthAccountDictionary)
        let oauthAccountSnapshotJSON = oauthDict.flatMap(ClaudePayloadCodec.serializeJSONObject)

        let subscriptionType = ClaudePayloadCodec.nonEmptyString(oauthDict?["subscriptionType"])
            ?? ClaudePayloadCodec.nonEmptyString(oauthDict?["subscription_type"])
            ?? ClaudePayloadCodec.nonEmptyString(root["subscriptionType"])
            ?? ClaudePayloadCodec.nonEmptyString(root["subscription_type"])
        let rateLimitTier = ClaudePayloadCodec.nonEmptyString(oauthDict?["rateLimitTier"])
            ?? ClaudePayloadCodec.nonEmptyString(oauthDict?["rate_limit_tier"])
            ?? ClaudePayloadCodec.nonEmptyString(orgDict?["rate_limit_tier"])
            ?? ClaudePayloadCodec.nonEmptyString(root["rateLimitTier"])
            ?? ClaudePayloadCodec.nonEmptyString(root["rate_limit_tier"])
        let organizationType = ClaudePayloadCodec.nonEmptyString(oauthDict?["organizationType"])
            ?? ClaudePayloadCodec.nonEmptyString(oauthDict?["organization_type"])
            ?? ClaudePayloadCodec.nonEmptyString(orgDict?["organization_type"])
            ?? ClaudePayloadCodec.nonEmptyString(root["organizationType"])
            ?? ClaudePayloadCodec.nonEmptyString(root["organization_type"])
        let hasClaudeMax = ClaudePayloadCodec.strictBool(oauthDict?["hasClaudeMax"])
            ?? ClaudePayloadCodec.strictBool(oauthDict?["has_claude_max"])
            ?? ClaudePayloadCodec.strictBool(root["hasClaudeMax"])
            ?? ClaudePayloadCodec.strictBool(root["has_claude_max"])
        let hasClaudePro = ClaudePayloadCodec.strictBool(oauthDict?["hasClaudePro"])
            ?? ClaudePayloadCodec.strictBool(oauthDict?["has_claude_pro"])
            ?? ClaudePayloadCodec.strictBool(root["hasClaudePro"])
            ?? ClaudePayloadCodec.strictBool(root["has_claude_pro"])
        let planDisplayName = ClaudePayloadCodec.nonEmptyString(oauthDict?["planDisplayName"])
            ?? ClaudePayloadCodec.nonEmptyString(oauthDict?["plan_display_name"])
            ?? ClaudePayloadCodec.nonEmptyString(orgDict?["plan_display_name"])
            ?? ClaudePayloadCodec.nonEmptyString(root["planDisplayName"])
            ?? ClaudePayloadCodec.nonEmptyString(root["plan_display_name"])

        let emailFromName = extractEmail(fromCanonicalSlot: canonicalKey)
        let slotNumber = extractExplicitSlotNumber(fromCanonicalSlot: canonicalKey, entryEmail: emailFromName)

        return SlotConfigBackup(
            url: url,
            canonicalKey: canonicalKey,
            slotNumber: slotNumber,
            emailFromName: emailFromName,
            isBackup: isBackup,
            backupPriority: backupPriority,
            oauthAccount: oauthAccount,
            oauthAccountSnapshotJSON: oauthAccountSnapshotJSON,
            subscriptionType: subscriptionType,
            rateLimitTier: rateLimitTier,
            organizationType: organizationType,
            hasClaudeMax: hasClaudeMax,
            hasClaudePro: hasClaudePro,
            planDisplayName: planDisplayName
        )
    }

    private static func matchSlotConfig(
        for entry: SequenceEntry,
        among configs: [SlotConfigBackup]
    ) -> SlotConfigBackup? {
        matchSlotConfig(
            slotNumber: entry.accountNumber,
            accountUUID: entry.accountUUID,
            organizationUUID: entry.organizationUUID,
            email: normalizeEmail(entry.email),
            among: configs
        )
    }

    private static func matchSlotConfig(
        slotNumber: String?,
        accountUUID: String?,
        organizationUUID: String? = nil,
        email: String?,
        among configs: [SlotConfigBackup]
    ) -> SlotConfigBackup? {
        let lowerNum = slotNumber?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerUUID = ClaudePayloadCodec.nonEmptyString(accountUUID)?.lowercased()
        let lowerOrg = ClaudePayloadCodec.nonEmptyString(organizationUUID)?.lowercased()
        let lowerEmail = normalizeEmail(email)?.lowercased()

        var scored: [(score: Int, config: SlotConfigBackup)] = []
        for config in configs {
            let configSlot = config.slotNumber?.lowercased()
            // Strict slot isolation: never cross-match distinct explicit slot numbers.
            if let lowerNum, let configSlot, configSlot != lowerNum {
                continue
            }
            let configOrg = ClaudePayloadCodec.nonEmptyString(config.oauthAccount?.organizationUUID)?.lowercased()
            // Strict multi-org isolation: never cross-match distinct organizationIDs.
            if let lowerOrg, let configOrg, configOrg != lowerOrg {
                continue
            }

            let configEmail = (config.emailFromName ?? config.oauthAccount?.emailAddress)?.lowercased()
            let configUUID = config.oauthAccount?.accountUUID?.lowercased()

            if let lowerNum, configSlot == lowerNum, let lowerEmail, configEmail == lowerEmail {
                scored.append((0, config))
            } else if let lowerUUID, let configUUID, lowerUUID == configUUID {
                scored.append((1, config))
            } else if let lowerNum, configSlot == lowerNum {
                scored.append((2, config))
            } else if configSlot == nil, let lowerEmail, configEmail == lowerEmail {
                scored.append((3, config))
            }
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.config.isBackup != rhs.config.isBackup {
                    return !lhs.config.isBackup && rhs.config.isBackup
                }
                if lhs.score != rhs.score {
                    return lhs.score < rhs.score
                }
                if lhs.config.backupPriority != rhs.config.backupPriority {
                    return lhs.config.backupPriority < rhs.config.backupPriority
                }
                return lhs.config.url.lastPathComponent < rhs.config.url.lastPathComponent
            }
            .first?
            .config
    }

    private static func isCredentialsFresher(
        _ candidate: ClaudeOAuthCredentials,
        than existing: ClaudeOAuthCredentials
    ) -> Bool {
        switch (candidate.expiresAt, existing.expiresAt) {
        case let (candExp?, extExp?):
            return candExp > extExp
        case (_?, nil):
            return true
        default:
            return false
        }
    }

    private static func shouldPreferEncryptedOverKeychain(
        encrypted: ClaudeOAuthCredentials,
        keychain: ClaudeOAuthCredentials
    ) -> Bool {
        switch (encrypted.expiresAt, keychain.expiresAt) {
        case let (encExp?, kcExp?):
            return encExp >= kcExp
        case (_?, nil):
            return true
        case (nil, nil):
            return true
        case (nil, _?):
            return false
        }
    }

    private static func isAPIKeyPayload(_ data: Data) -> Bool {
        func checkJSONRoot(_ root: [String: Any]) -> Bool {
            let kind = (
                ClaudePayloadCodec.nonEmptyString(root["kind"])
                    ?? ClaudePayloadCodec.nonEmptyString(root["type"])
                    ?? ClaudePayloadCodec.nonEmptyString(root["authType"])
                    ?? ClaudePayloadCodec.nonEmptyString(root["auth_type"])
            )?.lowercased()
            if kind == "api_key" || kind == "apikey" {
                return true
            }
            if root["claudeAiOauth"] == nil,
               let key = ClaudePayloadCodec.nonEmptyString(root["apiKey"])
                   ?? ClaudePayloadCodec.nonEmptyString(root["api_key"])
                   ?? ClaudePayloadCodec.nonEmptyString(root["primaryApiKey"])
                   ?? ClaudePayloadCodec.nonEmptyString(root["key"]),
               key.hasPrefix("sk-ant-")
            {
                return true
            }
            if let oauth = root["claudeAiOauth"] as? [String: Any],
               let token = ClaudePayloadCodec.nonEmptyString(oauth["accessToken"])
                   ?? ClaudePayloadCodec.nonEmptyString(oauth["access_token"]),
               token.hasPrefix("sk-ant-api")
            {
                return true
            }
            return false
        }

        if let root = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] {
            return checkJSONRoot(root)
        }
        if let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           text.hasPrefix("sk-ant-")
        {
            return true
        }
        if let b64 = Data(base64Encoded: data, options: [.ignoreUnknownCharacters]),
           !b64.isEmpty,
           b64 != data
        {
            if let root = (try? JSONSerialization.jsonObject(with: b64, options: [])) as? [String: Any] {
                return checkJSONRoot(root)
            }
            if let text = String(data: b64, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               text.hasPrefix("sk-ant-")
            {
                return true
            }
        }
        return false
    }

    // MARK: - Subscription Plans & Sessions Backup Enrichment

    private func loadSubscriptionPlans() -> [String: SubscriptionPlanEntry] {
        guard let data = try? Data(contentsOf: subscriptionPlansFileURL),
              let root = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any]
        else {
            return [:]
        }

        let sourceMap: [String: Any]
        if let nestedPlans = root["plans"] as? [String: Any] {
            sourceMap = nestedPlans
        } else if let nestedAccounts = root["accounts"] as? [String: Any] {
            sourceMap = nestedAccounts
        } else {
            sourceMap = root
        }

        var result: [String: SubscriptionPlanEntry] = [:]
        for (rawKey, rawValue) in sourceMap {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { continue }

            if let planString = ClaudePayloadCodec.nonEmptyString(rawValue) {
                result[key] = SubscriptionPlanEntry(
                    subscriptionType: planString,
                    rateLimitTier: planString.lowercased().contains("default_") ? planString : nil,
                    organizationType: planString.lowercased().hasPrefix("claude_") ? planString : nil,
                    planDisplayName: planString,
                    subscriptionStatus: nil
                )
            } else if let dict = rawValue as? [String: Any] {
                let subType = ClaudePayloadCodec.nonEmptyString(dict["subscriptionType"])
                    ?? ClaudePayloadCodec.nonEmptyString(dict["subscription_type"])
                    ?? ClaudePayloadCodec.nonEmptyString(dict["plan"])
                    ?? ClaudePayloadCodec.nonEmptyString(dict["tier"])
                let rateLimitTier = ClaudePayloadCodec.nonEmptyString(dict["rateLimitTier"])
                    ?? ClaudePayloadCodec.nonEmptyString(dict["rate_limit_tier"])
                let orgType = ClaudePayloadCodec.nonEmptyString(dict["organizationType"])
                    ?? ClaudePayloadCodec.nonEmptyString(dict["organization_type"])
                let displayName = ClaudePayloadCodec.nonEmptyString(dict["planDisplayName"])
                    ?? ClaudePayloadCodec.nonEmptyString(dict["plan_display_name"])
                    ?? ClaudePayloadCodec.nonEmptyString(dict["displayName"])
                    ?? ClaudePayloadCodec.nonEmptyString(dict["name"])
                let status = ClaudePayloadCodec.nonEmptyString(dict["subscriptionStatus"])
                    ?? ClaudePayloadCodec.nonEmptyString(dict["subscription_status"])
                    ?? ClaudePayloadCodec.nonEmptyString(dict["status"])

                if subType != nil || rateLimitTier != nil || orgType != nil || displayName != nil || status != nil {
                    result[key] = SubscriptionPlanEntry(
                        subscriptionType: subType,
                        rateLimitTier: rateLimitTier,
                        organizationType: orgType,
                        planDisplayName: displayName,
                        subscriptionStatus: status
                    )
                }
            }
        }
        return result
    }

    private static func lookupSubscriptionPlan(
        accountUUID: String?,
        email: String?,
        slotNumber: String?,
        in plans: [String: SubscriptionPlanEntry]
    ) -> SubscriptionPlanEntry? {
        guard !plans.isEmpty else { return nil }
        if let uuid = ClaudePayloadCodec.nonEmptyString(accountUUID)?.lowercased(),
           let hit = plans[uuid]
        {
            return hit
        }
        if let email = normalizeEmail(email)?.lowercased(),
           let hit = plans[email]
        {
            return hit
        }
        if let slot = ClaudePayloadCodec.nonEmptyString(slotNumber)?.lowercased() {
            if let hit = plans[slot] { return hit }
            if let hit = plans["account-\(slot)"] { return hit }
            if let hit = plans["slot-\(slot)"] { return hit }
        }
        return nil
    }

    private func loadSessionTokenBackups() -> [SessionTokenBackup] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: sessionsDirectoryURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            return []
        }

        var results: [SessionTokenBackup] = []
        for entryURL in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let isDirectory = (try? entryURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDirectory {
                guard let childURLs = try? FileManager.default.contentsOfDirectory(
                    at: entryURL,
                    includingPropertiesForKeys: nil,
                    options: []
                ) else {
                    continue
                }
                let sortedChildren = childURLs.sorted { $0.lastPathComponent < $1.lastPathComponent }
                var dirOAuthAccount: ClaudeOAuthAccountMetadata?
                var dirSnapshotJSON: String?
                for child in sortedChildren {
                    let name = child.lastPathComponent.lowercased()
                    if name == ".claude.json" || name == "claude.json" || name == "config.json" || name == ".config.json" {
                        if let data = try? Data(contentsOf: child) {
                            dirOAuthAccount = dirOAuthAccount ?? ClaudePayloadCodec.parseOAuthAccount(from: data)
                            dirSnapshotJSON = dirSnapshotJSON ?? ClaudePayloadCodec.extractOAuthAccountSnapshotJSON(from: data)
                        }
                    }
                }
                for child in sortedChildren {
                    if let parsed = parseSessionTokenFile(
                        at: child,
                        hintName: entryURL.lastPathComponent,
                        fallbackOAuthAccount: dirOAuthAccount,
                        fallbackSnapshotJSON: dirSnapshotJSON
                    ) {
                        results.append(parsed)
                    }
                }
            } else if let parsed = parseSessionTokenFile(
                at: entryURL,
                hintName: entryURL.lastPathComponent,
                fallbackOAuthAccount: nil,
                fallbackSnapshotJSON: nil
            ) {
                results.append(parsed)
            }
        }
        return results
    }

    private func parseSessionTokenFile(
        at url: URL,
        hintName: String,
        fallbackOAuthAccount: ClaudeOAuthAccountMetadata?,
        fallbackSnapshotJSON: String?
    ) -> SessionTokenBackup? {
        guard let rawData = try? Data(contentsOf: url), !rawData.isEmpty else {
            return nil
        }
        guard !Self.isAPIKeyPayload(rawData) else {
            return nil
        }

        let effectiveData: Data
        let credentials: ClaudeOAuthCredentials
        if let plain = ClaudePayloadCodec.parseClaudeCredentials(from: rawData) {
            effectiveData = rawData
            credentials = plain
        } else if let b64 = Data(base64Encoded: rawData, options: [.ignoreUnknownCharacters]),
                  !b64.isEmpty,
                  let decoded = ClaudePayloadCodec.parseClaudeCredentials(from: b64)
        {
            effectiveData = b64
            credentials = decoded
        } else {
            return nil
        }

        var creds = credentials
        if creds.oauthAccountSnapshotJSON == nil, let fallbackSnapshotJSON {
            creds.oauthAccountSnapshotJSON = fallbackSnapshotJSON
        }

        let embeddedOAuth = ClaudePayloadCodec.parseOAuthAccount(from: effectiveData)
            ?? ClaudePayloadCodec.parseEmbeddedAccountMetadata(from: creds)
        let mergedOAuth = Self.mergeOAuthMetadata(primary: embeddedOAuth, fallback: fallbackOAuthAccount)
        let rootDict = (try? JSONSerialization.jsonObject(with: effectiveData, options: [])) as? [String: Any]

        let strippedHint = hintName
            .replacingOccurrences(of: ".json", with: "")
            .replacingOccurrences(of: ".enc", with: "")
        let fileEmail = Self.extractEmail(fromCanonicalSlot: strippedHint)
        let emailHint = Self.normalizeEmail(
            mergedOAuth?.emailAddress
                ?? ClaudePayloadCodec.nonEmptyString(rootDict?["email"])
                ?? ClaudePayloadCodec.nonEmptyString(rootDict?["emailAddress"])
                ?? fileEmail
        )
        let slotNumber = Self.stringifiedIdentifier(rootDict?["accountNumber"] ?? rootDict?["slot"])
            ?? Self.extractExplicitSlotNumber(fromCanonicalSlot: strippedHint, entryEmail: emailHint)
        let uuidHint = mergedOAuth?.accountUUID
            ?? ClaudePayloadCodec.nonEmptyString(rootDict?["accountUuid"])
            ?? ClaudePayloadCodec.nonEmptyString(rootDict?["uuid"])
            ?? (UUID(uuidString: strippedHint) != nil ? strippedHint : nil)
        let orgUUIDHint = mergedOAuth?.organizationUUID
            ?? ClaudePayloadCodec.nonEmptyString(rootDict?["organizationUuid"])
            ?? ClaudePayloadCodec.nonEmptyString(rootDict?["organizationId"])

        return SessionTokenBackup(
            credentials: creds,
            oauthAccount: mergedOAuth,
            slotNumber: slotNumber,
            emailHint: emailHint,
            accountUUIDHint: uuidHint,
            organizationUUIDHint: orgUUIDHint
        )
    }

    private static func matchFresherSessionToken(
        slotNumber: String?,
        accountUUID: String?,
        organizationUUID: String?,
        email: String?,
        current: ClaudeOAuthCredentials?,
        among sessions: [SessionTokenBackup]
    ) -> SessionTokenBackup? {
        guard !sessions.isEmpty else { return nil }

        let targetSlot = ClaudePayloadCodec.nonEmptyString(slotNumber)?.lowercased()
        let targetUUID = ClaudePayloadCodec.nonEmptyString(accountUUID)?.lowercased()
        let targetOrg = ClaudePayloadCodec.nonEmptyString(organizationUUID)?.lowercased()
        let targetEmail = normalizeEmail(email)?.lowercased()

        var best: SessionTokenBackup?
        for session in sessions {
            let sessSlot = ClaudePayloadCodec.nonEmptyString(session.slotNumber)?.lowercased()
            let sessUUID = ClaudePayloadCodec.nonEmptyString(session.accountUUIDHint)?.lowercased()
            let sessOrg = ClaudePayloadCodec.nonEmptyString(session.organizationUUIDHint)?.lowercased()
            let sessEmail = normalizeEmail(session.emailHint)?.lowercased()

            // Strict isolation: reject ANY conflict across slotNumber, accountUUID, organizationID, or email.
            if let targetSlot, let sessSlot, targetSlot != sessSlot { continue }
            if let targetUUID, let sessUUID, targetUUID != sessUUID { continue }
            if let targetOrg, let sessOrg, targetOrg != sessOrg { continue }
            if let targetEmail, let sessEmail, targetEmail != sessEmail { continue }

            // Require positive account identity agreement (UUID or email), never bare slot-number reuse alone
            // unless neither side carries any UUID or email metadata.
            let matches: Bool
            if let targetUUID, let sessUUID, targetUUID == sessUUID {
                matches = true
            } else if let targetEmail, let sessEmail, targetEmail == sessEmail {
                matches = true
            } else if targetUUID == nil && sessUUID == nil && targetEmail == nil && sessEmail == nil,
                      let targetSlot, let sessSlot, targetSlot == sessSlot
            {
                matches = true
            } else {
                matches = false
            }

            guard matches else { continue }

            if let currentBest = best {
                if isCredentialsFresher(session.credentials, than: currentBest.credentials) {
                    best = session
                }
            } else {
                best = session
            }
        }

        guard let best else { return nil }
        if let current {
            return isCredentialsFresher(best.credentials, than: current) ? best : nil
        }
        return best
    }

    private static func mergeOAuthMetadata(
        primary: ClaudeOAuthAccountMetadata?,
        fallback: ClaudeOAuthAccountMetadata?
    ) -> ClaudeOAuthAccountMetadata? {
        guard let primary else { return fallback }
        guard let fallback else { return primary }
        return ClaudeOAuthAccountMetadata(
            accountUUID: primary.accountUUID ?? fallback.accountUUID,
            emailAddress: primary.emailAddress ?? fallback.emailAddress,
            organizationUUID: primary.organizationUUID ?? fallback.organizationUUID,
            organizationRole: primary.organizationRole ?? fallback.organizationRole,
            workspaceRole: primary.workspaceRole ?? fallback.workspaceRole,
            organizationName: primary.organizationName ?? fallback.organizationName,
            displayName: primary.displayName ?? fallback.displayName
        )
    }

    private func safelyListSwapKeychainAccounts(allowInteractivePrompt: Bool) async -> [String] {
        do {
            return try await keychainAccountLister(
                TurnaKeychainConstants.claudeSwapService,
                allowInteractivePrompt
            )
        } catch {
            logger.warning(
                category: "claude.importer",
                "Could not enumerate claude-swap Keychain slots; falling back to direct slot lookup."
            )
            return []
        }
    }

    private func safelyReadKeychainSecret(
        service: String,
        account: String,
        allowInteractivePrompt: Bool
    ) async -> Data? {
        do {
            return try await keychainReader(service, account, allowInteractivePrompt)
        } catch {
            logger.warning(
                category: "claude.importer",
                "Keychain read failed for service '\(service)'; continuing read-only scan."
            )
            return nil
        }
    }

    private func resolveKeychainCredentials(
        for entry: SequenceEntry,
        listedAccounts: [String],
        consumedAccounts: inout Set<String>,
        allowInteractivePrompt: Bool
    ) async -> KeychainResolutionResult {
        let normalizedEmail = Self.normalizeEmail(entry.email)
        let lowerEntryNumber = entry.accountNumber.lowercased()
        let listedSet = Set(listedAccounts)

        var listedPrimaries: [String] = []
        var listedBackups: [String] = []
        for listed in listedAccounts where !consumedAccounts.contains(listed) {
            guard Self.listedSlotMatches(listed, entry: entry) else {
                continue
            }
            let trimmed = listed.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if Self.isBackupSlotName(trimmed) {
                listedBackups.append(trimmed)
            } else {
                listedPrimaries.append(trimmed)
            }
        }

        func isSpecificToEntry(_ primarySlot: String) -> Bool {
            if let explicit = entry.explicitKeychainAccount {
                let canonicalExplicit = Self.canonicalSlotName(for: explicit)
                if !canonicalExplicit.isEmpty,
                   primarySlot.caseInsensitiveCompare(canonicalExplicit) == .orderedSame
                {
                    return true
                }
            }
            if let slotNum = Self.extractExplicitSlotNumber(
                fromCanonicalSlot: primarySlot,
                entryEmail: normalizedEmail
            ),
               slotNum.lowercased() == lowerEntryNumber
            {
                return true
            }
            if let uuid = entry.accountUUID?.lowercased(),
               primarySlot.lowercased().contains(uuid)
            {
                return true
            }
            return false
        }

        listedPrimaries = listedPrimaries.enumerated()
            .sorted { lhs, rhs in
                let lhsSpecific = isSpecificToEntry(lhs.element)
                let rhsSpecific = isSpecificToEntry(rhs.element)
                if lhsSpecific != rhsSpecific {
                    return lhsSpecific && !rhsSpecific
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)

        var directPrimaryCandidates: [String] = []
        var seenDirect: Set<String> = []
        func appendDirectPrimary(_ raw: String?) {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  !Self.isBackupSlotName(trimmed),
                  seenDirect.insert(trimmed).inserted
            else {
                return
            }
            directPrimaryCandidates.append(trimmed)
        }

        if let explicit = entry.explicitKeychainAccount {
            appendDirectPrimary(Self.canonicalSlotName(for: explicit))
        } else {
            if let email = normalizedEmail {
                let lowerEmail = email.lowercased()
                appendDirectPrimary("account-\(entry.accountNumber)-\(email)")
                appendDirectPrimary("account-\(entry.accountNumber)-\(lowerEmail)")
                appendDirectPrimary("Account-\(entry.accountNumber)-\(email)")
                appendDirectPrimary("Claude Code-Account-\(entry.accountNumber)-\(email)")
                appendDirectPrimary("\(entry.accountNumber)-\(email)")
            }
            appendDirectPrimary("account-\(entry.accountNumber)")
            appendDirectPrimary("account_\(entry.accountNumber)")
            appendDirectPrimary("Account-\(entry.accountNumber)")
            appendDirectPrimary("slot-\(entry.accountNumber)")
            appendDirectPrimary(entry.accountNumber)
            appendDirectPrimary(entry.accountUUID)
            if let email = normalizedEmail {
                appendDirectPrimary(email)
                appendDirectPrimary(email.lowercased())
            }
        }

        // Always append `directPrimaryCandidates` (deduplicated) even when `listedAccounts` is non-empty,
        // because `security dump-keychain` may omit items present in Keychain.
        let specificListedPrimaries = listedPrimaries.filter(isSpecificToEntry)
        var candidatePrimaries: [String] = []
        var seenPrimaries: Set<String> = []
        func appendCandidatePrimary(_ slot: String) {
            if seenPrimaries.insert(slot).inserted {
                candidatePrimaries.append(slot)
            }
        }
        if !specificListedPrimaries.isEmpty {
            for slot in specificListedPrimaries { appendCandidatePrimary(slot) }
        } else {
            for slot in listedPrimaries { appendCandidatePrimary(slot) }
        }
        for slot in directPrimaryCandidates { appendCandidatePrimary(slot) }

        let allowedPrimaryIdentitiesForBackup = candidatePrimaries
        var detectedAPIKey = false

        // 1. Prefer primary slots; when a primary slot succeeds, consume only backups matching that exact primary slot.
        for slot in candidatePrimaries where !consumedAccounts.contains(slot) {
            if let data = await safelyReadKeychainSecret(
                service: TurnaKeychainConstants.claudeSwapService,
                account: slot,
                allowInteractivePrompt: allowInteractivePrompt
            ) {
                if Self.isAPIKeyPayload(data) {
                    detectedAPIKey = true
                    consumedAccounts.insert(slot)
                    Self.markMatchingBackupSlotsConsumed(
                        forPrimarySlot: slot,
                        listedAccounts: listedAccounts,
                        consumedAccounts: &consumedAccounts
                    )
                    return KeychainResolutionResult(decoded: nil, detectedAPIKey: true)
                }
                if let credentials = ClaudePayloadCodec.parseClaudeCredentials(from: data) {
                    consumedAccounts.insert(slot)
                    Self.markMatchingBackupSlotsConsumed(
                        forPrimarySlot: slot,
                        listedAccounts: listedAccounts,
                        consumedAccounts: &consumedAccounts
                    )
                    let embedded = ClaudePayloadCodec.parseOAuthAccount(from: data)
                    return KeychainResolutionResult(
                        decoded: DecodedBackupPayload(credentials: credentials, embeddedAccount: embedded),
                        detectedAPIKey: false
                    )
                }
            }

            if listedSet.contains(slot) {
                consumedAccounts.insert(slot)
            }
        }

        // 2. Fall back only to backups matching the full primary slot identity for this entry.
        var candidateBackups: [String] = listedBackups.filter { backup in
            !consumedAccounts.contains(backup)
                && allowedPrimaryIdentitiesForBackup.contains { primary in
                    Self.backupSlot(backup, belongsToPrimarySlot: primary)
                }
        }

        candidateBackups = candidateBackups.enumerated()
            .sorted { lhs, rhs in
                let lhsSpecific = isSpecificToEntry(Self.canonicalSlotName(for: lhs.element))
                let rhsSpecific = isSpecificToEntry(Self.canonicalSlotName(for: rhs.element))
                if lhsSpecific != rhsSpecific {
                    return lhsSpecific && !rhsSpecific
                }
                let lhsPriority = Self.backupSuffixPriority(lhs.element)
                let rhsPriority = Self.backupSuffixPriority(rhs.element)
                if lhsPriority != rhsPriority {
                    return lhsPriority < rhsPriority
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)

        if listedAccounts.isEmpty {
            var seenFallbackBackup = Set(candidateBackups)
            if let explicit = entry.explicitKeychainAccount,
               Self.isBackupSlotName(explicit),
               seenFallbackBackup.insert(explicit).inserted
            {
                candidateBackups.append(explicit)
            }
            for primary in allowedPrimaryIdentitiesForBackup {
                let prevSlot = "\(primary).prev"
                if seenFallbackBackup.insert(prevSlot).inserted {
                    candidateBackups.append(prevSlot)
                }
            }
        }

        for backupSlot in candidateBackups where !consumedAccounts.contains(backupSlot) {
            if let data = await safelyReadKeychainSecret(
                service: TurnaKeychainConstants.claudeSwapService,
                account: backupSlot,
                allowInteractivePrompt: allowInteractivePrompt
            ) {
                if Self.isAPIKeyPayload(data) {
                    detectedAPIKey = true
                    consumedAccounts.insert(backupSlot)
                    let canonicalPrimary = Self.canonicalSlotName(for: backupSlot)
                    Self.markMatchingBackupSlotsConsumed(
                        forPrimarySlot: canonicalPrimary,
                        listedAccounts: listedAccounts,
                        consumedAccounts: &consumedAccounts
                    )
                    return KeychainResolutionResult(decoded: nil, detectedAPIKey: true)
                }
                if let credentials = ClaudePayloadCodec.parseClaudeCredentials(from: data) {
                    consumedAccounts.insert(backupSlot)
                    let canonicalPrimary = Self.canonicalSlotName(for: backupSlot)
                    Self.markMatchingBackupSlotsConsumed(
                        forPrimarySlot: canonicalPrimary,
                        listedAccounts: listedAccounts,
                        consumedAccounts: &consumedAccounts
                    )
                    let embedded = ClaudePayloadCodec.parseOAuthAccount(from: data)
                    return KeychainResolutionResult(
                        decoded: DecodedBackupPayload(credentials: credentials, embeddedAccount: embedded),
                        detectedAPIKey: false
                    )
                }
            }

            if listedSet.contains(backupSlot) {
                consumedAccounts.insert(backupSlot)
            }
        }

        return KeychainResolutionResult(decoded: nil, detectedAPIKey: detectedAPIKey)
    }

    private func listEncryptedBackupItems() -> [EncryptedBackupItem] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: encryptedCredentialsDirectoryURL,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return []
        }

        return urls
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap(Self.parseEncryptedBackupItem(url:))
    }

    private func resolveEncryptedBackup(
        for entry: SequenceEntry,
        among items: [EncryptedBackupItem],
        consumedPaths: inout Set<String>
    ) -> EncryptedResolutionResult? {
        let matchingItems = items.filter { item in
            !consumedPaths.contains(item.url.path)
                && Self.encryptedCanonicalIDMatches(item.canonicalID, entry: entry)
        }
        guard !matchingItems.isEmpty else {
            return nil
        }

        let normalizedEmail = Self.normalizeEmail(entry.email)
        let lowerEntryNumber = entry.accountNumber.lowercased()
        func isSpecificID(_ canonicalID: String) -> Bool {
            if let slotNum = Self.extractExplicitSlotNumber(
                fromCanonicalSlot: canonicalID,
                entryEmail: normalizedEmail
            ),
               slotNum.lowercased() == lowerEntryNumber
            {
                return true
            }
            return canonicalID.lowercased() == lowerEntryNumber
        }

        let primaries = matchingItems.filter { !$0.isBackup }
        let specificPrimaries = primaries.filter { isSpecificID($0.canonicalID) }
        let selectedCanonicalKeys: Set<String>
        if !specificPrimaries.isEmpty {
            selectedCanonicalKeys = Set(specificPrimaries.map { $0.canonicalID.lowercased() })
        } else if !primaries.isEmpty {
            selectedCanonicalKeys = Set(primaries.map { $0.canonicalID.lowercased() })
        } else {
            selectedCanonicalKeys = Set(matchingItems.map { $0.canonicalID.lowercased() })
        }

        let scopedItems = matchingItems
            .filter { selectedCanonicalKeys.contains($0.canonicalID.lowercased()) }
            .enumerated()
            .sorted { lhs, rhs in
                if lhs.element.isBackup != rhs.element.isBackup {
                    return !lhs.element.isBackup && rhs.element.isBackup
                }
                let lhsSpecific = isSpecificID(lhs.element.canonicalID)
                let rhsSpecific = isSpecificID(rhs.element.canonicalID)
                if lhsSpecific != rhsSpecific {
                    return lhsSpecific && !rhsSpecific
                }
                if lhs.element.backupPriority != rhs.element.backupPriority {
                    return lhs.element.backupPriority < rhs.element.backupPriority
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)

        guard let representativeItem = scopedItems.first else {
            return nil
        }
        for item in scopedItems {
            consumedPaths.insert(item.url.path)
        }

        var detectedAPIKey = false
        for item in scopedItems {
            if let rawData = try? Data(contentsOf: item.url), Self.isAPIKeyPayload(rawData) {
                detectedAPIKey = true
                return EncryptedResolutionResult(decoded: nil, representativeURL: item.url, detectedAPIKey: true)
            }
            if let decoded = decodeEncryptedBackup(at: item.url) {
                return EncryptedResolutionResult(decoded: decoded, representativeURL: item.url, detectedAPIKey: false)
            }
        }
        return EncryptedResolutionResult(decoded: nil, representativeURL: representativeItem.url, detectedAPIKey: detectedAPIKey)
    }

    private func decodeEncryptedBackup(at fileURL: URL) -> DecodedBackupPayload? {
        guard let rawData = try? Data(contentsOf: fileURL), !rawData.isEmpty else {
            return nil
        }

        // 1. Handle unencrypted JSON backup if stored under `.enc` filename.
        if let plainCreds = ClaudePayloadCodec.parseClaudeCredentials(from: rawData) {
            return DecodedBackupPayload(
                credentials: plainCreds,
                embeddedAccount: ClaudePayloadCodec.parseOAuthAccount(from: rawData)
            )
        }

        // 2. Fallback to Base64-decoded JSON payload (used by claude-swap `.creds-*.enc` backups).
        if let base64Decoded = Data(base64Encoded: rawData, options: [.ignoreUnknownCharacters]),
           !base64Decoded.isEmpty,
           let base64Creds = ClaudePayloadCodec.parseClaudeCredentials(from: base64Decoded)
        {
            return DecodedBackupPayload(
                credentials: base64Creds,
                embeddedAccount: ClaudePayloadCodec.parseOAuthAccount(from: base64Decoded)
            )
        }

        // 3. Optional local decryptor hook when caller supplies claude-swap's local secret context.
        if let decryptor = encryptedFileDecryptor,
           let decrypted = try? decryptor(fileURL, rawData),
           let creds = ClaudePayloadCodec.parseClaudeCredentials(from: decrypted)
        {
            return DecodedBackupPayload(
                credentials: creds,
                embeddedAccount: ClaudePayloadCodec.parseOAuthAccount(from: decrypted)
            )
        }

        return nil
    }

    // MARK: - Live Fallback

    private func scanLiveFallback(
        now: Date,
        subscriptionPlans: [String: SubscriptionPlanEntry],
        allowInteractivePrompt: Bool
    ) async -> DiscoveredImportCandidate? {
        let liveKeychainData = await safelyReadKeychainSecret(
            service: TurnaKeychainConstants.claudeSharedService,
            account: macOSUsername,
            allowInteractivePrompt: allowInteractivePrompt
        )
        let keychainIsAPIKey = liveKeychainData.map(Self.isAPIKeyPayload) ?? false
        let keychainCreds = keychainIsAPIKey ? nil : liveKeychainData.flatMap(ClaudePayloadCodec.parseClaudeCredentials(from:))

        // Fall back to `~/.claude/.credentials.json` whenever live Keychain is missing OR lacks parseable `claudeAiOauth`.
        let liveCredentialsFileData: Data?
        let fileIsAPIKey: Bool
        let fileCreds: ClaudeOAuthCredentials?
        if keychainCreds == nil {
            liveCredentialsFileData = try? Data(contentsOf: liveCredentialsFileURL)
            fileIsAPIKey = liveCredentialsFileData.map(Self.isAPIKeyPayload) ?? false
            fileCreds = fileIsAPIKey ? nil : liveCredentialsFileData.flatMap(ClaudePayloadCodec.parseClaudeCredentials(from:))
        } else {
            liveCredentialsFileData = nil
            fileIsAPIKey = false
            fileCreds = nil
        }

        let rawCredentialSource = keychainCreds != nil ? liveKeychainData : liveCredentialsFileData
        var liveCreds = keychainCreds ?? fileCreds

        let resolvedConfigURL = activeClaudeConfigURL
        let claudeJSONData = try? Data(contentsOf: resolvedConfigURL)
        let liveOAuthAccount = claudeJSONData.flatMap(ClaudePayloadCodec.parseOAuthAccount(from:))
            ?? rawCredentialSource.flatMap(ClaudePayloadCodec.parseOAuthAccount(from:))

        if let snapshotJSON = claudeJSONData.flatMap(ClaudePayloadCodec.extractOAuthAccountSnapshotJSON(from:)) {
            liveCreds?.oauthAccountSnapshotJSON = snapshotJSON
        }

        guard liveCreds != nil || liveOAuthAccount != nil else {
            return nil
        }

        let normalizedLiveEmail = Self.normalizeEmail(liveOAuthAccount?.emailAddress)
        let planEntry = Self.lookupSubscriptionPlan(
            accountUUID: liveOAuthAccount?.accountUUID,
            email: normalizedLiveEmail,
            slotNumber: nil,
            in: subscriptionPlans
        )
        let tier = ClaudePayloadCodec.inferSubscriptionTier(
            subscriptionType: liveCreds?.subscriptionType ?? planEntry?.subscriptionType,
            rateLimitTier: liveCreds?.rateLimitTier ?? planEntry?.rateLimitTier,
            organizationType: planEntry?.organizationType,
            hasClaudeMax: nil,
            hasClaudePro: nil,
            planDisplayName: planEntry?.planDisplayName,
            subscriptionStatus: planEntry?.subscriptionStatus
        )
        let label = liveOAuthAccount?.displayName
            ?? normalizedLiveEmail
            ?? liveOAuthAccount?.organizationName
            ?? "Claude Active"

        let profile = AccountProfile(
            id: Self.deterministicAccountID(
                accountUUID: liveOAuthAccount?.accountUUID,
                email: normalizedLiveEmail,
                organizationID: liveOAuthAccount?.organizationUUID,
                fallbackKey: "live-active"
            ),
            provider: .claude,
            label: label,
            email: normalizedLiveEmail,
            plan: liveCreds?.subscriptionType ?? planEntry?.organizationType ?? planEntry?.subscriptionType,
            providerAccountID: liveOAuthAccount?.accountUUID,
            organizationID: liveOAuthAccount?.organizationUUID,
            organizationName: liveOAuthAccount?.organizationName,
            organizationRole: liveOAuthAccount?.organizationRole,
            workspaceRole: liveOAuthAccount?.workspaceRole,
            subscriptionTier: tier,
            rawTier: liveCreds?.rateLimitTier
                ?? planEntry?.rateLimitTier
                ?? liveCreds?.subscriptionType
                ?? planEntry?.planDisplayName
                ?? planEntry?.subscriptionType,
            health: liveCreds != nil ? .ready : .degraded,
            priority: 100,
            importSource: .liveDetected,
            tokenExpiresAt: liveCreds?.expiresAt,
            createdAt: now,
            updatedAt: now
        )

        let attentionMessage: String?
        if liveCreds != nil {
            attentionMessage = nil
        } else if keychainIsAPIKey || fileIsAPIKey {
            attentionMessage =
                "Live Claude Code Keychain/credentials holds an API key ('sk-ant-...') rather than Claude OAuth credentials; please sign in with Claude OAuth in Turna."
        } else {
            let configDisplayPath = resolvedConfigURL == claudeFallbackConfigURL
                ? "~/.claude/.config.json"
                : "~/.claude.json"
            attentionMessage =
                "Active Claude profile found in \(configDisplayPath) without readable Keychain credentials; please re-login in Turna."
        }

        return DiscoveredImportCandidate(
            profile: profile,
            credentials: liveCreds.map { .claude($0) },
            sourceName: sourceName,
            isCurrentlyActiveInSource: liveCreds != nil,
            attentionMessage: attentionMessage
        )
    }

    // MARK: - Deduplication & Merging

    private static func mergeCandidate(
        _ incomingScanned: ScannedCandidate,
        into list: inout [ScannedCandidate],
        overrideActiveFlag: Bool
    ) {
        let incoming = incomingScanned.candidate
        if overrideActiveFlag && incoming.isCurrentlyActiveInSource {
            for idx in list.indices {
                list[idx].candidate.isCurrentlyActiveInSource = false
            }
        }

        guard let matchIndex = list.firstIndex(where: { matchesForDeduplication($0, incomingScanned) }) else {
            list.append(incomingScanned)
            return
        }

        var existing = list[matchIndex].candidate
        let mergedSlotNumber = list[matchIndex].swapSlotNumber ?? incomingScanned.swapSlotNumber
        let existingExpiry = claudeExpiry(profile: existing.profile, credentials: existing.credentials)
        let incomingExpiry = claudeExpiry(profile: incoming.profile, credentials: incoming.credentials)

        // Keep fresher credentials (and preserve `oauthAccountSnapshotJSON` & disabled state).
        if let incomingCreds = incoming.credentials {
            let shouldAdoptIncoming: Bool
            if existing.credentials == nil {
                shouldAdoptIncoming = true
            } else if let incExp = incomingExpiry, let extExp = existingExpiry {
                shouldAdoptIncoming = incExp > extExp
            } else if incomingExpiry != nil && existingExpiry == nil {
                shouldAdoptIncoming = true
            } else {
                shouldAdoptIncoming = false
            }

            if shouldAdoptIncoming {
                var adoptedCreds = incomingCreds
                if case var .claude(incomingClaude) = adoptedCreds,
                   case let .claude(existingClaude) = existing.credentials
                {
                    if incomingClaude.oauthAccountSnapshotJSON == nil,
                       let existingSnapshot = existingClaude.oauthAccountSnapshotJSON
                    {
                        incomingClaude.oauthAccountSnapshotJSON = existingSnapshot
                    }
                    if incomingClaude.rawRootSiblingsJSON == nil,
                       let existingSiblings = existingClaude.rawRootSiblingsJSON
                    {
                        incomingClaude.rawRootSiblingsJSON = existingSiblings
                    }
                    adoptedCreds = .claude(incomingClaude)
                }
                existing.credentials = adoptedCreds
                if let incExp = incomingExpiry {
                    existing.profile.tokenExpiresAt = incExp
                }
                if incoming.profile.subscriptionTier != .unknown {
                    existing.profile.subscriptionTier = incoming.profile.subscriptionTier
                }
                if let rawTier = incoming.profile.rawTier {
                    existing.profile.rawTier = rawTier
                }
                if let plan = incoming.profile.plan {
                    existing.profile.plan = plan
                }
                if existing.profile.isEnabled && existing.profile.health != .disabled {
                    existing.profile.health = .ready
                }
                existing.attentionMessage = nil
            } else if case var .claude(existingClaude) = existing.credentials,
                      case let .claude(incomingClaude) = incomingCreds
            {
                var updatedExisting = false
                if existingClaude.oauthAccountSnapshotJSON == nil,
                   let incomingSnapshot = incomingClaude.oauthAccountSnapshotJSON
                {
                    existingClaude.oauthAccountSnapshotJSON = incomingSnapshot
                    updatedExisting = true
                }
                if existingClaude.rawRootSiblingsJSON == nil,
                   let incomingSiblings = incomingClaude.rawRootSiblingsJSON
                {
                    existingClaude.rawRootSiblingsJSON = incomingSiblings
                    updatedExisting = true
                }
                if updatedExisting {
                    existing.credentials = .claude(existingClaude)
                }
            }
        }

        // Enrich missing metadata fields without clobbering existing populated values.
        if existing.profile.providerAccountID == nil {
            existing.profile.providerAccountID = incoming.profile.providerAccountID
        }
        if existing.profile.email == nil {
            existing.profile.email = incoming.profile.email
        }
        if existing.profile.organizationID == nil {
            existing.profile.organizationID = incoming.profile.organizationID
        }
        if existing.profile.organizationName == nil {
            existing.profile.organizationName = incoming.profile.organizationName
        }
        if existing.profile.organizationRole == nil {
            existing.profile.organizationRole = incoming.profile.organizationRole
        }
        if existing.profile.workspaceRole == nil {
            existing.profile.workspaceRole = incoming.profile.workspaceRole
        }
        if existing.profile.subscriptionTier == .unknown && incoming.profile.subscriptionTier != .unknown {
            existing.profile.subscriptionTier = incoming.profile.subscriptionTier
        }
        if existing.profile.rawTier == nil {
            existing.profile.rawTier = incoming.profile.rawTier
        }
        if existing.profile.plan == nil {
            existing.profile.plan = incoming.profile.plan
        }
        if existing.profile.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !incoming.profile.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            existing.profile.label = incoming.profile.label
        }

        if incoming.isCurrentlyActiveInSource {
            existing.isCurrentlyActiveInSource = true
        }

        // Rebuild candidate with refreshed deduplication ID if metadata was enriched.
        let rebuilt = DiscoveredImportCandidate(
            id: existing.profile.deduplicationKey,
            profile: existing.profile,
            credentials: existing.credentials,
            sourceName: existing.sourceName,
            isCurrentlyActiveInSource: existing.isCurrentlyActiveInSource,
            attentionMessage: existing.attentionMessage
        )
        list[matchIndex] = ScannedCandidate(candidate: rebuilt, swapSlotNumber: mergedSlotNumber)
    }

    private static func matchesForDeduplication(_ lhsScanned: ScannedCandidate, _ rhsScanned: ScannedCandidate) -> Bool {
        let lhs = lhsScanned.candidate.profile
        let rhs = rhsScanned.candidate.profile

        let lhsUUID = ClaudePayloadCodec.nonEmptyString(lhs.providerAccountID)
        let rhsUUID = ClaudePayloadCodec.nonEmptyString(rhs.providerAccountID)
        if let lhsUUID, let rhsUUID {
            guard lhsUUID.caseInsensitiveCompare(rhsUUID) == .orderedSame else {
                return false
            }
            let lhsOrg = ClaudePayloadCodec.nonEmptyString(lhs.organizationID)
            let rhsOrg = ClaudePayloadCodec.nonEmptyString(rhs.organizationID)
            if let lhsOrg, let rhsOrg {
                return lhsOrg.caseInsensitiveCompare(rhsOrg) == .orderedSame
            }
            return true
        }

        // Distinct explicit claude-swap slot numbers (e.g. slot 1 vs slot 2) without a shared accountUuid
        // represent distinct slots and must not cross-merge on email alone.
        if let lhsSlot = lhsScanned.swapSlotNumber,
           let rhsSlot = rhsScanned.swapSlotNumber,
           lhsSlot.caseInsensitiveCompare(rhsSlot) != .orderedSame
        {
            return false
        }

        let lhsEmail = normalizeEmail(lhs.email)?.lowercased()
        let rhsEmail = normalizeEmail(rhs.email)?.lowercased()
        if let lhsEmail, let rhsEmail {
            guard lhsEmail == rhsEmail else {
                return false
            }
            let lhsOrg = ClaudePayloadCodec.nonEmptyString(lhs.organizationID)
            let rhsOrg = ClaudePayloadCodec.nonEmptyString(rhs.organizationID)
            if let lhsOrg, let rhsOrg {
                return lhsOrg.caseInsensitiveCompare(rhsOrg) == .orderedSame
            }
            return true
        }

        return lhs.deduplicationKey == rhs.deduplicationKey
    }

    private static func claudeExpiry(
        profile: AccountProfile,
        credentials: AccountCredentials?
    ) -> Date? {
        if case let .claude(claude) = credentials, let credExpiry = claude.expiresAt {
            if let profileExpiry = profile.tokenExpiresAt {
                return max(credExpiry, profileExpiry)
            }
            return credExpiry
        }
        return profile.tokenExpiresAt
    }

    // MARK: - Identifier & Parsing Helpers

    private static let backupSlotSuffixes: [String] = [
        ".prev",
        ".bak",
        ".backup",
        "~",
    ]

    /// Peels a single trailing backup suffix from a slot name, refusing to strip email TLDs
    /// such as `user@company.backup` where the dot-suffix is the sole TLD of the domain.
    private static func peelBackupSuffixOnce(from slotName: String) -> String? {
        let trimmed = slotName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        guard let matchedSuffix = backupSlotSuffixes.first(where: { lower.hasSuffix($0) }) else {
            return nil
        }
        let stem = String(trimmed.dropLast(matchedSuffix.count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stem.isEmpty else {
            return nil
        }
        if matchedSuffix.hasPrefix("."),
           let atIndex = stem.lastIndex(of: "@")
        {
            let afterAt = stem[stem.index(after: atIndex)...]
            if !afterAt.isEmpty,
               afterAt.rangeOfCharacter(from: CharacterSet(charactersIn: " :/,;")) == nil,
               !afterAt.contains(".")
            {
                return nil
            }
        }
        return stem
    }

    private static func isBackupSlotName(_ accountName: String) -> Bool {
        peelBackupSuffixOnce(from: accountName) != nil
    }

    /// Strips backup suffixes only when `slotName` is established as a backup slot, returning its canonical primary slot name.
    private static func canonicalSlotName(for slotName: String) -> String {
        let trimmed = slotName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isBackupSlotName(trimmed) else {
            return trimmed
        }
        var current = trimmed
        while let peeled = peelBackupSuffixOnce(from: current) {
            current = peeled
        }
        return current
    }

    private static func normalizeEmail(_ raw: String?) -> String? {
        ClaudePayloadCodec.nonEmptyString(raw)
    }

    private static func backupSlot(_ backup: String, belongsToPrimarySlot primary: String) -> Bool {
        guard isBackupSlotName(backup), !isBackupSlotName(primary) else { return false }
        let normalizedPrimary = primary.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedBackupBase = canonicalSlotName(for: backup).lowercased()
        guard !normalizedPrimary.isEmpty, !normalizedBackupBase.isEmpty else { return false }
        return normalizedBackupBase == normalizedPrimary
    }

    private static func markMatchingBackupSlotsConsumed(
        forPrimarySlot primarySlot: String,
        listedAccounts: [String],
        consumedAccounts: inout Set<String>
    ) {
        for listed in listedAccounts where backupSlot(listed, belongsToPrimarySlot: primarySlot) {
            consumedAccounts.insert(listed)
        }
    }

    private static func groupKeychainSlotsByCanonicalSlot(_ slots: [String]) -> [KeychainSlotGroup] {
        var groups: [KeychainSlotGroup] = []
        var indexByKey: [String: Int] = [:]

        for rawSlot in slots {
            let trimmed = rawSlot.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let isBackup = isBackupSlotName(trimmed)
            let canonical = isBackup ? canonicalSlotName(for: trimmed) : trimmed
            let key = canonical.lowercased()

            if let existingIndex = indexByKey[key] {
                if isBackup {
                    groups[existingIndex].backupSlots.append(trimmed)
                } else {
                    if groups[existingIndex].primarySlots.isEmpty {
                        groups[existingIndex] = KeychainSlotGroup(
                            canonicalSlotName: trimmed,
                            primarySlots: [trimmed],
                            backupSlots: groups[existingIndex].backupSlots
                        )
                    } else {
                        groups[existingIndex].primarySlots.append(trimmed)
                    }
                }
            } else {
                indexByKey[key] = groups.count
                groups.append(
                    KeychainSlotGroup(
                        canonicalSlotName: canonical,
                        primarySlots: isBackup ? [] : [trimmed],
                        backupSlots: isBackup ? [trimmed] : []
                    )
                )
            }
        }

        return groups
    }

    private static func parseEncryptedBackupItem(url: URL) -> EncryptedBackupItem? {
        let name = url.lastPathComponent
        guard name.hasPrefix(".creds-") else { return nil }

        if name.hasSuffix(".enc") {
            let rawID = String(name.dropFirst(".creds-".count).dropLast(".enc".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawID.isEmpty else { return nil }
            let isBackup = isBackupSlotName(rawID)
            let canonicalID = isBackup ? canonicalSlotName(for: rawID) : rawID
            return EncryptedBackupItem(
                url: url,
                canonicalID: canonicalID,
                isBackup: isBackup,
                backupPriority: isBackup ? backupSuffixPriority(rawID) : -1
            )
        }

        if isBackupSlotName(name) {
            let strippedName = canonicalSlotName(for: name)
            guard strippedName.hasPrefix(".creds-"), strippedName.hasSuffix(".enc") else {
                return nil
            }
            let rawID = String(strippedName.dropFirst(".creds-".count).dropLast(".enc".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawID.isEmpty else { return nil }
            let canonicalID = isBackupSlotName(rawID) ? canonicalSlotName(for: rawID) : rawID
            return EncryptedBackupItem(
                url: url,
                canonicalID: canonicalID,
                isBackup: true,
                backupPriority: backupSuffixPriority(name)
            )
        }

        return nil
    }

    private static func groupEncryptedItemsByCanonicalSlot(_ items: [EncryptedBackupItem]) -> [EncryptedSlotGroup] {
        var buckets: [(canonicalID: String, items: [EncryptedBackupItem])] = []
        var indexByKey: [String: Int] = [:]

        for item in items {
            let key = item.canonicalID.lowercased()
            if let existingIndex = indexByKey[key] {
                if !item.isBackup, buckets[existingIndex].items.allSatisfy(\.isBackup) {
                    buckets[existingIndex].canonicalID = item.canonicalID
                }
                buckets[existingIndex].items.append(item)
            } else {
                indexByKey[key] = buckets.count
                buckets.append((canonicalID: item.canonicalID, items: [item]))
            }
        }

        return buckets.map { bucket in
            let ordered = bucket.items.enumerated()
                .sorted { lhs, rhs in
                    if lhs.element.isBackup != rhs.element.isBackup {
                        return !lhs.element.isBackup && rhs.element.isBackup
                    }
                    if lhs.element.backupPriority != rhs.element.backupPriority {
                        return lhs.element.backupPriority < rhs.element.backupPriority
                    }
                    return lhs.offset < rhs.offset
                }
                .map(\.element)
            return EncryptedSlotGroup(canonicalID: bucket.canonicalID, orderedItems: ordered)
        }
    }

    private static func backupSuffixPriority(_ accountName: String) -> Int {
        let lower = accountName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        for (index, suffix) in backupSlotSuffixes.enumerated() where lower.hasSuffix(suffix) {
            return index
        }
        return backupSlotSuffixes.count
    }

    private static func prioritizeBackupSlots(_ slots: [String]) -> [String] {
        slots.enumerated()
            .sorted { lhs, rhs in
                let lhsPriority = backupSuffixPriority(lhs.element)
                let rhsPriority = backupSuffixPriority(rhs.element)
                if lhsPriority != rhsPriority {
                    return lhsPriority < rhsPriority
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    private static func extractExplicitSlotNumber(
        fromCanonicalSlot canonicalSlot: String,
        entryEmail: String? = nil
    ) -> String? {
        let trimmed = canonicalSlot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let entryEmail, trimmed.caseInsensitiveCompare(entryEmail) == .orderedSame {
            return nil
        }
        if UUID(uuidString: trimmed) != nil {
            return nil
        }
        if trimmed.range(of: #"^\d+$"#, options: .regularExpression) != nil {
            return trimmed
        }
        if let regex = try? NSRegularExpression(
            pattern: #"^(?:claude\s+code-)?(?:account|slot)[-_](\d+)(?:$|[-_:])"#,
            options: [.caseInsensitive]
        ),
           let match = regex.firstMatch(
               in: trimmed,
               options: [],
               range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
           ),
           let numRange = Range(match.range(at: 1), in: trimmed)
        {
            return String(trimmed[numRange])
        }
        if let regex = try? NSRegularExpression(pattern: #"^(\d+)[-_:]"#, options: []),
           let match = regex.firstMatch(
               in: trimmed,
               options: [],
               range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
           ),
           let fullRange = Range(match.range(at: 0), in: trimmed),
           let numRange = Range(match.range(at: 1), in: trimmed)
        {
            let remainder = String(trimmed[fullRange.upperBound...])
            if let entryEmail {
                if remainder.caseInsensitiveCompare(entryEmail) == .orderedSame {
                    return String(trimmed[numRange])
                }
            } else if remainder.contains("@") {
                return String(trimmed[numRange])
            }
        }
        return nil
    }

    private static func listedSlotMatches(_ listed: String, entry: SequenceEntry) -> Bool {
        let canonicalListed = canonicalSlotName(for: listed)
        guard !canonicalListed.isEmpty else { return false }
        let lowerListed = canonicalListed.lowercased()
        let lowerNum = entry.accountNumber.lowercased()
        let normalizedEntryEmail = normalizeEmail(entry.email)

        if let explicit = entry.explicitKeychainAccount {
            let normalizedExplicit = canonicalSlotName(for: explicit).lowercased()
            if !normalizedExplicit.isEmpty {
                return lowerListed == normalizedExplicit
            }
        }

        if let slotNumber = extractExplicitSlotNumber(
            fromCanonicalSlot: canonicalListed,
            entryEmail: normalizedEntryEmail
        ),
           slotNumber.lowercased() != lowerNum
        {
            return false
        }

        if let uuid = entry.accountUUID?.lowercased(),
           lowerListed == uuid || lowerListed.contains(uuid)
        {
            return true
        }
        if let email = normalizedEntryEmail?.lowercased() {
            if lowerListed == email
                || lowerListed.hasSuffix("-\(email)")
                || lowerListed.hasSuffix("_\(email)")
                || lowerListed.hasSuffix(":\(email)")
                || extractEmail(fromCanonicalSlot: canonicalListed)?.lowercased() == email
            {
                return true
            }
        }

        let exactNumPatterns = [
            lowerNum,
            "account-\(lowerNum)",
            "account_\(lowerNum)",
            "slot-\(lowerNum)",
        ]
        if exactNumPatterns.contains(lowerListed) {
            return true
        }
        if lowerListed.hasPrefix("account-\(lowerNum)-") || lowerListed.hasPrefix("\(lowerNum)-") {
            return true
        }
        return false
    }

    private static func encryptedCanonicalIDMatches(_ canonicalID: String, entry: SequenceEntry) -> Bool {
        let trimmed = canonicalID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lowerID = trimmed.lowercased()
        let lowerNum = entry.accountNumber.lowercased()
        let normalizedEntryEmail = normalizeEmail(entry.email)

        if let slotNumber = extractExplicitSlotNumber(
            fromCanonicalSlot: trimmed,
            entryEmail: normalizedEntryEmail
        ),
           slotNumber.lowercased() != lowerNum
        {
            return false
        }

        if lowerID == lowerNum
            || lowerID == "account-\(lowerNum)"
            || lowerID == "account_\(lowerNum)"
            || lowerID == "slot-\(lowerNum)"
            || lowerID.hasPrefix("account-\(lowerNum)-")
            || lowerID.hasPrefix("\(lowerNum)-")
        {
            return true
        }
        if let uuid = entry.accountUUID?.lowercased(), lowerID == uuid {
            return true
        }
        if let email = normalizedEntryEmail?.lowercased(),
           lowerID == email || extractEmail(fromCanonicalSlot: trimmed)?.lowercased() == email
        {
            return true
        }
        return false
    }

    private static func extractEmail(fromCanonicalSlot canonicalSlot: String) -> String? {
        let trimmed = canonicalSlot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("@") else { return nil }
        let candidate: String
        if let range = trimmed.range(
            of: #"^(?:claude\s+code-)?(?:account[-_]|slot[-_])?\d+[-_:]"#,
            options: [.regularExpression, .caseInsensitive]
        ) {
            candidate = String(trimmed[range.upperBound...])
        } else {
            candidate = trimmed
        }

        let separators = CharacterSet(charactersIn: " :/,;")
        for token in candidate.components(separatedBy: separators) where token.contains("@") {
            if let atIndex = token.firstIndex(of: "@") {
                let localPart = token[..<atIndex]
                let domainPart = token[token.index(after: atIndex)...]
                if !localPart.isEmpty && domainPart.contains(".") {
                    return token
                }
            }
        }
        return nil
    }

    private static func deterministicAccountID(
        accountUUID: String?,
        email: String?,
        organizationID: String?,
        fallbackKey: String
    ) -> AccountID {
        let seed: String
        if let uuid = ClaudePayloadCodec.nonEmptyString(accountUUID) {
            if let org = ClaudePayloadCodec.nonEmptyString(organizationID) {
                seed = "uuid:\(uuid):\(org)"
            } else {
                seed = "uuid:\(uuid)"
            }
        } else if let normalizedEmail = normalizeEmail(email)?.lowercased() {
            let org = ClaudePayloadCodec.nonEmptyString(organizationID) ?? ""
            seed = "email:\(normalizedEmail):\(org)"
        } else {
            seed = "fallback:\(fallbackKey)"
        }
        let digest = FileFingerprintHelper.sha256HexString(for: Data(seed.utf8))
        return AccountID("claude-\(digest.prefix(16))")
    }

    private static func stringifiedIdentifier(_ raw: Any?) -> String? {
        if let str = ClaudePayloadCodec.nonEmptyString(raw) {
            return str
        }
        if let number = raw as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else {
                return nil
            }
            return String(number.int64Value)
        }
        if let intVal = raw as? Int {
            return String(intVal)
        }
        if let int64Val = raw as? Int64 {
            return String(int64Val)
        }
        return nil
    }
}
