import Foundation
import Testing
import TurnaCore

// MARK: - Synthetic Test Doubles & Helpers

private actor MockLiveSyncKeychainRunner: SubprocessRunning {
    private var keychainItems: [String: Data]
    private var recorded: [SubprocessRequest] = []

    init(initialKeychain: [String: Data] = [:]) {
        self.keychainItems = initialKeychain
    }

    func requests() -> [SubprocessRequest] {
        recorded
    }

    func run(_ request: SubprocessRequest) async throws -> SubprocessResult {
        recorded.append(request)
        guard request.executablePath == "/usr/bin/security", request.arguments == ["-i"] else {
            return SubprocessResult(exitCode: 127, stderr: Data("unexpected executable".utf8))
        }

        let line = String(decoding: request.stdinData ?? Data(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let key = "\(Self.quotedFlag("-s", in: line) ?? "")::\(Self.quotedFlag("-a", in: line) ?? "")"

        if line.hasPrefix("find-generic-password") {
            if let data = keychainItems[key] {
                return SubprocessResult(exitCode: 0, stdout: data + Data([0x0A]))
            }
            return SubprocessResult(
                exitCode: 44,
                stderr: Data("The specified item could not be found in the keychain.".utf8)
            )
        }
        return SubprocessResult(exitCode: 1, stderr: Data("unsupported security command".utf8))
    }

    private static func quotedFlag(_ flag: String, in line: String) -> String? {
        guard let start = line.range(of: "\(flag) \"") else { return nil }
        var index = start.upperBound
        var result = ""
        while index < line.endIndex {
            let ch = line[index]
            if ch == "\"" {
                return result
            }
            if ch == "\\" {
                let next = line.index(after: index)
                guard next < line.endIndex else { return nil }
                let escaped = line[next]
                if escaped == "\"" || escaped == "\\" {
                    result.append(escaped)
                } else {
                    result.append("\\")
                    result.append(escaped)
                }
                index = line.index(after: next)
                continue
            }
            result.append(ch)
            index = line.index(after: index)
        }
        return nil
    }
}

private func makeLiveSyncSandboxRoot() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("turna-agy-livesync-\(UUID().uuidString.lowercased())", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func liveSyncJSONData(_ object: Any) throws -> Data {
    try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
}

private func encodeLiveSyncGoKeyringJSON(_ object: Any) throws -> Data {
    let rawJSON = try liveSyncJSONData(object)
    return Data(("go-keyring-base64:" + rawJSON.base64EncodedString()).utf8)
}

private func makeLiveSyncJWT(email: String? = nil, sub: String? = nil, name: String? = nil) throws -> String {
    var payload: [String: Any] = [:]
    if let email { payload["email"] = email }
    if let sub { payload["sub"] = sub }
    if let name { payload["name"] = name }
    let payloadData = try liveSyncJSONData(payload)
    let payloadB64 = payloadData.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    return "eyJhbGciOiJSUzI1NiJ9.\(payloadB64).SYNTHETIC_SIG"
}

// MARK: - Live CLI Sync Tests

@Suite("AntigravityToolsImporter live CLI sync")
struct AntigravityLiveSyncTests {
    @Test("scanLiveCandidateOnly discovers fresh Keychain agy login even when stale oauth_creds.json and google_accounts.json match an older account")
    func liveSyncPrefersKeychainOverStaleGeminiCLIFiles() async throws {
        let root = try makeLiveSyncSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let fileStore = AtomicFileStore()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiryISO = now.addingTimeInterval(3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

        // Stale Gemini CLI files left behind after `agy logout` + `agy login` with a new account
        // (`antigravity-oauth-token` was removed by `agy logout`).
        let oldJWT = try makeLiveSyncJWT(email: "old@example.test", sub: "sub-old-001", name: "Old User")
        try fileStore.writeData(
            try liveSyncJSONData(["active": "old@example.test", "old": []]),
            to: env.googleAccountsURL
        )
        try fileStore.writeData(
            try liveSyncJSONData([
                "access_token": "SYNTHETIC_OLD_OAUTH_CREDS_ACCESS",
                "refresh_token": "SYNTHETIC_OLD_OAUTH_CREDS_REFRESH",
                "id_token": oldJWT,
                "token_type": "Bearer",
                "expiry_date": Int64(now.addingTimeInterval(7200).timeIntervalSince1970 * 1000),
            ]),
            to: env.oauthCredsURL
        )

        // Freshly logged-in `agy login` account stored in macOS Keychain `gemini/antigravity`.
        let newJWT = try makeLiveSyncJWT(email: "new@example.test", sub: "sub-new-002", name: "New User")
        let keychainRunner = MockLiveSyncKeychainRunner(
            initialKeychain: [
                "\(TurnaKeychainConstants.antigravityService)::\(TurnaKeychainConstants.antigravityAccount)":
                    try encodeLiveSyncGoKeyringJSON([
                        "token": [
                            "access_token": "SYNTHETIC_NEW_KC_ACCESS",
                            "refresh_token": "SYNTHETIC_NEW_KC_REFRESH",
                            "id_token": newJWT,
                            "token_type": "Bearer",
                            "expiry": expiryISO,
                            "expires_in": 3600,
                        ],
                        "auth_method": "consumer",
                        "id_token_email": "new@example.test",
                    ]),
            ]
        )

        // Passive scanCandidates(now:) must keep zero Keychain reads when disk files match google_accounts.json.
        let passiveImporter = AntigravityToolsImporter(
            environment: env,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: keychainRunner),
            logger: TurnaLogger(logFileURL: nil)
        )
        let passiveCandidates = try await passiveImporter.scanCandidates(now: now)
        #expect(passiveCandidates.count == 1)
        #expect(passiveCandidates.first?.profile.email == "old@example.test")
        #expect((await keychainRunner.requests()).isEmpty)

        // Explicit live sync must read Keychain and anchor to `new@example.test` (ignoring stale `old@example.test`).
        let liveCandidate = try #require(await passiveImporter.scanLiveCandidateOnly(now: now))
        #expect(liveCandidate.profile.email == "new@example.test")
        #expect(liveCandidate.profile.providerAccountID == "sub-new-002")
        #expect(liveCandidate.profile.oauthClientKey == .enterprise)
        #expect(liveCandidate.isCurrentlyActiveInSource)
        if case let .antigravity(creds)? = liveCandidate.credentials {
            #expect(creds.accessToken == "SYNTHETIC_NEW_KC_ACCESS")
            #expect(creds.refreshToken == "SYNTHETIC_NEW_KC_REFRESH")
        } else {
            Issue.record("Expected live Antigravity credentials from Keychain")
        }

        let kcRequests = await keychainRunner.requests()
        #expect(kcRequests.count == 1)
        let kcCmd = String(decoding: kcRequests[0].stdinData ?? Data(), as: UTF8.self)
        #expect(kcCmd.hasPrefix("find-generic-password"))
        #expect(kcCmd.contains("-a \"\(TurnaKeychainConstants.antigravityAccount)\""))
    }

    @Test("scanLiveCandidateOnly prefers Keychain priority 0 over stale disk antigravity-oauth-token and stale google_accounts.json")
    func liveSyncPrefersKeychainOverStaleAgyDiskToken() async throws {
        let root = try makeLiveSyncSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let fileStore = AtomicFileStore()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fresherStaleISO = now.addingTimeInterval(7200).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let kcExpiryISO = now.addingTimeInterval(3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

        try fileStore.writeData(
            try liveSyncJSONData(["active": "old@example.test", "old": []]),
            to: env.googleAccountsURL
        )
        try fileStore.writeData(
            try liveSyncJSONData([
                "token": [
                    "access_token": "SYNTHETIC_STALE_DISK_ACCESS",
                    "refresh_token": "SYNTHETIC_STALE_DISK_REFRESH",
                    "token_type": "Bearer",
                    "expiry": fresherStaleISO,
                    "expires_in": 7200,
                ],
                "auth_method": "consumer",
                "id_token_email": "old@example.test",
            ]),
            to: env.agyOAuthTokenURL
        )

        let keychainRunner = MockLiveSyncKeychainRunner(
            initialKeychain: [
                "\(TurnaKeychainConstants.antigravityService)::\(TurnaKeychainConstants.antigravityAccount)":
                    try encodeLiveSyncGoKeyringJSON([
                        "token": [
                            "access_token": "SYNTHETIC_PRIORITY0_NEW_ACCESS",
                            "refresh_token": "SYNTHETIC_PRIORITY0_NEW_REFRESH",
                            "token_type": "Bearer",
                            "expiry": kcExpiryISO,
                            "expires_in": 3600,
                        ],
                        "auth_method": "consumer",
                        "id_token_email": "new@example.test",
                    ]),
            ]
        )

        let importer = AntigravityToolsImporter(
            environment: env,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: keychainRunner),
            logger: TurnaLogger(logFileURL: nil)
        )

        let liveCandidate = try #require(await importer.scanLiveCandidateOnly(now: now))
        #expect(liveCandidate.profile.email == "new@example.test")
        #expect(liveCandidate.profile.oauthClientKey == .enterprise)
        if case let .antigravity(creds)? = liveCandidate.credentials {
            #expect(creds.accessToken == "SYNTHETIC_PRIORITY0_NEW_ACCESS")
            #expect(creds.refreshToken == "SYNTHETIC_PRIORITY0_NEW_REFRESH")
        } else {
            Issue.record("Expected priority 0 Keychain credentials for new@example.test")
        }
    }

    @Test("scanLiveCandidateOnly falls back to unified Keychain slot gemini/antigravity-unified when gemini/antigravity is absent")
    func liveSyncDiscoversUnifiedKeychainSlot() async throws {
        let root = try makeLiveSyncSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let fileStore = AtomicFileStore()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiryISO = now.addingTimeInterval(3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

        // Stale Gemini CLI files from an older account still exist on disk.
        try fileStore.writeData(
            try liveSyncJSONData(["active": "old@example.test", "old": []]),
            to: env.googleAccountsURL
        )

        // Omit `auth_method` to also confirm `oauthClientKey` defaults to `.enterprise`.
        let unifiedJWT = try makeLiveSyncJWT(email: "unified@example.test", sub: "sub-unified-003", name: "Unified User")
        let keychainRunner = MockLiveSyncKeychainRunner(
            initialKeychain: [
                "\(TurnaKeychainConstants.antigravityService)::antigravity-unified":
                    try encodeLiveSyncGoKeyringJSON([
                        "token": [
                            "access_token": "SYNTHETIC_UNIFIED_ACCESS",
                            "refresh_token": "SYNTHETIC_UNIFIED_REFRESH",
                            "id_token": unifiedJWT,
                            "token_type": "Bearer",
                            "expiry": expiryISO,
                        ],
                    ]),
            ]
        )

        let importer = AntigravityToolsImporter(
            environment: env,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: keychainRunner),
            logger: TurnaLogger(logFileURL: nil)
        )

        let liveCandidate = try #require(await importer.scanLiveCandidateOnly(now: now))
        #expect(liveCandidate.profile.email == "unified@example.test")
        #expect(liveCandidate.profile.providerAccountID == "sub-unified-003")
        #expect(liveCandidate.profile.oauthClientKey == .enterprise)
        if case let .antigravity(creds)? = liveCandidate.credentials {
            #expect(creds.accessToken == "SYNTHETIC_UNIFIED_ACCESS")
            #expect(creds.refreshToken == "SYNTHETIC_UNIFIED_REFRESH")
        } else {
            Issue.record("Expected credentials from gemini/antigravity-unified")
        }

        let commands = (await keychainRunner.requests()).map { String(decoding: $0.stdinData ?? Data(), as: UTF8.self) }
        #expect(commands.count == 2)
        #expect(commands[0].contains("-a \"\(TurnaKeychainConstants.antigravityAccount)\""))
        #expect(commands[1].contains("-a \"antigravity-unified\""))
    }

    @Test("Merging live-synced new@example.test via LegacyImportMerger adds it as a brand-new account without overwriting existing old@example.test")
    func liveSyncCandidateMergesAsBrandNewAccountAlongsideExistingOldAccount() async throws {
        let root = try makeLiveSyncSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let fileStore = AtomicFileStore()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiryISO = now.addingTimeInterval(3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

        let oldJWT = try makeLiveSyncJWT(email: "old@example.test", sub: "sub-old-100", name: "Old Account")
        let newJWT = try makeLiveSyncJWT(email: "new@example.test", sub: "sub-new-200", name: "New Account")

        try fileStore.writeData(
            try liveSyncJSONData(["active": "old@example.test", "old": []]),
            to: env.googleAccountsURL
        )
        try fileStore.writeData(
            try liveSyncJSONData([
                "access_token": "SYNTHETIC_STALE_OLD_ACCESS",
                "refresh_token": "SYNTHETIC_STALE_OLD_REFRESH",
                "id_token": oldJWT,
                "expiry_date": Int64(now.addingTimeInterval(1800).timeIntervalSince1970 * 1000),
            ]),
            to: env.oauthCredsURL
        )

        let keychainRunner = MockLiveSyncKeychainRunner(
            initialKeychain: [
                "\(TurnaKeychainConstants.antigravityService)::\(TurnaKeychainConstants.antigravityAccount)":
                    try encodeLiveSyncGoKeyringJSON([
                        "token": [
                            "access_token": "SYNTHETIC_FRESH_NEW_ACCESS",
                            "refresh_token": "SYNTHETIC_FRESH_NEW_REFRESH",
                            "id_token": newJWT,
                            "token_type": "Bearer",
                            "expiry": expiryISO,
                        ],
                        "auth_method": "consumer",
                        "id_token_email": "new@example.test",
                    ]),
            ]
        )

        let importer = AntigravityToolsImporter(
            environment: env,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: keychainRunner),
            logger: TurnaLogger(logFileURL: nil)
        )
        let liveCandidate = try #require(await importer.scanLiveCandidateOnly(now: now))
        #expect(liveCandidate.profile.email == "new@example.test")

        let vault = InMemoryKeychainStore()
        let existingOldProfile = AccountProfile(
            id: AccountID("antigravity-existing-old"),
            provider: .antigravity,
            label: "Old Account",
            email: "old@example.test",
            providerAccountID: "sub-old-100",
            oauthClientKey: .enterprise,
            health: .active,
            importSource: .liveDetected,
            tokenExpiresAt: now.addingTimeInterval(1800),
            createdAt: now.addingTimeInterval(-86_400),
            updatedAt: now.addingTimeInterval(-3600)
        )
        let existingOldCreds = AntigravityOAuthCredentials(
            accessToken: "SYNTHETIC_EXISTING_OLD_VAULT_ACCESS",
            refreshToken: "SYNTHETIC_EXISTING_OLD_VAULT_REFRESH",
            idToken: oldJWT,
            expiresAt: now.addingTimeInterval(1800),
            oauthClientKey: AntigravityOAuthClientKey.enterprise.rawValue
        )
        try await vault.writeCredentials(.antigravity(existingOldCreds), slotID: existingOldProfile.credentialSlotID)

        let merged = try await LegacyImportMerger.merge(
            candidates: [liveCandidate],
            existingAccounts: [existingOldProfile],
            into: vault,
            now: now
        )

        #expect(merged.accounts.count == 2)
        #expect(merged.summary.importedCount == 1)
        #expect(merged.summary.updatedCount == 0)

        let preservedOld = try #require(merged.accounts.first { $0.id == existingOldProfile.id })
        #expect(preservedOld.email == "old@example.test")
        #expect(preservedOld.providerAccountID == "sub-old-100")

        let storedOldCreds = try await vault.readCredentials(slotID: preservedOld.credentialSlotID)
        if case let .antigravity(oldVaultCreds)? = storedOldCreds {
            #expect(oldVaultCreds.accessToken == "SYNTHETIC_EXISTING_OLD_VAULT_ACCESS")
            #expect(oldVaultCreds.refreshToken == "SYNTHETIC_EXISTING_OLD_VAULT_REFRESH")
        } else {
            Issue.record("Expected existing old@example.test credentials to remain untouched")
        }

        let addedNew = try #require(merged.accounts.first { $0.email == "new@example.test" })
        #expect(addedNew.id != existingOldProfile.id)
        #expect(addedNew.providerAccountID == "sub-new-200")
        #expect(addedNew.oauthClientKey == .enterprise)
        #expect(merged.suggestedActiveIDs[.antigravity] == addedNew.id)

        let storedNewCreds = try await vault.readCredentials(slotID: addedNew.credentialSlotID)
        if case let .antigravity(newVaultCreds)? = storedNewCreds {
            #expect(newVaultCreds.accessToken == "SYNTHETIC_FRESH_NEW_ACCESS")
            #expect(newVaultCreds.refreshToken == "SYNTHETIC_FRESH_NEW_REFRESH")
        } else {
            Issue.record("Expected new@example.test credentials to be stored in its own vault slot")
        }
    }

    @Test("scanLiveCandidateOnly requires an agy token source and returns nil when only Gemini CLI oauth_creds.json or stale google_accounts.json remain")
    func liveSyncRequiresAgyTokenSourceAfterLogout() async throws {
        let root = try makeLiveSyncSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileStore = AtomicFileStore()
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // 1. After `agy logout`, no agy Keychain or agy disk tokens exist; only Gemini CLI's
        //    `oauth_creds.json` and `google_accounts.json` remain. Explicit agy sync must return nil
        //    instead of reporting or adopting the unrelated Gemini CLI login.
        let geminiOnlyEnv = AntigravityEnvironment.sandbox(
            rootDirectory: root.appendingPathComponent("gemini-only", isDirectory: true)
        )
        let geminiJWT = try makeLiveSyncJWT(email: "gemini-cli@example.test", sub: "sub-gemini-300", name: "Gemini CLI")
        try fileStore.writeData(
            try liveSyncJSONData(["active": "gemini-cli@example.test", "old": []]),
            to: geminiOnlyEnv.googleAccountsURL
        )
        try fileStore.writeData(
            try liveSyncJSONData([
                "access_token": "SYNTHETIC_GEMINI_CLI_ACCESS",
                "refresh_token": "SYNTHETIC_GEMINI_CLI_REFRESH",
                "id_token": geminiJWT,
                "expiry_date": Int64(now.addingTimeInterval(3600).timeIntervalSince1970 * 1000),
            ]),
            to: geminiOnlyEnv.oauthCredsURL
        )
        let geminiOnlyImporter = AntigravityToolsImporter(
            environment: geminiOnlyEnv,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: MockLiveSyncKeychainRunner()),
            logger: TurnaLogger(logFileURL: nil)
        )
        let geminiOnlyCandidate = await geminiOnlyImporter.scanLiveCandidateOnly(now: now)
        #expect(geminiOnlyCandidate == nil)

        // 2. Only stale google_accounts.json remains with zero live token files or Keychain entries: must return nil.
        let ghostEnv = AntigravityEnvironment.sandbox(rootDirectory: root.appendingPathComponent("ghost-only", isDirectory: true))
        try fileStore.writeData(
            try liveSyncJSONData(["active": "stale@example.test", "old": []]),
            to: ghostEnv.googleAccountsURL
        )
        let ghostImporter = AntigravityToolsImporter(
            environment: ghostEnv,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: MockLiveSyncKeychainRunner()),
            logger: TurnaLogger(logFileURL: nil)
        )
        let ghostCandidate = await ghostImporter.scanLiveCandidateOnly(now: now)
        #expect(ghostCandidate == nil)
    }

    @Test("scanLiveCandidateOnly leaves email unset when live agy Keychain token has no embedded identity despite stale google_accounts.json")
    func liveSyncDoesNotAssignStaleGoogleAccountsEmailToUnlabelledToken() async throws {
        let root = try makeLiveSyncSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let fileStore = AtomicFileStore()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiryISO = now.addingTimeInterval(3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

        // Stale google_accounts.json from an older account; new agy Keychain token omits id_token & id_token_email.
        try fileStore.writeData(
            try liveSyncJSONData(["active": "old@example.test", "old": []]),
            to: env.googleAccountsURL
        )
        let keychainRunner = MockLiveSyncKeychainRunner(
            initialKeychain: [
                "\(TurnaKeychainConstants.antigravityService)::\(TurnaKeychainConstants.antigravityAccount)":
                    try encodeLiveSyncGoKeyringJSON([
                        "token": [
                            "access_token": "SYNTHETIC_UNLABELLED_NEW_ACCESS",
                            "refresh_token": "SYNTHETIC_UNLABELLED_NEW_REFRESH",
                            "token_type": "Bearer",
                            "expiry": expiryISO,
                        ],
                        "auth_method": "consumer",
                    ]),
            ]
        )

        let importer = AntigravityToolsImporter(
            environment: env,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: keychainRunner),
            logger: TurnaLogger(logFileURL: nil)
        )
        let candidate = try #require(await importer.scanLiveCandidateOnly(now: now))
        #expect(candidate.profile.email == nil)
        #expect(candidate.profile.providerAccountID == nil)
        if case let .antigravity(creds)? = candidate.credentials {
            #expect(creds.accessToken == "SYNTHETIC_UNLABELLED_NEW_ACCESS")
            #expect(creds.refreshToken == "SYNTHETIC_UNLABELLED_NEW_REFRESH")
        } else {
            Issue.record("Expected credentials from unlabelled agy Keychain token")
        }
    }

    @Test("scanLiveCandidateOnly reads active unified Keychain and disk slot when unified session flag exists even if legacy slot is also present")
    func liveSyncPrefersActiveUnifiedSlotWhenFlagExists() async throws {
        let root = try makeLiveSyncSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let fileStore = AtomicFileStore()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiryISO = now.addingTimeInterval(3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

        // Create `agy`'s unified session flag (`antigravity-oauth-token-unified-session`).
        try fileStore.writeData(Data("1\n".utf8), to: env.agyUnifiedSessionFlagURL)

        let legacyJWT = try makeLiveSyncJWT(email: "legacy@example.test", sub: "sub-legacy-001", name: "Legacy User")
        let unifiedJWT = try makeLiveSyncJWT(email: "unified-active@example.test", sub: "sub-unified-999", name: "Unified Active")

        let bothSlotsRunner = MockLiveSyncKeychainRunner(
            initialKeychain: [
                "\(TurnaKeychainConstants.antigravityService)::\(TurnaKeychainConstants.antigravityAccount)":
                    try encodeLiveSyncGoKeyringJSON([
                        "token": [
                            "access_token": "SYNTHETIC_LEGACY_SLOT_ACCESS",
                            "refresh_token": "SYNTHETIC_LEGACY_SLOT_REFRESH",
                            "id_token": legacyJWT,
                            "expiry": expiryISO,
                        ],
                        "id_token_email": "legacy@example.test",
                    ]),
                "\(TurnaKeychainConstants.antigravityService)::antigravity-unified":
                    try encodeLiveSyncGoKeyringJSON([
                        "token": [
                            "access_token": "SYNTHETIC_UNIFIED_SLOT_ACCESS",
                            "refresh_token": "SYNTHETIC_UNIFIED_SLOT_REFRESH",
                            "id_token": unifiedJWT,
                            "expiry": expiryISO,
                        ],
                        "id_token_email": "unified-active@example.test",
                    ]),
            ]
        )

        let importer = AntigravityToolsImporter(
            environment: env,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: bothSlotsRunner),
            logger: TurnaLogger(logFileURL: nil)
        )
        let candidate = try #require(await importer.scanLiveCandidateOnly(now: now))
        #expect(candidate.profile.email == "unified-active@example.test")
        #expect(candidate.profile.providerAccountID == "sub-unified-999")
        if case let .antigravity(creds)? = candidate.credentials {
            #expect(creds.accessToken == "SYNTHETIC_UNIFIED_SLOT_ACCESS")
            #expect(creds.refreshToken == "SYNTHETIC_UNIFIED_SLOT_REFRESH")
        } else {
            Issue.record("Expected credentials from active unified Keychain slot")
        }

        let commands = (await bothSlotsRunner.requests()).map { String(decoding: $0.stdinData ?? Data(), as: UTF8.self) }
        #expect(commands.count == 1)
        #expect(commands[0].contains("-a \"antigravity-unified\""))

        // When unified Keychain is absent but unified disk token exists alongside stale legacy Keychain,
        // active unified disk token must win without falling back to stale legacy Keychain.
        try fileStore.writeData(
            try liveSyncJSONData([
                "token": [
                    "access_token": "SYNTHETIC_UNIFIED_DISK_ACCESS",
                    "refresh_token": "SYNTHETIC_UNIFIED_DISK_REFRESH",
                    "id_token": unifiedJWT,
                    "expiry": expiryISO,
                ],
                "id_token_email": "unified-active@example.test",
            ]),
            to: env.agyUnifiedOAuthTokenURL
        )
        let legacyOnlyKeychainRunner = MockLiveSyncKeychainRunner(
            initialKeychain: [
                "\(TurnaKeychainConstants.antigravityService)::\(TurnaKeychainConstants.antigravityAccount)":
                    try encodeLiveSyncGoKeyringJSON([
                        "token": [
                            "access_token": "SYNTHETIC_STALE_LEGACY_KC_ACCESS",
                            "refresh_token": "SYNTHETIC_STALE_LEGACY_KC_REFRESH",
                            "id_token": legacyJWT,
                            "expiry": expiryISO,
                        ],
                        "id_token_email": "legacy@example.test",
                    ]),
            ]
        )
        let diskFallbackImporter = AntigravityToolsImporter(
            environment: env,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: legacyOnlyKeychainRunner),
            logger: TurnaLogger(logFileURL: nil)
        )
        let diskCandidate = try #require(await diskFallbackImporter.scanLiveCandidateOnly(now: now))
        #expect(diskCandidate.profile.email == "unified-active@example.test")
        if case let .antigravity(creds)? = diskCandidate.credentials {
            #expect(creds.accessToken == "SYNTHETIC_UNIFIED_DISK_ACCESS")
        } else {
            Issue.record("Expected active unified disk credentials over stale legacy Keychain")
        }
    }

    @Test("LegacyImportMerger reconciles Antigravity accounts by verified email when one side lacks providerAccountID without creating duplicates")
    func antigravityEmailFallbackDeduplicationWhenProviderAccountIDMissing() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let vault = InMemoryKeychainStore()

        // Existing Antigravity account stored with email only (`providerAccountID == nil`).
        let existingEmailOnly = AccountProfile(
            id: AccountID("antigravity-email-only"),
            provider: .antigravity,
            label: "Primary User",
            email: "user@example.test",
            providerAccountID: nil,
            oauthClientKey: .enterprise,
            health: .active,
            importSource: .liveDetected,
            tokenExpiresAt: now.addingTimeInterval(600),
            createdAt: now.addingTimeInterval(-86_400),
            updatedAt: now.addingTimeInterval(-3600)
        )
        try await vault.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_OLD_ACCESS",
                    refreshToken: "SYNTHETIC_OLD_REFRESH",
                    expiresAt: now.addingTimeInterval(600),
                    oauthClientKey: AntigravityOAuthClientKey.enterprise.rawValue
                )
            ),
            slotID: existingEmailOnly.credentialSlotID
        )

        // Enriched live-synced candidate carries both the same verified email AND a fetched Google sub ID.
        let enrichedCandidate = DiscoveredImportCandidate(
            profile: AccountProfile(
                id: AccountID("antigravity-enriched-new-id"),
                provider: .antigravity,
                label: "Primary User",
                email: "USER@example.test",
                providerAccountID: "google-sub-123456",
                oauthClientKey: .enterprise,
                health: .active,
                importSource: .liveDetected,
                tokenExpiresAt: now.addingTimeInterval(3600),
                createdAt: now,
                updatedAt: now
            ),
            credentials: .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_FRESH_ACCESS",
                    refreshToken: "SYNTHETIC_FRESH_REFRESH",
                    expiresAt: now.addingTimeInterval(3600),
                    oauthClientKey: AntigravityOAuthClientKey.enterprise.rawValue
                )
            ),
            sourceName: "Live agy CLI",
            isCurrentlyActiveInSource: true
        )

        let firstMerge = try await LegacyImportMerger.merge(
            candidates: [enrichedCandidate],
            existingAccounts: [existingEmailOnly],
            into: vault,
            now: now
        )
        #expect(firstMerge.accounts.count == 1)
        #expect(firstMerge.summary.importedCount == 0)
        #expect(firstMerge.summary.updatedCount == 1)

        let updatedAccount = try #require(firstMerge.accounts.first)
        #expect(updatedAccount.id == existingEmailOnly.id)
        #expect(updatedAccount.providerAccountID == "google-sub-123456")
        #expect(updatedAccount.email == "user@example.test")
        if case let .antigravity(stored)? = try await vault.readCredentials(slotID: updatedAccount.credentialSlotID) {
            #expect(stored.accessToken == "SYNTHETIC_FRESH_ACCESS")
            #expect(stored.refreshToken == "SYNTHETIC_FRESH_REFRESH")
        } else {
            Issue.record("Expected updated credentials in existing slot")
        }

        // Reverse direction: existing has providerAccountID, candidate has same email without providerAccountID.
        let emailOnlyCandidate = DiscoveredImportCandidate(
            profile: AccountProfile(
                id: AccountID("antigravity-reverse-id"),
                provider: .antigravity,
                label: "Primary User",
                email: "user@example.test",
                providerAccountID: nil,
                oauthClientKey: .enterprise,
                health: .active,
                importSource: .liveDetected,
                tokenExpiresAt: now.addingTimeInterval(7200),
                createdAt: now,
                updatedAt: now
            ),
            credentials: .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_REVERSE_FRESH_ACCESS",
                    refreshToken: "SYNTHETIC_REVERSE_FRESH_REFRESH",
                    expiresAt: now.addingTimeInterval(7200),
                    oauthClientKey: AntigravityOAuthClientKey.enterprise.rawValue
                )
            ),
            sourceName: "Live agy CLI",
            isCurrentlyActiveInSource: true
        )
        let secondMerge = try await LegacyImportMerger.merge(
            candidates: [emailOnlyCandidate],
            existingAccounts: firstMerge.accounts,
            into: vault,
            now: now.addingTimeInterval(60)
        )
        #expect(secondMerge.accounts.count == 1)
        #expect(secondMerge.summary.importedCount == 0)
        #expect(secondMerge.summary.updatedCount == 1)
        #expect(secondMerge.accounts.first?.id == existingEmailOnly.id)
        #expect(secondMerge.accounts.first?.providerAccountID == "google-sub-123456")

        // Safety invariant: two distinct non-nil Google sub IDs sharing an email must NOT merge.
        let distinctSubCandidate = DiscoveredImportCandidate(
            profile: AccountProfile(
                id: AccountID("antigravity-distinct-sub"),
                provider: .antigravity,
                label: "Different Sub",
                email: "user@example.test",
                providerAccountID: "google-sub-999999",
                oauthClientKey: .enterprise,
                health: .ready,
                importSource: .liveDetected,
                tokenExpiresAt: now.addingTimeInterval(3600),
                createdAt: now,
                updatedAt: now
            ),
            credentials: .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_OTHER_SUB_ACCESS",
                    refreshToken: "SYNTHETIC_OTHER_SUB_REFRESH",
                    expiresAt: now.addingTimeInterval(3600),
                    oauthClientKey: AntigravityOAuthClientKey.enterprise.rawValue
                )
            ),
            sourceName: "Live agy CLI",
            isCurrentlyActiveInSource: false
        )
        let thirdMerge = try await LegacyImportMerger.merge(
            candidates: [distinctSubCandidate],
            existingAccounts: secondMerge.accounts,
            into: vault,
            now: now.addingTimeInterval(120)
        )
        #expect(thirdMerge.accounts.count == 2)
        #expect(thirdMerge.summary.importedCount == 1)
    }

    @Test("scanLiveCandidateOnly recognizes macOS keyring-mode unified session flag and reads gemini/antigravity-unified over a different legacy account")
    func liveSyncRecognizesKeyringUnifiedSessionFlagWithoutCLIFlag() async throws {
        let root = try makeLiveSyncSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let fileStore = AtomicFileStore()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiryISO = now.addingTimeInterval(3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

        #expect(TurnaKeychainConstants.antigravityUnifiedAccount == "antigravity-unified")
        #expect(env.agyKeyringUnifiedSessionFlagURL == env.homeDirectory
            .appendingPathComponent(".gemini", isDirectory: true)
            .appendingPathComponent("antigravity-unified-session", isDirectory: false)
            .standardizedFileURL)

        // macOS keyring-mode flag exists; the CLI-directory unified session flag does NOT exist.
        #expect(!env.hasActiveUnifiedSessionFlag)
        try fileStore.writeData(Data("1\n".utf8), to: env.agyKeyringUnifiedSessionFlagURL)
        #expect(env.hasActiveUnifiedSessionFlag)
        #expect(!FileManager.default.fileExists(atPath: env.agyUnifiedSessionFlagURL.path))

        let legacyJWT = try makeLiveSyncJWT(email: "legacy@example.test", sub: "sub-legacy-keyring", name: "Legacy User")
        let unifiedJWT = try makeLiveSyncJWT(email: "unified-keyring@example.test", sub: "sub-unified-keyring", name: "Unified Keyring")
        let keychainRunner = MockLiveSyncKeychainRunner(
            initialKeychain: [
                "\(TurnaKeychainConstants.antigravityService)::\(TurnaKeychainConstants.antigravityAccount)":
                    try encodeLiveSyncGoKeyringJSON([
                        "token": [
                            "access_token": "SYNTHETIC_LEGACY_KEYCHAIN_ACCESS",
                            "refresh_token": "SYNTHETIC_LEGACY_KEYCHAIN_REFRESH",
                            "id_token": legacyJWT,
                            "expiry": expiryISO,
                        ],
                        "auth_method": "consumer",
                        "id_token_email": "legacy@example.test",
                    ]),
                "\(TurnaKeychainConstants.antigravityService)::\(TurnaKeychainConstants.antigravityUnifiedAccount)":
                    try encodeLiveSyncGoKeyringJSON([
                        "token": [
                            "access_token": "SYNTHETIC_KEYRING_UNIFIED_ACCESS",
                            "refresh_token": "SYNTHETIC_KEYRING_UNIFIED_REFRESH",
                            "id_token": unifiedJWT,
                            "token_type": "Bearer",
                            "expiry": expiryISO,
                        ],
                        "auth_method": "consumer",
                        "id_token_email": "unified-keyring@example.test",
                    ]),
            ]
        )
        let importer = AntigravityToolsImporter(
            environment: env,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: keychainRunner),
            logger: TurnaLogger(logFileURL: nil)
        )

        let candidate = try #require(await importer.scanLiveCandidateOnly(now: now))
        #expect(candidate.profile.email == "unified-keyring@example.test")
        #expect(candidate.profile.providerAccountID == "sub-unified-keyring")
        #expect(candidate.profile.oauthClientKey == .enterprise)
        #expect(candidate.isCurrentlyActiveInSource)
        if case let .antigravity(creds)? = candidate.credentials {
            #expect(creds.accessToken == "SYNTHETIC_KEYRING_UNIFIED_ACCESS")
            #expect(creds.refreshToken == "SYNTHETIC_KEYRING_UNIFIED_REFRESH")
        } else {
            Issue.record("Expected credentials from gemini/antigravity-unified")
        }

        let commands = (await keychainRunner.requests()).map { String(decoding: $0.stdinData ?? Data(), as: UTF8.self) }
        #expect(commands.count == 1)
        #expect(commands[0].contains("-a \"\(TurnaKeychainConstants.antigravityUnifiedAccount)\""))
        #expect(!commands.contains { $0.contains("-a \"\(TurnaKeychainConstants.antigravityAccount)\"") })
    }
}
