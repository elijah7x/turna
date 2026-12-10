import Darwin
import Foundation
import Testing
import TurnaCore

// MARK: - Synthetic Test Fixtures & Mocks

private final class VirtualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        self.current = initial
    }

    func now() -> Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

private final class MockHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: @Sendable (HTTPRequest) async throws -> HTTPResponse
    private(set) var recordedRequests: [HTTPRequest] = []

    init(handler: @escaping @Sendable (HTTPRequest) async throws -> HTTPResponse) {
        self.handler = handler
    }

    func setHandler(_ newHandler: @escaping @Sendable (HTTPRequest) async throws -> HTTPResponse) {
        lock.withLock { handler = newHandler }
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let currentHandler: @Sendable (HTTPRequest) async throws -> HTTPResponse = lock.withLock {
            recordedRequests.append(request)
            return handler
        }
        return try await currentHandler(request)
    }

    var requestCount: Int {
        lock.withLock { recordedRequests.count }
    }

    func requests() -> [HTTPRequest] {
        lock.withLock { recordedRequests }
    }
}

private final class MockDesktopController: CodexDesktopControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var running: Bool
    private var exitsOnTerminate: Bool
    private let onTerminate: (@Sendable () -> Void)?
    private(set) var terminateCalls = 0
    private(set) var relaunchCalls = 0

    init(
        running: Bool,
        exitsOnTerminate: Bool = true,
        onTerminate: (@Sendable () -> Void)? = nil
    ) {
        self.running = running
        self.exitsOnTerminate = exitsOnTerminate
        self.onTerminate = onTerminate
    }

    func isCodexAppRunning() async -> Bool {
        lock.withLock { running }
    }

    func requestGracefulTerminate() async -> Bool {
        onTerminate?()
        return lock.withLock {
            terminateCalls += 1
            if exitsOnTerminate {
                running = false
                return true
            }
            return false
        }
    }

    func relaunchCodexApp() async throws {
        lock.withLock {
            relaunchCalls += 1
            running = true
        }
    }

    func counts() -> (terminate: Int, relaunch: Int) {
        lock.withLock { (terminateCalls, relaunchCalls) }
    }
}

private final class MockCodexSession: CodexAppServerSession, @unchecked Sendable {
    typealias RequestHandler = @Sendable (String, JSONValue?, URL) async throws -> JSONValue

    private let codexHomeURL: URL
    private let handler: RequestHandler
    private let lock = NSLock()
    private var recordedMethods: [String] = []
    private var notificationQueue: [CodexJSONRPCNotification]
    private(set) var closed = false

    init(
        codexHomeURL: URL,
        notifications: [CodexJSONRPCNotification] = [],
        handler: @escaping RequestHandler
    ) {
        self.codexHomeURL = codexHomeURL
        self.notificationQueue = notifications
        self.handler = handler
    }

    func sendRequest(method: String, params: JSONValue?, timeoutSeconds: TimeInterval) async throws -> JSONValue {
        lock.withLock { recordedMethods.append(method) }
        return try await handler(method, params, codexHomeURL)
    }

    func sendNotification(method: String, params: JSONValue?) async throws {
        lock.withLock { recordedMethods.append("notify:\(method)") }
    }

    func waitForNotification(method: String, timeoutSeconds: TimeInterval) async throws -> CodexJSONRPCNotification {
        let next: CodexJSONRPCNotification? = lock.withLock {
            if let idx = notificationQueue.firstIndex(where: { $0.method == method }) {
                return notificationQueue.remove(at: idx)
            }
            return nil
        }
        guard let next else {
            throw ProviderAdapterError.transientNetwork(message: "No mock notification for \(method)")
        }
        return next
    }

    func close() async {
        lock.withLock { closed = true }
    }

    func methods() -> [String] {
        lock.withLock { recordedMethods }
    }
}

private final class MockCodexTransport: CodexAppServerTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let handler: MockCodexSession.RequestHandler
    private let notifications: [CodexJSONRPCNotification]
    private let createSQLiteArtifacts: Bool
    private let onOpenProbeDir: (@Sendable (URL) -> Void)?
    private(set) var openedProbeDirs: [URL] = []
    private(set) var recordedEnvironments: [[String: String]] = []
    private(set) var recordedMethods: [String] = []

    init(
        createSQLiteArtifacts: Bool = true,
        notifications: [CodexJSONRPCNotification] = [],
        onOpenProbeDir: (@Sendable (URL) -> Void)? = nil,
        handler: @escaping MockCodexSession.RequestHandler
    ) {
        self.createSQLiteArtifacts = createSQLiteArtifacts
        self.notifications = notifications
        self.onOpenProbeDir = onOpenProbeDir
        self.handler = handler
    }

    func openSession(
        executablePath: String,
        codexHomeURL: URL,
        environment: [String: String]
    ) async throws -> any CodexAppServerSession {
        lock.withLock {
            openedProbeDirs.append(codexHomeURL)
            recordedEnvironments.append(environment)
        }
        onOpenProbeDir?(codexHomeURL)
        if createSQLiteArtifacts {
            for name in ["logs_2.sqlite", "logs_2.sqlite-wal", "logs_2.sqlite-shm"] {
                try Data("synthetic-sqlite-log-junk".utf8).write(
                    to: codexHomeURL.appendingPathComponent(name, isDirectory: false)
                )
            }
        }
        let sessionHandler = handler
        return MockCodexSession(codexHomeURL: codexHomeURL, notifications: notifications) { [weak self] method, params, home in
            if let self {
                self.lock.withLock { self.recordedMethods.append(method) }
            }
            return try await sessionHandler(method, params, home)
        }
    }

    func probeDirs() -> [URL] { lock.withLock { openedProbeDirs } }
    func environments() -> [[String: String]] { lock.withLock { recordedEnvironments } }
    func methods() -> [String] { lock.withLock { recordedMethods } }
}

