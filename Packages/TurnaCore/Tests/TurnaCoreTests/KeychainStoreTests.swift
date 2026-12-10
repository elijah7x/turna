import Foundation
import Testing
import TurnaCore

private actor MockSubprocessRunner: SubprocessRunning {
    typealias Handler = @Sendable (SubprocessRequest) async throws -> SubprocessResult

    private let handler: Handler
    private(set) var recordedRequests: [SubprocessRequest] = []

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func run(_ request: SubprocessRequest) async throws -> SubprocessResult {
        recordedRequests.append(request)
        return try await handler(request)
    }

    func requests() -> [SubprocessRequest] {
        recordedRequests
    }
}

private enum MockLaunchError: Error, Sendable {
    case syntheticFailure
}

private func hexEncodeForTest(_ data: Data) -> String {
    let alphabet: [UInt8] = Array("0123456789abcdef".utf8)
    var bytes: [UInt8] = []
    bytes.reserveCapacity(data.count * 2)
    for byte in data {
        bytes.append(alphabet[Int(byte >> 4)])
        bytes.append(alphabet[Int(byte & 0x0F)])
    }
    return String(decoding: bytes, as: UTF8.self)
}

private func assertStrictSecurityInteractiveRequest(
    _ request: SubprocessRequest,
    forbiddenSubstrings: [String] = []
) {
    #expect(request.executablePath == "/usr/bin/security")
    #expect(request.arguments == ["-i"])
    #expect(request.environment == nil)

    for forbidden in forbiddenSubstrings {
        #expect(!request.arguments.contains(where: { $0.contains(forbidden) }))
    }
}

@Suite("KeychainStore and Credentials")
struct KeychainStoreTests {
    @Test("InMemoryKeychainStore supports raw data and typed AccountCredentials CRUD")
    func inMemoryKeychainStoreCRUD() async throws {
        let store = InMemoryKeychainStore()

        // Raw data CRUD
        let rawService = "com.example.test-service"
        let rawAccount = "slot-raw"
        #expect(try await store.readData(service: rawService, account: rawAccount) == nil)

        let payload1 = Data("SYNTHETIC_RAW_PAYLOAD_001".utf8)
        try await store.writeData(payload1, service: rawService, account: rawAccount)
        #expect(try await store.readData(service: rawService, account: rawAccount) == payload1)

        let payload2 = Data("SYNTHETIC_RAW_PAYLOAD_002".utf8)
        try await store.writeData(payload2, service: rawService, account: rawAccount)
        #expect(try await store.readData(service: rawService, account: rawAccount) == payload2)

        try await store.deleteData(service: rawService, account: rawAccount)
        #expect(try await store.readData(service: rawService, account: rawAccount) == nil)
        // Idempotent delete
        try await store.deleteData(service: rawService, account: rawAccount)

        // Typed AccountCredentials CRUD targeting TurnaKeychainConstants.ownService
        let expiresAt = Date(timeIntervalSince1970: 1_800_000_123.5)
        let lastRefresh = Date(timeIntervalSince1970: 1_800_000_000.25)

        let claudeCreds = AccountCredentials.claude(
            ClaudeOAuthCredentials(
                accessToken: "SYNTHETIC_CLAUDE_ACCESS_001",
                refreshToken: "SYNTHETIC_CLAUDE_REFRESH_001",
                expiresAt: expiresAt,
                scopes: ["user:inference", "user:profile"],
                subscriptionType: "max",
                rateLimitTier: "default_claude_max_20x"
            )
        )
        let codexCreds = AccountCredentials.codex(
            CodexAuthCredentials(
                authMode: "chatgpt",
                openAIAPIKey: "SYNTHETIC_CODEX_APIKEY_001",
                idToken: "SYNTHETIC_CODEX_ID_001",
                accessToken: "SYNTHETIC_CODEX_ACCESS_001",
                refreshToken: "SYNTHETIC_CODEX_REFRESH_001",
                accountID: "acct-codex-001",
                lastRefresh: lastRefresh
            )
        )
        let agyCreds = AccountCredentials.antigravity(
            AntigravityOAuthCredentials(
                accessToken: "SYNTHETIC_AGY_ACCESS_001",
                refreshToken: "SYNTHETIC_AGY_REFRESH_001",
                idToken: "SYNTHETIC_AGY_ID_001",
                tokenType: "Bearer",
                scope: "openid email profile",
                expiresAt: expiresAt,
                oauthClientKey: "antigravity_enterprise"
            )
        )

        try await store.writeCredentials(claudeCreds, slotID: "claude-slot-1")
        try await store.writeCredentials(codexCreds, slotID: "codex-slot-1")
        try await store.writeCredentials(agyCreds, slotID: "agy-slot-1")

        #expect(try await store.readCredentials(slotID: "claude-slot-1") == claudeCreds)
        #expect(try await store.readCredentials(slotID: "codex-slot-1") == codexCreds)
        #expect(try await store.readCredentials(slotID: "agy-slot-1") == agyCreds)

        // Stored under Turna's own canonical service
        let ownAccounts = try await store.listAccounts(forService: TurnaKeychainConstants.ownService)
        #expect(ownAccounts == ["agy-slot-1", "claude-slot-1", "codex-slot-1"])

        try await store.deleteCredentials(slotID: "codex-slot-1")
        #expect(try await store.readCredentials(slotID: "codex-slot-1") == nil)
    }

    @Test("InMemoryKeychainStore rejects invalid identifiers and corrupt credential payloads")
    func inMemoryKeychainStoreValidationAndDecodingFailure() async throws {
        let store = InMemoryKeychainStore()

        do {
            _ = try await store.readData(service: "", account: "acct")
            Issue.record("Expected invalidIdentifier for empty service")
        } catch let error as KeychainStoreError {
            #expect(error == .invalidIdentifier(field: "service"))
        }

        do {
            try await store.writeData(Data("x".utf8), service: "svc", account: "bad\naccount")
            Issue.record("Expected invalidIdentifier for newline in account")
        } catch let error as KeychainStoreError {
            #expect(error == .invalidIdentifier(field: "account"))
        }

        let corruptSecret = Data("{not-json-SYNTHETIC_SECRET_999".utf8)
        try await store.writeData(corruptSecret, service: TurnaKeychainConstants.ownService, account: "corrupt-slot")

        do {
            _ = try await store.readCredentials(slotID: "corrupt-slot")
            Issue.record("Expected decodingFailed for corrupt JSON")
        } catch let error as KeychainStoreError {
            #expect(error == .decodingFailed)
            #expect(!String(describing: error).contains("SYNTHETIC_SECRET_999"))
            #expect(!String(reflecting: error).contains("SYNTHETIC_SECRET_999"))
        }
    }

