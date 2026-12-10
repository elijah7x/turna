import Darwin
import Foundation
import Testing
import TurnaCore

private enum SyntheticFaultError: Error, Equatable, Sendable {
    case injectedBeforeRename
}

private func makeTempSandboxDirectory(label: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("turna-tests-\(label)-\(UUID().uuidString.lowercased())", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func posixPermissionBits(at url: URL) throws -> mode_t {
    var fileStat: Darwin.stat = .init()
    let status = stat(url.path, &fileStat)
    #expect(status == 0)
    return fileStat.st_mode & 0o777
}

@Suite("AtomicFileStore and AtomicFileTransaction")
struct AtomicFileStoreTests {
    @Test("Creates missing parent directory with 0700 and writes file with 0600 permissions")
    func enforcesPosixPermissionsOnParentAndFile() throws {
        let sandbox = try makeTempSandboxDirectory(label: "perms")
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let store = AtomicFileStore()
        let nestedDir = sandbox.appendingPathComponent("secure-dir", isDirectory: true)
        let targetURL = nestedDir.appendingPathComponent("config.json", isDirectory: false)
        let payload = Data("{\"status\":\"ok\"}\n".utf8)

        #expect(try store.readDataIfExists(at: targetURL) == nil)

        try store.writeData(
            payload,
            to: targetURL,
            permissions: 0o600,
            directoryPermissions: 0o700,
            refreshModificationDate: true
        )

        #expect(try posixPermissionBits(at: nestedDir) == 0o700)
        #expect(try posixPermissionBits(at: targetURL) == 0o600)
        #expect(try store.readDataIfExists(at: targetURL) == payload)
    }

    @Test("Pre-rename fault injection preserves original file and leaves zero temp artifacts")
    func faultInjectionPreservesTargetAndCleansTempFile() throws {
        let sandbox = try makeTempSandboxDirectory(label: "fault")
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let targetURL = sandbox.appendingPathComponent("accounts.json", isDirectory: false)
        let originalData = Data("{\"version\":1,\"note\":\"original\"}".utf8)
        let replacementData = Data("{\"version\":2,\"note\":\"replacement\"}".utf8)

        let baselineStore = AtomicFileStore()
        try baselineStore.writeData(originalData, to: targetURL)

        let faultingStore = AtomicFileStore(beforeRenameHook: { tempURL in
            #expect(FileManager.default.fileExists(atPath: tempURL.path))
            #expect(try posixPermissionBits(at: tempURL) == 0o600)
            throw SyntheticFaultError.injectedBeforeRename
        })

        #expect(throws: SyntheticFaultError.injectedBeforeRename) {
            try faultingStore.writeData(replacementData, to: targetURL)
        }

        #expect(try baselineStore.readDataIfExists(at: targetURL) == originalData)

        let entries = try FileManager.default.contentsOfDirectory(atPath: sandbox.path)
        let leftoverTemps = entries.filter { $0.contains(".turna-tmp.") }
        #expect(leftoverTemps.isEmpty)
        #expect(entries == ["accounts.json"])
    }

    @Test("AtomicFileTransaction rolls back modified, newly created, and removed files in reverse order")
    func multiFileTransactionRollbackRestoresOriginalState() throws {
        let sandbox = try makeTempSandboxDirectory(label: "tx-rollback")
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let baseStore = AtomicFileStore()
        let firstURL = sandbox.appendingPathComponent("first.json", isDirectory: false)
        let removedURL = sandbox.appendingPathComponent("removed.json", isDirectory: false)
        let createdURL = sandbox.appendingPathComponent("created.json", isDirectory: false)
        let failingURL = sandbox.appendingPathComponent("failing.json", isDirectory: false)

        let firstOriginal = Data("first-original".utf8)
        let removedOriginal = Data("removed-original".utf8)
        let failingOriginal = Data("failing-original".utf8)

        try baseStore.writeData(firstOriginal, to: firstURL, permissions: 0o600)
        try baseStore.writeData(removedOriginal, to: removedURL, permissions: 0o640)
        try baseStore.writeData(failingOriginal, to: failingURL, permissions: 0o640)

        let failingStore = AtomicFileStore(beforeRenameHook: { tempURL in
            if tempURL.lastPathComponent.hasPrefix(".failing.json.turna-tmp.") {
                throw SyntheticFaultError.injectedBeforeRename
            }
        })

        let transaction = AtomicFileTransaction(fileStore: failingStore)
        try transaction.writeData(Data("first-intermediate".utf8), to: firstURL, permissions: 0o600)
        try transaction.writeData(Data("first-second-write".utf8), to: firstURL, permissions: 0o600)
        try transaction.removeFile(at: removedURL)
        try transaction.writeData(Data("created-content".utf8), to: createdURL, permissions: 0o600)

        #expect(try baseStore.readDataIfExists(at: firstURL) == Data("first-second-write".utf8))
        #expect(try baseStore.readDataIfExists(at: removedURL) == nil)
        #expect(try baseStore.readDataIfExists(at: createdURL) == Data("created-content".utf8))

        #expect(throws: SyntheticFaultError.injectedBeforeRename) {
            try transaction.writeData(Data("failing-new".utf8), to: failingURL, permissions: 0o600)
        }

        try transaction.rollback()

        #expect(try baseStore.readDataIfExists(at: firstURL) == firstOriginal)
        #expect(try posixPermissionBits(at: firstURL) == 0o600)

        #expect(try baseStore.readDataIfExists(at: removedURL) == removedOriginal)
        #expect(try posixPermissionBits(at: removedURL) == 0o640)

        #expect(try baseStore.readDataIfExists(at: createdURL) == nil)

        #expect(try baseStore.readDataIfExists(at: failingURL) == failingOriginal)
        #expect(try posixPermissionBits(at: failingURL) == 0o640)

        let entries = try FileManager.default.contentsOfDirectory(atPath: sandbox.path)
        #expect(entries.filter { $0.contains(".turna-tmp.") }.isEmpty)
    }
}