private func makeSandboxRoot(_ name: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("turna-codex-tests-\(name)-\(UUID().uuidString.lowercased())", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func createExecutableStub(at url: URL, contents: String = "#!/bin/sh\nexit 0\n") throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(contents.utf8).write(to: url)
    _ = Darwin.chmod(url.path, mode_t(0o755))
}

private func makeSyntheticJWT(
    email: String,
    sub: String,
    accountID: String,
    planType: String = "plus",
    exp: Date
) -> String {
    func b64url(_ dict: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    let header = b64url(["alg": "none", "typ": "JWT"])
    let payload = b64url([
        "email": email,
        "sub": sub,
        "exp": Int(exp.timeIntervalSince1970),
        "https://api.openai.com/auth": [
            "chatgpt_account_id": accountID,
            "chatgpt_user_id": sub,
            "chatgpt_plan_type": planType,
        ],
    ])
    return "\(header).\(payload).sig"
}

private func makeAuthJSONData(
    accountID: String,
    email: String,
    accessToken: String,
    refreshToken: String,
    exp: Date,
    lastRefresh: Date,
    planType: String = "plus",
    userID: String? = nil,
    extraTopLevel: [String: Any] = [:]
) throws -> Data {
    let resolvedSub = userID ?? "sub-\(accountID)"
    let idToken = makeSyntheticJWT(email: email, sub: resolvedSub, accountID: accountID, planType: planType, exp: exp)
    let iso = lastRefresh.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    var obj: [String: Any] = [
        "auth_mode": "chatgpt",
        "OPENAI_API_KEY": NSNull(),
        "tokens": [
            "id_token": idToken,
            "access_token": accessToken,
            "refresh_token": refreshToken,
            "account_id": accountID,
        ],
        "last_refresh": iso,
    ]
    for (k, v) in extraTopLevel {
        obj[k] = v
    }
    return try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
}

private func makeCodexAccount(
    id: String,
    accountID: String,
    email: String,
    userID: String? = nil,
    health: AccountHealth = .ready,
    expiresAt: Date
) -> AccountProfile {
    AccountProfile(
        id: AccountID(id),
        provider: .codex,
        label: email,
        email: email,
        providerAccountID: accountID,
        subscriptionTier: .plus,
        rawTier: "plus",
        health: health,
        tokenExpiresAt: expiresAt,
        providerUserID: userID
    )
}

private func standardRateLimitsResponse(usedPercent: Double = 35.0, creditExpiresAt: Date? = nil) -> JSONValue {
    var rateLimits: [String: JSONValue] = [
        "planType": .string("plus"),
        "primary": .object([
            "usedPercent": .number(usedPercent),
            "windowDurationMins": .number(300),
            "resetsAt": .number(1_800_010_000),
        ]),
        "secondary": .object([
            "usedPercent": .number(12.5),
            "windowDurationMins": .number(10_080),
            "resetsAt": .number(1_800_500_000),
        ]),
    ]
    if let creditExpiresAt {
        rateLimits["credits"] = .object([
            "availableCount": .number(1),
            "expiresAt": .number(creditExpiresAt.timeIntervalSince1970),
        ])
    }
    return .object([
        "rateLimits": .object(rateLimits),
        "rateLimitsByLimitId": .object([
            "codex_spark": .object([
                "displayName": .string("Codex Spark"),
                "usedPercent": .number(60.0),
                "resetsAt": .number(1_800_020_000),
            ]),
        ]),
    ])
}

// MARK: - Test Suite

@Suite("CodexAdapter & CodexSwitcherImporter")
struct CodexAdapterTests {
    @Test("Deterministic binary resolution supports custom path, NVM semver-desc, PATH fallback, and mtime cache")
    func binaryResolutionOrderAndNVMSemver() async throws {
        let root = try makeSandboxRoot("bin")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna"))
        let home = root.appendingPathComponent("home")

        // Create NVM node versions out of order, plus a non-executable higher version that must be skipped.
        let nvmRoot = home.appendingPathComponent(".nvm/versions/node")
        try createExecutableStub(at: nvmRoot.appendingPathComponent("v20.11.0/bin/codex"))
        try createExecutableStub(at: nvmRoot.appendingPathComponent("v22.9.1/bin/codex"))
        let highestValid = nvmRoot.appendingPathComponent("v22.12.0/bin/codex")
        try createExecutableStub(at: highestValid)
        let nonExec = nvmRoot.appendingPathComponent("v23.1.0/bin/codex")
        try FileManager.default.createDirectory(at: nonExec.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not-exec".utf8).write(to: nonExec)
        _ = Darwin.chmod(nonExec.path, mode_t(0o644))

        let nvmAdapter = CodexAdapter(
            keychain: InMemoryKeychainStore(),
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            includeSystemBinaryPaths: false,
            pathEnvironmentProvider: { "" }
        )
        #expect(try await nvmAdapter.resolveCodexBinary() == highestValid.path)

        // Custom path takes priority over everything.
        let customBin = root.appendingPathComponent("custom/codex")
        try createExecutableStub(at: customBin)
        let customAdapter = CodexAdapter(
            keychain: InMemoryKeychainStore(),
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            customBinaryPath: customBin.path,
            includeSystemBinaryPaths: false,
            pathEnvironmentProvider: { "" }
        )
        #expect(try await customAdapter.resolveCodexBinary() == customBin.path)

        // PATH split fallback when whitelist & NVM have no match, plus mtime cache refresh when removed.
        let emptyHome = root.appendingPathComponent("empty-home")
        let pathBinDir = root.appendingPathComponent("path-bin")
        let pathCodex = pathBinDir.appendingPathComponent("codex")
        try createExecutableStub(at: pathCodex)
        let pathAdapter = CodexAdapter(
            keychain: InMemoryKeychainStore(),
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: emptyHome,
            includeSystemBinaryPaths: false,
            pathEnvironmentProvider: { "/nonexistent:\(pathBinDir.path)" }
        )
        #expect(try await pathAdapter.resolveCodexBinary() == pathCodex.path)
        try FileManager.default.removeItem(at: pathCodex)
        do {
            _ = try await pathAdapter.resolveCodexBinary()
            Issue.record("Expected binaryNotFound after cached binary was removed")
        } catch let err as ProviderAdapterError {
            guard case .binaryNotFound(name: "codex", _) = err else {
                Issue.record("Unexpected error: \(err)")
                return
            }
        }
    }

    @Test("NDJSON RPC quota fetch syncs refreshed auth.json and cleans logs_2.sqlite on success and failure")
    func rpcFetchAndLogsCleanupSuccessAndFailure() async throws {
        let root = try makeSandboxRoot("rpc")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna"))
        let stubBin = root.appendingPathComponent("bin/codex")
        try createExecutableStub(at: stubBin)

        let clock = VirtualClock()
        let now = clock.now()
        let exp = now.addingTimeInterval(3600)
        let keychain = InMemoryKeychainStore()
        let account = makeCodexAccount(id: "codex-a", accountID: "acct-alpha", email: "alpha@example.test", expiresAt: exp)
        let originalCreds = CodexAuthCredentials(
            idToken: makeSyntheticJWT(email: "alpha@example.test", sub: "sub-a", accountID: "acct-alpha", exp: exp),
            accessToken: makeSyntheticJWT(email: "alpha@example.test", sub: "sub-a", accountID: "acct-alpha", exp: exp),
            refreshToken: "rt-old-alpha",
            accountID: "acct-alpha",
            lastRefresh: now.addingTimeInterval(-600)
        )
        try await keychain.writeCredentials(.codex(originalCreds), slotID: account.credentialSlotID)

        let transport = MockCodexTransport { method, _, probeDir in
            switch method {
            case "initialize":
                return .object(["serverInfo": .object(["name": .string("codex-mock")])])
            case "account/read":
                // Simulate codex app-server refreshing auth.json inside the isolated probe dir.
                let refreshedData = try makeAuthJSONData(
                    accountID: "acct-alpha",
                    email: "alpha@example.test",
                    accessToken: "at-fresh-alpha",
                    refreshToken: "rt-fresh-alpha",
                    exp: exp.addingTimeInterval(3600),
                    lastRefresh: now
                )
                try refreshedData.write(to: probeDir.appendingPathComponent("auth.json"))
                return .object(["account": .object(["email": .string("alpha@example.test"), "planType": .string("plus")]), "requiresOpenaiAuth": .bool(false)])
            case "account/rateLimits/read":
                return standardRateLimitsResponse(usedPercent: 42.0, creditExpiresAt: now.addingTimeInterval(300))
            default:
                throw CodexJSONRPCError(code: -32601, message: "Unknown method \(method)")
            }
        }
        let http = MockHTTPTransport { _ in
            HTTPResponse(statusCode: 200, body: Data(#"{"plan_type":"pro"}"#.utf8))
        }

        let adapter = CodexAdapter(
            transport: transport,
            httpTransport: http,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: root.appendingPathComponent("home"),
            customBinaryPath: stubBin.path,
            clock: { clock.now() }
        )

        let snapshot = try await adapter.fetchQuota(for: account)
        #expect(snapshot.source == .codexAppServer)
        #expect(abs(snapshot.primaryWindow.usedPercent - 42.0) < 0.01)
        #expect(snapshot.primaryWindow.windowSeconds == 18_000)
        #expect(abs((snapshot.secondaryWindow?.usedPercent ?? 0) - 12.5) < 0.01)
        #expect(snapshot.modelBuckets.count == 1)
        #expect(snapshot.modelBuckets[0].bucketID == "codex_spark")
        #expect(snapshot.tier == .pro)
        #expect(snapshot.resetCredits?.availableCount == 1)
        #expect(snapshot.resetCredits?.autoConsumeEligible == true)

        // Probe directory + logs_2.sqlite/-wal/-shm must be completely gone after success.
        let successProbeDir = try #require(transport.probeDirs().first)
        #expect(!FileManager.default.fileExists(atPath: successProbeDir.path))
        // Newer refreshed auth.json must have synced back to keychain.
        if case let .codex(synced)? = try await keychain.readCredentials(slotID: account.credentialSlotID) {
            #expect(synced.refreshToken == "rt-fresh-alpha")
        } else {
            Issue.record("Expected synced Codex credentials in keychain")
        }

        // Failure path: revoked token -> quarantinable error AND probe dir + sqlite still cleaned.
        let failingTransport = MockCodexTransport { method, _, _ in
            if method == "initialize" { return .object([:]) }
            throw CodexJSONRPCError(code: 401, message: "token_revoked by provider")
        }
        let failingAdapter = CodexAdapter(
            transport: failingTransport,
            httpTransport: http,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: root.appendingPathComponent("home"),
            customBinaryPath: stubBin.path,
            clock: { clock.now() }
        )
        do {
            _ = try await failingAdapter.fetchQuota(for: account)
            Issue.record("Expected quarantinable error on revoked token")
        } catch let err as ProviderAdapterError {
            guard case .quarantinable(reason: .revoked, _) = err else {
                Issue.record("Expected .quarantinable(.revoked), got \(err)")
                return
            }
        }
        let failedProbeDir = try #require(failingTransport.probeDirs().first)
        #expect(!FileManager.default.fileExists(atPath: failedProbeDir.path))

        // Orphan probe directory sweeping (> 3600s removed, fresh preserved).
        let staleDir = paths.codexProbesDirURL.appendingPathComponent("orphan-stale", isDirectory: true)
        let freshDir = paths.codexProbesDirURL.appendingPathComponent("orphan-fresh", isDirectory: true)
        try FileManager.default.createDirectory(at: staleDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: freshDir, withIntermediateDirectories: true)
        try Data("junk".utf8).write(to: staleDir.appendingPathComponent("logs_2.sqlite"))
        let oldTimes = [
            timespec(tv_sec: Int(now.timeIntervalSince1970) - 7200, tv_nsec: 0),
            timespec(tv_sec: Int(now.timeIntervalSince1970) - 7200, tv_nsec: 0),
        ]
        _ = Darwin.utimensat(AT_FDCWD, staleDir.path, oldTimes, 0)
        let freshTimes = [
            timespec(tv_sec: Int(now.timeIntervalSince1970) - 60, tv_nsec: 0),
            timespec(tv_sec: Int(now.timeIntervalSince1970) - 60, tv_nsec: 0),
        ]
        _ = Darwin.utimensat(AT_FDCWD, freshDir.path, freshTimes, 0)

        let swept = await adapter.sweepOrphanProbeDirectories(olderThanSeconds: 3600, now: now)
        #expect(swept == 1)
        #expect(!FileManager.default.fileExists(atPath: staleDir.path))
        #expect(FileManager.default.fileExists(atPath: freshDir.path))
    }

    @Test("6-hour subscription cache and non-fatal HTTP 403 partialError")
    func subscriptionCacheAnd403PartialError() async throws {
        let root = try makeSandboxRoot("sub")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna"))
        let stubBin = root.appendingPathComponent("bin/codex")
        try createExecutableStub(at: stubBin)

        let clock = VirtualClock()
        let keychain = InMemoryKeychainStore()
        let account = makeCodexAccount(id: "codex-sub", accountID: "acct-sub", email: "sub@example.test", expiresAt: clock.now().addingTimeInterval(7200))
        try await keychain.writeCredentials(
            .codex(CodexAuthCredentials(accessToken: "at-sub", refreshToken: "rt-sub", accountID: "acct-sub")),
            slotID: account.credentialSlotID
        )

        let transport = MockCodexTransport { method, _, _ in
            switch method {
            case "initialize": return .object([:])
            case "account/read": return .object(["requiresOpenaiAuth": .bool(false)])
            case "account/rateLimits/read": return standardRateLimitsResponse(usedPercent: 25.0)
            default: return .null
            }
        }
        let http = MockHTTPTransport { req in
            #expect(req.url.absoluteString == "https://chatgpt.com/backend-api/subscriptions?account_id=acct-sub")
            #expect(req.headers["ChatGPT-Account-ID"] == "acct-sub")
            return HTTPResponse(statusCode: 200, body: Data(#"{"plan_type":"team"}"#.utf8))
        }

        let adapter = CodexAdapter(
            transport: transport,
            httpTransport: http,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: root.appendingPathComponent("home"),
            customBinaryPath: stubBin.path,
            clock: { clock.now() }
        )

        let s1 = try await adapter.fetchQuota(for: account)
        #expect(s1.tier == .team)
        #expect(s1.partialError == nil)
        #expect(http.requestCount == 1)

        // Within 6h TTL -> cache hit, no extra HTTP request.
        clock.advance(by: 3600)
        let s2 = try await adapter.fetchQuota(for: account)
        #expect(s2.tier == .team)
        #expect(http.requestCount == 1)

        // After 6h TTL with HTTP 403 -> non-fatal partialError, quota still succeeds.
        clock.advance(by: 21_600)
        http.setHandler { _ in HTTPResponse(statusCode: 403, body: Data("cf-challenge".utf8)) }
        let s3 = try await adapter.fetchQuota(for: account)
        #expect(http.requestCount == 2)
        #expect(abs(s3.primaryWindow.usedPercent - 25.0) < 0.01)
        #expect(s3.partialError?.contains("403") == true)
    }

    @Test("Reset credit consumption enforces all 4 gates and idempotency")
    func resetCreditFourGatesAndIdempotency() async throws {
        let root = try makeSandboxRoot("credit")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna"))
        let stubBin = root.appendingPathComponent("bin/codex")
        try createExecutableStub(at: stubBin)

        let clock = VirtualClock()
        let now = clock.now()
        let keychain = InMemoryKeychainStore()
        let account = makeCodexAccount(id: "codex-rc", accountID: "acct-rc", email: "rc@example.test", expiresAt: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(
            .codex(CodexAuthCredentials(accessToken: "at-rc", refreshToken: "rt-rc", accountID: "acct-rc")),
            slotID: account.credentialSlotID
        )

        let transport = MockCodexTransport { method, _, _ in
            switch method {
            case "initialize": return .object([:])
            case "account/rateLimitResetCredit/consume": return .object(["ok": .bool(true)])
            case "account/rateLimits/read": return standardRateLimitsResponse(usedPercent: 0.0)
            default: return .null
            }
        }
        let adapter = CodexAdapter(
            transport: transport,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: root.appendingPathComponent("home"),
            customBinaryPath: stubBin.path,
            clock: { clock.now() }
        )

        let expiresSoon = now.addingTimeInterval(300)
        let eligibleSnapshot = QuotaSnapshot(
            accountID: account.id,
            provider: .codex,
            fetchedAt: now,
            primaryWindow: QuotaWindow(utilization: 0.45),
            resetCredits: ResetCreditsInfo(availableCount: 1, expiresAt: expiresSoon, autoConsumeEligible: true),
            source: .codexAppServer
        )

        // Gate 1: setting disabled.
        let r1 = try await adapter.consumeResetCreditIfEligible(for: account, snapshot: eligibleSnapshot, autoConsumeEnabled: false, now: now)
        #expect(!r1.consumed && r1.skipReason == "setting_disabled")

        // Gate 2: outside <=600s expiry window.
        let farSnapshot = QuotaSnapshot(
            accountID: account.id,
            provider: .codex,
            fetchedAt: now,
            primaryWindow: QuotaWindow(utilization: 0.45),
            resetCredits: ResetCreditsInfo(availableCount: 1, expiresAt: now.addingTimeInterval(900)),
            source: .codexAppServer
        )
        let r2 = try await adapter.consumeResetCreditIfEligible(for: account, snapshot: farSnapshot, autoConsumeEnabled: true, now: now)
        #expect(!r2.consumed && r2.skipReason == "outside_expiry_window")

        // Gate 3: quarantined account.
        var quarantined = account
        quarantined.health = .quarantined
        let r3 = try await adapter.consumeResetCreditIfEligible(for: quarantined, snapshot: eligibleSnapshot, autoConsumeEnabled: true, now: now)
        #expect(!r3.consumed && r3.skipReason == "unhealthy_account")

        // Gate 4: primary usage < 20%.
        let lowUsageSnapshot = QuotaSnapshot(
            accountID: account.id,
            provider: .codex,
            fetchedAt: now,
            primaryWindow: QuotaWindow(utilization: 0.10),
            resetCredits: ResetCreditsInfo(availableCount: 1, expiresAt: expiresSoon),
            source: .codexAppServer
        )
        let r4 = try await adapter.consumeResetCreditIfEligible(for: account, snapshot: lowUsageSnapshot, autoConsumeEnabled: true, now: now)
        #expect(!r4.consumed && r4.skipReason == "insufficient_usage")

        // All 4 gates pass -> consumes once and re-reads rateLimits.
        let consumed = try await adapter.consumeResetCreditIfEligible(for: account, snapshot: eligibleSnapshot, autoConsumeEnabled: true, now: now)
        #expect(consumed.consumed)
        #expect(consumed.idempotencyKey == CodexAdapter.resetCreditIdempotencyKey(accountID: account.id, expiresAt: expiresSoon))
        #expect(consumed.updatedSnapshot?.primaryWindow.usedPercent == 0.0)
        #expect(transport.methods().filter { $0 == "account/rateLimitResetCredit/consume" }.count == 1)

        // Second call with same (accountID, expiresAt) is idempotent.
        let dup = try await adapter.consumeResetCreditIfEligible(for: account, snapshot: eligibleSnapshot, autoConsumeEnabled: true, now: now)
        #expect(!dup.consumed && dup.skipReason == "already_consumed")
        #expect(transport.methods().filter { $0 == "account/rateLimitResetCredit/consume" }.count == 1)
    }

    @Test("Save-Before-Switch prevents cross-contamination, captures unknown liveDetected, freshens, and rolls back")
    func saveBeforeSwitchCaptureAndRollback() async throws {
        let root = try makeSandboxRoot("switch")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna"))
        let home = root.appendingPathComponent("home")
        let liveAuthURL = home.appendingPathComponent(".codex/auth.json")
        let backupURL = home.appendingPathComponent(".codex/.auth.json.turna.bak")
        let stubBin = root.appendingPathComponent("bin/codex")
        try createExecutableStub(at: stubBin)

        let clock = VirtualClock()
        let now = clock.now()
        let keychain = InMemoryKeychainStore()

        let acctA = makeCodexAccount(id: "a", accountID: "acct-A", email: "a@example.test", expiresAt: now.addingTimeInterval(3600))
        // Account B expires in 300s (<= 600s) to exercise pre-switch freshen.
        let acctB = makeCodexAccount(id: "b", accountID: "acct-B", email: "b@example.test", expiresAt: now.addingTimeInterval(300))

        try await keychain.writeCredentials(
            .codex(CodexAuthCredentials(accessToken: "at-A-old", refreshToken: "rt-A-old", accountID: "acct-A", lastRefresh: now.addingTimeInterval(-1000))),
            slotID: acctA.credentialSlotID
        )
        try await keychain.writeCredentials(
            .codex(CodexAuthCredentials(
                idToken: makeSyntheticJWT(email: "b@example.test", sub: "sub-B", accountID: "acct-B", exp: now.addingTimeInterval(300)),
                accessToken: makeSyntheticJWT(email: "b@example.test", sub: "sub-B", accountID: "acct-B", exp: now.addingTimeInterval(300)),
                refreshToken: "rt-B-old",
                accountID: "acct-B",
                lastRefresh: now.addingTimeInterval(-1000)
            )),
            slotID: acctB.credentialSlotID
        )

        // Write fresher token for known account A in live ~/.codex/auth.json.
        try FileManager.default.createDirectory(at: liveAuthURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let liveAData = try makeAuthJSONData(
            accountID: "acct-A",
            email: "a@example.test",
            accessToken: "at-A-fresher",
            refreshToken: "rt-A-fresher",
            exp: now.addingTimeInterval(7200),
            lastRefresh: now.addingTimeInterval(-10)
        )
        try liveAData.write(to: liveAuthURL)

        let transport = MockCodexTransport { method, params, probeDir in
            if method == "initialize" { return .object([:]) }
            if method == "account/read", params?["refreshToken"]?.boolValue == true {
                let freshB = try makeAuthJSONData(
                    accountID: "acct-B",
                    email: "b@example.test",
                    accessToken: makeSyntheticJWT(email: "b@example.test", sub: "sub-B", accountID: "acct-B", exp: now.addingTimeInterval(7200)),
                    refreshToken: "rt-B-freshed",
                    exp: now.addingTimeInterval(7200),
                    lastRefresh: now
                )
                try freshB.write(to: probeDir.appendingPathComponent("auth.json"))
                return .object(["requiresOpenaiAuth": .bool(false)])
            }
            return .object([:])
        }

        let adapter = CodexAdapter(
            transport: transport,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            customBinaryPath: stubBin.path,
            clock: { clock.now() }
        )

        let switchResult = try await adapter.performAtomicSwitch(to: acctB, knownAccounts: [acctA, acctB], now: now)
        #expect(!FileManager.default.fileExists(atPath: backupURL.path))
        // Verify A's fresher token was saved into A's slot (anti-cross-contamination) and B was freshened.
        if case let .codex(savedA)? = try await keychain.readCredentials(slotID: acctA.credentialSlotID) {
            #expect(savedA.refreshToken == "rt-A-fresher")
        } else {
            Issue.record("Expected A's fresher token saved back to slot A")
        }
        if case let .codex(savedB)? = try await keychain.readCredentials(slotID: acctB.credentialSlotID) {
            #expect(savedB.refreshToken == "rt-B-freshed")
        } else {
            Issue.record("Expected B's freshened token in slot B")
        }
        // Verify 0600 permissions and target account_id on disk.
        let perms = try AtomicFileStore().filePermissions(at: liveAuthURL)
        #expect(perms == 0o600)
        let writtenJSON = try String(contentsOf: liveAuthURL, encoding: .utf8)
        #expect(writtenJSON.contains("acct-B"))

        // Unknown live account U capture as liveDetected.
        let unknownLive = try makeAuthJSONData(
            accountID: "acct-unknown",
            email: "unknown@example.test",
            accessToken: "at-U",
            refreshToken: "rt-U",
            exp: now.addingTimeInterval(3600),
            lastRefresh: now
        )
        try unknownLive.write(to: liveAuthURL)
        let switchResult2 = try await adapter.performAtomicSwitch(to: acctA, knownAccounts: [acctA, acctB], now: now)
        #expect(switchResult2.newlyDetectedAccounts.count == 1)
        let detected = try #require(switchResult2.newlyDetectedAccounts.first)
        #expect(detected.importSource == .liveDetected)
        #expect(detected.providerAccountID == "acct-unknown")
        #expect(detected.email == "unknown@example.test")
        #expect(try await keychain.readCredentials(slotID: detected.credentialSlotID) != nil)

        // Rollback when atomic write fails: original ~/.codex/auth.json must be restored intact.
        let beforeRollbackData = try Data(contentsOf: liveAuthURL)
        let failingStore = AtomicFileStore { _ in
            throw AtomicFileStoreError.invalidPath("simulated-rename-failure")
        }
        let rollbackAdapter = CodexAdapter(
            transport: transport,
            keychain: keychain,
            atomicFileStore: failingStore,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            customBinaryPath: stubBin.path,
            clock: { clock.now() }
        )
        do {
            _ = try await rollbackAdapter.performAtomicSwitch(to: acctB, knownAccounts: [acctA, acctB], now: now)
            Issue.record("Expected switchTransactionFailed error")
        } catch let err as ProviderAdapterError {
            guard case let .switchTransactionFailed(_, rolledBack, _) = err else {
                Issue.record("Unexpected error: \(err)")
                return
            }
            #expect(rolledBack)
        }
        #expect(try Data(contentsOf: liveAuthURL) == beforeRollbackData)
        #expect(!FileManager.default.fileExists(atPath: backupURL.path))
        #expect(switchResult.liveFileFingerprints[liveAuthURL.path] != nil)
    }

    @Test("Codex.app restart strategy supports notifyOnly, closes before write in gracefulRestart, and aborts cleanly without touching disk when stuck")
    func desktopRestartStrategies() async throws {
        let root = try makeSandboxRoot("desktop")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let acct = makeCodexAccount(id: "d1", accountID: "acct-d1", email: "d1@example.test", expiresAt: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(
            .codex(CodexAuthCredentials(accessToken: "at-d1", refreshToken: "rt-d1", accountID: "acct-d1")),
            slotID: acct.credentialSlotID
        )
        let prevData = try makeAuthJSONData(
            accountID: "acct-prev",
            email: "prev@example.test",
            accessToken: "at-prev",
            refreshToken: "rt-prev",
            exp: now.addingTimeInterval(3600),
            lastRefresh: now
        )

        // 1. notifyOnly while running -> advisory true, zero terminate/relaunch calls.
        let home1 = root.appendingPathComponent("home-notify")
        let notifyCtrl = MockDesktopController(running: true)
        let notifyAdapter = CodexAdapter(
            keychain: keychain,
            desktopController: notifyCtrl,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home1,
            restartStrategy: .notifyOnly
        )
        let r1 = try await notifyAdapter.performAtomicSwitch(to: acct, knownAccounts: [acct], now: now)
        #expect(r1.requiresDesktopRestartAdvisory == true)
        let notifyCounts = notifyCtrl.counts()
        #expect(notifyCounts.terminate == 0 && notifyCounts.relaunch == 0)

        // 2. gracefulRestart when app exits politely -> terminates BEFORE writing auth.json, then writes + relaunches.
        let home2 = root.appendingPathComponent("home-polite")
        let liveURL2 = home2.appendingPathComponent(".codex/auth.json")
        try FileManager.default.createDirectory(at: liveURL2.deletingLastPathComponent(), withIntermediateDirectories: true)
        try prevData.write(to: liveURL2)

        final class FlagBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func set(_ newValue: Bool) { lock.withLock { value = newValue } }
            func get() -> Bool { lock.withLock { value } }
        }
        let diskStillHadPrevAtTerminate = FlagBox()
        let politeCtrl = MockDesktopController(running: true, exitsOnTerminate: true) {
            let currentText = (try? String(contentsOf: liveURL2, encoding: .utf8)) ?? ""
            diskStillHadPrevAtTerminate.set(currentText.contains("acct-prev") && !currentText.contains("acct-d1"))
        }
        let politeAdapter = CodexAdapter(
            keychain: keychain,
            desktopController: politeCtrl,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home2,
            restartStrategy: .gracefulRestart,
            desktopTerminateTimeoutSeconds: 0.1,
            desktopPollIntervalSeconds: 0.01
        )
        let r2 = try await politeAdapter.performAtomicSwitch(to: acct, knownAccounts: [acct], now: now)
        #expect(diskStillHadPrevAtTerminate.get() == true)
        #expect(r2.requiresDesktopRestartAdvisory == false)
        let politeCounts = politeCtrl.counts()
        #expect(politeCounts.terminate == 1 && politeCounts.relaunch == 1)
        #expect((try String(contentsOf: liveURL2, encoding: .utf8)).contains("acct-d1"))

        // 3. gracefulRestart when app refuses to exit -> never SIGKILL, aborts cleanly BEFORE touching disk.
        let home3 = root.appendingPathComponent("home-stuck")
        let liveURL3 = home3.appendingPathComponent(".codex/auth.json")
        try FileManager.default.createDirectory(at: liveURL3.deletingLastPathComponent(), withIntermediateDirectories: true)
        try prevData.write(to: liveURL3)

        let stuckCtrl = MockDesktopController(running: true, exitsOnTerminate: false)
        let stuckAdapter = CodexAdapter(
            keychain: keychain,
            desktopController: stuckCtrl,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home3,
            restartStrategy: .gracefulRestart,
            desktopTerminateTimeoutSeconds: 0.05,
            desktopPollIntervalSeconds: 0.01
        )
        do {
            _ = try await stuckAdapter.performAtomicSwitch(to: acct, knownAccounts: [acct], now: now)
            Issue.record("Expected switchTransactionFailed when Codex.app refuses graceful terminate")
        } catch let err as ProviderAdapterError {
            guard case let .switchTransactionFailed(step, rolledBack, _) = err else {
                Issue.record("Unexpected error: \(err)")
                return
            }
            #expect(step == "desktop_terminate")
            #expect(rolledBack == true)
        }
        let stuckCounts = stuckCtrl.counts()
        #expect(stuckCounts.terminate == 1 && stuckCounts.relaunch == 0)
        // Disk must be completely untouched.
        #expect(try Data(contentsOf: liveURL3) == prevData)
    }

    @Test("Interactive login flow and external live state observation")
    func interactiveLoginAndExternalObservation() async throws {
        let root = try makeSandboxRoot("login-obs")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna"))
        let home = root.appendingPathComponent("home")
        let stubBin = root.appendingPathComponent("bin/codex")
        try createExecutableStub(at: stubBin)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()

        let loginNotification = CodexJSONRPCNotification(
            method: "account/login/completed",
            params: .object(["loginId": .string("login-42"), "success": .bool(true)])
        )
        let transport = MockCodexTransport(notifications: [loginNotification]) { method, _, probeDir in
            if method == "initialize" { return .object([:]) }
            if method == "account/login/start" {
                let authData = try makeAuthJSONData(
                    accountID: "acct-new",
                    email: "newuser@example.test",
                    accessToken: "at-new",
                    refreshToken: "rt-new",
                    exp: now.addingTimeInterval(3600),
                    lastRefresh: now
                )
                try authData.write(to: probeDir.appendingPathComponent("auth.json"))
                return .object([
                    "loginId": .string("login-42"),
                    "authUrl": .string("https://auth.openai.com/oauth/authorize?state=synthetic"),
                ])
            }
            return .null
        }
        let adapter = CodexAdapter(
            transport: transport,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            customBinaryPath: stubBin.path
        )

        let challenge = try await adapter.startInteractiveLogin()
        #expect(challenge.loginID == "login-42")
        #expect(challenge.authURL.host == "auth.openai.com")
        let loginResult = try await adapter.awaitLoginCompletion(loginID: "login-42", now: now)
        #expect(loginResult.profile.email == "newuser@example.test")
        #expect(loginResult.profile.providerAccountID == "acct-new")
        let loginProbeDir = try #require(transport.probeDirs().first)
        #expect(!FileManager.default.fileExists(atPath: loginProbeDir.path))

        // External live state observation: missing -> switch -> unchanged -> sameAccountRefreshed -> switchedExternally.
        let missingObs = try await adapter.observeExternalLiveState(expectedActive: loginResult.profile, knownAccounts: [loginResult.profile], recordedFingerprints: [:], now: now)
        #expect(missingObs == .missing)

        let switchRes = try await adapter.performAtomicSwitch(to: loginResult.profile, knownAccounts: [loginResult.profile], now: now)
        let unchangedObs = try await adapter.observeExternalLiveState(expectedActive: loginResult.profile, knownAccounts: [loginResult.profile], recordedFingerprints: switchRes.liveFileFingerprints, now: now)
        #expect(unchangedObs == .unchanged)

        // Simulate CLI refreshing the same account's token externally.
        let liveURL = home.appendingPathComponent(".codex/auth.json")
        try makeAuthJSONData(
            accountID: "acct-new",
            email: "newuser@example.test",
            accessToken: "at-new-v2",
            refreshToken: "rt-new-v2",
            exp: now.addingTimeInterval(7200),
            lastRefresh: now.addingTimeInterval(120)
        ).write(to: liveURL)
        let refreshedObs = try await adapter.observeExternalLiveState(expectedActive: loginResult.profile, knownAccounts: [loginResult.profile], recordedFingerprints: switchRes.liveFileFingerprints, now: now.addingTimeInterval(120))
        if case let .sameAccountRefreshed(updated, _) = refreshedObs {
            #expect(updated.id == loginResult.profile.id)
        } else {
            Issue.record("Expected .sameAccountRefreshed, got \(refreshedObs)")
        }

        // Simulate external switch to a different account.
        let other = makeCodexAccount(id: "other", accountID: "acct-other", email: "other@example.test", expiresAt: now.addingTimeInterval(3600))
        try makeAuthJSONData(
            accountID: "acct-other",
            email: "other@example.test",
            accessToken: "at-other",
            refreshToken: "rt-other",
            exp: now.addingTimeInterval(3600),
            lastRefresh: now.addingTimeInterval(180)
        ).write(to: liveURL)
        let extObs = try await adapter.observeExternalLiveState(expectedActive: loginResult.profile, knownAccounts: [loginResult.profile, other], recordedFingerprints: switchRes.liveFileFingerprints, now: now.addingTimeInterval(180))
        if case let .switchedExternally(matchingID, label, _) = extObs {
            #expect(matchingID == other.id)
            #expect(label == "other@example.test")
        } else {
            Issue.record("Expected .switchedExternally, got \(extObs)")
        }
    }

    @Test("CodexSwitcherImporter is strictly read-only and deduplicates keeping newer last_refresh")
    func codexSwitcherReadOnlyImporter() async throws {
        let root = try makeSandboxRoot("importer")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        let switcherDir = home.appendingPathComponent("Library/Application Support/Codex Account Switcher")
        let accountsDir = switcherDir.appendingPathComponent("accounts")
        let liveAuthURL = home.appendingPathComponent(".codex/auth.json")
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        try FileManager.default.createDirectory(at: accountsDir.appendingPathComponent("uuid-1"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: accountsDir.appendingPathComponent("uuid-2"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: liveAuthURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let indexJSON = """
        {
          "activeAccountId": "uuid-1",
          "accounts": [
            { "uuid": "uuid-1", "label": "Work Alpha", "email": "alpha@example.test", "account_id": "acct-1", "priority": 10 },
            { "uuid": "uuid-2", "label": "Personal Beta", "email": "beta@example.test", "account_id": "acct-2", "priority": 20 }
          ]
        }
        """
        let indexURL = switcherDir.appendingPathComponent("accounts.json")
        try Data(indexJSON.utf8).write(to: indexURL)

        let olderAuth1 = try makeAuthJSONData(
            accountID: "acct-1",
            email: "alpha@example.test",
            accessToken: "at-1-old",
            refreshToken: "rt-1-old",
            exp: now.addingTimeInterval(1800),
            lastRefresh: now.addingTimeInterval(-600),
            planType: "team"
        )
        let auth2 = try makeAuthJSONData(
            accountID: "acct-2",
            email: "beta@example.test",
            accessToken: "at-2",
            refreshToken: "rt-2",
            exp: now.addingTimeInterval(3600),
            lastRefresh: now.addingTimeInterval(-300),
            planType: "plus"
        )
        // Live ~/.codex/auth.json has a NEWER last_refresh for acct-1!
        let newerLiveAuth1 = try makeAuthJSONData(
            accountID: "acct-1",
            email: "alpha@example.test",
            accessToken: "at-1-fresher",
            refreshToken: "rt-1-fresher",
            exp: now.addingTimeInterval(7200),
            lastRefresh: now,
            planType: "team"
        )
        try olderAuth1.write(to: accountsDir.appendingPathComponent("uuid-1/auth.json"))
        try auth2.write(to: accountsDir.appendingPathComponent("uuid-2/auth.json"))
        try newerLiveAuth1.write(to: liveAuthURL)

        let beforeFiles = try FileManager.default.subpathsOfDirectory(atPath: switcherDir.path).sorted()
        let beforeIndexData = try Data(contentsOf: indexURL)

        let importer = CodexSwitcherImporter(homeDirectory: home)
        #expect(importer.sourceName == "Codex Account Switcher")
        #expect(importer.supportedProviders == [.codex])

        let candidates = try await importer.scanCandidates(now: now)
        #expect(candidates.count == 2)

        let first = try #require(candidates.first { $0.profile.providerAccountID == "acct-1" })
        #expect(first.profile.label == "Work Alpha")
        #expect(first.profile.subscriptionTier == .team)
        #expect(first.isCurrentlyActiveInSource == true)
        if case let .codex(creds)? = first.credentials {
            #expect(creds.refreshToken == "rt-1-fresher")
        } else {
            Issue.record("Expected fresher live credentials for deduplicated acct-1")
        }

        // Verify strictly read-only: switcher directory contents and index file untouched.
        let afterFiles = try FileManager.default.subpathsOfDirectory(atPath: switcherDir.path).sorted()
        #expect(afterFiles == beforeFiles)
        #expect(try Data(contentsOf: indexURL) == beforeIndexData)
    }

    @Test("Direct HTTP /wham/usage primary path parses windows, reset credits, null primary, 401 refresh, pre-refresh, and terminal errors")
    func directWhamHTTPQuotaResetCreditsAndOAuthRefresh() async throws {
        let root = try makeSandboxRoot("wham-http")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna"))
        let home = root.appendingPathComponent("home")
        let clock = VirtualClock()
        let now = clock.now()
        let exp = now.addingTimeInterval(3600)
        let keychain = InMemoryKeychainStore()

        let account = makeCodexAccount(
            id: "codex-wham",
            accountID: "acct-wham",
            email: "wham@example.test",
            userID: "user-wham",
            expiresAt: exp
        )
        let initialAccess = makeSyntheticJWT(email: "wham@example.test", sub: "user-wham", accountID: "acct-wham", planType: "pro", exp: exp)
        let initialID = makeSyntheticJWT(email: "wham@example.test", sub: "user-wham", accountID: "acct-wham", planType: "pro", exp: exp)
        try await keychain.writeCredentials(
            .codex(CodexAuthCredentials(
                authMode: "chatgpt",
                idToken: initialID,
                accessToken: initialAccess,
                refreshToken: "rt-wham-1",
                accountID: "acct-wham",
                lastRefresh: now.addingTimeInterval(-300),
                userID: "user-wham",
                rawTokensExtraJSON: #"{"login_owner_id":"owner-wham","oauth_provenance":{"client_id":"app_custom_wham"}}"#
            )),
            slotID: account.credentialSlotID
        )

        let earlyCreditExpiry = Int(now.addingTimeInterval(240).timeIntervalSince1970)
        let laterCreditExpiry = Int(now.addingTimeInterval(900).timeIntervalSince1970)
        let whamBody = """
        {
          "plan_type": "pro",
          "rate_limit": {
            "primary_window": {
              "used_percent": 45,
              "limit_window_seconds": 18000,
              "reset_at": 1800010000
            },
            "secondary_window": {
              "used_percent": 18,
              "limit_window_seconds": 604800,
              "reset_at": 1800500000
            }
          },
          "additional_rate_limits": [
            {
              "limit_id": "codex",
              "limit_name": "Codex",
              "rate_limit": {
                "primary_window": { "used_percent": 45, "limit_window_seconds": 18000 }
              }
            },
            {
              "metered_feature": "codex_spark",
              "limit_name": "Codex Spark",
              "rate_limit": {
                "primary_window": { "used_percent": 72, "limit_window_seconds": 18000, "reset_at": 1800020000 }
              }
            }
          ],
          "rate_limit_reset_credits": {
            "available_count": 2
          }
        }
        """
        let resetCreditsBody = """
        {
          "credits": [
            { "id": "cred-later", "status": "available", "reset_type": "codex_rate_limit", "expires_at": \(laterCreditExpiry) },
            { "id": "cred-early", "status": "available", "reset_type": "codex_rate_limit", "expires_at": \(earlyCreditExpiry) },
            { "id": "cred-redeemed", "status": "redeemed", "reset_type": "codex_rate_limit", "expires_at": \(earlyCreditExpiry) }
          ]
        }
        """

        let http = MockHTTPTransport { req in
            if req.url == CodexAdapterConstants.whamUsageEndpoint {
                #expect(req.method == .get)
                #expect(req.headers["Authorization"] == "Bearer \(initialAccess)")
                #expect(req.headers["Accept"] == "application/json")
                #expect(req.headers["User-Agent"] == "Turna/1.0")
                #expect(req.headers["ChatGPT-Account-Id"] == "acct-wham")
                return HTTPResponse(statusCode: 200, body: Data(whamBody.utf8))
            }
            if req.url == CodexAdapterConstants.whamResetCreditsEndpoint {
                #expect(req.headers["ChatGPT-Account-ID"] == "acct-wham")
                #expect(req.headers["OpenAI-Beta"] == "codex-1")
                #expect(req.headers["originator"] == "Codex Desktop")
                #expect(req.timeoutSeconds == CodexAdapterConstants.resetCreditsTimeoutSeconds)
                return HTTPResponse(statusCode: 200, body: Data(resetCreditsBody.utf8))
            }
            Issue.record("Unexpected URL: \(req.url)")
            return HTTPResponse(statusCode: 404)
        }

        let adapter = CodexAdapter(
            httpTransport: http,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            includeSystemBinaryPaths: false,
            pathEnvironmentProvider: { "" },
            clock: { clock.now() }
        )

        let snapshot = try await adapter.fetchQuota(for: account)
        #expect(snapshot.source == .codexWhamHTTP)
        #expect(snapshot.tier == .pro)
        #expect(abs(snapshot.primaryWindow.usedPercent - 45.0) < 0.01)
        #expect(snapshot.primaryWindow.windowSeconds == 18_000)
        #expect(abs((snapshot.secondaryWindow?.usedPercent ?? 0) - 18.0) < 0.01)
        #expect(snapshot.modelBuckets.count == 1)
        #expect(snapshot.modelBuckets[0].bucketID == "codex_spark")
        #expect(snapshot.modelBuckets[0].displayName == "Codex Spark")
        #expect(snapshot.resetCredits?.availableCount == 2)
        #expect(snapshot.resetCredits?.expiresAt == Date(timeIntervalSince1970: TimeInterval(earlyCreditExpiry)))
        #expect(snapshot.resetCredits?.autoConsumeEligible == true)
        #expect(snapshot.resetCredits?.nextCreditID == "cred-early")

        // Zero valid windows throws .invalidResponse instead of fabricating 0%.
        http.setHandler { req in
            if req.url == CodexAdapterConstants.whamUsageEndpoint {
                return HTTPResponse(statusCode: 200, body: Data(#"{"plan_type":"plus","rate_limit":{"primary_window":null,"secondary_window":null}}"#.utf8))
            }
            return HTTPResponse(statusCode: 404)
        }
        do {
            _ = try await adapter.fetchQuota(for: account)
            Issue.record("Expected .invalidResponse when /wham/usage has zero valid windows")
        } catch let err as ProviderAdapterError {
            guard case .invalidResponse = err else {
                Issue.record("Expected .invalidResponse, got \(err)")
                return
            }
        }

        // HTTP 401 -> single JSON OAuth refresh using oauth_provenance.client_id -> retry /wham/usage succeeds.
        let rotatedAccess = makeSyntheticJWT(email: "wham@example.test", sub: "user-wham", accountID: "acct-wham", planType: "pro", exp: now.addingTimeInterval(7200))
        let rotatedID = makeSyntheticJWT(email: "wham@example.test", sub: "user-wham", accountID: "acct-wham", planType: "pro", exp: now.addingTimeInterval(7200))
        let refreshPayload = """
        {
          "access_token": "\(rotatedAccess)",
          "refresh_token": "rt-wham-2",
          "id_token": "\(rotatedID)",
          "expires_in": 7200
        }
        """
        http.setHandler { req in
            if req.url == CodexAdapterConstants.oauthTokenEndpoint {
                #expect(req.method == .post)
                #expect(req.headers["Content-Type"] == "application/json")
                let bodyJSON = try JSONDecoder().decode(JSONValue.self, from: req.body ?? Data())
                #expect(bodyJSON["grant_type"] == .string("refresh_token"))
                #expect(bodyJSON["refresh_token"] == .string("rt-wham-1"))
                #expect(bodyJSON["client_id"] == .string("app_custom_wham"))
                #expect(bodyJSON["scope"] == .string("openid profile email"))
                return HTTPResponse(statusCode: 200, body: Data(refreshPayload.utf8))
            }
            if req.url == CodexAdapterConstants.whamUsageEndpoint {
                if req.headers["Authorization"] == "Bearer \(initialAccess)" {
                    return HTTPResponse(statusCode: 401, body: Data(#"{"detail":"token expired"}"#.utf8))
                }
                #expect(req.headers["Authorization"] == "Bearer \(rotatedAccess)")
                return HTTPResponse(statusCode: 200, body: Data(#"{"plan_type":"pro","rate_limit":{"primary_window":{"used_percent":12,"limit_window_seconds":18000}}}"#.utf8))
            }
            return HTTPResponse(statusCode: 404)
        }
        let retriedSnap = try await adapter.fetchQuota(for: account)
        #expect(retriedSnap.source == .codexWhamHTTP)
        #expect(abs(retriedSnap.primaryWindow.usedPercent - 12.0) < 0.01)
        if case let .codex(storedAfter401)? = try await keychain.readCredentials(slotID: account.credentialSlotID) {
            #expect(storedAfter401.accessToken == rotatedAccess)
            #expect(storedAfter401.refreshToken == "rt-wham-2")
            #expect(storedAfter401.rawTokensExtraJSON?.contains("app_custom_wham") == true)
            #expect(storedAfter401.rawTokensExtraJSON?.contains("owner-wham") == true)
        } else {
            Issue.record("Expected rotated credentials in keychain after 401 refresh")
        }

        // Pre-refresh when accessToken JWT exp is within 300s (without hitting 401 first).
        let expiringSoonAccess = makeSyntheticJWT(email: "wham@example.test", sub: "user-wham", accountID: "acct-wham", planType: "pro", exp: now.addingTimeInterval(180))
        let preRefreshedAccess = makeSyntheticJWT(email: "wham@example.test", sub: "user-wham", accountID: "acct-wham", planType: "pro", exp: now.addingTimeInterval(7200))
        try await keychain.writeCredentials(
            .codex(CodexAuthCredentials(
                idToken: rotatedID,
                accessToken: expiringSoonAccess,
                refreshToken: "rt-wham-2",
                accountID: "acct-wham",
                lastRefresh: now,
                userID: "user-wham"
            )),
            slotID: account.credentialSlotID
        )
        http.setHandler { req in
            if req.url == CodexAdapterConstants.oauthTokenEndpoint {
                #expect(req.headers["Content-Type"] == "application/json")
                let bodyJSON = try JSONDecoder().decode(JSONValue.self, from: req.body ?? Data())
                // No rawTokensExtraJSON -> falls back to default client_id.
                #expect(bodyJSON["client_id"] == .string(CodexAdapterConstants.defaultOAuthClientID))
                return HTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"access_token":"\#(preRefreshedAccess)","refresh_token":"rt-wham-3"}"#.utf8)
                )
            }
            if req.url == CodexAdapterConstants.whamUsageEndpoint {
                #expect(req.headers["Authorization"] == "Bearer \(preRefreshedAccess)")
                return HTTPResponse(statusCode: 200, body: Data(#"{"plan_type":"pro","rate_limit":{"primary_window":{"used_percent":5,"limit_window_seconds":18000}}}"#.utf8))
            }
            return HTTPResponse(statusCode: 404)
        }
        let preRefreshSnap = try await adapter.fetchQuota(for: account)
        #expect(abs(preRefreshSnap.primaryWindow.usedPercent - 5.0) < 0.01)

        // Terminal OAuth refresh error codes map to .quarantinable(reason: .invalidGrant).
        for errorCode in ["refresh_token_expired", "refresh_token_reused", "refresh_token_invalidated", "invalid_grant"] {
            http.setHandler { req in
                if req.url == CodexAdapterConstants.oauthTokenEndpoint {
                    return HTTPResponse(
                        statusCode: 401,
                        body: Data(#"{"error":{"code":"\#(errorCode)","message":"terminal refresh failure"}}"#.utf8)
                    )
                }
                return HTTPResponse(statusCode: 401)
            }
            do {
                _ = try await adapter.refreshCredentialsIfNeeded(for: account, isActive: false, force: true, now: now)
                Issue.record("Expected .quarantinable(.invalidGrant) for error code \(errorCode)")
            } catch let err as ProviderAdapterError {
                guard case .quarantinable(reason: .invalidGrant, _) = err else {
                    Issue.record("Expected .quarantinable(.invalidGrant) for \(errorCode), got \(err)")
                    return
                }
            }
        }
    }

    @Test("App-server fixes: valid CAS catalog schema, GUI PATH augmentation, account/read resilience, codex bucket filter, and paid credits")
    func appServerSchemaPathAugmentationAndQuotaBugFixes() async throws {
        let root = try makeSandboxRoot("app-server-fixes")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna"))
        let home = root.appendingPathComponent("home")
        let stubBin = root.appendingPathComponent("bin/codex")
        try createExecutableStub(at: stubBin)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let account = makeCodexAccount(
            id: "codex-fix",
            accountID: "acct-fix",
            email: "fix@example.test",
            userID: "user-fix",
            expiresAt: now.addingTimeInterval(3600)
        )
        try await keychain.writeCredentials(
            .codex(CodexAuthCredentials(accessToken: "at-fix", refreshToken: "rt-fix", accountID: "acct-fix", userID: "user-fix")),
            slotID: account.credentialSlotID
        )

        final class CatalogCapture: @unchecked Sendable {
            private let lock = NSLock()
            private var data: Data?
            func set(_ d: Data?) { lock.withLock { data = d } }
            func get() -> Data? { lock.withLock { data } }
        }
        let catalogCapture = CatalogCapture()

        let transport = MockCodexTransport(
            onOpenProbeDir: { probeDir in
                let catalogURL = probeDir.appendingPathComponent("switcher-quota-model-catalog.json")
                catalogCapture.set(try? Data(contentsOf: catalogURL))
            }
        ) { method, _, _ in
            switch method {
            case "initialize":
                return .object([:])
            case "account/read":
                // Simulate account/read throwing; fetchQuota must NOT fail!
                throw CodexJSONRPCError(code: -32000, message: "account/read temporarily unsupported")
            case "account/rateLimits/read":
                return .object([
                    "rateLimits": .object([
                        "planType": .string("plus"),
                        "primary": .object([
                            "usedPercent": .number(30.0),
                            "windowDurationMins": .number(300),
                        ]),
                        // Paid billing credits must NOT be misparsed as resetCredits.
                        "credits": .object([
                            "hasCredits": .bool(true),
                            "unlimited": .bool(false),
                            "balance": .string("25.00"),
                        ]),
                    ]),
                    "rateLimitsByLimitId": .object([
                        "codex": .object([
                            "displayName": .string("Codex"),
                            "usedPercent": .number(30.0),
                        ]),
                        "codex_spark": .object([
                            "displayName": .string("Codex Spark"),
                            "usedPercent": .number(50.0),
                        ]),
                    ]),
                ])
            default:
                return .null
            }
        }
        let http = MockHTTPTransport { _ in
            HTTPResponse(statusCode: 200, body: Data(#"{"plan_type":"plus"}"#.utf8))
        }

        let adapter = CodexAdapter(
            transport: transport,
            httpTransport: http,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            customBinaryPath: stubBin.path,
            pathEnvironmentProvider: { "/usr/bin:/bin" },
            clock: { now }
        )

        let snapshot = try await adapter.fetchQuota(for: account)
        #expect(snapshot.source == .codexAppServer)
        #expect(abs(snapshot.primaryWindow.usedPercent - 30.0) < 0.01)
        // "codex" filtered out, only "codex_spark" remains.
        #expect(snapshot.modelBuckets.count == 1)
        #expect(snapshot.modelBuckets[0].bucketID == "codex_spark")
        // Paid credits NOT misparsed as resetCredits.
        #expect(snapshot.resetCredits == nil)

        // Verify GUI .app PATH augmentation.
        let env = try #require(transport.environments().first)
        let pathParts = Set((env["PATH"] ?? "").split(separator: ":").map(String.init))
        #expect(pathParts.contains("/opt/homebrew/bin"))
        #expect(pathParts.contains("/usr/local/bin"))
        #expect(pathParts.contains(home.appendingPathComponent(".local/bin").path))
        #expect(pathParts.contains(home.appendingPathComponent(".bun/bin").path))

        // Verify CAS exact valid model catalog schema.
        let catalogData = try #require(catalogCapture.get())
        let catalogJSON = try JSONDecoder().decode(JSONValue.self, from: catalogData)
        guard case let .array(models)? = catalogJSON["models"], let model = models.first else {
            Issue.record("Expected models array in switcher-quota-model-catalog.json")
            return
        }
        #expect(model["supported_reasoning_levels"] == .array([]))
        #expect(model["base_instructions"] == .string(""))
        #expect(model["truncation_policy"]?["mode"] == .string("tokens"))
        #expect(model["truncation_policy"]?["limit"] == .number(1))
        #expect(model["supported_in_api"] == .bool(false))
        #expect(model["priority"] == .number(0))
        #expect(model["support_verbosity"] == .bool(false))
        #expect(model["experimental_supported_tools"] == .array([]))
        #expect(model["shell_type"] == .string("disabled"))
        #expect(model["visibility"] == .string("hide"))
        #expect(model["supports_reasoning_summaries"] == .bool(false))
        #expect(model["supports_parallel_tool_calls"] == .bool(false))
    }

    @Test("Team multi-seat workspace import, CAS activeAccountID/accountID, anti-cross-contamination, and empty-accounts observeExternalLiveState")
    func teamMultiSeatImportSwitchingAndCASCasing() async throws {
        let root = try makeSandboxRoot("team-multiseat")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna"))
        let home = root.appendingPathComponent("home")
        let switcherDir = home.appendingPathComponent("Library/Application Support/Codex Account Switcher")
        let accountsDir = switcherDir.appendingPathComponent("accounts")
        let liveAuthURL = home.appendingPathComponent(".codex/auth.json")
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        try FileManager.default.createDirectory(at: accountsDir.appendingPathComponent("cas-seat-1"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: accountsDir.appendingPathComponent("cas-seat-2"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: liveAuthURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        // CAS exact Swift key-casing: activeAccountID and accountID; BOTH seats share the same Team accountID!
        let indexJSON = """
        {
          "activeAccountID": "cas-seat-1",
          "accounts": [
            { "id": "cas-seat-1", "label": "Team Seat One", "email": "seat1@team.example.test", "accountID": "acct-team-shared", "priority": 10 },
            { "id": "cas-seat-2", "label": "Team Seat Two", "email": "seat2@team.example.test", "accountID": "acct-team-shared", "priority": 20 }
          ]
        }
        """
        try Data(indexJSON.utf8).write(to: switcherDir.appendingPathComponent("accounts.json"))

        let seat1Auth = try makeAuthJSONData(
            accountID: "acct-team-shared",
            email: "seat1@team.example.test",
            accessToken: makeSyntheticJWT(email: "seat1@team.example.test", sub: "user-seat-1", accountID: "acct-team-shared", planType: "team", exp: now.addingTimeInterval(3600)),
            refreshToken: "rt-seat-1",
            exp: now.addingTimeInterval(3600),
            lastRefresh: now.addingTimeInterval(-600),
            planType: "team",
            userID: "user-seat-1"
        )
        let seat2AuthOlder = try makeAuthJSONData(
            accountID: "acct-team-shared",
            email: "seat2@team.example.test",
            accessToken: makeSyntheticJWT(email: "seat2@team.example.test", sub: "user-seat-2", accountID: "acct-team-shared", planType: "team", exp: now.addingTimeInterval(3600)),
            refreshToken: "rt-seat-2-old",
            exp: now.addingTimeInterval(3600),
            lastRefresh: now.addingTimeInterval(-600),
            planType: "team",
            userID: "user-seat-2"
        )
        // Live ~/.codex/auth.json is a fresher token for Seat 2 (same acct-team-shared, user-seat-2).
        let seat2LiveFresher = try makeAuthJSONData(
            accountID: "acct-team-shared",
            email: "seat2@team.example.test",
            accessToken: makeSyntheticJWT(email: "seat2@team.example.test", sub: "user-seat-2", accountID: "acct-team-shared", planType: "team", exp: now.addingTimeInterval(7200)),
            refreshToken: "rt-seat-2-fresher",
            exp: now.addingTimeInterval(7200),
            lastRefresh: now,
            planType: "team",
            userID: "user-seat-2"
        )
        try seat1Auth.write(to: accountsDir.appendingPathComponent("cas-seat-1/auth.json"))
        try seat2AuthOlder.write(to: accountsDir.appendingPathComponent("cas-seat-2/auth.json"))
        try seat2LiveFresher.write(to: liveAuthURL)

        let importer = CodexSwitcherImporter(homeDirectory: home)
        let candidates = try await importer.scanCandidates(now: now)
        #expect(candidates.count == 2)

        let seat1Candidate = try #require(candidates.first { $0.profile.providerUserID == "user-seat-1" })
        let seat2Candidate = try #require(candidates.first { $0.profile.providerUserID == "user-seat-2" })
        #expect(seat1Candidate.profile.providerAccountID == "acct-team-shared")
        #expect(seat2Candidate.profile.providerAccountID == "acct-team-shared")
        #expect(seat1Candidate.profile.deduplicationKey != seat2Candidate.profile.deduplicationKey)
        // Live auth.json belongs to seat 2, so stale Switcher active flag on seat 1 is cleared.
        #expect(seat1Candidate.isCurrentlyActiveInSource == false)
        #expect(seat2Candidate.isCurrentlyActiveInSource == true)
        if case let .codex(c1)? = seat1Candidate.credentials {
            #expect(c1.userID == "user-seat-1")
            #expect(c1.refreshToken == "rt-seat-1")
        } else {
            Issue.record("Expected credentials for seat 1")
        }
        if case let .codex(c2)? = seat2Candidate.credentials {
            #expect(c2.userID == "user-seat-2")
            #expect(c2.refreshToken == "rt-seat-2-fresher")
        } else {
            Issue.record("Expected fresher live credentials for seat 2")
        }

        // Persist both seats into Keychain and test switching + split-brain observation without collision.
        let keychain = InMemoryKeychainStore()
        try await keychain.writeCredentials(try #require(seat1Candidate.credentials), slotID: seat1Candidate.profile.credentialSlotID)
        try await keychain.writeCredentials(try #require(seat2Candidate.credentials), slotID: seat2Candidate.profile.credentialSlotID)

        let adapter = CodexAdapter(
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            clock: { now }
        )

        // observeExternalLiveState returns .unchanged when knownAccounts is empty.
        let emptyObs = try await adapter.observeExternalLiveState(
            expectedActive: nil,
            knownAccounts: [],
            recordedFingerprints: [:],
            now: now
        )
        #expect(emptyObs == .unchanged)

        // Live auth.json currently has seat 2; switching to seat 1 must NOT overwrite seat 1 with seat 2's token.
        let seat2EvenFresher = try makeAuthJSONData(
            accountID: "acct-team-shared",
            email: "seat2@team.example.test",
            accessToken: makeSyntheticJWT(email: "seat2@team.example.test", sub: "user-seat-2", accountID: "acct-team-shared", planType: "team", exp: now.addingTimeInterval(9000)),
            refreshToken: "rt-seat-2-newest",
            exp: now.addingTimeInterval(9000),
            lastRefresh: now.addingTimeInterval(60),
            planType: "team",
            userID: "user-seat-2"
        )
        try seat2EvenFresher.write(to: liveAuthURL)

        let switchToSeat1 = try await adapter.performAtomicSwitch(
            to: seat1Candidate.profile,
            knownAccounts: [seat1Candidate.profile, seat2Candidate.profile],
            now: now.addingTimeInterval(60)
        )
        // Seat 2's newest token saved into Seat 2's slot; Seat 1's slot intact!
        if case let .codex(saved1)? = try await keychain.readCredentials(slotID: seat1Candidate.profile.credentialSlotID) {
            #expect(saved1.refreshToken == "rt-seat-1")
        }
        if case let .codex(saved2)? = try await keychain.readCredentials(slotID: seat2Candidate.profile.credentialSlotID) {
            #expect(saved2.refreshToken == "rt-seat-2-newest")
        }

        // Externally switching live auth.json from seat 1 to seat 2 must report .switchedExternally(seat2), NOT .sameAccountRefreshed!
        try seat2EvenFresher.write(to: liveAuthURL)
        let obs = try await adapter.observeExternalLiveState(
            expectedActive: seat1Candidate.profile,
            knownAccounts: [seat1Candidate.profile, seat2Candidate.profile],
            recordedFingerprints: switchToSeat1.liveFileFingerprints,
            now: now.addingTimeInterval(120)
        )
        if case let .switchedExternally(matchingID, label, _) = obs {
            #expect(matchingID == seat2Candidate.profile.id)
            #expect(label == "seat2@team.example.test")
        } else {
            Issue.record("Expected .switchedExternally to seat 2, got \(obs)")
        }
    }

    @Test("Preserves auth.json extra fields (oauth_provenance, login_owner_id) across import, switch, and HTTP refresh")
    func preservesAuthExtraFieldsAcrossImportSwitchAndRefresh() async throws {
        let root = try makeSandboxRoot("extra-fields")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna"))
        let home = root.appendingPathComponent("home")
        let switcherDir = home.appendingPathComponent("Library/Application Support/Codex Account Switcher")
        let accountsDir = switcherDir.appendingPathComponent("accounts")
        let liveAuthURL = home.appendingPathComponent(".codex/auth.json")
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        try FileManager.default.createDirectory(at: accountsDir.appendingPathComponent("prov-1"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: liveAuthURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let authWithExtra = try makeAuthJSONData(
            accountID: "acct-prov",
            email: "prov@example.test",
            accessToken: makeSyntheticJWT(email: "prov@example.test", sub: "user-prov", accountID: "acct-prov", planType: "pro", exp: now.addingTimeInterval(3600)),
            refreshToken: "rt-prov-1",
            exp: now.addingTimeInterval(3600),
            lastRefresh: now,
            planType: "pro",
            userID: "user-prov",
            extraTopLevel: [
                "oauth_provenance": [
                    "client_id": "app_custom_provenance_42",
                    "issuer": "https://auth.openai.com",
                ],
                "login_owner_id": "owner-synthetic-99",
            ]
        )
        try authWithExtra.write(to: accountsDir.appendingPathComponent("prov-1/auth.json"))

        let importer = CodexSwitcherImporter(homeDirectory: home)
        let candidates = try await importer.scanCandidates(now: now)
        let candidate = try #require(candidates.first)
        guard case let .codex(importedCreds)? = candidate.credentials else {
            Issue.record("Expected imported codex credentials")
            return
        }
        #expect(importedCreds.rawTokensExtraJSON?.contains("app_custom_provenance_42") == true)
        #expect(importedCreds.rawTokensExtraJSON?.contains("owner-synthetic-99") == true)

        let keychain = InMemoryKeychainStore()
        try await keychain.writeCredentials(.codex(importedCreds), slotID: candidate.profile.credentialSlotID)

        let refreshedAccess = makeSyntheticJWT(email: "prov@example.test", sub: "user-prov", accountID: "acct-prov", planType: "pro", exp: now.addingTimeInterval(7200))
        let http = MockHTTPTransport { req in
            #expect(req.url == CodexAdapterConstants.oauthTokenEndpoint)
            #expect(req.headers["Content-Type"] == "application/json")
            let bodyJSON = try JSONDecoder().decode(JSONValue.self, from: req.body ?? Data())
            #expect(bodyJSON["client_id"] == .string("app_custom_provenance_42"))
            return HTTPResponse(
                statusCode: 200,
                body: Data(#"{"access_token":"\#(refreshedAccess)","refresh_token":"rt-prov-2"}"#.utf8)
            )
        }

        let adapter = CodexAdapter(
            httpTransport: http,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            includeSystemBinaryPaths: false,
            pathEnvironmentProvider: { "" },
            clock: { now }
        )

        // Switch writes auth.json preserving oauth_provenance and login_owner_id.
        _ = try await adapter.performAtomicSwitch(to: candidate.profile, knownAccounts: [candidate.profile], now: now)
        let switchedJSON = try JSONDecoder().decode(JSONValue.self, from: try Data(contentsOf: liveAuthURL))
        #expect(switchedJSON["oauth_provenance"]?["client_id"] == .string("app_custom_provenance_42"))
        #expect(switchedJSON["oauth_provenance"]?["issuer"] == .string("https://auth.openai.com"))
        #expect(switchedJSON["login_owner_id"] == .string("owner-synthetic-99"))

        // Active refresh syncs refreshed token to live auth.json AND preserves extra fields.
        _ = try await adapter.refreshCredentialsIfNeeded(
            for: candidate.profile,
            isActive: true,
            force: true,
            now: now.addingTimeInterval(60)
        )
        let refreshedDiskJSON = try JSONDecoder().decode(JSONValue.self, from: try Data(contentsOf: liveAuthURL))
        #expect(refreshedDiskJSON["tokens"]?["access_token"] == .string(refreshedAccess))
        #expect(refreshedDiskJSON["tokens"]?["refresh_token"] == .string("rt-prov-2"))
        #expect(refreshedDiskJSON["oauth_provenance"]?["client_id"] == .string("app_custom_provenance_42"))
        #expect(refreshedDiskJSON["login_owner_id"] == .string("owner-synthetic-99"))
    }

    @Test("Round 2 OAuth refresh: preserves Team accountID, maps 401 to invalidGrant, adopts fresher live auth.json, and syncs live even when degraded")
    func round2OAuthRefreshTeamPreservationLiveAdoptAndDegradedSync() async throws {
        let root = try makeSandboxRoot("r2-oauth")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna"))
        let home = root.appendingPathComponent("home")
        let liveAuthURL = home.appendingPathComponent(".codex/auth.json")
        try FileManager.default.createDirectory(at: liveAuthURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let teamAccount = makeCodexAccount(
            id: "codex-team",
            accountID: "ws-team-42",
            email: "alice@team.example.test",
            userID: "user-alice",
            health: .degraded,
            expiresAt: now.addingTimeInterval(60)
        )
        let oldAccess = makeSyntheticJWT(
            email: "alice@team.example.test",
            sub: "user-alice",
            accountID: "ws-team-42",
            planType: "team",
            exp: now.addingTimeInterval(60)
        )
        let oldCreds = CodexAuthCredentials(
            idToken: oldAccess,
            accessToken: oldAccess,
            refreshToken: "rt-team-1",
            accountID: "ws-team-42",
            lastRefresh: now.addingTimeInterval(-600),
            userID: "user-alice"
        )
        try await keychain.writeCredentials(.codex(oldCreds), slotID: teamAccount.credentialSlotID)

        // 1. Fresher live auth.json is adopted into Keychain WITHOUT calling /oauth/token.
        let fresherLiveAccess = makeSyntheticJWT(
            email: "alice@team.example.test",
            sub: "user-alice",
            accountID: "ws-team-42",
            planType: "team",
            exp: now.addingTimeInterval(7200)
        )
        try makeAuthJSONData(
            accountID: "ws-team-42",
            email: "alice@team.example.test",
            accessToken: fresherLiveAccess,
            refreshToken: "rt-team-live-adopted",
            exp: now.addingTimeInterval(7200),
            lastRefresh: now.addingTimeInterval(-30),
            planType: "team",
            userID: "user-alice"
        ).write(to: liveAuthURL)

        let http = MockHTTPTransport { _ in
            Issue.record("Should not call /oauth/token when live auth.json already has a fresher token")
            return HTTPResponse(statusCode: 500)
        }
        let adapter = CodexAdapter(
            httpTransport: http,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            includeSystemBinaryPaths: false,
            pathEnvironmentProvider: { "" },
            clock: { now }
        )

        _ = try await adapter.refreshCredentialsIfNeeded(for: teamAccount, isActive: false, force: true, now: now)
        #expect(http.requestCount == 0)
        if case let .codex(adopted)? = try await keychain.readCredentials(slotID: teamAccount.credentialSlotID) {
            #expect(adopted.accessToken == fresherLiveAccess)
            #expect(adopted.refreshToken == "rt-team-live-adopted")
            #expect(adopted.accountID == "ws-team-42")
        } else {
            Issue.record("Expected adopted credentials in Keychain")
        }

        // 2. Refreshing a Team workspace token preserves stored.accountID ("ws-team-42")
        //    even when the refreshed JWT claims contain a Personal chatgpt_account_id,
        //    AND syncs live auth.json even when isActive == false & health == .degraded!
        let personalFlipAccess = makeSyntheticJWT(
            email: "alice@team.example.test",
            sub: "user-alice",
            accountID: "acct-personal-wrong",
            planType: "plus",
            exp: now.addingTimeInterval(14_400)
        )
        http.setHandler { req in
            #expect(req.url == CodexAdapterConstants.oauthTokenEndpoint)
            #expect(req.headers["Content-Type"] == "application/json")
            return HTTPResponse(
                statusCode: 200,
                body: Data(#"{"access_token":"\#(personalFlipAccess)","id_token":"\#(personalFlipAccess)","refresh_token":"rt-team-rotated","expires_in":14400}"#.utf8)
            )
        }

        _ = try await adapter.refreshCredentialsIfNeeded(for: teamAccount, isActive: false, force: true, now: now.addingTimeInterval(10))
        #expect(http.requestCount == 1)
        if case let .codex(rotated)? = try await keychain.readCredentials(slotID: teamAccount.credentialSlotID) {
            #expect(rotated.accountID == "ws-team-42")
            #expect(rotated.refreshToken == "rt-team-rotated")
        } else {
            Issue.record("Expected rotated credentials in Keychain")
        }
        let syncedDiskJSON = try JSONDecoder().decode(JSONValue.self, from: try Data(contentsOf: liveAuthURL))
        #expect(syncedDiskJSON["tokens"]?["refresh_token"] == .string("rt-team-rotated"))
        #expect(syncedDiskJSON["tokens"]?["account_id"] == .string("ws-team-42"))

        // 3. Generic HTTP 401 from /oauth/token maps to .quarantinable(reason: .invalidGrant).
        http.setHandler { _ in
            HTTPResponse(statusCode: 401, body: Data(#"{"detail":"unauthorized"}"#.utf8))
        }
        do {
            _ = try await adapter.refreshCredentialsIfNeeded(for: teamAccount, isActive: false, force: true, now: now.addingTimeInterval(20))
            Issue.record("Expected .quarantinable(.invalidGrant) on HTTP 401")
        } catch let err as ProviderAdapterError {
            guard case .quarantinable(reason: .invalidGrant, _) = err else {
                Issue.record("Expected .quarantinable(.invalidGrant), got \(err)")
                return
            }
        }
    }

    @Test("Round 2 reset credits: independent discovery, filtering, app-server credits[], secondary usage gate, creditId params, and outcomes")
    func round2ResetCreditsDiscoveryAndConsumeOutcomes() async throws {
        let root = try makeSandboxRoot("r2-credits")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna"))
        let home = root.appendingPathComponent("home")
        let stubBin = root.appendingPathComponent("bin/codex")
        try createExecutableStub(at: stubBin)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let account = makeCodexAccount(
            id: "codex-r2-rc",
            accountID: "acct-r2-rc",
            email: "r2rc@example.test",
            userID: "user-r2-rc",
            expiresAt: now.addingTimeInterval(3600)
        )
        let accessJWT = makeSyntheticJWT(email: "r2rc@example.test", sub: "user-r2-rc", accountID: "acct-r2-rc", planType: "pro", exp: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(
            .codex(CodexAuthCredentials(idToken: accessJWT, accessToken: accessJWT, refreshToken: "rt-r2-rc", accountID: "acct-r2-rc", userID: "user-r2-rc")),
            slotID: account.credentialSlotID
        )

        // 1. /wham/usage omits rate_limit_reset_credits, yet /wham/rate-limit-reset-credits is still fetched independently.
        let validEarly = Int(now.addingTimeInterval(250).timeIntervalSince1970)
        let validLate = Int(now.addingTimeInterval(500).timeIntervalSince1970)
        let expired = Int(now.addingTimeInterval(-60).timeIntervalSince1970)
        let http = MockHTTPTransport { req in
            if req.url == CodexAdapterConstants.whamUsageEndpoint {
                return HTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"plan_type":"pro","rate_limit":{"primary_window":{"used_percent":5,"limit_window_seconds":18000},"secondary_window":{"used_percent":35,"limit_window_seconds":604800}}}"#.utf8)
                )
            }
            if req.url == CodexAdapterConstants.whamResetCreditsEndpoint {
                #expect(req.headers["OpenAI-Beta"] == "codex-1")
                #expect(req.headers["originator"] == "Codex Desktop")
                #expect(req.headers["ChatGPT-Account-ID"] == "acct-r2-rc")
                #expect(req.timeoutSeconds == 4.0)
                let body = """
                {
                  "credits": [
                    { "id": "cred-expired", "status": "available", "reset_type": "codex_rate_limit", "expires_at": \(expired) },
                    { "id": "cred-sora", "status": "available", "reset_type": "sora_generation", "expires_at": \(validEarly - 50) },
                    { "id": "cred-redeemed", "status": "redeemed", "reset_type": "codex_rate_limit", "expires_at": \(validEarly - 10) },
                    { "id": "cred-late", "status": "available", "reset_type": "codex_rate_limit", "expires_at": \(validLate) },
                    { "id": "cred-early", "status": "available", "reset_type": "codex_rate_limit", "expires_at": \(validEarly) }
                  ]
                }
                """
                return HTTPResponse(statusCode: 200, body: Data(body.utf8))
            }
            return HTTPResponse(statusCode: 404)
        }

        let httpAdapter = CodexAdapter(
            httpTransport: http,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            includeSystemBinaryPaths: false,
            pathEnvironmentProvider: { "" },
            clock: { now }
        )
        let discoveredSnap = try await httpAdapter.fetchQuota(for: account)
        #expect(discoveredSnap.partialError == nil)
        #expect(discoveredSnap.resetCredits?.availableCount == 2)
        #expect(discoveredSnap.resetCredits?.nextCreditID == "cred-early")
        #expect(discoveredSnap.resetCredits?.expiresAt == Date(timeIntervalSince1970: TimeInterval(validEarly)))
        #expect(discoveredSnap.resetCredits?.autoConsumeEligible == true)

        // 2. Non-200 from /wham/rate-limit-reset-credits is non-fatal (no partialError).
        http.setHandler { req in
            if req.url == CodexAdapterConstants.whamUsageEndpoint {
                return HTTPResponse(statusCode: 200, body: Data(#"{"plan_type":"pro","rate_limit":{"primary_window":{"used_percent":10,"limit_window_seconds":18000}}}"#.utf8))
            }
            return HTTPResponse(statusCode: 503)
        }
        let noCreditsSnap = try await httpAdapter.fetchQuota(for: account)
        #expect(noCreditsSnap.partialError == nil)
        #expect(noCreditsSnap.resetCredits == nil)

        // 3. app-server credits[] array parsing & consume outcomes (nothingToReset -> retryable -> reset -> idempotent).
        final class OutcomeState: @unchecked Sendable {
            private let lock = NSLock()
            var nextOutcome = "nothingToReset"
            var lastConsumeParams: JSONValue?
            func setOutcome(_ v: String) { lock.withLock { nextOutcome = v } }
            func getOutcome() -> String { lock.withLock { nextOutcome } }
            func recordParams(_ p: JSONValue?) { lock.withLock { lastConsumeParams = p } }
            func getParams() -> JSONValue? { lock.withLock { lastConsumeParams } }
        }
        let outcomeState = OutcomeState()
        let rpcTransport = MockCodexTransport { method, params, _ in
            switch method {
            case "initialize":
                return .object([:])
            case "account/read":
                return .object(["requiresOpenaiAuth": .bool(false)])
            case "account/rateLimits/read":
                return .object([
                    "rateLimits": .object([
                        "planType": .string("pro"),
                        "primary": .object(["usedPercent": .number(5.0), "windowDurationMins": .number(300)]),
                        "secondary": .object(["usedPercent": .number(35.0), "windowDurationMins": .number(10_080)]),
                        "resetCredits": .object([
                            "credits": .array([
                                .object([
                                    "id": .string("cred-app-1"),
                                    "status": .string("available"),
                                    "expiresAt": .number(Double(validEarly)),
                                ]),
                                .object([
                                    "id": .string("cred-app-used"),
                                    "status": .string("redeemed"),
                                    "expiresAt": .number(Double(validEarly - 10)),
                                ]),
                            ]),
                        ]),
                    ]),
                ])
            case "account/rateLimitResetCredit/consume":
                outcomeState.recordParams(params)
                return .object(["outcome": .string(outcomeState.getOutcome())])
            default:
                return .null
            }
        }
        let rpcAdapter = CodexAdapter(
            transport: rpcTransport,
            httpTransport: MockHTTPTransport { _ in HTTPResponse(statusCode: 200, body: Data(#"{"plan_type":"pro"}"#.utf8)) },
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            customBinaryPath: stubBin.path,
            clock: { now }
        )

        let rpcSnap = try await rpcAdapter.fetchQuota(for: account)
        #expect(rpcSnap.resetCredits?.availableCount == 1)
        #expect(rpcSnap.resetCredits?.nextCreditID == "cred-app-1")

        // Secondary window is 35% (>= 20%) even though primary is 5%, so Gate 4 passes!
        // First attempt returns "nothingToReset" -> consumed == false and NOT permanently marked consumed.
        let rNothing = try await rpcAdapter.consumeResetCreditIfEligible(
            for: account,
            snapshot: rpcSnap,
            autoConsumeEnabled: true,
            now: now
        )
        #expect(rNothing.consumed == false)
        #expect(rNothing.skipReason == "nothing_to_reset")
        let expectedKey = CodexAdapter.resetCreditIdempotencyKey(
            accountID: account.id,
            expiresAt: Date(timeIntervalSince1970: TimeInterval(validEarly))
        )
        #expect(outcomeState.getParams()?["creditId"] == .string("cred-app-1"))
        #expect(outcomeState.getParams()?["idempotencyKey"] == .string(expectedKey))

        // Retry with "reset" succeeds and marks idempotency key.
        outcomeState.setOutcome("reset")
        let rReset = try await rpcAdapter.consumeResetCreditIfEligible(
            for: account,
            snapshot: rpcSnap,
            autoConsumeEnabled: true,
            now: now
        )
        #expect(rReset.consumed == true)
        #expect(rReset.updatedSnapshot != nil)

        // Subsequent call with same key is idempotently skipped.
        let rDup = try await rpcAdapter.consumeResetCreditIfEligible(
            for: account,
            snapshot: rpcSnap,
            autoConsumeEnabled: true,
            now: now
        )
        #expect(rDup.consumed == false)
        #expect(rDup.skipReason == "already_consumed")

        // "alreadyRedeemed" on a different credit expiry counts as consumed and marks idempotency key.
        let otherExpirySnap = QuotaSnapshot(
            accountID: account.id,
            provider: .codex,
            fetchedAt: now,
            primaryWindow: QuotaWindow(utilization: 0.05),
            secondaryWindow: QuotaWindow(utilization: 0.40),
            resetCredits: ResetCreditsInfo(
                availableCount: 1,
                expiresAt: Date(timeIntervalSince1970: TimeInterval(validLate)),
                autoConsumeEligible: true,
                nextCreditID: "cred-app-2"
            ),
            source: .codexAppServer
        )
        outcomeState.setOutcome("alreadyRedeemed")
        let rAlready = try await rpcAdapter.consumeResetCreditIfEligible(
            for: account,
            snapshot: otherExpirySnap,
            autoConsumeEnabled: true,
            now: now
        )
        #expect(rAlready.consumed == true)
    }

    @Test("Round 2 window normalization: weekly-only, swapped 7d/5h, reset_at <= 0, app-server codex preference, and dual Spark buckets")
    func round2WindowNormalizationAndSparkDualBuckets() async throws {
        let root = try makeSandboxRoot("r2-windows")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna"))
        let home = root.appendingPathComponent("home")
        let stubBin = root.appendingPathComponent("bin/codex")
        try createExecutableStub(at: stubBin)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let account = makeCodexAccount(
            id: "codex-win",
            accountID: "acct-win",
            email: "win@example.test",
            userID: "user-win",
            expiresAt: now.addingTimeInterval(3600)
        )
        let accessJWT = makeSyntheticJWT(email: "win@example.test", sub: "user-win", accountID: "acct-win", planType: "free", exp: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(
            .codex(CodexAuthCredentials(idToken: accessJWT, accessToken: accessJWT, refreshToken: "rt-win", accountID: "acct-win", userID: "user-win")),
            slotID: account.credentialSlotID
        )

        // 1. Weekly-only window + reset_at <= 0 + dual Spark (5h + 7d) buckets.
        let weeklyOnlyBody = """
        {
          "plan_type": "free",
          "rate_limit": {
            "primary_window": null,
            "secondary_window": {
              "used_percent": 65,
              "limit_window_seconds": 604800,
              "reset_at": 0
            }
          },
          "additional_rate_limits": [
            {
              "metered_feature": "codex_spark",
              "limit_name": "Codex Spark",
              "rate_limit": {
                "primary_window": { "used_percent": 40, "limit_window_seconds": 18000, "reset_at": 1800010000 },
                "secondary_window": { "used_percent": 80, "limit_window_seconds": 604800, "reset_at": -1 }
              }
            }
          ]
        }
        """
        let http = MockHTTPTransport { req in
            if req.url == CodexAdapterConstants.whamUsageEndpoint {
                return HTTPResponse(statusCode: 200, body: Data(weeklyOnlyBody.utf8))
            }
            return HTTPResponse(statusCode: 404)
        }
        let httpAdapter = CodexAdapter(
            httpTransport: http,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            includeSystemBinaryPaths: false,
            pathEnvironmentProvider: { "" },
            clock: { now }
        )

        let weeklySnap = try await httpAdapter.fetchQuota(for: account)
        #expect(abs(weeklySnap.primaryWindow.usedPercent - 65.0) < 0.01)
        #expect(weeklySnap.primaryWindow.windowSeconds == 604_800)
        #expect(weeklySnap.primaryWindow.resetsAt == nil)
        #expect(weeklySnap.secondaryWindow == nil)
        #expect(weeklySnap.modelBuckets.count == 2)
        #expect(weeklySnap.modelBuckets[0].bucketID == "codex_spark")
        #expect(weeklySnap.modelBuckets[0].window.windowSeconds == 18_000)
        #expect(abs(weeklySnap.modelBuckets[0].window.usedPercent - 40.0) < 0.01)
        #expect(weeklySnap.modelBuckets[1].bucketID == "codex_spark_7d")
        #expect(weeklySnap.modelBuckets[1].window.windowSeconds == 604_800)
        #expect(abs(weeklySnap.modelBuckets[1].window.usedPercent - 80.0) < 0.01)
        #expect(weeklySnap.modelBuckets[1].window.resetsAt == nil)

        // 2. Swapped 7d primary + 5h secondary are normalized to 5h primary + 7d secondary.
        http.setHandler { req in
            if req.url == CodexAdapterConstants.whamUsageEndpoint {
                return HTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":70,"limit_window_seconds":604800},"secondary_window":{"used_percent":25,"limit_window_seconds":18000}}}"#.utf8)
                )
            }
            return HTTPResponse(statusCode: 404)
        }
        let swappedSnap = try await httpAdapter.fetchQuota(for: account)
        #expect(swappedSnap.primaryWindow.windowSeconds == 18_000)
        #expect(abs(swappedSnap.primaryWindow.usedPercent - 25.0) < 0.01)
        #expect(swappedSnap.secondaryWindow?.windowSeconds == 604_800)
        #expect(abs((swappedSnap.secondaryWindow?.usedPercent ?? 0) - 70.0) < 0.01)

        // 3. app-server prefers rateLimitsByLimitId["codex"] over legacy rateLimits.
        let rpcTransport = MockCodexTransport { method, _, _ in
            switch method {
            case "initialize": return .object([:])
            case "account/read": return .object(["requiresOpenaiAuth": .bool(false)])
            case "account/rateLimits/read":
                return .object([
                    "rateLimits": .object([
                        "planType": .string("plus"),
                        "primary": .object(["usedPercent": .number(11.0), "windowDurationMins": .number(300)]),
                    ]),
                    "rateLimitsByLimitId": .object([
                        "codex": .object([
                            "planType": .string("pro"),
                            "primary": .object(["usedPercent": .number(55.0), "windowDurationMins": .number(300)]),
                            "secondary": .object(["usedPercent": .number(22.0), "windowDurationMins": .number(10_080)]),
                        ]),
                    ]),
                ])
            default: return .null
            }
        }
        let rpcAdapter = CodexAdapter(
            transport: rpcTransport,
            httpTransport: MockHTTPTransport { _ in HTTPResponse(statusCode: 200, body: Data(#"{"plan_type":"pro"}"#.utf8)) },
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            customBinaryPath: stubBin.path,
            clock: { now }
        )
        let rpcSnap = try await rpcAdapter.fetchQuota(for: account)
        #expect(abs(rpcSnap.primaryWindow.usedPercent - 55.0) < 0.01)
        #expect(abs((rpcSnap.secondaryWindow?.usedPercent ?? 0) - 22.0) < 0.01)
        #expect(rpcSnap.modelBuckets.isEmpty)
    }

    @Test("Round 2 switch no-op, API-key guard, camelCase auth, CODEX_HOME, identity normalization, and Lite importer fallback")
    func round2SwitchSafetyIdentityCamelCaseCodexHomeAndLiteImporter() async throws {
        let root = try makeSandboxRoot("r2-switch-id")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna"))
        let home = root.appendingPathComponent("home")
        let customCodexHome = root.appendingPathComponent("custom-codex-home")
        let customLiveAuthURL = customCodexHome.appendingPathComponent("auth.json")
        try FileManager.default.createDirectory(at: customCodexHome, withIntermediateDirectories: true)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()

        let acct = makeCodexAccount(
            id: "codex-case",
            accountID: "ACCT-UPPER-1",
            email: "Alice@Example.Test",
            userID: "USER-ALICE",
            expiresAt: now.addingTimeInterval(3600)
        )
        let jwt = makeSyntheticJWT(
            email: "alice@example.test",
            sub: "user-alice",
            accountID: "acct-upper-1",
            planType: "team",
            exp: now.addingTimeInterval(3600)
        )
        try await keychain.writeCredentials(
            .codex(CodexAuthCredentials(
                idToken: jwt,
                accessToken: jwt,
                refreshToken: "rt-case-1",
                accountID: "ACCT-UPPER-1",
                lastRefresh: now,
                userID: "USER-ALICE"
            )),
            slotID: acct.credentialSlotID
        )

        // 1. Refuse to clobber API-key-only live auth.json under CODEX_HOME.
        let apiKeyJSON = Data(#"{"auth_mode":"apikey","OPENAI_API_KEY":"sk-test-only"}"#.utf8)
        try apiKeyJSON.write(to: customLiveAuthURL)
        let codexHomeAdapter = CodexAdapter(
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            codexHomeEnvironmentProvider: { customCodexHome.path },
            clock: { now }
        )
        do {
            _ = try await codexHomeAdapter.performAtomicSwitch(to: acct, knownAccounts: [acct], now: now)
            Issue.record("Expected switchTransactionFailed when live auth.json is API-key-only")
        } catch let err as ProviderAdapterError {
            guard case let .switchTransactionFailed(step, rolledBack, _) = err else {
                Issue.record("Unexpected error: \(err)")
                return
            }
            #expect(step == "api_key_guard")
            #expect(rolledBack == true)
        }
        #expect(try Data(contentsOf: customLiveAuthURL) == apiKeyJSON)

        // 2. Short-circuit no-op switch when live auth.json (including camelCase keys & different case accountID)
        //    already matches target with identical tokens — does NOT write disk or close Codex.app.
        let camelCaseLive = """
        {
          "authMode": "chatgpt",
          "openAIAPIKey": null,
          "lastRefresh": "\(now.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))",
          "tokens": {
            "idToken": "\(jwt)",
            "accessToken": "\(jwt)",
            "refreshToken": "rt-case-1",
            "accountId": "acct-upper-1"
          }
        }
        """
        try Data(camelCaseLive.utf8).write(to: customLiveAuthURL)
        let desktopCtrl = MockDesktopController(running: true)
        let noWriteStore = AtomicFileStore { _ in
            throw AtomicFileStoreError.invalidPath("must-not-write-on-noop")
        }
        let noOpAdapter = CodexAdapter(
            keychain: keychain,
            atomicFileStore: noWriteStore,
            desktopController: desktopCtrl,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            codexHomeEnvironmentProvider: { customCodexHome.path },
            clock: { now },
            restartStrategy: .gracefulRestart
        )
        let noOpRes = try await noOpAdapter.performAtomicSwitch(to: acct, knownAccounts: [acct], now: now)
        #expect(noOpRes.requiresDesktopRestartAdvisory == false)
        #expect(noOpRes.rollbackLiveState == nil)
        #expect(desktopCtrl.counts().terminate == 0)

        // 3. Identity guard: workspace-ID live account NEVER matches an email-only account!
        let emailOnlyAccount = AccountProfile(
            id: AccountID("email-only"),
            provider: .codex,
            label: "Email Only",
            email: "alice@example.test",
            providerAccountID: nil,
            health: .ready
        )
        let obs = try await codexHomeAdapter.observeExternalLiveState(
            expectedActive: emailOnlyAccount,
            knownAccounts: [emailOnlyAccount],
            recordedFingerprints: [:],
            now: now
        )
        if case let .switchedExternally(matchingID, _, _) = obs {
            #expect(matchingID == nil)
        } else {
            Issue.record("Expected workspace-ID live account not to match email-only account, got \(obs)")
        }

        // 4. CodexSwitcherImporter: Lite fallback dir, note > displayName, camelCase auth, and CODEX_HOME.
        let liteDir = home.appendingPathComponent("Library/Application Support/Codex Account Switcher Lite")
        let liteAccountsDir = liteDir.appendingPathComponent("accounts")
        try FileManager.default.createDirectory(at: liteAccountsDir.appendingPathComponent("lite-1"), withIntermediateDirectories: true)
        let liteIndexJSON = """
        {
          "activeAccountID": "lite-1",
          "accounts": [
            {
              "id": "lite-1",
              "note": "Preferred Note Label",
              "displayName": "Fallback Display Name",
              "email": "lite@example.test",
              "accountID": "acct-lite-1"
            }
          ]
        }
        """
        try Data(liteIndexJSON.utf8).write(to: liteDir.appendingPathComponent("accounts.json"))
        let liteJWT = makeSyntheticJWT(email: "lite@example.test", sub: "user-lite", accountID: "acct-lite-1", planType: "plus", exp: now.addingTimeInterval(3600))
        let liteCamelAuth = """
        {
          "authMode": "chatgpt",
          "lastRefresh": "\(now.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))",
          "tokens": {
            "idToken": "\(liteJWT)",
            "accessToken": "\(liteJWT)",
            "refreshToken": "rt-lite-1",
            "accountId": "acct-lite-1"
          }
        }
        """
        try Data(liteCamelAuth.utf8).write(to: liteAccountsDir.appendingPathComponent("lite-1/auth.json"))

        let importer = CodexSwitcherImporter(
            homeDirectory: home,
            codexHomeEnvironmentProvider: { customCodexHome.path }
        )
        let candidates = try await importer.scanCandidates(now: now)
        #expect(candidates.count == 2)
        let liteCand = try #require(candidates.first { $0.profile.providerAccountID?.lowercased() == "acct-lite-1" })
        #expect(liteCand.profile.label == "Preferred Note Label")
        // Live CODEX_HOME auth.json is acct-upper-1, so lite-1's stale active flag is cleared!
        #expect(liteCand.isCurrentlyActiveInSource == false)
        let liveCand = try #require(candidates.first { $0.profile.providerAccountID?.lowercased() == "acct-upper-1" })
        #expect(liveCand.isCurrentlyActiveInSource == true)
    }

    @Test("Isolation probe keeps its own CODEX_HOME and never leaks the host CODEX_HOME / OPENAI_API_KEY into codex app-server")
    func isolationProbeIgnoresHostCodexHomeAndAPIKey() async throws {
        let root = try makeSandboxRoot("isolation-env")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna"))
        let home = root.appendingPathComponent("home")
        let hostCodexHome = root.appendingPathComponent("host-codex-home")
        let stubBin = root.appendingPathComponent("bin/codex")
        try createExecutableStub(at: stubBin)

        // Host CODEX_HOME points at a decoy directory holding an API-key-only auth.json (the classic "sneak" path:
        // a probe inheriting it would bill the host's OPENAI_API_KEY and touch the user's real auth.json).
        try FileManager.default.createDirectory(at: hostCodexHome, withIntermediateDirectories: true)
        let decoyAuthURL = hostCodexHome.appendingPathComponent("auth.json")
        let decoyAuth = Data(#"{"auth_mode":"apikey","OPENAI_API_KEY":"sk-SYNTHETIC_HOST_API_KEY"}"#.utf8)
        try decoyAuth.write(to: decoyAuthURL)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let account = makeCodexAccount(
            id: "codex-isolated",
            accountID: "acct-isolated",
            email: "isolated@example.test",
            userID: "user-isolated",
            expiresAt: now.addingTimeInterval(3600)
        )
        try await keychain.writeCredentials(
            .codex(CodexAuthCredentials(
                accessToken: "at-isolated",
                refreshToken: "rt-isolated",
                accountID: "acct-isolated",
                userID: "user-isolated"
            )),
            slotID: account.credentialSlotID
        )

        final class ProbeAuthCapture: @unchecked Sendable {
            private let lock = NSLock()
            private var authJSON: String?
            func set(_ json: String?) { lock.withLock { authJSON = json } }
            func get() -> String? { lock.withLock { authJSON } }
        }
        let probeAuthCapture = ProbeAuthCapture()
        let transport = MockCodexTransport(
            onOpenProbeDir: { probeDir in
                let authURL = probeDir.appendingPathComponent("auth.json")
                probeAuthCapture.set((try? Data(contentsOf: authURL)).map { String(decoding: $0, as: UTF8.self) })
            }
        ) { method, _, _ in
            switch method {
            case "initialize":
                return .object([:])
            case "account/read":
                return .object(["requiresOpenaiAuth": .bool(false)])
            case "account/rateLimits/read":
                return standardRateLimitsResponse(usedPercent: 20.0)
            default:
                return .null
            }
        }

        let adapter = CodexAdapter(
            transport: transport,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            customBinaryPath: stubBin.path,
            pathEnvironmentProvider: { "/usr/bin:/bin" },
            // Host environment carrying a custom CODEX_HOME: it must only locate the live auth.json, never the probe.
            codexHomeEnvironmentProvider: { hostCodexHome.path },
            clock: { now }
        )

        let snapshot = try await adapter.fetchQuota(for: account)
        #expect(snapshot.source == .codexAppServer)
        #expect(abs(snapshot.primaryWindow.usedPercent - 20.0) < 0.01)

        // The probe ran inside its own ephemeral CODEX_HOME under <caches>/probe-codex, never the host CODEX_HOME.
        let probeDir = try #require(transport.probeDirs().first)
        #expect(probeDir.deletingLastPathComponent().path == paths.codexProbesDirURL.path)
        #expect(probeDir.standardizedFileURL.path != hostCodexHome.standardizedFileURL.path)
        let env = try #require(transport.environments().first)
        #expect(env["CODEX_HOME"] == probeDir.path)
        #expect(env["CODEX_HOME"] != hostCodexHome.path)
        #expect(env["OPENAI_API_KEY"] == nil)

        // auth.json inside the probe belongs to the isolated account; the decoy under the host CODEX_HOME is untouched.
        let probeAuth = try #require(probeAuthCapture.get())
        #expect(probeAuth.contains("rt-isolated"))
        #expect(!probeAuth.contains("sk-SYNTHETIC_HOST_API_KEY"))
        #expect(try Data(contentsOf: decoyAuthURL) == decoyAuth)
        #expect(!FileManager.default.fileExists(atPath: probeDir.path))
    }

    @Test("Direct /wham/usage transient network error fails fast as .transientNetwork without spawning a codex app-server probe, even though a codex binary resolves")
    func whamTransientNetworkFailsFastWithoutAppServerSpawn() async throws {
        let root = try makeSandboxRoot("wham-transient")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna"))
        let home = root.appendingPathComponent("home")
        let stubBin = root.appendingPathComponent("bin/codex")
        let spawnMarker = root.appendingPathComponent("codex-app-server-spawned.marker")
        // Executable stub that leaves a marker file behind whenever a codex app-server subprocess is actually spawned.
        try createExecutableStub(at: stubBin, contents: "#!/bin/sh\n: > \"\(spawnMarker.path)\"\nexit 0\n")

        let clock = VirtualClock()
        let now = clock.now()
        let exp = now.addingTimeInterval(3600)
        let keychain = InMemoryKeychainStore()
        let account = makeCodexAccount(
            id: "codex-wham-transient",
            accountID: "acct-wham-transient",
            email: "wham-transient@example.test",
            userID: "user-wham-transient",
            expiresAt: exp
        )
        try await keychain.writeCredentials(
            .codex(CodexAuthCredentials(
                authMode: "chatgpt",
                accessToken: makeSyntheticJWT(
                    email: "wham-transient@example.test", sub: "user-wham-transient",
                    accountID: "acct-wham-transient", planType: "plus", exp: exp
                ),
                refreshToken: "rt-wham-transient",
                accountID: "acct-wham-transient",
                lastRefresh: now,
                userID: "user-wham-transient"
            )),
            slotID: account.credentialSlotID
        )

        let http = MockHTTPTransport { request in
            if request.url == CodexAdapterConstants.whamUsageEndpoint {
                throw ProviderAdapterError.transientNetwork(message: "SYNTHETIC_OFFLINE: connection reset by peer")
            }
            return HTTPResponse(statusCode: 500)
        }
        // Default (live) transport + resolvable binary => a fallback would REALLY spawn the stub; no mock in the way.
        let adapter = CodexAdapter(
            httpTransport: http,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            customBinaryPath: stubBin.path,
            includeSystemBinaryPaths: false,
            pathEnvironmentProvider: { "" },
            clock: { clock.now() }
        )
        #expect(try await adapter.resolveCodexBinary() == stubBin.path)

        do {
            _ = try await adapter.fetchQuota(for: account)
            Issue.record("Expected .transientNetwork to propagate from direct /wham/usage")
        } catch let err as ProviderAdapterError {
            guard case .transientNetwork = err else { Issue.record("Unexpected error: \(err)"); return }
        }

        // Exactly one HTTP request (the failed /wham/usage), and the codex binary was never executed.
        #expect(http.requestCount == 1)
        #expect(http.requests().first?.url == CodexAdapterConstants.whamUsageEndpoint)
        #expect(!FileManager.default.fileExists(atPath: spawnMarker.path))
    }

    @Test("\"go\" plan tier maps to SubscriptionTier.go on both the direct /wham/usage and the app-server rateLimits path")
    func goPlanTierMapsToSubscriptionTierGo() async throws {
        let root = try makeSandboxRoot("go-tier")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna"))
        let home = root.appendingPathComponent("home")
        let stubBin = root.appendingPathComponent("bin/codex")
        try createExecutableStub(at: stubBin)
        let clock = VirtualClock()
        let now = clock.now()
        let exp = now.addingTimeInterval(3600)
        let keychain = InMemoryKeychainStore()
        // makeCodexAccount defaults to subscriptionTier .plus: an unmapped "go" would silently fall back to .plus.
        let account = makeCodexAccount(
            id: "codex-go", accountID: "acct-go", email: "go@example.test", userID: "user-go", expiresAt: exp
        )
        #expect(account.subscriptionTier == .plus)
        try await keychain.writeCredentials(
            .codex(CodexAuthCredentials(
                authMode: "chatgpt",
                accessToken: makeSyntheticJWT(email: "go@example.test", sub: "user-go", accountID: "acct-go", planType: "go", exp: exp),
                refreshToken: "rt-go",
                accountID: "acct-go",
                lastRefresh: now,
                userID: "user-go"
            )),
            slotID: account.credentialSlotID
        )

        // 1. Direct /wham/usage path: plan_type "go" -> .go (rawTier preserved).
        let whamHTTP = MockHTTPTransport { request in
            if request.url == CodexAdapterConstants.whamUsageEndpoint {
                return HTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"plan_type":"go","rate_limit":{"primary_window":{"used_percent":21,"limit_window_seconds":18000}}}"#.utf8)
                )
            }
            return HTTPResponse(statusCode: 404)
        }
        let whamAdapter = CodexAdapter(
            httpTransport: whamHTTP,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            includeSystemBinaryPaths: false,
            pathEnvironmentProvider: { "" },
            clock: { clock.now() }
        )
        let whamSnapshot = try await whamAdapter.fetchQuota(for: account)
        #expect(whamSnapshot.source == .codexWhamHTTP)
        #expect(whamSnapshot.tier == .go)
        #expect(whamSnapshot.rawTier == "go")

        // 2. App-server path: rateLimits.planType "go" -> .go while the subscriptions endpoint is unavailable (non-fatal).
        let transport = MockCodexTransport { method, _, _ in
            switch method {
            case "initialize":
                return .object([:])
            case "account/read":
                return .object(["requiresOpenaiAuth": .bool(false)])
            case "account/rateLimits/read":
                return .object([
                    "rateLimits": .object([
                        "planType": .string("go"),
                        "primary": .object([
                            "usedPercent": .number(30.0),
                            "windowDurationMins": .number(300),
                        ]),
                    ]),
                ])
            default:
                return .null
            }
        }
        let appServerHTTP = MockHTTPTransport { _ in HTTPResponse(statusCode: 404) }
        let appServerAdapter = CodexAdapter(
            transport: transport,
            httpTransport: appServerHTTP,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            customBinaryPath: stubBin.path,
            pathEnvironmentProvider: { "/usr/bin:/bin" },
            clock: { clock.now() }
        )
        let appServerSnapshot = try await appServerAdapter.fetchQuota(for: account)
        #expect(appServerSnapshot.source == .codexAppServer)
        #expect(appServerSnapshot.tier == .go)
        #expect(appServerSnapshot.rawTier == "go")
    }
}

// MARK: - Wave 1 Regressions: Shim Binary Resolution, /wham/usage 403 Fallback & Captive Portal

/// Minimal NDJSON JSON-RPC 2.0 stand-in for `codex app-server`: records that it was really spawned, answers
/// `initialize`, `account/read` and `account/rateLimits/read` while echoing each request `id`, and exits on EOF.
private func makeMockCodexAppServerScript(spawnMarkerURL: URL, primaryUsedPercent: Int) -> String {
    #"""
    #!/usr/bin/python3 -u
    import json, pathlib, sys
    pathlib.Path(\#(String(reflecting: spawnMarkerURL.path))).write_text("spawned\n", encoding="utf-8")
    for raw in sys.stdin:
        raw = raw.strip()
        if not raw:
            continue
        msg = json.loads(raw)
        if "id" not in msg:
            continue
        req_id = int(msg["id"]) if isinstance(msg["id"], (int, float)) else msg["id"]
        method = msg.get("method", "")
        if method == "initialize":
            res = {}
        elif method == "account/read":
            res = {"requiresOpenaiAuth": False, "account": {"type": "chatgpt"}}
        elif method == "account/rateLimits/read":
            res = {
                "rateLimits": {
                    "planType": "pro",
                    "primary": {"usedPercent": \#(primaryUsedPercent), "windowDurationMins": 300},
                    "secondary": {"usedPercent": 12.5, "windowDurationMins": 10080},
                }
            }
        else:
            res = {}
        sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": req_id, "result": res}) + "\n")
        sys.stdout.flush()
    """#
}

@Suite("CodexAdapter Wave 1 regressions: shim resolution, /wham/usage 403 fallback and captive portal")
struct CodexWave1RegressionTests {
    private static let minimalGUIPATH = "/usr/bin:/bin:/usr/sbin:/sbin"

    private func seedChatGPTAccount(
        _ keychain: InMemoryKeychainStore,
        id: String,
        email: String,
        accountID: String,
        now: Date,
        accessTokenExpiresAt: Date? = nil
    ) async throws -> AccountProfile {
        let accessTokenExpiry = accessTokenExpiresAt ?? now.addingTimeInterval(3600)
        let account = makeCodexAccount(
            id: id,
            accountID: accountID,
            email: email,
            userID: "user-\(accountID)",
            expiresAt: accessTokenExpiry
        )
        try await keychain.writeCredentials(
            .codex(CodexAuthCredentials(
                authMode: "chatgpt",
                accessToken: makeSyntheticJWT(
                    email: email,
                    sub: "user-\(accountID)",
                    accountID: accountID,
                    planType: "plus",
                    exp: accessTokenExpiry
                ),
                refreshToken: "rt-\(accountID)",
                accountID: accountID,
                lastRefresh: now,
                userID: "user-\(accountID)"
            )),
            slotID: account.credentialSlotID
        )
        return account
    }

    @Test("Binary resolution finds codex under mise / asdf / fnm / pnpm / nodenv / proto shim directories even when the minimal GUI PATH lacks them")
    func shimDirectoryBinaryResolutionWithoutPATH() async throws {
        let root = try makeSandboxRoot("shims")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna", isDirectory: true))

        // In candidate order (see buildBinaryCandidatePaths).
        let shimDirectories = [
            ".local/share/mise/shims",
            ".asdf/shims",
            ".local/share/fnm/aliases/default/bin",
            "Library/Application Support/fnm/aliases/default/bin",
            "Library/pnpm",
            ".local/share/pnpm",
            ".nodenv/shims",
            ".proto/shims",
        ]

        // 1. Each shim directory alone resolves from an otherwise empty home with a minimal GUI PATH.
        for (index, directory) in shimDirectories.enumerated() {
            let home = root.appendingPathComponent("home-\(index)", isDirectory: true)
            let stub = home.appendingPathComponent(directory, isDirectory: true).appendingPathComponent("codex", isDirectory: false)
            try createExecutableStub(at: stub)
            let adapter = CodexAdapter(
                keychain: InMemoryKeychainStore(),
                paths: paths,
                logger: TurnaLogger(logFileURL: nil),
                homeDirectory: home,
                includeSystemBinaryPaths: false,
                pathEnvironmentProvider: { Self.minimalGUIPATH }
            )
            #expect(try await adapter.resolveCodexBinary() == stub.path)
        }

        // 2. Documented priority: mise wins over the other shims, and every whitelisted shim wins over the PATH fallback.
        let allHome = root.appendingPathComponent("home-all", isDirectory: true)
        for directory in shimDirectories {
            try createExecutableStub(at: allHome.appendingPathComponent(directory, isDirectory: true).appendingPathComponent("codex", isDirectory: false))
        }
        let pathBinDir = root.appendingPathComponent("path-bin", isDirectory: true)
        try createExecutableStub(at: pathBinDir.appendingPathComponent("codex", isDirectory: false))
        let allAdapter = CodexAdapter(
            keychain: InMemoryKeychainStore(),
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: allHome,
            includeSystemBinaryPaths: false,
            pathEnvironmentProvider: { "\(Self.minimalGUIPATH):\(pathBinDir.path)" }
        )
        let miseStub = allHome.appendingPathComponent(".local/share/mise/shims", isDirectory: true).appendingPathComponent("codex", isDirectory: false)
        #expect(try await allAdapter.resolveCodexBinary() == miseStub.path)

        // 3. A non-executable file in an earlier shim directory is skipped in favour of the next shim.
        let skipHome = root.appendingPathComponent("home-skip", isDirectory: true)
        let miseNonExecutable = skipHome.appendingPathComponent(".local/share/mise/shims", isDirectory: true).appendingPathComponent("codex", isDirectory: false)
        try FileManager.default.createDirectory(at: miseNonExecutable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not-executable".utf8).write(to: miseNonExecutable)
        let fnmStub = skipHome.appendingPathComponent(".local/share/fnm/aliases/default/bin", isDirectory: true).appendingPathComponent("codex", isDirectory: false)
        try createExecutableStub(at: fnmStub)
        let skipAdapter = CodexAdapter(
            keychain: InMemoryKeychainStore(),
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: skipHome,
            includeSystemBinaryPaths: false,
            pathEnvironmentProvider: { Self.minimalGUIPATH }
        )
        #expect(try await skipAdapter.resolveCodexBinary() == fnmStub.path)

        // 4. Without any shim and without codex on the minimal PATH, resolution still reports binaryNotFound.
        let emptyHome = root.appendingPathComponent("home-empty", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyHome, withIntermediateDirectories: true)
        let emptyAdapter = CodexAdapter(
            keychain: InMemoryKeychainStore(),
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: emptyHome,
            includeSystemBinaryPaths: false,
            pathEnvironmentProvider: { Self.minimalGUIPATH }
        )
        do {
            _ = try await emptyAdapter.resolveCodexBinary()
            Issue.record("Expected binaryNotFound when neither shims nor PATH provide codex")
        } catch let err as ProviderAdapterError {
            guard case .binaryNotFound(name: "codex", _) = err else {
                Issue.record("Unexpected error: \(err)")
                return
            }
        }
    }

    @Test("Direct /wham/usage non-quarantinable HTTP 403 (WAF HTML challenge) falls back to a really-spawned mock codex app-server via the mise shim, and surfaces the 403 when no binary resolves")
    func whamForbiddenFallsBackToAppServerWhenBinaryResolves() async throws {
        let root = try makeSandboxRoot("wham-403-fallback")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna", isDirectory: true))
        let home = root.appendingPathComponent("home", isDirectory: true)
        let spawnMarker = root.appendingPathComponent("codex-app-server-spawned.marker", isDirectory: false)
        // Resolved through the mise shim directory (not on PATH), so the default (live) transport really spawns this script.
        let stubBin = home.appendingPathComponent(".local/share/mise/shims", isDirectory: true).appendingPathComponent("codex", isDirectory: false)
        try createExecutableStub(
            at: stubBin,
            contents: makeMockCodexAppServerScript(spawnMarkerURL: spawnMarker, primaryUsedPercent: 40)
        )

        let clock = VirtualClock()
        let now = clock.now()
        let keychain = InMemoryKeychainStore()
        let account = try await seedChatGPTAccount(keychain, id: "codex-wham-403", email: "wham-403@example.test", accountID: "acct-wham-403", now: now)

        let wafHTML = "<!DOCTYPE html><html><head><title>Attention Required! | Synthetic WAF</title></head><body><h1>Sorry, you have been blocked</h1><p>SYNTHETIC_WAF_CHALLENGE</p></body></html>"
        let http = MockHTTPTransport { request in
            if request.url == CodexAdapterConstants.whamUsageEndpoint {
                return HTTPResponse(statusCode: 403, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(wafHTML.utf8))
            }
            if request.url.path == CodexAdapterConstants.subscriptionsEndpoint.path {
                return HTTPResponse(statusCode: 200, body: Data(#"{"plan_type":"pro"}"#.utf8))
            }
            Issue.record("Unexpected URL: \(request.url)")
            return HTTPResponse(statusCode: 404)
        }
        // Default (live) transport: no mock session factory stands between the adapter and the stub binary.
        let adapter = CodexAdapter(
            httpTransport: http,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            includeSystemBinaryPaths: false,
            pathEnvironmentProvider: { "/usr/bin:/bin" },
            clock: { clock.now() },
            rpcTimeoutSeconds: 30
        )
        #expect(try await adapter.resolveCodexBinary() == stubBin.path)

        let snapshot = try await adapter.fetchQuota(for: account)
        #expect(snapshot.source == .codexAppServer)
        #expect(snapshot.accountID == account.id)
        #expect(abs(snapshot.primaryWindow.usedPercent - 40.0) < 0.01)
        #expect(snapshot.primaryWindow.windowSeconds == 18_000)
        #expect(abs((snapshot.secondaryWindow?.usedPercent ?? 0.0) - 12.5) < 0.01)
        #expect(snapshot.secondaryWindow?.windowSeconds == 604_800)
        #expect(snapshot.tier == .pro)
        #expect(snapshot.rawTier == "pro")
        #expect(snapshot.partialError == nil)
        #expect(FileManager.default.fileExists(atPath: spawnMarker.path))

        // Exactly one /wham/usage attempt (the 403 is not retried) plus one non-fatal subscriptions lookup.
        let requests = http.requests()
        #expect(requests.filter { $0.url == CodexAdapterConstants.whamUsageEndpoint }.count == 1)
        #expect(requests.filter { $0.url.path == CodexAdapterConstants.subscriptionsEndpoint.path }.count == 1)
        #expect(requests.count == 2)

        // Without any resolvable codex binary the underlying non-quarantinable 403 is surfaced as transientNetwork.
        let bareHome = root.appendingPathComponent("bare-home", isDirectory: true)
        try FileManager.default.createDirectory(at: bareHome, withIntermediateDirectories: true)
        let bareAdapter = CodexAdapter(
            httpTransport: http,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: bareHome,
            includeSystemBinaryPaths: false,
            pathEnvironmentProvider: { Self.minimalGUIPATH },
            clock: { clock.now() },
            rpcTimeoutSeconds: 30
        )
        do {
            _ = try await bareAdapter.fetchQuota(for: account)
            Issue.record("Expected transientNetwork when no codex binary resolves behind a /wham/usage 403")
        } catch let err as ProviderAdapterError {
            guard case let .transientNetwork(message) = err else {
                Issue.record("Unexpected error: \(err)")
                return
            }
            #expect(message.contains("HTTP 403"))
        }
        #expect(http.requestCount == 3)
        #expect(http.requests().filter { $0.url == CodexAdapterConstants.whamUsageEndpoint }.count == 2)
        #expect(FileManager.default.fileExists(atPath: spawnMarker.path)) // the earlier fallback really spawned the stub
    }

    @Test("Direct /wham/usage HTTP 403 with token_revoked quarantines as .revoked and never spawns codex app-server even though the mock binary resolves")
    func whamTokenRevokedQuarantinesWithoutSpawningAppServer() async throws {
        let root = try makeSandboxRoot("wham-403-revoked")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna", isDirectory: true))
        let home = root.appendingPathComponent("home", isDirectory: true)
        let spawnMarker = root.appendingPathComponent("codex-app-server-spawned.marker", isDirectory: false)
        let stubBin = home.appendingPathComponent("Library/pnpm", isDirectory: true).appendingPathComponent("codex", isDirectory: false)
        try createExecutableStub(
            at: stubBin,
            contents: makeMockCodexAppServerScript(spawnMarkerURL: spawnMarker, primaryUsedPercent: 10)
        )

        let clock = VirtualClock()
        let now = clock.now()
        let keychain = InMemoryKeychainStore()
        let account = try await seedChatGPTAccount(keychain, id: "codex-wham-revoked", email: "wham-revoked@example.test", accountID: "acct-wham-revoked", now: now)

        // Suspended and revoked 403 bodies are quarantinable: they must short-circuit before any app-server fallback.
        for (index, body) in [
            #"{"detail":"token_revoked","message":"SYNTHETIC refresh token was revoked"}"#,
            #"{"detail":"SYNTHETIC account suspended"}"#,
        ].enumerated() {
            let http = MockHTTPTransport { request in
                if request.url == CodexAdapterConstants.whamUsageEndpoint {
                    return HTTPResponse(statusCode: 403, body: Data(body.utf8))
                }
                Issue.record("Unexpected URL: \(request.url)")
                return HTTPResponse(statusCode: 404)
            }
            let adapter = CodexAdapter(
                httpTransport: http,
                keychain: keychain,
                paths: paths,
                logger: TurnaLogger(logFileURL: nil),
                homeDirectory: home,
                includeSystemBinaryPaths: false,
                pathEnvironmentProvider: { Self.minimalGUIPATH },
                clock: { clock.now() },
                rpcTimeoutSeconds: 30
            )
            #expect(try await adapter.resolveCodexBinary() == stubBin.path)

            let expectedReason: QuarantineReasonCode = index == 0 ? .revoked : .accountSuspended
            do {
                _ = try await adapter.fetchQuota(for: account)
                Issue.record("Expected quarantinable(\(expectedReason.rawValue)) for a /wham/usage 403")
            } catch let err as ProviderAdapterError {
                guard case let .quarantinable(reason, _) = err else {
                    Issue.record("Unexpected error: \(err)")
                    continue
                }
                #expect(reason == expectedReason)
            }
            #expect(http.requestCount == 1)
            #expect(http.requests().first?.url == CodexAdapterConstants.whamUsageEndpoint)
            #expect(!FileManager.default.fileExists(atPath: spawnMarker.path))
        }
    }

    @Test("Direct /wham/usage and OAuth refresh returning 200 text/html (captive portal) map to transientNetwork instead of invalidResponse, without spawning codex app-server")
    func whamCaptivePortalHTMLIsTransientNetwork() async throws {
        let root = try makeSandboxRoot("wham-captive")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = TurnaPaths.sandbox(rootDirectory: root.appendingPathComponent("turna", isDirectory: true))
        let home = root.appendingPathComponent("home", isDirectory: true)
        let spawnMarker = root.appendingPathComponent("codex-app-server-spawned.marker", isDirectory: false)
        let stubBin = home.appendingPathComponent(".local/bin", isDirectory: true).appendingPathComponent("codex", isDirectory: false)
        try createExecutableStub(
            at: stubBin,
            contents: makeMockCodexAppServerScript(spawnMarkerURL: spawnMarker, primaryUsedPercent: 10)
        )

        let clock = VirtualClock()
        let now = clock.now()
        let keychain = InMemoryKeychainStore()
        let account = try await seedChatGPTAccount(keychain, id: "codex-wham-captive", email: "wham-captive@example.test", accountID: "acct-wham-captive", now: now)
        let expiredAccount = try await seedChatGPTAccount(
            keychain,
            id: "codex-wham-captive-expired",
            email: "wham-captive-expired@example.test",
            accountID: "acct-wham-captive-expired",
            now: now,
            accessTokenExpiresAt: now.addingTimeInterval(-120)
        )

        let html = "<!DOCTYPE html><html><head><title>Captive Portal</title></head><body>Sign in to the network.</body></html>"
        let variants: [(name: String, response: HTTPResponse)] = [
            ("text/html Content-Type", HTTPResponse(statusCode: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(html.utf8))),
            ("application/xhtml+xml Content-Type", HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/xhtml+xml"], body: Data(html.utf8))),
            ("no Content-Type, sniffed body", HTTPResponse(statusCode: 200, body: Data(html.utf8))),
            ("BOM + leading whitespace before <!doctype html>", HTTPResponse(statusCode: 200, body: Data("\u{FEFF}  \n<!DOCTYPE html><html></html>".utf8))),
            ("valid JSON mislabeled as text/html", HTTPResponse(statusCode: 200, headers: ["Content-Type": "text/html"], body: Data(#"{"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":10,"limit_window_seconds":18000}}}"#.utf8))),
        ]
        // Default (live) transport + resolvable binary => a fallback would REALLY spawn the stub; transientNetwork never does.
        let http = MockHTTPTransport { _ in HTTPResponse(statusCode: 500) }
        let adapter = CodexAdapter(
            httpTransport: http,
            keychain: keychain,
            paths: paths,
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: home,
            includeSystemBinaryPaths: false,
            pathEnvironmentProvider: { Self.minimalGUIPATH },
            clock: { clock.now() },
            rpcTimeoutSeconds: 30
        )
        #expect(try await adapter.resolveCodexBinary() == stubBin.path)

        var expectedRequestCount = 0
        for variant in variants {
            http.setHandler { _ in variant.response }
            do {
                _ = try await adapter.fetchQuota(for: account)
                Issue.record("[\(variant.name)] Expected transientNetwork")
            } catch let err as ProviderAdapterError {
                guard case let .transientNetwork(message) = err else {
                    Issue.record("[\(variant.name)] Unexpected error: \(err)")
                    continue
                }
                #expect(message.contains("HTML"))
                #expect(message.contains("captive portal"))
            }
            expectedRequestCount += 1
            #expect(http.requestCount == expectedRequestCount)
            #expect(http.requests().last?.url == CodexAdapterConstants.whamUsageEndpoint)
        }

        // OAuth refresh behind the same captive portal (expired access token => pre-refresh hits the token endpoint).
        http.setHandler { request in
            #expect(request.url == CodexAdapterConstants.oauthTokenEndpoint)
            return HTTPResponse(statusCode: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(html.utf8))
        }
        do {
            _ = try await adapter.fetchQuota(for: expiredAccount)
            Issue.record("Expected transientNetwork for a captive-portal OAuth token endpoint")
        } catch let err as ProviderAdapterError {
            guard case let .transientNetwork(message) = err else {
                Issue.record("Unexpected error: \(err)")
                return
            }
            #expect(message.contains("HTML"))
            #expect(message.contains("captive portal"))
        }
        #expect(http.requests().last?.url == CodexAdapterConstants.oauthTokenEndpoint)
        // The expired vault token was not replaced by the HTML response.
        guard case let .codex(storedAfterRefresh)? = try await keychain.readCredentials(slotID: expiredAccount.credentialSlotID) else {
            Issue.record("Expected the vault credential to survive the captive-portal refresh")
            return
        }
        #expect(storedAfterRefresh.refreshToken == "rt-acct-wham-captive-expired")
        // The expired access token is byte-identical to the seeded synthetic JWT: nothing from the HTML page was stored.
        #expect(storedAfterRefresh.accessToken == makeSyntheticJWT(
            email: "wham-captive-expired@example.test",
            sub: "user-acct-wham-captive-expired",
            accountID: "acct-wham-captive-expired",
            planType: "plus",
            exp: now.addingTimeInterval(-120)
        ))

        // transientNetwork never triggers the app-server fallback, even though the stub binary resolves.
        #expect(!FileManager.default.fileExists(atPath: spawnMarker.path))
    }
}