    @Test("Credential descriptions and debugDescriptions always redact all secret tokens")
    func credentialDescriptionsRedactSecrets() {
        let secrets = [
            "SYNTHETIC_CLAUDE_ACCESS_001",
            "SYNTHETIC_CLAUDE_REFRESH_001",
            "SYNTHETIC_CLAUDE_SIBLING_001",
            "SYNTHETIC_CODEX_APIKEY_001",
            "SYNTHETIC_CODEX_ID_001",
            "SYNTHETIC_CODEX_ACCESS_001",
            "SYNTHETIC_CODEX_REFRESH_001",
            "SYNTHETIC_AGY_ACCESS_001",
            "SYNTHETIC_AGY_REFRESH_001",
            "SYNTHETIC_AGY_ID_001",
        ]

        let claude = ClaudeOAuthCredentials(
            accessToken: "SYNTHETIC_CLAUDE_ACCESS_001",
            refreshToken: "SYNTHETIC_CLAUDE_REFRESH_001",
            expiresAt: Date(timeIntervalSince1970: 1_800_000_000),
            scopes: ["user:inference"],
            subscriptionType: "max",
            rateLimitTier: "default_claude_max_20x",
            refreshTokenExpiresAt: Date(timeIntervalSince1970: 1_800_100_000),
            rawOAuthObjectJSON: "{\"secret\":\"SYNTHETIC_CLAUDE_ACCESS_001\"}",
            oauthAccountSnapshotJSON: "{\"account\":\"SYNTHETIC_CLAUDE_REFRESH_001\"}",
            rawRootSiblingsJSON: "{\"mcpOAuth\":\"SYNTHETIC_CLAUDE_SIBLING_001\"}"
        )
        let codex = CodexAuthCredentials(
            authMode: "chatgpt",
            openAIAPIKey: "SYNTHETIC_CODEX_APIKEY_001",
            idToken: "SYNTHETIC_CODEX_ID_001",
            accessToken: "SYNTHETIC_CODEX_ACCESS_001",
            refreshToken: "SYNTHETIC_CODEX_REFRESH_001",
            accountID: "acct-1",
            lastRefresh: Date(timeIntervalSince1970: 1_800_000_000),
            userID: "user-1",
            rawTokensExtraJSON: "{\"extra\":\"SYNTHETIC_CODEX_ACCESS_001\"}"
        )
        let antigravity = AntigravityOAuthCredentials(
            accessToken: "SYNTHETIC_AGY_ACCESS_001",
            refreshToken: "SYNTHETIC_AGY_REFRESH_001",
            idToken: "SYNTHETIC_AGY_ID_001",
            tokenType: "Bearer",
            scope: "openid email",
            expiresAt: Date(timeIntervalSince1970: 1_800_000_000),
            oauthClientKey: "antigravity_gcp"
        )

        let outputs: [String] = [
            String(describing: claude),
            String(reflecting: claude),
            String(describing: codex),
            String(reflecting: codex),
            String(describing: antigravity),
            String(reflecting: antigravity),
            String(describing: AccountCredentials.claude(claude)),
            String(reflecting: AccountCredentials.claude(claude)),
            String(describing: AccountCredentials.codex(codex)),
            String(reflecting: AccountCredentials.codex(codex)),
            String(describing: AccountCredentials.antigravity(antigravity)),
            String(reflecting: AccountCredentials.antigravity(antigravity)),
        ]

        for output in outputs {
            #expect(output.contains("<REDACTED>"))
            for secret in secrets {
                #expect(!output.contains(secret))
            }
        }
    }
}