@Suite("TurnaStateStore and M1 Models")
struct TurnaStateStoreTests {
    @Test("TurnaPaths resolves live and sandbox layouts accurately")
    func resolvesLiveAndSandboxPaths() {
        let fakeHome = URL(fileURLWithPath: "/synthetic/home", isDirectory: true)
        let livePaths = TurnaPaths.live(homeDirectory: fakeHome)
        #expect(livePaths.applicationSupportDir.path == "/synthetic/home/Library/Application Support/Turna")
        #expect(livePaths.accountsFileURL.path == "/synthetic/home/Library/Application Support/Turna/accounts.json")
        #expect(livePaths.stateFileURL.path == "/synthetic/home/Library/Application Support/Turna/state.json")
        #expect(livePaths.locksDirURL.path == "/synthetic/home/Library/Application Support/Turna/locks")
        #expect(livePaths.cachesDirURL.path == "/synthetic/home/Library/Caches/Turna")
        #expect(livePaths.codexProbesDirURL.path == "/synthetic/home/Library/Caches/Turna/probe-codex")
        #expect(livePaths.logsDirURL.path == "/synthetic/home/Library/Logs/Turna")
        #expect(livePaths.currentLogFileURL.path == "/synthetic/home/Library/Logs/Turna/turna.log")
        #expect(livePaths.rotatedLogFileURL.path == "/synthetic/home/Library/Logs/Turna/turna.log.1")

        let sandboxRoot = URL(fileURLWithPath: "/synthetic/sandbox", isDirectory: true)
        let sandboxPaths = TurnaPaths.sandbox(rootDirectory: sandboxRoot)
        #expect(sandboxPaths.accountsFileURL.lastPathComponent == "accounts.json")
        #expect(sandboxPaths.stateFileURL.lastPathComponent == "state.json")
        #expect(sandboxPaths.locksDirURL.lastPathComponent == "locks")
        #expect(sandboxPaths.codexProbesDirURL.lastPathComponent == "probe-codex")
        #expect(sandboxPaths.currentLogFileURL.lastPathComponent == "turna.log")
        #expect(sandboxPaths.rotatedLogFileURL.lastPathComponent == "turna.log.1")
    }

    @Test("TurnaStateStore round-trips accounts and state documents with 0600 permissions")
    func roundTripsAccountsAndStateDocuments() async throws {
        let sandbox = try makeTempSandboxDirectory(label: "state-store")
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let paths = TurnaPaths.sandbox(rootDirectory: sandbox)
        let store = TurnaStateStore(paths: paths)

        // Fresh store returns default empty documents.
        let initialAccounts = try await store.loadAccounts()
        let initialState = try await store.loadState()
        #expect(initialAccounts.schemaVersion == 1)
        #expect(initialAccounts.accounts.isEmpty)
        #expect(initialState.schemaVersion == 1)
        #expect(initialState.activeAccountIDs.isEmpty)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let resetAt = now.addingTimeInterval(3600)
        let deviceProfile = AntigravityDeviceProfile.generateRandom()

        let claudeAccount = AccountProfile(
            id: AccountID("acct-claude-1"),
            provider: .claude,
            label: "Claude Synthetic Primary",
            email: "synthetic-a@example.test",
            plan: "max_5x",
            providerAccountID: "prov-claude-uuid-1",
            organizationID: "org-uuid-1",
            organizationName: "Synthetic Org",
            organizationRole: "admin",
            subscriptionTier: .max5x,
            rawTier: "default_claude_max_5x",
            health: .active,
            priority: 10,
            autoSwitchEligible: true,
            importSource: .claudeSwap,
            tokenExpiresAt: now.addingTimeInterval(7200),
            lastRefreshedAt: now,
            profileFetchedAt: now,
            createdAt: now,
            updatedAt: now
        )

        let antigravityAccount = AccountProfile(
            id: AccountID("acct-agy-1"),
            provider: .antigravity,
            label: "Antigravity Synthetic",
            email: "synthetic-b@example.test",
            providerAccountID: "google-sub-synthetic-1",
            subscriptionTier: .pro,
            oauthClientKey: .enterprise,
            health: .quarantined,
            quarantine: QuarantineInfo(
                reasonCode: .oauthClientMismatch,
                message: "Client mismatch detected during probe",
                quarantinedAt: now
            ),
            priority: 20,
            importSource: .antigravityTools,
            deviceProfile: deviceProfile,
            cloudCompanionProjectID: "synthetic-gcp-project",
            createdAt: now,
            updatedAt: now
        )

        let accountsDoc = AccountsDocument(
            accounts: [claudeAccount, antigravityAccount],
            updatedAt: now
        )
        try await store.saveAccounts(accountsDoc)

        let loadedAccounts = try await store.loadAccounts()
        #expect(loadedAccounts == accountsDoc)
        #expect(try posixPermissionBits(at: paths.applicationSupportDir) == 0o700)
        #expect(try posixPermissionBits(at: paths.accountsFileURL) == 0o600)

        let snapshot = QuotaSnapshot(
            accountID: claudeAccount.id,
            provider: .claude,
            fetchedAt: now,
            primaryWindow: QuotaWindow(utilization: 0.42, resetsAt: resetAt, windowSeconds: 18_000),
            secondaryWindow: QuotaWindow(utilization: 0.18, resetsAt: now.addingTimeInterval(86_400), windowSeconds: 604_800),
            modelBuckets: [
                ModelQuotaBucket(
                    bucketID: "seven_day_sonnet",
                    displayName: "Sonnet",
                    window: QuotaWindow(utilization: 0.996, resetsAt: resetAt)
                ),
            ],
            tier: .max5x,
            rawTier: "default_claude_max_5x",
            resetCredits: ResetCreditsInfo(availableCount: 1, expiresAt: resetAt, autoConsumeEligible: false),
            extraUsage: ExtraUsageInfo(isEnabled: true, usedCredits: 12.5, monthlyLimit: 500.0, usedPercent: 2.5),
            source: .oauthUsageAPI,
            partialError: nil
        )

        let stateDoc = StateDocument(
            activeAccountIDs: [.claude: claudeAccount.id],
            snapshots: [claudeAccount.id: snapshot],
            policies: [
                .claude: AutoSwitchPolicy(
                    isEnabled: true,
                    triggerRemainingFraction: 0.10,
                    hysteresisFraction: 0.15,
                    cooldownSeconds: 300,
                    rankingStrategy: .burnSoonestReset,
                    criticalBucketIDs: ["seven_day_sonnet"]
                ),
            ],
            globalAutoSwitchEnabled: true,
            showMenuBarPercentage: true,
            codexAppRestartStrategy: .gracefulRestart,
            enableClaudeHaikuProbe: true,
            autoConsumeCodexResetCredits: false,
            consumedResetCreditKeys: ["codex:synthetic:1"],
            lastSwitchTimestamps: [.claude: now],
            noReturnRecords: [
                antigravityAccount.id: NoReturnRecord(
                    switchedOutAt: now,
                    switchedOutUsedFraction: 0.94,
                    previousResetsAt: resetAt
                ),
            ],
            liveFileFingerprints: [
                .claude: [
                    "~/.claude.json": FileFingerprint(
                        path: "~/.claude.json",
                        mtimeNanoseconds: 1_800_000_000_000_000_000,
                        sha256Hex: String(repeating: "a", count: 64),
                        recordedAccountKey: claudeAccount.deduplicationKey
                    ),
                ],
            ],
            hasDismissedImportWizard: true,
            updatedAt: now
        )
        try await store.saveState(stateDoc)

        let loadedState = try await store.loadState()
        #expect(loadedState == stateDoc)
        #expect(try posixPermissionBits(at: paths.stateFileURL) == 0o600)

        let updatedTime = now.addingTimeInterval(60)
        let updatedState = try await store.updateState(now: updatedTime) { state in
            state.globalAutoSwitchEnabled = false
        }
        #expect(updatedState.globalAutoSwitchEnabled == false)
        #expect(updatedState.updatedAt == updatedTime)
        #expect(try await store.loadState().globalAutoSwitchEnabled == false)
    }