@Suite("SharedKeychainBridge")
struct SharedKeychainBridgeTests {
    @Test("writeSecret encodes tricky JSON bytes via -X hex on stdin and passes ONLY [-i] in argv")
    func writeSecretUsesStdinHexOnlyAndStrictArgv() async throws {
        let trickyJSON = """
        {
          "claudeAiOauth": {
            "accessToken": "SYNTHETIC_ACCESS_001",
            "refreshToken": "SYNTHETIC_REFRESH_001",
            "note": "quote \\"here\\" and backslash \\\\ and UTF-8 晴空素瓷"
          }
        }
        """
        let payloadData = Data(trickyJSON.utf8)
        let expectedHex = hexEncodeForTest(payloadData)

        let runner = MockSubprocessRunner { _ in
            SubprocessResult(exitCode: 0)
        }
        let bridge = SharedKeychainBridge(subprocessRunner: runner)

        try await bridge.writeSecret(
            payloadData,
            service: TurnaKeychainConstants.claudeSharedService,
            account: "test-user"
        )

        let requests = await runner.requests()
        #expect(requests.count == 1)
        let req = try #require(requests.first)
        assertStrictSecurityInteractiveRequest(
            req,
            forbiddenSubstrings: ["SYNTHETIC_ACCESS_001", "SYNTHETIC_REFRESH_001", expectedHex, "-w", "-X"]
        )

        let stdinString = String(decoding: try #require(req.stdinData), as: UTF8.self)
        let expectedCommand = "add-generic-password -U -s \"Claude Code-credentials\" -a \"test-user\" -X \"\(expectedHex)\"\n"
        #expect(stdinString == expectedCommand)
    }

    @Test("readSecret handles plain UTF-8, hex fallback, and item-not-found cases")
    func readSecretPlainHexAndNotFound() async throws {
        let trickyPayload = Data("{\"accessToken\":\"SYNTHETIC_ACCESS_002\",\"note\":\"line1\\nquote\\\"\\\\晴空\"}\n".utf8)
        let trickyHex = hexEncodeForTest(trickyPayload)

        let runner = MockSubprocessRunner { request in
            let cmd = String(decoding: request.stdinData ?? Data(), as: UTF8.self)
            if cmd.contains("-a \"plain-user\"") {
                return SubprocessResult(exitCode: 0, stdout: Data("{\"accessToken\":\"SYNTHETIC_ACCESS_001\"}\n".utf8))
            }
            if cmd.contains("-a \"hex-user\"") {
                return SubprocessResult(exitCode: 0, stdout: Data((trickyHex + "\n").utf8))
            }
            if cmd.contains("-a \"prefixed-hex-user\"") {
                return SubprocessResult(exitCode: 0, stdout: Data(("0x" + hexEncodeForTest(Data("SYNTHETIC_ACCESS_003".utf8)) + "\n").utf8))
            }
            if cmd.contains("-a \"missing-44\"") {
                return SubprocessResult(exitCode: 44)
            }
            if cmd.contains("-a \"missing-stderr\"") {
                return SubprocessResult(
                    exitCode: 1,
                    stderr: Data("security: SecKeychainSearchCopyNext: The specified item could not be found in the keychain.\n".utf8)
                )
            }
            return SubprocessResult(exitCode: 99)
        }
        let bridge = SharedKeychainBridge(subprocessRunner: runner)

        let plain = try await bridge.readSecret(service: TurnaKeychainConstants.claudeSharedService, account: "plain-user")
        #expect(plain == Data("{\"accessToken\":\"SYNTHETIC_ACCESS_001\"}".utf8))

        let decodedHex = try await bridge.readSecret(service: TurnaKeychainConstants.claudeSharedService, account: "hex-user")
        #expect(decodedHex == trickyPayload)

        let decodedPrefixedHex = try await bridge.readSecret(service: TurnaKeychainConstants.claudeSharedService, account: "prefixed-hex-user")
        #expect(decodedPrefixedHex == Data("SYNTHETIC_ACCESS_003".utf8))

        let missing44 = try await bridge.readSecret(service: TurnaKeychainConstants.claudeSharedService, account: "missing-44")
        #expect(missing44 == nil)

        let missingStderr = try await bridge.readSecret(service: TurnaKeychainConstants.claudeSharedService, account: "missing-stderr")
        #expect(missingStderr == nil)

        let requests = await runner.requests()
        #expect(requests.count == 5)
        for req in requests {
            assertStrictSecurityInteractiveRequest(req)
        }
    }

    @Test("writeSecret with allowAllApplications performs backup -> delete -> add -A and rolls back on add failure")
    func writeSecretAllowAllApplicationsRollsBackOnAddFailure() async throws {
        let oldSecret = Data("{\"access_token\":\"SYNTHETIC_OLD_TOKEN_001\",\"refresh_token\":\"SYNTHETIC_OLD_REFRESH_001\"}".utf8)
        let newSecret = Data("{\"access_token\":\"SYNTHETIC_NEW_TOKEN_002\",\"refresh_token\":\"SYNTHETIC_NEW_REFRESH_002\"}".utf8)
        let oldHex = hexEncodeForTest(oldSecret)
        let newHex = hexEncodeForTest(newSecret)

        let runner = MockSubprocessRunner { request in
            let cmd = String(decoding: request.stdinData ?? Data(), as: UTF8.self)
            if cmd.hasPrefix("find-generic-password") {
                return SubprocessResult(exitCode: 0, stdout: oldSecret + Data("\n".utf8))
            }
            if cmd.hasPrefix("delete-generic-password") {
                return SubprocessResult(exitCode: 0)
            }
            if cmd.hasPrefix("add-generic-password -A "), cmd.contains(newHex) {
                return SubprocessResult(
                    exitCode: 50,
                    stderr: Data("security: SecKeychainItemCreateFromContent failed\n".utf8)
                )
            }
            if cmd.hasPrefix("add-generic-password -A "), cmd.contains(oldHex) {
                return SubprocessResult(exitCode: 0)
            }
            return SubprocessResult(exitCode: 99)
        }
        let bridge = SharedKeychainBridge(subprocessRunner: runner)

        do {
            try await bridge.writeSecret(
                newSecret,
                service: TurnaKeychainConstants.antigravityService,
                account: TurnaKeychainConstants.antigravityAccount,
                allowAllApplications: true
            )
            Issue.record("Expected subprocessFailed when add -A fails")
        } catch let error as KeychainStoreError {
            #expect(error == .subprocessFailed(operation: "add-generic-password", exitCode: 50, timedOut: false))
            let described = String(describing: error) + " " + String(reflecting: error)
            #expect(!described.contains("SYNTHETIC_OLD_TOKEN_001"))
            #expect(!described.contains("SYNTHETIC_NEW_TOKEN_002"))
            #expect(!described.contains(oldHex))
            #expect(!described.contains(newHex))
        }

        let requests = await runner.requests()
        #expect(requests.count == 5)
        for req in requests {
            assertStrictSecurityInteractiveRequest(
                req,
                forbiddenSubstrings: ["SYNTHETIC_OLD_TOKEN_001", "SYNTHETIC_NEW_TOKEN_002", oldHex, newHex]
            )
        }

        let commands = requests.map { String(decoding: $0.stdinData ?? Data(), as: UTF8.self) }
        #expect(commands[0] == "find-generic-password -w -s \"gemini\" -a \"antigravity\"\n")
        #expect(commands[1] == "delete-generic-password -s \"gemini\" -a \"antigravity\"\n")
        #expect(commands[2] == "add-generic-password -A -s \"gemini\" -a \"antigravity\" -X \"\(newHex)\"\n")
        #expect(commands[3] == "delete-generic-password -s \"gemini\" -a \"antigravity\"\n")
        #expect(commands[4] == "add-generic-password -A -s \"gemini\" -a \"antigravity\" -X \"\(oldHex)\"\n")
    }

    @Test("writeSecret with allowAllApplications reports rollbackFailed if restore also fails")
    func writeSecretAllowAllApplicationsReportsRollbackFailure() async throws {
        let oldSecret = Data("{\"access_token\":\"SYNTHETIC_OLD_TOKEN_003\"}".utf8)
        let newSecret = Data("{\"access_token\":\"SYNTHETIC_NEW_TOKEN_004\"}".utf8)
        let oldHex = hexEncodeForTest(oldSecret)
        let newHex = hexEncodeForTest(newSecret)

        let runner = MockSubprocessRunner { request in
            let cmd = String(decoding: request.stdinData ?? Data(), as: UTF8.self)
            if cmd.hasPrefix("find-generic-password") {
                return SubprocessResult(exitCode: 0, stdout: oldSecret + Data("\n".utf8))
            }
            if cmd.hasPrefix("delete-generic-password") {
                return SubprocessResult(exitCode: 0)
            }
            if cmd.contains(newHex) {
                return SubprocessResult(exitCode: 50)
            }
            if cmd.contains(oldHex) {
                return SubprocessResult(exitCode: 51)
            }
            return SubprocessResult(exitCode: 99)
        }
        let bridge = SharedKeychainBridge(subprocessRunner: runner)

        do {
            try await bridge.writeSecret(
                newSecret,
                service: TurnaKeychainConstants.antigravityService,
                account: TurnaKeychainConstants.antigravityAccount,
                allowAllApplications: true
            )
            Issue.record("Expected rollbackFailed when both add and restore fail")
        } catch let error as KeychainStoreError {
            #expect(error == .rollbackFailed(operation: "add-generic-password", primaryExitCode: 50, rollbackExitCode: 51))
            #expect(!String(describing: error).contains("SYNTHETIC_OLD_TOKEN_003"))
            #expect(!String(describing: error).contains("SYNTHETIC_NEW_TOKEN_004"))
        }
    }

    @Test("writeSecret rejects newline injection before spawning subprocess and escapes quotes")
    func rejectsInjectionAndEscapesQuotes() async throws {
        let runner = MockSubprocessRunner { _ in
            SubprocessResult(exitCode: 0)
        }
        let bridge = SharedKeychainBridge(subprocessRunner: runner)

        do {
            try await bridge.writeSecret(
                Data("SYNTHETIC_ACCESS_005".utf8),
                service: "bad\nservice",
                account: "user"
            )
            Issue.record("Expected invalidIdentifier for newline in service")
        } catch let error as KeychainStoreError {
            #expect(error == .invalidIdentifier(field: "service"))
        }
        #expect((await runner.requests()).isEmpty)

        try await bridge.writeSecret(
            Data("SYNTHETIC_ACCESS_006".utf8),
            service: "svc\"quoted\\name",
            account: "acct\"1"
        )
        let requests = await runner.requests()
        #expect(requests.count == 1)
        let stdinText = String(decoding: try #require(requests.first?.stdinData), as: UTF8.self)
        #expect(stdinText.contains("-s \"svc\\\"quoted\\\\name\" -a \"acct\\\"1\""))
    }

    @Test("deleteSecret is idempotent on missing items and propagates subprocess launch errors safely")
    func deleteSecretIdempotencyAndSafeLaunchErrors() async throws {
        let runner = MockSubprocessRunner { request in
            let cmd = String(decoding: request.stdinData ?? Data(), as: UTF8.self)
            if cmd.contains("-a \"missing\"") {
                return SubprocessResult(exitCode: 44)
            }
            if cmd.contains("-a \"launch-fail\"") {
                throw MockLaunchError.syntheticFailure
            }
            return SubprocessResult(exitCode: 0)
        }
        let bridge = SharedKeychainBridge(subprocessRunner: runner)

        try await bridge.deleteSecret(service: TurnaKeychainConstants.claudeSwapService, account: "present")
        try await bridge.deleteSecret(service: TurnaKeychainConstants.claudeSwapService, account: "missing")

        do {
            try await bridge.deleteSecret(service: TurnaKeychainConstants.claudeSwapService, account: "launch-fail")
            Issue.record("Expected subprocessLaunchFailed")
        } catch let error as KeychainStoreError {
            #expect(error == .subprocessLaunchFailed(operation: "delete-generic-password"))
        }
    }

    @Test("listAccountNames parses dump-keychain metadata without requesting secret decryption")
    func listAccountNamesParsesDumpKeychainWithoutSecrets() async throws {
        let dumpOutput = """
        keychain: "/Library/Keychains/mock.keychain-db"
        version: 512
        class: "genp"
        attributes:
            "acct"<blob>="slot-2"
            "svce"<blob>="claude-swap"
        keychain: "/Library/Keychains/mock.keychain-db"
        version: 512
        class: "genp"
        attributes:
            "acct"<blob>=0x736C6F742D31  "slot-1"
            "svce"<blob>="claude-swap"
        keychain: "/Library/Keychains/mock.keychain-db"
        version: 512
        class: "genp"
        attributes:
            "acct"<blob>="slot-2"
            "svce"<blob>="claude-swap"
        keychain: "/Library/Keychains/mock.keychain-db"
        version: 512
        class: "inet"
        attributes:
            "acct"<blob>="ignored-inet"
            "svce"<blob>="claude-swap"
        keychain: "/Library/Keychains/mock.keychain-db"
        version: 512
        class: "genp"
        attributes:
            "acct"<blob>="other-service-slot"
            "svce"<blob>="other-service"
        """

        let runner = MockSubprocessRunner { _ in
            SubprocessResult(exitCode: 0, stdout: Data(dumpOutput.utf8))
        }
        let bridge = SharedKeychainBridge(subprocessRunner: runner)

        let accounts = try await bridge.listAccountNames(forService: TurnaKeychainConstants.claudeSwapService)
        #expect(accounts == ["slot-1", "slot-2"])

        let requests = await runner.requests()
        #expect(requests.count == 1)
        let req = try #require(requests.first)
        assertStrictSecurityInteractiveRequest(req, forbiddenSubstrings: ["-d"])
        let stdinText = String(decoding: try #require(req.stdinData), as: UTF8.self)
        #expect(stdinText == "dump-keychain\n")
        #expect(!stdinText.contains("-d"))
    }

    @Test("writeSecret with allowAllApplications restores backup even on CancellationError after delete")
    func writeSecretAllowAllApplicationsRestoresBackupOnCancellation() async throws {
        let oldSecret = Data("{\"access_token\":\"SYNTHETIC_OLD_CANCEL_001\"}".utf8)
        let newSecret = Data("{\"access_token\":\"SYNTHETIC_NEW_CANCEL_002\"}".utf8)
        let oldHex = hexEncodeForTest(oldSecret)
        let newHex = hexEncodeForTest(newSecret)

        let runner = MockSubprocessRunner { request in
            let cmd = String(decoding: request.stdinData ?? Data(), as: UTF8.self)
            if cmd.hasPrefix("find-generic-password") {
                return SubprocessResult(exitCode: 0, stdout: oldSecret + Data("\n".utf8))
            }
            if cmd.hasPrefix("delete-generic-password") {
                return SubprocessResult(exitCode: 0)
            }
            if cmd.hasPrefix("add-generic-password -A "), cmd.contains(newHex) {
                throw CancellationError()
            }
            if cmd.hasPrefix("add-generic-password -A "), cmd.contains(oldHex) {
                return SubprocessResult(exitCode: 0)
            }
            return SubprocessResult(exitCode: 99)
        }
        let bridge = SharedKeychainBridge(subprocessRunner: runner)

        do {
            try await bridge.writeSecret(
                newSecret,
                service: TurnaKeychainConstants.antigravityService,
                account: TurnaKeychainConstants.antigravityAccount,
                allowAllApplications: true
            )
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            // expected
        }

        let requests = await runner.requests()
        #expect(requests.count == 5)
        let commands = requests.map { String(decoding: $0.stdinData ?? Data(), as: UTF8.self) }
        #expect(commands[3] == "delete-generic-password -s \"gemini\" -a \"antigravity\"\n")
        #expect(commands[4] == "add-generic-password -A -s \"gemini\" -a \"antigravity\" -X \"\(oldHex)\"\n")
        #expect(bridge.recoverableBackup(service: TurnaKeychainConstants.antigravityService, account: TurnaKeychainConstants.antigravityAccount) == nil)

        // When rollback ALSO fails during cancellation, rollbackFailed is propagated and backup remains recoverable!
        let failingRollbackRunner = MockSubprocessRunner { request in
            let cmd = String(decoding: request.stdinData ?? Data(), as: UTF8.self)
            if cmd.hasPrefix("find-generic-password") {
                return SubprocessResult(exitCode: 0, stdout: oldSecret + Data("\n".utf8))
            }
            if cmd.hasPrefix("delete-generic-password") {
                return SubprocessResult(exitCode: 0)
            }
            if cmd.hasPrefix("add-generic-password -A "), cmd.contains(newHex) {
                throw CancellationError()
            }
            return SubprocessResult(exitCode: 55)
        }
        let failingBridge = SharedKeychainBridge(subprocessRunner: failingRollbackRunner)
        do {
            try await failingBridge.writeSecret(
                newSecret,
                service: TurnaKeychainConstants.antigravityService,
                account: TurnaKeychainConstants.antigravityAccount,
                allowAllApplications: true
            )
            Issue.record("Expected rollbackFailed when cancellation restore fails")
        } catch let error as KeychainStoreError {
            #expect(error == .rollbackFailed(operation: "add-generic-password", primaryExitCode: -1, rollbackExitCode: 55))
        }
        #expect(
            failingBridge.recoverableBackup(
                service: TurnaKeychainConstants.antigravityService,
                account: TurnaKeychainConstants.antigravityAccount
            ) == oldSecret
        )
    }

    @Test("writeSecret writes >4KB payloads in-process without ever exposing secrets in security argv")
    func writeSecretLargePayloadNeverExposesArgv() async throws {
        let largePayload = Data(repeating: 0x61, count: 4_200)
        let expectedHex = hexEncodeForTest(largePayload)
        let largeBackup = Data(repeating: 0x62, count: 4_200)

        actor RecordedLargeWrites {
            var calls: [(Data, String, String, Bool)] = []
            func record(_ data: Data, _ service: String, _ account: String, _ allowAll: Bool) {
                calls.append((data, service, account, allowAll))
            }
            func snapshot() -> [(Data, String, String, Bool)] { calls }
        }

        // 1. allowAllApplications == false -> zero subprocesses spawned, written in-process via largeSecretWriter.
        let standardWrites = RecordedLargeWrites()
        let standardRunner = MockSubprocessRunner { _ in
            SubprocessResult(exitCode: 0)
        }
        let standardBridge = SharedKeychainBridge(
            subprocessRunner: standardRunner,
            largeSecretWriter: { data, service, account, allowAll in
                await standardWrites.record(data, service, account, allowAll)
            }
        )
        try await standardBridge.writeSecret(
            largePayload,
            service: TurnaKeychainConstants.claudeSharedService,
            account: "large-user",
            allowAllApplications: false
        )

        #expect((await standardRunner.requests()).isEmpty)
        let recorded1 = await standardWrites.snapshot()
        #expect(recorded1.count == 1)
        #expect(recorded1.first?.0 == largePayload && recorded1.first?.3 == false)

        // 2. allowAllApplications == true -> subprocesses ONLY use ["-i"] (zero secrets in argv),
        //    primary >4KB write fails -> rollback >4KB write restores largeBackup cleanly.
        let sharedWrites = RecordedLargeWrites()
        let sharedRunner = MockSubprocessRunner { request in
            assertStrictSecurityInteractiveRequest(request, forbiddenSubstrings: [expectedHex, "aaaa"])
            let cmd = String(decoding: request.stdinData ?? Data(), as: UTF8.self)
            if cmd.hasPrefix("find-generic-password") {
                return SubprocessResult(exitCode: 0, stdout: largeBackup + Data("\n".utf8))
            }
            if cmd.hasPrefix("delete-generic-password") {
                return SubprocessResult(exitCode: 0)
            }
            return SubprocessResult(exitCode: 99)
        }
        let sharedBridge = SharedKeychainBridge(
            subprocessRunner: sharedRunner,
            largeSecretWriter: { data, service, account, allowAll in
                await sharedWrites.record(data, service, account, allowAll)
                if data == largePayload {
                    throw KeychainStoreError.osStatus(operation: "SecItemAdd", status: -25293)
                }
            }
        )

        do {
            try await sharedBridge.writeSecret(
                largePayload,
                service: TurnaKeychainConstants.antigravityService,
                account: TurnaKeychainConstants.antigravityAccount,
                allowAllApplications: true
            )
            Issue.record("Expected osStatus when large -A write fails")
        } catch let error as KeychainStoreError {
            #expect(error == .osStatus(operation: "SecItemAdd", status: -25293))
        }

        let sharedRequests = await sharedRunner.requests()
        for req in sharedRequests {
            assertStrictSecurityInteractiveRequest(req, forbiddenSubstrings: [expectedHex])
        }
        let recorded2 = await sharedWrites.snapshot()
        #expect(recorded2.count == 2)
        #expect(recorded2[0].0 == largePayload && recorded2[0].3 == true)
        #expect(recorded2[1].0 == largeBackup && recorded2[1].3 == true)
    }

    @Test("writeSecret with skipLiveBackupRead issues zero find-generic-password commands, executes delete + add -A, and restores backup on add failure")
    func writeSecretAllowAllApplicationsSkipLiveBackupReadAndRestoreOnFailure() async throws {
        let backupSecret = Data("{\"access_token\":\"SYNTHETIC_DISK_BACKUP_001\",\"refresh_token\":\"SYNTHETIC_DISK_BACKUP_R\"}".utf8)
        let newSecret = Data("{\"access_token\":\"SYNTHETIC_SKIP_NEW_002\",\"refresh_token\":\"SYNTHETIC_SKIP_NEW_R\"}".utf8)
        let backupHex = hexEncodeForTest(backupSecret)
        let newHex = hexEncodeForTest(newSecret)

        // 1. Success path: zero find-generic-password calls, executes delete -> add -A.
        let successRunner = MockSubprocessRunner { request in
            let cmd = String(decoding: request.stdinData ?? Data(), as: UTF8.self)
            if cmd.hasPrefix("delete-generic-password") || cmd.hasPrefix("add-generic-password -A ") {
                return SubprocessResult(exitCode: 0)
            }
            return SubprocessResult(exitCode: 99)
        }
        let successBridge = SharedKeychainBridge(subprocessRunner: successRunner)

        try await successBridge.writeSecret(
            newSecret,
            service: TurnaKeychainConstants.antigravityService,
            account: TurnaKeychainConstants.antigravityAccount,
            allowAllApplications: true,
            skipLiveBackupRead: true,
            rollbackBackupData: backupSecret
        )

        let successRequests = await successRunner.requests()
        #expect(successRequests.count == 2)
        for req in successRequests {
            assertStrictSecurityInteractiveRequest(
                req,
                forbiddenSubstrings: ["SYNTHETIC_DISK_BACKUP_001", "SYNTHETIC_SKIP_NEW_002", backupHex, newHex]
            )
        }
        let successCommands = successRequests.map { String(decoding: $0.stdinData ?? Data(), as: UTF8.self) }
        #expect(!successCommands.contains { $0.hasPrefix("find-generic-password") })
        #expect(successCommands[0] == "delete-generic-password -s \"gemini\" -a \"antigravity\"\n")
        #expect(successCommands[1] == "add-generic-password -A -s \"gemini\" -a \"antigravity\" -X \"\(newHex)\"\n")
        #expect(successBridge.recoverableBackup(service: TurnaKeychainConstants.antigravityService, account: TurnaKeychainConstants.antigravityAccount) == nil)

        // 2. Failure path: add -A fails -> restores caller-supplied backup with zero find-generic-password calls.
        let failingRunner = MockSubprocessRunner { request in
            let cmd = String(decoding: request.stdinData ?? Data(), as: UTF8.self)
            if cmd.hasPrefix("delete-generic-password") {
                return SubprocessResult(exitCode: 0)
            }
            if cmd.hasPrefix("add-generic-password -A "), cmd.contains(newHex) {
                return SubprocessResult(exitCode: 50, stderr: Data("security: write failed\n".utf8))
            }
            if cmd.hasPrefix("add-generic-password -A "), cmd.contains(backupHex) {
                return SubprocessResult(exitCode: 0)
            }
            return SubprocessResult(exitCode: 99)
        }
        let failingBridge = SharedKeychainBridge(subprocessRunner: failingRunner)

        do {
            try await failingBridge.writeSecret(
                newSecret,
                service: TurnaKeychainConstants.antigravityService,
                account: TurnaKeychainConstants.antigravityAccount,
                allowAllApplications: true,
                skipLiveBackupRead: true,
                rollbackBackupData: backupSecret
            )
            Issue.record("Expected subprocessFailed when add -A fails")
        } catch let error as KeychainStoreError {
            #expect(error == .subprocessFailed(operation: "add-generic-password", exitCode: 50, timedOut: false))
        }

        let failingRequests = await failingRunner.requests()
        #expect(failingRequests.count == 4)
        for req in failingRequests {
            assertStrictSecurityInteractiveRequest(
                req,
                forbiddenSubstrings: ["SYNTHETIC_DISK_BACKUP_001", "SYNTHETIC_SKIP_NEW_002", backupHex, newHex]
            )
        }
        let failingCommands = failingRequests.map { String(decoding: $0.stdinData ?? Data(), as: UTF8.self) }
        #expect(!failingCommands.contains { $0.hasPrefix("find-generic-password") })
        #expect(failingCommands[0] == "delete-generic-password -s \"gemini\" -a \"antigravity\"\n")
        #expect(failingCommands[1] == "add-generic-password -A -s \"gemini\" -a \"antigravity\" -X \"\(newHex)\"\n")
        #expect(failingCommands[2] == "delete-generic-password -s \"gemini\" -a \"antigravity\"\n")
        #expect(failingCommands[3] == "add-generic-password -A -s \"gemini\" -a \"antigravity\" -X \"\(backupHex)\"\n")
        #expect(failingBridge.recoverableBackup(service: TurnaKeychainConstants.antigravityService, account: TurnaKeychainConstants.antigravityAccount) == nil)
    }

    @Test("writeSecret keeps 2.5KB printable payloads in security -i via -w (write and rollback) and falls back for control bytes")
    func writeSecretMediumPrintableUsesInteractivePlainAndControlBytesFallBack() async throws {
        let primaryString = "go-keyring-base64:" + String(repeating: "A", count: 2_482)
        let backupString = "go-keyring-base64:" + String(repeating: "B", count: 2_482)
        let primaryPayload = Data(primaryString.utf8)
        let backupPayload = Data(backupString.utf8)
        #expect(primaryPayload.count == 2_500)
        #expect(backupPayload.count == 2_500)
        #expect(hexEncodeForTest(primaryPayload).utf8.count > 3_900)

        let jsonWithEscapesString = "{\"accessToken\":\"SYNTHETIC_MED_001\",\"note\":\"quote \\\"and\\\" slash \\\\\",\"pad\":\""
            + String(repeating: "x", count: 2_430)
            + "\"}"
        let jsonWithEscapesPayload = Data(jsonWithEscapesString.utf8)
        #expect(jsonWithEscapesPayload.count >= 2_500)
        #expect(hexEncodeForTest(jsonWithEscapesPayload).utf8.count > 3_900)

        let controlString = "go-keyring-base64:" + String(repeating: "C", count: 1_240) + "\n" + String(repeating: "D", count: 1_241)
        let controlPayload = Data(controlString.utf8)
        #expect(controlPayload.count == 2_500)

        actor RecordedLargeWrites {
            var calls: [(Data, String, String, Bool)] = []
            func record(_ data: Data, _ service: String, _ account: String, _ allowAll: Bool) {
                calls.append((data, service, account, allowAll))
            }
            func snapshot() -> [(Data, String, String, Bool)] { calls }
        }

        // 1. allowAllApplications == false with 2.5KB printable JSON containing quotes/backslashes:
        //    stays in /usr/bin/security -i via -w with escaped quotes/backslashes and zero largeSecretWriter calls.
        let standardLargeWrites = RecordedLargeWrites()
        let standardRunner = MockSubprocessRunner { _ in
            SubprocessResult(exitCode: 0)
        }
        let standardBridge = SharedKeychainBridge(
            subprocessRunner: standardRunner,
            largeSecretWriter: { data, service, account, allowAll in
                await standardLargeWrites.record(data, service, account, allowAll)
            }
        )
        try await standardBridge.writeSecret(
            jsonWithEscapesPayload,
            service: TurnaKeychainConstants.claudeSharedService,
            account: "medium-user",
            allowAllApplications: false
        )

        #expect((await standardLargeWrites.snapshot()).isEmpty)
        let standardRequests = await standardRunner.requests()
        #expect(standardRequests.count == 1)
        let standardReq = try #require(standardRequests.first)
        assertStrictSecurityInteractiveRequest(
            standardReq,
            forbiddenSubstrings: ["SYNTHETIC_MED_001", "xxxx", "-w", "-X"]
        )
        let standardStdin = String(decoding: try #require(standardReq.stdinData), as: UTF8.self)
        #expect(standardStdin.hasPrefix("add-generic-password -U -s \"Claude Code-credentials\" -a \"medium-user\" -w \""))
        #expect(standardStdin.hasSuffix("\"\n"))
        #expect(!standardStdin.contains(" -X \""))
        #expect(standardStdin.utf8.count <= 3_900)
        #expect(standardStdin.contains("\\\\\\\"and\\\\\\\""))

        // 2. allowAllApplications == true with 2.5KB go-keyring-base64 payload:
        //    both primary write and rollback stay in /usr/bin/security -i using -w -A with zero largeSecretWriter calls.
        let sharedLargeWrites = RecordedLargeWrites()
        let sharedRunner = MockSubprocessRunner { request in
            let cmd = String(decoding: request.stdinData ?? Data(), as: UTF8.self)
            if cmd.hasPrefix("delete-generic-password") {
                return SubprocessResult(exitCode: 0)
            }
            if cmd.hasPrefix("add-generic-password -A "), cmd.contains(primaryString) {
                return SubprocessResult(exitCode: 50, stderr: Data("security: write failed\n".utf8))
            }
            if cmd.hasPrefix("add-generic-password -A "), cmd.contains(backupString) {
                return SubprocessResult(exitCode: 0)
            }
            return SubprocessResult(exitCode: 99)
        }
        let sharedBridge = SharedKeychainBridge(
            subprocessRunner: sharedRunner,
            largeSecretWriter: { data, service, account, allowAll in
                await sharedLargeWrites.record(data, service, account, allowAll)
            }
        )

        do {
            try await sharedBridge.writeSecret(
                primaryPayload,
                service: TurnaKeychainConstants.antigravityService,
                account: TurnaKeychainConstants.antigravityAccount,
                allowAllApplications: true,
                skipLiveBackupRead: true,
                rollbackBackupData: backupPayload
            )
            Issue.record("Expected subprocessFailed when primary -A -w write fails")
        } catch let error as KeychainStoreError {
            #expect(error == .subprocessFailed(operation: "add-generic-password", exitCode: 50, timedOut: false))
        }

        #expect((await sharedLargeWrites.snapshot()).isEmpty)
        let sharedRequests = await sharedRunner.requests()
        #expect(sharedRequests.count == 4)
        for req in sharedRequests {
            assertStrictSecurityInteractiveRequest(
                req,
                forbiddenSubstrings: ["go-keyring-base64:", "AAAA", "BBBB", "-w", "-X"]
            )
        }
        let sharedCommands = sharedRequests.map { String(decoding: $0.stdinData ?? Data(), as: UTF8.self) }
        #expect(sharedCommands[0] == "delete-generic-password -s \"gemini\" -a \"antigravity\"\n")
        #expect(sharedCommands[1] == "add-generic-password -A -s \"gemini\" -a \"antigravity\" -w \"\(primaryString)\"\n")
        #expect(sharedCommands[2] == "delete-generic-password -s \"gemini\" -a \"antigravity\"\n")
        #expect(sharedCommands[3] == "add-generic-password -A -s \"gemini\" -a \"antigravity\" -w \"\(backupString)\"\n")

        // 3. 2.5KB payload containing control/newline bytes still falls back to largeSecretWriter.
        let controlLargeWrites = RecordedLargeWrites()
        let controlRunner = MockSubprocessRunner { request in
            let cmd = String(decoding: request.stdinData ?? Data(), as: UTF8.self)
            if cmd.hasPrefix("delete-generic-password") {
                return SubprocessResult(exitCode: 0)
            }
            return SubprocessResult(exitCode: 99)
        }
        let controlBridge = SharedKeychainBridge(
            subprocessRunner: controlRunner,
            largeSecretWriter: { data, service, account, allowAll in
                await controlLargeWrites.record(data, service, account, allowAll)
            }
        )

        try await controlBridge.writeSecret(
            controlPayload,
            service: TurnaKeychainConstants.claudeSharedService,
            account: "control-user",
            allowAllApplications: false
        )
        try await controlBridge.writeSecret(
            controlPayload,
            service: TurnaKeychainConstants.antigravityService,
            account: TurnaKeychainConstants.antigravityAccount,
            allowAllApplications: true,
            skipLiveBackupRead: true,
            rollbackBackupData: nil
        )

        let controlRecorded = await controlLargeWrites.snapshot()
        #expect(controlRecorded.count == 2)
        #expect(controlRecorded[0].0 == controlPayload && controlRecorded[0].3 == false)
        #expect(controlRecorded[1].0 == controlPayload && controlRecorded[1].3 == true)

        let controlCommands = (await controlRunner.requests()).map { String(decoding: $0.stdinData ?? Data(), as: UTF8.self) }
        #expect(controlCommands == ["delete-generic-password -s \"gemini\" -a \"antigravity\"\n"])
    }
}

@Suite("SharedKeychainBridge interactive prompt timeouts")
struct SharedKeychainBridgeTimeoutTests {
    private let service = TurnaKeychainConstants.claudeSharedService
    private static let interactiveFloor: TimeInterval = 45.0

    private func makeRunner() -> MockSubprocessRunner {
        MockSubprocessRunner { request in
            let command = String(decoding: request.stdinData ?? Data(), as: UTF8.self)
            if command.hasPrefix("find-generic-password") {
                return SubprocessResult(exitCode: 0, stdout: Data("SYNTHETIC_TIMEOUT_SECRET\n".utf8))
            }
            if command == "dump-keychain\n" {
                return SubprocessResult(exitCode: 0, stdout: Data("keychain: \"/Library/Keychains/mock.keychain-db\"\n".utf8))
            }
            return SubprocessResult(exitCode: 99)
        }
    }

    @Test("readSecret and listAccountNames default to an 8s subprocess timeout and only widen to >= 45s when allowInteractivePrompt is true")
    func defaultTimeoutIsEightSecondsAndInteractivePromptsWiden() async throws {
        let runner = makeRunner()
        let bridge = SharedKeychainBridge(subprocessRunner: runner)

        let expectedSecret = Data("SYNTHETIC_TIMEOUT_SECRET".utf8)
        // Default argument.
        #expect(try await bridge.readSecret(service: service, account: "slot-default") == expectedSecret)
        // Explicit non-interactive.
        #expect(try await bridge.readSecret(service: service, account: "slot-explicit", allowInteractivePrompt: false) == expectedSecret)
        // Interactive (may block on a macOS Keychain prompt).
        #expect(try await bridge.readSecret(service: service, account: "slot-interactive", allowInteractivePrompt: true) == expectedSecret)
        // Account listing never decrypts secrets, so it keeps the short default unless a prompt is explicitly allowed.
        #expect(try await bridge.listAccountNames(forService: TurnaKeychainConstants.claudeSwapService).isEmpty)
        #expect(try await bridge.listAccountNames(forService: TurnaKeychainConstants.claudeSwapService, allowInteractivePrompt: true).isEmpty)

        let requests = await runner.requests()
        #expect(requests.count == 5)
        for request in requests {
            assertStrictSecurityInteractiveRequest(request, forbiddenSubstrings: ["-d"])
        }
        #expect(requests[0].timeoutSeconds == 8.0)
        #expect(requests[1].timeoutSeconds == 8.0)
        #expect(requests[2].timeoutSeconds >= Self.interactiveFloor)
        #expect(requests[3].timeoutSeconds == 8.0)
        #expect(requests[4].timeoutSeconds >= Self.interactiveFloor)

        let commands = requests.map { String(decoding: $0.stdinData ?? Data(), as: UTF8.self) }
        #expect(commands[0] == "find-generic-password -w -s \"Claude Code-credentials\" -a \"slot-default\"\n")
        #expect(commands[1] == "find-generic-password -w -s \"Claude Code-credentials\" -a \"slot-explicit\"\n")
        #expect(commands[2] == "find-generic-password -w -s \"Claude Code-credentials\" -a \"slot-interactive\"\n")
        #expect(commands[3] == "dump-keychain\n")
        #expect(commands[4] == "dump-keychain\n")
        // Keychain dumps are bounded (8 MiB) exactly like the non-interactive path; only the timeout widens.
        #expect(requests[3].maxOutputBytes == 8 * 1_048_576)
        #expect(requests[4].maxOutputBytes == 8 * 1_048_576)
    }

    @Test("Custom timeoutSeconds is preserved for non-interactive calls and only raised to the 45s floor when it is shorter")
    func customTimeoutIsPreservedAndRaisedToInteractiveFloor() async throws {
        let configurations: [TimeInterval] = [30, 45, 90]
        for configured in configurations {
            let runner = makeRunner()
            let bridge = SharedKeychainBridge(subprocessRunner: runner, timeoutSeconds: configured)
            _ = try await bridge.readSecret(service: service, account: "slot-custom")
            _ = try await bridge.readSecret(service: service, account: "slot-custom", allowInteractivePrompt: true)
            _ = try await bridge.listAccountNames(forService: service)
            _ = try await bridge.listAccountNames(forService: service, allowInteractivePrompt: true)

            let requests = await runner.requests()
            #expect(requests.map(\.timeoutSeconds) == [
                configured,
                max(configured, Self.interactiveFloor),
                configured,
                max(configured, Self.interactiveFloor),
            ])
        }
    }

    @Test("A subprocess that exhausts the interactive window surfaces subprocessFailed(timedOut: true) for both readSecret and listAccountNames")
    func timedOutInteractiveCallsReportTimedOut() async throws {
        let runner = MockSubprocessRunner { _ in
            SubprocessResult(exitCode: -1, timedOut: true)
        }
        let bridge = SharedKeychainBridge(subprocessRunner: runner)

        do {
            _ = try await bridge.readSecret(service: service, account: "slot-timeout", allowInteractivePrompt: true)
            Issue.record("Expected subprocessFailed(timedOut: true) from readSecret")
        } catch let error as KeychainStoreError {
            #expect(error == .subprocessFailed(operation: "find-generic-password", exitCode: -1, timedOut: true))
        }
        do {
            _ = try await bridge.listAccountNames(forService: service, allowInteractivePrompt: true)
            Issue.record("Expected subprocessFailed(timedOut: true) from listAccountNames")
        } catch let error as KeychainStoreError {
            #expect(error == .subprocessFailed(operation: "dump-keychain", exitCode: -1, timedOut: true))
        }

        let requests = await runner.requests()
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { $0.timeoutSeconds >= Self.interactiveFloor })
    }
}