    @Test("Rejects persisting JSON containing any forbidden plaintext token or JWT pattern")
    func blocksPlaintextSecretsBeforeWritingToDisk() async throws {
        let sandbox = try makeTempSandboxDirectory(label: "secret-guard")
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let paths = TurnaPaths.sandbox(rootDirectory: sandbox)
        let store = TurnaStateStore(paths: paths)
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let syntheticSecrets: [String] = [
            "sk-ant-oat" + "01-synthetic-placeholder",
            "sk-ant-ort" + "01-synthetic-placeholder",
            "ya29." + "synthetic-google-access-placeholder",
            "1//" + "synthetic-google-refresh-placeholder",
            "GOCSPX-" + "synthetic-client-secret-placeholder",
            "eyJhbGciOiJIUzI1NiJ9" + "." + "eyJzdWIiOiJzeW50aGV0aWMifQ" + "." + "c2lnbmF0dXJl",
        ]

        for (index, syntheticSecret) in syntheticSecrets.enumerated() {
            let leakedAccount = AccountProfile(
                id: AccountID("acct-leak-\(index)"),
                provider: .claude,
                label: "Leak Test \(syntheticSecret)"
            )
            let badAccountsDoc = AccountsDocument(accounts: [leakedAccount], updatedAt: now)

            await #expect(throws: TurnaStateStoreError.plaintextSecretDetected) {
                try await store.saveAccounts(badAccountsDoc)
            }
            #expect(!FileManager.default.fileExists(atPath: paths.accountsFileURL.path))

            let badSnapshot = QuotaSnapshot(
                accountID: AccountID("acct-leak-\(index)"),
                provider: .codex,
                fetchedAt: now,
                primaryWindow: QuotaWindow(utilization: 0.25),
                partialError: "diagnostic \(syntheticSecret)"
            )
            let badStateDoc = StateDocument(
                snapshots: [badSnapshot.accountID: badSnapshot],
                updatedAt: now
            )

            await #expect(throws: TurnaStateStoreError.plaintextSecretDetected) {
                try await store.saveState(badStateDoc)
            }
            #expect(!FileManager.default.fileExists(atPath: paths.stateFileURL.path))
        }
    }

    @Test("Validates AntigravityDeviceProfile format, AccountProfile eligibility, deduplicationKey, and Quota helpers")
    func validatesEnrichedModelHelpers() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let providerKind: ProviderKind = .antigravity
        #expect(providerKind == .antigravity)

        let profile1 = AntigravityDeviceProfile.generateRandom()
        let profile2 = AntigravityDeviceProfile.generateRandom()
        #expect(profile1 != profile2)
        #expect(profile1.machineId.count == 64)
        #expect(profile1.macMachineId.count == 64)
        #expect(profile1.machineId.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) })
        #expect(profile1.macMachineId.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) })
        #expect(UUID(uuidString: profile1.devDeviceId) != nil)
        #expect(profile1.devDeviceId == profile1.devDeviceId.lowercased())
        #expect(UUID(uuidString: profile1.serviceMachineId) != nil)
        #expect(profile1.serviceMachineId == profile1.serviceMachineId.lowercased())
        #expect(profile1.sqmId.hasPrefix("{") && profile1.sqmId.hasSuffix("}"))
        let innerSqm = String(profile1.sqmId.dropFirst().dropLast())
        #expect(UUID(uuidString: innerSqm) != nil)
        #expect(innerSqm == innerSqm.uppercased())

        // Default credentialSlotID and deduplicationKey precedence
        let claudeWithID = AccountProfile(
            id: AccountID("c1"),
            provider: .claude,
            label: "C1",
            email: "User@Example.Test",
            providerAccountID: "claude-uuid-1",
            organizationID: "org-1"
        )
        #expect(claudeWithID.credentialSlotID == "claude:c1")
        #expect(claudeWithID.deduplicationKey == "claude:claude-uuid-1:org-1")

        let claudeFallback = AccountProfile(
            id: AccountID("c2"),
            provider: .claude,
            label: "C2",
            email: "User@Example.Test",
            organizationID: "org-1"
        )
        #expect(claudeFallback.deduplicationKey == "claude:user@example.test:org-1")

        let codexFallback = AccountProfile(
            id: AccountID("x1"),
            provider: .codex,
            label: "X1",
            email: "Codex@Example.Test"
        )
        #expect(codexFallback.deduplicationKey == "codex:codex@example.test")

        let agyWithSub = AccountProfile(
            id: AccountID("g1"),
            provider: .antigravity,
            label: "G1",
            email: "Agy@Example.Test",
            providerAccountID: "google-sub-42"
        )
        #expect(agyWithSub.deduplicationKey == "antigravity:google-sub-42")

        // Quarantine and eligibility checks
        let healthQuarantined = AccountProfile(id: AccountID("q1"), provider: .claude, label: "Q1", health: .quarantined)
        #expect(healthQuarantined.isQuarantined(at: now))
        #expect(!healthQuarantined.isEligible(at: now))

        let infoQuarantined = AccountProfile(
            id: AccountID("q2"),
            provider: .claude,
            label: "Q2",
            quarantine: QuarantineInfo(reasonCode: .invalidGrant, quarantinedAt: now)
        )
        #expect(infoQuarantined.isQuarantined(at: now))
        #expect(!infoQuarantined.isEligible(at: now))

        let ineligibleAutoSwitch = AccountProfile(
            id: AccountID("n1"),
            provider: .claude,
            label: "N1",
            autoSwitchEligible: false
        )
        #expect(!ineligibleAutoSwitch.isQuarantined(at: now))
        #expect(!ineligibleAutoSwitch.isEligible(at: now))

        let healthDisabled = AccountProfile(
            id: AccountID("d1"),
            provider: .claude,
            label: "D1",
            health: .disabled
        )
        #expect(!healthDisabled.isEligible(at: now))

        // QuotaWindow, ModelQuotaBucket, QuotaSnapshot staleness
        let window = QuotaWindow(utilization: 0.35, resetsAt: now.addingTimeInterval(1800), windowSeconds: 18_000)
        #expect(abs(window.usedPercent - 35.0) < 1e-9)
        #expect(abs(window.remainingPercent - 65.0) < 1e-9)
        #expect(window.windowSeconds == 18_000)

        let depletedBucket = ModelQuotaBucket(
            bucketID: "opus",
            displayName: "Opus",
            window: QuotaWindow(utilization: 0.996)
        )
        #expect(depletedBucket.isDepleted)

        let healthyBucket = ModelQuotaBucket(
            bucketID: "sonnet",
            displayName: "Sonnet",
            window: QuotaWindow(utilization: 0.50)
        )
        #expect(!healthyBucket.isDepleted)

        let snapshot = QuotaSnapshot(
            accountID: AccountID("c1"),
            provider: .claude,
            fetchedAt: now,
            primaryWindow: window
        )
        #expect(snapshot.staleness(at: now.addingTimeInterval(45)) == 45.0)
        #expect(snapshot.staleness(at: now.addingTimeInterval(-10)) == 0.0)
    }
}
