import Darwin
import Foundation
import Testing
import TurnaCore

// MARK: - Deterministic Test Doubles

private final class VirtualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date) { self.current = initial }
    func now() -> Date { lock.withLock { current } }
    func advance(by seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

private final class FallbackModeBox: @unchecked Sendable {
    enum Mode: Sendable { case healthy, primaryDown, primaryAndSandboxDown, daily429, both429, return403, return401Once }
    private let lock = NSLock()
    private var mode: Mode = .healthy

    func current() -> Mode { lock.withLock { mode } }
    func set(_ newMode: Mode) { lock.withLock { mode = newMode } }
}

private actor MockHTTPTransport: HTTPTransport {
    typealias Handler = @Sendable (HTTPRequest, Int) async throws -> HTTPResponse
    private let handler: Handler
    private var recorded: [HTTPRequest] = []

    init(handler: @escaping Handler) { self.handler = handler }
    func requests() -> [HTTPRequest] { recorded }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let index = recorded.count
        recorded.append(request)
        return try await handler(request, index)
    }
}

private actor MockAgySubprocessRunner: SubprocessRunning {
    private var keychainItems: [String: Data]
    private var psOutput: String
    private var failFindPasswordExitCode: Int32?
    private var failAddPasswordOnCallNumbers: Set<Int> = []
    private var failDeleteAccounts: Set<String> = []
    private var addPasswordCallCount: Int = 0
    private var recorded: [SubprocessRequest] = []

    init(
        initialKeychain: [String: Data] = [:],
        psOutput: String = "",
        failFindPasswordExitCode: Int32? = nil
    ) {
        self.keychainItems = initialKeychain
        self.psOutput = psOutput
        self.failFindPasswordExitCode = failFindPasswordExitCode
    }

    func setFailFindPasswordExitCode(_ code: Int32?) {
        failFindPasswordExitCode = code
    }

    func setPSOutput(_ output: String) {
        psOutput = output
    }

    func setFailAddPasswordOnCallNumbers(_ calls: Set<Int>) {
        failAddPasswordOnCallNumbers = calls
    }

    func setFailDeleteAccounts(_ accounts: Set<String>) {
        failDeleteAccounts = accounts
    }

    func currentAddPasswordCallCount() -> Int {
        addPasswordCallCount
    }

    func setKeychainValue(_ data: Data?, service: String, account: String) {
        let key = "\(service)::\(account)"
        if let data {
            keychainItems[key] = data
        } else {
            keychainItems.removeValue(forKey: key)
        }
    }

    func keychainValue(service: String, account: String) -> Data? { keychainItems["\(service)::\(account)"] }
    func requests() -> [SubprocessRequest] { recorded }

    func run(_ request: SubprocessRequest) async throws -> SubprocessResult {
        recorded.append(request)
        if request.executablePath == "/bin/ps" {
            return SubprocessResult(exitCode: 0, stdout: Data(psOutput.utf8))
        }
        guard request.executablePath == "/usr/bin/security", request.arguments == ["-i"] else {
            return SubprocessResult(exitCode: 127, stderr: Data("unexpected executable".utf8))
        }

        let line = String(decoding: request.stdinData ?? Data(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let key = "\(Self.quotedFlag("-s", in: line) ?? "")::\(Self.quotedFlag("-a", in: line) ?? "")"

        if line.hasPrefix("find-generic-password") {
            if let failCode = failFindPasswordExitCode {
                return SubprocessResult(exitCode: failCode, stderr: Data("User interaction is not allowed.".utf8))
            }
            if let data = keychainItems[key] {
                return SubprocessResult(exitCode: 0, stdout: data + Data([0x0A]))
            }
            return SubprocessResult(exitCode: 44, stderr: Data("The specified item could not be found in the keychain.".utf8))
        }
        if line.hasPrefix("delete-generic-password") {
            if failDeleteAccounts.contains(Self.quotedFlag("-a", in: line) ?? "") {
                return SubprocessResult(exitCode: 50, stderr: Data("injected delete-generic-password failure".utf8))
            }
            keychainItems.removeValue(forKey: key)
            return SubprocessResult(exitCode: 0)
        }
        if line.hasPrefix("add-generic-password") {
            addPasswordCallCount += 1
            if failAddPasswordOnCallNumbers.contains(addPasswordCallCount) {
                return SubprocessResult(exitCode: 50, stderr: Data("injected add-generic-password failure".utf8))
            }
            if let hex = Self.quotedFlag("-X", in: line),
               let decoded = Self.hexDecode(hex)
            {
                keychainItems[key] = decoded
                return SubprocessResult(exitCode: 0)
            }
            if let plain = Self.quotedFlag("-w", in: line) {
                keychainItems[key] = Data(plain.utf8)
                return SubprocessResult(exitCode: 0)
            }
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

    private static func hexDecode(_ hex: String) -> Data? {
        let bytes = Array(hex.utf8)
        guard bytes.count >= 2, bytes.count.isMultiple(of: 2) else { return nil }
        var out = Data()
        out.reserveCapacity(bytes.count / 2)
        for i in stride(from: 0, to: bytes.count, by: 2) {
            guard let hi = nibble(bytes[i]), let lo = nibble(bytes[i + 1]) else { return nil }
            out.append((hi << 4) | lo)
        }
        return out
    }

    private static func nibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x61...0x66: return byte - 0x61 + 10
        case 0x41...0x46: return byte - 0x41 + 10
        default: return nil
        }
    }
}

private enum SyntheticSwitchError: Error, Sendable { case injectedMidStepFailure }

// MARK: - Synthetic Fixture Builders

private func makeSandboxRoot() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("turna-agy-tests-\(UUID().uuidString.lowercased())", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func makeSyntheticClientProvider() -> InMemoryAntigravityOAuthClientProvider {
    InMemoryAntigravityOAuthClientProvider([
        AntigravityOAuthClientConfig(clientKey: .enterprise, clientID: "SYNTHETIC_ENTERPRISE_CLIENT_ID", clientSecret: "SYNTHETIC_ENTERPRISE_CLIENT_SECRET"),
        AntigravityOAuthClientConfig(clientKey: .gcp, clientID: "SYNTHETIC_GCP_CLIENT_ID", clientSecret: "SYNTHETIC_GCP_CLIENT_SECRET"),
    ])
}

private func makeProfile(
    id: String,
    email: String,
    clientKey: AntigravityOAuthClientKey?,
    deviceProfile: AntigravityDeviceProfile? = nil,
    expiresAt: Date? = nil
) -> AccountProfile {
    AccountProfile(id: AccountID(id), provider: .antigravity, label: email, email: email, oauthClientKey: clientKey, tokenExpiresAt: expiresAt, deviceProfile: deviceProfile)
}

private func jsonData(_ object: Any) throws -> Data {
    try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
}

private func decodeGoKeyringBase64JSON(_ data: Data) throws -> [String: Any] {
    let raw = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    let prefix = "go-keyring-base64:"
    #expect(raw.hasPrefix(prefix))
    let b64 = String(raw.dropFirst(prefix.count))
    let decoded = try #require(Data(base64Encoded: b64))
    let jsonObj = try JSONSerialization.jsonObject(with: decoded)
    return try #require(jsonObj as? [String: Any])
}

private func encodeGoKeyringBase64JSON(_ object: Any) throws -> Data {
    let rawJSON = try jsonData(object)
    return Data(("go-keyring-base64:" + rawJSON.base64EncodedString()).utf8)
}

private func makeSignedTestJWT(email: String? = nil, sub: String? = nil, name: String? = nil) throws -> String {
    var payload: [String: Any] = [:]
    if let email { payload["email"] = email }
    if let sub { payload["sub"] = sub }
    if let name { payload["name"] = name }
    let payloadData = try jsonData(payload)
    let payloadB64 = payloadData.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    return "eyJhbGciOiJSUzI1NiJ9.\(payloadB64).SYNTHETIC_SIG"
}

// MARK: - Test Suite

@Suite("AntigravityAdapter and AntigravityToolsImporter")
struct AntigravityAdapterTests {
    @Test("Strict oauthClientKey binding quarantines unauthorized_client without cross-client retry")
    func strictOAuthClientBindingNoCrossRetry() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let transport = MockHTTPTransport { _, _ in
            HTTPResponse(statusCode: 400, body: Data(#"{"error":"unauthorized_client","error_description":"Client mismatch"}"#.utf8))
        }
        let adapter = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root),
            keychainStore: keychain,
            httpTransport: transport,
            oauthClientProvider: makeSyntheticClientProvider(),
            subprocessRunner: MockAgySubprocessRunner(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        let entAccount = makeProfile(id: "agy-ent-1", email: "alice@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(120))
        try await keychain.writeCredentials(
            .antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_OLD_ACCESS", refreshToken: "SYNTHETIC_REFRESH_ENT", expiresAt: now.addingTimeInterval(120), oauthClientKey: "antigravity_enterprise")),
            slotID: entAccount.credentialSlotID
        )

        do {
            _ = try await adapter.refreshCredentialsIfNeeded(for: entAccount, isActive: false, force: false, now: now)
            Issue.record("Expected quarantinable(.oauthClientMismatch)")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, _) = error else { Issue.record("Unexpected error: \(error)"); return }
            #expect(reason == .oauthClientMismatch)
        }

        let sent = await transport.requests()
        #expect(sent.count == 1)
        let body = String(decoding: sent[0].body ?? Data(), as: UTF8.self)
        #expect(body.contains("SYNTHETIC_ENTERPRISE_CLIENT_ID"))
        #expect(!body.contains("SYNTHETIC_GCP_CLIENT_ID"))

        let unbound = makeProfile(id: "agy-unbound", email: "unbound@example.test", clientKey: nil)
        do {
            _ = try await adapter.refreshCredentialsIfNeeded(for: unbound, isActive: false, force: false, now: now)
            Issue.record("Expected quarantinable(.oauthClientMismatch) for unbound account")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, _) = error else { Issue.record("Unexpected error: \(error)"); return }
            #expect(reason == .oauthClientMismatch)
        }
        let finalSent = await transport.requests()
        #expect(finalSent.count == 1)
    }

    @Test("Hub User-Agent probing and cloudaicompanionProject string and object parsing")
    func hubUserAgentAndProjectFormats() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let versionURL = env.agyMetadataSearchPaths[0]
        try FileManager.default.createDirectory(at: versionURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Unpaired version without changelist MUST NOT splice with defaultHubChangelist.
        try Data(#"{"vscodeVersion":"1.99.3","antigravityVersion":"2.4.1"}"#.utf8).write(to: versionURL)
        #expect(AntigravityAdapter.probeHubUserAgent(searchPaths: [versionURL]) == AntigravityProtocolConstants.defaultHubUserAgent)

        // Non-2.x version or invalid changelist length MUST NOT be used.
        try Data(#"{"antigravityVersion":"1.99.3","changelist":"1026637999"}"#.utf8).write(to: versionURL)
        #expect(AntigravityAdapter.probeHubUserAgent(searchPaths: [versionURL]) == AntigravityProtocolConstants.defaultHubUserAgent)
        try Data(#"{"antigravityVersion":"2.4.1","changelist":"12345"}"#.utf8).write(to: versionURL)
        #expect(AntigravityAdapter.probeHubUserAgent(searchPaths: [versionURL]) == AntigravityProtocolConstants.defaultHubUserAgent)

        // Paired 2.x version AND 8-12 digit changelist extracted together IS used.
        try Data(#"{"vscodeVersion":"1.99.3","antigravityVersion":"2.35.1","changelist":"1027000123"}"#.utf8).write(to: versionURL)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let transport = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                if (request.headers["Authorization"] ?? "").contains("TOKEN_STR") {
                    return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-str-001","currentTier":{"id":"standard-tier","name":"Standard"}}"#.utf8))
                }
                return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":{"id":"proj-obj-002"},"paidTier":{"id":"ultra-tier","name":"Ultra"}}"#.utf8))
            }
            if request.url.path.contains("retrieveUserQuotaSummary") {
                return HTTPResponse(statusCode: 200, body: Data("{}".utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(#"{"models":{"gemini-pro":{"displayName":"Gemini Pro","quotaInfo":{"remainingFraction":0.75,"resetTime":"2026-12-06T12:00:00Z"}},"claude-sonnet":{"displayName":"Claude Sonnet","quotaInfo":{"remainingFraction":0.40,"resetTime":"2026-12-06T10:00:00Z"}},"internal-debug":{"isInternal":true,"quotaInfo":{"remainingFraction":0.01}}}}"#.utf8))
        }

        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            httpTransport: transport,
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        let acctA = makeProfile(id: "agy-a", email: "a@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(3600))
        let acctB = makeProfile(id: "agy-b", email: "b@example.test", clientKey: .gcp, expiresAt: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(.antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_TOKEN_STR", refreshToken: "SYNTHETIC_R1", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_enterprise")), slotID: acctA.credentialSlotID)
        try await keychain.writeCredentials(.antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_TOKEN_OBJ", refreshToken: "SYNTHETIC_R2", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_gcp")), slotID: acctB.credentialSlotID)

        let snapA = try await adapter.fetchQuota(for: acctA)
        #expect(snapA.tier == .enterprise)
        #expect(snapA.source == .cloudcodeModels)
        #expect(snapA.modelBuckets.count == 2)
        // Top-level primaryWindow anchors on the Gemini pool first while poolQuotas retains both pools.
        #expect(abs(snapA.primaryWindow.remainingFraction - 0.75) < 1e-6)
        #expect(snapA.poolQuotas.map(\.kind) == [.gemini, .thirdParty])
        #expect(abs(snapA.poolQuotas[0].primaryWindow.remainingFraction - 0.75) < 1e-6)
        #expect(abs(snapA.poolQuotas[1].primaryWindow.remainingFraction - 0.40) < 1e-6)

        let snapB = try await adapter.fetchQuota(for: acctB)
        #expect(snapB.tier == .ultra)

        let requests = await transport.requests()
        let expectedProbedUA = "antigravity/hub/2.35.1 (aidev_client; os_type=darwin; arch=\(AntigravityProtocolConstants.hubArch); cl=1027000123)"
        #expect(requests.allSatisfy { $0.headers["User-Agent"] == expectedProbedUA })
        let loadCodeAssistBodies = requests.filter { $0.url.path.contains("loadCodeAssist") }.map { String(decoding: $0.body ?? Data(), as: UTF8.self) }
        #expect(loadCodeAssistBodies.allSatisfy { $0 == #"{"metadata":{"ideType":"ANTIGRAVITY"}}"# })
        let modelsBodies = requests.filter { $0.url.path.contains("fetchAvailableModels") }.map { String(decoding: $0.body ?? Data(), as: UTF8.self) }
        #expect(modelsBodies.contains { $0.contains("proj-str-001") })
        #expect(modelsBodies.contains { $0.contains("proj-obj-002") })
        let expectedDefaultUA = "antigravity/hub/2.34.0 (aidev_client; os_type=darwin; arch=\(AntigravityProtocolConstants.hubArch); cl=1026637980)"
        #expect(AntigravityAdapter.probeHubUserAgent(searchPaths: []) == expectedDefaultUA)
    }

    @Test("Split endpoints, 429 sandbox fallback, sticky preference, and non-fallback on 401/403")
    func endpointFallbackStickyAndAuthNonFallback() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let clock = VirtualClock(Date(timeIntervalSince1970: 1_800_000_000))
        let keychain = InMemoryKeychainStore()
        let modeBox = FallbackModeBox()

        let transport = MockHTTPTransport { request, _ in
            let host = request.url.host ?? ""
            if request.url == AntigravityProtocolConstants.googleTokenEndpoint {
                return HTTPResponse(statusCode: 200, body: Data(#"{"access_token":"SYNTHETIC_REFRESHED_ACCESS","expires_in":3600,"token_type":"Bearer"}"#.utf8))
            }
            switch modeBox.current() {
            case .primaryDown:
                if host == "daily-cloudcode-pa.googleapis.com" { return HTTPResponse(statusCode: 503) }
            case .primaryAndSandboxDown:
                if host == "daily-cloudcode-pa.googleapis.com" { return HTTPResponse(statusCode: 503) }
                if host == "daily-cloudcode-pa.sandbox.googleapis.com" { return HTTPResponse(statusCode: 502) }
            case .daily429:
                if host == "daily-cloudcode-pa.googleapis.com" { return HTTPResponse(statusCode: 429, headers: ["Retry-After": "15"]) }
            case .both429:
                return HTTPResponse(statusCode: 429, headers: ["Retry-After": "30"])
            case .return403:
                return HTTPResponse(statusCode: 403, body: Data(#"{"error":"forbidden"}"#.utf8))
            case .return401Once:
                if request.headers["Authorization"] == "Bearer SYNTHETIC_STALE_401" { return HTTPResponse(statusCode: 401) }
            case .healthy:
                break
            }
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-fb"}"#.utf8))
            }
            if request.url.path.contains("retrieveUserQuotaSummary") {
                return HTTPResponse(statusCode: 200, body: Data("{}".utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(#"{"models":{"gemini-pro":{"displayName":"Gemini Pro","quotaInfo":{"remainingFraction":0.9}}}}"#.utf8))
        }

        let adapter = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root),
            keychainStore: keychain,
            httpTransport: transport,
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { clock.now() },
            stickyFallbackDuration: 720
        )

        let account = makeProfile(id: "agy-fb", email: "fb@example.test", clientKey: .enterprise, expiresAt: clock.now().addingTimeInterval(3600))
        try await keychain.writeCredentials(.antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_STALE_401", refreshToken: "SYNTHETIC_R", expiresAt: clock.now().addingTimeInterval(3600), oauthClientKey: "antigravity_enterprise")), slotID: account.credentialSlotID)

        // Pass 1: daily (503) -> sandbox (200); 2nd primary failure activates sticky sandbox.
        modeBox.set(.primaryDown)
        _ = try await adapter.fetchQuota(for: account)
        let hostsPass1 = await transport.requests().compactMap(\.url.host)
        #expect(Array(hostsPass1.prefix(2)) == ["daily-cloudcode-pa.googleapis.com", "daily-cloudcode-pa.sandbox.googleapis.com"])
        #expect(hostsPass1.last == "daily-cloudcode-pa.sandbox.googleapis.com")
        #expect(!hostsPass1.contains("cloudcode-pa.googleapis.com"))

        // Pass 2 (within 12m sticky): goes directly to sandbox.
        clock.advance(by: 300)
        let beforePass2 = await transport.requests().count
        _ = try await adapter.fetchQuota(for: account)
        let pass2Hosts = (await transport.requests())[beforePass2...].compactMap(\.url.host)
        #expect(pass2Hosts.allSatisfy { $0 == "daily-cloudcode-pa.sandbox.googleapis.com" })

        // Pass 3 (after 12m expiry): probes daily again and recovers.
        modeBox.set(.healthy)
        clock.advance(by: 500)
        let beforePass3 = await transport.requests().count
        _ = try await adapter.fetchQuota(for: account)
        let pass3Hosts = (await transport.requests())[beforePass3...].compactMap(\.url.host)
        #expect(pass3Hosts.first == "daily-cloudcode-pa.googleapis.com")

        // Split endpoints: when daily AND sandbox are 5xx, loadCodeAssist falls back to prod,
        // while the quota calls (fetchAvailableModels + retrieveUserQuotaSummary) ONLY try [daily, sandbox]
        // and NEVER call prod. Stage 2/3 now run concurrently via `async let`, so each quota call walks
        // daily -> sandbox on its own and the recorded order interleaves: assert on the host multiset only.
        modeBox.set(.primaryAndSandboxDown)
        let beforeSplit = await transport.requests().count
        do {
            _ = try await adapter.fetchQuota(for: account)
            Issue.record("Expected transientNetwork when daily and sandbox are both down for quota calls")
        } catch let error as ProviderAdapterError {
            guard case .transientNetwork = error else { Issue.record("Unexpected error: \(error)"); return }
        }
        let splitReqs = Array((await transport.requests())[beforeSplit...])
        let loadHosts = splitReqs.filter { $0.url.path.contains("loadCodeAssist") }.compactMap(\.url.host)
        let quotaHosts = splitReqs.filter { !$0.url.path.contains("loadCodeAssist") }.compactMap(\.url.host)
        #expect(loadHosts == ["daily-cloudcode-pa.googleapis.com", "daily-cloudcode-pa.sandbox.googleapis.com", "cloudcode-pa.googleapis.com"])
        #expect(Set(quotaHosts) == ["daily-cloudcode-pa.googleapis.com", "daily-cloudcode-pa.sandbox.googleapis.com"])
        #expect(!quotaHosts.contains("cloudcode-pa.googleapis.com"))
        // Both concurrent quota calls still complete their own daily -> sandbox walk (2 attempts per host).
        let quotaHostCounts = Dictionary(quotaHosts.map { ($0, 1) }, uniquingKeysWith: +)
        #expect(quotaHostCounts["daily-cloudcode-pa.googleapis.com"] == 2)
        #expect(quotaHostCounts["daily-cloudcode-pa.sandbox.googleapis.com"] == 2)

        // HTTP 429 on daily falls back to sandbox and succeeds!
        modeBox.set(.daily429)
        let beforeDaily429 = await transport.requests().count
        let recovered429 = try await adapter.fetchQuota(for: account)
        #expect(abs(recovered429.primaryWindow.remainingFraction - 0.9) < 1e-6)
        let daily429Hosts = (await transport.requests())[beforeDaily429...].compactMap(\.url.host)
        #expect(daily429Hosts.contains("daily-cloudcode-pa.googleapis.com"))
        #expect(daily429Hosts.contains("daily-cloudcode-pa.sandbox.googleapis.com"))
        #expect(!daily429Hosts.contains("cloudcode-pa.googleapis.com"))

        // HTTP 429 on both daily AND sandbox throws .rateLimited without hitting prod.
        modeBox.set(.both429)
        let beforeBoth429 = await transport.requests().count
        do {
            _ = try await adapter.fetchQuota(for: account)
            Issue.record("Expected .rateLimited when both daily and sandbox return 429")
        } catch let error as ProviderAdapterError {
            guard case let .rateLimited(retryAfter, _) = error else { Issue.record("Unexpected error: \(error)"); return }
            #expect(retryAfter == 30)
        }
        let both429Hosts = (await transport.requests())[beforeBoth429...].compactMap(\.url.host)
        #expect(both429Hosts == ["daily-cloudcode-pa.googleapis.com", "daily-cloudcode-pa.sandbox.googleapis.com"])

        // HTTP 403 must NOT fall back across endpoints.
        modeBox.set(.return403)
        let before403 = await transport.requests().count
        do {
            _ = try await adapter.fetchQuota(for: account)
            Issue.record("Expected HTTP 403 failure")
        } catch let error as ProviderAdapterError {
            guard case .invalidResponse = error else { Issue.record("Unexpected error: \(error)"); return }
        }
        let hosts403 = (await transport.requests())[before403...].compactMap(\.url.host)
        #expect(hosts403 == ["daily-cloudcode-pa.googleapis.com"])

        // HTTP 401 must NOT fall back; runs single-flight OAuth refresh and retries once.
        modeBox.set(.return401Once)
        let before401 = await transport.requests().count
        let recovered = try await adapter.fetchQuota(for: account)
        #expect(abs(recovered.primaryWindow.remainingFraction - 0.9) < 1e-6)
        let reqs401 = Array((await transport.requests())[before401...])
        #expect(reqs401.contains { $0.url == AntigravityProtocolConstants.googleTokenEndpoint })
        #expect(!reqs401.contains { $0.url.host == "daily-cloudcode-pa.sandbox.googleapis.com" })
    }

    @Test("Cloud Code validation_blocked triggers validationBlocked quarantine")
    func validationBlockedQuarantine() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let transport = MockHTTPTransport { _, _ in
            HTTPResponse(statusCode: 200, body: Data(#"{"ineligibleTiers":[{"reasonCode":"VALIDATION_REQUIRED","validationUrl":"https://example.test/verify"}]}"#.utf8))
        }
        let adapter = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root),
            keychainStore: keychain,
            httpTransport: transport,
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        let account = makeProfile(id: "agy-val", email: "val@example.test", clientKey: .gcp, expiresAt: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(.antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_OK", refreshToken: "SYNTHETIC_R", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_gcp")), slotID: account.credentialSlotID)

        do {
            _ = try await adapter.fetchQuota(for: account)
            Issue.record("Expected validationBlocked quarantine")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, _) = error else { Issue.record("Unexpected error: \(error)"); return }
            #expect(reason == .validationBlocked)
        }
    }

    @Test("5-target atomic switch preserves storage.json unknown keys, rolls back mid-step, and never kills agy acp")
    func fiveTargetAtomicSwitchRollbackAndNonKilling() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let aliceDevice = AntigravityDeviceProfile(machineId: String(repeating: "a", count: 64), macMachineId: String(repeating: "b", count: 64), devDeviceId: "11111111-1111-4111-8111-111111111111", sqmId: "{11111111-1111-4111-8111-111111111111}", serviceMachineId: "22222222-2222-4222-8222-222222222222")
        let bobDevice = AntigravityDeviceProfile(machineId: String(repeating: "c", count: 64), macMachineId: String(repeating: "d", count: 64), devDeviceId: "33333333-3333-4333-8333-333333333333", sqmId: "{33333333-3333-4333-8333-333333333333}", serviceMachineId: "44444444-4444-4444-8444-444444444444")

        let fileStore = AtomicFileStore()
        try fileStore.writeData(try jsonData(["active": "alice@example.test", "old": ["legacy@example.test"]]), to: env.googleAccountsURL)
        try fileStore.writeData(try jsonData([
            "telemetry.machineId": aliceDevice.machineId, "telemetry.macMachineId": aliceDevice.macMachineId,
            "telemetry.devDeviceId": aliceDevice.devDeviceId, "telemetry.sqmId": aliceDevice.sqmId,
            "storage.serviceMachineId": aliceDevice.serviceMachineId, "window.zoomLevel": 2,
            "custom.nested": ["theme": "ceramic-light"],
        ]), to: env.storageJSONURL)

        let subprocessMock = MockAgySubprocessRunner(
            initialKeychain: ["gemini::antigravity": try jsonData(["access_token": "SYNTHETIC_ALICE_LIVE", "refresh_token": "SYNTHETIC_ALICE_R"])],
            psOutput: "4242 /opt/homebrew/bin/agy acp --stdio\n4300 /usr/local/bin/node /opt/homebrew/bin/agy chat\n9999 /usr/bin/ssh example.test\n"
        )
        let alice = makeProfile(id: "agy-alice", email: "alice@example.test", clientKey: .enterprise, deviceProfile: aliceDevice, expiresAt: now.addingTimeInterval(3600))
        let bob = makeProfile(id: "agy-bob", email: "bob@example.test", clientKey: .gcp, deviceProfile: bobDevice, expiresAt: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(.antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_ALICE_ACCESS", refreshToken: "SYNTHETIC_ALICE_R", idToken: "SYNTHETIC_ALICE_ID", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_enterprise")), slotID: alice.credentialSlotID)
        try await keychain.writeCredentials(.antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_BOB_ACCESS", refreshToken: "SYNTHETIC_BOB_R", idToken: "SYNTHETIC_BOB_ID", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_gcp")), slotID: bob.credentialSlotID)

        let adapter = AntigravityAdapter(environment: env, keychainStore: keychain, subprocessRunner: subprocessMock, logger: TurnaLogger(logFileURL: nil), clock: { now })

        // Read-only running process inspection detects agy acp without signaling.
        let running = await adapter.inspectRunningAgyProcesses()
        #expect(running.count == 2 && running[0].pid == 4242 && running[0].isACP && !running[1].isACP)

        // Atomic switch Alice -> Bob (writes jetski-standalone-oauth-token unconditionally).
        let result = try await adapter.performAtomicSwitch(to: bob, knownAccounts: [alice, bob], now: now)
        #expect(result.requiresDesktopRestartAdvisory)
        #expect(result.liveFileFingerprints.count == 5)

        let subReqs = await subprocessMock.requests()
        #expect(subReqs.contains { $0.executablePath == "/usr/bin/security" && String(decoding: $0.stdinData ?? Data(), as: UTF8.self).contains("add-generic-password -A") })
        #expect(subReqs.allSatisfy { $0.executablePath == "/usr/bin/security" || $0.executablePath == "/bin/ps" })
        #expect(subReqs.allSatisfy { !$0.arguments.contains(where: { $0.contains("SYNTHETIC_BOB_ACCESS") }) })

        let bobKeychain = await subprocessMock.keychainValue(service: "gemini", account: "antigravity") ?? Data()
        let bobKeychainObj = try decodeGoKeyringBase64JSON(bobKeychain)
        let bobKeychainToken = try #require(bobKeychainObj["token"] as? [String: Any])
        #expect(bobKeychainToken["access_token"] as? String == "SYNTHETIC_BOB_ACCESS")
        #expect(bobKeychainToken["refresh_token"] as? String == "SYNTHETIC_BOB_R")
        #expect(bobKeychainToken["token_type"] as? String == "Bearer")
        #expect(bobKeychainToken["expires_in"] as? Int == 3600)
        #expect(bobKeychainObj["auth_method"] as? String == "consumer")
        #expect(bobKeychainObj["id_token_email"] as? String == "bob@example.test")
        #expect(bobKeychainObj["id_token"] as? String == "SYNTHETIC_BOB_ID")

        let agyTokenRaw = try JSONSerialization.jsonObject(with: Data(contentsOf: env.agyOAuthTokenURL))
        let agyTokenObj = try #require(agyTokenRaw as? [String: Any])
        let agyTokenInner = try #require(agyTokenObj["token"] as? [String: Any])
        #expect(agyTokenInner["access_token"] as? String == "SYNTHETIC_BOB_ACCESS")
        #expect(agyTokenInner["refresh_token"] as? String == "SYNTHETIC_BOB_R")
        #expect(agyTokenInner["expires_in"] as? Int == 3600)
        #expect(agyTokenObj["auth_method"] as? String == "consumer")
        #expect(agyTokenObj["id_token_email"] as? String == "bob@example.test")
        #expect(agyTokenObj["id_token"] as? String == "SYNTHETIC_BOB_ID")
        #expect(FileManager.default.fileExists(atPath: env.jetskiStandaloneOAuthTokenURL.path))
        let jetskiObj = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: env.jetskiStandaloneOAuthTokenURL)) as? [String: Any])
        #expect(jetskiObj["auth_method"] as? String == "consumer")
        #expect(jetskiObj["id_token"] as? String == "SYNTHETIC_BOB_ID")

        let oauthCredsObj = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: env.oauthCredsURL)) as? [String: Any])
        let writtenScope = try #require(oauthCredsObj["scope"] as? String)
        #expect(writtenScope.contains("openid"))
        #expect(writtenScope.contains("https://www.googleapis.com/auth/aicode"))

        #expect(try fileStore.filePermissions(at: env.agyOAuthTokenURL) == 0o600)
        #expect(try fileStore.filePermissions(at: env.oauthCredsURL) == 0o600)

        let googleObj = try JSONSerialization.jsonObject(with: Data(contentsOf: env.googleAccountsURL)) as? [String: Any]
        #expect(googleObj?["active"] as? String == "bob@example.test")
        #expect((googleObj?["old"] as? [String])?.contains("alice@example.test") == true)

        let storageObj = try JSONSerialization.jsonObject(with: Data(contentsOf: env.storageJSONURL)) as? [String: Any]
        #expect(storageObj?["telemetry.machineId"] as? String == bobDevice.machineId)
        #expect(storageObj?["storage.serviceMachineId"] as? String == bobDevice.devDeviceId)
        let nestedTelemetry = try #require(storageObj?["telemetry"] as? [String: Any])
        #expect(nestedTelemetry["machineId"] as? String == bobDevice.machineId)
        #expect(nestedTelemetry["devDeviceId"] as? String == bobDevice.devDeviceId)
        #expect(storageObj?["window.zoomLevel"] as? Int == 2)
        #expect((storageObj?["custom.nested"] as? [String: String])?["theme"] == "ceramic-light")

        // Split-brain observation: unchanged immediately after switch.
        let obs = try await adapter.observeExternalLiveState(expectedActive: bob, knownAccounts: [alice, bob], recordedFingerprints: result.liveFileFingerprints, now: now)
        #expect(obs == .unchanged)

        // Mid-step failure on Target 5 (storage.json) when switching Bob -> Alice must roll back ALL 5 targets (including Keychain).
        let failingStore = AtomicFileStore(beforeRenameHook: { tempURL in
            if tempURL.lastPathComponent.contains("storage.json") { throw SyntheticSwitchError.injectedMidStepFailure }
        })
        let failingAdapter = AntigravityAdapter(environment: env, keychainStore: keychain, fileStore: failingStore, rollbackFileStore: AtomicFileStore(), subprocessRunner: subprocessMock, logger: TurnaLogger(logFileURL: nil), clock: { now })

        do {
            _ = try await failingAdapter.performAtomicSwitch(to: alice, knownAccounts: [alice, bob], now: now)
            Issue.record("Expected mid-step switch failure")
        } catch let error as ProviderAdapterError {
            guard case let .switchTransactionFailed(step, rolledBack, _) = error else { Issue.record("Unexpected error: \(error)"); return }
            #expect(step == "write-storage-json" && rolledBack)
        }

        let rolledBackKeychain = await subprocessMock.keychainValue(service: "gemini", account: "antigravity") ?? Data()
        let rolledBackKeychainObj = try decodeGoKeyringBase64JSON(rolledBackKeychain)
        #expect((rolledBackKeychainObj["token"] as? [String: Any])?["access_token"] as? String == "SYNTHETIC_BOB_ACCESS")
        let rolledBackGoogle = try JSONSerialization.jsonObject(with: Data(contentsOf: env.googleAccountsURL)) as? [String: Any]
        #expect(rolledBackGoogle?["active"] as? String == "bob@example.test")
        #expect(try String(contentsOf: env.agyOAuthTokenURL, encoding: .utf8).contains("SYNTHETIC_BOB_ACCESS"))
    }

    @Test("performAtomicSwitch returns requiresDesktopRestartAdvisory == false when no agy processes are running")
    func atomicSwitchWithoutRunningAgyProcessesSkipsRestartAdvisory() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let fileStore = AtomicFileStore()
        let aliceDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "a", count: 64),
            macMachineId: String(repeating: "b", count: 64),
            devDeviceId: "11111111-1111-4111-8111-111111111111",
            sqmId: "{11111111-1111-4111-8111-111111111111}",
            serviceMachineId: "22222222-2222-4222-8222-222222222222"
        )
        let bobDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "c", count: 64),
            macMachineId: String(repeating: "d", count: 64),
            devDeviceId: "33333333-3333-4333-8333-333333333333",
            sqmId: "{33333333-3333-4333-8333-333333333333}",
            serviceMachineId: "44444444-4444-4444-8444-444444444444"
        )

        try fileStore.writeData(try jsonData(["active": "alice@example.test", "old": []]), to: env.googleAccountsURL)
        try fileStore.writeData(try jsonData([
            "token": [
                "access_token": "SYNTHETIC_ALICE_LIVE_ACCESS",
                "refresh_token": "SYNTHETIC_ALICE_R",
                "token_type": "Bearer",
                "expiry": now.addingTimeInterval(3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                "expires_in": 3600,
            ],
            "auth_method": "consumer",
            "id_token_email": "alice@example.test",
        ]), to: env.agyOAuthTokenURL)
        try fileStore.writeData(try jsonData([
            "telemetry.machineId": aliceDevice.machineId,
            "telemetry.macMachineId": aliceDevice.macMachineId,
            "telemetry.devDeviceId": aliceDevice.devDeviceId,
            "telemetry.sqmId": aliceDevice.sqmId,
            "storage.serviceMachineId": aliceDevice.serviceMachineId,
        ]), to: env.storageJSONURL)

        let alice = makeProfile(id: "agy-noprocess-alice", email: "alice@example.test", clientKey: .enterprise, deviceProfile: aliceDevice, expiresAt: now.addingTimeInterval(3600))
        let bob = makeProfile(id: "agy-noprocess-bob", email: "bob@example.test", clientKey: .gcp, deviceProfile: bobDevice, expiresAt: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(.antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_ALICE_LIVE_ACCESS", refreshToken: "SYNTHETIC_ALICE_R", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_enterprise")), slotID: alice.credentialSlotID)
        try await keychain.writeCredentials(.antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_BOB_ACCESS", refreshToken: "SYNTHETIC_BOB_R", idToken: "SYNTHETIC_BOB_ID", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_gcp")), slotID: bob.credentialSlotID)

        let subprocessMock = MockAgySubprocessRunner(psOutput: "")
        let adapter = AntigravityAdapter(environment: env, keychainStore: keychain, fileStore: fileStore, subprocessRunner: subprocessMock, logger: TurnaLogger(logFileURL: nil), clock: { now })

        let result = try await adapter.performAtomicSwitch(to: bob, knownAccounts: [alice, bob], now: now)
        #expect(!result.requiresDesktopRestartAdvisory)
        let psRequests = (await subprocessMock.requests()).filter { $0.executablePath == "/bin/ps" }
        #expect(!psRequests.isEmpty)
    }

    @Test("performAtomicSwitch clears keyring and CLI unified session artifacts, deletes gemini/antigravity-unified, and rollbackLiveState restores removed files")
    func atomicSwitchClearsUnifiedSessionArtifactsAndRollbackRestoresFiles() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(TurnaKeychainConstants.antigravityUnifiedAccount == "antigravity-unified")
        #expect(AntigravityAdapter.unifiedSessionExternalLabel == "agy-unified-session")

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let fileStore = AtomicFileStore()
        let expiryISO = now.addingTimeInterval(3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let aliceDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "a", count: 64),
            macMachineId: String(repeating: "b", count: 64),
            devDeviceId: "11111111-1111-4111-8111-111111111111",
            sqmId: "{11111111-1111-4111-8111-111111111111}",
            serviceMachineId: "22222222-2222-4222-8222-222222222222"
        )
        let bobDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "c", count: 64),
            macMachineId: String(repeating: "d", count: 64),
            devDeviceId: "33333333-3333-4333-8333-333333333333",
            sqmId: "{33333333-3333-4333-8333-333333333333}",
            serviceMachineId: "44444444-4444-4444-8444-444444444444"
        )

        try fileStore.writeData(try jsonData(["active": "alice@example.test", "old": []]), to: env.googleAccountsURL)
        try fileStore.writeData(try jsonData([
            "token": [
                "access_token": "SYNTHETIC_ALICE_LIVE_ACCESS",
                "refresh_token": "SYNTHETIC_ALICE_R",
                "token_type": "Bearer",
                "expiry": expiryISO,
                "expires_in": 3600,
            ],
            "auth_method": "consumer",
            "id_token_email": "alice@example.test",
        ]), to: env.agyOAuthTokenURL)
        try fileStore.writeData(try jsonData([
            "telemetry.machineId": aliceDevice.machineId,
            "telemetry.macMachineId": aliceDevice.macMachineId,
            "telemetry.devDeviceId": aliceDevice.devDeviceId,
            "telemetry.sqmId": aliceDevice.sqmId,
            "storage.serviceMachineId": aliceDevice.serviceMachineId,
        ]), to: env.storageJSONURL)

        let keyringFlagData = Data("1\n".utf8)
        let cliFlagData = Data("1\n".utf8)
        let unifiedTokenData = try jsonData([
            "token": [
                "access_token": "SYNTHETIC_ALICE_UNIFIED_ACCESS",
                "refresh_token": "SYNTHETIC_ALICE_UNIFIED_R",
                "token_type": "Bearer",
                "expiry": expiryISO,
                "expires_in": 3600,
            ],
            "auth_method": "consumer",
            "id_token_email": "alice@example.test",
        ])
        try fileStore.writeData(keyringFlagData, to: env.agyKeyringUnifiedSessionFlagURL)
        try fileStore.writeData(cliFlagData, to: env.agyUnifiedSessionFlagURL)
        try fileStore.writeData(unifiedTokenData, to: env.agyUnifiedOAuthTokenURL)
        #expect(env.hasActiveUnifiedSessionFlag)

        let aliceLiveKeychainPayload = try encodeGoKeyringBase64JSON([
            "token": [
                "access_token": "SYNTHETIC_ALICE_LIVE_ACCESS",
                "refresh_token": "SYNTHETIC_ALICE_R",
                "expiry": expiryISO,
                "expires_in": 3600,
            ],
            "auth_method": "consumer",
            "id_token_email": "alice@example.test",
        ])
        let unifiedKeychainPayload = try encodeGoKeyringBase64JSON([
            "token": [
                "access_token": "SYNTHETIC_ALICE_UNIFIED_ACCESS",
                "refresh_token": "SYNTHETIC_ALICE_UNIFIED_R",
                "expiry": expiryISO,
                "expires_in": 3600,
            ],
            "auth_method": "consumer",
            "id_token_email": "alice@example.test",
        ])
        let subprocessMock = MockAgySubprocessRunner(
            initialKeychain: [
                "\(TurnaKeychainConstants.antigravityService)::\(TurnaKeychainConstants.antigravityAccount)": aliceLiveKeychainPayload,
                "\(TurnaKeychainConstants.antigravityService)::\(TurnaKeychainConstants.antigravityUnifiedAccount)": unifiedKeychainPayload,
            ],
            psOutput: ""
        )
        let alice = makeProfile(id: "agy-unified-switch-alice", email: "alice@example.test", clientKey: .enterprise, deviceProfile: aliceDevice, expiresAt: now.addingTimeInterval(3600))
        let bob = makeProfile(id: "agy-unified-switch-bob", email: "bob@example.test", clientKey: .gcp, deviceProfile: bobDevice, expiresAt: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(.antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_ALICE_LIVE_ACCESS", refreshToken: "SYNTHETIC_ALICE_R", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_enterprise")), slotID: alice.credentialSlotID)
        try await keychain.writeCredentials(.antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_BOB_ACCESS", refreshToken: "SYNTHETIC_BOB_R", idToken: "SYNTHETIC_BOB_ID", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_gcp")), slotID: bob.credentialSlotID)
        let adapter = AntigravityAdapter(environment: env, keychainStore: keychain, fileStore: fileStore, subprocessRunner: subprocessMock, logger: TurnaLogger(logFileURL: nil), clock: { now })

        let result = try await adapter.performAtomicSwitch(to: bob, knownAccounts: [alice, bob], now: now)
        #expect(!env.hasActiveUnifiedSessionFlag)
        #expect(!FileManager.default.fileExists(atPath: env.agyKeyringUnifiedSessionFlagURL.path))
        #expect(!FileManager.default.fileExists(atPath: env.agyUnifiedSessionFlagURL.path))
        #expect(!FileManager.default.fileExists(atPath: env.agyUnifiedOAuthTokenURL.path))
        #expect(await subprocessMock.keychainValue(service: TurnaKeychainConstants.antigravityService, account: TurnaKeychainConstants.antigravityUnifiedAccount) == nil)
        let bobKeychain = try #require(await subprocessMock.keychainValue(service: TurnaKeychainConstants.antigravityService, account: TurnaKeychainConstants.antigravityAccount))
        let bobKeychainObj = try decodeGoKeyringBase64JSON(bobKeychain)
        #expect((bobKeychainObj["token"] as? [String: Any])?["access_token"] as? String == "SYNTHETIC_BOB_ACCESS")
        #expect(result.liveFileFingerprints[env.agyKeyringUnifiedSessionFlagURL.standardizedFileURL.path] == nil)
        #expect(result.liveFileFingerprints[env.agyUnifiedOAuthTokenURL.standardizedFileURL.path] == nil)

        try await result.rollbackLiveState?()
        #expect(env.hasActiveUnifiedSessionFlag)
        #expect(try Data(contentsOf: env.agyKeyringUnifiedSessionFlagURL) == keyringFlagData)
        #expect(try Data(contentsOf: env.agyUnifiedSessionFlagURL) == cliFlagData)
        #expect(try Data(contentsOf: env.agyUnifiedOAuthTokenURL) == unifiedTokenData)
        let rolledBackKeychain = try #require(await subprocessMock.keychainValue(service: TurnaKeychainConstants.antigravityService, account: TurnaKeychainConstants.antigravityAccount))
        let rolledBackObj = try decodeGoKeyringBase64JSON(rolledBackKeychain)
        #expect((rolledBackObj["token"] as? [String: Any])?["access_token"] as? String == "SYNTHETIC_ALICE_LIVE_ACCESS")
        let rolledBackUnifiedKeychain = try #require(
            await subprocessMock.keychainValue(
                service: TurnaKeychainConstants.antigravityService,
                account: TurnaKeychainConstants.antigravityUnifiedAccount
            )
        )
        #expect(rolledBackUnifiedKeychain == unifiedKeychainPayload)
    }

    @Test("performAtomicSwitch preserves unmanaged unified Keychain account before clearing and aborts fail-closed when unified Keychain backup fails")
    func atomicSwitchPreservesUnmanagedUnifiedAccountAndAbortsFailClosedOnBackupError() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let fileStore = AtomicFileStore()
        let expiryISO = now.addingTimeInterval(3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

        try fileStore.writeData(try jsonData(["active": "alice@example.test", "old": []]), to: env.googleAccountsURL)
        try fileStore.writeData(try jsonData([
            "token": [
                "access_token": "SYNTHETIC_ALICE_LIVE_ACCESS",
                "refresh_token": "SYNTHETIC_ALICE_R",
                "token_type": "Bearer",
                "expiry": expiryISO,
                "expires_in": 3600,
            ],
            "auth_method": "consumer",
            "id_token_email": "alice@example.test",
        ]), to: env.agyOAuthTokenURL)
        try fileStore.writeData(Data(), to: env.agyKeyringUnifiedSessionFlagURL)

        let unmanagedUnifiedPayload = try encodeGoKeyringBase64JSON([
            "token": [
                "access_token": "SYNTHETIC_UNMANAGED_UNIFIED_ACCESS",
                "refresh_token": "SYNTHETIC_UNMANAGED_UNIFIED_R",
                "expiry": expiryISO,
                "expires_in": 3600,
            ],
            "auth_method": "consumer",
            "id_token_email": "unmanaged-unified@example.test",
        ])

        let alice = makeProfile(id: "agy-preserve-alice", email: "alice@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(3600))
        let bob = makeProfile(id: "agy-preserve-bob", email: "bob@example.test", clientKey: .gcp, expiresAt: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(.antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_ALICE_LIVE_ACCESS", refreshToken: "SYNTHETIC_ALICE_R", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_enterprise")), slotID: alice.credentialSlotID)
        try await keychain.writeCredentials(.antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_BOB_ACCESS", refreshToken: "SYNTHETIC_BOB_R", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_gcp")), slotID: bob.credentialSlotID)

        // 1. Fail-closed when unified Keychain cannot be backed up before switch.
        let unreadableRunner = MockAgySubprocessRunner(
            initialKeychain: [
                "\(TurnaKeychainConstants.antigravityService)::\(TurnaKeychainConstants.antigravityUnifiedAccount)": unmanagedUnifiedPayload,
            ],
            failFindPasswordExitCode: 36
        )
        let failClosedAdapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            fileStore: fileStore,
            subprocessRunner: unreadableRunner,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        do {
            _ = try await failClosedAdapter.performAtomicSwitch(to: bob, knownAccounts: [alice, bob], now: now)
            Issue.record("Expected fail-closed abort when unified Keychain cannot be read")
        } catch let error as ProviderAdapterError {
            guard case let .switchTransactionFailed(step, rolledBack, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(step == "save-before-switch")
            #expect(rolledBack)
        }
        #expect(FileManager.default.fileExists(atPath: env.agyKeyringUnifiedSessionFlagURL.path))
        #expect(await unreadableRunner.keychainValue(service: TurnaKeychainConstants.antigravityService, account: TurnaKeychainConstants.antigravityUnifiedAccount) == unmanagedUnifiedPayload)

        // 2. Readable unified Keychain preserves unmanaged account into vault & newlyDetectedAccounts before clearing.
        let readableRunner = MockAgySubprocessRunner(
            initialKeychain: [
                "\(TurnaKeychainConstants.antigravityService)::\(TurnaKeychainConstants.antigravityUnifiedAccount)": unmanagedUnifiedPayload,
            ]
        )
        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            fileStore: fileStore,
            subprocessRunner: readableRunner,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        let result = try await adapter.performAtomicSwitch(to: bob, knownAccounts: [alice, bob], now: now)
        let detected = try #require(result.newlyDetectedAccounts.first { $0.email == "unmanaged-unified@example.test" })
        if case let .antigravity(savedCreds)? = try await keychain.readCredentials(slotID: detected.credentialSlotID) {
            #expect(savedCreds.accessToken == "SYNTHETIC_UNMANAGED_UNIFIED_ACCESS")
            #expect(savedCreds.refreshToken == "SYNTHETIC_UNMANAGED_UNIFIED_R")
        } else {
            Issue.record("Expected unmanaged unified credentials saved to vault before deleting unified Keychain")
        }
        #expect(!FileManager.default.fileExists(atPath: env.agyKeyringUnifiedSessionFlagURL.path))
        #expect(await readableRunner.keychainValue(service: TurnaKeychainConstants.antigravityService, account: TurnaKeychainConstants.antigravityUnifiedAccount) == nil)
    }

    @Test("performAtomicSwitch rolls back removed unified disk files and gemini/antigravity when clearing gemini/antigravity-unified Keychain fails")
    func atomicSwitchRollsBackUnifiedDiskFilesWhenClearingUnifiedKeychainFails() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let fileStore = AtomicFileStore()
        let expiryISO = now.addingTimeInterval(3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let aliceDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "a", count: 64),
            macMachineId: String(repeating: "b", count: 64),
            devDeviceId: "11111111-1111-4111-8111-111111111111",
            sqmId: "{11111111-1111-4111-8111-111111111111}",
            serviceMachineId: "22222222-2222-4222-8222-222222222222"
        )
        let bobDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "c", count: 64),
            macMachineId: String(repeating: "d", count: 64),
            devDeviceId: "33333333-3333-4333-8333-333333333333",
            sqmId: "{33333333-3333-4333-8333-333333333333}",
            serviceMachineId: "44444444-4444-4444-8444-444444444444"
        )

        try fileStore.writeData(try jsonData(["active": "alice@example.test", "old": []]), to: env.googleAccountsURL)
        try fileStore.writeData(try jsonData([
            "token": [
                "access_token": "SYNTHETIC_ALICE_LIVE_ACCESS",
                "refresh_token": "SYNTHETIC_ALICE_R",
                "token_type": "Bearer",
                "expiry": expiryISO,
                "expires_in": 3600,
            ],
            "auth_method": "consumer",
            "id_token_email": "alice@example.test",
        ]), to: env.agyOAuthTokenURL)
        try fileStore.writeData(try jsonData([
            "telemetry.machineId": aliceDevice.machineId,
            "telemetry.macMachineId": aliceDevice.macMachineId,
            "telemetry.devDeviceId": aliceDevice.devDeviceId,
            "telemetry.sqmId": aliceDevice.sqmId,
            "storage.serviceMachineId": aliceDevice.serviceMachineId,
        ]), to: env.storageJSONURL)

        let keyringFlagData = Data("1\n".utf8)
        let cliFlagData = Data("1\n".utf8)
        let unifiedTokenData = try jsonData([
            "token": [
                "access_token": "SYNTHETIC_ALICE_UNIFIED_ACCESS",
                "refresh_token": "SYNTHETIC_ALICE_UNIFIED_R",
                "token_type": "Bearer",
                "expiry": expiryISO,
                "expires_in": 3600,
            ],
            "auth_method": "consumer",
            "id_token_email": "alice@example.test",
        ])
        try fileStore.writeData(keyringFlagData, to: env.agyKeyringUnifiedSessionFlagURL)
        try fileStore.writeData(cliFlagData, to: env.agyUnifiedSessionFlagURL)
        try fileStore.writeData(unifiedTokenData, to: env.agyUnifiedOAuthTokenURL)
        #expect(env.hasActiveUnifiedSessionFlag)

        let aliceLiveKeychainPayload = try encodeGoKeyringBase64JSON([
            "token": [
                "access_token": "SYNTHETIC_ALICE_LIVE_ACCESS",
                "refresh_token": "SYNTHETIC_ALICE_R",
                "expiry": expiryISO,
                "expires_in": 3600,
            ],
            "auth_method": "consumer",
            "id_token_email": "alice@example.test",
        ])
        let unifiedKeychainPayload = try encodeGoKeyringBase64JSON([
            "token": [
                "access_token": "SYNTHETIC_ALICE_UNIFIED_ACCESS",
                "refresh_token": "SYNTHETIC_ALICE_UNIFIED_R",
                "expiry": expiryISO,
                "expires_in": 3600,
            ],
            "auth_method": "consumer",
            "id_token_email": "alice@example.test",
        ])
        let subprocessMock = MockAgySubprocessRunner(
            initialKeychain: [
                "\(TurnaKeychainConstants.antigravityService)::\(TurnaKeychainConstants.antigravityAccount)": aliceLiveKeychainPayload,
                "\(TurnaKeychainConstants.antigravityService)::\(TurnaKeychainConstants.antigravityUnifiedAccount)": unifiedKeychainPayload,
            ],
            psOutput: ""
        )
        await subprocessMock.setFailDeleteAccounts([TurnaKeychainConstants.antigravityUnifiedAccount])

        let alice = makeProfile(id: "agy-unified-fail-alice", email: "alice@example.test", clientKey: .enterprise, deviceProfile: aliceDevice, expiresAt: now.addingTimeInterval(3600))
        let bob = makeProfile(id: "agy-unified-fail-bob", email: "bob@example.test", clientKey: .gcp, deviceProfile: bobDevice, expiresAt: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(.antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_ALICE_LIVE_ACCESS", refreshToken: "SYNTHETIC_ALICE_R", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_enterprise")), slotID: alice.credentialSlotID)
        try await keychain.writeCredentials(.antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_BOB_ACCESS", refreshToken: "SYNTHETIC_BOB_R", idToken: "SYNTHETIC_BOB_ID", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_gcp")), slotID: bob.credentialSlotID)
        let adapter = AntigravityAdapter(environment: env, keychainStore: keychain, fileStore: fileStore, subprocessRunner: subprocessMock, logger: TurnaLogger(logFileURL: nil), clock: { now })

        var sawRolledBackFailure = false
        do {
            _ = try await adapter.performAtomicSwitch(to: bob, knownAccounts: [alice, bob], now: now)
            Issue.record("Expected clearing gemini/antigravity-unified to fail the atomic switch")
        } catch let error as ProviderAdapterError {
            if case let .switchTransactionFailed(_, rolledBack, _) = error {
                sawRolledBackFailure = true
                #expect(rolledBack)
            } else {
                Issue.record("Unexpected error: \(error)")
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(sawRolledBackFailure)

        #expect(try Data(contentsOf: env.agyKeyringUnifiedSessionFlagURL) == keyringFlagData)
        #expect(try Data(contentsOf: env.agyUnifiedSessionFlagURL) == cliFlagData)
        #expect(try Data(contentsOf: env.agyUnifiedOAuthTokenURL) == unifiedTokenData)
        #expect(try String(contentsOf: env.agyOAuthTokenURL, encoding: .utf8).contains("SYNTHETIC_ALICE_LIVE_ACCESS"))
        let restoredKeychain = try #require(await subprocessMock.keychainValue(service: TurnaKeychainConstants.antigravityService, account: TurnaKeychainConstants.antigravityAccount))
        let restoredObj = try decodeGoKeyringBase64JSON(restoredKeychain)
        #expect((restoredObj["token"] as? [String: Any])?["access_token"] as? String == "SYNTHETIC_ALICE_LIVE_ACCESS")
        #expect(await subprocessMock.keychainValue(service: TurnaKeychainConstants.antigravityService, account: TurnaKeychainConstants.antigravityUnifiedAccount) == unifiedKeychainPayload)

        let securityCommands = (await subprocessMock.requests())
            .filter { $0.executablePath == "/usr/bin/security" }
            .map { String(decoding: $0.stdinData ?? Data(), as: UTF8.self) }
        #expect(securityCommands.contains {
            $0.hasPrefix("delete-generic-password")
                && $0.contains("-a \"\(TurnaKeychainConstants.antigravityUnifiedAccount)\"")
        })
    }

    @Test("observeExternalLiveState detects keyring unified session flag even when all legacy files and recorded fingerprints match while expectedActive is set")
    func observeExternalLiveStateDetectsKeyringUnifiedSessionFlag() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let fileStore = AtomicFileStore()
        let expiryISO = now.addingTimeInterval(3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

        let legacyFiles: [URL: Data] = [
            env.googleAccountsURL: try jsonData(["active": "alice@example.test", "old": []]),
            env.agyOAuthTokenURL: try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_ACCESS",
                    "refresh_token": "SYNTHETIC_ALICE_R",
                    "token_type": "Bearer",
                    "expiry": expiryISO,
                    "expires_in": 3600,
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
            ]),
            env.oauthCredsURL: try jsonData([
                "access_token": "SYNTHETIC_ALICE_ACCESS",
                "refresh_token": "SYNTHETIC_ALICE_R",
                "token_type": "Bearer",
                "expiry_date": Int64(now.addingTimeInterval(3600).timeIntervalSince1970 * 1000),
            ]),
            env.jetskiStandaloneOAuthTokenURL: try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_ACCESS",
                    "refresh_token": "SYNTHETIC_ALICE_R",
                    "token_type": "Bearer",
                    "expiry": expiryISO,
                    "expires_in": 3600,
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
            ]),
            env.legacyAgyOAuthTokenURL: try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_ACCESS",
                    "refresh_token": "SYNTHETIC_ALICE_R",
                    "token_type": "Bearer",
                    "expiry": expiryISO,
                    "expires_in": 3600,
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
            ]),
            env.storageJSONURL: try jsonData([
                "telemetry.machineId": String(repeating: "a", count: 64),
                "telemetry.macMachineId": String(repeating: "b", count: 64),
                "telemetry.devDeviceId": "11111111-1111-4111-8111-111111111111",
                "telemetry.sqmId": "{11111111-1111-4111-8111-111111111111}",
                "storage.serviceMachineId": "22222222-2222-4222-8222-222222222222",
            ]),
        ]
        for (url, data) in legacyFiles {
            try fileStore.writeData(data, to: url)
        }
        try fileStore.writeData(Data("1\n".utf8), to: env.agyKeyringUnifiedSessionFlagURL)
        #expect(env.hasActiveUnifiedSessionFlag)
        try fileStore.writeData(try jsonData([
            "token": [
                "access_token": "SYNTHETIC_UNIFIED_ACCESS",
                "refresh_token": "SYNTHETIC_UNIFIED_R",
                "token_type": "Bearer",
                "expiry": expiryISO,
                "expires_in": 3600,
            ],
            "auth_method": "consumer",
            "id_token_email": "unified@example.test",
        ]), to: env.agyUnifiedOAuthTokenURL)

        let alice = makeProfile(id: "agy-unified-obs-alice", email: "alice@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(.antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_ALICE_ACCESS", refreshToken: "SYNTHETIC_ALICE_R", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_enterprise")), slotID: alice.credentialSlotID)

        let adapter = AntigravityAdapter(environment: env, keychainStore: keychain, fileStore: fileStore, subprocessRunner: MockAgySubprocessRunner(), logger: TurnaLogger(logFileURL: nil), clock: { now })
        let trackedURLs = [
            env.agyOAuthTokenURL,
            env.legacyAgyOAuthTokenURL,
            env.googleAccountsURL,
            env.oauthCredsURL,
            env.jetskiStandaloneOAuthTokenURL,
            env.storageJSONURL,
            env.agyKeyringUnifiedSessionFlagURL,
            env.agyUnifiedSessionFlagURL,
            env.agyUnifiedOAuthTokenURL,
        ]
        var matchingFingerprints: [String: FileFingerprint] = [:]
        for url in trackedURLs {
            if let fp = FileFingerprintHelper.fingerprint(for: url) {
                matchingFingerprints[url.standardizedFileURL.path] = fp
            }
        }
        #expect(matchingFingerprints[env.agyKeyringUnifiedSessionFlagURL.standardizedFileURL.path] != nil)

        let obs = try await adapter.observeExternalLiveState(
            expectedActive: alice,
            knownAccounts: [alice],
            recordedFingerprints: matchingFingerprints,
            now: now
        )
        guard case let .switchedExternally(matchingAccountID, externalLabel, updatedFingerprints) = obs else {
            Issue.record("Expected .switchedExternally for keyring unified session flag, got \(obs)")
            return
        }
        #expect(matchingAccountID == nil)
        #expect(externalLabel == AntigravityAdapter.unifiedSessionExternalLabel)
        #expect(updatedFingerprints[env.agyKeyringUnifiedSessionFlagURL.standardizedFileURL.path] != nil)
        for (url, data) in legacyFiles {
            #expect(try Data(contentsOf: url) == data)
        }

        let nextObs = try await adapter.observeExternalLiveState(
            expectedActive: nil,
            knownAccounts: [alice],
            recordedFingerprints: updatedFingerprints,
            now: now.addingTimeInterval(60)
        )
        #expect(nextObs == .unchanged)

        // After explicitly syncing/adopting the unified session as active (stamping fingerprints with expectedActive.deduplicationKey),
        // observeExternalLiveState treats the unchanged unified session as steady rather than re-clearing active state.
        let adoptedFingerprints = await adapter.captureLiveFileFingerprints(for: alice)
        let syncedObs = try await adapter.observeExternalLiveState(
            expectedActive: alice,
            knownAccounts: [alice],
            recordedFingerprints: adoptedFingerprints,
            now: now.addingTimeInterval(120)
        )
        #expect(syncedObs == .unchanged)

        // If the unified flag is subsequently modified externally, split-brain detection triggers again.
        try fileStore.writeData(Data("2\n".utf8), to: env.agyKeyringUnifiedSessionFlagURL)
        let changedUnifiedObs = try await adapter.observeExternalLiveState(
            expectedActive: alice,
            knownAccounts: [alice],
            recordedFingerprints: adoptedFingerprints,
            now: now.addingTimeInterval(180)
        )
        guard case let .switchedExternally(changedMatchID, changedLabel, _) = changedUnifiedObs else {
            Issue.record("Expected .switchedExternally after unified flag changed externally, got \(changedUnifiedObs)")
            return
        }
        #expect(changedMatchID == nil)
        #expect(changedLabel == AntigravityAdapter.unifiedSessionExternalLabel)
    }

    @Test("Active refresh sync and stale-writeback healing do not overwrite live state when keyring unified session flag is present")
    func activeRefreshAndStaleWritebackHealDoNotOverwriteUnifiedLiveState() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        // Part A: active refresh must not sync refreshed credentials into legacy live files while the keyring unified flag exists.
        do {
            let env = AntigravityEnvironment.sandbox(rootDirectory: root.appendingPathComponent("active-sync", isDirectory: true))
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let keychain = InMemoryKeychainStore()
            let fileStore = AtomicFileStore()
            let expiryISO = now.addingTimeInterval(120).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

            try fileStore.writeData(Data("1\n".utf8), to: env.agyKeyringUnifiedSessionFlagURL)
            let liveFiles: [URL: Data] = [
                env.googleAccountsURL: try jsonData(["active": "alice@example.test", "old": []]),
                env.agyOAuthTokenURL: try jsonData([
                    "token": [
                        "access_token": "SYNTHETIC_ALICE_OLD_LIVE",
                        "refresh_token": "SYNTHETIC_ALICE_R",
                        "token_type": "Bearer",
                        "expiry": expiryISO,
                        "expires_in": 120,
                    ],
                    "auth_method": "consumer",
                    "id_token_email": "alice@example.test",
                ]),
                env.oauthCredsURL: try jsonData([
                    "access_token": "SYNTHETIC_ALICE_OLD_LIVE",
                    "refresh_token": "SYNTHETIC_ALICE_R",
                    "token_type": "Bearer",
                    "expiry_date": Int64(now.addingTimeInterval(120).timeIntervalSince1970 * 1000),
                ]),
                env.jetskiStandaloneOAuthTokenURL: try jsonData([
                    "token": [
                        "access_token": "SYNTHETIC_ALICE_OLD_LIVE",
                        "refresh_token": "SYNTHETIC_ALICE_R",
                        "token_type": "Bearer",
                        "expiry": expiryISO,
                        "expires_in": 120,
                    ],
                    "auth_method": "consumer",
                    "id_token_email": "alice@example.test",
                ]),
                env.agyUnifiedOAuthTokenURL: try jsonData([
                    "token": [
                        "access_token": "SYNTHETIC_UNIFIED_KEEP",
                        "refresh_token": "SYNTHETIC_UNIFIED_R",
                        "token_type": "Bearer",
                        "expiry": expiryISO,
                        "expires_in": 120,
                    ],
                    "auth_method": "consumer",
                    "id_token_email": "alice@example.test",
                ]),
            ]
            for (url, data) in liveFiles {
                try fileStore.writeData(data, to: url)
            }
            let originalKeychainPayload = try encodeGoKeyringBase64JSON([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_OLD_LIVE",
                    "refresh_token": "SYNTHETIC_ALICE_R",
                    "expiry": expiryISO,
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
            ])
            let subprocessMock = MockAgySubprocessRunner(
                initialKeychain: ["\(TurnaKeychainConstants.antigravityService)::\(TurnaKeychainConstants.antigravityAccount)": originalKeychainPayload]
            )
            let transport = MockHTTPTransport { request, _ in
                if request.url == AntigravityProtocolConstants.googleTokenEndpoint {
                    return HTTPResponse(statusCode: 200, body: Data(#"{"access_token":"SYNTHETIC_ALICE_REFRESHED_ACCESS","expires_in":3600,"token_type":"Bearer"}"#.utf8))
                }
                return HTTPResponse(statusCode: 500)
            }
            let alice = makeProfile(id: "agy-unified-sync-alice", email: "alice@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(120))
            try await keychain.writeCredentials(
                .antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_ALICE_OLD_LIVE", refreshToken: "SYNTHETIC_ALICE_R", expiresAt: now.addingTimeInterval(120), oauthClientKey: "antigravity_enterprise")),
                slotID: alice.credentialSlotID
            )
            let adapter = AntigravityAdapter(
                environment: env,
                keychainStore: keychain,
                httpTransport: transport,
                oauthClientProvider: makeSyntheticClientProvider(),
                fileStore: fileStore,
                subprocessRunner: subprocessMock,
                logger: TurnaLogger(logFileURL: nil),
                clock: { now }
            )

            let refreshed = try await adapter.refreshCredentialsIfNeeded(for: alice, isActive: true, force: true, now: now)
            #expect(refreshed.tokenExpiresAt == now.addingTimeInterval(3600))
            if case let .antigravity(vaultCreds)? = try await keychain.readCredentials(slotID: alice.credentialSlotID) {
                #expect(vaultCreds.accessToken == "SYNTHETIC_ALICE_REFRESHED_ACCESS")
            } else {
                Issue.record("Expected refreshed vault credentials")
            }
            for (url, data) in liveFiles {
                #expect(try Data(contentsOf: url) == data)
            }
            #expect(FileManager.default.fileExists(atPath: env.agyKeyringUnifiedSessionFlagURL.path))
            let keychainAfter = await subprocessMock.keychainValue(service: TurnaKeychainConstants.antigravityService, account: TurnaKeychainConstants.antigravityAccount)
            #expect(keychainAfter == originalKeychainPayload)
        }

        // Part B: unified flag prevents stale-writeback healing from overwriting live disk/Keychain state.
        do {
            let env = AntigravityEnvironment.sandbox(rootDirectory: root.appendingPathComponent("stale-heal", isDirectory: true))
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let keychain = InMemoryKeychainStore()
            let fileStore = AtomicFileStore()
            let aliceJWT = try makeSignedTestJWT(email: "alice@example.test", sub: "sub-alice")
            let bobJWT = try makeSignedTestJWT(email: "bob@example.test", sub: "sub-bob")
            let expiryISO = now.addingTimeInterval(3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

            try fileStore.writeData(Data("1\n".utf8), to: env.agyKeyringUnifiedSessionFlagURL)
            try fileStore.writeData(try jsonData(["active": "bob@example.test", "old": []]), to: env.googleAccountsURL)
            let staleAliceDiskData = try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_BG_REFRESHED",
                    "refresh_token": "SYNTHETIC_ALICE_R",
                    "token_type": "Bearer",
                    "expiry": now.addingTimeInterval(7200).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                    "expires_in": 7200,
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
                "id_token": aliceJWT,
            ])
            try fileStore.writeData(staleAliceDiskData, to: env.agyOAuthTokenURL)
            try fileStore.writeData(try jsonData([
                "access_token": "SYNTHETIC_BOB_SIBLING_ACCESS",
                "refresh_token": "SYNTHETIC_BOB_R",
                "id_token": bobJWT,
                "token_type": "Bearer",
                "expiry_date": Int64(now.addingTimeInterval(3600).timeIntervalSince1970 * 1000),
            ]), to: env.oauthCredsURL)
            try fileStore.writeData(try jsonData([
                "telemetry.machineId": String(repeating: "c", count: 64),
                "telemetry.macMachineId": String(repeating: "d", count: 64),
                "telemetry.devDeviceId": "33333333-3333-4333-8333-333333333333",
                "telemetry.sqmId": "{33333333-3333-4333-8333-333333333333}",
                "storage.serviceMachineId": "44444444-4444-4444-8444-444444444444",
            ]), to: env.storageJSONURL)

            let bobKeychainPayload = try encodeGoKeyringBase64JSON([
                "token": [
                    "access_token": "SYNTHETIC_BOB_LIVE_ACCESS",
                    "refresh_token": "SYNTHETIC_BOB_R",
                    "token_type": "Bearer",
                    "expiry": expiryISO,
                ],
                "auth_method": "consumer",
                "id_token_email": "bob@example.test",
            ])
            let subprocessMock = MockAgySubprocessRunner(
                initialKeychain: ["\(TurnaKeychainConstants.antigravityService)::\(TurnaKeychainConstants.antigravityAccount)": bobKeychainPayload],
                psOutput: "64856 /usr/local/bin/agy acp\n"
            )
            let alice = AccountProfile(
                id: AccountID("agy-unified-heal-alice"),
                provider: .antigravity,
                label: "Alice",
                email: "alice@example.test",
                providerAccountID: "sub-alice",
                oauthClientKey: .gcp,
                health: .ready,
                tokenExpiresAt: now.addingTimeInterval(1800)
            )
            let bob = AccountProfile(
                id: AccountID("agy-unified-heal-bob"),
                provider: .antigravity,
                label: "Bob",
                email: "bob@example.test",
                providerAccountID: "sub-bob",
                oauthClientKey: .enterprise,
                health: .active,
                tokenExpiresAt: now.addingTimeInterval(3600)
            )
            try await keychain.writeCredentials(
                .antigravity(AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_ALICE_VAULT_ACCESS",
                    refreshToken: "SYNTHETIC_ALICE_R",
                    idToken: aliceJWT,
                    expiresAt: now.addingTimeInterval(1800),
                    oauthClientKey: AntigravityOAuthClientKey.gcp.rawValue,
                    preSwitchLiveExpiresAt: now.addingTimeInterval(100)
                )),
                slotID: alice.credentialSlotID
            )
            try await keychain.writeCredentials(
                .antigravity(AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_BOB_LIVE_ACCESS",
                    refreshToken: "SYNTHETIC_BOB_R",
                    idToken: bobJWT,
                    expiresAt: now.addingTimeInterval(3600),
                    oauthClientKey: AntigravityOAuthClientKey.enterprise.rawValue
                )),
                slotID: bob.credentialSlotID
            )
            let adapter = AntigravityAdapter(
                environment: env,
                keychainStore: keychain,
                fileStore: fileStore,
                subprocessRunner: subprocessMock,
                logger: TurnaLogger(logFileURL: nil),
                clock: { now }
            )

            let obs = try await adapter.observeExternalLiveState(
                expectedActive: bob,
                knownAccounts: [alice, bob],
                recordedFingerprints: [:],
                now: now
            )
            guard case let .switchedExternally(matchingAccountID, externalLabel, _) = obs else {
                Issue.record("Expected .switchedExternally while unified session flag is present, got \(obs)")
                return
            }
            #expect(matchingAccountID == nil)
            #expect(externalLabel == AntigravityAdapter.unifiedSessionExternalLabel)
            #expect(try Data(contentsOf: env.agyOAuthTokenURL) == staleAliceDiskData)
            let keychainAfter = await subprocessMock.keychainValue(service: TurnaKeychainConstants.antigravityService, account: TurnaKeychainConstants.antigravityAccount)
            #expect(keychainAfter == bobKeychainPayload)
        }
    }

    @Test("AntigravityToolsImporter is strictly read-only, deduplicates, discards proxy fields, and flags missing client key")
    func strictlyReadOnlyAntigravityToolsImporter() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let accountsDir = env.antigravityToolsDirURL.appendingPathComponent("accounts", isDirectory: true)
        try FileManager.default.createDirectory(at: accountsDir, withIntermediateDirectories: true)

        let aliceUUID = "11111111-aaaa-4aaa-8aaa-111111111111"
        let charlieUUID = "22222222-bbbb-4bbb-8bbb-222222222222"
        let indexURL = env.antigravityToolsDirURL.appendingPathComponent("accounts.json", isDirectory: false)
        let aliceFileURL = accountsDir.appendingPathComponent("\(aliceUUID).json", isDirectory: false)
        let charlieFileURL = accountsDir.appendingPathComponent("\(charlieUUID).json", isDirectory: false)

        try jsonData([
            "active_account_id": aliceUUID, "proxy_port": 8045, "proxy_enabled": true,
            "accounts": [
                ["id": aliceUUID, "email": "alice@example.test", "name": "Alice Primary"],
                ["id": charlieUUID, "email": "charlie@example.test", "name": "Charlie Unbound"],
            ],
        ]).write(to: indexURL)

        try jsonData([
            "email": "alice@example.test", "sub": "sub-alice-001",
            "access_token": "SYNTHETIC_OLDER_TOOLS_ACCESS", "refresh_token": "SYNTHETIC_TOOLS_REFRESH",
            "expires_at": Int(now.addingTimeInterval(600).timeIntervalSince1970),
            "oauth_client_key": "antigravity_enterprise", "project_id": "proj-alice-99", "tier": "pro",
            "proxy_url": "http://127.0.0.1:8045", "gateway_key": "SYNTHETIC_DISCARD_ME",
            "device_profile": [
                "telemetry.machineId": String(repeating: "e", count: 64),
                "telemetry.macMachineId": String(repeating: "f", count: 64),
                "telemetry.devDeviceId": "55555555-5555-4555-8555-555555555555",
                "telemetry.sqmId": "{55555555-5555-4555-8555-555555555555}",
                "storage.serviceMachineId": "66666666-6666-4666-8666-666666666666",
            ],
        ]).write(to: aliceFileURL)

        try jsonData([
            "email": "charlie@example.test", "sub": "sub-charlie-002",
            "access_token": "SYNTHETIC_CHARLIE_ACCESS", "refresh_token": "SYNTHETIC_CHARLIE_REFRESH",
            "expires_at": Int(now.addingTimeInterval(1800).timeIntervalSince1970), "tier": "free",
        ]).write(to: charlieFileURL)

        let fileStore = AtomicFileStore()
        try fileStore.writeData(try jsonData(["active": "ALICE@EXAMPLE.TEST", "old": []]), to: env.googleAccountsURL)
        try fileStore.writeData(try jsonData([
            "telemetry.machineId": String(repeating: "9", count: 64), "telemetry.macMachineId": String(repeating: "8", count: 64),
            "telemetry.devDeviceId": "99999999-9999-4999-8999-999999999999", "telemetry.sqmId": "{99999999-9999-4999-8999-999999999999}",
            "storage.serviceMachineId": "88888888-8888-4888-8888-888888888888",
        ]), to: env.storageJSONURL)

        let fresherLiveKeychain = try jsonData([
            "access_token": "SYNTHETIC_FRESHER_LIVE_ACCESS", "refresh_token": "SYNTHETIC_FRESHER_LIVE_REFRESH",
            "expiry_date": Int64(now.addingTimeInterval(3600).timeIntervalSince1970 * 1000),
        ])
        let subprocessMock = MockAgySubprocessRunner(initialKeychain: ["gemini::antigravity": fresherLiveKeychain])

        let trackedURLs = [indexURL, aliceFileURL, charlieFileURL, env.googleAccountsURL, env.storageJSONURL]
        let beforeFingerprints = trackedURLs.compactMap { FileFingerprintHelper.fingerprint(for: $0) }

        let importer = AntigravityToolsImporter(
            environment: env,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: subprocessMock),
            logger: TurnaLogger(logFileURL: nil)
        )
        #expect(importer.sourceName == "Antigravity Tools")
        #expect(importer.supportedProviders == [.antigravity])

        let candidates = try await importer.scanCandidates(now: now)
        #expect(candidates.count == 2)

        let alice = try #require(candidates.first { $0.profile.email?.lowercased() == "alice@example.test" })
        #expect(alice.profile.oauthClientKey == .enterprise)
        #expect(alice.profile.deviceProfile?.machineId == String(repeating: "e", count: 64))
        #expect(alice.profile.cloudCompanionProjectID == "proj-alice-99")
        #expect(alice.profile.subscriptionTier == .pro)
        #expect(alice.isCurrentlyActiveInSource && alice.attentionMessage == nil)
        if case let .antigravity(creds)? = alice.credentials {
            #expect(creds.accessToken == "SYNTHETIC_FRESHER_LIVE_ACCESS")
            #expect(creds.oauthClientKey == "antigravity_enterprise")
        } else {
            Issue.record("Expected merged Antigravity credentials for Alice")
        }

        let charlie = try #require(candidates.first { $0.profile.email?.lowercased() == "charlie@example.test" })
        #expect(charlie.profile.oauthClientKey == .enterprise)
        #expect(charlie.attentionMessage == nil)
        if case let .antigravity(charlieCreds)? = charlie.credentials {
            // Empty oauthClientKey in stored credentials marks Charlie as inferred for single alternate-client fallback.
            #expect(charlieCreds.oauthClientKey.isEmpty)
        } else {
            Issue.record("Expected Antigravity credentials for Charlie")
        }

        let subReqs = await subprocessMock.requests()
        #expect(subReqs.allSatisfy { String(decoding: $0.stdinData ?? Data(), as: UTF8.self).hasPrefix("find-generic-password") })
        #expect(trackedURLs.compactMap { FileFingerprintHelper.fingerprint(for: $0) } == beforeFingerprints)
    }

    @Test("OAuth client provider precedence and pre-refresh via local config file in fetchQuota")
    func oauthClientProviderPrecedenceAndFetchQuotaPreRefresh() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let localConfigURL = env.oauthClientConfigFileURL
        try FileManager.default.createDirectory(at: localConfigURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        // 1. Empty provider returns nil when no injected, env var, or local file config exists.
        let emptyProvider = CompositeAntigravityOAuthClientProvider(
            environmentVariables: [:],
            localConfigFileURL: localConfigURL
        )
        let emptyEnt = try await emptyProvider.clientConfig(for: .enterprise)
        let emptyGCP = try await emptyProvider.clientConfig(for: .gcp)
        #expect(emptyEnt == nil)
        #expect(emptyGCP == nil)

        let missingDescription = AntigravityOAuthError.missingClientConfig(.enterprise).errorDescription ?? ""
        // Keychain-only OAuth clients: the guidance points at Turna's Keychain-backed settings and the env var
        // fallback, and must never send users to hand-write a plaintext antigravity-oauth-clients.json on disk.
        #expect(missingDescription.contains("antigravity_enterprise"))
        #expect(missingDescription.contains("Keychain"))
        #expect(missingDescription.contains("TURNA_ANTIGRAVITY_ENTERPRISE_CLIENT_ID"))
        #expect(missingDescription.contains("TURNA_ANTIGRAVITY_ENTERPRISE_CLIENT_SECRET"))
        #expect(!missingDescription.contains("antigravity-oauth-clients.json"))
        #expect(!missingDescription.lowercased().contains(".json"))
        let missingGCPDescription = AntigravityOAuthError.missingClientConfig(.gcp).errorDescription ?? ""
        #expect(missingGCPDescription.contains("antigravity_gcp"))
        #expect(missingGCPDescription.contains("TURNA_ANTIGRAVITY_GCP_CLIENT_ID"))
        #expect(!missingGCPDescription.lowercased().contains(".json"))

        // 2. Precedence: injected > env vars > localConfigFileURL.
        try jsonData([
            "antigravity_enterprise": [
                "client_id": "SYNTHETIC_FILE_ENT_ID",
                "client_secret": "SYNTHETIC_FILE_ENT_SECRET",
            ],
        ]).write(to: localConfigURL)
        let rawFromFile = try await emptyProvider.clientConfig(for: .enterprise)
        let fromFile = try #require(rawFromFile)
        #expect(fromFile.clientID == "SYNTHETIC_FILE_ENT_ID")
        #expect(fromFile.clientSecret == "SYNTHETIC_FILE_ENT_SECRET")
        let missingGCP = try await emptyProvider.clientConfig(for: .gcp)
        #expect(missingGCP == nil)

        let envProvider = CompositeAntigravityOAuthClientProvider(
            environmentVariables: [
                "TURNA_ANTIGRAVITY_ENTERPRISE_CLIENT_ID": "SYNTHETIC_ENV_ENT_ID",
                "TURNA_ANTIGRAVITY_ENTERPRISE_CLIENT_SECRET": "SYNTHETIC_ENV_ENT_SECRET",
            ],
            localConfigFileURL: localConfigURL
        )
        let rawFromEnv = try await envProvider.clientConfig(for: .enterprise)
        let fromEnv = try #require(rawFromEnv)
        #expect(fromEnv.clientID == "SYNTHETIC_ENV_ENT_ID")
        #expect(fromEnv.clientSecret == "SYNTHETIC_ENV_ENT_SECRET")

        let injectedConfig = AntigravityOAuthClientConfig(
            clientKey: .enterprise,
            clientID: "SYNTHETIC_INJECTED_ENT_ID",
            clientSecret: "SYNTHETIC_INJECTED_ENT_SECRET"
        )
        let injectedProvider = CompositeAntigravityOAuthClientProvider(
            injected: [.enterprise: injectedConfig],
            environmentVariables: [
                "TURNA_ANTIGRAVITY_ENTERPRISE_CLIENT_ID": "SYNTHETIC_ENV_ENT_ID",
                "TURNA_ANTIGRAVITY_ENTERPRISE_CLIENT_SECRET": "SYNTHETIC_ENV_ENT_SECRET",
            ],
            localConfigFileURL: localConfigURL
        )
        let rawFromInjected = try await injectedProvider.clientConfig(for: .enterprise)
        let fromInjected = try #require(rawFromInjected)
        #expect(fromInjected.clientID == "SYNTHETIC_INJECTED_ENT_ID")
        #expect(fromInjected.clientSecret == "SYNTHETIC_INJECTED_ENT_SECRET")

        // 3. Default AntigravityAdapter() pre-refreshes an expired token using localConfigFileURL inside the sandbox.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let transport = MockHTTPTransport { request, _ in
            if request.url == AntigravityProtocolConstants.googleTokenEndpoint {
                return HTTPResponse(statusCode: 200, body: Data(#"{"access_token":"SYNTHETIC_FRESH_ACCESS","expires_in":3600,"token_type":"Bearer"}"#.utf8))
            }
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-default","currentTier":{"id":"pro-tier","name":"Pro"}}"#.utf8))
            }
            if request.url.path.contains("retrieveUserQuotaSummary") {
                return HTTPResponse(statusCode: 200, body: Data("{}".utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(#"{"models":{"gemini-4-pro":{"displayName":"Gemini 4 Pro","quotaInfo":{"remainingFraction":0.80}}}}"#.utf8))
        }

        let freshEnv = AntigravityEnvironment.sandbox(rootDirectory: root.appendingPathComponent("fresh-env", isDirectory: true))
        try FileManager.default.createDirectory(
            at: freshEnv.oauthClientConfigFileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try jsonData([
            "antigravity_enterprise": [
                "client_id": "SYNTHETIC_SANDBOX_FILE_ENT_ID",
                "client_secret": "SYNTHETIC_SANDBOX_FILE_ENT_SECRET",
            ],
        ]).write(to: freshEnv.oauthClientConfigFileURL)

        let adapter = AntigravityAdapter(
            environment: freshEnv,
            keychainStore: keychain,
            httpTransport: transport,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        let expiredAccount = makeProfile(id: "agy-exp", email: "exp@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(-300))
        try await keychain.writeCredentials(
            .antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_EXPIRED_ACCESS", refreshToken: "SYNTHETIC_REFRESH_EXP", expiresAt: now.addingTimeInterval(-300), oauthClientKey: "antigravity_enterprise")),
            slotID: expiredAccount.credentialSlotID
        )

        let snap = try await adapter.fetchQuota(for: expiredAccount)
        #expect(abs(snap.primaryWindow.remainingFraction - 0.80) < 1e-6)
        let sent = await transport.requests()
        #expect(sent.first?.url == AntigravityProtocolConstants.googleTokenEndpoint)
        let tokenBody = String(decoding: sent.first?.body ?? Data(), as: UTF8.self)
        let envClientID = ProcessInfo.processInfo.environment["TURNA_ANTIGRAVITY_ENTERPRISE_CLIENT_ID"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let envClientSecret = ProcessInfo.processInfo.environment["TURNA_ANTIGRAVITY_ENTERPRISE_CLIENT_SECRET"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let expectedClientID = (envClientID?.isEmpty == false && envClientSecret?.isEmpty == false)
            ? envClientID!
            : "SYNTHETIC_SANDBOX_FILE_ENT_ID"
        #expect(tokenBody.contains(expectedClientID))
    }

    @Test("AntigravityOAuthClientConfigStore stores secrets in Keychain without plaintext files, overrides env vars, imports JSON, and migrates env/legacy into Keychain")
    func oauthClientConfigStoreSaveImportAndEnvMigration() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let keychain = InMemoryKeychainStore()
        let envVars = [
            "TURNA_ANTIGRAVITY_ENTERPRISE_CLIENT_ID": "SYNTHETIC_ENV_ENT_ID",
            "TURNA_ANTIGRAVITY_ENTERPRISE_CLIENT_SECRET": "SYNTHETIC_ENV_ENT_SECRET",
            "TURNA_ANTIGRAVITY_GCP_CLIENT_ID": "SYNTHETIC_ENV_GCP_ID",
            "TURNA_ANTIGRAVITY_GCP_CLIENT_SECRET": "SYNTHETIC_ENV_GCP_SECRET",
        ]

        // 1. Save enterprise channel via store -> persists in Keychain, writes ZERO plaintext JSON file,
        //    and takes immediate precedence over existing env vars!
        let store = AntigravityOAuthClientConfigStore(
            keychainStore: keychain,
            legacyConfigFileURL: env.oauthClientConfigFileURL,
            environmentVariables: envVars
        )
        try await store.save(
            AntigravityOAuthClientConfig(
                clientKey: .enterprise,
                clientID: "SYNTHETIC_KEYCHAIN_OVERRIDE_ENT_ID",
                clientSecret: "SYNTHETIC_KEYCHAIN_OVERRIDE_ENT_SECRET"
            )
        )
        #expect(!FileManager.default.fileExists(atPath: env.oauthClientConfigFileURL.path))

        let providerWithEnv = CompositeAntigravityOAuthClientProvider(
            keychainStore: keychain,
            environmentVariables: envVars,
            localConfigFileURL: env.oauthClientConfigFileURL
        )
        let activeEnt = try await providerWithEnv.clientConfig(for: .enterprise)
        let activeGCP = try await providerWithEnv.clientConfig(for: .gcp)
        #expect(activeEnt?.clientID == "SYNTHETIC_KEYCHAIN_OVERRIDE_ENT_ID")
        #expect(activeGCP?.clientID == "SYNTHETIC_ENV_GCP_ID")

        // 2. Startup migration migrates GCP from env into Keychain without overwriting enterprise
        //    and without creating any plaintext JSON file on disk.
        let migrated = try await store.migrateToKeychainIfNeeded()
        #expect(migrated == [.gcp])
        #expect(!FileManager.default.fileExists(atPath: env.oauthClientConfigFileURL.path))

        // Subsequent GUI launch without env vars resolves both channels directly from Keychain
        let postMigrationProvider = CompositeAntigravityOAuthClientProvider(
            keychainStore: keychain,
            environmentVariables: [:],
            localConfigFileURL: env.oauthClientConfigFileURL
        )
        let entAfterMigrate = try await postMigrationProvider.clientConfig(for: .enterprise)
        let gcpAfterMigrate = try await postMigrationProvider.clientConfig(for: .gcp)
        #expect(entAfterMigrate?.clientID == "SYNTHETIC_KEYCHAIN_OVERRIDE_ENT_ID")
        #expect(gcpAfterMigrate?.clientID == "SYNTHETIC_ENV_GCP_ID")

        // 3. Import from external JSON file writes strictly to Keychain (zero plaintext copy in App Support)
        let externalFile = root.appendingPathComponent("exported-clients.json")
        try jsonData([
            "antigravity_enterprise": [
                "client_id": "SYNTHETIC_IMPORTED_ENT_ID",
                "client_secret": "SYNTHETIC_IMPORTED_ENT_SECRET",
            ],
            "antigravity_gcp": [
                "client_id": "SYNTHETIC_IMPORTED_GCP_ID",
                "client_secret": "SYNTHETIC_IMPORTED_GCP_SECRET",
            ],
        ]).write(to: externalFile)

        let freshEnv = AntigravityEnvironment.sandbox(rootDirectory: root.appendingPathComponent("import-target", isDirectory: true))
        let freshKeychain = InMemoryKeychainStore()
        let freshStore = AntigravityOAuthClientConfigStore(
            keychainStore: freshKeychain,
            legacyConfigFileURL: freshEnv.oauthClientConfigFileURL,
            environmentVariables: [:]
        )
        let imported = try await freshStore.importFromFile(at: externalFile)
        #expect(imported == [.enterprise, .gcp])
        #expect(await freshStore.configuredChannels() == [.enterprise, .gcp])
        #expect(!FileManager.default.fileExists(atPath: freshEnv.oauthClientConfigFileURL.path))
    }

    @Test("Authoritative quota summary, 3P isolation, cadence selection, and clean model family aggregation")
    func quotaSummaryGroupsAndModelFilteringDeduplication() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()

        // Part A: fetchAvailableModels filtering & clean family aggregation (when summary only carries bankedResets).
        let modelsTransport = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-models","paidTier":{"id":"ultra-tier","name":"Ultra"}}"#.utf8))
            }
            if request.url.path.contains("retrieveUserQuotaSummary") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"bankedResets":2}"#.utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(#"""
            {
              "models": {
                "tab_jump_flash_lite_preview": {"displayName": "Tab Jump", "quotaInfo": {"remainingFraction": 1.0}},
                "chat_internal_helper": {"displayName": "Chat Helper", "quotaInfo": {"remainingFraction": 1.0}},
                "internal_flag_model": {"isInternal": true, "displayName": "Internal Flag", "quotaInfo": {"remainingFraction": 0.1}},
                "internal_provider_model": {"apiProvider": "API_PROVIDER_INTERNAL", "displayName": "Internal Provider", "quotaInfo": {"remainingFraction": 0.1}},
                "disabled_flag_model": {"disabled": true, "displayName": "Disabled Flag", "quotaInfo": {"remainingFraction": 0.1}},
                "gemini-4-disabled": {"displayName": "Gemini 4 Disabled", "quotaInfo": {"remainingFraction": 0.1}},
                "claude_disabled": {"displayName": "Claude Disabled", "quotaInfo": {"remainingFraction": 0.1}},
                "gemini-flash-worker-agy": {"displayName": "Flash Worker", "quotaInfo": {"remainingFraction": 0.1}},
                "gemini-3-pro-exp": {"displayName": "Gemini 3 Pro Exp", "quotaInfo": {"remainingFraction": 0.1}},
                "gemini-3-pro-agent": {"displayName": "Gemini 3 Pro Agent", "quotaInfo": {"remainingFraction": 0.1}},
                "gemini-1.5-pro": {"displayName": "Gemini 1.5 Pro", "quotaInfo": {"remainingFraction": 0.1}},
                "gemini-2.5-flash": {"displayName": "Gemini 2.5 Flash", "quotaInfo": {"remainingFraction": 0.1}},
                "unnamed_hidden": {"quotaInfo": {"remainingFraction": 0.2}},
                "unnamed_recommended": {"recommended": true, "quotaInfo": {"remainingFraction": 0.95}},
                "flash_lite_a": {"displayName": "Gemini 3.5 Flash Lite", "quotaInfo": {"remainingFraction": 0.90, "resetTime": "2026-12-06T15:00:00Z"}},
                "flash_lite_b": {"displayName": "Gemini 3.5 Flash Lite (Low)", "quotaInfo": {"remainingFraction": 0.55, "resetTime": "2026-12-06T14:00:00Z"}},
                "flash_lite_c": {"displayName": "Gemini  3.5 Flash Lite (High) ", "quotaInfo": {"remainingFraction": 0.55, "resetTime": "2026-12-06T11:00:00Z"}},
                "flash_lite_d": {"displayName": "Gemini 3.5 Flash Lite (Tiered)", "quotaInfo": {"remainingFraction": 1.00, "resetTime": "2026-12-06T16:00:00Z"}},
                "claude-sonnet-5-5-thinking": {"displayName": "Claude Sonnet 5.5 (Thinking)", "quotaInfo": {"remainingFraction": 0.70, "resetTime": "2026-12-06T13:00:00Z"}},
                "claude-sonnet-5-5-high": {"displayName": "Claude Sonnet 5.5 (High)", "quotaInfo": {"remainingFraction": 0.80, "resetTime": "2026-12-06T12:00:00Z"}},
                "gemini-4-neon-xhigh": {"displayName": "Gemini 4 Neon (XHigh)", "quotaInfo": {"remainingFraction": 0.85, "resetTime": "2026-12-06T13:00:00Z"}},
                "gemini-4-neon-medium": {"displayName": "Gemini 4 Neon (Medium)", "quotaInfo": {"remainingFraction": 0.90, "resetTime": "2026-12-06T12:30:00Z"}}
              }
            }
            """#.utf8))
        }

        let adapterA = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root.appendingPathComponent("a", isDirectory: true)),
            keychainStore: keychain,
            httpTransport: modelsTransport,
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        let acctA = makeProfile(id: "agy-filter", email: "filter@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(.antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_ACCESS", refreshToken: "SYNTHETIC_R", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_enterprise")), slotID: acctA.credentialSlotID)

        let snapA = try await adapterA.fetchQuota(for: acctA)
        #expect(snapA.source == .cloudcodeModels)
        #expect(snapA.resetCredits?.availableCount == 2)
        let bucketIDs = Set(snapA.modelBuckets.map(\.bucketID))
        #expect(!bucketIDs.contains("tab_jump_flash_lite_preview"))
        #expect(!bucketIDs.contains("chat_internal_helper"))
        #expect(!bucketIDs.contains("internal_flag_model"))
        #expect(!bucketIDs.contains("internal_provider_model"))
        #expect(!bucketIDs.contains("disabled_flag_model"))
        #expect(!bucketIDs.contains("gemini-4-disabled"))
        #expect(!bucketIDs.contains("claude_disabled"))
        #expect(!bucketIDs.contains("gemini-flash-worker-agy"))
        #expect(!bucketIDs.contains("gemini-3-pro-exp"))
        #expect(!bucketIDs.contains("gemini-3-pro-agent"))
        #expect(!bucketIDs.contains("gemini-1.5-pro"))
        #expect(!bucketIDs.contains("gemini-2.5-flash"))
        #expect(!bucketIDs.contains("unnamed_hidden"))
        #expect(bucketIDs.contains("unnamed_recommended"))
        let flashBuckets = snapA.modelBuckets.filter { $0.displayName == "Gemini 3.5 Flash Lite" }
        #expect(flashBuckets.count == 1)
        #expect(flashBuckets.first?.bucketID == "flash_lite_c")
        #expect(abs((flashBuckets.first?.window.remainingFraction ?? 0) - 0.55) < 1e-6)

        let claudeBuckets = snapA.modelBuckets.filter { $0.displayName == "Claude Sonnet 5.5" }
        #expect(claudeBuckets.count == 1)
        #expect(abs((claudeBuckets.first?.window.remainingFraction ?? 0) - 0.70) < 1e-6)
        // Earliest resetsAt (12:00Z from high variant) preserved alongside tightest remainingFraction (0.70 from thinking variant).
        let expectedClaudeReset = try #require(ISO8601DateFormatter().date(from: "2026-12-06T12:00:00Z"))
        #expect(claudeBuckets.first?.window.resetsAt == expectedClaudeReset)

        let neonBuckets = snapA.modelBuckets.filter { $0.displayName == "Gemini 4 Neon" }
        #expect(neonBuckets.count == 1)
        #expect(abs((neonBuckets.first?.window.remainingFraction ?? 0) - 0.85) < 1e-6)

        // Part B: Authoritative retrieveUserQuotaSummary with response/summary/remaining wrappers,
        // explicit 5h vs 7d cadence even when 7d is tighter than 5h, proto3 omitted 0.0, disabled skip,
        // and [3P ISOLATION] dropping Claude/GPT summary buckets when available models has zero Claude/GPT!
        let summaryTransport = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-summary","currentTier":{"id":"g1-pro-tier","name":"Pro"}}"#.utf8))
            }
            if request.url.path.contains("retrieveUserQuotaSummary") {
                return HTTPResponse(statusCode: 200, body: Data(#"""
                {
                  "response": {
                    "summary": {
                      "groups": [
                        {
                          "displayName": "Claude Group",
                          "buckets": [
                            {"bucketId": "claude-5h", "displayName": "Claude 5h", "window": "5h", "resetTime": "2026-12-06T12:00:00Z", "bankedResets": 1}
                          ]
                        },
                        {
                          "displayName": "Gemini Group",
                          "buckets": [
                            {"bucketId": "gemini-5h", "displayName": "Gemini 5h", "window": "5h", "remaining": {"remainingFraction": 0.82}, "resetTime": "2026-12-06T14:00:00Z", "bankedResets": 2},
                            {"bucketId": "gemini-disabled", "displayName": "Gemini Disabled", "window": "5h", "disabled": true, "remainingFraction": 0.01}
                          ]
                        }
                      ],
                      "buckets": [
                        {"bucketId": "gemini-7d", "displayName": "Gemini Weekly", "window": "7d", "remainingFraction": 0.15, "resetTime": "2026-12-12T00:00:00Z"},
                        {"bucketId": "gemini-proto3-zero", "displayName": "Gemini Depleted", "window": "7d"}
                      ]
                    }
                  }
                }
                """#.utf8))
            }
            // Non-empty model map containing ZERO Claude/GPT models -> triggers [3P ISOLATION].
            return HTTPResponse(statusCode: 200, body: Data(#"{"models":{"gemini-4-neon":{"displayName":"Gemini 4 Neon","quotaInfo":{"remainingFraction":0.95}}}}"#.utf8))
        }

        let adapterB = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root.appendingPathComponent("b", isDirectory: true)),
            keychainStore: keychain,
            httpTransport: summaryTransport,
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        let snapB = try await adapterB.fetchQuota(for: acctA)
        #expect(snapB.source == .cloudcodeSummary)
        // claude-5h dropped by [3P ISOLATION], gemini-disabled skipped, gemini-proto3-zero kept as 0.0 (bucketId + window present).
        let snapBBucketIDs = Set(snapB.modelBuckets.map(\.bucketID))
        #expect(!snapBBucketIDs.contains("claude-5h"))
        #expect(!snapBBucketIDs.contains("gemini-disabled"))
        #expect(snapBBucketIDs == ["gemini-5h", "gemini-7d", "gemini-proto3-zero"])
        // Explicit cadence: primaryWindow is 5h (0.82) even though 7d (0.0) is tighter!
        #expect(abs(snapB.primaryWindow.remainingFraction - 0.82) < 1e-6)
        #expect(snapB.primaryWindow.windowSeconds == 18_000)
        #expect(abs((snapB.secondaryWindow?.remainingFraction ?? 1.0) - 0.0) < 1e-6)
        #expect(snapB.secondaryWindow?.windowSeconds == 604_800)
        #expect(snapB.resetCredits?.availableCount == 3)
    }

    @Test("Jetski standalone update/rollback, deterministic device profile synthesis, and empty knownAccounts guard")
    func jetskiStandaloneDeterministicProfileAndEmptyGuard() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let fileStore = AtomicFileStore()

        // Seed existing jetski-standalone-oauth-token and google_accounts.json.
        let originalStandalone = try jsonData([
            "token": ["access_token": "SYNTHETIC_OLD_STANDALONE", "refresh_token": "SYNTHETIC_OLD_R", "token_type": "Bearer"],
            "auth_method": "consumer",
            "id_token_email": "old@example.test",
            "id_token": "SYNTHETIC_OLD_ID_TOKEN",
        ])
        try fileStore.writeData(originalStandalone, to: env.jetskiStandaloneOAuthTokenURL)
        try fileStore.writeData(try jsonData(["active": "old@example.test", "old": []]), to: env.googleAccountsURL)

        let subprocessMock = MockAgySubprocessRunner()
        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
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

        // Target with deviceProfile == nil gets a deterministic synthesized profile saved on updatedAccounts.
        let targetNoProfile = makeProfile(id: "agy-det-001", email: "det@example.test", clientKey: .enterprise, deviceProfile: nil, expiresAt: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(
            .antigravity(AntigravityOAuthCredentials(
                accessToken: "SYNTHETIC_DET_ACCESS",
                refreshToken: "SYNTHETIC_DET_REFRESH",
                idToken: "SYNTHETIC_DET_ID_TOKEN",
                expiresAt: now.addingTimeInterval(3600),
                oauthClientKey: "antigravity_enterprise"
            )),
            slotID: targetNoProfile.credentialSlotID
        )

        let switchResult = try await adapter.performAtomicSwitch(to: targetNoProfile, knownAccounts: [targetNoProfile], now: now)
        #expect(switchResult.liveFileFingerprints.count == 5)
        #expect(switchResult.liveFileFingerprints[env.jetskiStandaloneOAuthTokenURL.standardizedFileURL.path] != nil)

        let synthesized = try #require(switchResult.updatedAccounts.first(where: { $0.id == targetNoProfile.id })?.deviceProfile)
        #expect(synthesized.machineId.count == 64)
        #expect(synthesized.macMachineId.count == 64)
        #expect(UUID(uuidString: synthesized.devDeviceId) != nil)
        #expect(synthesized.serviceMachineId == synthesized.devDeviceId)
        #expect(synthesized.sqmId.hasPrefix("{") && synthesized.sqmId.hasSuffix("}"))

        // Verify deterministic across independent runs.
        let env2 = AntigravityEnvironment.sandbox(rootDirectory: root.appendingPathComponent("second", isDirectory: true))
        let adapter2 = AntigravityAdapter(environment: env2, keychainStore: keychain, subprocessRunner: MockAgySubprocessRunner(), logger: TurnaLogger(logFileURL: nil), clock: { now })
        let switchResult2 = try await adapter2.performAtomicSwitch(to: targetNoProfile, knownAccounts: [targetNoProfile], now: now)
        #expect(switchResult2.updatedAccounts.first(where: { $0.id == targetNoProfile.id })?.deviceProfile == synthesized)

        // Verify Keychain auth_method == "consumer" and jetski-standalone-oauth-token updated with id_token.
        let rawKeychainData = await subprocessMock.keychainValue(service: "gemini", account: "antigravity")
        let keychainData = try #require(rawKeychainData)
        let keychainObj = try decodeGoKeyringBase64JSON(keychainData)
        #expect(keychainObj["auth_method"] as? String == "consumer")
        #expect(keychainObj["id_token_email"] as? String == "det@example.test")

        let standaloneRaw = try JSONSerialization.jsonObject(with: Data(contentsOf: env.jetskiStandaloneOAuthTokenURL))
        let standaloneObj = try #require(standaloneRaw as? [String: Any])
        #expect((standaloneObj["token"] as? [String: Any])?["access_token"] as? String == "SYNTHETIC_DET_ACCESS")
        #expect(standaloneObj["auth_method"] as? String == "consumer")
        #expect(standaloneObj["id_token_email"] as? String == "det@example.test")
        #expect(standaloneObj["id_token"] as? String == "SYNTHETIC_DET_ID_TOKEN")

        // Rollback restores jetski-standalone-oauth-token when storage.json fails mid-switch.
        let targetOther = makeProfile(id: "agy-det-002", email: "other@example.test", clientKey: .gcp, deviceProfile: nil, expiresAt: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(
            .antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_OTHER_ACCESS", refreshToken: "SYNTHETIC_OTHER_R", idToken: "SYNTHETIC_OTHER_ID", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_gcp")),
            slotID: targetOther.credentialSlotID
        )
        let failingStore = AtomicFileStore(beforeRenameHook: { tempURL in
            if tempURL.lastPathComponent.contains("storage.json") { throw SyntheticSwitchError.injectedMidStepFailure }
        })
        let failingAdapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            fileStore: failingStore,
            rollbackFileStore: AtomicFileStore(),
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        do {
            _ = try await failingAdapter.performAtomicSwitch(to: targetOther, knownAccounts: [targetNoProfile, targetOther], now: now)
            Issue.record("Expected mid-step failure")
        } catch let error as ProviderAdapterError {
            guard case let .switchTransactionFailed(step, rolledBack, _) = error else { Issue.record("Unexpected error: \(error)"); return }
            #expect(step == "write-storage-json" && rolledBack)
        }
        let rolledBackRaw = try JSONSerialization.jsonObject(with: Data(contentsOf: env.jetskiStandaloneOAuthTokenURL))
        let rolledBackStandalone = try #require(rolledBackRaw as? [String: Any])
        #expect((rolledBackStandalone["token"] as? [String: Any])?["access_token"] as? String == "SYNTHETIC_DET_ACCESS")
        #expect(rolledBackStandalone["id_token"] as? String == "SYNTHETIC_DET_ID_TOKEN")
    }

    @Test("AntigravityToolsImporter supports 4-key device_profile, expiry_timestamp, current_agy_account_id, token.project_id, and go-keyring-base64")
    func antigravityToolsATSchemaAndGoKeyringImport() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let accountsDir = env.antigravityToolsDirURL.appendingPathComponent("accounts", isDirectory: true)
        try FileManager.default.createDirectory(at: accountsDir, withIntermediateDirectories: true)

        let agyActiveUUID = "33333333-cccc-4ccc-8ccc-333333333333"
        let ideActiveUUID = "44444444-dddd-4ddd-8ddd-444444444444"
        try jsonData([
            "current_agy_account_id": agyActiveUUID,
            "current_account_id": ideActiveUUID,
            "accounts": [
                ["id": agyActiveUUID, "email": "agy-active@example.test", "name": "Agy Active"],
                ["id": ideActiveUUID, "email": "ide-active@example.test", "name": "IDE Active"],
            ],
        ]).write(to: env.antigravityToolsDirURL.appendingPathComponent("accounts.json", isDirectory: false))

        let devID = "77777777-7777-4777-8777-777777777777"
        let toolsExpiry = Int(now.addingTimeInterval(900).timeIntervalSince1970)
        try jsonData([
            "email": "agy-active@example.test",
            "token": [
                "access_token": "SYNTHETIC_AT_ACCESS",
                "refresh_token": "SYNTHETIC_AT_REFRESH",
                "expiry_timestamp": toolsExpiry,
                "project_id": "proj-from-token-dict",
            ],
            "device_profile": [
                "machine_id": String(repeating: "1", count: 64),
                "mac_machine_id": String(repeating: "2", count: 64),
                "dev_device_id": devID,
                "sqm_id": "{\(devID.uppercased())}",
            ],
        ]).write(to: accountsDir.appendingPathComponent("\(agyActiveUUID).json", isDirectory: false))

        try jsonData([
            "email": "ide-active@example.test",
            "token": [
                "access_token": "SYNTHETIC_IDE_ACCESS",
                "refresh_token": "SYNTHETIC_IDE_REFRESH",
                "expiry_timestamp": Int64(now.addingTimeInterval(1200).timeIntervalSince1970 * 1000),
            ],
            "oauth_client_key": "antigravity_gcp",
        ]).write(to: accountsDir.appendingPathComponent("\(ideActiveUUID).json", isDirectory: false))

        // Live Keychain uses go-keyring-base64: nested JSON with auth_method=consumer & id_token_email.
        let liveExpiryISO = now.addingTimeInterval(3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let goKeyringPayload = try encodeGoKeyringBase64JSON([
            "token": [
                "access_token": "SYNTHETIC_LIVE_GO_KEYRING_ACCESS",
                "refresh_token": "SYNTHETIC_LIVE_GO_KEYRING_REFRESH",
                "token_type": "Bearer",
                "expiry": liveExpiryISO,
                "expires_in": 3600,
            ],
            "auth_method": "consumer",
            "id_token_email": "agy-active@example.test",
        ])
        let subprocessMock = MockAgySubprocessRunner(initialKeychain: ["gemini::antigravity": goKeyringPayload])

        let importer = AntigravityToolsImporter(
            environment: env,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: subprocessMock),
            logger: TurnaLogger(logFileURL: nil)
        )

        let candidates = try await importer.scanCandidates(now: now)
        #expect(candidates.count == 2)

        let agyActive = try #require(candidates.first { $0.profile.email == "agy-active@example.test" })
        #expect(agyActive.isCurrentlyActiveInSource)
        #expect(agyActive.profile.cloudCompanionProjectID == "proj-from-token-dict")
        #expect(agyActive.profile.deviceProfile?.machineId == String(repeating: "1", count: 64))
        #expect(agyActive.profile.deviceProfile?.serviceMachineId == devID)
        #expect(agyActive.profile.oauthClientKey == .enterprise)
        if case let .antigravity(creds)? = agyActive.credentials {
            #expect(creds.accessToken == "SYNTHETIC_LIVE_GO_KEYRING_ACCESS")
            #expect(creds.oauthClientKey == "antigravity_enterprise")
        } else {
            Issue.record("Expected antigravity credentials")
        }

        let ideActive = try #require(candidates.first { $0.profile.email == "ide-active@example.test" })
        #expect(!ideActive.isCurrentlyActiveInSource)
        #expect(ideActive.profile.oauthClientKey == .gcp)
        #expect(ideActive.profile.tokenExpiresAt != nil)
    }

    @Test("5-tier HTTP 403 classification and graceful summary 403 degradation")
    func fiveTierForbiddenClassificationAndSummaryDegradation() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let acct = makeProfile(id: "agy-403", email: "403@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(
            .antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_403_TOKEN", refreshToken: "SYNTHETIC_R", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_enterprise")),
            slotID: acct.credentialSlotID
        )

        // Tier 1: location_unsupported -> non-quarantining .unsupportedOperation
        let geoAdapter = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root.appendingPathComponent("geo", isDirectory: true)),
            keychainStore: keychain,
            httpTransport: MockHTTPTransport { _, _ in
                HTTPResponse(statusCode: 403, body: Data(#"{"error":{"message":"User location is not supported for this service."}}"#.utf8))
            },
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        do {
            _ = try await geoAdapter.fetchQuota(for: acct)
            Issue.record("Expected .unsupportedOperation for location_unsupported")
        } catch let error as ProviderAdapterError {
            guard case .unsupportedOperation = error else { Issue.record("Unexpected error: \(error)"); return }
        }

        // Tier 2: TOS/ban -> .quarantinable(.accountSuspended)
        let banAdapter = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root.appendingPathComponent("ban", isDirectory: true)),
            keychainStore: keychain,
            httpTransport: MockHTTPTransport { _, _ in
                HTTPResponse(statusCode: 403, body: Data(#"{"error":{"status":"PERMISSION_DENIED","message":"Account rejected due to tos_violation"}}"#.utf8))
            },
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        do {
            _ = try await banAdapter.fetchQuota(for: acct)
            Issue.record("Expected .quarantinable(.accountSuspended)")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, _) = error else { Issue.record("Unexpected error: \(error)"); return }
            #expect(reason == .accountSuspended)
        }

        // Tier 3: Validation challenge -> .quarantinable(.validationBlocked)
        let verifyAdapter = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root.appendingPathComponent("verify", isDirectory: true)),
            keychainStore: keychain,
            httpTransport: MockHTTPTransport { _, _ in
                HTTPResponse(statusCode: 403, body: Data(#"{"error":{"message":"Please verify your account before continuing."}}"#.utf8))
            },
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        do {
            _ = try await verifyAdapter.fetchQuota(for: acct)
            Issue.record("Expected .quarantinable(.validationBlocked)")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, _) = error else { Issue.record("Unexpected error: \(error)"); return }
            #expect(reason == .validationBlocked)
        }

        // Tier 4: Generic 403 on retrieveUserQuotaSummary degrades gracefully to fetchAvailableModels.
        let summary403Adapter = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root.appendingPathComponent("sum403", isDirectory: true)),
            keychainStore: keychain,
            httpTransport: MockHTTPTransport { request, _ in
                if request.url.path.contains("loadCodeAssist") {
                    return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-sum403","currentTier":{"id":"helium"}}"#.utf8))
                }
                if request.url.path.contains("retrieveUserQuotaSummary") {
                    return HTTPResponse(statusCode: 403, body: Data(#"{"error":"forbidden"}"#.utf8))
                }
                return HTTPResponse(statusCode: 200, body: Data(#"{"models":{"gemini-4-hydrogen":{"displayName":"Gemini 4 Hydrogen (High)","quotaInfo":{"remainingFraction":0.66}}}}"#.utf8))
            },
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        let degradedSnap = try await summary403Adapter.fetchQuota(for: acct)
        #expect(degradedSnap.tier == .ultra)
        #expect(degradedSnap.source == .cloudcodeModels)
        #expect(degradedSnap.modelBuckets.first?.displayName == "Gemini 4 Hydrogen")
        #expect(abs(degradedSnap.primaryWindow.remainingFraction - 0.66) < 1e-6)
        #expect(degradedSnap.partialError != nil)
    }

    @Test("loadCodeAssist always called with cached network fallback and upstream tier mapping")
    func loadCodeAssistAlwaysCalledAndTierMapping() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()

        let failLoadCodeAssist = FallbackModeBox()
        let transport = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                if failLoadCodeAssist.current() == .primaryAndSandboxDown {
                    return HTTPResponse(statusCode: 503)
                }
                let token = request.headers["Authorization"] ?? ""
                if token.contains("T_STD") {
                    return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-std","currentTier":{"id":"standard-tier"}}"#.utf8))
                }
                if token.contains("T_HELIUM") {
                    return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-h","paidTier":{"id":"helium-2026"}}"#.utf8))
                }
                if token.contains("T_STARTER") {
                    return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-s","currentTier":{"id":"starter"}}"#.utf8))
                }
                if token.contains("T_PREM") {
                    return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-p","currentTier":{"id":"premium"}}"#.utf8))
                }
                if token.contains("T_VERTEX") {
                    return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-v","currentTier":{"id":"vertex-enterprise"}}"#.utf8))
                }
                if token.contains("T_ALLOWED") {
                    return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-al","allowedTiers":[{"id":"advanced-tier","isDefault":true}]}"#.utf8))
                }
                return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-empty"}"#.utf8))
            }
            if request.url.path.contains("retrieveUserQuotaSummary") {
                return HTTPResponse(statusCode: 200, body: Data("{}".utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(#"{"models":{"gemini-3.8-flash":{"displayName":"Gemini 3.8 Flash","quotaInfo":{"remainingFraction":0.75}}}}"#.utf8))
        }

        let adapter = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root),
            keychainStore: keychain,
            httpTransport: transport,
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        let cases: [(id: String, token: String, expected: SubscriptionTier)] = [
            ("t-std", "T_STD", .enterprise),
            ("t-helium", "T_HELIUM", .ultra),
            ("t-starter", "T_STARTER", .free),
            ("t-prem", "T_PREM", .pro),
            ("t-vertex", "T_VERTEX", .enterprise),
            ("t-allowed", "T_ALLOWED", .pro),
            ("t-default", "T_DEFAULT", .free),
        ]

        for entry in cases {
            let profile = makeProfile(id: entry.id, email: "\(entry.id)@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(3600))
            try await keychain.writeCredentials(
                .antigravity(AntigravityOAuthCredentials(accessToken: entry.token, refreshToken: "SYNTHETIC_R", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_enterprise")),
                slotID: profile.credentialSlotID
            )
            let snap = try await adapter.fetchQuota(for: profile)
            #expect(snap.tier == entry.expected)
        }

        // Calling fetchQuota again immediately still calls loadCodeAssist (no 6h skip cache).
        let stdProfile = makeProfile(id: "t-std", email: "t-std@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(3600))
        let countBefore = (await transport.requests()).filter { $0.url.path.contains("loadCodeAssist") }.count
        _ = try await adapter.fetchQuota(for: stdProfile)
        let countAfter = (await transport.requests()).filter { $0.url.path.contains("loadCodeAssist") }.count
        #expect(countAfter == countBefore + 1)

        // When loadCodeAssist hits transient 5xx on all endpoints, cached projectID & tier are used as fallback!
        failLoadCodeAssist.set(.primaryAndSandboxDown)
        let fallbackSnap = try await adapter.fetchQuota(for: stdProfile)
        #expect(fallbackSnap.tier == .enterprise)
        #expect(abs(fallbackSnap.primaryWindow.remainingFraction - 0.75) < 1e-6)
    }

    @Test("OAuth scopes, invalid_grant 300ms retry, inferred alternate client fallback, and loopback preconnect handling")
    func oauthScopesInvalidGrantRetryInferredFallbackAndLoopback() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // 1. OAuth authorization URL includes openid, aicode, and include_granted_scopes=true.
        let helper = AntigravityOAuthHelper(httpTransport: MockHTTPTransport { _, _ in HTTPResponse(statusCode: 200) }, clock: { now })
        let syntheticEnterpriseConfig = AntigravityOAuthClientConfig(
            clientKey: .enterprise,
            clientID: "SYNTHETIC_ENTERPRISE_CLIENT_ID",
            clientSecret: "SYNTHETIC_ENTERPRISE_CLIENT_SECRET"
        )
        let session = try helper.makeAuthorizationSession(
            clientConfig: syntheticEnterpriseConfig,
            redirectPort: 54321,
            state: "test-state-1",
            codeVerifier: "test-verifier-1234567890"
        )
        let authQuery = URLComponents(url: session.authorizationURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let scopeParam = authQuery.first(where: { $0.name == "scope" })?.value ?? ""
        #expect(scopeParam.contains("openid"))
        #expect(scopeParam.contains("https://www.googleapis.com/auth/aicode"))
        #expect(authQuery.first(where: { $0.name == "include_granted_scopes" })?.value == "true")

        // 2. Transient invalid_grant retries once after 300ms and succeeds on second attempt.
        let keychain = InMemoryKeychainStore()
        let invalidGrantTransport = MockHTTPTransport { _, index in
            if index == 0 {
                return HTTPResponse(statusCode: 400, body: Data(#"{"error":"invalid_grant","error_description":"temporary race"}"#.utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(#"{"access_token":"SYNTHETIC_RECOVERED_IG","expires_in":3600,"token_type":"Bearer"}"#.utf8))
        }
        let igAdapter = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root.appendingPathComponent("ig", isDirectory: true)),
            keychainStore: keychain,
            httpTransport: invalidGrantTransport,
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        let igAcct = makeProfile(id: "agy-ig", email: "ig@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(-60))
        try await keychain.writeCredentials(
            .antigravity(AntigravityOAuthCredentials(accessToken: "OLD", refreshToken: "SYNTHETIC_R", expiresAt: now.addingTimeInterval(-60), oauthClientKey: "antigravity_enterprise")),
            slotID: igAcct.credentialSlotID
        )
        _ = try await igAdapter.refreshCredentialsIfNeeded(for: igAcct, isActive: false, force: false, now: now)
        #expect((await invalidGrantTransport.requests()).count == 2)

        // 3. Inferred imported AT account (empty stored.oauthClientKey) retries alternate configured client once on unauthorized_client.
        let fallbackTransport = MockHTTPTransport { request, _ in
            let body = String(decoding: request.body ?? Data(), as: UTF8.self)
            if body.contains("SYNTHETIC_ENTERPRISE_CLIENT_ID") {
                return HTTPResponse(statusCode: 400, body: Data(#"{"error":"unauthorized_client"}"#.utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(#"{"access_token":"SYNTHETIC_GCP_FALLBACK_ACCESS","expires_in":3600,"token_type":"Bearer"}"#.utf8))
        }
        let fallbackAdapter = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root.appendingPathComponent("fb-client", isDirectory: true)),
            keychainStore: keychain,
            httpTransport: fallbackTransport,
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        let inferredAcct = AccountProfile(
            id: AccountID("agy-inferred"),
            provider: .antigravity,
            label: "inferred@example.test",
            email: "inferred@example.test",
            oauthClientKey: .enterprise,
            importSource: .antigravityTools,
            tokenExpiresAt: now.addingTimeInterval(-60)
        )
        try await keychain.writeCredentials(
            .antigravity(AntigravityOAuthCredentials(accessToken: "OLD", refreshToken: "SYNTHETIC_R", expiresAt: now.addingTimeInterval(-60), oauthClientKey: "")),
            slotID: inferredAcct.credentialSlotID
        )
        let refreshedInferred = try await fallbackAdapter.refreshCredentialsIfNeeded(for: inferredAcct, isActive: false, force: false, now: now)
        #expect(refreshedInferred.oauthClientKey == .gcp)
        #expect((await fallbackTransport.requests()).count == 2)

        // 4. Loopback listener ignores 0-byte preconnect and /favicon.ico (returning 204) before accepting /callback.
        let loopbackHelper = AntigravityOAuthHelper(
            httpTransport: MockHTTPTransport { request, _ in
                if request.url == AntigravityProtocolConstants.googleTokenEndpoint {
                    return HTTPResponse(statusCode: 200, body: Data(#"{"access_token":"SYNTHETIC_LB_ACCESS","refresh_token":"SYNTHETIC_LB_REFRESH","expires_in":3600,"token_type":"Bearer"}"#.utf8))
                }
                return HTTPResponse(statusCode: 200, body: Data(#"{"id":"sub-lb","email":"lb@example.test","name":"Loopback User"}"#.utf8))
            },
            clock: { now }
        )
        let loopbackResult = try await loopbackHelper.authorizeInteractive(
            clientConfig: AntigravityOAuthClientConfig(clientKey: .enterprise, clientID: "SYNTHETIC_ID", clientSecret: "SYNTHETIC_SECRET"),
            timeoutSeconds: 10
        ) { authURL in
            let comps = URLComponents(url: authURL, resolvingAgainstBaseURL: false)
            let stateVal = comps?.queryItems?.first(where: { $0.name == "state" })?.value ?? ""
            let redirectVal = comps?.queryItems?.first(where: { $0.name == "redirect_uri" })?.value ?? ""
            let port = UInt16(URL(string: redirectVal)?.port ?? 0)

            Task.detached {
                func connectLoopback(port: UInt16) -> Int32 {
                    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
                    guard fd >= 0 else { return -1 }
                    var addr = sockaddr_in()
                    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                    addr.sin_family = sa_family_t(AF_INET)
                    addr.sin_port = port.bigEndian
                    addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)
                    let ok = withUnsafePointer(to: &addr) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                            Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                    if ok != 0 { Darwin.close(fd); return -1 }
                    return fd
                }

                // Step A: 0-byte speculative preconnect -> immediately close.
                let preFD = connectLoopback(port: port)
                if preFD >= 0 { Darwin.close(preFD) }

                try? await Task.sleep(nanoseconds: 50_000_000)

                // Step B: /favicon.ico probe -> expect 204 No Content.
                let favFD = connectLoopback(port: port)
                if favFD >= 0 {
                    let req = Array("GET /favicon.ico HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8)
                    req.withUnsafeBytes { buf in
                        if let base = buf.baseAddress { _ = Darwin.write(favFD, base, buf.count) }
                    }
                    var respBuf = [UInt8](repeating: 0, count: 512)
                    let n = respBuf.withUnsafeMutableBytes { buf -> Int in
                        guard let base = buf.baseAddress else { return -1 }
                        return Darwin.read(favFD, base, buf.count)
                    }
                    let respText = n > 0 ? String(decoding: respBuf[0..<n], as: UTF8.self) : ""
                    #expect(respText.contains("204 No Content"))
                    Darwin.close(favFD)
                }

                try? await Task.sleep(nanoseconds: 50_000_000)

                // Step C: Real /callback request.
                let cbFD = connectLoopback(port: port)
                if cbFD >= 0 {
                    let req = Array("GET /callback?code=SYNTHETIC_CODE&state=\(stateVal) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8)
                    req.withUnsafeBytes { buf in
                        if let base = buf.baseAddress { _ = Darwin.write(cbFD, base, buf.count) }
                    }
                    var respBuf = [UInt8](repeating: 0, count: 512)
                    _ = respBuf.withUnsafeMutableBytes { buf -> Int in
                        guard let base = buf.baseAddress else { return -1 }
                        return Darwin.read(cbFD, base, buf.count)
                    }
                    Darwin.close(cbFD)
                }
            }
        }
        #expect(loopbackResult.userInfo.email == "lb@example.test")
        #expect(loopbackResult.credentials.accessToken == "SYNTHETIC_LB_ACCESS")
    }

    @Test("Legacy agy dir sync, storage.json probing/nested telemetry, newly-created jetski rollback, and importer extended fields")
    func legacyAgyDirStorageProbingAndImporterExtendedFields() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // 1. storage.json probing prefers ["Antigravity", "antigravity"] under Application Support,
        // and parses nested `telemetry` object.
        let homeLower = root.appendingPathComponent("home-lower", isDirectory: true)
        let lowerStorage = homeLower
            .appendingPathComponent("Library/Application Support/antigravity/User/globalStorage/storage.json", isDirectory: false)
        try FileManager.default.createDirectory(at: lowerStorage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jsonData([
            "telemetry": [
                "machineId": String(repeating: "a", count: 64),
                "macMachineId": String(repeating: "b", count: 64),
                "devDeviceId": "11111111-1111-4111-8111-111111111111",
                "sqmId": "{11111111-1111-4111-8111-111111111111}",
            ],
        ]).write(to: lowerStorage)
        let probedLowerEnv = AntigravityEnvironment(homeDirectory: homeLower)
        #expect(probedLowerEnv.storageJSONURL == lowerStorage.standardizedFileURL)

        // Verify AntigravityToolsImporter reads nested `telemetry` from probed storage.json.
        let nestedImporter = AntigravityToolsImporter(
            environment: probedLowerEnv,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: MockAgySubprocessRunner()),
            logger: TurnaLogger(logFileURL: nil)
        )
        try FileManager.default.createDirectory(at: probedLowerEnv.googleAccountsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jsonData(["active": "nested-live@example.test", "old": []]).write(to: probedLowerEnv.googleAccountsURL)
        let nestedLiveCandidates = try await nestedImporter.scanCandidates(now: now)
        #expect(nestedLiveCandidates.first?.profile.deviceProfile?.machineId == String(repeating: "a", count: 64))
        #expect(nestedLiveCandidates.first?.profile.deviceProfile?.serviceMachineId == "11111111-1111-4111-8111-111111111111")

        let homeUpper = root.appendingPathComponent("home-upper", isDirectory: true)
        let upperStorage = homeUpper
            .appendingPathComponent("Library/Application Support/Antigravity/User/globalStorage/storage.json", isDirectory: false)
        try FileManager.default.createDirectory(at: upperStorage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: upperStorage)
        let probedUpperEnv = AntigravityEnvironment(homeDirectory: homeUpper)
        #expect(probedUpperEnv.storageJSONURL == upperStorage.standardizedFileURL)

        // 2. ~/.gemini/antigravity/antigravity-oauth-token written when ~/.gemini/antigravity/ exists,
        // and newly created jetski-standalone-oauth-token is unlinked on rollback!
        let env = AntigravityEnvironment.sandbox(rootDirectory: root.appendingPathComponent("sync", isDirectory: true))
        try FileManager.default.createDirectory(at: env.legacyAgyOAuthTokenURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let keychain = InMemoryKeychainStore()
        let acct = makeProfile(id: "agy-legacy", email: "legacy@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(
            .antigravity(AntigravityOAuthCredentials(accessToken: "SYNTHETIC_LEG_ACCESS", refreshToken: "SYNTHETIC_LEG_R", idToken: "SYNTHETIC_LEG_ID", expiresAt: now.addingTimeInterval(3600), oauthClientKey: "antigravity_enterprise")),
            slotID: acct.credentialSlotID
        )

        // First test rollback when jetski-standalone-oauth-token did NOT exist before switch.
        #expect(!FileManager.default.fileExists(atPath: env.jetskiStandaloneOAuthTokenURL.path))
        let failingStore = AtomicFileStore(beforeRenameHook: { tempURL in
            if tempURL.lastPathComponent.contains("storage.json") { throw SyntheticSwitchError.injectedMidStepFailure }
        })
        let failingAdapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            fileStore: failingStore,
            rollbackFileStore: AtomicFileStore(),
            subprocessRunner: MockAgySubprocessRunner(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        do {
            _ = try await failingAdapter.performAtomicSwitch(to: acct, knownAccounts: [acct], now: now)
            Issue.record("Expected mid-step failure")
        } catch let error as ProviderAdapterError {
            guard case let .switchTransactionFailed(_, rolledBack, _) = error else { Issue.record("Unexpected error: \(error)"); return }
            #expect(rolledBack)
        }
        #expect(!FileManager.default.fileExists(atPath: env.jetskiStandaloneOAuthTokenURL.path))
        #expect(!FileManager.default.fileExists(atPath: env.legacyAgyOAuthTokenURL.path))

        // Now perform a successful switch and confirm ~/.gemini/antigravity/antigravity-oauth-token is written.
        let okAdapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            subprocessRunner: MockAgySubprocessRunner(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        let okResult = try await okAdapter.performAtomicSwitch(to: acct, knownAccounts: [acct], now: now)
        #expect(okResult.liveFileFingerprints.count == 6)
        #expect(FileManager.default.fileExists(atPath: env.legacyAgyOAuthTokenURL.path))
        let legacyTokenObj = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: env.legacyAgyOAuthTokenURL)) as? [String: Any])
        #expect(legacyTokenObj["auth_method"] as? String == "consumer")
        #expect(legacyTokenObj["id_token"] as? String == "SYNTHETIC_LEG_ID")

        // 3. AntigravityToolsImporter extended fields: token.email, custom_label, quota.raw_tier,
        // antigravity_personal/personal/vertex aliases, and disabled/banned/validation_blocked flags.
        let impEnv = AntigravityEnvironment.sandbox(rootDirectory: root.appendingPathComponent("imp", isDirectory: true))
        let accountsDir = impEnv.antigravityToolsDirURL.appendingPathComponent("accounts", isDirectory: true)
        try FileManager.default.createDirectory(at: accountsDir, withIntermediateDirectories: true)

        try jsonData([
            "custom_label": "My Personal Pro",
            "oauth_client_key": "antigravity_personal",
            "token": [
                "email": "personal@example.test",
                "access_token": "SYNTHETIC_P_ACCESS",
                "refresh_token": "SYNTHETIC_P_REFRESH",
            ],
            "quota": [
                "raw_tier": "helium-tier",
            ],
        ]).write(to: accountsDir.appendingPathComponent("uuid-personal.json", isDirectory: false))

        try jsonData([
            "email": "vertex-banned@example.test",
            "oauth_client_key": "vertex",
            "banned": true,
            "ban_reason": "tos_violation",
            "token": ["access_token": "A", "refresh_token": "R"],
        ]).write(to: accountsDir.appendingPathComponent("uuid-banned.json", isDirectory: false))

        try jsonData([
            "email": "disabled-only@example.test",
            "oauth_client_key": "personal",
            "disabled": true,
            "token": ["access_token": "A2", "refresh_token": "R2"],
        ]).write(to: accountsDir.appendingPathComponent("uuid-disabled.json", isDirectory: false))

        try jsonData([
            "email": "val-blocked@example.test",
            "validation_blocked": true,
            "token": ["access_token": "A3", "refresh_token": "R3"],
        ]).write(to: accountsDir.appendingPathComponent("uuid-val.json", isDirectory: false))

        let importer = AntigravityToolsImporter(
            environment: impEnv,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: MockAgySubprocessRunner()),
            logger: TurnaLogger(logFileURL: nil)
        )
        let imported = try await importer.scanCandidates(now: now)
        #expect(imported.count == 4)

        let personal = try #require(imported.first { $0.profile.email == "personal@example.test" })
        #expect(personal.profile.label == "My Personal Pro")
        #expect(personal.profile.oauthClientKey == .enterprise)
        #expect(personal.profile.subscriptionTier == .ultra)
        #expect(personal.profile.rawTier == "helium-tier")
        #expect(personal.profile.isEnabled && personal.profile.health == .ready)

        let banned = try #require(imported.first { $0.profile.email == "vertex-banned@example.test" })
        #expect(banned.profile.oauthClientKey == .gcp)
        #expect(banned.profile.health == .quarantined)
        #expect(banned.profile.quarantine?.reasonCode == .accountSuspended)

        let disabled = try #require(imported.first { $0.profile.email == "disabled-only@example.test" })
        #expect(disabled.profile.oauthClientKey == .enterprise)
        #expect(!disabled.profile.isEnabled && disabled.profile.health == .disabled)

        let valBlocked = try #require(imported.first { $0.profile.email == "val-blocked@example.test" })
        #expect(valBlocked.profile.oauthClientKey == .enterprise)
        #expect(valBlocked.profile.health == .quarantined)
        #expect(valBlocked.profile.quarantine?.reasonCode == .validationBlocked)
    }

    @Test("fetchAvailableModels honors agentModelSorts, clientModelSorts fallback, and auxiliary exclusion lists")
    func fetchAvailableModelsSortVisibilityAndAuxiliaryExclusions() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let account = makeProfile(
            id: "agy-sorts",
            email: "sorts@example.test",
            clientKey: .enterprise,
            expiresAt: now.addingTimeInterval(3600)
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_SORTS_ACCESS",
                    refreshToken: "SYNTHETIC_SORTS_R",
                    expiresAt: now.addingTimeInterval(3600),
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: account.credentialSlotID
        )

        func makeQuotaAdapter(subpath: String, modelsPayload: String, summaryPayload: String = "{}") -> AntigravityAdapter {
            let transport = MockHTTPTransport { request, _ in
                if request.url.path.contains("loadCodeAssist") {
                    return HTTPResponse(
                        statusCode: 200,
                        body: Data(#"{"cloudaicompanionProject":"proj-sorts","paidTier":{"id":"ultra-tier","name":"Ultra"}}"#.utf8)
                    )
                }
                if request.url.path.contains("retrieveUserQuotaSummary") {
                    return HTTPResponse(statusCode: 200, body: Data(summaryPayload.utf8))
                }
                return HTTPResponse(statusCode: 200, body: Data(modelsPayload.utf8))
            }
            return AntigravityAdapter(
                environment: .sandbox(rootDirectory: root.appendingPathComponent(subpath, isDirectory: true)),
                keychainStore: keychain,
                httpTransport: transport,
                oauthClientProvider: makeSyntheticClientProvider(),
                logger: TurnaLogger(logFileURL: nil),
                clock: { now }
            )
        }

        // (a) agentModelSorts gates visibility to the 6 agent models, excluding extra non-agent models and auxiliary lists.
        let agentSortsPayload = #"""
        {
          "agentModelSorts": [
            {
              "displayName": "Gemini",
              "groups": [
                {"modelIds": [" gemini-4-neon ", "gemini-4-carbon", "gemini-4-hydrogen", "   "]}
              ]
            },
            {
              "displayName": "Orchestrator",
              "model_ids": ["orchestrator-neon", "orchestrator-carbon", "orchestrator-argon"]
            }
          ],
          "clientModelSorts": [
            {
              "groups": [
                {"modelIds": ["gemini-3-flash", "gemini-3.5-flash-lite"]}
              ]
            }
          ],
          "imageGenerationModelIds": ["gemini-3.1-flash-image"],
          "tieredModelIds": ["gemini-3.8-flash-tiered"],
          "webSearchModelIds": ["gemini-4-hydrogen-sonar"],
          "deprecatedModelIds": ["gemini-3.1-flash-lite"],
          "models": {
            "gemini-4-neon": {"displayName": "Gemini 4 Neon", "quotaInfo": {"remainingFraction": 0.90, "resetTime": "2026-12-06T12:00:00Z"}},
            "gemini-4-carbon": {"displayName": "Gemini 4 Carbon", "quotaInfo": {"remainingFraction": 0.85, "resetTime": "2026-12-06T12:00:00Z"}},
            "gemini-4-hydrogen": {"displayName": "Gemini 4 Hydrogen", "quotaInfo": {"remainingFraction": 0.80, "resetTime": "2026-12-06T12:00:00Z"}},
            "orchestrator-neon": {"displayName": "Orchestrator Neon", "quotaInfo": {"remainingFraction": 0.75, "resetTime": "2026-12-06T12:00:00Z"}},
            "orchestrator-carbon": {"displayName": "Orchestrator Carbon", "quotaInfo": {"remainingFraction": 0.70, "resetTime": "2026-12-06T12:00:00Z"}},
            "orchestrator-argon": {"displayName": "Orchestrator Argon", "quotaInfo": {"remainingFraction": 0.65, "resetTime": "2026-12-06T12:00:00Z"}},
            "gemini-3-flash": {"displayName": "Gemini 3 Flash", "quotaInfo": {"remainingFraction": 0.95, "resetTime": "2026-12-06T12:00:00Z"}},
            "gemini-3.1-flash-image": {"displayName": "Gemini 3.1 Flash Image", "quotaInfo": {"remainingFraction": 0.95, "resetTime": "2026-12-06T12:00:00Z"}},
            "gemini-3.1-flash-lite": {"displayName": "Gemini 3.1 Flash Lite", "quotaInfo": {"remainingFraction": 0.95, "resetTime": "2026-12-06T12:00:00Z"}},
            "gemini-3.5-flash-lite": {"displayName": "Gemini 3.5 Flash Lite", "quotaInfo": {"remainingFraction": 0.95, "resetTime": "2026-12-06T12:00:00Z"}},
            "gemini-3.8-flash-tiered": {"displayName": "Gemini 3.8 Flash Tiered", "quotaInfo": {"remainingFraction": 0.95, "resetTime": "2026-12-06T12:00:00Z"}},
            "gemini-4-hydrogen-sonar": {"displayName": "Gemini 4 Hydrogen Sonar", "quotaInfo": {"remainingFraction": 0.95, "resetTime": "2026-12-06T12:00:00Z"}}
          }
        }
        """#
        let snapA = try await makeQuotaAdapter(subpath: "agent-sorts", modelsPayload: agentSortsPayload).fetchQuota(for: account)
        let expectedAgentIDs: Set<String> = [
            "gemini-4-neon",
            "gemini-4-carbon",
            "gemini-4-hydrogen",
            "orchestrator-neon",
            "orchestrator-carbon",
            "orchestrator-argon",
        ]
        #expect(snapA.modelBuckets.count == 6)
        #expect(Set(snapA.modelBuckets.map(\.bucketID)) == expectedAgentIDs)

        // (b) When agentModelSorts is absent, clientModelSorts gates visibility.
        let clientSortsPayload = #"""
        {
          "clientModelSorts": [
            {
              "groups": [
                {"model_ids": ["gemini-4-neon", "orchestrator-neon"]}
              ]
            }
          ],
          "models": {
            "gemini-4-neon": {"displayName": "Gemini 4 Neon", "quotaInfo": {"remainingFraction": 0.88}},
            "orchestrator-neon": {"displayName": "Orchestrator Neon", "quotaInfo": {"remainingFraction": 0.72}},
            "gemini-3-flash": {"displayName": "Gemini 3 Flash", "quotaInfo": {"remainingFraction": 0.95}},
            "gemini-3.5-flash-lite": {"displayName": "Gemini 3.5 Flash Lite", "quotaInfo": {"remainingFraction": 0.95}}
          }
        }
        """#
        let snapB = try await makeQuotaAdapter(subpath: "client-sorts", modelsPayload: clientSortsPayload).fetchQuota(for: account)
        #expect(snapB.modelBuckets.count == 2)
        #expect(Set(snapB.modelBuckets.map(\.bucketID)) == ["gemini-4-neon", "orchestrator-neon"])

        // (c) When neither sort array is present, auxiliary exclusion lists, internal/deprecated flags,
        // and -image/-sonar/-tiered model IDs are still filtered out.
        let noSortsPayload = #"""
        {
          "imageGenerationModelIds": ["custom-img-pool"],
          "deprecatedModelIds": ["legacy-listed-model"],
          "tieredModelIds": ["custom-tiered-pool"],
          "webSearchModelIds": ["custom-search-pool"],
          "tab_model_ids": ["custom-tab-pool"],
          "command_model_ids": ["custom-command-pool"],
          "models": {
            "gemini-4-neon": {"displayName": "Gemini 4 Neon", "quotaInfo": {"remainingFraction": 0.90}},
            "orchestrator-argon": {"displayName": "Orchestrator Argon", "quotaInfo": {"remainingFraction": 0.60}},
            "custom-img-pool": {"displayName": "Custom Img", "quotaInfo": {"remainingFraction": 0.50}},
            "legacy-listed-model": {"displayName": "Legacy Listed", "quotaInfo": {"remainingFraction": 0.50}},
            "custom-tiered-pool": {"displayName": "Custom Tiered", "quotaInfo": {"remainingFraction": 0.50}},
            "custom-search-pool": {"displayName": "Custom Search", "quotaInfo": {"remainingFraction": 0.50}},
            "custom-tab-pool": {"displayName": "Custom Tab", "quotaInfo": {"remainingFraction": 0.50}},
            "custom-command-pool": {"displayName": "Custom Command", "quotaInfo": {"remainingFraction": 0.50}},
            "snake-internal-model": {"is_internal": true, "displayName": "Snake Internal", "quotaInfo": {"remainingFraction": 0.50}},
            "deprecated-flag-model": {"deprecated": true, "displayName": "Deprecated Flag", "quotaInfo": {"remainingFraction": 0.50}},
            "is-deprecated-flag-model": {"isDeprecated": true, "displayName": "IsDeprecated Flag", "quotaInfo": {"remainingFraction": 0.50}},
            "gemini-3.1-flash-image": {"displayName": "Gemini 3.1 Flash Image", "quotaInfo": {"remainingFraction": 0.50}},
            "gemini-4-hydrogen-sonar": {"displayName": "Gemini 4 Hydrogen Sonar", "quotaInfo": {"remainingFraction": 0.50}},
            "gemini-3.8-flash-tiered": {"displayName": "Gemini 3.8 Flash Tiered", "quotaInfo": {"remainingFraction": 0.50}},
            "gemini_helper_image": {"displayName": "Gemini Helper Image", "quotaInfo": {"remainingFraction": 0.50}},
            "gemini_helper_sonar": {"displayName": "Gemini Helper Sonar", "quotaInfo": {"remainingFraction": 0.50}},
            "gemini_helper_tiered": {"displayName": "Gemini Helper Tiered", "quotaInfo": {"remainingFraction": 0.50}}
          }
        }
        """#
        let snapC = try await makeQuotaAdapter(subpath: "no-sorts", modelsPayload: noSortsPayload).fetchQuota(for: account)
        #expect(snapC.modelBuckets.count == 2)
        #expect(Set(snapC.modelBuckets.map(\.bucketID)) == ["gemini-4-neon", "orchestrator-argon"])

        // (d) When visibility filtering leaves < 2 models and falls back to summary.buckets,
        // excluded/auxiliary models are also stripped from summary fallback while clean group buckets survive.
        let singleVisibleModelsPayload = #"""
        {
          "agentModelSorts": [
            {"groups": [{"modelIds": ["gemini-4-neon"]}]}
          ],
          "imageGenerationModelIds": ["gemini-3.1-flash-image"],
          "models": {
            "gemini-4-neon": {"displayName": "Gemini 4 Neon", "quotaInfo": {"remainingFraction": 0.90}},
            "gemini-3-flash": {"displayName": "Gemini 3 Flash", "quotaInfo": {"remainingFraction": 0.90}},
            "gemini-3.1-flash-image": {"displayName": "Gemini 3.1 Flash Image", "quotaInfo": {"remainingFraction": 0.50}}
          }
        }
        """#
        let summaryFallbackPayload = #"""
        {
          "buckets": [
            {"bucketId": "gemini-5h", "displayName": "Gemini Models", "windowSeconds": 18000, "remainingFraction": 0.90},
            {"bucketId": "gemini-7d", "displayName": "Gemini Models", "windowSeconds": 604800, "remainingFraction": 0.76},
            {"bucketId": "gemini-3-flash", "displayName": "Gemini 3 Flash", "windowSeconds": 18000, "remainingFraction": 0.90},
            {"bucketId": "gemini-3.1-flash-image", "displayName": "Gemini 3.1 Flash Image", "windowSeconds": 18000, "remainingFraction": 0.50}
          ]
        }
        """#
        let snapD = try await makeQuotaAdapter(
            subpath: "summary-fallback-filter",
            modelsPayload: singleVisibleModelsPayload,
            summaryPayload: summaryFallbackPayload
        ).fetchQuota(for: account)
        #expect(Set(snapD.modelBuckets.map(\.bucketID)) == ["gemini-5h", "gemini-7d"])
        #expect(abs(snapD.primaryWindow.remainingFraction - 0.90) < 1e-6)
        #expect(snapD.poolQuotas.count == 1)
        #expect(abs((snapD.poolQuotas.first?.primaryWindow.remainingFraction ?? 0) - 0.90) < 1e-6)

        // (e) Weekly-only summary bucket identified from ID/name without an explicit duration preserves 7d cadence:
        // paired with a visible model bucket on secondaryWindow, or kept on primaryWindow when no model bucket is pairable.
        let weeklyOnlyNoDurationSummary = #"""
        {
          "buckets": [
            {"bucketId": "gemini-weekly", "displayName": "Gemini Weekly", "remainingFraction": 0.64, "resetTime": "2026-12-12T00:00:00Z"}
          ]
        }
        """#
        let snapE = try await makeQuotaAdapter(
            subpath: "weekly-only-inferred-cadence",
            modelsPayload: singleVisibleModelsPayload,
            summaryPayload: weeklyOnlyNoDurationSummary
        ).fetchQuota(for: account)
        #expect(abs(snapE.primaryWindow.remainingFraction - 0.90) < 1e-6)
        #expect(abs((snapE.secondaryWindow?.remainingFraction ?? 0) - 0.64) < 1e-6)
        #expect(snapE.secondaryWindow?.windowSeconds == 604_800)

        let snapEWeeklyOnly = try await makeQuotaAdapter(
            subpath: "weekly-only-inferred-cadence-no-models",
            modelsPayload: #"{"models":{}}"#,
            summaryPayload: weeklyOnlyNoDurationSummary
        ).fetchQuota(for: account)
        #expect(abs(snapEWeeklyOnly.primaryWindow.remainingFraction - 0.64) < 1e-6)
        #expect(snapEWeeklyOnly.primaryWindow.windowSeconds == 604_800)
        #expect(snapEWeeklyOnly.secondaryWindow == nil)
    }

    @Test("Dual-pool Antigravity account populates independent Gemini and Third-Party poolQuotas and preserves Codable compatibility")
    func dualPoolAntigravityPoolQuotasAndCodableCompatibility() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let account = makeProfile(
            id: "agy-dual-pool",
            email: "dual@example.test",
            clientKey: .enterprise,
            expiresAt: now.addingTimeInterval(3600)
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_DUAL_ACCESS",
                    refreshToken: "SYNTHETIC_DUAL_R",
                    expiresAt: now.addingTimeInterval(3600),
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: account.credentialSlotID
        )

        let summaryPayload = #"""
        {
          "groups": [
            {
              "groupId": "gemini-pool",
              "displayName": "Gemini",
              "buckets": [
                {"bucketId": "gemini-5h", "displayName": "Gemini 5h", "window": "5h", "remainingFraction": 0.84, "resetTime": "2026-12-06T14:00:00Z"},
                {"bucketId": "gemini-7d", "displayName": "Gemini 7d", "window": "7d", "remainingFraction": 0.72, "resetTime": "2026-12-12T00:00:00Z"}
              ]
            },
            {
              "groupId": "third_party",
              "displayName": "Third-Party",
              "buckets": [
                {"bucketId": "3p-5h", "displayName": "Third-Party 5h", "window": "5h", "remainingFraction": 0.38, "resetTime": "2026-12-06T12:00:00Z"},
                {"bucketId": "3p-7d", "displayName": "Third-Party 7d", "window": "7d", "remainingFraction": 0.55, "resetTime": "2026-12-11T00:00:00Z"}
              ]
            }
          ]
        }
        """#

        let modelsPayload = #"""
        {
          "models": {
            "gemini-4-neon": {"displayName": "Gemini 4 Neon (High)", "quotaInfo": {"remainingFraction": 0.84, "resetTime": "2026-12-06T14:00:00Z"}},
            "gemini-4-carbon": {"displayName": "Gemini 4 Carbon", "quotaInfo": {"remainingFraction": 0.88, "resetTime": "2026-12-06T14:00:00Z"}},
            "claude-sonnet-4-5": {"displayName": "Claude Sonnet 4.5 (Thinking)", "quotaInfo": {"remainingFraction": 0.38, "resetTime": "2026-12-06T12:00:00Z"}},
            "gpt-oss-120b": {"displayName": "GPT-OSS 120B", "quotaInfo": {"remainingFraction": 0.45, "resetTime": "2026-12-06T12:00:00Z"}}
          }
        }
        """#

        let transport = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"cloudaicompanionProject":"proj-dual","paidTier":{"id":"ultra-tier","name":"Ultra"}}"#.utf8)
                )
            }
            if request.url.path.contains("retrieveUserQuotaSummary") {
                return HTTPResponse(statusCode: 200, body: Data(summaryPayload.utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(modelsPayload.utf8))
        }

        let adapter = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root),
            keychainStore: keychain,
            httpTransport: transport,
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        let snap = try await adapter.fetchQuota(for: account)
        #expect(snap.source == .cloudcodeSummary)
        // Top-level windows anchor on the Gemini pool first while poolQuotas preserves both pools independently.
        #expect(abs(snap.primaryWindow.remainingFraction - 0.84) < 1e-6)
        #expect(snap.primaryWindow.windowSeconds == 18_000)
        #expect(abs((snap.secondaryWindow?.remainingFraction ?? 0) - 0.72) < 1e-6)
        #expect(snap.secondaryWindow?.windowSeconds == 604_800)

        #expect(snap.poolQuotas.count == 2)
        #expect(snap.poolQuotas.map(\.kind) == [.gemini, .thirdParty])

        let geminiPool = snap.poolQuotas[0]
        #expect(geminiPool.id == "gemini")
        #expect(geminiPool.displayName == "Gemini")
        #expect(abs(geminiPool.primaryWindow.remainingFraction - 0.84) < 1e-6)
        #expect(geminiPool.primaryWindow.windowSeconds == 18_000)
        #expect(abs((geminiPool.secondaryWindow?.remainingFraction ?? 0) - 0.72) < 1e-6)
        #expect(geminiPool.secondaryWindow?.windowSeconds == 604_800)
        #expect(geminiPool.memberModels == ["Gemini 4 Carbon", "Gemini 4 Neon"])

        let thirdPartyPool = snap.poolQuotas[1]
        #expect(thirdPartyPool.id == "third_party")
        #expect(thirdPartyPool.displayName == "Third-Party")
        #expect(abs(thirdPartyPool.primaryWindow.remainingFraction - 0.38) < 1e-6)
        #expect(thirdPartyPool.primaryWindow.windowSeconds == 18_000)
        #expect(abs((thirdPartyPool.secondaryWindow?.remainingFraction ?? 0) - 0.55) < 1e-6)
        #expect(thirdPartyPool.secondaryWindow?.windowSeconds == 604_800)
        #expect(thirdPartyPool.memberModels == ["Claude Sonnet 4.5", "GPT-OSS 120B"])

        // Round-trip Codable preserves poolQuotas; legacy state JSON without poolQuotas decodes to [].
        let encoded = try JSONEncoder().encode(snap)
        let decoded = try JSONDecoder().decode(QuotaSnapshot.self, from: encoded)
        #expect(decoded == snap)

        var legacyJSON = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacyJSON.removeValue(forKey: "poolQuotas")
        let legacyData = try JSONSerialization.data(withJSONObject: legacyJSON)
        let decodedLegacy = try JSONDecoder().decode(QuotaSnapshot.self, from: legacyData)
        #expect(decodedLegacy.poolQuotas.isEmpty)
        #expect(decodedLegacy.accountID == snap.accountID)
    }

    @Test("Gemini-only Antigravity account with 3P isolation populates only Gemini poolQuota and avoids oss false positives")
    func geminiOnlyPoolQuotasWithThirdPartyIsolation() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let account = makeProfile(
            id: "agy-gemini-only",
            email: "gemini-only@example.test",
            clientKey: .enterprise,
            expiresAt: now.addingTimeInterval(3600)
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_GONLY_ACCESS",
                    refreshToken: "SYNTHETIC_GONLY_R",
                    expiresAt: now.addingTimeInterval(3600),
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: account.credentialSlotID
        )

        let summaryPayload = #"""
        {
          "groups": [
            {
              "groupId": "gemini-pool",
              "displayName": "Gemini",
              "buckets": [
                {"bucketId": "gemini-5h", "displayName": "Gemini 5h", "window": "5h", "remainingFraction": 0.82, "resetTime": "2026-12-06T14:00:00Z"},
                {"bucketId": "gemini-7d", "displayName": "Gemini 7d", "window": "7d", "remainingFraction": 0.60, "resetTime": "2026-12-12T00:00:00Z"}
              ]
            },
            {
              "groupId": "thirdparty-pool",
              "displayName": "Anthropic / OSS",
              "buckets": [
                {"bucketId": "claude-5h", "displayName": "Claude 5h", "window": "5h", "remainingFraction": 0.10, "resetTime": "2026-12-06T12:00:00Z"},
                {"bucketId": "model-oss-7d", "displayName": "Open OSS 7d", "window": "7d", "remainingFraction": 0.05, "resetTime": "2026-12-11T00:00:00Z"}
              ]
            }
          ]
        }
        """#

        // Ordinary words containing "oss" (across, loss, boss) must NOT falsely classify as 3P.
        let modelsPayload = #"""
        {
          "models": {
            "gemini-4-neon": {"displayName": "Gemini 4 Neon", "quotaInfo": {"remainingFraction": 0.82}},
            "gemini-across-loss-boss": {"displayName": "Gemini Across Boss", "quotaInfo": {"remainingFraction": 0.90}}
          }
        }
        """#

        let transport = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"cloudaicompanionProject":"proj-gonly","currentTier":{"id":"pro-tier","name":"Pro"}}"#.utf8)
                )
            }
            if request.url.path.contains("retrieveUserQuotaSummary") {
                return HTTPResponse(statusCode: 200, body: Data(summaryPayload.utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(modelsPayload.utf8))
        }

        let adapter = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root),
            keychainStore: keychain,
            httpTransport: transport,
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        let snap = try await adapter.fetchQuota(for: account)
        #expect(snap.poolQuotas.map(\.kind) == [.gemini])
        let geminiPool = try #require(snap.poolQuotas.first)
        #expect(geminiPool.displayName == "Gemini")
        #expect(abs(geminiPool.primaryWindow.remainingFraction - 0.82) < 1e-6)
        #expect(geminiPool.primaryWindow.windowSeconds == 18_000)
        #expect(abs((geminiPool.secondaryWindow?.remainingFraction ?? 0) - 0.60) < 1e-6)
        #expect(geminiPool.secondaryWindow?.windowSeconds == 604_800)
        #expect(geminiPool.memberModels == ["Gemini 4 Neon", "Gemini Across Boss"])
        #expect(abs(snap.primaryWindow.remainingFraction - 0.82) < 1e-6)
    }

    @Test("Hybrid Antigravity account builds Gemini summary pool plus 3P model pool and preserves 3P summary when 3P models lack quotaInfo")
    func hybridPoolQuotasAndVisibleThirdPartyWithoutQuotaInfo() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let account = makeProfile(
            id: "agy-hybrid",
            email: "hybrid@example.test",
            clientKey: .enterprise,
            expiresAt: now.addingTimeInterval(3600)
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_HYBRID_ACCESS",
                    refreshToken: "SYNTHETIC_HYBRID_R",
                    expiresAt: now.addingTimeInterval(3600),
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: account.credentialSlotID
        )

        // (a) Hybrid: Gemini 5h+7d in summary, 3P models only in fetchAvailableModels.
        let geminiOnlySummary = #"""
        {
          "buckets": [
            {"bucketId": "gemini-5h", "displayName": "Gemini 5h", "window": "5h", "remainingFraction": 0.90, "resetTime": "2026-12-06T15:00:00Z"},
            {"bucketId": "gemini-7d", "displayName": "Gemini 7d", "window": "7d", "remainingFraction": 0.74, "resetTime": "2026-12-12T00:00:00Z"}
          ]
        }
        """#
        let hybridModels = #"""
        {
          "models": {
            "gemini-4-neon": {"displayName": "Gemini 4 Neon", "quotaInfo": {"remainingFraction": 0.90, "resetTime": "2026-12-06T15:00:00Z"}},
            "claude-sonnet-4-5": {"displayName": "Claude Sonnet 4.5", "quotaInfo": {"remainingFraction": 0.42, "resetTime": "2026-12-06T13:00:00Z"}},
            "claude-opus-4-5": {"displayName": "Claude Opus 4.5", "quotaInfo": {"remainingFraction": 0.68, "resetTime": "2026-12-06T14:00:00Z"}}
          }
        }
        """#
        let hybridTransport = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-hybrid","paidTier":{"id":"ultra-tier","name":"Ultra"}}"#.utf8))
            }
            if request.url.path.contains("retrieveUserQuotaSummary") {
                return HTTPResponse(statusCode: 200, body: Data(geminiOnlySummary.utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(hybridModels.utf8))
        }
        let hybridAdapter = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root.appendingPathComponent("hybrid", isDirectory: true)),
            keychainStore: keychain,
            httpTransport: hybridTransport,
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        let hybridSnap = try await hybridAdapter.fetchQuota(for: account)
        #expect(hybridSnap.poolQuotas.map(\.kind) == [.gemini, .thirdParty])

        let geminiPool = hybridSnap.poolQuotas[0]
        #expect(geminiPool.displayName == "Gemini")
        #expect(abs(geminiPool.primaryWindow.remainingFraction - 0.90) < 1e-6)
        #expect(geminiPool.primaryWindow.windowSeconds == 18_000)
        #expect(abs((geminiPool.secondaryWindow?.remainingFraction ?? 0) - 0.74) < 1e-6)
        #expect(geminiPool.secondaryWindow?.windowSeconds == 604_800)
        #expect(geminiPool.memberModels == ["Gemini 4 Neon"])

        let thirdPartyPool = hybridSnap.poolQuotas[1]
        #expect(thirdPartyPool.displayName == "Third-Party")
        #expect(abs(thirdPartyPool.primaryWindow.remainingFraction - 0.42) < 1e-6)
        #expect(thirdPartyPool.secondaryWindow == nil)
        #expect(thirdPartyPool.memberModels == ["Claude Opus 4.5", "Claude Sonnet 4.5"])
        let expectedClaudeReset = try #require(ISO8601DateFormatter().date(from: "2026-12-06T13:00:00Z"))
        #expect(thirdPartyPool.primaryWindow.resetsAt == expectedClaudeReset)

        // (b) Visible 3P model without quotaInfo alongside 2+ Gemini models keeps 3P summary buckets in poolQuotas & modelBuckets.
        let dualSummary = #"""
        {
          "buckets": [
            {"bucketId": "gemini-5h", "displayName": "Gemini 5h", "window": "5h", "remainingFraction": 0.88},
            {"bucketId": "3p-5h", "displayName": "Third-Party 5h", "window": "5h", "remainingFraction": 0.30},
            {"bucketId": "3p-7d", "displayName": "Third-Party 7d", "window": "7d", "remainingFraction": 0.50}
          ]
        }
        """#
        let noQuota3PModels = #"""
        {
          "models": {
            "gemini-4-neon": {"displayName": "Gemini 4 Neon", "quotaInfo": {"remainingFraction": 0.88}},
            "gemini-4-carbon": {"displayName": "Gemini 4 Carbon", "quotaInfo": {"remainingFraction": 0.92}},
            "claude-sonnet-4-5": {"displayName": "Claude Sonnet 4.5"}
          }
        }
        """#
        let noQuota3PTransport = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-3p-noq","paidTier":{"id":"ultra-tier","name":"Ultra"}}"#.utf8))
            }
            if request.url.path.contains("retrieveUserQuotaSummary") {
                return HTTPResponse(statusCode: 200, body: Data(dualSummary.utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(noQuota3PModels.utf8))
        }
        let noQuota3PAdapter = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root.appendingPathComponent("noq-3p", isDirectory: true)),
            keychainStore: keychain,
            httpTransport: noQuota3PTransport,
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        let noQuotaSnap = try await noQuota3PAdapter.fetchQuota(for: account)
        #expect(noQuotaSnap.poolQuotas.map(\.kind) == [.gemini, .thirdParty])
        #expect(abs(noQuotaSnap.poolQuotas[1].primaryWindow.remainingFraction - 0.30) < 1e-6)
        #expect(abs((noQuotaSnap.poolQuotas[1].secondaryWindow?.remainingFraction ?? 0) - 0.50) < 1e-6)
        #expect(Set(noQuotaSnap.modelBuckets.map(\.bucketID)) == ["3p-5h", "3p-7d", "gemini-4-carbon", "gemini-4-neon"])

        // (c) Weekly-only summary bucket paired with a short-cadence model bucket combines both windows on the pool,
        // while a weekly-resetting model bucket does not duplicate a weekly-only pool.
        let weeklySummaryPayload = #"""
        {
          "buckets": [
            {"bucketId": "gemini-weekly", "displayName": "Gemini Weekly", "window": "7d", "remainingFraction": 0.74, "resetTime": "2026-12-12T10:00:00Z"}
          ]
        }
        """#
        let shortModelPayload = #"""
        {
          "models": {
            "gemini-4-neon": {"displayName": "Gemini 4 Neon", "quotaInfo": {"remainingFraction": 0.96, "resetTime": "2026-12-06T14:00:00Z"}}
          }
        }
        """#
        let weeklyCombinedSnap = try await AntigravityAdapter(
            environment: .sandbox(rootDirectory: root.appendingPathComponent("weekly-combine", isDirectory: true)),
            keychainStore: keychain,
            httpTransport: MockHTTPTransport { request, _ in
                if request.url.path.contains("loadCodeAssist") {
                    return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-wc","paidTier":{"id":"ultra-tier","name":"Ultra"}}"#.utf8))
                }
                if request.url.path.contains("retrieveUserQuotaSummary") {
                    return HTTPResponse(statusCode: 200, body: Data(weeklySummaryPayload.utf8))
                }
                return HTTPResponse(statusCode: 200, body: Data(shortModelPayload.utf8))
            },
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        ).fetchQuota(for: account)
        #expect(weeklyCombinedSnap.poolQuotas.count == 1)
        #expect(abs(weeklyCombinedSnap.poolQuotas[0].primaryWindow.remainingFraction - 0.96) < 1e-6)
        #expect(abs((weeklyCombinedSnap.poolQuotas[0].secondaryWindow?.remainingFraction ?? 0) - 0.74) < 1e-6)
        #expect(weeklyCombinedSnap.poolQuotas[0].secondaryWindow?.windowSeconds == 604_800)

        // (d) Legacy flat summary preserves authoritative primaryWindow without synthesizing unauthoritative model poolQuotas.
        let flatSummaryPayload = #"{"remainingFraction": 0.42, "window": "5h", "resetTime": "2026-12-06T15:00:00Z"}"#
        let flatSnap = try await AntigravityAdapter(
            environment: .sandbox(rootDirectory: root.appendingPathComponent("flat-summary", isDirectory: true)),
            keychainStore: keychain,
            httpTransport: MockHTTPTransport { request, _ in
                if request.url.path.contains("loadCodeAssist") {
                    return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-flat","paidTier":{"id":"pro-tier","name":"Pro"}}"#.utf8))
                }
                if request.url.path.contains("retrieveUserQuotaSummary") {
                    return HTTPResponse(statusCode: 200, body: Data(flatSummaryPayload.utf8))
                }
                return HTTPResponse(statusCode: 200, body: Data(shortModelPayload.utf8))
            },
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        ).fetchQuota(for: account)
        #expect(abs(flatSnap.primaryWindow.remainingFraction - 0.42) < 1e-6)
        #expect(flatSnap.poolQuotas.isEmpty)
    }

    @Test("Top-level QuotaSnapshot windows anchor on Gemini pool first, isolate depleted 3P pools, and fall back to Third-Party when Gemini is absent")
    func geminiFirstTopLevelWindowAnchoringAndThirdPartyFallback() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let account = makeProfile(
            id: "agy-gemini-first",
            email: "gemini-first@example.test",
            clientKey: .enterprise,
            expiresAt: now.addingTimeInterval(3600)
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_GFIRST_ACCESS",
                    refreshToken: "SYNTHETIC_GFIRST_R",
                    expiresAt: now.addingTimeInterval(3600),
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: account.credentialSlotID
        )

        func makeAdapter(subpath: String, summaryPayload: String, modelsPayload: String) -> AntigravityAdapter {
            let transport = MockHTTPTransport { request, _ in
                if request.url.path.contains("loadCodeAssist") {
                    return HTTPResponse(
                        statusCode: 200,
                        body: Data(#"{"cloudaicompanionProject":"proj-gfirst","paidTier":{"id":"ultra-tier","name":"Ultra"}}"#.utf8)
                    )
                }
                if request.url.path.contains("retrieveUserQuotaSummary") {
                    return HTTPResponse(statusCode: 200, body: Data(summaryPayload.utf8))
                }
                return HTTPResponse(statusCode: 200, body: Data(modelsPayload.utf8))
            }
            return AntigravityAdapter(
                environment: .sandbox(rootDirectory: root.appendingPathComponent(subpath, isDirectory: true)),
                keychainStore: keychain,
                httpTransport: transport,
                oauthClientProvider: makeSyntheticClientProvider(),
                logger: TurnaLogger(logFileURL: nil),
                clock: { now }
            )
        }

        // (a) Gemini 5h = 97%, weekly = 20% while Third-Party (Claude) has 5h = 100%, weekly = 0%:
        // top-level windows anchor on Gemini (97% / 20%, effectiveRemainingFraction = 0.20)
        // so AutoSwitchEngine does not treat the account as 0% hard-exhausted, while poolQuotas preserves both pools.
        let dualDepleted3PWeeklySummary = #"""
        {
          "groups": [
            {
              "groupId": "gemini-pool",
              "displayName": "Gemini",
              "buckets": [
                {"bucketId": "gemini-5h", "displayName": "Gemini 5h", "window": "5h", "remainingFraction": 0.97, "resetTime": "2027-01-15T12:00:00Z"},
                {"bucketId": "gemini-7d", "displayName": "Gemini 7d", "window": "7d", "remainingFraction": 0.20, "resetTime": "2027-01-21T00:00:00Z"}
              ]
            },
            {
              "groupId": "third_party",
              "displayName": "Third-Party",
              "buckets": [
                {"bucketId": "claude-5h", "displayName": "Claude 5h", "window": "5h", "remainingFraction": 1.00, "resetTime": "2027-01-15T12:00:00Z"},
                {"bucketId": "claude-7d", "displayName": "Claude 7d", "window": "7d", "remainingFraction": 0.00, "resetTime": "2027-01-20T00:00:00Z"}
              ]
            }
          ]
        }
        """#
        let dualModelsHealthy3P5h = #"""
        {
          "models": {
            "gemini-4-neon": {"displayName": "Gemini 4 Neon", "quotaInfo": {"remainingFraction": 0.97, "resetTime": "2027-01-15T12:00:00Z"}},
            "claude-sonnet-4-5": {"displayName": "Claude Sonnet 4.5", "quotaInfo": {"remainingFraction": 1.00, "resetTime": "2027-01-15T12:00:00Z"}}
          }
        }
        """#
        let snapA = try await makeAdapter(
            subpath: "dual-3p-weekly-zero",
            summaryPayload: dualDepleted3PWeeklySummary,
            modelsPayload: dualModelsHealthy3P5h
        ).fetchQuota(for: account)

        #expect(abs(snapA.primaryWindow.remainingFraction - 0.97) < 1e-6)
        #expect(snapA.primaryWindow.windowSeconds == 18_000)
        #expect(abs((snapA.secondaryWindow?.remainingFraction ?? 0) - 0.20) < 1e-6)
        #expect(snapA.secondaryWindow?.windowSeconds == 604_800)
        #expect(abs(snapA.effectiveRemainingFraction - 0.20) < 1e-6)
        #expect(snapA.poolQuotas.map(\.kind) == [.gemini, .thirdParty])
        #expect(abs(snapA.poolQuotas[0].primaryWindow.remainingFraction - 0.97) < 1e-6)
        #expect(abs((snapA.poolQuotas[0].secondaryWindow?.remainingFraction ?? 0) - 0.20) < 1e-6)
        #expect(abs(snapA.poolQuotas[1].primaryWindow.remainingFraction - 1.00) < 1e-6)
        #expect(abs((snapA.poolQuotas[1].secondaryWindow?.remainingFraction ?? 1.0) - 0.00) < 1e-6)

        // When all visible 3P models are at 0%, only the 3P pool's primaryWindow is capped to 0%;
        // top-level windows and effectiveRemainingFraction still remain anchored on Gemini (97% / 20%).
        let dualModelsAll3PDepleted = #"""
        {
          "models": {
            "gemini-4-neon": {"displayName": "Gemini 4 Neon", "quotaInfo": {"remainingFraction": 0.97, "resetTime": "2027-01-15T12:00:00Z"}},
            "claude-sonnet-4-5": {"displayName": "Claude Sonnet 4.5", "quotaInfo": {"remainingFraction": 0.00, "resetTime": "2027-01-15T12:00:00Z"}}
          }
        }
        """#
        let snapAAll3PZero = try await makeAdapter(
            subpath: "dual-all-3p-models-zero",
            summaryPayload: dualDepleted3PWeeklySummary,
            modelsPayload: dualModelsAll3PDepleted
        ).fetchQuota(for: account)

        #expect(abs(snapAAll3PZero.primaryWindow.remainingFraction - 0.97) < 1e-6)
        #expect(abs((snapAAll3PZero.secondaryWindow?.remainingFraction ?? 0) - 0.20) < 1e-6)
        #expect(abs(snapAAll3PZero.effectiveRemainingFraction - 0.20) < 1e-6)
        #expect(snapAAll3PZero.poolQuotas.map(\.kind) == [.gemini, .thirdParty])
        #expect(abs(snapAAll3PZero.poolQuotas[0].primaryWindow.remainingFraction - 0.97) < 1e-6)
        #expect(abs(snapAAll3PZero.poolQuotas[1].primaryWindow.remainingFraction - 0.00) < 1e-6)

        // Conversely, when all visible Gemini models are depleted (<= 0.005), buildPoolQuotas caps
        // the Gemini pool to 0% and top-level primaryWindow reflects that per-pool cap.
        let dualModelsAllGeminiDepleted = #"""
        {
          "models": {
            "gemini-4-neon": {"displayName": "Gemini 4 Neon", "quotaInfo": {"remainingFraction": 0.00, "resetTime": "2027-01-15T12:00:00Z"}},
            "claude-sonnet-4-5": {"displayName": "Claude Sonnet 4.5", "quotaInfo": {"remainingFraction": 1.00, "resetTime": "2027-01-15T12:00:00Z"}}
          }
        }
        """#
        let snapAGeminiZero = try await makeAdapter(
            subpath: "dual-all-gemini-models-zero",
            summaryPayload: dualDepleted3PWeeklySummary,
            modelsPayload: dualModelsAllGeminiDepleted
        ).fetchQuota(for: account)

        #expect(abs(snapAGeminiZero.poolQuotas[0].primaryWindow.remainingFraction - 0.00) < 1e-6)
        #expect(abs(snapAGeminiZero.primaryWindow.remainingFraction - 0.00) < 1e-6)
        #expect(abs(snapAGeminiZero.effectiveRemainingFraction - 0.00) < 1e-6)
        #expect(abs(snapAGeminiZero.poolQuotas[1].primaryWindow.remainingFraction - 1.00) < 1e-6)

        // (b) When an account has ONLY a Third-Party pool and no Gemini pool at all,
        // top-level windows fall back cleanly to the Third-Party pool.
        let thirdPartyOnlySummary = #"""
        {
          "groups": [
            {
              "groupId": "third_party",
              "displayName": "Third-Party",
              "buckets": [
                {"bucketId": "claude-5h", "displayName": "Claude 5h", "window": "5h", "remainingFraction": 0.62, "resetTime": "2027-01-15T12:00:00Z"},
                {"bucketId": "claude-7d", "displayName": "Claude 7d", "window": "7d", "remainingFraction": 0.35, "resetTime": "2027-01-20T00:00:00Z"}
              ]
            }
          ]
        }
        """#
        let thirdPartyOnlyModels = #"""
        {
          "models": {
            "claude-sonnet-4-5": {"displayName": "Claude Sonnet 4.5", "quotaInfo": {"remainingFraction": 0.62, "resetTime": "2027-01-15T12:00:00Z"}}
          }
        }
        """#
        let snapB = try await makeAdapter(
            subpath: "third-party-only-fallback",
            summaryPayload: thirdPartyOnlySummary,
            modelsPayload: thirdPartyOnlyModels
        ).fetchQuota(for: account)

        #expect(snapB.poolQuotas.map(\.kind) == [.thirdParty])
        #expect(abs(snapB.primaryWindow.remainingFraction - 0.62) < 1e-6)
        #expect(snapB.primaryWindow.windowSeconds == 18_000)
        #expect(abs((snapB.secondaryWindow?.remainingFraction ?? 0) - 0.35) < 1e-6)
        #expect(snapB.secondaryWindow?.windowSeconds == 604_800)
        #expect(abs(snapB.effectiveRemainingFraction - 0.35) < 1e-6)

        // (c) Legacy flat summary whose 0% matches depleted 3P model while Gemini still has 88%
        // derives dual pools and anchors top-level primaryWindow on Gemini (88%) instead of 0%.
        let legacyFlat3PZeroSummary = #"{"remainingFraction": 0.0, "window": "5h", "resetTime": "2027-01-15T12:00:00Z"}"#
        let legacyFlatDualModels = #"""
        {
          "models": {
            "gemini-4-neon": {"displayName": "Gemini 4 Neon", "quotaInfo": {"remainingFraction": 0.88, "resetTime": "2027-01-15T14:00:00Z"}},
            "claude-sonnet-4-5": {"displayName": "Claude Sonnet 4.5", "quotaInfo": {"remainingFraction": 0.0, "resetTime": "2027-01-15T12:00:00Z"}}
          }
        }
        """#
        let snapC = try await makeAdapter(
            subpath: "legacy-flat-dual-3p-zero",
            summaryPayload: legacyFlat3PZeroSummary,
            modelsPayload: legacyFlatDualModels
        ).fetchQuota(for: account)

        #expect(snapC.poolQuotas.map(\.kind) == [.gemini, .thirdParty])
        #expect(abs(snapC.primaryWindow.remainingFraction - 0.88) < 1e-6)
        #expect(abs(snapC.effectiveRemainingFraction - 0.88) < 1e-6)
        #expect(abs(snapC.poolQuotas[1].primaryWindow.remainingFraction - 0.0) < 1e-6)
        #expect(snapC.poolQuotas[1].primaryWindow.windowSeconds == 18_000)
    }

    @Test("observeExternalLiveState persists baseline fingerprints on empty recordedFingerprints and makes zero Keychain readSecret calls")
    func observeExternalLiveStatePersistsFingerprintsAndAvoidsKeychainRead() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiresAt = now.addingTimeInterval(3600)
        let expiryISO = expiresAt.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let keychain = InMemoryKeychainStore()
        let fileStore = AtomicFileStore()

        try fileStore.writeData(try jsonData(["active": "alice@example.test", "old": []]), to: env.googleAccountsURL)
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_ACCESS",
                    "refresh_token": "SYNTHETIC_ALICE_REFRESH",
                    "token_type": "Bearer",
                    "expiry": expiryISO,
                    "expires_in": 3600,
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
            ]),
            to: env.agyOAuthTokenURL
        )

        let alice = makeProfile(id: "agy-alice-obs", email: "alice@example.test", clientKey: .enterprise, expiresAt: expiresAt)
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_ALICE_ACCESS",
                    refreshToken: "SYNTHETIC_ALICE_REFRESH",
                    expiresAt: expiresAt,
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: alice.credentialSlotID
        )

        let subprocessMock = MockAgySubprocessRunner(
            initialKeychain: [
                "gemini::antigravity": try encodeGoKeyringBase64JSON([
                    "token": [
                        "access_token": "SYNTHETIC_KC_ACCESS",
                        "refresh_token": "SYNTHETIC_KC_REFRESH",
                        "expiry": expiryISO,
                    ],
                    "auth_method": "consumer",
                    "id_token_email": "alice@example.test",
                ]),
            ]
        )
        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        // Even when syncedProfile == expectedActive, empty recordedFingerprints must return .sameAccountRefreshed
        // with baseline liveFileFingerprints so subsequent polls take the fast path instead of looping forever.
        let firstObs = try await adapter.observeExternalLiveState(
            expectedActive: alice,
            knownAccounts: [alice],
            recordedFingerprints: [:],
            now: now
        )
        guard case let .sameAccountRefreshed(updatedAccount, baselineFingerprints) = firstObs else {
            Issue.record("Expected .sameAccountRefreshed with baseline fingerprints, got \(firstObs)")
            return
        }
        #expect(updatedAccount == alice)
        #expect(baselineFingerprints[env.googleAccountsURL.standardizedFileURL.path] != nil)
        #expect(baselineFingerprints[env.agyOAuthTokenURL.standardizedFileURL.path] != nil)

        // Subsequent poll with persisted fingerprints immediately returns .unchanged.
        let secondObs = try await adapter.observeExternalLiveState(
            expectedActive: updatedAccount,
            knownAccounts: [updatedAccount],
            recordedFingerprints: baselineFingerprints,
            now: now.addingTimeInterval(180)
        )
        #expect(secondObs == .unchanged)

        let allRequests = await subprocessMock.requests()
        let findRequests = allRequests.filter {
            String(decoding: $0.stdinData ?? Data(), as: UTF8.self).hasPrefix("find-generic-password")
        }
        #expect(findRequests.isEmpty)
        #expect(allRequests.isEmpty)
    }

    @Test("performAtomicSwitch and active refresh sync make zero Keychain readSecret calls while writing -A and rolling back from disk backup")
    func switchAndActiveRefreshAvoidKeychainReadsAndRollbackFromDisk() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let fileStore = AtomicFileStore()
        let expiryISO = now.addingTimeInterval(120).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

        try fileStore.writeData(try jsonData(["active": "alice@example.test", "old": []]), to: env.googleAccountsURL)
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_INITIAL",
                    "refresh_token": "SYNTHETIC_ALICE_R",
                    "token_type": "Bearer",
                    "expiry": expiryISO,
                    "expires_in": 120,
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
                "id_token": "SYNTHETIC_ALICE_ID",
            ]),
            to: env.agyOAuthTokenURL
        )
        try fileStore.writeData(
            try jsonData([
                "access_token": "SYNTHETIC_ALICE_INITIAL",
                "refresh_token": "SYNTHETIC_ALICE_R",
                "token_type": "Bearer",
                "expiry_date": Int64(now.addingTimeInterval(120).timeIntervalSince1970 * 1000),
            ]),
            to: env.oauthCredsURL
        )

        let alice = makeProfile(id: "agy-zero-alice", email: "alice@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(120))
        let bob = makeProfile(id: "agy-zero-bob", email: "bob@example.test", clientKey: .gcp, expiresAt: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_ALICE_INITIAL",
                    refreshToken: "SYNTHETIC_ALICE_R",
                    idToken: "SYNTHETIC_ALICE_ID",
                    expiresAt: now.addingTimeInterval(120),
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: alice.credentialSlotID
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_BOB_ACCESS",
                    refreshToken: "SYNTHETIC_BOB_R",
                    idToken: "SYNTHETIC_BOB_ID",
                    expiresAt: now.addingTimeInterval(3600),
                    oauthClientKey: "antigravity_gcp"
                )
            ),
            slotID: bob.credentialSlotID
        )

        let subprocessMock = MockAgySubprocessRunner()
        let refreshTransport = MockHTTPTransport { _, index in
            let token = index == 0 ? "SYNTHETIC_ALICE_REFRESHED" : "SYNTHETIC_ALICE_SHOULD_ROLLBACK"
            return HTTPResponse(
                statusCode: 200,
                body: Data(#"{"access_token":"\#(token)","expires_in":3600,"token_type":"Bearer"}"#.utf8)
            )
        }
        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            httpTransport: refreshTransport,
            oauthClientProvider: makeSyntheticClientProvider(),
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        // 1. Active OAuth refresh syncs to gemini/antigravity with -A and ZERO find-generic-password calls.
        let refreshedAlice = try await adapter.refreshCredentialsIfNeeded(for: alice, isActive: true, force: false, now: now)
        let rawAfterRefreshKeychain = await subprocessMock.keychainValue(service: "gemini", account: "antigravity")
        let afterRefreshKeychain = try #require(rawAfterRefreshKeychain)
        let afterRefreshObj = try decodeGoKeyringBase64JSON(afterRefreshKeychain)
        #expect((afterRefreshObj["token"] as? [String: Any])?["access_token"] as? String == "SYNTHETIC_ALICE_REFRESHED")

        // 2. Active refresh sync failure rolls back Keychain from disk backup with ZERO find-generic-password calls.
        let failingRefreshStore = AtomicFileStore(beforeRenameHook: { tempURL in
            if tempURL.lastPathComponent.contains("oauth_creds.json") {
                throw SyntheticSwitchError.injectedMidStepFailure
            }
        })
        let failingRefreshAdapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            httpTransport: refreshTransport,
            oauthClientProvider: makeSyntheticClientProvider(),
            fileStore: failingRefreshStore,
            rollbackFileStore: AtomicFileStore(),
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        do {
            _ = try await failingRefreshAdapter.refreshCredentialsIfNeeded(
                for: refreshedAlice,
                isActive: true,
                force: true,
                now: now.addingTimeInterval(10)
            )
            Issue.record("Expected switchTransactionFailed on failing active refresh sync")
        } catch let error as ProviderAdapterError {
            guard case let .switchTransactionFailed(step, rolledBack, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(step == "sync-active-refresh" && rolledBack)
        }
        let rawRolledBackRefreshKeychain = await subprocessMock.keychainValue(service: "gemini", account: "antigravity")
        let rolledBackRefreshKeychain = try #require(rawRolledBackRefreshKeychain)
        let rolledBackRefreshObj = try decodeGoKeyringBase64JSON(rolledBackRefreshKeychain)
        #expect((rolledBackRefreshObj["token"] as? [String: Any])?["access_token"] as? String == "SYNTHETIC_ALICE_REFRESHED")

        // 3. Failing performAtomicSwitch Alice -> Bob rolls back Keychain from disk backup with ZERO readSecret calls.
        let failingSwitchStore = AtomicFileStore(beforeRenameHook: { tempURL in
            if tempURL.lastPathComponent.contains("storage.json") {
                throw SyntheticSwitchError.injectedMidStepFailure
            }
        })
        let failingSwitchAdapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            fileStore: failingSwitchStore,
            rollbackFileStore: AtomicFileStore(),
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        do {
            _ = try await failingSwitchAdapter.performAtomicSwitch(to: bob, knownAccounts: [refreshedAlice, bob], now: now)
            Issue.record("Expected mid-step switch failure")
        } catch let error as ProviderAdapterError {
            guard case let .switchTransactionFailed(step, rolledBack, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(step == "write-storage-json" && rolledBack)
        }
        let rawRolledBackSwitchKeychain = await subprocessMock.keychainValue(service: "gemini", account: "antigravity")
        let rolledBackSwitchKeychain = try #require(rawRolledBackSwitchKeychain)
        let rolledBackSwitchObj = try decodeGoKeyringBase64JSON(rolledBackSwitchKeychain)
        #expect((rolledBackSwitchObj["token"] as? [String: Any])?["access_token"] as? String == "SYNTHETIC_ALICE_REFRESHED")

        // 4. Successful performAtomicSwitch Alice -> Bob + rollbackLiveState closure also make ZERO readSecret calls.
        let switchResult = try await adapter.performAtomicSwitch(to: bob, knownAccounts: [refreshedAlice, bob], now: now)
        let rawBobKeychain = await subprocessMock.keychainValue(service: "gemini", account: "antigravity")
        let bobKeychain = try #require(rawBobKeychain)
        let bobKeychainObj = try decodeGoKeyringBase64JSON(bobKeychain)
        #expect((bobKeychainObj["token"] as? [String: Any])?["access_token"] as? String == "SYNTHETIC_BOB_ACCESS")

        try await switchResult.rollbackLiveState?()
        let rawRestoredKeychain = await subprocessMock.keychainValue(service: "gemini", account: "antigravity")
        let restoredKeychain = try #require(rawRestoredKeychain)
        let restoredObj = try decodeGoKeyringBase64JSON(restoredKeychain)
        #expect((restoredObj["token"] as? [String: Any])?["access_token"] as? String == "SYNTHETIC_ALICE_REFRESHED")

        let allSecurityCommands = (await subprocessMock.requests())
            .filter { $0.executablePath == "/usr/bin/security" }
            .map { String(decoding: $0.stdinData ?? Data(), as: UTF8.self) }
        #expect(allSecurityCommands.contains { $0.hasPrefix("add-generic-password -A ") })
        #expect(!allSecurityCommands.contains { $0.hasPrefix("find-generic-password") })
    }

    @Test("AntigravityToolsImporter scanLiveAgyState makes zero Keychain readSecret calls when disk token files exist and falls back when absent")
    func importerScanLiveAgyStatePrefersDiskOverKeychain() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiryISO = now.addingTimeInterval(3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

        // 1. Disk-backed live setup: zero Keychain readSecret calls.
        let diskEnv = AntigravityEnvironment.sandbox(rootDirectory: root.appendingPathComponent("disk-backed", isDirectory: true))
        let fileStore = AtomicFileStore()
        try fileStore.writeData(try jsonData(["active": "disk@example.test", "old": []]), to: diskEnv.googleAccountsURL)
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_DISK_ACCESS",
                    "refresh_token": "SYNTHETIC_DISK_REFRESH",
                    "token_type": "Bearer",
                    "expiry": expiryISO,
                    "expires_in": 3600,
                ],
                "auth_method": "consumer",
                "id_token_email": "disk@example.test",
            ]),
            to: diskEnv.agyOAuthTokenURL
        )

        let diskSubprocessMock = MockAgySubprocessRunner(
            initialKeychain: [
                "gemini::antigravity": try encodeGoKeyringBase64JSON([
                    "token": [
                        "access_token": "SYNTHETIC_SHOULD_NOT_READ_KC",
                        "refresh_token": "SYNTHETIC_SHOULD_NOT_READ_R",
                        "expiry": expiryISO,
                    ],
                    "auth_method": "consumer",
                    "id_token_email": "disk@example.test",
                ]),
            ]
        )
        let diskImporter = AntigravityToolsImporter(
            environment: diskEnv,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: diskSubprocessMock),
            logger: TurnaLogger(logFileURL: nil)
        )
        let diskCandidates = try await diskImporter.scanCandidates(now: now)
        #expect(diskCandidates.count == 1)
        let diskCandidate = try #require(diskCandidates.first)
        #expect(diskCandidate.profile.email == "disk@example.test")
        if case let .antigravity(creds)? = diskCandidate.credentials {
            #expect(creds.accessToken == "SYNTHETIC_DISK_ACCESS")
        } else {
            Issue.record("Expected antigravity credentials from disk")
        }
        #expect((await diskSubprocessMock.requests()).isEmpty)

        // 2. Keychain-only setup (no disk token files): falls back to Keychain readSecret cleanly.
        let kcOnlyEnv = AntigravityEnvironment.sandbox(rootDirectory: root.appendingPathComponent("keychain-only", isDirectory: true))
        let kcOnlySubprocessMock = MockAgySubprocessRunner(
            initialKeychain: [
                "gemini::antigravity": try encodeGoKeyringBase64JSON([
                    "token": [
                        "access_token": "SYNTHETIC_KC_ONLY_ACCESS",
                        "refresh_token": "SYNTHETIC_KC_ONLY_REFRESH",
                        "token_type": "Bearer",
                        "expiry": expiryISO,
                        "expires_in": 3600,
                    ],
                    "auth_method": "consumer",
                    "id_token_email": "kconly@example.test",
                ]),
            ]
        )
        let kcOnlyImporter = AntigravityToolsImporter(
            environment: kcOnlyEnv,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: kcOnlySubprocessMock),
            logger: TurnaLogger(logFileURL: nil)
        )
        let kcOnlyCandidates = try await kcOnlyImporter.scanCandidates(now: now)
        #expect(kcOnlyCandidates.count == 1)
        let kcCandidate = try #require(kcOnlyCandidates.first)
        #expect(kcCandidate.profile.email == "kconly@example.test")
        if case let .antigravity(creds)? = kcCandidate.credentials {
            #expect(creds.accessToken == "SYNTHETIC_KC_ONLY_ACCESS")
        } else {
            Issue.record("Expected antigravity credentials from Keychain fallback")
        }
        let kcCommands = (await kcOnlySubprocessMock.requests()).map { String(decoding: $0.stdinData ?? Data(), as: UTF8.self) }
        #expect(kcCommands.contains { $0.hasPrefix("find-generic-password") })

        // 3. Stale disk file belongs to old account while google_accounts.json points to active account in Keychain:
        //    importer must fall back to Keychain and capture the active account's credentials.
        let mismatchEnv = AntigravityEnvironment.sandbox(rootDirectory: root.appendingPathComponent("mismatch-disk-kc", isDirectory: true))
        try fileStore.writeData(try jsonData(["active": "current@example.test", "old": ["stale@example.test"]]), to: mismatchEnv.googleAccountsURL)
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_STALE_DISK_ACCESS",
                    "refresh_token": "SYNTHETIC_STALE_DISK_REFRESH",
                    "expiry": expiryISO,
                ],
                "auth_method": "consumer",
                "id_token_email": "stale@example.test",
            ]),
            to: mismatchEnv.agyOAuthTokenURL
        )
        let mismatchMock = MockAgySubprocessRunner(
            initialKeychain: [
                "gemini::antigravity": try encodeGoKeyringBase64JSON([
                    "token": [
                        "access_token": "SYNTHETIC_CURRENT_KC_ACCESS",
                        "refresh_token": "SYNTHETIC_CURRENT_KC_REFRESH",
                        "token_type": "Bearer",
                        "expiry": expiryISO,
                        "expires_in": 3600,
                    ],
                    "auth_method": "consumer",
                    "id_token_email": "current@example.test",
                ]),
            ]
        )
        let mismatchImporter = AntigravityToolsImporter(
            environment: mismatchEnv,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: mismatchMock),
            logger: TurnaLogger(logFileURL: nil)
        )
        let mismatchCandidates = try await mismatchImporter.scanCandidates(now: now)
        #expect(mismatchCandidates.count == 1)
        let currentCandidate = try #require(mismatchCandidates.first)
        #expect(currentCandidate.profile.email == "current@example.test")
        if case let .antigravity(creds)? = currentCandidate.credentials {
            #expect(creds.accessToken == "SYNTHETIC_CURRENT_KC_ACCESS")
        } else {
            Issue.record("Expected current@example.test credentials from Keychain fallback")
        }
    }

    @Test("performAtomicSwitch preserves Keychain-only unmanaged login before overwrite and restores Keychain-only backup on mid-step rollback")
    func performAtomicSwitchProtectsKeychainOnlyLiveLoginAndRollback() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiryISO = now.addingTimeInterval(3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let keychain = InMemoryKeychainStore()

        let target = AccountProfile(
            id: AccountID("ag-target"),
            provider: .antigravity,
            label: "Target",
            email: "target@example.test",
            oauthClientKey: .enterprise,
            health: .ready
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_TARGET_ACCESS",
                    refreshToken: "SYNTHETIC_TARGET_REFRESH",
                    expiresAt: now.addingTimeInterval(3600),
                    oauthClientKey: AntigravityOAuthClientKey.enterprise.rawValue
                )
            ),
            slotID: target.credentialSlotID
        )

        // Seed ONLY Keychain with an unmanaged live account (no disk files at all).
        let originalKCOnlyPayload = try encodeGoKeyringBase64JSON([
            "token": [
                "access_token": "SYNTHETIC_UNMANAGED_KC_ACCESS",
                "refresh_token": "SYNTHETIC_UNMANAGED_KC_REFRESH",
                "token_type": "Bearer",
                "expiry": expiryISO,
                "expires_in": 3600,
            ],
            "auth_method": "consumer",
            "id_token_email": "unmanaged@example.test",
        ])
        let subprocessMock = MockAgySubprocessRunner(
            initialKeychain: ["gemini::antigravity": originalKCOnlyPayload]
        )

        // 1. Mid-step failure must restore the exact original Keychain-only payload (not delete it).
        let failingStore = AtomicFileStore(beforeRenameHook: { tempURL in
            if tempURL.lastPathComponent.contains("storage.json") {
                throw SyntheticSwitchError.injectedMidStepFailure
            }
        })
        let failingAdapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            fileStore: failingStore,
            rollbackFileStore: AtomicFileStore(),
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        do {
            _ = try await failingAdapter.performAtomicSwitch(to: target, knownAccounts: [target], now: now)
            Issue.record("Expected storage.json failure to trigger rollback")
        } catch let error as ProviderAdapterError {
            guard case let .switchTransactionFailed(step, rolledBack, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(step == "write-storage-json" && rolledBack)
        }
        let restoredAfterFail = await subprocessMock.keychainValue(service: "gemini", account: "antigravity")
        #expect(restoredAfterFail == originalKCOnlyPayload)

        // 2. Successful switch preserves the Keychain-only unmanaged account + credentials in newlyDetectedAccounts & vault.
        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        let switchResult = try await adapter.performAtomicSwitch(to: target, knownAccounts: [target], now: now)
        let detected = try #require(switchResult.newlyDetectedAccounts.first)
        #expect(detected.email == "unmanaged@example.test")
        let savedCreds = try await keychain.readCredentials(slotID: detected.credentialSlotID)
        if case let .antigravity(agCreds)? = savedCreds {
            #expect(agCreds.refreshToken == "SYNTHETIC_UNMANAGED_KC_REFRESH")
        } else {
            Issue.record("Expected unmanaged Keychain-only account credentials to be saved in Turna vault")
        }
    }

    @Test("performAtomicSwitch and active refresh sync keep 2.4KB tokens in security -i (-w -A) and cap oversized id_token under 3.7KB")
    func realisticAndOversizedIDTokensStayInSecurityInteractive() async throws {
        func makeSyntheticJWT(email: String, totalBytes: Int, fill: Character) -> String {
            let payloadBase64URL = Data("{\"email\":\"\(email)\"}".utf8)
                .base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            let prefix = "eyJhbGciOiJSUzI1NiJ9.\(payloadBase64URL)."
            let padCount = max(16, totalBytes - prefix.utf8.count)
            return prefix + String(repeating: String(fill), count: padCount)
        }

        actor RecordedLargeWrites {
            var calls: [(Data, String, String, Bool)] = []
            func record(_ data: Data, _ service: String, _ account: String, _ allowAll: Bool) {
                calls.append((data, service, account, allowAll))
            }
            func snapshot() -> [(Data, String, String, Bool)] { calls }
        }

        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiryISO = now.addingTimeInterval(120).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let keychain = InMemoryKeychainStore()
        let fileStore = AtomicFileStore()

        let aliceInitialAccess = "SYNTHETIC_ALICE_INIT_" + String(repeating: "a", count: 165)
        let aliceRefreshedAccess = "SYNTHETIC_ALICE_FRESH_" + String(repeating: "f", count: 164)
        let aliceRefreshToken = "SYNTHETIC_ALICE_REFRESH_" + String(repeating: "r", count: 70)
        let aliceInitialIDToken = makeSyntheticJWT(email: "alice@example.test", totalBytes: 1_400, fill: "a")
        let aliceRefreshedIDToken = makeSyntheticJWT(email: "alice@example.test", totalBytes: 1_400, fill: "f")

        let bobAccess = "SYNTHETIC_BOB_ACCESS_" + String(repeating: "b", count: 165)
        let bobRefreshToken = "SYNTHETIC_BOB_REFRESH_" + String(repeating: "r", count: 72)
        let bobIDToken = makeSyntheticJWT(email: "bob@example.test", totalBytes: 1_400, fill: "b")

        let carolAccess = "SYNTHETIC_CAROL_ACCESS_" + String(repeating: "c", count: 163)
        let carolRefreshToken = "SYNTHETIC_CAROL_REFRESH_" + String(repeating: "r", count: 70)
        let carolOversizedIDToken = makeSyntheticJWT(email: "carol@example.test", totalBytes: 4_200, fill: "z")
        #expect(aliceInitialIDToken.utf8.count == 1_400)
        #expect(bobIDToken.utf8.count == 1_400)
        #expect(carolOversizedIDToken.utf8.count == 4_200)

        try fileStore.writeData(try jsonData(["active": "alice@example.test", "old": []]), to: env.googleAccountsURL)
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": aliceInitialAccess,
                    "refresh_token": aliceRefreshToken,
                    "token_type": "Bearer",
                    "expiry": expiryISO,
                    "expires_in": 120,
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
                "id_token": aliceInitialIDToken,
            ]),
            to: env.agyOAuthTokenURL
        )
        try fileStore.writeData(
            try jsonData([
                "access_token": aliceInitialAccess,
                "refresh_token": aliceRefreshToken,
                "token_type": "Bearer",
                "id_token": aliceInitialIDToken,
                "expiry_date": Int64(now.addingTimeInterval(120).timeIntervalSince1970 * 1000),
            ]),
            to: env.oauthCredsURL
        )

        let alice = makeProfile(id: "agy-xara-alice", email: "alice@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(120))
        let bob = makeProfile(id: "agy-xara-bob", email: "bob@example.test", clientKey: .gcp, expiresAt: now.addingTimeInterval(3600))
        let carol = makeProfile(id: "agy-xara-carol", email: "carol@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(3600))

        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: aliceInitialAccess,
                    refreshToken: aliceRefreshToken,
                    idToken: aliceInitialIDToken,
                    expiresAt: now.addingTimeInterval(120),
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: alice.credentialSlotID
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: bobAccess,
                    refreshToken: bobRefreshToken,
                    idToken: bobIDToken,
                    expiresAt: now.addingTimeInterval(3600),
                    oauthClientKey: "antigravity_gcp"
                )
            ),
            slotID: bob.credentialSlotID
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: carolAccess,
                    refreshToken: carolRefreshToken,
                    idToken: carolOversizedIDToken,
                    expiresAt: now.addingTimeInterval(3600),
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: carol.credentialSlotID
        )

        let largeWrites = RecordedLargeWrites()
        let subprocessMock = MockAgySubprocessRunner()
        let sharedBridge = SharedKeychainBridge(
            subprocessRunner: subprocessMock,
            largeSecretWriter: { data, service, account, allowAll in
                await largeWrites.record(data, service, account, allowAll)
            }
        )
        let refreshTransport = MockHTTPTransport { _, _ in
            HTTPResponse(
                statusCode: 200,
                body: Data(
                    #"{"access_token":"\#(aliceRefreshedAccess)","id_token":"\#(aliceRefreshedIDToken)","expires_in":3600,"token_type":"Bearer"}"#.utf8
                )
            )
        }
        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            sharedKeychainBridge: sharedBridge,
            httpTransport: refreshTransport,
            oauthClientProvider: makeSyntheticClientProvider(),
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        // 1. Active refresh sync with 1,400-byte id_token (~2,480-byte go-keyring-base64 payload):
        //    writes exclusively via /usr/bin/security -i using -A and -w, zero in-process SecItemAdd calls.
        let refreshedAlice = try await adapter.refreshCredentialsIfNeeded(for: alice, isActive: true, force: false, now: now)
        let rawAfterRefreshPayload = await subprocessMock.keychainValue(service: "gemini", account: "antigravity")
        let afterRefreshPayload = try #require(rawAfterRefreshPayload)
        #expect(afterRefreshPayload.count > 2_000 && afterRefreshPayload.count <= 3_700)
        let afterRefreshObj = try decodeGoKeyringBase64JSON(afterRefreshPayload)
        #expect((afterRefreshObj["token"] as? [String: Any])?["access_token"] as? String == aliceRefreshedAccess)
        #expect(afterRefreshObj["id_token"] as? String == aliceRefreshedIDToken)
        #expect((await largeWrites.snapshot()).isEmpty)

        let refreshRequests = await subprocessMock.requests()
        let refreshAddCommands = refreshRequests
            .filter { $0.executablePath == "/usr/bin/security" }
            .map { String(decoding: $0.stdinData ?? Data(), as: UTF8.self) }
            .filter { $0.hasPrefix("add-generic-password") }
        #expect(refreshAddCommands.count == 1)
        #expect(refreshAddCommands[0].hasPrefix("add-generic-password -A -s \"gemini\" -a \"antigravity\" -w \""))

        // 2. performAtomicSwitch to Bob (1,400-byte id_token, ~2,480-byte go-keyring-base64 payload):
        //    writes exclusively via /usr/bin/security -i using -A and -w, zero in-process SecItemAdd calls.
        let beforeBobCount = refreshRequests.count
        _ = try await adapter.performAtomicSwitch(to: bob, knownAccounts: [refreshedAlice, bob, carol], now: now)
        let rawBobPayload = await subprocessMock.keychainValue(service: "gemini", account: "antigravity")
        let bobPayload = try #require(rawBobPayload)
        #expect(bobPayload.count > 2_000 && bobPayload.count <= 3_700)
        let bobObj = try decodeGoKeyringBase64JSON(bobPayload)
        #expect((bobObj["token"] as? [String: Any])?["access_token"] as? String == bobAccess)
        #expect(bobObj["id_token"] as? String == bobIDToken)
        #expect((await largeWrites.snapshot()).isEmpty)

        let afterBobRequests = await subprocessMock.requests()
        let bobAddCommands = afterBobRequests[beforeBobCount...]
            .filter { $0.executablePath == "/usr/bin/security" }
            .map { String(decoding: $0.stdinData ?? Data(), as: UTF8.self) }
            .filter { $0.hasPrefix("add-generic-password") }
        #expect(bobAddCommands.count == 1)
        #expect(bobAddCommands[0].hasPrefix("add-generic-password -A -s \"gemini\" -a \"antigravity\" -w \""))

        // 3. performAtomicSwitch to Carol (oversized 4,200-byte id_token):
        //    encodeAgyKeychainPayload trims id_token to stay under 3,700 bytes and still writes via /usr/bin/security -i.
        let beforeCarolCount = afterBobRequests.count
        _ = try await adapter.performAtomicSwitch(to: carol, knownAccounts: [refreshedAlice, bob, carol], now: now)
        let rawCarolPayload = await subprocessMock.keychainValue(service: "gemini", account: "antigravity")
        let carolPayload = try #require(rawCarolPayload)
        #expect(carolPayload.count <= 3_700)
        let carolObj = try decodeGoKeyringBase64JSON(carolPayload)
        #expect((carolObj["token"] as? [String: Any])?["access_token"] as? String == carolAccess)
        #expect(carolObj["id_token_email"] as? String == "carol@example.test")
        #expect(carolObj["id_token"] == nil)
        #expect((await largeWrites.snapshot()).isEmpty)

        let allRequests = await subprocessMock.requests()
        let carolAddCommands = allRequests[beforeCarolCount...]
            .filter { $0.executablePath == "/usr/bin/security" }
            .map { String(decoding: $0.stdinData ?? Data(), as: UTF8.self) }
            .filter { $0.hasPrefix("add-generic-password") }
        #expect(carolAddCommands.count == 1)
        #expect(carolAddCommands[0].hasPrefix("add-generic-password -A -s \"gemini\" -a \"antigravity\" "))

        for req in allRequests where req.executablePath == "/usr/bin/security" {
            #expect(req.arguments == ["-i"])
            let cmd = String(decoding: req.stdinData ?? Data(), as: UTF8.self)
            #expect(!cmd.hasPrefix("find-generic-password"))
        }

        // 4. Startup repair rewrites a fresh matching active account's Keychain entry via /usr/bin/security -i (-A).
        let repaired = try await adapter.repairLiveKeychainPartitionIfMatching(activeAccount: carol, now: now)
        #expect(repaired)
        let repairedPayload = try #require(await subprocessMock.keychainValue(service: "gemini", account: "antigravity"))
        #expect(repairedPayload.count <= 3_700)

        // 5. Disk-derived rollback backup preserves an existing oversized id_token untruncated when a switch fails mid-step.
        let failingMidSwitchStore = AtomicFileStore(beforeRenameHook: { tempURL in
            if tempURL.lastPathComponent.contains("storage.json") {
                throw SyntheticSwitchError.injectedMidStepFailure
            }
        })
        let failingMidSwitchAdapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            sharedKeychainBridge: sharedBridge,
            fileStore: failingMidSwitchStore,
            rollbackFileStore: AtomicFileStore(),
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        do {
            _ = try await failingMidSwitchAdapter.performAtomicSwitch(
                to: bob,
                knownAccounts: [refreshedAlice, bob, carol],
                now: now
            )
            Issue.record("Expected storage.json failure to trigger rollback")
        } catch {
            // Expected rollback; Carol's disk file still carries her 4,200-byte id_token, so rollback restores it untruncated.
        }
        let recordedRollbacks = await largeWrites.snapshot()
        let restoredCarolPayload = try #require(recordedRollbacks.last?.0)
        let restoredCarolObj = try decodeGoKeyringBase64JSON(restoredCarolPayload)
        #expect(restoredCarolObj["id_token"] as? String == carolOversizedIDToken)

        // 6. Oversized access_token that still exceeds security -i after stripping id_token fails closed before deleting Keychain.
        _ = try await adapter.performAtomicSwitch(to: bob, knownAccounts: [refreshedAlice, bob, carol], now: now)
        let preFailPayload = try #require(await subprocessMock.keychainValue(service: "gemini", account: "antigravity"))
        let hugeAccount = AccountProfile(
            id: AccountID("ag-huge"),
            provider: .antigravity,
            label: "Huge",
            email: "huge@example.test",
            oauthClientKey: .enterprise,
            health: .ready
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "ya29." + String(repeating: "X", count: 3_600),
                    refreshToken: "1//" + String(repeating: "Y", count: 400),
                    expiresAt: now.addingTimeInterval(3_600),
                    oauthClientKey: AntigravityOAuthClientKey.enterprise.rawValue
                )
            ),
            slotID: hugeAccount.credentialSlotID
        )
        do {
            _ = try await adapter.performAtomicSwitch(
                to: hugeAccount,
                knownAccounts: [refreshedAlice, bob, carol, hugeAccount],
                now: now
            )
            Issue.record("Expected oversized access/refresh token to fail closed before mutating Keychain")
        } catch let error as ProviderAdapterError {
            guard case let .switchTransactionFailed(step, rolledBack, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(step == "encode-keychain-payload" && rolledBack)
        }
        let postFailPayload = try #require(await subprocessMock.keychainValue(service: "gemini", account: "antigravity"))
        #expect(postFailPayload == preFailPayload)
    }

    @Test("syncFresherLiveTokenBackIfApplicable ignores fresher disk tokens belonging to another account or unidentifiable split disk state")
    func syncFresherLiveTokenIgnoresOtherAccountAndUnidentifiableDiskTokens() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let keychain = InMemoryKeychainStore()
        let fileStore = AtomicFileStore()
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let aliceStoredExpiry = now.addingTimeInterval(1_200)
        let bobFresherExpiry = now.addingTimeInterval(3_500)
        let bobFresherISO = bobFresherExpiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

        // Active marker claims Alice, but legacy token belongs to Bob and oauth_creds.json has no email.
        try fileStore.writeData(
            try jsonData(["active": "alice@example.test", "old": []]),
            to: env.googleAccountsURL
        )
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_BOB_STALE_DISK_ACCESS",
                    "refresh_token": "SYNTHETIC_BOB_STALE_DISK_R",
                    "token_type": "Bearer",
                    "expiry": bobFresherISO,
                    "expires_in": 3500,
                ],
                "auth_method": "consumer",
                "id_token_email": "bob@example.test",
            ]),
            to: env.legacyAgyOAuthTokenURL
        )
        try fileStore.writeData(
            try jsonData([
                "access_token": "SYNTHETIC_UNLABELLED_BOB_ACCESS",
                "refresh_token": "SYNTHETIC_UNLABELLED_BOB_R",
                "token_type": "Bearer",
                "expiry_date": Int64(bobFresherExpiry.timeIntervalSince1970 * 1000),
            ]),
            to: env.oauthCredsURL
        )

        let alice = makeProfile(
            id: "agy-alice-filter",
            email: "alice@example.test",
            clientKey: .enterprise,
            expiresAt: aliceStoredExpiry
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_ALICE_VAULT_ACCESS",
                    refreshToken: "SYNTHETIC_ALICE_VAULT_R",
                    expiresAt: aliceStoredExpiry,
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: alice.credentialSlotID
        )

        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            fileStore: fileStore,
            subprocessRunner: MockAgySubprocessRunner(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        let checked = try await adapter.refreshCredentialsIfNeeded(
            for: alice,
            isActive: false,
            force: false,
            now: now
        )
        #expect(checked.tokenExpiresAt == aliceStoredExpiry)

        let storedAfter = try #require(try await keychain.readCredentials(slotID: alice.credentialSlotID))
        if case let .antigravity(creds) = storedAfter {
            #expect(creds.accessToken == "SYNTHETIC_ALICE_VAULT_ACCESS")
            #expect(creds.refreshToken == "SYNTHETIC_ALICE_VAULT_R")
        } else {
            Issue.record("Expected antigravity credentials in Alice's vault slot")
        }
    }

    @Test("Active refresh on Keychain-only live login backs up and restores Keychain on disk write failure, and fails closed if backup read fails")
    func activeRefreshKeychainOnlyLoginBacksUpAndRestoresKeychainOnDiskFailure() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let keychain = InMemoryKeychainStore()
        let setupStore = AtomicFileStore()
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // google_accounts.json matches Alice, but no disk token files exist (Keychain-only active login).
        try setupStore.writeData(
            try jsonData(["active": "alice@example.test", "old": []]),
            to: env.googleAccountsURL
        )

        let existingKeychainPayload = try encodeGoKeyringBase64JSON([
            "token": [
                "access_token": "SYNTHETIC_ALICE_KEYCHAIN_ONLY",
                "refresh_token": "SYNTHETIC_ALICE_KC_R",
                "token_type": "Bearer",
                "expiry": now.addingTimeInterval(300).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
            ],
            "auth_method": "consumer",
            "id_token_email": "alice@example.test",
        ])
        let subprocessMock = MockAgySubprocessRunner(
            initialKeychain: ["gemini::antigravity": existingKeychainPayload]
        )

        let alice = makeProfile(
            id: "agy-alice-kc-only",
            email: "alice@example.test",
            clientKey: .enterprise,
            expiresAt: now.addingTimeInterval(120)
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_ALICE_KEYCHAIN_ONLY",
                    refreshToken: "SYNTHETIC_ALICE_KC_R",
                    expiresAt: now.addingTimeInterval(120),
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: alice.credentialSlotID
        )

        let refreshTransport = MockHTTPTransport { _, _ in
            HTTPResponse(
                statusCode: 200,
                body: Data(#"{"access_token":"SYNTHETIC_ALICE_NEW_ACCESS","expires_in":3600,"token_type":"Bearer"}"#.utf8)
            )
        }
        let failingStore = AtomicFileStore(beforeRenameHook: { tempURL in
            if tempURL.lastPathComponent.contains("oauth_creds.json") {
                throw SyntheticSwitchError.injectedMidStepFailure
            }
        })
        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            httpTransport: refreshTransport,
            oauthClientProvider: makeSyntheticClientProvider(),
            fileStore: failingStore,
            rollbackFileStore: AtomicFileStore(),
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        // 1. Mid-step disk failure restores original Keychain item instead of deleting it.
        do {
            _ = try await adapter.refreshCredentialsIfNeeded(
                for: alice,
                isActive: true,
                force: true,
                now: now
            )
            Issue.record("Expected sync-active-refresh failure")
        } catch let error as ProviderAdapterError {
            guard case let .switchTransactionFailed(step, rolledBack, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(step == "sync-active-refresh" && rolledBack)
        }
        let restoredPayload = try #require(await subprocessMock.keychainValue(service: "gemini", account: "antigravity"))
        let restoredObj = try decodeGoKeyringBase64JSON(restoredPayload)
        #expect((restoredObj["token"] as? [String: Any])?["access_token"] as? String == "SYNTHETIC_ALICE_KEYCHAIN_ONLY")

        // 2. If Keychain backup read fails, abort fail-closed at step "backup-keychain" without overwriting Keychain.
        await subprocessMock.setFailFindPasswordExitCode(128)
        do {
            _ = try await adapter.refreshCredentialsIfNeeded(
                for: alice,
                isActive: true,
                force: true,
                now: now.addingTimeInterval(5)
            )
            Issue.record("Expected backup-keychain failure")
        } catch let error as ProviderAdapterError {
            guard case let .switchTransactionFailed(step, rolledBack, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(step == "backup-keychain" && rolledBack)
        }
        let untouchedPayload = try #require(await subprocessMock.keychainValue(service: "gemini", account: "antigravity"))
        #expect(untouchedPayload == restoredPayload)
    }

    @Test("Background agy CLI writing Account B to agyOAuthTokenURL while google_accounts.json stays Account A detects external switch without contaminating Account A vault")
    func backgroundAgySwitchToBobDetectedWithoutOverwritingAliceVault() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let fileStore = AtomicFileStore()
        let subprocessMock = MockAgySubprocessRunner()

        let aliceJWT = try makeSignedTestJWT(email: "alice@example.test", sub: "sub-alice")
        let bobJWT = try makeSignedTestJWT(email: "bob@example.test", sub: "sub-bob")

        let alice = AccountProfile(
            id: AccountID("agy-bg-alice"),
            provider: .antigravity,
            label: "Alice",
            email: "alice@example.test",
            providerAccountID: "sub-alice",
            oauthClientKey: .enterprise,
            health: .active,
            tokenExpiresAt: now.addingTimeInterval(1_800)
        )
        let bob = AccountProfile(
            id: AccountID("agy-bg-bob"),
            provider: .antigravity,
            label: "Bob",
            email: "bob@example.test",
            providerAccountID: "sub-bob",
            oauthClientKey: .gcp,
            health: .ready,
            tokenExpiresAt: now.addingTimeInterval(3_600)
        )

        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_ALICE_ACCESS",
                    refreshToken: "SYNTHETIC_ALICE_R",
                    idToken: aliceJWT,
                    expiresAt: now.addingTimeInterval(1_800),
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: alice.credentialSlotID
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_BOB_ACCESS",
                    refreshToken: "SYNTHETIC_BOB_R",
                    idToken: bobJWT,
                    expiresAt: now.addingTimeInterval(3_600),
                    oauthClientKey: "antigravity_gcp"
                )
            ),
            slotID: bob.credentialSlotID
        )

        let refreshTransport = MockHTTPTransport { _, _ in
            HTTPResponse(
                statusCode: 200,
                body: Data(#"{"access_token":"SYNTHETIC_ALICE_REFRESHED","id_token":"\#(aliceJWT)","expires_in":3600,"token_type":"Bearer"}"#.utf8)
            )
        }
        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            httpTransport: refreshTransport,
            oauthClientProvider: makeSyntheticClientProvider(),
            fileStore: fileStore,
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        let aliceSwitch = try await adapter.performAtomicSwitch(
            to: alice,
            knownAccounts: [alice, bob],
            now: now
        )

        // Background `agy` CLI logs into / refreshes Bob in agyOAuthTokenURL without touching google_accounts.json.
        let bobFresherExpiry = now.addingTimeInterval(7_200)
        let bobFresherISO = bobFresherExpiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_BOB_BG_ACCESS",
                    "refresh_token": "SYNTHETIC_BOB_BG_R",
                    "token_type": "Bearer",
                    "expiry": bobFresherISO,
                    "expires_in": 7200,
                ],
                "auth_method": "consumer",
                "id_token_email": "bob@example.test",
                "id_token": bobJWT,
            ]),
            to: env.agyOAuthTokenURL
        )

        // 1. With recordedFingerprints: detects agyOAuthTokenURL changed to Bob while google_accounts.json stayed Alice.
        let obsWithFingerprints = try await adapter.observeExternalLiveState(
            expectedActive: alice,
            knownAccounts: [alice, bob],
            recordedFingerprints: aliceSwitch.liveFileFingerprints,
            now: now.addingTimeInterval(60)
        )
        guard case let .switchedExternally(matchingID, externalLabel, _) = obsWithFingerprints else {
            Issue.record("Expected .switchedExternally to Bob, got \(obsWithFingerprints)")
            return
        }
        #expect(matchingID == bob.id)
        #expect(externalLabel == "bob@example.test")

        let aliceStoredAfterObs = try #require(try await keychain.readCredentials(slotID: alice.credentialSlotID))
        if case let .antigravity(aliceCreds) = aliceStoredAfterObs {
            #expect(aliceCreds.accessToken == "SYNTHETIC_ALICE_ACCESS")
            #expect(aliceCreds.refreshToken == "SYNTHETIC_ALICE_R")
            #expect(aliceCreds.idToken == aliceJWT)
        } else {
            Issue.record("Expected Alice's antigravity vault credentials to remain intact")
        }

        // 2. With empty recordedFingerprints: still prefers agyOAuthTokenURL over stale google_accounts.json.
        let obsCold = try await adapter.observeExternalLiveState(
            expectedActive: alice,
            knownAccounts: [alice, bob],
            recordedFingerprints: [:],
            now: now.addingTimeInterval(60)
        )
        guard case let .switchedExternally(coldID, coldLabel, _) = obsCold else {
            Issue.record("Expected cold .switchedExternally to Bob, got \(obsCold)")
            return
        }
        #expect(coldID == bob.id)
        #expect(coldLabel == "bob@example.test")

        // 3. Split live disk state (google_accounts.json = Alice vs agyOAuthTokenURL = Bob) blocks Keychain repair
        //    and active live overwrite.
        let repaired = try await adapter.repairLiveKeychainPartitionIfMatching(activeAccount: alice, now: now)
        #expect(!repaired)

        _ = try await adapter.refreshCredentialsIfNeeded(for: alice, isActive: true, force: true, now: now)
        let agyTokenAfterRefresh = try String(contentsOf: env.agyOAuthTokenURL, encoding: .utf8)
        #expect(agyTokenAfterRefresh.contains("SYNTHETIC_BOB_BG_ACCESS"))
    }

    @Test("Self-camouflaged chimera files and poisoned vault slots quarantine with identity mismatch without calling Cloud Code or stamping wrong email")
    func selfCamouflagedChimeraFileAndPoisonedVaultSlotQuarantineWithoutImpersonation() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let fileStore = AtomicFileStore()
        let subprocessMock = MockAgySubprocessRunner()

        let aliceJWT = try makeSignedTestJWT(email: "alice@example.test", sub: "sub-alice")
        let bobJWT = try makeSignedTestJWT(email: "bob@example.test", sub: "sub-bob", name: "Bob Real")

        let alice = AccountProfile(
            id: AccountID("agy-chimera-alice"),
            provider: .antigravity,
            label: "Alice",
            email: "alice@example.test",
            providerAccountID: "sub-alice",
            oauthClientKey: .enterprise,
            health: .active,
            tokenExpiresAt: now.addingTimeInterval(3_600)
        )
        let bob = AccountProfile(
            id: AccountID("agy-chimera-bob"),
            provider: .antigravity,
            label: "Bob",
            email: "bob@example.test",
            providerAccountID: "sub-bob",
            oauthClientKey: .enterprise,
            health: .ready,
            tokenExpiresAt: now.addingTimeInterval(3_600)
        )

        // Part 1: Self-camouflaged file on disk (outer id_token_email: alice, signed JWT: bob/sub-bob).
        let fresherISO = now.addingTimeInterval(7_200).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        try fileStore.writeData(
            try jsonData(["active": "alice@example.test", "old": []]),
            to: env.googleAccountsURL
        )
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_CHIMERA_BOB_ACCESS",
                    "refresh_token": "SYNTHETIC_CHIMERA_BOB_R",
                    "token_type": "Bearer",
                    "expiry": fresherISO,
                    "expires_in": 7200,
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
                "id_token": bobJWT,
            ]),
            to: env.agyOAuthTokenURL
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_ALICE_GOOD",
                    refreshToken: "SYNTHETIC_ALICE_GOOD_R",
                    idToken: aliceJWT,
                    expiresAt: now.addingTimeInterval(3_600),
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: alice.credentialSlotID
        )

        let zeroCallTransport = MockHTTPTransport { _, _ in
            HTTPResponse(statusCode: 500, body: Data("should never be called".utf8))
        }
        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            httpTransport: zeroCallTransport,
            oauthClientProvider: makeSyntheticClientProvider(),
            fileStore: fileStore,
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        let chimeraObs = try await adapter.observeExternalLiveState(
            expectedActive: alice,
            knownAccounts: [alice, bob],
            recordedFingerprints: [:],
            now: now
        )
        guard case let .switchedExternally(chimeraID, chimeraLabel, _) = chimeraObs else {
            Issue.record("Expected .switchedExternally to Bob for chimera file, got \(chimeraObs)")
            return
        }
        #expect(chimeraID == bob.id)
        #expect(chimeraLabel == "bob@example.test")

        let aliceVaultAfterChimera = try #require(try await keychain.readCredentials(slotID: alice.credentialSlotID))
        if case let .antigravity(aliceCreds) = aliceVaultAfterChimera {
            #expect(aliceCreds.accessToken == "SYNTHETIC_ALICE_GOOD")
            #expect(aliceCreds.refreshToken == "SYNTHETIC_ALICE_GOOD_R")
        } else {
            Issue.record("Expected Alice's vault slot to remain untouched after chimera observation")
        }

        // Part 2: Poisoned vault slot holding Bob's JWT under Alice's profile.
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_POISONED_BOB_ACCESS",
                    refreshToken: "SYNTHETIC_POISONED_BOB_R",
                    idToken: bobJWT,
                    expiresAt: now.addingTimeInterval(3_600),
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: alice.credentialSlotID
        )

        do {
            _ = try await adapter.fetchQuota(for: alice)
            Issue.record("Expected fetchQuota to throw quarantinable(.invalidToken) on identity mismatch")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, message) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(reason == .invalidToken)
            #expect(message.contains("identity mismatch"))
        }

        do {
            _ = try await adapter.refreshCredentialsIfNeeded(for: alice, isActive: true, force: true, now: now)
            Issue.record("Expected refreshCredentialsIfNeeded to throw quarantinable(.invalidToken) on identity mismatch")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, message) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(reason == .invalidToken)
            #expect(message.contains("identity mismatch"))
        }

        do {
            _ = try await adapter.performAtomicSwitch(to: alice, knownAccounts: [alice, bob], now: now)
            Issue.record("Expected performAtomicSwitch to throw quarantinable(.invalidToken) on identity mismatch")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, message) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(reason == .invalidToken)
            #expect(message.contains("identity mismatch"))
        }

        #expect((await zeroCallTransport.requests()).isEmpty)

        // Part 3: Poisoned vault slot with NO stored id_token (only Bob's refresh_token):
        //         refresh returns Bob's signed JWT and MUST quarantine BEFORE saving to vault,
        //         stamping alice onto Bob's JWT, or calling Cloud Code.
        let refreshEnv = AntigravityEnvironment.sandbox(rootDirectory: root.appendingPathComponent("refresh-poison", isDirectory: true))
        let aliceBaselineExpiry = now.addingTimeInterval(-60).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        try fileStore.writeData(
            try jsonData(["active": "alice@example.test", "old": []]),
            to: refreshEnv.googleAccountsURL
        )
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_BASELINE",
                    "refresh_token": "SYNTHETIC_ALICE_BASELINE_R",
                    "token_type": "Bearer",
                    "expiry": aliceBaselineExpiry,
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
                "id_token": aliceJWT,
            ]),
            to: refreshEnv.agyOAuthTokenURL
        )

        let poisonedRefreshKeychain = InMemoryKeychainStore()
        try await poisonedRefreshKeychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_EXPIRED_ACCESS",
                    refreshToken: "SYNTHETIC_BOB_REFRESH_ONLY",
                    idToken: nil,
                    expiresAt: now.addingTimeInterval(-60),
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: alice.credentialSlotID
        )

        let bobRefreshTransport = MockHTTPTransport { request, _ in
            if request.url == AntigravityProtocolConstants.googleTokenEndpoint {
                return HTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"access_token":"SYNTHETIC_BOB_NEW_ACCESS","id_token":"\#(bobJWT)","expires_in":3600,"token_type":"Bearer"}"#.utf8)
                )
            }
            return HTTPResponse(statusCode: 500, body: Data("Cloud Code must never be called".utf8))
        }
        let refreshAdapter = AntigravityAdapter(
            environment: refreshEnv,
            keychainStore: poisonedRefreshKeychain,
            httpTransport: bobRefreshTransport,
            oauthClientProvider: makeSyntheticClientProvider(),
            fileStore: fileStore,
            subprocessRunner: MockAgySubprocessRunner(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        do {
            _ = try await refreshAdapter.refreshCredentialsIfNeeded(for: alice, isActive: true, force: true, now: now)
            Issue.record("Expected refreshCredentialsIfNeeded to reject Bob's refreshed JWT for Alice")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, message) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(reason == .invalidToken)
            #expect(message.contains("identity mismatch"))
        }

        do {
            _ = try await refreshAdapter.fetchQuota(for: alice)
            Issue.record("Expected fetchQuota to reject Bob's refreshed JWT for Alice before Cloud Code")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, message) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(reason == .invalidToken)
            #expect(message.contains("identity mismatch"))
        }

        let refreshSent = await bobRefreshTransport.requests()
        #expect(refreshSent.allSatisfy { $0.url == AntigravityProtocolConstants.googleTokenEndpoint })

        let vaultAfterRejectedRefresh = try #require(try await poisonedRefreshKeychain.readCredentials(slotID: alice.credentialSlotID))
        if case let .antigravity(creds) = vaultAfterRejectedRefresh {
            #expect(creds.accessToken == "SYNTHETIC_EXPIRED_ACCESS")
            #expect(creds.idToken == nil)
        } else {
            Issue.record("Expected original un-updated vault slot after rejected refresh")
        }
        let liveFileAfterRejectedRefresh = try String(contentsOf: refreshEnv.agyOAuthTokenURL, encoding: .utf8)
        #expect(!liveFileAfterRejectedRefresh.contains("SYNTHETIC_BOB_NEW_ACCESS"))
        #expect(liveFileAfterRejectedRefresh.contains("SYNTHETIC_ALICE_BASELINE"))

        // Part 4: Matching email in JWT but mismatched sub vs AccountProfile.providerAccountID also quarantines.
        let wrongSubJWT = try makeSignedTestJWT(email: "alice@example.test", sub: "sub-impostor")
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_WRONG_SUB_ACCESS",
                    refreshToken: "SYNTHETIC_WRONG_SUB_R",
                    idToken: wrongSubJWT,
                    expiresAt: now.addingTimeInterval(3_600),
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: alice.credentialSlotID
        )
        do {
            _ = try await adapter.fetchQuota(for: alice)
            Issue.record("Expected sub mismatch to quarantine with identity mismatch")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, message) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(reason == .invalidToken)
            #expect(message.contains("identity mismatch"))
        }
        #expect((await zeroCallTransport.requests()).isEmpty)
    }

    @Test("syncFresherLiveTokenBackIfApplicable guards refresh_token rotation, ignores unlabelled oauth_creds.json, and importer blocks unlabelled cross-account attribution")
    func syncFresherLiveTokenRefreshRotationGuardAndImporterAttributionGuards() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root.appendingPathComponent("sync-guard", isDirectory: true))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let fileStore = AtomicFileStore()

        let aliceJWT = try makeSignedTestJWT(email: "alice@example.test", sub: "sub-alice")
        let bobJWT = try makeSignedTestJWT(email: "bob@example.test", sub: "sub-bob")
        let oldExpiry = now.addingTimeInterval(300)
        let fresherExpiry = now.addingTimeInterval(3_600)
        let fresherISO = fresherExpiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

        let alice = AccountProfile(
            id: AccountID("agy-sync-alice"),
            provider: .antigravity,
            label: "Alice",
            email: "alice@example.test",
            providerAccountID: "sub-alice",
            oauthClientKey: .enterprise,
            health: .active,
            tokenExpiresAt: oldExpiry
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_ALICE_OLD_ACCESS",
                    refreshToken: "SYNTHETIC_ALICE_OLD_R",
                    idToken: aliceJWT,
                    expiresAt: oldExpiry,
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: alice.credentialSlotID
        )

        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            fileStore: fileStore,
            subprocessRunner: MockAgySubprocessRunner(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        // 1. Unlabelled oauth_creds.json is completely ignored by syncFresherLiveTokenBackIfApplicable.
        try fileStore.writeData(
            try jsonData(["active": "alice@example.test", "old": []]),
            to: env.googleAccountsURL
        )
        try fileStore.writeData(
            try jsonData([
                "access_token": "SYNTHETIC_UNLABELLED_OC_ACCESS",
                "refresh_token": "SYNTHETIC_UNLABELLED_OC_R",
                "token_type": "Bearer",
                "expiry_date": Int64(fresherExpiry.timeIntervalSince1970 * 1000),
            ]),
            to: env.oauthCredsURL
        )

        _ = try await adapter.observeExternalLiveState(
            expectedActive: alice,
            knownAccounts: [alice],
            recordedFingerprints: [:],
            now: now
        )
        let storedAfterUnlabelled = try #require(try await keychain.readCredentials(slotID: alice.credentialSlotID))
        if case let .antigravity(creds) = storedAfterUnlabelled {
            #expect(creds.accessToken == "SYNTHETIC_ALICE_OLD_ACCESS")
            #expect(creds.refreshToken == "SYNTHETIC_ALICE_OLD_R")
        } else {
            Issue.record("Expected Alice vault credentials to remain unchanged on unlabelled oauth_creds.json")
        }

        // 2. agyOAuthTokenURL with matching outer id_token_email and DIFFERENT refresh_token but NO signed JWT
        //    is refused (cannot overwrite stored refresh_token without matching signed id_token JWT).
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_UNSIGNED_ROTATED_ACCESS",
                    "refresh_token": "SYNTHETIC_DIFFERENT_UNSIGNED_R",
                    "token_type": "Bearer",
                    "expiry": fresherISO,
                    "expires_in": 3600,
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
            ]),
            to: env.agyOAuthTokenURL
        )

        _ = try await adapter.observeExternalLiveState(
            expectedActive: alice,
            knownAccounts: [alice],
            recordedFingerprints: [:],
            now: now
        )
        let storedAfterUnsigned = try #require(try await keychain.readCredentials(slotID: alice.credentialSlotID))
        if case let .antigravity(creds) = storedAfterUnsigned {
            #expect(creds.accessToken == "SYNTHETIC_ALICE_OLD_ACCESS")
            #expect(creds.refreshToken == "SYNTHETIC_ALICE_OLD_R")
        } else {
            Issue.record("Expected Alice stored refresh_token to remain protected without signed JWT")
        }

        // 3. agyOAuthTokenURL with DIFFERENT refresh_token backed by Alice's matching signed id_token JWT IS synced back.
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_SIGNED_ROTATED_ACCESS",
                    "refresh_token": "SYNTHETIC_VERIFIED_ROTATED_R",
                    "token_type": "Bearer",
                    "expiry": fresherISO,
                    "expires_in": 3600,
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
                "id_token": aliceJWT,
            ]),
            to: env.agyOAuthTokenURL
        )

        let signedObs = try await adapter.observeExternalLiveState(
            expectedActive: alice,
            knownAccounts: [alice],
            recordedFingerprints: [:],
            now: now
        )
        guard case .sameAccountRefreshed = signedObs else {
            Issue.record("Expected .sameAccountRefreshed for signed rotated token, got \(signedObs)")
            return
        }
        let storedAfterSigned = try #require(try await keychain.readCredentials(slotID: alice.credentialSlotID))
        if case let .antigravity(creds) = storedAfterSigned {
            #expect(creds.accessToken == "SYNTHETIC_SIGNED_ROTATED_ACCESS")
            #expect(creds.refreshToken == "SYNTHETIC_VERIFIED_ROTATED_R")
        } else {
            Issue.record("Expected Alice vault credentials to update for signed matching JWT")
        }

        // 4a. AntigravityToolsImporter: chimera agyOAuthTokenURL (outer alice, JWT bob) + unlabelled oauth_creds.json
        //     must NOT attach either token to Alice.
        let impChimeraEnv = AntigravityEnvironment.sandbox(rootDirectory: root.appendingPathComponent("imp-chimera", isDirectory: true))
        try fileStore.writeData(
            try jsonData(["active": "alice@example.test", "old": []]),
            to: impChimeraEnv.googleAccountsURL
        )
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_IMP_CHIMERA_ACCESS",
                    "refresh_token": "SYNTHETIC_IMP_CHIMERA_R",
                    "expiry": fresherISO,
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
                "id_token": bobJWT,
            ]),
            to: impChimeraEnv.agyOAuthTokenURL
        )
        try fileStore.writeData(
            try jsonData([
                "access_token": "SYNTHETIC_IMP_UNLAB_ACCESS",
                "refresh_token": "SYNTHETIC_IMP_UNLAB_R",
                "expiry_date": Int64(fresherExpiry.timeIntervalSince1970 * 1000),
            ]),
            to: impChimeraEnv.oauthCredsURL
        )
        let chimeraImporter = AntigravityToolsImporter(
            environment: impChimeraEnv,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: MockAgySubprocessRunner()),
            logger: TurnaLogger(logFileURL: nil)
        )
        let chimeraCandidates = try await chimeraImporter.scanCandidates(now: now)
        let impAlice = try #require(chimeraCandidates.first { $0.profile.email == "alice@example.test" })
        #expect(impAlice.credentials == nil)

        // 4b. AntigravityToolsImporter: when no anchor email/sub exists, never combine unrelated unlabelled files.
        let impNoAnchorEnv = AntigravityEnvironment.sandbox(rootDirectory: root.appendingPathComponent("imp-no-anchor", isDirectory: true))
        let olderISO = now.addingTimeInterval(600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ANCHOR_ONLY_ACCESS",
                    "refresh_token": "SYNTHETIC_ANCHOR_ONLY_R",
                    "expiry": olderISO,
                ],
                "auth_method": "consumer",
            ]),
            to: impNoAnchorEnv.agyOAuthTokenURL
        )
        try fileStore.writeData(
            try jsonData([
                "access_token": "SYNTHETIC_OTHER_UNLAB_ACCESS",
                "refresh_token": "SYNTHETIC_OTHER_UNLAB_R",
                "expiry_date": Int64(fresherExpiry.timeIntervalSince1970 * 1000),
            ]),
            to: impNoAnchorEnv.oauthCredsURL
        )
        let noAnchorImporter = AntigravityToolsImporter(
            environment: impNoAnchorEnv,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: MockAgySubprocessRunner()),
            logger: TurnaLogger(logFileURL: nil)
        )
        let noAnchorCandidates = try await noAnchorImporter.scanCandidates(now: now)
        let noAnchorCandidate = try #require(noAnchorCandidates.first)
        if case let .antigravity(creds)? = noAnchorCandidate.credentials {
            #expect(creds.accessToken == "SYNTHETIC_ANCHOR_ONLY_ACCESS")
            #expect(creds.refreshToken == "SYNTHETIC_ANCHOR_ONLY_R")
        } else {
            Issue.record("Expected credentials solely from the single anchor source")
        }

        // 4c. AntigravityToolsImporter: with anchor email = alice, do NOT attach an unlabelled primary candidate
        //     when another disk candidate carries a conflicting non-nil email (bob).
        let impConflictEnv = AntigravityEnvironment.sandbox(rootDirectory: root.appendingPathComponent("imp-conflict", isDirectory: true))
        try fileStore.writeData(
            try jsonData(["active": "alice@example.test", "old": []]),
            to: impConflictEnv.googleAccountsURL
        )
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_UNLAB_PRIMARY_ACCESS",
                    "refresh_token": "SYNTHETIC_UNLAB_PRIMARY_R",
                    "expiry": fresherISO,
                ],
                "auth_method": "consumer",
            ]),
            to: impConflictEnv.agyOAuthTokenURL
        )
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_BOB_LEGACY_ACCESS",
                    "refresh_token": "SYNTHETIC_BOB_LEGACY_R",
                    "expiry": olderISO,
                ],
                "auth_method": "consumer",
                "id_token_email": "bob@example.test",
            ]),
            to: impConflictEnv.legacyAgyOAuthTokenURL
        )
        let conflictImporter = AntigravityToolsImporter(
            environment: impConflictEnv,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: MockAgySubprocessRunner()),
            logger: TurnaLogger(logFileURL: nil)
        )
        let conflictCandidates = try await conflictImporter.scanCandidates(now: now)
        let conflictAlice = try #require(conflictCandidates.first { $0.profile.email == "alice@example.test" })
        #expect(conflictAlice.credentials == nil)
    }

    @Test("Stale agy session writeback harvests standby account, restores active credentials after pre-refresh, and performs zero Keychain decrypt reads")
    func healsStaleAgySessionWritebackHarvestsStandbyAndRestoresActiveWithoutKeychainReads() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let clock = VirtualClock(Date(timeIntervalSince1970: 1_800_000_000))
        let now = clock.now()
        let keychain = InMemoryKeychainStore()
        let fileStore = AtomicFileStore()
        let subprocessMock = MockAgySubprocessRunner(psOutput: "64856 /usr/local/bin/agy acp\n")

        let aliceDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "a", count: 64),
            macMachineId: String(repeating: "b", count: 64),
            devDeviceId: "11111111-1111-4111-8111-111111111111",
            sqmId: "{11111111-1111-4111-8111-111111111111}",
            serviceMachineId: "11111111-1111-4111-8111-111111111111"
        )
        let bobDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "c", count: 64),
            macMachineId: String(repeating: "d", count: 64),
            devDeviceId: "33333333-3333-4333-8333-333333333333",
            sqmId: "{33333333-3333-4333-8333-333333333333}",
            serviceMachineId: "33333333-3333-4333-8333-333333333333"
        )

        let aliceJWT = try makeSignedTestJWT(email: "alice@example.test", sub: "sub-alice")
        let bobJWT = try makeSignedTestJWT(email: "bob@example.test", sub: "sub-bob")
        let aliceInitialExpiry = now.addingTimeInterval(1_800)
        let aliceInitialExpiryISO = aliceInitialExpiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

        // Seed Alice on disk before switching to Bob so backup requires zero find-generic-password calls.
        try fileStore.writeData(try jsonData(["active": "alice@example.test", "old": []]), to: env.googleAccountsURL)
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_ACCESS",
                    "refresh_token": "SYNTHETIC_ALICE_R",
                    "token_type": "Bearer",
                    "expiry": aliceInitialExpiryISO,
                    "expires_in": 1800,
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
                "id_token": aliceJWT,
            ]),
            to: env.agyOAuthTokenURL
        )
        try fileStore.writeData(
            try jsonData([
                "telemetry.machineId": aliceDevice.machineId,
                "telemetry.macMachineId": aliceDevice.macMachineId,
                "telemetry.devDeviceId": aliceDevice.devDeviceId,
                "telemetry.sqmId": aliceDevice.sqmId,
                "storage.serviceMachineId": aliceDevice.serviceMachineId,
            ]),
            to: env.storageJSONURL
        )

        let alice = AccountProfile(
            id: AccountID("agy-heal-alice"),
            provider: .antigravity,
            label: "Alice",
            email: "alice@example.test",
            providerAccountID: "sub-alice",
            oauthClientKey: .gcp,
            health: .active,
            tokenExpiresAt: aliceInitialExpiry,
            deviceProfile: aliceDevice
        )
        let bob = AccountProfile(
            id: AccountID("agy-heal-bob"),
            provider: .antigravity,
            label: "Bob",
            email: "bob@example.test",
            providerAccountID: "sub-bob",
            oauthClientKey: .enterprise,
            health: .ready,
            tokenExpiresAt: now.addingTimeInterval(3_600),
            deviceProfile: bobDevice
        )

        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_ALICE_ACCESS",
                    refreshToken: "SYNTHETIC_ALICE_R",
                    idToken: aliceJWT,
                    expiresAt: aliceInitialExpiry,
                    oauthClientKey: AntigravityOAuthClientKey.gcp.rawValue
                )
            ),
            slotID: alice.credentialSlotID
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_BOB_ACCESS",
                    refreshToken: "SYNTHETIC_BOB_R",
                    idToken: bobJWT,
                    expiresAt: now.addingTimeInterval(3_600),
                    oauthClientKey: AntigravityOAuthClientKey.enterprise.rawValue
                )
            ),
            slotID: bob.credentialSlotID
        )

        let refreshTransport = MockHTTPTransport { _, _ in
            HTTPResponse(
                statusCode: 200,
                body: Data(
                    #"{"access_token":"SYNTHETIC_BOB_REFRESHED","id_token":"\#(bobJWT)","expires_in":3600,"token_type":"Bearer"}"#.utf8
                )
            )
        }
        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            httpTransport: refreshTransport,
            oauthClientProvider: makeSyntheticClientProvider(),
            fileStore: fileStore,
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { clock.now() }
        )

        // Switch Alice -> Bob so all 5 disk targets + Keychain belong to Bob.
        let bobSwitch = try await adapter.performAtomicSwitch(to: bob, knownAccounts: [alice, bob], now: clock.now())
        let standbyAlice = bobSwitch.updatedAccounts.first(where: { $0.id == alice.id }) ?? alice
        let activeBob = bobSwitch.updatedAccounts.first(where: { $0.id == bob.id }) ?? bob

        // Perform an active pre-refresh on Bob while keeping bobSwitch.liveFileFingerprints as recordedFingerprints.
        clock.advance(by: 60)
        let refreshedBob = try await adapter.refreshCredentialsIfNeeded(
            for: activeBob,
            isActive: true,
            force: true,
            now: clock.now()
        )

        // Simulate a stale resident agy acp session holding Alice's original refresh_token (SYNTHETIC_ALICE_R)
        // refreshing in the background and overwriting Keychain + agyOAuthTokenURL (other files stay Bob).
        clock.advance(by: 60)
        let aliceNewExpiry = clock.now().addingTimeInterval(7_200)
        let aliceNewExpiryISO = aliceNewExpiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let staleAlicePayload: [String: Any] = [
            "token": [
                "access_token": "SYNTHETIC_ALICE_BG_REFRESHED",
                "refresh_token": "SYNTHETIC_ALICE_R",
                "token_type": "Bearer",
                "expiry": aliceNewExpiryISO,
                "expires_in": 7200,
            ],
            "auth_method": "consumer",
            "id_token_email": "alice@example.test",
            "id_token": aliceJWT,
        ]
        try fileStore.writeData(try jsonData(staleAlicePayload), to: env.agyOAuthTokenURL)
        await subprocessMock.setKeychainValue(
            try encodeGoKeyringBase64JSON(staleAlicePayload),
            service: "gemini",
            account: "antigravity"
        )

        let obs = try await adapter.observeExternalLiveState(
            expectedActive: refreshedBob,
            knownAccounts: [standbyAlice, refreshedBob],
            recordedFingerprints: bobSwitch.liveFileFingerprints,
            now: clock.now()
        )
        guard case let .healedStaleSessionWriteback(harvestedAlice, harvestedActive, healedFingerprints) = obs else {
            Issue.record("Expected .healedStaleSessionWriteback, got \(obs)")
            return
        }
        #expect(harvestedActive == nil)

        // Alice's refreshed token is harvested into Turna vault while preserving her original oauthClientKey (.gcp).
        #expect(harvestedAlice.id == alice.id)
        #expect(harvestedAlice.tokenExpiresAt == aliceNewExpiry)
        #expect(harvestedAlice.oauthClientKey == .gcp)
        let aliceStored = try #require(try await keychain.readCredentials(slotID: alice.credentialSlotID))
        if case let .antigravity(aliceCreds) = aliceStored {
            #expect(aliceCreds.accessToken == "SYNTHETIC_ALICE_BG_REFRESHED")
            #expect(aliceCreds.refreshToken == "SYNTHETIC_ALICE_R")
            #expect(aliceCreds.oauthClientKey == AntigravityOAuthClientKey.gcp.rawValue)
            #expect(aliceCreds.expiresAt == aliceNewExpiry)
        } else {
            Issue.record("Expected harvested Antigravity credentials in Alice's vault slot")
        }

        // Disk agyOAuthTokenURL and MockAgySubprocessRunner Keychain are both restored to Bob's latest credentials.
        let healedDiskObj = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: env.agyOAuthTokenURL)) as? [String: Any]
        )
        let healedDiskToken = try #require(healedDiskObj["token"] as? [String: Any])
        #expect(healedDiskToken["access_token"] as? String == "SYNTHETIC_BOB_REFRESHED")
        #expect(healedDiskToken["refresh_token"] as? String == "SYNTHETIC_BOB_R")
        #expect(healedDiskObj["id_token_email"] as? String == "bob@example.test")

        let healedKeychainRaw = try #require(await subprocessMock.keychainValue(service: "gemini", account: "antigravity"))
        let healedKeychainObj = try decodeGoKeyringBase64JSON(healedKeychainRaw)
        let healedKeychainToken = try #require(healedKeychainObj["token"] as? [String: Any])
        #expect(healedKeychainToken["access_token"] as? String == "SYNTHETIC_BOB_REFRESHED")
        #expect(healedKeychainToken["refresh_token"] as? String == "SYNTHETIC_BOB_R")
        #expect(healedKeychainObj["id_token_email"] as? String == "bob@example.test")

        // Immediate follow-up observation with healedFingerprints reports .unchanged.
        let followUp = try await adapter.observeExternalLiveState(
            expectedActive: refreshedBob,
            knownAccounts: [harvestedAlice, refreshedBob],
            recordedFingerprints: healedFingerprints,
            now: clock.now().addingTimeInterval(10)
        )
        #expect(followUp == .unchanged)

        // Zero /usr/bin/security find-generic-password decrypt reads across the entire flow.
        let securityRequests = (await subprocessMock.requests()).filter { $0.executablePath == "/usr/bin/security" }
        #expect(!securityRequests.isEmpty)
        for req in securityRequests {
            let cmd = String(decoding: req.stdinData ?? Data(), as: UTF8.self)
            #expect(!cmd.contains("find-generic-password"))
        }
    }

    @Test("Explicit terminal login writing a new refresh_token is treated as external switch and never overwritten")
    func explicitTerminalLoginWithNewRefreshTokenIsNotOverwrittenAsStaleWriteback() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let fileStore = AtomicFileStore()
        let subprocessMock = MockAgySubprocessRunner()

        let aliceDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "a", count: 64),
            macMachineId: String(repeating: "b", count: 64),
            devDeviceId: "11111111-1111-4111-8111-111111111111",
            sqmId: "{11111111-1111-4111-8111-111111111111}",
            serviceMachineId: "11111111-1111-4111-8111-111111111111"
        )
        let bobDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "c", count: 64),
            macMachineId: String(repeating: "d", count: 64),
            devDeviceId: "33333333-3333-4333-8333-333333333333",
            sqmId: "{33333333-3333-4333-8333-333333333333}",
            serviceMachineId: "33333333-3333-4333-8333-333333333333"
        )
        let aliceJWT = try makeSignedTestJWT(email: "alice@example.test", sub: "sub-alice")
        let bobJWT = try makeSignedTestJWT(email: "bob@example.test", sub: "sub-bob")
        let aliceInitialExpiry = now.addingTimeInterval(1_800)
        let aliceInitialISO = aliceInitialExpiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

        try fileStore.writeData(try jsonData(["active": "alice@example.test", "old": []]), to: env.googleAccountsURL)
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_ACCESS",
                    "refresh_token": "SYNTHETIC_ALICE_R",
                    "token_type": "Bearer",
                    "expiry": aliceInitialISO,
                    "expires_in": 1800,
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
                "id_token": aliceJWT,
            ]),
            to: env.agyOAuthTokenURL
        )
        try fileStore.writeData(
            try jsonData([
                "telemetry.machineId": aliceDevice.machineId,
                "telemetry.macMachineId": aliceDevice.macMachineId,
                "telemetry.devDeviceId": aliceDevice.devDeviceId,
                "telemetry.sqmId": aliceDevice.sqmId,
                "storage.serviceMachineId": aliceDevice.serviceMachineId,
            ]),
            to: env.storageJSONURL
        )

        let alice = AccountProfile(
            id: AccountID("agy-login-alice"),
            provider: .antigravity,
            label: "Alice",
            email: "alice@example.test",
            providerAccountID: "sub-alice",
            oauthClientKey: .gcp,
            health: .active,
            tokenExpiresAt: aliceInitialExpiry,
            deviceProfile: aliceDevice
        )
        let bob = AccountProfile(
            id: AccountID("agy-login-bob"),
            provider: .antigravity,
            label: "Bob",
            email: "bob@example.test",
            providerAccountID: "sub-bob",
            oauthClientKey: .enterprise,
            health: .ready,
            tokenExpiresAt: now.addingTimeInterval(3_600),
            deviceProfile: bobDevice
        )

        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_ALICE_ACCESS",
                    refreshToken: "SYNTHETIC_ALICE_R",
                    idToken: aliceJWT,
                    expiresAt: aliceInitialExpiry,
                    oauthClientKey: AntigravityOAuthClientKey.gcp.rawValue
                )
            ),
            slotID: alice.credentialSlotID
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_BOB_ACCESS",
                    refreshToken: "SYNTHETIC_BOB_R",
                    idToken: bobJWT,
                    expiresAt: now.addingTimeInterval(3_600),
                    oauthClientKey: AntigravityOAuthClientKey.enterprise.rawValue
                )
            ),
            slotID: bob.credentialSlotID
        )

        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            fileStore: fileStore,
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        let bobSwitch = try await adapter.performAtomicSwitch(to: bob, knownAccounts: [alice, bob], now: now)
        let standbyAlice = bobSwitch.updatedAccounts.first(where: { $0.id == alice.id }) ?? alice
        let activeBob = bobSwitch.updatedAccounts.first(where: { $0.id == bob.id }) ?? bob

        // Simulate explicit `agy acp --login` as Alice issuing a brand-new refresh_token (!= SYNTHETIC_ALICE_R).
        let freshLoginExpiryISO = now.addingTimeInterval(7_200).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let freshLoginPayload: [String: Any] = [
            "token": [
                "access_token": "SYNTHETIC_ALICE_NEW_LOGIN_ACCESS",
                "refresh_token": "SYNTHETIC_ALICE_NEW_LOGIN_R",
                "token_type": "Bearer",
                "expiry": freshLoginExpiryISO,
                "expires_in": 7200,
            ],
            "auth_method": "consumer",
            "id_token_email": "alice@example.test",
            "id_token": aliceJWT,
        ]
        try fileStore.writeData(try jsonData(freshLoginPayload), to: env.agyOAuthTokenURL)
        await subprocessMock.setKeychainValue(
            try encodeGoKeyringBase64JSON(freshLoginPayload),
            service: "gemini",
            account: "antigravity"
        )

        let obs = try await adapter.observeExternalLiveState(
            expectedActive: activeBob,
            knownAccounts: [standbyAlice, activeBob],
            recordedFingerprints: bobSwitch.liveFileFingerprints,
            now: now.addingTimeInterval(120)
        )
        guard case let .switchedExternally(matchingAccountID, externalLabel, _) = obs else {
            Issue.record("Expected .switchedExternally for explicit terminal login with new refresh_token, got \(obs)")
            return
        }
        #expect(matchingAccountID == alice.id)
        #expect(externalLabel == "alice@example.test")

        // New login credentials on disk and in Keychain MUST NOT be overwritten back to Bob.
        let diskObj = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: env.agyOAuthTokenURL)) as? [String: Any]
        )
        let diskToken = try #require(diskObj["token"] as? [String: Any])
        #expect(diskToken["access_token"] as? String == "SYNTHETIC_ALICE_NEW_LOGIN_ACCESS")
        #expect(diskToken["refresh_token"] as? String == "SYNTHETIC_ALICE_NEW_LOGIN_R")

        let kcRaw = try #require(await subprocessMock.keychainValue(service: "gemini", account: "antigravity"))
        let kcObj = try decodeGoKeyringBase64JSON(kcRaw)
        let kcToken = try #require(kcObj["token"] as? [String: Any])
        #expect(kcToken["access_token"] as? String == "SYNTHETIC_ALICE_NEW_LOGIN_ACCESS")
        #expect(kcToken["refresh_token"] as? String == "SYNTHETIC_ALICE_NEW_LOGIN_R")
    }

    @Test("External multi-file switcher changing google_accounts.json or storage.json alongside same refresh_token is treated as external switch")
    func externalMultiFileSwitchWithSameRefreshTokenIsNotMisclassifiedAsStaleWriteback() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let aliceDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "a", count: 64),
            macMachineId: String(repeating: "b", count: 64),
            devDeviceId: "11111111-1111-4111-8111-111111111111",
            sqmId: "{11111111-1111-4111-8111-111111111111}",
            serviceMachineId: "11111111-1111-4111-8111-111111111111"
        )
        let bobDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "c", count: 64),
            macMachineId: String(repeating: "d", count: 64),
            devDeviceId: "33333333-3333-4333-8333-333333333333",
            sqmId: "{33333333-3333-4333-8333-333333333333}",
            serviceMachineId: "33333333-3333-4333-8333-333333333333"
        )
        let aliceJWT = try makeSignedTestJWT(email: "alice@example.test", sub: "sub-alice")
        let bobJWT = try makeSignedTestJWT(email: "bob@example.test", sub: "sub-bob")
        let aliceInitialExpiry = now.addingTimeInterval(1_800)
        let aliceInitialISO = aliceInitialExpiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let fresherISO = now.addingTimeInterval(7_200).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

        let alice = AccountProfile(
            id: AccountID("agy-ext-alice"),
            provider: .antigravity,
            label: "Alice",
            email: "alice@example.test",
            providerAccountID: "sub-alice",
            oauthClientKey: .gcp,
            health: .active,
            tokenExpiresAt: aliceInitialExpiry,
            deviceProfile: aliceDevice
        )
        let bob = AccountProfile(
            id: AccountID("agy-ext-bob"),
            provider: .antigravity,
            label: "Bob",
            email: "bob@example.test",
            providerAccountID: "sub-bob",
            oauthClientKey: .enterprise,
            health: .ready,
            tokenExpiresAt: now.addingTimeInterval(3_600),
            deviceProfile: bobDevice
        )

        func makeSwitchedBobSandbox(name: String) async throws -> (
            env: AntigravityEnvironment,
            fileStore: AtomicFileStore,
            subprocessMock: MockAgySubprocessRunner,
            adapter: AntigravityAdapter,
            standbyAlice: AccountProfile,
            activeBob: AccountProfile,
            fingerprints: [String: FileFingerprint]
        ) {
            let env = AntigravityEnvironment.sandbox(rootDirectory: root.appendingPathComponent(name, isDirectory: true))
            let fileStore = AtomicFileStore()
            let keychain = InMemoryKeychainStore()
            let subprocessMock = MockAgySubprocessRunner()

            try fileStore.writeData(try jsonData(["active": "alice@example.test", "old": []]), to: env.googleAccountsURL)
            try fileStore.writeData(
                try jsonData([
                    "token": [
                        "access_token": "SYNTHETIC_ALICE_ACCESS",
                        "refresh_token": "SYNTHETIC_ALICE_R",
                        "token_type": "Bearer",
                        "expiry": aliceInitialISO,
                        "expires_in": 1800,
                    ],
                    "auth_method": "consumer",
                    "id_token_email": "alice@example.test",
                    "id_token": aliceJWT,
                ]),
                to: env.agyOAuthTokenURL
            )
            try fileStore.writeData(
                try jsonData([
                    "telemetry.machineId": aliceDevice.machineId,
                    "telemetry.macMachineId": aliceDevice.macMachineId,
                    "telemetry.devDeviceId": aliceDevice.devDeviceId,
                    "telemetry.sqmId": aliceDevice.sqmId,
                    "storage.serviceMachineId": aliceDevice.serviceMachineId,
                ]),
                to: env.storageJSONURL
            )

            try await keychain.writeCredentials(
                .antigravity(
                    AntigravityOAuthCredentials(
                        accessToken: "SYNTHETIC_ALICE_ACCESS",
                        refreshToken: "SYNTHETIC_ALICE_R",
                        idToken: aliceJWT,
                        expiresAt: aliceInitialExpiry,
                        oauthClientKey: AntigravityOAuthClientKey.gcp.rawValue
                    )
                ),
                slotID: alice.credentialSlotID
            )
            try await keychain.writeCredentials(
                .antigravity(
                    AntigravityOAuthCredentials(
                        accessToken: "SYNTHETIC_BOB_ACCESS",
                        refreshToken: "SYNTHETIC_BOB_R",
                        idToken: bobJWT,
                        expiresAt: now.addingTimeInterval(3_600),
                        oauthClientKey: AntigravityOAuthClientKey.enterprise.rawValue
                    )
                ),
                slotID: bob.credentialSlotID
            )

            let adapter = AntigravityAdapter(
                environment: env,
                keychainStore: keychain,
                fileStore: fileStore,
                subprocessRunner: subprocessMock,
                logger: TurnaLogger(logFileURL: nil),
                clock: { now }
            )
            let bobSwitch = try await adapter.performAtomicSwitch(to: bob, knownAccounts: [alice, bob], now: now)
            let standbyAlice = bobSwitch.updatedAccounts.first(where: { $0.id == alice.id }) ?? alice
            let activeBob = bobSwitch.updatedAccounts.first(where: { $0.id == bob.id }) ?? bob
            return (env, fileStore, subprocessMock, adapter, standbyAlice, activeBob, bobSwitch.liveFileFingerprints)
        }

        let aliceSameRefreshPayload: [String: Any] = [
            "token": [
                "access_token": "SYNTHETIC_ALICE_EXT_SWITCH_ACCESS",
                "refresh_token": "SYNTHETIC_ALICE_R",
                "token_type": "Bearer",
                "expiry": fresherISO,
                "expires_in": 7200,
            ],
            "auth_method": "consumer",
            "id_token_email": "alice@example.test",
            "id_token": aliceJWT,
        ]

        // Case 3a: External switcher writes Alice (same SYNTHETIC_ALICE_R) AND updates google_accounts.json["active"] to Alice.
        let caseA = try await makeSwitchedBobSandbox(name: "ext-google-accounts")
        try caseA.fileStore.writeData(try jsonData(aliceSameRefreshPayload), to: caseA.env.agyOAuthTokenURL)
        await caseA.subprocessMock.setKeychainValue(
            try encodeGoKeyringBase64JSON(aliceSameRefreshPayload),
            service: "gemini",
            account: "antigravity"
        )
        try caseA.fileStore.writeData(
            try jsonData(["active": "alice@example.test", "old": ["bob@example.test"]]),
            to: caseA.env.googleAccountsURL
        )

        let obsA = try await caseA.adapter.observeExternalLiveState(
            expectedActive: caseA.activeBob,
            knownAccounts: [caseA.standbyAlice, caseA.activeBob],
            recordedFingerprints: caseA.fingerprints,
            now: now.addingTimeInterval(120)
        )
        guard case let .switchedExternally(matchedA, labelA, _) = obsA else {
            Issue.record("Expected .switchedExternally when google_accounts.json also changed to Alice, got \(obsA)")
            return
        }
        #expect(matchedA == alice.id)
        #expect(labelA == "alice@example.test")
        #expect(try String(contentsOf: caseA.env.agyOAuthTokenURL, encoding: .utf8).contains("SYNTHETIC_ALICE_EXT_SWITCH_ACCESS"))

        // Case 3b: External switcher writes Alice (same SYNTHETIC_ALICE_R) AND switches storage.json deviceProfile to Alice.
        let caseB = try await makeSwitchedBobSandbox(name: "ext-storage-device")
        try caseB.fileStore.writeData(try jsonData(aliceSameRefreshPayload), to: caseB.env.agyOAuthTokenURL)
        await caseB.subprocessMock.setKeychainValue(
            try encodeGoKeyringBase64JSON(aliceSameRefreshPayload),
            service: "gemini",
            account: "antigravity"
        )
        try caseB.fileStore.writeData(
            try jsonData([
                "telemetry.machineId": aliceDevice.machineId,
                "telemetry.macMachineId": aliceDevice.macMachineId,
                "telemetry.devDeviceId": aliceDevice.devDeviceId,
                "telemetry.sqmId": aliceDevice.sqmId,
                "storage.serviceMachineId": aliceDevice.devDeviceId,
                "telemetry": [
                    "machineId": aliceDevice.machineId,
                    "macMachineId": aliceDevice.macMachineId,
                    "devDeviceId": aliceDevice.devDeviceId,
                    "sqmId": aliceDevice.sqmId,
                ],
            ]),
            to: caseB.env.storageJSONURL
        )

        let obsB = try await caseB.adapter.observeExternalLiveState(
            expectedActive: caseB.activeBob,
            knownAccounts: [caseB.standbyAlice, caseB.activeBob],
            recordedFingerprints: caseB.fingerprints,
            now: now.addingTimeInterval(120)
        )
        guard case let .switchedExternally(matchedB, labelB, _) = obsB else {
            Issue.record("Expected .switchedExternally when storage.json deviceProfile also changed to Alice, got \(obsB)")
            return
        }
        #expect(matchedB == alice.id)
        #expect(labelB == "alice@example.test")
        #expect(try String(contentsOf: caseB.env.agyOAuthTokenURL, encoding: .utf8).contains("SYNTHETIC_ALICE_EXT_SWITCH_ACCESS"))
    }

    @Test("Stale agy writeback heal disk write failure rolls back Keychain atomically with zero find-generic-password calls")
    func staleAgyWritebackHealDiskFailureRollsBackKeychainWithoutKeychainReads() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let setupStore = AtomicFileStore()
        let subprocessMock = MockAgySubprocessRunner(psOutput: "64856 /usr/local/bin/agy acp\n")

        let aliceDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "a", count: 64),
            macMachineId: String(repeating: "b", count: 64),
            devDeviceId: "11111111-1111-4111-8111-111111111111",
            sqmId: "{11111111-1111-4111-8111-111111111111}",
            serviceMachineId: "11111111-1111-4111-8111-111111111111"
        )
        let bobDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "c", count: 64),
            macMachineId: String(repeating: "d", count: 64),
            devDeviceId: "33333333-3333-4333-8333-333333333333",
            sqmId: "{33333333-3333-4333-8333-333333333333}",
            serviceMachineId: "33333333-3333-4333-8333-333333333333"
        )
        let aliceJWT = try makeSignedTestJWT(email: "alice@example.test", sub: "sub-alice")
        let bobJWT = try makeSignedTestJWT(email: "bob@example.test", sub: "sub-bob")
        let aliceInitialExpiry = now.addingTimeInterval(1_800)
        let aliceInitialISO = aliceInitialExpiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

        try setupStore.writeData(try jsonData(["active": "alice@example.test", "old": []]), to: env.googleAccountsURL)
        try setupStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_ACCESS",
                    "refresh_token": "SYNTHETIC_ALICE_R",
                    "token_type": "Bearer",
                    "expiry": aliceInitialISO,
                    "expires_in": 1800,
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
                "id_token": aliceJWT,
            ]),
            to: env.agyOAuthTokenURL
        )
        try setupStore.writeData(
            try jsonData([
                "telemetry.machineId": aliceDevice.machineId,
                "telemetry.macMachineId": aliceDevice.macMachineId,
                "telemetry.devDeviceId": aliceDevice.devDeviceId,
                "telemetry.sqmId": aliceDevice.sqmId,
                "storage.serviceMachineId": aliceDevice.serviceMachineId,
            ]),
            to: env.storageJSONURL
        )

        let alice = AccountProfile(
            id: AccountID("agy-rollback-alice"),
            provider: .antigravity,
            label: "Alice",
            email: "alice@example.test",
            providerAccountID: "sub-alice",
            oauthClientKey: .gcp,
            health: .active,
            tokenExpiresAt: aliceInitialExpiry,
            deviceProfile: aliceDevice
        )
        let bob = AccountProfile(
            id: AccountID("agy-rollback-bob"),
            provider: .antigravity,
            label: "Bob",
            email: "bob@example.test",
            providerAccountID: "sub-bob",
            oauthClientKey: .enterprise,
            health: .ready,
            tokenExpiresAt: now.addingTimeInterval(3_600),
            deviceProfile: bobDevice
        )

        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_ALICE_ACCESS",
                    refreshToken: "SYNTHETIC_ALICE_R",
                    idToken: aliceJWT,
                    expiresAt: aliceInitialExpiry,
                    oauthClientKey: AntigravityOAuthClientKey.gcp.rawValue
                )
            ),
            slotID: alice.credentialSlotID
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_BOB_ACCESS",
                    refreshToken: "SYNTHETIC_BOB_R",
                    idToken: bobJWT,
                    expiresAt: now.addingTimeInterval(3_600),
                    oauthClientKey: AntigravityOAuthClientKey.enterprise.rawValue
                )
            ),
            slotID: bob.credentialSlotID
        )

        let setupAdapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            fileStore: setupStore,
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        let bobSwitch = try await setupAdapter.performAtomicSwitch(to: bob, knownAccounts: [alice, bob], now: now)
        let standbyAlice = bobSwitch.updatedAccounts.first(where: { $0.id == alice.id }) ?? alice
        let activeBob = bobSwitch.updatedAccounts.first(where: { $0.id == bob.id }) ?? bob

        // Simulate stale agy acp writeback for Alice to Keychain + agyOAuthTokenURL.
        let aliceNewExpiryISO = now.addingTimeInterval(7_200).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let staleAlicePayload: [String: Any] = [
            "token": [
                "access_token": "SYNTHETIC_ALICE_BG_REFRESHED",
                "refresh_token": "SYNTHETIC_ALICE_R",
                "token_type": "Bearer",
                "expiry": aliceNewExpiryISO,
                "expires_in": 7200,
            ],
            "auth_method": "consumer",
            "id_token_email": "alice@example.test",
            "id_token": aliceJWT,
        ]
        try setupStore.writeData(try jsonData(staleAlicePayload), to: env.agyOAuthTokenURL)
        await subprocessMock.setKeychainValue(
            try encodeGoKeyringBase64JSON(staleAlicePayload),
            service: "gemini",
            account: "antigravity"
        )

        let failingStore = AtomicFileStore(beforeRenameHook: { tempURL in
            if tempURL.lastPathComponent.contains("antigravity-oauth-token") {
                throw SyntheticSwitchError.injectedMidStepFailure
            }
        })
        let failingAdapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            fileStore: failingStore,
            rollbackFileStore: AtomicFileStore(),
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now.addingTimeInterval(120) }
        )

        do {
            _ = try await failingAdapter.observeExternalLiveState(
                expectedActive: activeBob,
                knownAccounts: [standbyAlice, activeBob],
                recordedFingerprints: bobSwitch.liveFileFingerprints,
                now: now.addingTimeInterval(120)
            )
            Issue.record("Expected heal-stale-agy-writeback failure on injected agyOAuthTokenURL write error")
        } catch let error as ProviderAdapterError {
            guard case let .switchTransactionFailed(step, rolledBack, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(step == "heal-stale-agy-writeback" && rolledBack)
        }

        // MockAgySubprocessRunner Keychain is rolled back to Alice's pre-heal writeback (not left at Bob).
        let rolledBackRaw = try #require(await subprocessMock.keychainValue(service: "gemini", account: "antigravity"))
        let rolledBackObj = try decodeGoKeyringBase64JSON(rolledBackRaw)
        let rolledBackToken = try #require(rolledBackObj["token"] as? [String: Any])
        #expect(rolledBackToken["access_token"] as? String == "SYNTHETIC_ALICE_BG_REFRESHED")
        #expect(rolledBackToken["refresh_token"] as? String == "SYNTHETIC_ALICE_R")
        #expect(rolledBackObj["id_token_email"] as? String == "alice@example.test")

        // Disk agyOAuthTokenURL remains intact with Alice's pre-heal payload, and Alice's vault slot was NOT prematurely mutated before live commit.
        let diskAfterFail = try String(contentsOf: env.agyOAuthTokenURL, encoding: .utf8)
        #expect(diskAfterFail.contains("SYNTHETIC_ALICE_BG_REFRESHED"))
        #expect(!diskAfterFail.contains("SYNTHETIC_BOB_ACCESS"))
        if case let .antigravity(aliceCredsAfterFail)? = try await keychain.readCredentials(slotID: alice.credentialSlotID) {
            #expect(aliceCredsAfterFail.accessToken == "SYNTHETIC_ALICE_ACCESS")
            #expect(aliceCredsAfterFail.expiresAt == aliceInitialExpiry)
        } else {
            Issue.record("Expected un-mutated Alice vault credentials after failed live heal")
        }

        // Retry with working fileStore succeeds AND updates harvestedAlice.tokenExpiresAt cleanly (Finding 5).
        let retryObs = try await setupAdapter.observeExternalLiveState(
            expectedActive: activeBob,
            knownAccounts: [standbyAlice, activeBob],
            recordedFingerprints: bobSwitch.liveFileFingerprints,
            now: now.addingTimeInterval(180)
        )
        guard case let .healedStaleSessionWriteback(retriedAlice, _, _) = retryObs else {
            Issue.record("Expected retry after failed heal to succeed with .healedStaleSessionWriteback, got \(retryObs)")
            return
        }
        #expect(retriedAlice.tokenExpiresAt == now.addingTimeInterval(7_200))

        // If Keychain rollback itself also fails after disk failure, rolledBack is accurately reported as false (Finding 4).
        try setupStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_BG_REFRESHED_2",
                    "refresh_token": "SYNTHETIC_ALICE_R",
                    "token_type": "Bearer",
                    "expiry": now.addingTimeInterval(9_000).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                    "expires_in": 9000,
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
                "id_token": aliceJWT,
            ]),
            to: env.agyOAuthTokenURL
        )
        let currentAdds = await subprocessMock.currentAddPasswordCallCount()
        // Call `currentAdds + 1` is the primary Bob Keychain write; `currentAdds + 2` is the Keychain rollback write.
        await subprocessMock.setFailAddPasswordOnCallNumbers([currentAdds + 2])
        do {
            _ = try await failingAdapter.observeExternalLiveState(
                expectedActive: activeBob,
                knownAccounts: [retriedAlice, activeBob],
                recordedFingerprints: bobSwitch.liveFileFingerprints,
                now: now.addingTimeInterval(240)
            )
            Issue.record("Expected heal failure with rolledBack == false")
        } catch let error as ProviderAdapterError {
            guard case let .switchTransactionFailed(step, rolledBack, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(step == "heal-stale-agy-writeback" && !rolledBack)
        }
        await subprocessMock.setFailAddPasswordOnCallNumbers([])

        // Zero find-generic-password decrypt reads across the entire flow.
        let securityRequests = (await subprocessMock.requests()).filter { $0.executablePath == "/usr/bin/security" }
        #expect(!securityRequests.isEmpty)
        for req in securityRequests {
            let cmd = String(decoding: req.stdinData ?? Data(), as: UTF8.self)
            #expect(!cmd.contains("find-generic-password"))
        }
    }

    @Test("Saved standby credential replay or absence of running agy session stays external switch, while fresher sibling active token is harvested before heal")
    func savedCredentialReplayOrNoRunningAgyStaysExternalAndFresherActiveSiblingIsHarvested() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let fileStore = AtomicFileStore()
        let subprocessMock = MockAgySubprocessRunner(psOutput: "64856 /Applications/Tivano Dev.app/Contents/Resources/agy acp\n")

        let aliceDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "a", count: 64),
            macMachineId: String(repeating: "b", count: 64),
            devDeviceId: "11111111-1111-4111-8111-111111111111",
            sqmId: "{11111111-1111-4111-8111-111111111111}",
            serviceMachineId: "11111111-1111-4111-8111-111111111111"
        )
        let bobDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "c", count: 64),
            macMachineId: String(repeating: "d", count: 64),
            devDeviceId: "33333333-3333-4333-8333-333333333333",
            sqmId: "{33333333-3333-4333-8333-333333333333}",
            serviceMachineId: "33333333-3333-4333-8333-333333333333"
        )
        let aliceJWT = try makeSignedTestJWT(email: "alice@example.test", sub: "sub-alice")
        let bobJWT = try makeSignedTestJWT(email: "bob@example.test", sub: "sub-bob")
        let aliceInitialExpiry = now.addingTimeInterval(1_800)
        let bobInitialExpiry = now.addingTimeInterval(3_600)

        try fileStore.writeData(try jsonData(["active": "alice@example.test", "old": []]), to: env.googleAccountsURL)
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_SAVED_ACCESS",
                    "refresh_token": "SYNTHETIC_ALICE_R",
                    "token_type": "Bearer",
                    "expiry": aliceInitialExpiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
                "id_token": aliceJWT,
            ]),
            to: env.agyOAuthTokenURL
        )
        try fileStore.writeData(
            try jsonData([
                "telemetry.machineId": aliceDevice.machineId,
                "telemetry.macMachineId": aliceDevice.macMachineId,
                "telemetry.devDeviceId": aliceDevice.devDeviceId,
                "telemetry.sqmId": aliceDevice.sqmId,
                "storage.serviceMachineId": aliceDevice.serviceMachineId,
            ]),
            to: env.storageJSONURL
        )

        let alice = AccountProfile(
            id: AccountID("agy-f13-alice"),
            provider: .antigravity,
            label: "Alice",
            email: "alice@example.test",
            providerAccountID: "sub-alice",
            oauthClientKey: .gcp,
            health: .active,
            tokenExpiresAt: aliceInitialExpiry,
            deviceProfile: aliceDevice
        )
        let bob = AccountProfile(
            id: AccountID("agy-f13-bob"),
            provider: .antigravity,
            label: "Bob",
            email: "bob@example.test",
            providerAccountID: "sub-bob",
            oauthClientKey: .enterprise,
            health: .ready,
            tokenExpiresAt: bobInitialExpiry,
            deviceProfile: bobDevice
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_ALICE_SAVED_ACCESS",
                    refreshToken: "SYNTHETIC_ALICE_R",
                    idToken: aliceJWT,
                    expiresAt: aliceInitialExpiry,
                    oauthClientKey: AntigravityOAuthClientKey.gcp.rawValue
                )
            ),
            slotID: alice.credentialSlotID
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_BOB_OLD_VAULT_ACCESS",
                    refreshToken: "SYNTHETIC_BOB_R",
                    idToken: bobJWT,
                    expiresAt: bobInitialExpiry,
                    oauthClientKey: AntigravityOAuthClientKey.enterprise.rawValue
                )
            ),
            slotID: bob.credentialSlotID
        )

        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            fileStore: fileStore,
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        let bobSwitch = try await adapter.performAtomicSwitch(to: bob, knownAccounts: [alice, bob], now: now)
        let standbyAlice = bobSwitch.updatedAccounts.first(where: { $0.id == alice.id }) ?? alice
        let activeBob = bobSwitch.updatedAccounts.first(where: { $0.id == bob.id }) ?? bob

        // 1a (Finding 1): External tool replays Alice's saved credentials (same access_token & expiry) -> .switchedExternally.
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_SAVED_ACCESS",
                    "refresh_token": "SYNTHETIC_ALICE_R",
                    "token_type": "Bearer",
                    "expiry": aliceInitialExpiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
                "id_token": aliceJWT,
            ]),
            to: env.agyOAuthTokenURL
        )
        let replayObs = try await adapter.observeExternalLiveState(
            expectedActive: activeBob,
            knownAccounts: [standbyAlice, activeBob],
            recordedFingerprints: bobSwitch.liveFileFingerprints,
            now: now.addingTimeInterval(30)
        )
        guard case .switchedExternally = replayObs else {
            Issue.record("Expected .switchedExternally on saved credential replay, got \(replayObs)")
            return
        }

        // 1b (Finding 1): Fresher Alice token when NO agy process is running -> .switchedExternally (not overwritten).
        await subprocessMock.setPSOutput("")
        let aliceRefreshedExpiry = now.addingTimeInterval(7_200)
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_FRESH_NO_PS",
                    "refresh_token": "SYNTHETIC_ALICE_R",
                    "token_type": "Bearer",
                    "expiry": aliceRefreshedExpiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
                "id_token": aliceJWT,
            ]),
            to: env.agyOAuthTokenURL
        )
        let noPSObs = try await adapter.observeExternalLiveState(
            expectedActive: activeBob,
            knownAccounts: [standbyAlice, activeBob],
            recordedFingerprints: bobSwitch.liveFileFingerprints,
            now: now.addingTimeInterval(60)
        )
        guard case .switchedExternally = noPSObs else {
            Issue.record("Expected .switchedExternally when no agy process is running, got \(noPSObs)")
            return
        }

        // 3 (Finding 3): Bob's sibling file (`oauth_creds.json`) was refreshed externally to a newer Bob token not yet in Turna's vault,
        // while a running `agy acp` process wrote back Alice's refreshed token to `agyOAuthTokenURL`.
        await subprocessMock.setPSOutput("64856 /Applications/Tivano Dev.app/Contents/Resources/agy acp\n")
        let bobFresherSiblingExpiry = Date(timeIntervalSince1970: 1_800_009_000)
        try fileStore.writeData(
            try jsonData([
                "access_token": "SYNTHETIC_BOB_FRESHER_SIBLING_ACCESS",
                "refresh_token": "SYNTHETIC_BOB_R",
                "token_type": "Bearer",
                "id_token": bobJWT,
                "expiry_date": Int64(bobFresherSiblingExpiry.timeIntervalSince1970 * 1_000),
            ]),
            to: env.oauthCredsURL
        )

        let healObs = try await adapter.observeExternalLiveState(
            expectedActive: activeBob,
            knownAccounts: [standbyAlice, activeBob],
            recordedFingerprints: bobSwitch.liveFileFingerprints,
            now: now.addingTimeInterval(90)
        )
        guard case let .healedStaleSessionWriteback(harvestedAlice, harvestedBob, _) = healObs else {
            Issue.record("Expected .healedStaleSessionWriteback, got \(healObs)")
            return
        }
        #expect(harvestedAlice.tokenExpiresAt == aliceRefreshedExpiry)
        let updatedBob = try #require(harvestedBob)
        #expect(updatedBob.id == bob.id)
        #expect(updatedBob.tokenExpiresAt == bobFresherSiblingExpiry)

        // Both Bob's vault AND restored live `agyOAuthTokenURL` + Keychain carry Bob's FRESHER sibling token (not old vault token).
        if case let .antigravity(bobVaultCreds)? = try await keychain.readCredentials(slotID: bob.credentialSlotID) {
            #expect(bobVaultCreds.accessToken == "SYNTHETIC_BOB_FRESHER_SIBLING_ACCESS")
        } else {
            Issue.record("Expected Bob's vault to be updated with fresher sibling token")
        }
        let restoredDisk = try String(contentsOf: env.agyOAuthTokenURL, encoding: .utf8)
        #expect(restoredDisk.contains("SYNTHETIC_BOB_FRESHER_SIBLING_ACCESS"))
        let restoredKC = try #require(await subprocessMock.keychainValue(service: "gemini", account: "antigravity"))
        let restoredKCObj = try decodeGoKeyringBase64JSON(restoredKC)
        #expect((restoredKCObj["token"] as? [String: Any])?["access_token"] as? String == "SYNTHETIC_BOB_FRESHER_SIBLING_ACCESS")
    }

    @Test("Sandbox HTTP 400 'location is not supported' degrades to the production cloudcode-pa endpoint, returns quota, and never re-issues loadCodeAssist")
    func sandboxLocationUnsupported400FallsBackToProdWithoutReload() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let dailyHost = "daily-cloudcode-pa.googleapis.com"
        let sandboxHost = "daily-cloudcode-pa.sandbox.googleapis.com"
        let prodHost = "cloudcode-pa.googleapis.com"
        let locationUnsupportedBody = #"{"error":{"code":400,"message":"User location is not supported for the API used.","status":"FAILED_PRECONDITION"}}"#

        let transport = MockHTTPTransport { request, _ in
            let host = request.url.host ?? ""
            if request.url.path.contains("loadCodeAssist") {
                // loadCodeAssist succeeds on daily right away, so ANY second loadCodeAssist call is a regression.
                return HTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"cloudaicompanionProject":"proj-geo-fallback","paidTier":{"id":"ultra-tier","name":"Ultra"}}"#.utf8)
                )
            }
            if request.url.path.contains("fetchAvailableModels") || request.url.path.contains("retrieveUserQuotaSummary") {
                if host == dailyHost {
                    return HTTPResponse(statusCode: 503)
                }
                if host == sandboxHost {
                    // Geo-restricted sandbox: this 400 is NOT a stale-project signal and must not be amplified.
                    return HTTPResponse(statusCode: 400, body: Data(locationUnsupportedBody.utf8))
                }
                if request.url.path.contains("fetchAvailableModels") {
                    return HTTPResponse(
                        statusCode: 200,
                        body: Data(
                            #"{"models":{"gemini-3.8-flash":{"displayName":"Gemini 3.8 Flash","quotaInfo":{"remainingFraction":0.75}},"claude-sonnet-5-5":{"displayName":"Claude Sonnet 5.5","quotaInfo":{"remainingFraction":0.40}}}}"#.utf8
                        )
                    )
                }
                // Empty summary on prod -> the fetchAvailableModels buckets are authoritative.
                return HTTPResponse(statusCode: 200, body: Data("{}".utf8))
            }
            Issue.record("Unexpected Cloud Code request: \(request.url)")
            return HTTPResponse(statusCode: 404)
        }

        let adapter = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root),
            keychainStore: keychain,
            httpTransport: transport,
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        let account = makeProfile(id: "agy-geo-400", email: "geo-400@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_GEO_400_ACCESS",
                    refreshToken: "SYNTHETIC_GEO_400_REFRESH",
                    expiresAt: now.addingTimeInterval(3600),
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: account.credentialSlotID
        )

        // Must succeed via the production endpoint instead of failing with "rejected refreshed cloudaicompanionProject".
        let snapshot = try await adapter.fetchQuota(for: account)
        #expect(snapshot.source == .cloudcodeModels)
        #expect(snapshot.tier == .ultra)
        // Top-level primaryWindow anchors on the Gemini pool first while poolQuotas preserves both pools.
        #expect(abs(snapshot.primaryWindow.remainingFraction - 0.75) < 1e-6)
        #expect(snapshot.poolQuotas.map(\.kind) == [.gemini, .thirdParty])
        #expect(abs(snapshot.poolQuotas[0].primaryWindow.remainingFraction - 0.75) < 1e-6)
        #expect(abs(snapshot.poolQuotas[1].primaryWindow.remainingFraction - 0.40) < 1e-6)
        #expect(Set(snapshot.modelBuckets.map(\.bucketID)) == ["gemini-3.8-flash", "claude-sonnet-5-5"])

        let requests = await transport.requests()
        // Exactly one loadCodeAssist: the sandbox 400 must not be mistaken for a stale project.
        #expect(requests.filter { $0.url.path.contains("loadCodeAssist") }.count == 1)
        // Each quota call walks daily -> sandbox -> prod exactly once (no retry storm, no second pass).
        let modelsHosts = requests.filter { $0.url.path.contains("fetchAvailableModels") }.compactMap(\.url.host)
        #expect(modelsHosts == [dailyHost, sandboxHost, prodHost])
        let summaryHosts = requests.filter { $0.url.path.contains("retrieveUserQuotaSummary") }.compactMap(\.url.host)
        #expect(summaryHosts.last == prodHost)
        #expect(summaryHosts.count <= 3)
        #expect(requests.filter { $0.url.host == prodHost }.allSatisfy { !$0.url.path.contains("loadCodeAssist") })
    }

    @Test("Empty paidTier/currentTier with non-default allowedTiers (standard-tier / g1-pro-tier) stays Free/unknown instead of being misread as Enterprise/Pro")
    func emptyPaidTierWithNonDefaultAllowedTiersStaysFree() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()

        let transport = MockHTTPTransport { request, _ in
            let token = request.headers["Authorization"] ?? ""
            if request.url.path.contains("loadCodeAssist") {
                if token.contains("T_ALLOWED_STD") {
                    // paidTier / currentTier are empty objects; allowedTiers[0] is a NON-default standard-tier.
                    return HTTPResponse(
                        statusCode: 200,
                        body: Data(
                            #"{"cloudaicompanionProject":"proj-allowed-std","paidTier":{},"currentTier":{},"allowedTiers":[{"id":"standard-tier","name":"Standard","isDefault":false},{"id":"g1-pro-tier","name":"Pro","isDefault":false}]}"#.utf8
                        )
                    )
                }
                if token.contains("T_ALLOWED_G1") {
                    // paidTier / currentTier absent; allowedTiers[0] is a NON-default g1-pro-tier.
                    return HTTPResponse(
                        statusCode: 200,
                        body: Data(
                            #"{"cloudaicompanionProject":"proj-allowed-g1","allowedTiers":[{"id":"g1-pro-tier","name":"Pro"},{"id":"standard-tier","name":"Standard"}]}"#.utf8
                        )
                    )
                }
                if token.contains("T_EXPLICIT_G1") {
                    // Control: an explicit currentTier keeps being classified as Pro.
                    return HTTPResponse(
                        statusCode: 200,
                        body: Data(#"{"cloudaicompanionProject":"proj-explicit-g1","currentTier":{"id":"g1-pro-tier","name":"Pro"}}"#.utf8)
                    )
                }
                return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-tier-empty"}"#.utf8))
            }
            if request.url.path.contains("retrieveUserQuotaSummary") {
                return HTTPResponse(statusCode: 200, body: Data("{}".utf8))
            }
            return HTTPResponse(
                statusCode: 200,
                body: Data(#"{"models":{"gemini-3.8-flash":{"displayName":"Gemini 3.8 Flash","quotaInfo":{"remainingFraction":0.75}}}}"#.utf8)
            )
        }

        let adapter = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root),
            keychainStore: keychain,
            httpTransport: transport,
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        let cases: [(id: String, token: String, isAllowedOnly: Bool)] = [
            ("agy-allowed-std", "T_ALLOWED_STD", true),
            ("agy-allowed-g1", "T_ALLOWED_G1", true),
            ("agy-explicit-g1", "T_EXPLICIT_G1", false),
        ]

        for entry in cases {
            let profile = makeProfile(id: entry.id, email: "\(entry.id)@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(3600))
            try await keychain.writeCredentials(
                .antigravity(
                    AntigravityOAuthCredentials(
                        accessToken: entry.token,
                        refreshToken: "SYNTHETIC_TIER_REFRESH",
                        expiresAt: now.addingTimeInterval(3600),
                        oauthClientKey: "antigravity_enterprise"
                    )
                ),
                slotID: profile.credentialSlotID
            )
            let snapshot = try await adapter.fetchQuota(for: profile)
            if entry.isAllowedOnly {
                // allowedTiers lists what the user COULD upgrade to, not what they pay for.
                #expect(snapshot.tier != .enterprise, "\(entry.id): non-default allowedTiers[0] standard-tier must not imply Enterprise")
                #expect(snapshot.tier != .pro, "\(entry.id): non-default allowedTiers[0] g1-pro-tier must not imply Pro")
                #expect(snapshot.tier == .free || snapshot.tier == .unknown, "\(entry.id): expected Free/unknown, got \(snapshot.tier)")
            } else {
                #expect(snapshot.tier == .pro)
            }
        }
    }

    @Test("fetchAvailableModels fallback buckets infer 5h (18_000s) and 7d (604_800s) windowSeconds from a future resetTime when windowSeconds is absent and the summary is unavailable")
    func fallbackModelBucketsInferWindowSecondsFromFutureResetTime() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        // now == 2027-01-15T08:00:00Z
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let resetIn3h = now.addingTimeInterval(3 * 3600)
        let resetIn5d = now.addingTimeInterval(5 * 86_400)
        let iso = ISO8601DateFormatter()
        let modelsJSON = """
        {"models":{
          "gemini-3.8-flash":{"displayName":"Gemini 3.8 Flash","quotaInfo":{"remainingFraction":0.30,"resetTime":"\(iso.string(from: resetIn3h))"}},
          "claude-sonnet-5-5":{"displayName":"Claude Sonnet 5.5","quotaInfo":{"remainingFraction":0.60,"resetTime":"\(iso.string(from: resetIn5d))"}}
        }}
        """

        let keychain = InMemoryKeychainStore()
        let transport = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"cloudaicompanionProject":"proj-window-infer","paidTier":{"id":"ultra-tier","name":"Ultra"}}"#.utf8)
                )
            }
            if request.url.path.contains("retrieveUserQuotaSummary") {
                // No authoritative summary -> the fetchAvailableModels buckets become the fallback windows.
                return HTTPResponse(statusCode: 200, body: Data("{}".utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(modelsJSON.utf8))
        }

        let adapter = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root),
            keychainStore: keychain,
            httpTransport: transport,
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )

        let account = makeProfile(id: "agy-window-infer", email: "window-infer@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(3600))
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_WINDOW_INFER_ACCESS",
                    refreshToken: "SYNTHETIC_WINDOW_INFER_REFRESH",
                    expiresAt: now.addingTimeInterval(3600),
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: account.credentialSlotID
        )

        let snapshot = try await adapter.fetchQuota(for: account)
        #expect(snapshot.source == .cloudcodeModels)
        #expect(snapshot.modelBuckets.count == 2)

        let buckets = Dictionary(snapshot.modelBuckets.map { ($0.bucketID, $0) }, uniquingKeysWith: { _, last in last })
        let fiveHourBucket = try #require(buckets["gemini-3.8-flash"])
        #expect(fiveHourBucket.window.resetsAt == resetIn3h)
        #expect(abs(fiveHourBucket.window.remainingFraction - 0.30) < 1e-6)
        #expect(fiveHourBucket.window.windowSeconds == 18_000)

        let weeklyBucket = try #require(buckets["claude-sonnet-5-5"])
        #expect(weeklyBucket.window.resetsAt == resetIn5d)
        #expect(abs(weeklyBucket.window.remainingFraction - 0.60) < 1e-6)
        #expect(weeklyBucket.window.windowSeconds == 604_800)

        // The tightest fallback bucket (3h reset, 30% remaining) drives primaryWindow with its inferred 5h cadence.
        #expect(abs(snapshot.primaryWindow.remainingFraction - 0.30) < 1e-6)
        #expect(snapshot.primaryWindow.windowSeconds == 18_000)
        #expect(snapshot.primaryWindow.resetsAt == resetIn3h)
    }

    @Test("Preserves legacy OAuth client JSON when Keychain/env holds different credentials, and re-fetches both summary and models when stale project resolves to a new projectID")
    func preservesUnmigratedLegacyOAuthFileAndRefetchesBothSummaryAndModelsOnProjectChange() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Legacy file has distinct credentials from env/Keychain -> must NOT be deleted until matching credentials are persisted.
        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        try FileManager.default.createDirectory(at: env.oauthClientConfigFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jsonData([
            "antigravity_enterprise": [
                "client_id": "SYNTHETIC_LEGACY_ONLY_ID",
                "client_secret": "SYNTHETIC_LEGACY_ONLY_SECRET",
            ],
        ]).write(to: env.oauthClientConfigFileURL)

        let keychain = InMemoryKeychainStore()
        let envOverrideStore = AntigravityOAuthClientConfigStore(
            keychainStore: keychain,
            legacyConfigFileURL: env.oauthClientConfigFileURL,
            environmentVariables: [
                "TURNA_ANTIGRAVITY_ENTERPRISE_CLIENT_ID": "SYNTHETIC_ENV_DIFF_ID",
                "TURNA_ANTIGRAVITY_ENTERPRISE_CLIENT_SECRET": "SYNTHETIC_ENV_DIFF_SECRET",
            ]
        )
        _ = try await envOverrideStore.migrateToKeychainIfNeeded()
        #expect(FileManager.default.fileExists(atPath: env.oauthClientConfigFileURL.path))

        // Once the legacy file's actual config is saved to Keychain, migration securely removes the plaintext file.
        try await envOverrideStore.save(
            AntigravityOAuthClientConfig(
                clientKey: .enterprise,
                clientID: "SYNTHETIC_LEGACY_ONLY_ID",
                clientSecret: "SYNTHETIC_LEGACY_ONLY_SECRET"
            )
        )
        _ = try await envOverrideStore.migrateToKeychainIfNeeded()
        #expect(!FileManager.default.fileExists(atPath: env.oauthClientConfigFileURL.path))

        // 2. When fetchAvailableModels reports stale project on cached `proj-old` while retrieveUserQuotaSummary
        //    returned old-project summary data, re-resolving `proj-new` must re-fetch BOTH summary and models for `proj-new`.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        final class ProjectFlipBox: @unchecked Sendable {
            private let lock = NSLock()
            private var loadCalls = 0
            func nextProject() -> String {
                lock.withLock {
                    loadCalls += 1
                    return loadCalls == 1 ? "proj-old" : "proj-new"
                }
            }
        }
        let flipBox = ProjectFlipBox()
        let transport = MockHTTPTransport { request, _ in
            let bodyStr = String(decoding: request.body ?? Data(), as: UTF8.self)
            if request.url.path.contains("loadCodeAssist") {
                let proj = flipBox.nextProject()
                return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"\#(proj)"}"#.utf8))
            }
            if request.url.path.contains("retrieveUserQuotaSummary") {
                if bodyStr.contains("proj-old") {
                    return HTTPResponse(
                        statusCode: 200,
                        body: Data(#"{"buckets":[{"modelId":"gemini-2.5-pro","remainingFraction":0.15,"tokenType":"REQUESTS"}]}"#.utf8)
                    )
                }
                return HTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"buckets":[{"modelId":"gemini-2.5-pro","remainingFraction":0.85,"tokenType":"REQUESTS"}]}"#.utf8)
                )
            }
            if request.url.path.contains("fetchAvailableModels") {
                if bodyStr.contains("proj-old") {
                    return HTTPResponse(statusCode: 404, body: Data(#"{"error":{"status":"NOT_FOUND","message":"Project proj-old not found"}}"#.utf8))
                }
                return HTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"models":{"gemini-2.5-pro":{"displayName":"Gemini 2.5 Pro","quotaInfo":{"remainingFraction":0.85}}}}"#.utf8)
                )
            }
            return HTTPResponse(statusCode: 500)
        }

        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            httpTransport: transport,
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { now }
        )
        var account = makeProfile(id: "agy-proj-flip", email: "flip@example.test", clientKey: .enterprise, expiresAt: now.addingTimeInterval(3600))
        account.cloudCompanionProjectID = "proj-old"
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_FLIP_ACCESS",
                    refreshToken: "SYNTHETIC_FLIP_REFRESH",
                    expiresAt: now.addingTimeInterval(3600),
                    oauthClientKey: "antigravity_enterprise"
                )
            ),
            slotID: account.credentialSlotID
        )

        // First call seeds cache with `proj-old`? Wait: `loadCodeAssist` always runs on first fetch; call 1 returns `proj-old`,
        // which immediately triggers 404 NOT_FOUND on `fetchAvailableModels(proj-old)` and re-resolves `proj-new` on call 2!
        let snap = try await adapter.fetchQuota(for: account)
        // Must reflect `proj-new` (0.85), never the stale `proj-old` summary (0.15)!
        #expect(abs(snap.primaryWindow.remainingFraction - 0.85) < 1e-6)
        #expect(await adapter.cachedCloudCompanionProjectID(for: account.id) == "proj-new")
    }

    @Test("Stale agy acp writeback still heals when standby vault refresh races ahead, preserves fresher vault expiry, heals concurrent second agy session, and blocks replay")
    func staleAgyWritebackHealsWhenStandbyVaultRefreshRacesAheadAndBlocksReplay() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let fileStore = AtomicFileStore()
        let subprocessMock = MockAgySubprocessRunner(
            psOutput: """
            82339 /Applications/Tivano Dev.app/Contents/Resources/agy acp
            82410 /Applications/Tivano Dev.app/Contents/Resources/agy acp
            """
        )

        let aliceDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "a", count: 64),
            macMachineId: String(repeating: "b", count: 64),
            devDeviceId: "11111111-1111-4111-8111-111111111111",
            sqmId: "{11111111-1111-4111-8111-111111111111}",
            serviceMachineId: "11111111-1111-4111-8111-111111111111"
        )
        let bobDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "c", count: 64),
            macMachineId: String(repeating: "d", count: 64),
            devDeviceId: "33333333-3333-4333-8333-333333333333",
            sqmId: "{33333333-3333-4333-8333-333333333333}",
            serviceMachineId: "33333333-3333-4333-8333-333333333333"
        )
        let aliceJWT = try makeSignedTestJWT(email: "alice@example.test", sub: "sub-alice")
        let bobJWT = try makeSignedTestJWT(email: "bob@example.test", sub: "sub-bob")
        let aliceInitialExpiry = t0.addingTimeInterval(700)
        let bobInitialExpiry = t0.addingTimeInterval(3_600)

        try fileStore.writeData(try jsonData(["active": "alice@example.test", "old": []]), to: env.googleAccountsURL)
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_PRE_SWITCH_LIVE",
                    "refresh_token": "SYNTHETIC_ALICE_R",
                    "token_type": "Bearer",
                    "expiry": aliceInitialExpiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
                "id_token": aliceJWT,
            ]),
            to: env.agyOAuthTokenURL
        )
        try fileStore.writeData(
            try jsonData([
                "telemetry.machineId": aliceDevice.machineId,
                "telemetry.macMachineId": aliceDevice.macMachineId,
                "telemetry.devDeviceId": aliceDevice.devDeviceId,
                "telemetry.sqmId": aliceDevice.sqmId,
                "storage.serviceMachineId": aliceDevice.serviceMachineId,
            ]),
            to: env.storageJSONURL
        )

        let alice = AccountProfile(
            id: AccountID("agy-wake-race-alice"),
            provider: .antigravity,
            label: "Alice",
            email: "alice@example.test",
            providerAccountID: "sub-alice",
            oauthClientKey: .gcp,
            health: .active,
            tokenExpiresAt: aliceInitialExpiry,
            deviceProfile: aliceDevice
        )
        let bob = AccountProfile(
            id: AccountID("agy-wake-race-bob"),
            provider: .antigravity,
            label: "Bob",
            email: "bob@example.test",
            providerAccountID: "sub-bob",
            oauthClientKey: .enterprise,
            health: .ready,
            tokenExpiresAt: bobInitialExpiry,
            deviceProfile: bobDevice
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_ALICE_PRE_SWITCH_LIVE",
                    refreshToken: "SYNTHETIC_ALICE_R",
                    idToken: aliceJWT,
                    expiresAt: aliceInitialExpiry,
                    oauthClientKey: AntigravityOAuthClientKey.gcp.rawValue
                )
            ),
            slotID: alice.credentialSlotID
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_BOB_ACTIVE_ACCESS",
                    refreshToken: "SYNTHETIC_BOB_R",
                    idToken: bobJWT,
                    expiresAt: bobInitialExpiry,
                    oauthClientKey: AntigravityOAuthClientKey.enterprise.rawValue
                )
            ),
            slotID: bob.credentialSlotID
        )

        let transport = MockHTTPTransport { request, _ in
            if request.url == AntigravityProtocolConstants.googleTokenEndpoint {
                return HTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"access_token":"SYNTHETIC_ALICE_STANDBY_VAULT_WAKE","expires_in":3600,"token_type":"Bearer"}"#.utf8)
                )
            }
            return HTTPResponse(statusCode: 500)
        }

        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            httpTransport: transport,
            oauthClientProvider: makeSyntheticClientProvider(),
            fileStore: fileStore,
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { t0 }
        )

        // 1. User manually switches Alice -> Bob at t0.
        let bobSwitch = try await adapter.performAtomicSwitch(to: bob, knownAccounts: [alice, bob], now: t0)
        let switchedAlice = bobSwitch.updatedAccounts.first(where: { $0.id == alice.id }) ?? alice
        let activeBob = bobSwitch.updatedAccounts.first(where: { $0.id == bob.id }) ?? bob

        // 2. Wake race (~19m later):
        //    - At wake + 0s, stale `agy acp` PID 82339 refreshes Alice (`liveExp = wake + 3599`) and writes `agyOAuthTokenURL`.
        //    - At wake + 2s, Turna's own standby quota/pre-expiry refresh rotates Alice privately in Turna's vault (`vaultExp = wake + 3602 > liveExp`).
        let wakeTime = t0.addingTimeInterval(1_127)
        let agyWake1Expiry = wakeTime.addingTimeInterval(3_599)
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_AGY_WAKE_1",
                    "refresh_token": "SYNTHETIC_ALICE_R",
                    "token_type": "Bearer",
                    "expiry": agyWake1Expiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
                "id_token": aliceJWT,
            ]),
            to: env.agyOAuthTokenURL
        )

        let standbyRefreshedAt = wakeTime.addingTimeInterval(2)
        let expectedVaultWakeExpiry = standbyRefreshedAt.addingTimeInterval(3_600)
        let refreshedStandbyAlice = try await adapter.refreshCredentialsIfNeeded(
            for: switchedAlice,
            isActive: false,
            force: true,
            now: standbyRefreshedAt
        )
        #expect(refreshedStandbyAlice.tokenExpiresAt == expectedVaultWakeExpiry)
        #expect(expectedVaultWakeExpiry > agyWake1Expiry)

        // 3. Next Split-Brain check MUST heal (NOT `.switchedExternally`) AND preserve Alice's fresher vault token/expiry.
        let poll1Now = wakeTime.addingTimeInterval(188)
        let healObs1 = try await adapter.observeExternalLiveState(
            expectedActive: activeBob,
            knownAccounts: [refreshedStandbyAlice, activeBob],
            recordedFingerprints: bobSwitch.liveFileFingerprints,
            now: poll1Now
        )
        guard case let .healedStaleSessionWriteback(healedAlice1, _, healedFP1) = healObs1 else {
            Issue.record("Expected .healedStaleSessionWriteback when standby vault refresh raced 2s ahead, got \(healObs1)")
            return
        }
        #expect(healedAlice1.tokenExpiresAt == expectedVaultWakeExpiry)
        if case let .antigravity(aliceVaultAfterHeal1)? = try await keychain.readCredentials(slotID: alice.credentialSlotID) {
            #expect(aliceVaultAfterHeal1.accessToken == "SYNTHETIC_ALICE_STANDBY_VAULT_WAKE")
            #expect(aliceVaultAfterHeal1.expiresAt == expectedVaultWakeExpiry)
            #expect(aliceVaultAfterHeal1.preSwitchLiveExpiresAt == aliceInitialExpiry)
        } else {
            Issue.record("Expected Alice vault credentials to remain intact after heal")
        }
        let restoredDisk1 = try String(contentsOf: env.agyOAuthTokenURL, encoding: .utf8)
        #expect(restoredDisk1.contains("SYNTHETIC_BOB_ACTIVE_ACCESS"))

        // 4. Second concurrent `agy acp` PID 82410 flushes slightly older refreshed token (`wake + 3590`, still > `aliceInitialExpiry`) -> also heals cleanly.
        let agyWake2Expiry = wakeTime.addingTimeInterval(3_590)
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_AGY_WAKE_2",
                    "refresh_token": "SYNTHETIC_ALICE_R",
                    "token_type": "Bearer",
                    "expiry": agyWake2Expiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
                "id_token": aliceJWT,
            ]),
            to: env.agyOAuthTokenURL
        )
        let healObs2 = try await adapter.observeExternalLiveState(
            expectedActive: activeBob,
            knownAccounts: [healedAlice1, activeBob],
            recordedFingerprints: healedFP1,
            now: poll1Now.addingTimeInterval(60)
        )
        guard case let .healedStaleSessionWriteback(healedAlice2, _, healedFP2) = healObs2 else {
            Issue.record("Expected second concurrent agy session writeback to heal, got \(healObs2)")
            return
        }
        #expect(healedAlice2.tokenExpiresAt == expectedVaultWakeExpiry)

        // 5. Replaying either the pre-switch saved token OR an already-seen writeback token MUST stay `.switchedExternally`.
        for (replayedToken, replayedExpiry) in [
            ("SYNTHETIC_ALICE_PRE_SWITCH_LIVE", aliceInitialExpiry),
            ("SYNTHETIC_ALICE_AGY_WAKE_1", agyWake1Expiry),
        ] {
            try fileStore.writeData(
                try jsonData([
                    "token": [
                        "access_token": replayedToken,
                        "refresh_token": "SYNTHETIC_ALICE_R",
                        "token_type": "Bearer",
                        "expiry": replayedExpiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                    ],
                    "auth_method": "consumer",
                    "id_token_email": "alice@example.test",
                    "id_token": aliceJWT,
                ]),
                to: env.agyOAuthTokenURL
            )
            let replayObs = try await adapter.observeExternalLiveState(
                expectedActive: activeBob,
                knownAccounts: [healedAlice2, activeBob],
                recordedFingerprints: healedFP2,
                now: poll1Now.addingTimeInterval(120)
            )
            guard case .switchedExternally = replayObs else {
                Issue.record("Expected .switchedExternally when replaying \(replayedToken), got \(replayObs)")
                return
            }
        }

        // 6. Legacy pre-upgrade vault state (`preSwitchLiveExpiresAt == nil`, `seenLiveAccessTokenDigests == []`,
        //    `standbyAccount.tokenExpiresAt < storedStale.expiresAt` from a pre-upgrade standby `fetchQuota`) ALSO heals cleanly.
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_ALICE_LEGACY_VAULT_REFRESHED",
                    refreshToken: "SYNTHETIC_ALICE_R",
                    idToken: aliceJWT,
                    expiresAt: expectedVaultWakeExpiry,
                    oauthClientKey: AntigravityOAuthClientKey.gcp.rawValue,
                    preSwitchLiveExpiresAt: nil,
                    seenLiveTokens: []
                )
            ),
            slotID: alice.credentialSlotID
        )
        var legacyStandbyAlice = switchedAlice
        legacyStandbyAlice.tokenExpiresAt = aliceInitialExpiry
        try fileStore.writeData(
            try jsonData([
                "token": [
                    "access_token": "SYNTHETIC_ALICE_LEGACY_AGY_WRITEBACK",
                    "refresh_token": "SYNTHETIC_ALICE_R",
                    "token_type": "Bearer",
                    "expiry": agyWake1Expiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                ],
                "auth_method": "consumer",
                "id_token_email": "alice@example.test",
                "id_token": aliceJWT,
            ]),
            to: env.agyOAuthTokenURL
        )
        let legacyHealObs = try await adapter.observeExternalLiveState(
            expectedActive: activeBob,
            knownAccounts: [legacyStandbyAlice, activeBob],
            recordedFingerprints: healedFP2,
            now: poll1Now.addingTimeInterval(150)
        )
        guard case let .healedStaleSessionWriteback(legacyHealedAlice, _, _) = legacyHealObs else {
            Issue.record("Expected legacy pre-upgrade raced standby state to heal, got \(legacyHealObs)")
            return
        }
        #expect(legacyHealedAlice.tokenExpiresAt == expectedVaultWakeExpiry)
    }

    @Test("Live watermark review guards: switch-time concurrent rotation merge, skipped active refresh non-advancement, unlabelled/missing outgoing live snapshot, and >32 token eviction replay rejection")
    func liveWatermarkConcurrencySkippedSyncUnlabelledSnapshotAndEvictionGuards() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let t0 = Date(timeIntervalSince1970: 1_800_100_000)
        let keychain = InMemoryKeychainStore()
        let fileStore = AtomicFileStore()
        let subprocessMock = MockAgySubprocessRunner(
            psOutput: "90112 /Applications/Tivano Dev.app/Contents/Resources/agy acp\n"
        )

        let aliceDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "a", count: 64),
            macMachineId: String(repeating: "b", count: 64),
            devDeviceId: "11111111-1111-4111-8111-111111111111",
            sqmId: "{11111111-1111-4111-8111-111111111111}",
            serviceMachineId: "11111111-1111-4111-8111-111111111111"
        )
        let bobDevice = AntigravityDeviceProfile(
            machineId: String(repeating: "c", count: 64),
            macMachineId: String(repeating: "d", count: 64),
            devDeviceId: "33333333-3333-4333-8333-333333333333",
            sqmId: "{33333333-3333-4333-8333-333333333333}",
            serviceMachineId: "33333333-3333-4333-8333-333333333333"
        )
        let aliceJWT = try makeSignedTestJWT(email: "alice@example.test", sub: "sub-alice")
        let bobJWT = try makeSignedTestJWT(email: "bob@example.test", sub: "sub-bob")
        let aliceDiskExpiry = t0.addingTimeInterval(900)
        let alicePrivateVaultExpiry = t0.addingTimeInterval(3_500)
        let bobInitialExpiry = t0.addingTimeInterval(1_800)

        let alice = AccountProfile(
            id: AccountID("agy-rev-alice"),
            provider: .antigravity,
            label: "Alice",
            email: "alice@example.test",
            providerAccountID: "sub-alice",
            oauthClientKey: .gcp,
            health: .active,
            tokenExpiresAt: alicePrivateVaultExpiry,
            deviceProfile: aliceDevice
        )
        let bob = AccountProfile(
            id: AccountID("agy-rev-bob"),
            provider: .antigravity,
            label: "Bob",
            email: "bob@example.test",
            providerAccountID: "sub-bob",
            oauthClientKey: .enterprise,
            health: .ready,
            tokenExpiresAt: bobInitialExpiry,
            deviceProfile: bobDevice
        )

        // Finding 3 setup: Live disk has ONLY an unlabelled `oauth_creds.json` for Alice (at `aliceDiskExpiry`),
        // while Alice's private vault already holds a newer private refresh (`alicePrivateVaultExpiry`).
        try fileStore.writeData(try jsonData(["active": "alice@example.test", "old": []]), to: env.googleAccountsURL)
        try fileStore.writeData(
            try jsonData([
                "access_token": "SYNTHETIC_ALICE_UNLABELLED_DISK",
                "refresh_token": "SYNTHETIC_ALICE_R",
                "token_type": "Bearer",
                "expiry_date": Int64(aliceDiskExpiry.timeIntervalSince1970 * 1_000),
            ]),
            to: env.oauthCredsURL
        )
        try fileStore.writeData(
            try jsonData([
                "telemetry.machineId": aliceDevice.machineId,
                "telemetry.macMachineId": aliceDevice.macMachineId,
                "telemetry.devDeviceId": aliceDevice.devDeviceId,
                "telemetry.sqmId": aliceDevice.sqmId,
                "storage.serviceMachineId": aliceDevice.serviceMachineId,
            ]),
            to: env.storageJSONURL
        )

        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_ALICE_NEWER_VAULT",
                    refreshToken: "SYNTHETIC_ALICE_R",
                    idToken: aliceJWT,
                    expiresAt: alicePrivateVaultExpiry,
                    oauthClientKey: AntigravityOAuthClientKey.gcp.rawValue
                )
            ),
            slotID: alice.credentialSlotID
        )
        try await keychain.writeCredentials(
            .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_BOB_INITIAL",
                    refreshToken: "SYNTHETIC_BOB_R_OLD",
                    idToken: bobJWT,
                    expiresAt: bobInitialExpiry,
                    oauthClientKey: AntigravityOAuthClientKey.enterprise.rawValue
                )
            ),
            slotID: bob.credentialSlotID
        )

        // Finding 1 hook: While `performAtomicSwitch(to: bob)` is writing `storage.json` on disk (after reading `targetCreds`),
        // simulate a concurrent vault credential refresh on Bob's slot that rotated Bob's `refresh_token` and advanced `expiresAt`.
        let bobRotatedExpiry = t0.addingTimeInterval(3_590)
        let midSwitchStore = AtomicFileStore(beforeRenameHook: { tempURL in
            if tempURL.lastPathComponent.contains("storage.json") {
                let sem = DispatchSemaphore(value: 0)
                Task {
                    try? await keychain.writeCredentials(
                        .antigravity(
                            AntigravityOAuthCredentials(
                                accessToken: "SYNTHETIC_BOB_CONCURRENT_NEW_ACCESS",
                                refreshToken: "SYNTHETIC_BOB_R_ROTATED",
                                idToken: bobJWT,
                                expiresAt: bobRotatedExpiry,
                                oauthClientKey: AntigravityOAuthClientKey.enterprise.rawValue
                            )
                        ),
                        slotID: bob.credentialSlotID
                    )
                    sem.signal()
                }
                sem.wait()
            }
        })

        let transport = MockHTTPTransport { request, _ in
            if request.url == AntigravityProtocolConstants.googleTokenEndpoint {
                return HTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"access_token":"SYNTHETIC_ALICE_SKIPPED_ACTIVE_SYNC","expires_in":3600,"token_type":"Bearer"}"#.utf8)
                )
            }
            return HTTPResponse(statusCode: 500)
        }

        let switchAdapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            httpTransport: transport,
            oauthClientProvider: makeSyntheticClientProvider(),
            fileStore: midSwitchStore,
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { t0 }
        )

        let switchResult = try await switchAdapter.performAtomicSwitch(to: bob, knownAccounts: [alice, bob], now: t0)
        let standbyAlice = switchResult.updatedAccounts.first(where: { $0.id == alice.id }) ?? alice
        let activeBob = switchResult.updatedAccounts.first(where: { $0.id == bob.id }) ?? bob

        // Verify Finding 1: Bob's concurrently rotated `refresh_token` and newer `access_token` were NOT clobbered by watermark stamping.
        if case let .antigravity(bobVault)? = try await keychain.readCredentials(slotID: bob.credentialSlotID) {
            #expect(bobVault.accessToken == "SYNTHETIC_BOB_CONCURRENT_NEW_ACCESS")
            #expect(bobVault.refreshToken == "SYNTHETIC_BOB_R_ROTATED")
            #expect(bobVault.expiresAt == bobRotatedExpiry)
            #expect(bobVault.preSwitchLiveExpiresAt == bobInitialExpiry)
        } else {
            Issue.record("Expected Bob's vault credentials after switch")
        }
        #expect(activeBob.tokenExpiresAt == bobRotatedExpiry)

        // Verify Finding 3: Alice's `preSwitchLiveExpiresAt` captured the unlabelled `oauth_creds.json` (`aliceDiskExpiry`),
        // NOT her newer private vault `alicePrivateVaultExpiry`.
        if case let .antigravity(aliceVault)? = try await keychain.readCredentials(slotID: alice.credentialSlotID) {
            #expect(aliceVault.preSwitchLiveExpiresAt == aliceDiskExpiry)
            #expect(aliceVault.expiresAt == alicePrivateVaultExpiry)
        } else {
            Issue.record("Expected Alice's vault credentials after switch")
        }

        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            httpTransport: transport,
            oauthClientProvider: makeSyntheticClientProvider(),
            fileStore: fileStore,
            subprocessRunner: subprocessMock,
            logger: TurnaLogger(logFileURL: nil),
            clock: { t0 }
        )

        // Verify Finding 2: An in-flight `isActive: true` refresh for Alice completes AFTER live disk already switched to Bob
        // (so `syncRefreshedActiveCredentialsToLiveIfMatching` skips writing disk). Alice's `preSwitchLiveExpiresAt` MUST stay at `aliceDiskExpiry`!
        let skippedActiveRefreshedAlice = try await adapter.refreshCredentialsIfNeeded(
            for: standbyAlice,
            isActive: true,
            force: true,
            now: t0.addingTimeInterval(20)
        )
        if case let .antigravity(aliceVaultAfterSkippedSync)? = try await keychain.readCredentials(slotID: alice.credentialSlotID) {
            #expect(aliceVaultAfterSkippedSync.accessToken == "SYNTHETIC_ALICE_SKIPPED_ACTIVE_SYNC")
            #expect(aliceVaultAfterSkippedSync.preSwitchLiveExpiresAt == aliceDiskExpiry)
        } else {
            Issue.record("Expected Alice's vault credentials after skipped active sync")
        }

        // Verify Finding 2 + 3 end-to-end: A stale `agy acp` writeback for Alice with expiry `t0 + 2400`
        // (`> aliceDiskExpiry = t0 + 900`, yet `< alicePrivateVaultExpiry` and `< skippedActiveRefresh = t0 + 3620`) STILL heals!
        // And verify Finding 4: Feed 40 distinct stale writeback tokens (`> 32` cap); every single one heals, `seenLiveTokens.count <= 32`,
        // AND replaying evicted early tokens (#1, #2, #8) as well as retained recent tokens (#9, #40) is rejected as `.switchedExternally`!
        var currentStandbyAlice = skippedActiveRefreshedAlice
        var currentFP = switchResult.liveFileFingerprints
        var mintedTokens: [(token: String, expiry: Date)] = []

        for idx in 1...40 {
            let tok = "SYNTHETIC_ALICE_STREAM_WB_\(idx)"
            let exp = t0.addingTimeInterval(2_400 + Double(idx))
            mintedTokens.append((tok, exp))
            try fileStore.writeData(
                try jsonData([
                    "token": [
                        "access_token": tok,
                        "refresh_token": "SYNTHETIC_ALICE_R",
                        "token_type": "Bearer",
                        "expiry": exp.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                    ],
                    "auth_method": "consumer",
                    "id_token_email": "alice@example.test",
                    "id_token": aliceJWT,
                ]),
                to: env.agyOAuthTokenURL
            )
            let obs = try await adapter.observeExternalLiveState(
                expectedActive: activeBob,
                knownAccounts: [currentStandbyAlice, activeBob],
                recordedFingerprints: currentFP,
                now: t0.addingTimeInterval(30 + Double(idx))
            )
            guard case let .healedStaleSessionWriteback(nextAlice, _, nextFP) = obs else {
                Issue.record("Expected stream writeback #\(idx) to heal, got \(obs)")
                return
            }
            currentStandbyAlice = nextAlice
            currentFP = nextFP
        }

        if case let .antigravity(aliceAfter40)? = try await keychain.readCredentials(slotID: alice.credentialSlotID) {
            #expect(aliceAfter40.seenLiveTokens.count <= 32)
        } else {
            Issue.record("Expected bounded seenLiveTokens after 40 writebacks")
        }

        for replayIndex in [0, 1, 7, 8, 20, 39] {
            let item = mintedTokens[replayIndex]
            try fileStore.writeData(
                try jsonData([
                    "token": [
                        "access_token": item.token,
                        "refresh_token": "SYNTHETIC_ALICE_R",
                        "token_type": "Bearer",
                        "expiry": item.expiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                    ],
                    "auth_method": "consumer",
                    "id_token_email": "alice@example.test",
                    "id_token": aliceJWT,
                ]),
                to: env.agyOAuthTokenURL
            )
            let replayObs = try await adapter.observeExternalLiveState(
                expectedActive: activeBob,
                knownAccounts: [currentStandbyAlice, activeBob],
                recordedFingerprints: currentFP,
                now: t0.addingTimeInterval(100)
            )
            guard case .switchedExternally = replayObs else {
                Issue.record("Expected .switchedExternally when replaying stream token #\(replayIndex + 1), got \(replayObs)")
                return
            }
        }
    }
}

// MARK: - Wave 1 Regressions: External-User `agy` CLI Refresh Fallback & Cloud Code 403 / Captive Portal

private enum AgyCLIRefreshBehavior: Sendable, Equatable {
    /// `agy models` rotates the access token to `accessToken`, expiring `expiresOffsetSeconds` from the reference clock.
    case rotatedToken(accessToken: String, expiresOffsetSeconds: TimeInterval, email: String?)
    /// `agy models` returns a different access token that is already expired.
    case alreadyExpiredToken
    /// `agy models` returns a rotated token stamped with another account's email.
    case differentEmail(String)
    /// `agy models` leaves the staged (current) access token untouched.
    case identicalAccessToken
    /// `agy models` exits successfully without rewriting the token file.
    case writesNothing
    case timesOut
    case throwsSpawnError
}

/// Stands in for the isolated `agy models` subprocess spawned by `refreshViaLocalAgyCLIIfAvailable`:
/// it rewrites the token file inside whichever `HOME` the adapter handed it (never the live `~/.gemini`)
/// and forwards every other executable (`/usr/bin/security`, `/bin/ps`) to the shared Keychain mock.
private actor MockAgyCLIRefreshSubprocessRunner: SubprocessRunning {
    struct AgyCall: Sendable, Equatable {
        let request: SubprocessRequest
        let isolatedHomeExistedDuringCall: Bool
        let stagedTokenFile: Data?
        let stagedGoogleAccountsFile: Data?
    }

    private let referenceNow: Date
    private let securityRunner: MockAgySubprocessRunner
    private var behavior: AgyCLIRefreshBehavior = .rotatedToken(
        accessToken: "SYNTHETIC_CLI_REFRESHED_ACCESS",
        expiresOffsetSeconds: 3600,
        email: nil
    )
    private var agyCalls: [AgyCall] = []
    private var nonAgyRequests: [SubprocessRequest] = []
    private var onDuringAgyRun: (@Sendable () async -> Void)?

    init(referenceNow: Date, securityRunner: MockAgySubprocessRunner = MockAgySubprocessRunner()) {
        self.referenceNow = referenceNow
        self.securityRunner = securityRunner
    }

    func setBehavior(_ newBehavior: AgyCLIRefreshBehavior) {
        behavior = newBehavior
    }

    func setOnDuringAgyRun(_ hook: (@Sendable () async -> Void)?) {
        onDuringAgyRun = hook
    }

    func recordedAgyCalls() -> [AgyCall] {
        agyCalls
    }

    func recordedNonAgyRequests() -> [SubprocessRequest] {
        nonAgyRequests
    }

    func run(_ request: SubprocessRequest) async throws -> SubprocessResult {
        guard URL(fileURLWithPath: request.executablePath).lastPathComponent == "agy" else {
            nonAgyRequests.append(request)
            return try await securityRunner.run(request)
        }
        guard let homePath = request.environment?["HOME"], !homePath.isEmpty else {
            return SubprocessResult(exitCode: 2, stderr: Data("SYNTHETIC: subprocess HOME is missing".utf8))
        }
        let geminiDir = URL(fileURLWithPath: homePath, isDirectory: true)
            .appendingPathComponent(".gemini", isDirectory: true)
        let tokenURL = geminiDir
            .appendingPathComponent("antigravity-cli", isDirectory: true)
            .appendingPathComponent("antigravity-oauth-token", isDirectory: false)
        let accountsURL = geminiDir.appendingPathComponent("google_accounts.json", isDirectory: false)
        let stagedToken = try? Data(contentsOf: tokenURL)
        let stagedAccounts = try? Data(contentsOf: accountsURL)
        agyCalls.append(
            AgyCall(
                request: request,
                isolatedHomeExistedDuringCall: FileManager.default.fileExists(atPath: homePath),
                stagedTokenFile: stagedToken,
                stagedGoogleAccountsFile: stagedAccounts
            )
        )

        var rotation: (accessToken: String, expiresOffsetSeconds: TimeInterval, email: String?)?
        switch behavior {
        case let .rotatedToken(accessToken, expiresOffsetSeconds, email):
            rotation = (accessToken, expiresOffsetSeconds, email)
        case .alreadyExpiredToken:
            rotation = ("SYNTHETIC_CLI_ALREADY_EXPIRED_ACCESS", -60, nil)
        case let .differentEmail(email):
            rotation = ("SYNTHETIC_CLI_OTHER_ACCOUNT_ACCESS", 3600, email)
        case .identicalAccessToken, .writesNothing, .timesOut, .throwsSpawnError:
            rotation = nil
        }

        switch behavior {
        case .throwsSpawnError:
            throw SubprocessError.spawnFailed(errno: 2, message: "SYNTHETIC spawn failure")
        case .timesOut:
            return SubprocessResult(exitCode: -1, timedOut: true)
        case .identicalAccessToken, .writesNothing:
            return SubprocessResult(exitCode: 0, stdout: Data("SYNTHETIC model list".utf8))
        case .rotatedToken, .alreadyExpiredToken, .differentEmail:
            break
        }

        guard let rotation,
              var root = (try? JSONSerialization.jsonObject(with: stagedToken ?? Data())) as? [String: Any],
              var token = root["token"] as? [String: Any]
        else {
            return SubprocessResult(exitCode: 1, stderr: Data("SYNTHETIC: staged token file is missing".utf8))
        }
        token["access_token"] = rotation.accessToken
        token["expiry"] = referenceNow
            .addingTimeInterval(rotation.expiresOffsetSeconds)
            .formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: false))
        token["expires_in"] = max(0, Int(rotation.expiresOffsetSeconds))
        root["token"] = token
        if let email = rotation.email {
            root["id_token_email"] = email
        }
        do {
            try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
                .write(to: tokenURL)
        } catch {
            return SubprocessResult(exitCode: 1, stderr: Data("SYNTHETIC: token rewrite failed".utf8))
        }
        if let onDuringAgyRun {
            await onDuringAgyRun()
        }
        return SubprocessResult(exitCode: 0, stdout: Data("SYNTHETIC model list".utf8))
    }
}

private func makeFakeAgyExecutable(homeDirectory: URL) throws -> URL {
    let agyURL = homeDirectory
        .appendingPathComponent(".local", isDirectory: true)
        .appendingPathComponent("bin", isDirectory: true)
        .appendingPathComponent("agy", isDirectory: false)
    try FileManager.default.createDirectory(at: agyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    // Never executed: the subprocess runner is always mocked. Kept harmless in case a default runner is ever wired in.
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: agyURL)
    #expect(chmod(agyURL.path, mode_t(0o755)) == 0)
    return agyURL
}

private func snapshotRegularFiles(under directory: URL) -> [String: Data] {
    var snapshot: [String: Data] = [:]
    guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]) else {
        return snapshot
    }
    for case let fileURL as URL in enumerator {
        guard let isRegular = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile, isRegular,
              let data = try? Data(contentsOf: fileURL)
        else {
            continue
        }
        snapshot[fileURL.path] = data
    }
    return snapshot
}

private func makeExternalUserAccount(_ id: String, email: String, expiresAt: Date?) -> AccountProfile {
    AccountProfile(
        id: AccountID(id),
        provider: .antigravity,
        label: email,
        email: email,
        oauthClientKey: .enterprise,
        importSource: .liveDetected,
        tokenExpiresAt: expiresAt
    )
}

private func seedExternalUserVault(
    _ keychain: InMemoryKeychainStore,
    account: AccountProfile,
    accessToken: String,
    expiresAt: Date?,
    refreshToken: String = "SYNTHETIC_EXTERNAL_REFRESH"
) async throws {
    try await keychain.writeCredentials(
        .antigravity(AntigravityOAuthCredentials(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: expiresAt,
            oauthClientKey: "antigravity_enterprise"
        )),
        slotID: account.credentialSlotID
    )
}

/// Seeds a stale (already-expired) live agy login for `email` in the sandbox `~/.gemini` so tests can prove it stays untouched.
private func seedStaleExternalUserLiveLogin(environment env: AntigravityEnvironment, email: String, now: Date) throws -> Data {
    let fileStore = AtomicFileStore()
    let liveToken: [String: Any] = [
        "token": [
            "access_token": "SYNTHETIC_LIVE_STALE_ACCESS",
            "refresh_token": "SYNTHETIC_EXTERNAL_REFRESH",
            "token_type": "Bearer",
            "expiry": now.addingTimeInterval(-3_600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: false)),
        ],
        "auth_method": "antigravity_enterprise",
        "id_token_email": email,
    ]
    let liveData = try jsonData(liveToken)
    try fileStore.writeData(liveData, to: env.agyOAuthTokenURL, permissions: 0o600, directoryPermissions: 0o700)
    try fileStore.writeData(
        try jsonData(["active": email, "old": [String]()]),
        to: env.googleAccountsURL,
        permissions: 0o600,
        directoryPermissions: 0o700
    )
    return liveData
}

/// Adapter WITHOUT any configured `AntigravityOAuthClientConfig` (external-user / unconfigured-install scenario).
private func makeExternalUserAdapter(
    environment: AntigravityEnvironment,
    keychain: InMemoryKeychainStore,
    transport: MockHTTPTransport,
    subprocessRunner: MockAgyCLIRefreshSubprocessRunner,
    clock: @escaping @Sendable () -> Date
) -> AntigravityAdapter {
    AntigravityAdapter(
        environment: environment,
        keychainStore: keychain,
        httpTransport: transport,
        oauthClientProvider: InMemoryAntigravityOAuthClientProvider(),
        subprocessRunner: subprocessRunner,
        logger: TurnaLogger(logFileURL: nil),
        clock: clock
    )
}

@Suite("AntigravityAdapter external-user agy CLI refresh fallback")
struct AntigravityExternalUserCLIRefreshFallbackTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let email = "external-user@example.test"
    private static let refreshToken = "SYNTHETIC_EXTERNAL_REFRESH"

    private func assertRotatedIntoVault(
        _ keychain: InMemoryKeychainStore,
        account: AccountProfile,
        refreshed: AccountProfile,
        accessToken: String,
        expiresAt: Date
    ) async throws {
        #expect(refreshed.id == account.id)
        #expect(refreshed.oauthClientKey == .enterprise)
        #expect(refreshed.tokenExpiresAt == expiresAt)
        #expect(refreshed.lastRefreshedAt == Self.now)
        #expect(refreshed.updatedAt == Self.now)
        guard case let .antigravity(stored)? = try await keychain.readCredentials(slotID: account.credentialSlotID) else {
            Issue.record("Expected Antigravity credentials in the Turna vault for \(account.id.rawValue)")
            return
        }
        #expect(stored.accessToken == accessToken)
        #expect(stored.refreshToken == Self.refreshToken)
        #expect(stored.oauthClientKey == "antigravity_enterprise")
        #expect(stored.expiresAt == expiresAt)
        #expect(!stored.accessToken.contains("LIVE_STALE"))
    }

    private func assertIsolatedAgyCall(
        on runner: MockAgyCLIRefreshSubprocessRunner,
        callIndex: Int,
        fakeAgy: URL,
        sandboxRoot: URL,
        sandboxHome: URL,
        stagedAccessToken: String
    ) async throws {
        let calls = await runner.recordedAgyCalls()
        let call = try #require(callIndex < calls.count ? calls[callIndex] : nil, "Expected an isolated `agy models` subprocess call")
        let request = call.request
        #expect(request.executablePath == fakeAgy.path)
        #expect(request.arguments == ["models"])
        #expect(request.timeoutSeconds == 15.0)

        // The subprocess HOME is a fresh throwaway directory: neither the sandbox home nor the real home directory.
        let homePath = request.environment?["HOME"] ?? ""
        let isolatedHome = URL(fileURLWithPath: homePath, isDirectory: true)
        #expect(!homePath.isEmpty)
        #expect(call.isolatedHomeExistedDuringCall)
        #expect(isolatedHome.lastPathComponent.hasPrefix("turna-agy-refresh-"))
        #expect(isolatedHome.path != sandboxHome.path)
        #expect(isolatedHome.path != FileManager.default.homeDirectoryForCurrentUser.path)
        #expect(!isolatedHome.path.hasPrefix(sandboxRoot.path))
        #expect(request.environment?["HOME"] != ProcessInfo.processInfo.environment["HOME"])
        // ...and it is removed again once the subprocess returns.
        #expect(!FileManager.default.fileExists(atPath: homePath))
        #expect(request.environment?["XDG_CONFIG_HOME"] == isolatedHome.appendingPathComponent(".config", isDirectory: true).path)
        #expect(request.environment?["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] == "1")
        #expect(request.environment?["AGY_UNIFIED_LOGIN"] == "0")
        #expect(request.workingDirectoryPath == homePath)
        let environmentKeys = Set((request.environment ?? [:]).keys)
        #expect(environmentKeys.isSuperset(of: ["HOME", "XDG_CONFIG_HOME", "AGY_CLI_FORCE_FILE_TOKEN_STORAGE", "AGY_UNIFIED_LOGIN"]))
        #expect(environmentKeys.isSubset(of: [
            "PATH", "TMPDIR", "USER", "LANG", "SSL_CERT_FILE",
            "HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "NO_PROXY",
            "HOME", "XDG_CONFIG_HOME", "AGY_CLI_FORCE_FILE_TOKEN_STORAGE", "AGY_UNIFIED_LOGIN",
        ]))

        // The isolated CLI was handed the stale vault token plus the account email inside its own HOME.
        let stagedRoot = try #require((try? JSONSerialization.jsonObject(with: call.stagedTokenFile ?? Data())) as? [String: Any])
        let stagedToken = try #require(stagedRoot["token"] as? [String: Any])
        #expect(stagedToken["access_token"] as? String == stagedAccessToken)
        #expect(stagedRoot["id_token_email"] as? String == Self.email)
        let stagedAccounts = try #require((try? JSONSerialization.jsonObject(with: call.stagedGoogleAccountsFile ?? Data())) as? [String: Any])
        #expect(stagedAccounts["active"] as? String == Self.email)
    }

    @Test("Without a configured OAuth client, tokens inside preExpiryLeadTime but more than 15s from expiry are kept instead of failing with unsupportedOperation")
    func tokenInsideLeadTimeIsKeptWithoutOAuthClient() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let keychain = InMemoryKeychainStore()
        let transport = MockHTTPTransport { _, _ in HTTPResponse(statusCode: 500) }
        let runner = MockAgyCLIRefreshSubprocessRunner(referenceNow: Self.now)
        let adapter = AntigravityAdapter(
            environment: .sandbox(rootDirectory: root),
            keychainStore: keychain,
            httpTransport: transport,
            oauthClientProvider: InMemoryAntigravityOAuthClientProvider(),
            subprocessRunner: runner,
            logger: TurnaLogger(logFileURL: nil),
            clock: { Self.now },
            preExpiryLeadTime: 600
        )
        #expect(AntigravityProtocolConstants.defaultPreExpiryLeadTime == 600)

        // (a) 120s remaining: inside the 600s lead time (a refresh is due) but > 15s, so the token is still usable.
        let leadTimeAccount = makeExternalUserAccount("agy-lead-time", email: Self.email, expiresAt: Self.now.addingTimeInterval(120))
        try await seedExternalUserVault(keychain, account: leadTimeAccount, accessToken: "SYNTHETIC_LEAD_TIME_ACCESS", expiresAt: Self.now.addingTimeInterval(120))

        let kept = try await adapter.refreshCredentialsIfNeeded(for: leadTimeAccount, isActive: false, force: false, now: Self.now)
        #expect(kept.id == leadTimeAccount.id)
        #expect(kept.tokenExpiresAt == Self.now.addingTimeInterval(120))
        #expect(kept.oauthClientKey == .enterprise)
        #expect(kept.lastRefreshedAt == nil)

        // Active account: no fresher live token exists, so the still-valid vault token is kept as well (no live sync).
        let keptActive = try await adapter.refreshCredentialsIfNeeded(for: leadTimeAccount, isActive: true, force: false, now: Self.now)
        #expect(keptActive.tokenExpiresAt == Self.now.addingTimeInterval(120))

        // A profile without tokenExpiresAt is backfilled from the stored credential expiry (599s: still inside the lead time).
        let unbackfilled = makeExternalUserAccount("agy-lead-time-unbackfilled", email: Self.email, expiresAt: nil)
        try await seedExternalUserVault(keychain, account: unbackfilled, accessToken: "SYNTHETIC_LEAD_TIME_ACCESS_2", expiresAt: Self.now.addingTimeInterval(599))
        let backfilled = try await adapter.refreshCredentialsIfNeeded(for: unbackfilled, isActive: false, force: false, now: Self.now)
        #expect(backfilled.tokenExpiresAt == Self.now.addingTimeInterval(599))

        // 16s remaining is still "> 15s".
        let sixteenSeconds = makeExternalUserAccount("agy-16s", email: Self.email, expiresAt: Self.now.addingTimeInterval(16))
        try await seedExternalUserVault(keychain, account: sixteenSeconds, accessToken: "SYNTHETIC_16S_ACCESS", expiresAt: Self.now.addingTimeInterval(16))
        let kept16 = try await adapter.refreshCredentialsIfNeeded(for: sixteenSeconds, isActive: false, force: false, now: Self.now)
        #expect(kept16.tokenExpiresAt == Self.now.addingTimeInterval(16))

        // Nothing was refreshed over HTTP and the agy CLI fallback was never needed for the kept tokens.
        #expect((await transport.requests()).isEmpty)
        #expect((await runner.recordedAgyCalls()).isEmpty)
        #expect((await runner.recordedNonAgyRequests()).isEmpty)

        // Boundary: exactly 15s remaining is NOT "> 15s", so the token is no longer kept and the agy CLI fallback is required.
        await runner.setBehavior(.writesNothing)
        let fifteenSeconds = makeExternalUserAccount("agy-15s", email: Self.email, expiresAt: Self.now.addingTimeInterval(15))
        try await seedExternalUserVault(keychain, account: fifteenSeconds, accessToken: "SYNTHETIC_15S_ACCESS", expiresAt: Self.now.addingTimeInterval(15))
        do {
            _ = try await adapter.refreshCredentialsIfNeeded(for: fifteenSeconds, isActive: false, force: false, now: Self.now)
            Issue.record("Expected unsupportedOperation at the 15s boundary without a productive agy CLI")
        } catch let error as ProviderAdapterError {
            guard case .unsupportedOperation = error else { Issue.record("Unexpected error: \(error)"); return }
        }

        // An empty access token is never treated as "still valid", even with a far-future expiry.
        let emptyAccess = makeExternalUserAccount("agy-empty-access", email: Self.email, expiresAt: Self.now.addingTimeInterval(3600))
        try await seedExternalUserVault(keychain, account: emptyAccess, accessToken: "", expiresAt: Self.now.addingTimeInterval(3600))
        do {
            _ = try await adapter.refreshCredentialsIfNeeded(for: emptyAccess, isActive: false, force: false, now: Self.now)
            Issue.record("Expected unsupportedOperation for an empty access token without a productive agy CLI")
        } catch let error as ProviderAdapterError {
            guard case .unsupportedOperation = error else { Issue.record("Unexpected error: \(error)"); return }
        }

        // A missing refresh_token is quarantined as invalidGrant before any CLI fallback is attempted.
        let agyCallsBeforeNoRefresh = (await runner.recordedAgyCalls()).count
        let noRefresh = makeExternalUserAccount("agy-no-refresh", email: Self.email, expiresAt: Self.now.addingTimeInterval(-60))
        try await seedExternalUserVault(keychain, account: noRefresh, accessToken: "SYNTHETIC_NO_REFRESH_ACCESS", expiresAt: Self.now.addingTimeInterval(-60), refreshToken: "")
        do {
            _ = try await adapter.refreshCredentialsIfNeeded(for: noRefresh, isActive: false, force: false, now: Self.now)
            Issue.record("Expected quarantinable(.invalidGrant) for a missing refresh_token")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, _) = error else { Issue.record("Unexpected error: \(error)"); return }
            #expect(reason == .invalidGrant)
        }
        #expect((await runner.recordedAgyCalls()).count == agyCallsBeforeNoRefresh)
        #expect((await transport.requests()).isEmpty)
    }

    @Test("Expired external-user credentials are refreshed through an isolated `agy models` subprocess that never touches the live ~/.gemini for inactive accounts, and the rotated token is adopted into the vault")
    func expiredTokenRefreshesThroughIsolatedAgyCLI() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let fakeAgy = try makeFakeAgyExecutable(homeDirectory: env.homeDirectory)
        let seededLiveToken = try seedStaleExternalUserLiveLogin(environment: env, email: Self.email, now: Self.now)

        let keychain = InMemoryKeychainStore()
        let transport = MockHTTPTransport { _, _ in HTTPResponse(statusCode: 500) }
        let runner = MockAgyCLIRefreshSubprocessRunner(referenceNow: Self.now)
        let adapter = makeExternalUserAdapter(environment: env, keychain: keychain, transport: transport, subprocessRunner: runner) { Self.now }

        // (b1) Naturally expired (expiresAt <= now), not forced.
        let expiredAccount = makeExternalUserAccount("agy-cli-expired", email: Self.email, expiresAt: Self.now.addingTimeInterval(-90))
        try await seedExternalUserVault(keychain, account: expiredAccount, accessToken: "SYNTHETIC_VAULT_EXPIRED_ACCESS", expiresAt: Self.now.addingTimeInterval(-90))
        let liveBefore = snapshotRegularFiles(under: env.homeDirectory)
        #expect(liveBefore.values.contains(seededLiveToken))

        let refreshed = try await adapter.refreshCredentialsIfNeeded(for: expiredAccount, isActive: false, force: false, now: Self.now)
        try await assertRotatedIntoVault(
            keychain, account: expiredAccount, refreshed: refreshed,
            accessToken: "SYNTHETIC_CLI_REFRESHED_ACCESS", expiresAt: Self.now.addingTimeInterval(3600)
        )
        try await assertIsolatedAgyCall(
            on: runner, callIndex: 0, fakeAgy: fakeAgy, sandboxRoot: root, sandboxHome: env.homeDirectory,
            stagedAccessToken: "SYNTHETIC_VAULT_EXPIRED_ACCESS"
        )

        // isActive == false: the live ~/.gemini login is NOT touched (byte-identical, no sync side files),
        // no shared-Keychain subprocess runs and no OAuth HTTP refresh is attempted.
        #expect(snapshotRegularFiles(under: env.homeDirectory) == liveBefore)
        #expect(try Data(contentsOf: env.agyOAuthTokenURL) == seededLiveToken)
        #expect(!FileManager.default.fileExists(atPath: env.oauthCredsURL.path))
        #expect(!FileManager.default.fileExists(atPath: env.jetskiStandaloneOAuthTokenURL.path))
        #expect(!FileManager.default.fileExists(atPath: env.legacyAgyOAuthTokenURL.path))
        #expect((await runner.recordedNonAgyRequests()).isEmpty)
        #expect((await transport.requests()).isEmpty)

        // (b2) Forced refresh of a still-valid token also goes through the isolated CLI.
        await runner.setBehavior(.rotatedToken(accessToken: "SYNTHETIC_CLI_REFRESHED_ACCESS_2", expiresOffsetSeconds: 7200, email: nil))
        let forced = try await adapter.refreshCredentialsIfNeeded(for: refreshed, isActive: false, force: true, now: Self.now)
        try await assertRotatedIntoVault(
            keychain, account: expiredAccount, refreshed: forced,
            accessToken: "SYNTHETIC_CLI_REFRESHED_ACCESS_2", expiresAt: Self.now.addingTimeInterval(7200)
        )
        try await assertIsolatedAgyCall(
            on: runner, callIndex: 1, fakeAgy: fakeAgy, sandboxRoot: root, sandboxHome: env.homeDirectory,
            stagedAccessToken: "SYNTHETIC_CLI_REFRESHED_ACCESS"
        )
        #expect(snapshotRegularFiles(under: env.homeDirectory) == liveBefore)
        #expect((await runner.recordedAgyCalls()).count == 2)
        #expect((await runner.recordedNonAgyRequests()).isEmpty)
        #expect((await transport.requests()).isEmpty)
    }

    @Test("Active external-user account: the isolated agy CLI refresh is synced forward to the live ~/.gemini login and shared Keychain entry")
    func activeExpiredTokenRefreshSyncsLiveLogin() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let fakeAgy = try makeFakeAgyExecutable(homeDirectory: env.homeDirectory)
        _ = try seedStaleExternalUserLiveLogin(environment: env, email: Self.email, now: Self.now)

        let keychain = InMemoryKeychainStore()
        let transport = MockHTTPTransport { _, _ in HTTPResponse(statusCode: 500) }
        let runner = MockAgyCLIRefreshSubprocessRunner(referenceNow: Self.now)
        let adapter = makeExternalUserAdapter(environment: env, keychain: keychain, transport: transport, subprocessRunner: runner) { Self.now }

        let activeAccount = makeExternalUserAccount("agy-cli-active", email: Self.email, expiresAt: Self.now.addingTimeInterval(-30))
        try await seedExternalUserVault(keychain, account: activeAccount, accessToken: "SYNTHETIC_VAULT_EXPIRED_ACTIVE_ACCESS", expiresAt: Self.now.addingTimeInterval(-30))

        let refreshedActive = try await adapter.refreshCredentialsIfNeeded(for: activeAccount, isActive: true, force: false, now: Self.now)
        try await assertRotatedIntoVault(
            keychain, account: activeAccount, refreshed: refreshedActive,
            accessToken: "SYNTHETIC_CLI_REFRESHED_ACCESS", expiresAt: Self.now.addingTimeInterval(3600)
        )
        try await assertIsolatedAgyCall(
            on: runner, callIndex: 0, fakeAgy: fakeAgy, sandboxRoot: root, sandboxHome: env.homeDirectory,
            stagedAccessToken: "SYNTHETIC_VAULT_EXPIRED_ACTIVE_ACCESS"
        )

        // Live login brought forward to the rotated token; google_accounts.json keeps pointing at the same account.
        let liveTokenRoot = try #require((try? JSONSerialization.jsonObject(with: Data(contentsOf: env.agyOAuthTokenURL))) as? [String: Any])
        let liveToken = try #require(liveTokenRoot["token"] as? [String: Any])
        #expect(liveToken["access_token"] as? String == "SYNTHETIC_CLI_REFRESHED_ACCESS")
        #expect(liveTokenRoot["id_token_email"] as? String == Self.email)
        let liveAccounts = try #require((try? JSONSerialization.jsonObject(with: Data(contentsOf: env.googleAccountsURL))) as? [String: Any])
        #expect(liveAccounts["active"] as? String == Self.email)
        #expect(FileManager.default.fileExists(atPath: env.oauthCredsURL.path))
        #expect(FileManager.default.fileExists(atPath: env.jetskiStandaloneOAuthTokenURL.path))

        // Shared Keychain entry rewritten with -A via /usr/bin/security -i; no decrypting find-generic-password read.
        let securityCommands = (await runner.recordedNonAgyRequests()).map {
            String(decoding: $0.stdinData ?? Data(), as: UTF8.self)
        }
        #expect(securityCommands.contains { $0.hasPrefix("add-generic-password -A -s \"gemini\" -a \"antigravity\"") })
        #expect(!securityCommands.contains { $0.contains("find-generic-password") })
        let nonAgyRequests = await runner.recordedNonAgyRequests()
        #expect(nonAgyRequests.allSatisfy { $0.executablePath == "/usr/bin/security" && $0.arguments == ["-i"] })
        #expect((await transport.requests()).isEmpty)
    }

    @Test("Non-productive agy CLI fallback (no rotation, expired or foreign result, timeout, spawn error, missing binary) throws unsupportedOperation and leaves the vault untouched")
    func nonProductiveCLIFallbackThrowsUnsupportedOperation() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let fakeAgy = try makeFakeAgyExecutable(homeDirectory: env.homeDirectory)
        let keychain = InMemoryKeychainStore()
        let transport = MockHTTPTransport { _, _ in HTTPResponse(statusCode: 500) }
        let runner = MockAgyCLIRefreshSubprocessRunner(referenceNow: Self.now)
        let adapter = makeExternalUserAdapter(environment: env, keychain: keychain, transport: transport, subprocessRunner: runner) { Self.now }

        let cases: [(name: String, behavior: AgyCLIRefreshBehavior)] = [
            ("no refreshed token written", .writesNothing),
            ("identical access token", .identicalAccessToken),
            ("already-expired refreshed token", .alreadyExpiredToken),
            ("different account email", .differentEmail("someone-else@example.test")),
            ("subprocess timeout", .timesOut),
            ("spawn error", .throwsSpawnError),
        ]
        for (index, entry) in cases.enumerated() {
            let account = makeExternalUserAccount("agy-cli-nil-\(index)", email: Self.email, expiresAt: Self.now.addingTimeInterval(-60))
            let originalAccess = "SYNTHETIC_VAULT_NIL_ACCESS_\(index)"
            try await seedExternalUserVault(keychain, account: account, accessToken: originalAccess, expiresAt: Self.now.addingTimeInterval(-60))
            await runner.setBehavior(entry.behavior)

            do {
                _ = try await adapter.refreshCredentialsIfNeeded(for: account, isActive: false, force: true, now: Self.now)
                Issue.record("[\(entry.name)] Expected unsupportedOperation")
            } catch let error as ProviderAdapterError {
                guard case .unsupportedOperation = error else {
                    Issue.record("[\(entry.name)] Unexpected error: \(error)")
                    continue
                }
            }

            guard case let .antigravity(stored)? = try await keychain.readCredentials(slotID: account.credentialSlotID) else {
                Issue.record("[\(entry.name)] Expected untouched vault credentials")
                continue
            }
            #expect(stored.accessToken == originalAccess)
            #expect(stored.refreshToken == Self.refreshToken)
            #expect(stored.expiresAt == Self.now.addingTimeInterval(-60))
        }

        let calls = await runner.recordedAgyCalls()
        #expect(calls.count == cases.count)
        #expect(calls.allSatisfy { $0.request.executablePath == fakeAgy.path })
        #expect((await runner.recordedNonAgyRequests()).isEmpty)
        #expect((await transport.requests()).isEmpty)

        // (c) No agy binary at all. Hosts without a real agy install spawn nothing; hosts with one hand the
        // (non-productive) mock the real path instead. The observable outcome is unsupportedOperation either way.
        let bareRoot = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: bareRoot) }
        let bareKeychain = InMemoryKeychainStore()
        let bareTransport = MockHTTPTransport { _, _ in HTTPResponse(statusCode: 500) }
        let bareRunner = MockAgyCLIRefreshSubprocessRunner(referenceNow: Self.now)
        await bareRunner.setBehavior(.writesNothing)
        let bareAdapter = makeExternalUserAdapter(
            environment: .sandbox(rootDirectory: bareRoot),
            keychain: bareKeychain,
            transport: bareTransport,
            subprocessRunner: bareRunner
        ) { Self.now }
        let bareAccount = makeExternalUserAccount("agy-cli-no-binary", email: Self.email, expiresAt: Self.now.addingTimeInterval(-60))
        try await seedExternalUserVault(bareKeychain, account: bareAccount, accessToken: "SYNTHETIC_VAULT_NO_BINARY_ACCESS", expiresAt: Self.now.addingTimeInterval(-60))
        do {
            _ = try await bareAdapter.refreshCredentialsIfNeeded(for: bareAccount, isActive: false, force: true, now: Self.now)
            Issue.record("Expected unsupportedOperation when the agy CLI yields no refreshed token")
        } catch let error as ProviderAdapterError {
            guard case .unsupportedOperation = error else { Issue.record("Unexpected error: \(error)"); return }
        }
        #expect((await bareRunner.recordedAgyCalls()).count <= 1)
        #expect((await bareRunner.recordedNonAgyRequests()).isEmpty)
        #expect((await bareTransport.requests()).isEmpty)
        guard case let .antigravity(bareStored)? = try await bareKeychain.readCredentials(slotID: bareAccount.credentialSlotID) else {
            Issue.record("Expected untouched vault credentials without an agy binary")
            return
        }
        #expect(bareStored.accessToken == "SYNTHETIC_VAULT_NO_BINARY_ACCESS")
        #expect(bareStored.expiresAt == Self.now.addingTimeInterval(-60))
    }

    @Test("CLI refresh preserves a concurrently rotated vault refresh token and sweeps orphaned staging directories")
    func cliRefreshPreservesConcurrentVaultRotationAndSweepsOrphans() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        _ = try makeFakeAgyExecutable(homeDirectory: env.homeDirectory)

        let keychain = InMemoryKeychainStore()
        let transport = MockHTTPTransport { _, _ in HTTPResponse(statusCode: 500) }
        let runner = MockAgyCLIRefreshSubprocessRunner(referenceNow: Self.now)
        await runner.setBehavior(.rotatedToken(accessToken: "SYNTHETIC_CLI_STALE_GRANT_ACCESS", expiresOffsetSeconds: 3600, email: nil))

        let account = makeExternalUserAccount("agy-concurrent-rot", email: Self.email, expiresAt: Self.now.addingTimeInterval(-60))
        try await seedExternalUserVault(
            keychain,
            account: account,
            accessToken: "SYNTHETIC_OLD_ACCESS",
            expiresAt: Self.now.addingTimeInterval(-60),
            refreshToken: "SYNTHETIC_OLD_REFRESH"
        )

        let concurrentExpiry = Self.now.addingTimeInterval(7200)
        await runner.setOnDuringAgyRun {
            try? await keychain.writeCredentials(
                .antigravity(AntigravityOAuthCredentials(
                    accessToken: "SYNTHETIC_CONCURRENT_NEW_ACCESS",
                    refreshToken: "SYNTHETIC_CONCURRENT_NEW_REFRESH",
                    expiresAt: concurrentExpiry,
                    oauthClientKey: "antigravity_enterprise"
                )),
                slotID: account.credentialSlotID
            )
        }

        let adapter = makeExternalUserAdapter(environment: env, keychain: keychain, transport: transport, subprocessRunner: runner) { Self.now }
        let refreshed = try await adapter.refreshCredentialsIfNeeded(for: account, isActive: false, force: true, now: Self.now)
        #expect(refreshed.tokenExpiresAt == concurrentExpiry)
        guard case let .antigravity(stored)? = try await keychain.readCredentials(slotID: account.credentialSlotID) else {
            Issue.record("Expected concurrently updated credentials to remain in vault")
            return
        }
        #expect(stored.refreshToken == "SYNTHETIC_CONCURRENT_NEW_REFRESH")
        #expect(stored.accessToken == "SYNTHETIC_CONCURRENT_NEW_ACCESS")

        // Stage a simulated crash-leftover directory under TMPDIR/turna-agy-refresh-probes and verify sweep scrubs & removes it.
        let orphanDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("turna-agy-refresh-probes", isDirectory: true)
            .appendingPathComponent("turna-agy-refresh-orphan-\(UUID().uuidString.lowercased())", isDirectory: true)
        let orphanTokenURL = orphanDir.appendingPathComponent("antigravity-oauth-token", isDirectory: false)
        try FileManager.default.createDirectory(at: orphanDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data("SYNTHETIC_ORPHAN_SECRET".utf8).write(to: orphanTokenURL)
        #expect(FileManager.default.fileExists(atPath: orphanTokenURL.path))

        let swept = await adapter.sweepOrphanRefreshDirectories(olderThanSeconds: 0)
        #expect(swept >= 1)
        #expect(!FileManager.default.fileExists(atPath: orphanDir.path))
    }

    @Test("Custom OAuth client oauthClientMismatch on an enterprise account falls back to isolated agy CLI refresh before quarantining")
    func customOAuthClientMismatchFallsBackToIsolatedAgyCLIRefresh() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let fakeAgy = try makeFakeAgyExecutable(homeDirectory: env.homeDirectory)
        let keychain = InMemoryKeychainStore()
        let mismatchTransport = MockHTTPTransport { _, _ in
            HTTPResponse(
                statusCode: 400,
                body: Data(#"{"error":"unauthorized_client","error_description":"Custom client does not match agy CLI token"}"#.utf8)
            )
        }
        let runner = MockAgyCLIRefreshSubprocessRunner(referenceNow: Self.now)
        await runner.setBehavior(.rotatedToken(accessToken: "SYNTHETIC_CLI_RESCUED_ACCESS", expiresOffsetSeconds: 3600, email: nil))

        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: keychain,
            httpTransport: mismatchTransport,
            oauthClientProvider: makeSyntheticClientProvider(),
            subprocessRunner: runner,
            logger: TurnaLogger(logFileURL: nil),
            clock: { Self.now }
        )

        let account = makeExternalUserAccount("agy-custom-mismatch", email: Self.email, expiresAt: Self.now.addingTimeInterval(-60))
        try await seedExternalUserVault(
            keychain,
            account: account,
            accessToken: "SYNTHETIC_EXPIRED_AGY_TOKEN",
            expiresAt: Self.now.addingTimeInterval(-60)
        )

        let refreshed = try await adapter.refreshCredentialsIfNeeded(for: account, isActive: false, force: false, now: Self.now)
        try await assertRotatedIntoVault(
            keychain,
            account: account,
            refreshed: refreshed,
            accessToken: "SYNTHETIC_CLI_RESCUED_ACCESS",
            expiresAt: Self.now.addingTimeInterval(3600)
        )
        try await assertIsolatedAgyCall(
            on: runner,
            callIndex: 0,
            fakeAgy: fakeAgy,
            sandboxRoot: root,
            sandboxHome: env.homeDirectory,
            stagedAccessToken: "SYNTHETIC_EXPIRED_AGY_TOKEN"
        )
        #expect((await mismatchTransport.requests()).count == 1)
    }

    @Test("authorizeAccountInteractive falls back to isolated agy login with file token storage, surfaces observed Google auth URL once, extracts credentials, and leaves real HOME untouched")
    func authorizeAccountInteractiveFallsBackToIsolatedAgyLogin() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AntigravityEnvironment.sandbox(rootDirectory: root)
        let fakeAgy = try makeFakeAgyExecutable(homeDirectory: env.homeDirectory)
        let seededLiveToken = try seedStaleExternalUserLiveLogin(environment: env, email: Self.email, now: Self.now)
        let liveBefore = snapshotRegularFiles(under: env.homeDirectory)

        let loginEmail = "new-login@example.test"
        let loginSub = "sub-new-login-001"
        let loginName = "New Login User"
        let loginJWT = try makeSignedTestJWT(email: loginEmail, sub: loginSub, name: loginName)
        let loginExpiry = Self.now.addingTimeInterval(3_600)
        let tokenPayload = try jsonData([
            "token": [
                "access_token": "SYNTHETIC_LOGIN_ACCESS_1",
                "refresh_token": "SYNTHETIC_LOGIN_REFRESH_1",
                "token_type": "Bearer",
                "expiry": loginExpiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                "expires_in": 3600,
            ],
            "auth_method": "consumer",
            "id_token_email": loginEmail,
            "id_token": loginJWT,
        ])

        let expectedObservedURL = "https://accounts.google.com/o/oauth2/v2/auth?client_id=SYNTHETIC_CLI_CLIENT&state=SYNTHETIC_STATE_123"
        let loginRunner = MockAgyCLILoginSubprocessRunner(
            mode: .success(
                chunks: [
                    Data("Opening browser to authenticate:\nhttps://accounts.google.com/o/oauth2/v2/auth?client_id=SYNTHETIC_CLI_CLIENT".utf8),
                    Data("&state=SYNTHETIC_STATE_123.\nWaiting for browser sign-in...\nhttps://accounts.google.com/second-should-be-ignored\n".utf8),
                ],
                tokenRelativePath: ".gemini/antigravity-cli/antigravity-oauth-token",
                tokenPayload: tokenPayload
            )
        )
        let zeroHTTPTransport = MockHTTPTransport { _, _ in
            HTTPResponse(statusCode: 500, body: Data("should not hit network when JWT has email and sub".utf8))
        }

        let adapter = AntigravityAdapter(
            environment: env,
            keychainStore: InMemoryKeychainStore(),
            httpTransport: zeroHTTPTransport,
            oauthClientProvider: InMemoryAntigravityOAuthClientProvider(),
            subprocessRunner: loginRunner,
            logger: TurnaLogger(logFileURL: nil),
            clock: { Self.now }
        )

        #expect(await adapter.canAuthorizeViaLocalAgyCLI())

        let authURLBox = URLCaptureBox()
        let observedURLBox = URLCaptureBox()

        let result = try await adapter.authorizeAccountInteractive(
            clientKey: .enterprise,
            timeoutSeconds: 120,
            onAuthorizationURL: { url in
                await authURLBox.append(url)
            },
            onObservedBrowserURL: { url in
                await observedURLBox.append(url)
            }
        )

        #expect(result.clientKey == .enterprise)
        #expect(result.credentials.accessToken == "SYNTHETIC_LOGIN_ACCESS_1")
        #expect(result.credentials.refreshToken == "SYNTHETIC_LOGIN_REFRESH_1")
        #expect(result.credentials.oauthClientKey == AntigravityOAuthClientKey.enterprise.rawValue)
        #expect(result.userInfo.email == loginEmail)
        #expect(result.userInfo.id == loginSub)
        #expect(result.userInfo.name == loginName)

        // onAuthorizationURL MUST NOT be called (agy login opens the browser itself),
        // while onObservedBrowserURL MUST be called exactly once with the cleaned first Google URL.
        #expect((await authURLBox.all()).isEmpty)
        let observedURLs = await observedURLBox.all()
        #expect(observedURLs.count == 1)
        #expect(observedURLs.first?.absoluteString == expectedObservedURL)

        // Verify isolated subprocess environment and staging cleanup.
        let calls = await loginRunner.recordedCalls()
        let call = try #require(calls.first)
        #expect(calls.count == 1)
        #expect(call.request.executablePath == fakeAgy.path)
        #expect(call.request.arguments == ["login"])
        #expect(call.request.timeoutSeconds == 120)
        #expect(call.isolatedHomeExistedDuringCall)

        let isolatedHomePath = try #require(call.request.environment?["HOME"])
        let isolatedHomeURL = URL(fileURLWithPath: isolatedHomePath, isDirectory: true)
        #expect(isolatedHomeURL.lastPathComponent.hasPrefix("turna-agy-login-"))
        #expect(isolatedHomeURL.path != env.homeDirectory.path)
        #expect(isolatedHomeURL.path != FileManager.default.homeDirectoryForCurrentUser.path)
        #expect(!isolatedHomeURL.path.hasPrefix(root.path))
        #expect(call.request.workingDirectoryPath == isolatedHomePath)
        #expect(call.request.environment?["XDG_CONFIG_HOME"] == isolatedHomeURL.appendingPathComponent(".config", isDirectory: true).path)
        #expect(call.request.environment?["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] == "1")
        #expect(call.request.environment?["AGY_UNIFIED_LOGIN"] == "0")
        #expect(!FileManager.default.fileExists(atPath: isolatedHomePath))

        // Real sandbox homeDirectory and seeded live login remain completely untouched.
        #expect(snapshotRegularFiles(under: env.homeDirectory) == liveBefore)
        #expect(try Data(contentsOf: env.agyOAuthTokenURL) == seededLiveToken)
        #expect((await zeroHTTPTransport.requests()).isEmpty)

        // Fallback: token in oauth_creds.json without id_token resolves userInfo via Google userinfo endpoint.
        let oauthCredsOnlyPayload = try jsonData([
            "access_token": "SYNTHETIC_OAUTH_CREDS_ACCESS",
            "refresh_token": "SYNTHETIC_OAUTH_CREDS_REFRESH",
            "token_type": "Bearer",
            "expiry_date": Int64(loginExpiry.timeIntervalSince1970 * 1_000),
        ])
        await loginRunner.setMode(
            .success(
                chunks: [],
                tokenRelativePath: ".gemini/oauth_creds.json",
                tokenPayload: oauthCredsOnlyPayload
            )
        )
        let userInfoTransport = MockHTTPTransport { request, _ in
            if request.url == AntigravityProtocolConstants.googleUserInfoEndpoint {
                #expect(request.headers["Authorization"] == "Bearer SYNTHETIC_OAUTH_CREDS_ACCESS")
                return HTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"id":"sub-userinfo-fallback","email":"fallback-user@example.test","name":"Fallback User","verified_email":true}"#.utf8)
                )
            }
            return HTTPResponse(statusCode: 500)
        }
        let fallbackAdapter = AntigravityAdapter(
            environment: env,
            keychainStore: InMemoryKeychainStore(),
            httpTransport: userInfoTransport,
            oauthClientProvider: InMemoryAntigravityOAuthClientProvider(),
            subprocessRunner: loginRunner,
            logger: TurnaLogger(logFileURL: nil),
            clock: { Self.now }
        )
        let fallbackResult = try await fallbackAdapter.authorizeAccountInteractive(
            clientKey: .enterprise,
            timeoutSeconds: 60,
            onAuthorizationURL: { _ in }
        )
        #expect(fallbackResult.credentials.accessToken == "SYNTHETIC_OAUTH_CREDS_ACCESS")
        #expect(fallbackResult.credentials.oauthClientKey == AntigravityOAuthClientKey.enterprise.rawValue)
        #expect(fallbackResult.userInfo.email == "fallback-user@example.test")
        #expect(fallbackResult.userInfo.id == "sub-userinfo-fallback")
        #expect(fallbackResult.userInfo.name == "Fallback User")

        // Direct fetchUserInfo helper forwards through OAuth helper.
        let directUserInfo = try await fallbackAdapter.fetchUserInfo(accessToken: "SYNTHETIC_OAUTH_CREDS_ACCESS")
        #expect(directUserInfo.email == "fallback-user@example.test")

        // Timeout maps to AntigravityOAuthError.loopbackTimedOut.
        await loginRunner.setMode(.timedOut)
        do {
            _ = try await fallbackAdapter.authorizeAccountInteractive(
                clientKey: .enterprise,
                timeoutSeconds: 45,
                onAuthorizationURL: { _ in }
            )
            Issue.record("Expected loopbackTimedOut on agy login timeout")
        } catch let error as AntigravityOAuthError {
            #expect(error == .loopbackTimedOut(timeoutSeconds: 45))
        }

        // Non-zero exit maps to redacted tokenExchangeFailed without leaking synthetic email/token.
        await loginRunner.setMode(.failed(exitCode: 3, stderr: "Login failed for leaked-user@example.test with ya29.SYNTHETIC_LEAK_TOKEN"))
        do {
            _ = try await fallbackAdapter.authorizeAccountInteractive(
                clientKey: .enterprise,
                timeoutSeconds: 45,
                onAuthorizationURL: { _ in }
            )
            Issue.record("Expected tokenExchangeFailed on non-zero agy login exit")
        } catch let error as AntigravityOAuthError {
            guard case let .tokenExchangeFailed(statusCode, _, message) = error else {
                Issue.record("Unexpected AntigravityOAuthError: \(error)")
                return
            }
            #expect(statusCode == 3)
            #expect(!message.contains("leaked-user@example.test"))
            #expect(!message.contains("SYNTHETIC_LEAK_TOKEN"))
        }

        // .gcp channel without config still throws missingClientConfig(.gcp) without launching agy login.
        do {
            _ = try await fallbackAdapter.authorizeAccountInteractive(
                clientKey: .gcp,
                timeoutSeconds: 45,
                onAuthorizationURL: { _ in }
            )
            Issue.record("Expected missingClientConfig(.gcp)")
        } catch let error as AntigravityOAuthError {
            #expect(error == .missingClientConfig(.gcp))
        }

        // Active login staging dirs (< 600s) are NOT swept by the 60s refresh sweep.
        let activeLoginDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("turna-agy-refresh-probes", isDirectory: true)
            .appendingPathComponent("turna-agy-login-active-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: activeLoginDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: activeLoginDir) }
        _ = await fallbackAdapter.sweepOrphanRefreshDirectories(
            olderThanSeconds: 60,
            wallClockNow: Date().addingTimeInterval(120)
        )
        #expect(FileManager.default.fileExists(atPath: activeLoginDir.path))
    }
}

private actor URLCaptureBox {
    private var urls: [URL] = []

    func append(_ url: URL) {
        urls.append(url)
    }

    func all() -> [URL] {
        urls
    }
}

private actor MockAgyCLILoginSubprocessRunner: SubprocessRunning {
    struct Call: Sendable {
        let request: SubprocessRequest
        let isolatedHomeExistedDuringCall: Bool
    }

    enum Mode: Sendable {
        case success(
            chunks: [Data],
            tokenRelativePath: String,
            tokenPayload: Data
        )
        case timedOut
        case failed(exitCode: Int32, stderr: String)
    }

    private var mode: Mode
    private var calls: [Call] = []

    init(mode: Mode) {
        self.mode = mode
    }

    func setMode(_ newMode: Mode) {
        mode = newMode
    }

    func recordedCalls() -> [Call] {
        calls
    }

    func run(_ request: SubprocessRequest) async throws -> SubprocessResult {
        try await run(request, onOutputChunk: nil)
    }

    func run(
        _ request: SubprocessRequest,
        onOutputChunk: (@Sendable (Data) -> Void)?
    ) async throws -> SubprocessResult {
        let homePath = request.environment?["HOME"] ?? ""
        let existed = !homePath.isEmpty && FileManager.default.fileExists(atPath: homePath)
        calls.append(Call(request: request, isolatedHomeExistedDuringCall: existed))

        switch mode {
        case let .success(chunks, tokenRelativePath, tokenPayload):
            for chunk in chunks {
                onOutputChunk?(chunk)
            }
            guard !homePath.isEmpty else {
                return SubprocessResult(exitCode: 2, stderr: Data("missing HOME".utf8))
            }
            let targetURL = URL(fileURLWithPath: homePath, isDirectory: true)
                .appendingPathComponent(tokenRelativePath, isDirectory: false)
            try FileManager.default.createDirectory(
                at: targetURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try tokenPayload.write(to: targetURL)
            let combined = chunks.reduce(into: Data()) { $0.append($1) }
            return SubprocessResult(exitCode: 0, stdout: combined)

        case .timedOut:
            return SubprocessResult(exitCode: -1, timedOut: true)

        case let .failed(exitCode, stderr):
            return SubprocessResult(exitCode: exitCode, stderr: Data(stderr.utf8))
        }
    }
}

@Suite("AntigravityAdapter Cloud Code HTTP 403 detail and captive-portal regressions")
struct AntigravityCloudCodeForbiddenAndCaptivePortalTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeAdapter(root: URL, keychain: InMemoryKeychainStore, transport: MockHTTPTransport) -> AntigravityAdapter {
        AntigravityAdapter(
            environment: .sandbox(rootDirectory: root),
            keychainStore: keychain,
            httpTransport: transport,
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { Self.now }
        )
    }

    private func fetchQuotaExpectingError(_ adapter: AntigravityAdapter, account: AccountProfile) async -> ProviderAdapterError? {
        do {
            _ = try await adapter.fetchQuota(for: account)
            return nil
        } catch let error as ProviderAdapterError {
            return error
        } catch {
            Issue.record("Unexpected non-ProviderAdapterError: \(error)")
            return nil
        }
    }

    @Test("loadCodeAssist generic HTTP 403 surfaces the redacted Google RPC status/reason without leaking tokens or emails")
    func loadCodeAssistForbiddenDetailIsRedacted() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let keychain = InMemoryKeychainStore()
        let account = makeProfile(id: "agy-403-detail", email: "403-detail@example.test", clientKey: .enterprise, expiresAt: Self.now.addingTimeInterval(3600))
        try await keychain.writeCredentials(
            .antigravity(AntigravityOAuthCredentials(
                accessToken: "SYNTHETIC_403_DETAIL_ACCESS",
                refreshToken: "SYNTHETIC_403_DETAIL_REFRESH",
                expiresAt: Self.now.addingTimeInterval(3600),
                oauthClientKey: "antigravity_enterprise"
            )),
            slotID: account.credentialSlotID
        )

        func makeForbiddenAdapter(_ body: String) -> (adapter: AntigravityAdapter, transport: MockHTTPTransport) {
            let transport = MockHTTPTransport { _, _ in
                HTTPResponse(statusCode: 403, body: Data(body.utf8))
            }
            return (makeAdapter(root: root, keychain: keychain, transport: transport), transport)
        }

        // 1. Google RPC error with `status` + `details[].reason`; the message carries a synthetic email and Google token.
        let rpcBody = #"{"error":{"code":403,"message":"Request by SYNTHETIC_OPERATOR@example.test with credential ya29.SYNTHETIC_BEARER_TOKEN_403 was denied.","status":"PERMISSION_DENIED","details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"ACCESS_TO_RESOURCE_SUSPENDED","domain":"googleapis.com","metadata":{"consumer":"projects/synthetic-project"}}]}}"#
        let (rpcAdapter, rpcTransport) = makeForbiddenAdapter(rpcBody)
        let rpcError = await fetchQuotaExpectingError(rpcAdapter, account: account)
        guard case let .invalidResponse(message)? = rpcError else {
            Issue.record("Expected .invalidResponse carrying the redacted 403 detail, got \(String(describing: rpcError))")
            return
        }
        #expect(message.contains("HTTP 403 Forbidden"))
        #expect(message.contains("PERMISSION_DENIED"))
        #expect(message.contains("ACCESS_TO_RESOURCE_SUSPENDED"))
        #expect(message.contains("<redacted-email>"))
        #expect(message.contains("<redacted-token>"))
        for leaked in ["SYNTHETIC_OPERATOR@example.test", "ya29.SYNTHETIC_BEARER_TOKEN_403", "SYNTHETIC_BEARER_TOKEN_403"] {
            let localizedDesc: String = rpcError?.localizedDescription ?? ""
            #expect(!message.contains(leaked))
            #expect(!localizedDesc.contains(leaked))
            #expect(!String(describing: rpcError).contains(leaked))
        }
        // 401/403 are never replayed across the fallback endpoints.
        let rpcRequests = await rpcTransport.requests()
        #expect(rpcRequests.count == 1)
        #expect(rpcRequests.first?.url.path == AntigravityProtocolConstants.loadCodeAssistPath)

        // 2. `status` and `details[].reason` that differ only by case are reported once.
        let (dedupAdapter, _) = makeForbiddenAdapter(#"{"error":{"status":"PERMISSION_DENIED","message":"denied","details":[{"reason":"permission_denied"}]}}"#)
        let dedupError = await fetchQuotaExpectingError(dedupAdapter, account: account)
        guard case let .invalidResponse(dedupMessage)? = dedupError else {
            Issue.record("Expected .invalidResponse for the case-insensitive duplicate reason, got \(String(describing: dedupError))")
            return
        }
        #expect(dedupMessage == "Cloud Code returned HTTP 403 Forbidden (PERMISSION_DENIED: denied).")

        // 3. Long multi-line messages are whitespace-collapsed and truncated.
        let longSentence = String(repeating: "SYNTHETICDeniedRegionDetail ", count: 8) + "TAIL_MARKER_MUST_BE_TRUNCATED"
        let (longAdapter, _) = makeForbiddenAdapter(#"{"error":{"status":"PERMISSION_DENIED","message":"\#(longSentence)\n\tsecond line","details":[]}}"#)
        let longError = await fetchQuotaExpectingError(longAdapter, account: account)
        guard case let .invalidResponse(longMessage)? = longError else {
            Issue.record("Expected .invalidResponse for the long message, got \(String(describing: longError))")
            return
        }
        #expect(longMessage.hasPrefix("Cloud Code returned HTTP 403 Forbidden (PERMISSION_DENIED: "))
        #expect(longMessage.hasSuffix("...)."))
        #expect(!longMessage.contains("TAIL_MARKER"))
        #expect(!longMessage.contains("\n") && !longMessage.contains("\t"))
        let longDetailText = String(longMessage.dropFirst("Cloud Code returned HTTP 403 Forbidden (".count).dropLast(").".count))
        #expect(longDetailText.count <= "PERMISSION_DENIED: ".count + 140)

        // 4. Non-JSON bodies and JSON without an `error` object fall back to the bare Forbidden message.
        for plainBody in ["forbidden", #"{"error":"forbidden"}"#] {
            let (plainAdapter, _) = makeForbiddenAdapter(plainBody)
            let plainError = await fetchQuotaExpectingError(plainAdapter, account: account)
            guard case let .invalidResponse(plainMessage)? = plainError else {
                Issue.record("Expected .invalidResponse for body \(plainBody), got \(String(describing: plainError))")
                continue
            }
            #expect(plainMessage == "Cloud Code returned HTTP 403 Forbidden.")
        }
    }

    @Test("fetchAvailableModels non-quarantinable HTTP 403 with a successful retrieveUserQuotaSummary degrades to a summary-only snapshot carrying partialError")
    func modelsForbiddenWithAuthoritativeSummaryDegradesToSummaryOnly() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let keychain = InMemoryKeychainStore()
        let account = makeProfile(id: "agy-models-403", email: "models-403@example.test", clientKey: .enterprise, expiresAt: Self.now.addingTimeInterval(3600))
        try await keychain.writeCredentials(
            .antigravity(AntigravityOAuthCredentials(
                accessToken: "SYNTHETIC_MODELS_403_ACCESS",
                refreshToken: "SYNTHETIC_MODELS_403_REFRESH",
                expiresAt: Self.now.addingTimeInterval(3600),
                oauthClientKey: "antigravity_enterprise"
            )),
            slotID: account.credentialSlotID
        )

        let summaryBody = #"{"response":{"summary":{"groups":[{"displayName":"Gemini Group","buckets":[{"bucketId":"gemini-5h","displayName":"Gemini 5h","window":"5h","remaining":{"remainingFraction":0.82},"resetTime":"2026-12-06T14:00:00Z"}]}],"buckets":[{"bucketId":"gemini-7d","displayName":"Gemini Weekly","window":"7d","remainingFraction":0.15,"resetTime":"2026-12-12T00:00:00Z"}]}}}"#

        func makeTransport(summary: String, modelsBody: String) -> MockHTTPTransport {
            MockHTTPTransport { request, _ in
                if request.url.path.contains("loadCodeAssist") {
                    return HTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-models-403","currentTier":{"id":"g1-pro-tier","name":"Pro"}}"#.utf8))
                }
                if request.url.path.contains("retrieveUserQuotaSummary") {
                    return HTTPResponse(statusCode: 200, body: Data(summary.utf8))
                }
                if request.url.path.contains("fetchAvailableModels") {
                    return HTTPResponse(statusCode: 403, body: Data(modelsBody.utf8))
                }
                return HTTPResponse(statusCode: 500)
            }
        }

        // (b) Non-quarantinable 403 on fetchAvailableModels + authoritative summary => summary-only snapshot, not a failure.
        let degradedTransport = makeTransport(
            summary: summaryBody,
            modelsBody: #"{"error":{"code":403,"message":"SYNTHETIC_MODELS_DENIED","status":"PERMISSION_DENIED"}}"#
        )
        let degradedAdapter = makeAdapter(root: root, keychain: keychain, transport: degradedTransport)
        let snapshot = try await degradedAdapter.fetchQuota(for: account)
        #expect(snapshot.accountID == account.id)
        #expect(snapshot.source == .cloudcodeSummary)
        #expect(snapshot.partialError == "Cloud Code returned HTTP 403 Forbidden (PERMISSION_DENIED: SYNTHETIC_MODELS_DENIED).")
        #expect(Set(snapshot.modelBuckets.map(\.bucketID)) == ["gemini-5h", "gemini-7d"])
        #expect(abs(snapshot.primaryWindow.remainingFraction - 0.82) < 1e-6)
        #expect(snapshot.primaryWindow.windowSeconds == 18_000)
        #expect(abs((snapshot.secondaryWindow?.remainingFraction ?? 1.0) - 0.15) < 1e-6)
        #expect(snapshot.secondaryWindow?.windowSeconds == 604_800)
        #expect(snapshot.poolQuotas.map(\.kind) == [.gemini])
        #expect(snapshot.poolQuotas.first?.memberModels.isEmpty == true)
        #expect(snapshot.tier == .pro)
        let degradedPaths = await degradedTransport.requests().map(\.url.path)
        #expect(degradedPaths.filter { $0.contains("loadCodeAssist") }.count == 1)
        #expect(degradedPaths.filter { $0.contains("retrieveUserQuotaSummary") }.count == 1)
        #expect(degradedPaths.filter { $0.contains("fetchAvailableModels") }.count == 1)

        // Contrast 1: a quarantinable 403 on fetchAvailableModels still quarantines despite the successful summary.
        let suspendedTransport = makeTransport(
            summary: summaryBody,
            modelsBody: #"{"error":{"status":"PERMISSION_DENIED","message":"Account rejected due to tos_violation"}}"#
        )
        let suspendedError = await fetchQuotaExpectingError(makeAdapter(root: root, keychain: keychain, transport: suspendedTransport), account: account)
        guard case let .quarantinable(suspendedReason, _)? = suspendedError else {
            Issue.record("Expected .quarantinable(.accountSuspended), got \(String(describing: suspendedError))")
            return
        }
        #expect(suspendedReason == .accountSuspended)

        // Contrast 2: without an authoritative summary there is nothing to degrade to, so the 403 still fails.
        let emptySummaryTransport = makeTransport(
            summary: "{}",
            modelsBody: #"{"error":{"status":"PERMISSION_DENIED","message":"SYNTHETIC_MODELS_DENIED"}}"#
        )
        let emptySummaryError = await fetchQuotaExpectingError(makeAdapter(root: root, keychain: keychain, transport: emptySummaryTransport), account: account)
        guard case let .invalidResponse(emptySummaryMessage)? = emptySummaryError else {
            Issue.record("Expected .invalidResponse without an authoritative summary, got \(String(describing: emptySummaryError))")
            return
        }
        #expect(emptySummaryMessage.contains("HTTP 403 Forbidden") && emptySummaryMessage.contains("SYNTHETIC_MODELS_DENIED"))
    }

    @Test("Captive-portal 200 text/html on Cloud Code or the Google token endpoint throws transientNetwork instead of invalidResponse and bypasses the cached-project fallback")
    func captivePortalHTMLMapsToTransientNetwork() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let keychain = InMemoryKeychainStore()
        let account = AccountProfile(
            id: AccountID("agy-captive"),
            provider: .antigravity,
            label: "captive@example.test",
            email: "captive@example.test",
            oauthClientKey: .enterprise,
            importSource: .liveDetected,
            tokenExpiresAt: Self.now.addingTimeInterval(3600),
            cloudCompanionProjectID: "proj-persisted",
            profileFetchedAt: Self.now.addingTimeInterval(-60)
        )
        try await keychain.writeCredentials(
            .antigravity(AntigravityOAuthCredentials(
                accessToken: "SYNTHETIC_CAPTIVE_ACCESS",
                refreshToken: "SYNTHETIC_CAPTIVE_REFRESH",
                expiresAt: Self.now.addingTimeInterval(3600),
                oauthClientKey: "antigravity_enterprise"
            )),
            slotID: account.credentialSlotID
        )

        let html = "<!DOCTYPE html><html><head><title>Captive Portal</title></head><body>Sign in to the network.</body></html>"
        let variants: [(name: String, response: HTTPResponse)] = [
            ("text/html Content-Type", HTTPResponse(statusCode: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(html.utf8))),
            ("no Content-Type, sniffed body", HTTPResponse(statusCode: 200, body: Data(html.utf8))),
            ("BOM + leading whitespace before <!doctype html>", HTTPResponse(statusCode: 200, body: Data("\u{FEFF}  \n<!DOCTYPE html><html></html>".utf8))),
            ("<html without doctype", HTTPResponse(statusCode: 200, body: Data("<html><body>Captive Portal</body></html>".utf8))),
        ]
        for variant in variants {
            let transport = MockHTTPTransport { _, _ in variant.response }
            let adapter = makeAdapter(root: root, keychain: keychain, transport: transport)
            let error = await fetchQuotaExpectingError(adapter, account: account)
            guard case let .transientNetwork(message)? = error else {
                Issue.record("[\(variant.name)] Expected .transientNetwork, got \(String(describing: error))")
                continue
            }
            #expect(message.contains("HTML"))
            #expect(message.contains("captive portal"))
            // A 2xx HTML page is never replayed across fallback endpoints and never served from the cached project.
            let requests = await transport.requests()
            #expect(requests.count == 1)
            #expect(requests.first?.url.path == AntigravityProtocolConstants.loadCodeAssistPath)
        }

        // Google token endpoint behind the same captive portal: the refresh surfaces transientNetwork as well.
        let expiredAccount = makeProfile(id: "agy-captive-refresh", email: "captive-refresh@example.test", clientKey: .enterprise, expiresAt: Self.now.addingTimeInterval(-60))
        try await keychain.writeCredentials(
            .antigravity(AntigravityOAuthCredentials(
                accessToken: "SYNTHETIC_CAPTIVE_EXPIRED_ACCESS",
                refreshToken: "SYNTHETIC_CAPTIVE_REFRESH",
                expiresAt: Self.now.addingTimeInterval(-60),
                oauthClientKey: "antigravity_enterprise"
            )),
            slotID: expiredAccount.credentialSlotID
        )
        let refreshTransport = MockHTTPTransport { request, _ in
            #expect(request.url == AntigravityProtocolConstants.googleTokenEndpoint)
            return HTTPResponse(statusCode: 200, headers: ["Content-Type": "text/html"], body: Data(html.utf8))
        }
        let refreshAdapter = makeAdapter(root: root, keychain: keychain, transport: refreshTransport)
        do {
            _ = try await refreshAdapter.refreshCredentialsIfNeeded(for: expiredAccount, isActive: false, force: true, now: Self.now)
            Issue.record("Expected transientNetwork for a captive-portal token endpoint")
        } catch let error as ProviderAdapterError {
            guard case let .transientNetwork(message) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(message.contains("captive portal"))
        }
        #expect((await refreshTransport.requests()).count == 1)
        // The expired vault token was not replaced by the HTML response.
        guard case let .antigravity(storedAfterRefresh)? = try await keychain.readCredentials(slotID: expiredAccount.credentialSlotID) else {
            Issue.record("Expected the vault credential to survive the captive-portal refresh")
            return
        }
        #expect(storedAfterRefresh.accessToken == "SYNTHETIC_CAPTIVE_EXPIRED_ACCESS")
        #expect(storedAfterRefresh.expiresAt == Self.now.addingTimeInterval(-60))
    }
}

@Suite("AntigravityAdapter loadCodeAssist tier self-heal and stale-project fallback")
struct AntigravityLoadCodeAssistSelfHealTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let syntheticValidationURL =
        "https://accounts.google.com/v3/signin/continue?flowName=GlifWebSignIn&authuser"

    private func makeAdapter(
        root: URL,
        keychain: InMemoryKeychainStore,
        transport: MockHTTPTransport
    ) -> AntigravityAdapter {
        AntigravityAdapter(
            environment: .sandbox(rootDirectory: root),
            keychainStore: keychain,
            httpTransport: transport,
            oauthClientProvider: makeSyntheticClientProvider(),
            logger: TurnaLogger(logFileURL: nil),
            clock: { Self.now }
        )
    }

    private func makeDowngradedUltraAccount(
        id: String,
        email: String = "dev@example.com",
        projectID: String? = "test-project-id"
    ) -> AccountProfile {
        AccountProfile(
            id: AccountID(id),
            provider: .antigravity,
            label: email,
            email: email,
            plan: "ULTRA",
            subscriptionTier: .ultra,
            rawTier: "g1-ultra-tier",
            oauthClientKey: .enterprise,
            importSource: .liveDetected,
            tokenExpiresAt: Self.now.addingTimeInterval(3600),
            cloudCompanionProjectID: projectID,
            profileFetchedAt: Self.now.addingTimeInterval(-300)
        )
    }

    private func seedCredentials(
        in keychain: InMemoryKeychainStore,
        for account: AccountProfile,
        accessToken: String
    ) async throws {
        try await keychain.writeCredentials(
            .antigravity(AntigravityOAuthCredentials(
                accessToken: accessToken,
                refreshToken: "SYNTHETIC_REFRESH_TOKEN",
                expiresAt: Self.now.addingTimeInterval(3600),
                oauthClientKey: "antigravity_enterprise"
            )),
            slotID: account.credentialSlotID
        )
    }

    @Test("Downgraded Ultra -> Free account with usable currentTier/allowedTiers and ineligibleTiers validationUrl succeeds and heals tier to .free")
    func downgradedUltraToFreeWithIneligibleTiersSucceedsAndHealsTier() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let keychain = InMemoryKeychainStore()

        // Case A: currentTier is free-tier alongside ineligibleTiers referencing g1-ultra-tier + validationUrl.
        let currentTierAccount = makeDowngradedUltraAccount(id: "agy-ultra-to-free-current")
        try await seedCredentials(in: keychain, for: currentTierAccount, accessToken: "SYNTHETIC_DOWNGRADED_A")

        let currentTierLoadBody = try jsonData([
            "cloudaicompanionProject": "test-project-id",
            "currentTier": ["id": "free-tier", "name": "Free"],
            "allowedTiers": [
                ["id": "free-tier", "name": "Free", "isDefault": true],
            ],
            "ineligibleTiers": [
                [
                    "tier": "g1-ultra-tier",
                    "reasonCode": "VALIDATION_REQUIRED",
                    "reasonMessage": "Please verify your account to access Ultra tier.",
                    "validationUrl": Self.syntheticValidationURL,
                ],
            ],
        ])
        let transportA = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(statusCode: 200, body: currentTierLoadBody)
            }
            if request.url.path.contains("retrieveUserQuotaSummary") {
                return HTTPResponse(statusCode: 200, body: Data("{}".utf8))
            }
            return HTTPResponse(
                statusCode: 200,
                body: Data(#"{"models":{"gemini-pro":{"displayName":"Gemini Pro","quotaInfo":{"remainingFraction":0.80}}}}"#.utf8)
            )
        }
        let adapterA = makeAdapter(root: root.appendingPathComponent("a", isDirectory: true), keychain: keychain, transport: transportA)
        let snapshotA = try await adapterA.fetchQuota(for: currentTierAccount)
        #expect(snapshotA.tier == .free)
        #expect(snapshotA.rawTier == "free-tier")
        #expect(abs(snapshotA.primaryWindow.remainingFraction - 0.80) < 1e-6)

        let metadataA = await adapterA.cachedCodeAssistMetadata(for: currentTierAccount.id)
        #expect(metadataA == AntigravityCodeAssistMetadata(
            projectID: "test-project-id",
            clearedStaleProjectID: false,
            tier: .free,
            rawTier: "free-tier",
            fetchedAt: Self.now
        ))

        // Case B: currentTier omitted, only allowedTiers contains default free-tier alongside ineligibleTiers validationUrl.
        let allowedTierAccount = makeDowngradedUltraAccount(
            id: "agy-ultra-to-free-allowed",
            email: "dev-allowed@example.com",
            projectID: nil
        )
        try await seedCredentials(in: keychain, for: allowedTierAccount, accessToken: "SYNTHETIC_DOWNGRADED_B")

        let allowedTierLoadBody = try jsonData([
            "allowedTiers": [
                ["id": "free-tier", "name": "Free", "isDefault": true],
            ],
            "ineligibleTiers": [
                [
                    "tier": "g1-ultra-tier",
                    "reasonCode": "VALIDATION_REQUIRED",
                    "validationUrl": Self.syntheticValidationURL,
                ],
            ],
        ])
        let transportB = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(statusCode: 200, body: allowedTierLoadBody)
            }
            if request.url.path.contains("retrieveUserQuotaSummary") {
                return HTTPResponse(statusCode: 200, body: Data("{}".utf8))
            }
            return HTTPResponse(
                statusCode: 200,
                body: Data(#"{"models":{"gemini-flash":{"displayName":"Gemini Flash","quotaInfo":{"remainingFraction":0.90}}}}"#.utf8)
            )
        }
        let adapterB = makeAdapter(root: root.appendingPathComponent("b", isDirectory: true), keychain: keychain, transport: transportB)
        let snapshotB = try await adapterB.fetchQuota(for: allowedTierAccount)
        #expect(snapshotB.tier == .free)
        #expect(snapshotB.rawTier == "free-tier")

        let metadataB = await adapterB.cachedCodeAssistMetadata(for: allowedTierAccount.id)
        #expect(metadataB?.tier == .free)
        #expect(metadataB?.rawTier == "free-tier")
        #expect(metadataB?.projectID == nil)
        #expect(metadataB?.clearedStaleProjectID == false)
    }

    @Test("Downgraded Ultra -> Free account hitting Stage 2/3 HTTP 403 VALIDATION_REQUIRED still preserves free tier metadata and canonical plan mapping")
    func stage23ValidationRequiredPreservesUpdatedFreeTierMetadata() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let keychain = InMemoryKeychainStore()
        let account = makeDowngradedUltraAccount(id: "agy-stage23-val")
        try await seedCredentials(in: keychain, for: account, accessToken: "SYNTHETIC_DOWNGRADED_403")

        let loadBody = try jsonData([
            "cloudaicompanionProject": "test-project-id",
            "currentTier": ["id": "free-tier", "name": "Free"],
            "ineligibleTiers": [
                [
                    "tier": "g1-ultra-tier",
                    "reasonCode": "VALIDATION_REQUIRED",
                    "validationUrl": Self.syntheticValidationURL,
                ],
            ],
        ])
        let validation403Body = try jsonData([
            "error": [
                "code": 403,
                "status": "PERMISSION_DENIED",
                "message": "VALIDATION_REQUIRED: Verify your account to continue.",
                "details": [
                    [
                        "reason": "VALIDATION_REQUIRED",
                        "metadata": [
                            "validationUrl": Self.syntheticValidationURL,
                        ],
                    ],
                ],
            ],
        ])

        let transport = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(statusCode: 200, body: loadBody)
            }
            return HTTPResponse(statusCode: 403, body: validation403Body)
        }
        let adapter = makeAdapter(root: root, keychain: keychain, transport: transport)

        do {
            _ = try await adapter.fetchQuota(for: account)
            Issue.record("Expected quarantinable(.validationBlocked) from Stage 2/3 HTTP 403 VALIDATION_REQUIRED")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, message) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(reason == .validationBlocked)
            #expect(message.contains(Self.syntheticValidationURL))
        }

        let metadata = await adapter.cachedCodeAssistMetadata(for: account.id)
        #expect(metadata == AntigravityCodeAssistMetadata(
            projectID: "test-project-id",
            clearedStaleProjectID: false,
            tier: .free,
            rawTier: "free-tier",
            fetchedAt: Self.now
        ))

        #expect(AntigravityAdapter.canonicalPlanString(for: .unknown) == nil)
        #expect(AntigravityAdapter.canonicalPlanString(for: .free) == "FREE")
        #expect(AntigravityAdapter.canonicalPlanString(for: .pro) == "PRO")
        #expect(AntigravityAdapter.canonicalPlanString(for: .ultra) == "ULTRA")
        #expect(AntigravityAdapter.canonicalPlanString(for: .ultra5x) == "ULTRA_5X")
        #expect(AntigravityAdapter.canonicalPlanString(for: .ultra20x) == "ULTRA_20X")
        #expect(AntigravityAdapter.canonicalPlanString(for: .enterprise) == "ENTERPRISE")
        #expect(AntigravityAdapter.canonicalPlanString(for: .team) == "TEAM")
        #expect(AntigravityAdapter.canonicalPlanString(for: .plus) == "PLUS")
        #expect(AntigravityAdapter.canonicalPlanString(for: .go) == "GO")
        #expect(AntigravityAdapter.canonicalPlanString(for: .max5x) == "MAX_5X")
        #expect(AntigravityAdapter.canonicalPlanString(for: .max20x) == "MAX_20X")
    }

    @Test("Stale persisted cloudCompanionProjectID falls back once to empty {} payload on Stage 2/3 HTTP 400 or generic HTTP 403 and marks clearedStaleProjectID")
    func stalePersistedProjectFallsBackToEmptyObjectOn400AndGeneric403() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let keychain = InMemoryKeychainStore()
        let loadBodyWithoutProject = try jsonData([
            "currentTier": ["id": "free-tier", "name": "Free"],
        ])
        let modelsSuccessBody = Data(
            #"{"models":{"gemini-pro":{"displayName":"Gemini Pro","quotaInfo":{"remainingFraction":0.72}}}}"#.utf8
        )

        // Subcase 1: Stage 2/3 returns HTTP 400 for "stale-project", succeeds on retry with {}.
        let account400 = makeDowngradedUltraAccount(
            id: "agy-stale-400",
            email: "stale400@example.com",
            projectID: "stale-project"
        )
        try await seedCredentials(in: keychain, for: account400, accessToken: "SYNTHETIC_STALE_400")

        let transport400 = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(statusCode: 200, body: loadBodyWithoutProject)
            }
            let bodyText = String(decoding: request.body ?? Data(), as: UTF8.self)
            if bodyText.contains("stale-project") {
                return HTTPResponse(
                    statusCode: 400,
                    body: Data(#"{"error":{"status":"INVALID_ARGUMENT","message":"Invalid project"}}"#.utf8)
                )
            }
            #expect(bodyText == "{}")
            if request.url.path.contains("retrieveUserQuotaSummary") {
                return HTTPResponse(statusCode: 200, body: Data("{}".utf8))
            }
            return HTTPResponse(statusCode: 200, body: modelsSuccessBody)
        }
        let adapter400 = makeAdapter(root: root.appendingPathComponent("s400", isDirectory: true), keychain: keychain, transport: transport400)
        let snap400 = try await adapter400.fetchQuota(for: account400)
        #expect(snap400.tier == .free)
        #expect(snap400.rawTier == "free-tier")
        #expect(abs(snap400.primaryWindow.remainingFraction - 0.72) < 1e-6)

        let meta400 = await adapter400.cachedCodeAssistMetadata(for: account400.id)
        #expect(meta400 == AntigravityCodeAssistMetadata(
            projectID: nil,
            clearedStaleProjectID: true,
            tier: .free,
            rawTier: "free-tier",
            fetchedAt: Self.now
        ))
        let reqs400 = await transport400.requests()
        let emptyModelsReqs400 = reqs400.filter {
            $0.url.path.contains("fetchAvailableModels") && String(decoding: $0.body ?? Data(), as: UTF8.self) == "{}"
        }
        #expect(emptyModelsReqs400.count == 1)

        // Subcase 2: Stage 2/3 returns generic HTTP 403 for "stale-project", falls back once to {} and succeeds.
        let account403 = makeDowngradedUltraAccount(
            id: "agy-stale-403",
            email: "stale403@example.com",
            projectID: "stale-project"
        )
        try await seedCredentials(in: keychain, for: account403, accessToken: "SYNTHETIC_STALE_403")

        let transport403 = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(statusCode: 200, body: loadBodyWithoutProject)
            }
            let bodyText = String(decoding: request.body ?? Data(), as: UTF8.self)
            if bodyText.contains("stale-project") {
                return HTTPResponse(
                    statusCode: 403,
                    body: Data(#"{"error":{"code":403,"status":"PERMISSION_DENIED","message":"Caller does not have permission on project"}}"#.utf8)
                )
            }
            #expect(bodyText == "{}")
            if request.url.path.contains("retrieveUserQuotaSummary") {
                return HTTPResponse(statusCode: 200, body: Data("{}".utf8))
            }
            return HTTPResponse(statusCode: 200, body: modelsSuccessBody)
        }
        let adapter403 = makeAdapter(root: root.appendingPathComponent("s403", isDirectory: true), keychain: keychain, transport: transport403)
        let snap403 = try await adapter403.fetchQuota(for: account403)
        #expect(snap403.tier == .free)
        #expect(snap403.rawTier == "free-tier")
        #expect(abs(snap403.primaryWindow.remainingFraction - 0.72) < 1e-6)

        let meta403 = await adapter403.cachedCodeAssistMetadata(for: account403.id)
        #expect(meta403 == AntigravityCodeAssistMetadata(
            projectID: nil,
            clearedStaleProjectID: true,
            tier: .free,
            rawTier: "free-tier",
            fetchedAt: Self.now
        ))
        let reqs403 = await transport403.requests()
        let emptyModelsReqs403 = reqs403.filter {
            $0.url.path.contains("fetchAvailableModels") && String(decoding: $0.body ?? Data(), as: UTF8.self) == "{}"
        }
        let emptySummaryReqs403 = reqs403.filter {
            $0.url.path.contains("retrieveUserQuotaSummary") && String(decoding: $0.body ?? Data(), as: UTF8.self) == "{}"
        }
        #expect(emptyModelsReqs403.count == 1)
        #expect(emptySummaryReqs403.count == 1)
    }

    @Test("Review regressions: stale-project 403 VALIDATION_REQUIRED empty-project retry, summary-only stale retry, empty-models retry rejection, hasIdentifiableTier, and blocked cache network-fallback exclusion")
    func reviewRegressionsForEmptyProjectRetryTierEvidenceAndBlockedCacheFallback() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let keychain = InMemoryKeychainStore()
        let loadFreeNoProject = try jsonData([
            "currentTier": ["id": "free-tier", "name": "Free"],
        ])
        let modelsSuccessBody = Data(
            #"{"models":{"gemini-pro":{"displayName":"Gemini Pro","quotaInfo":{"remainingFraction":0.64}}}}"#.utf8
        )
        let validation403Body = try jsonData([
            "error": [
                "code": 403,
                "status": "PERMISSION_DENIED",
                "message": "VALIDATION_REQUIRED: Project requires verification.",
                "details": [
                    [
                        "reason": "VALIDATION_REQUIRED",
                        "metadata": ["validationUrl": Self.syntheticValidationURL],
                    ],
                ],
            ],
        ])

        // 1. Finding 1: 403 VALIDATION_REQUIRED caused solely by stale project recovers via {} when {} has real quota data.
        let f1Account = makeDowngradedUltraAccount(id: "agy-f1-stale-val", projectID: "stale-val-project")
        try await seedCredentials(in: keychain, for: f1Account, accessToken: "SYNTHETIC_F1")
        let f1Transport = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(statusCode: 200, body: loadFreeNoProject)
            }
            let bodyText = String(decoding: request.body ?? Data(), as: UTF8.self)
            if bodyText.contains("stale-val-project") {
                return HTTPResponse(statusCode: 403, body: validation403Body)
            }
            if request.url.path.contains("retrieveUserQuotaSummary") {
                return HTTPResponse(statusCode: 200, body: Data("{}".utf8))
            }
            return HTTPResponse(statusCode: 200, body: modelsSuccessBody)
        }
        let f1Adapter = makeAdapter(root: root.appendingPathComponent("f1", isDirectory: true), keychain: keychain, transport: f1Transport)
        let f1Snap = try await f1Adapter.fetchQuota(for: f1Account)
        #expect(abs(f1Snap.primaryWindow.remainingFraction - 0.64) < 1e-6)
        let f1Meta = await f1Adapter.cachedCodeAssistMetadata(for: f1Account.id)
        #expect(f1Meta?.projectID == nil && f1Meta?.clearedStaleProjectID == true)

        // 2. Finding 2: Summary 400 on project while models 200 still retries {} so authoritative summary data is recovered.
        let f2Account = makeDowngradedUltraAccount(id: "agy-f2-summary-stale", projectID: "summary-stale-project")
        try await seedCredentials(in: keychain, for: f2Account, accessToken: "SYNTHETIC_F2")
        let loadWithProject = try jsonData([
            "cloudaicompanionProject": "summary-stale-project",
            "currentTier": ["id": "free-tier", "name": "Free"],
        ])
        let authoritativeSummaryBody = Data(
            #"{"summary":{"remainingFraction":0.42},"bankedResets":2}"#.utf8
        )
        let f2Transport = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(statusCode: 200, body: loadWithProject)
            }
            let bodyText = String(decoding: request.body ?? Data(), as: UTF8.self)
            if request.url.path.contains("retrieveUserQuotaSummary") {
                if bodyText.contains("summary-stale-project") {
                    return HTTPResponse(statusCode: 404, body: Data(#"{"error":{"status":"NOT_FOUND"}}"#.utf8))
                }
                return HTTPResponse(statusCode: 200, body: authoritativeSummaryBody)
            }
            return HTTPResponse(statusCode: 200, body: modelsSuccessBody)
        }
        let f2Adapter = makeAdapter(root: root.appendingPathComponent("f2", isDirectory: true), keychain: keychain, transport: f2Transport)
        let f2Snap = try await f2Adapter.fetchQuota(for: f2Account)
        #expect(f2Snap.source == .cloudcodeSummary)
        #expect(f2Snap.resetCredits?.availableCount == 2)

        // 3. Finding 3: Empty 200 models + empty 200 summary on {} retry is rejected and retains original project error.
        let f3Account = makeDowngradedUltraAccount(id: "agy-f3-empty-retry", projectID: "stale-empty-project")
        try await seedCredentials(in: keychain, for: f3Account, accessToken: "SYNTHETIC_F3")
        let f3Transport = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(statusCode: 200, body: loadFreeNoProject)
            }
            let bodyText = String(decoding: request.body ?? Data(), as: UTF8.self)
            if bodyText.contains("stale-empty-project") {
                return HTTPResponse(statusCode: 403, body: validation403Body)
            }
            return HTTPResponse(statusCode: 200, body: Data(#"{"models":{}}"#.utf8))
        }
        let f3Adapter = makeAdapter(root: root.appendingPathComponent("f3", isDirectory: true), keychain: keychain, transport: f3Transport)
        do {
            _ = try await f3Adapter.fetchQuota(for: f3Account)
            Issue.record("Expected empty {} retry without quota data to retain validationBlocked error")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(reason == .validationBlocked)
        }
        let f3Meta = await f3Adapter.cachedCodeAssistMetadata(for: f3Account.id)
        #expect(f3Meta?.clearedStaleProjectID == false)
        #expect(f3Meta?.projectID == "stale-empty-project")

        // 4 & 5. Finding 4 & 5: Tierless validation-blocked loadCodeAssist sets hasIdentifiableTier == false AND cannot be bypassed via cache fallback on next transient network error.
        let f45Account = makeDowngradedUltraAccount(id: "agy-f45-blocked", projectID: "blocked-project")
        try await seedCredentials(in: keychain, for: f45Account, accessToken: "SYNTHETIC_F45")
        let tierlessBlockedBody = try jsonData([
            "validationBlocked": true,
            "validationUrl": Self.syntheticValidationURL,
        ])
        final class LoadModeBox: @unchecked Sendable {
            private let lock = NSLock()
            private var failNetwork = false
            func setFailNetwork(_ value: Bool) { lock.withLock { failNetwork = value } }
            func shouldFailNetwork() -> Bool { lock.withLock { failNetwork } }
        }
        let modeBox = LoadModeBox()
        let f45Transport = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                if modeBox.shouldFailNetwork() {
                    throw URLError(.cannotConnectToHost)
                }
                return HTTPResponse(statusCode: 200, body: tierlessBlockedBody)
            }
            return HTTPResponse(statusCode: 200, body: modelsSuccessBody)
        }
        let f45Adapter = makeAdapter(root: root.appendingPathComponent("f45", isDirectory: true), keychain: keychain, transport: f45Transport)
        do {
            _ = try await f45Adapter.fetchQuota(for: f45Account)
            Issue.record("Expected tierless validationBlocked loadCodeAssist to throw")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(reason == .validationBlocked)
        }
        let f45Meta = await f45Adapter.cachedCodeAssistMetadata(for: f45Account.id)
        #expect(f45Meta?.hasIdentifiableTier == false)

        modeBox.setFailNetwork(true)
        do {
            _ = try await f45Adapter.fetchQuota(for: f45Account)
            Issue.record("Expected transient network failure after blocked loadCodeAssist NOT to fall back to cached entry and succeed")
        } catch let error as ProviderAdapterError {
            guard case .transientNetwork = error else {
                Issue.record("Expected .transientNetwork when blocked cache entry is excluded from fallback, got \(error)")
                return
            }
        }
    }

    @Test("GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT maps to oauthClientMismatch without false suspension or enterprise misidentification, while valid paidTier succeeds and real TOS_VIOLATION still suspends")
    func unsupportedClientIneligibleTierHandlingAndRealTosViolation() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let keychain = InMemoryKeychainStore()
        let modelsSuccessBody = Data(
            #"{"models":{"gemini-pro":{"displayName":"Gemini Pro","quotaInfo":{"remainingFraction":0.85}}}}"#.utf8
        )

        // 1. loadCodeAssist 200 with GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT + default standard-tier -> .oauthClientMismatch + hasIdentifiableTier == false (not .accountSuspended, not .enterprise).
        let mismatchAccount = makeDowngradedUltraAccount(
            id: "agy-client-mismatch-200",
            email: "mismatch-200@example.test",
            projectID: nil
        )
        try await seedCredentials(in: keychain, for: mismatchAccount, accessToken: "SYNTHETIC_MISMATCH_200")
        let mismatchLoadBody = try jsonData([
            "allowedTiers": [
                ["id": "standard-tier", "name": "Standard", "isDefault": true],
            ],
            "ineligibleTiers": [
                [
                    "tier": "free-tier",
                    "reasonCode": "GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT",
                    "reasonMessage": "Google Terms of Service is not supported by this client.",
                ],
            ],
        ])
        let mismatchTransport = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(statusCode: 200, body: mismatchLoadBody)
            }
            return HTTPResponse(statusCode: 200, body: modelsSuccessBody)
        }
        let mismatchAdapter = makeAdapter(
            root: root.appendingPathComponent("mismatch-200", isDirectory: true),
            keychain: keychain,
            transport: mismatchTransport
        )
        do {
            _ = try await mismatchAdapter.fetchQuota(for: mismatchAccount)
            Issue.record("Expected .quarantinable(.oauthClientMismatch) for GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT + standard-tier")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, message) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(reason == .oauthClientMismatch)
            #expect(message.contains("GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT"))
        }
        let mismatchMeta = await mismatchAdapter.cachedCodeAssistMetadata(for: mismatchAccount.id)
        #expect(mismatchMeta?.hasIdentifiableTier == false)
        #expect(mismatchMeta?.tier == .free)

        // 1b. Same when `standard-tier` appears directly in `currentTier` alongside GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT and no project/paidTier.
        let mismatchCurrentTierAccount = makeDowngradedUltraAccount(
            id: "agy-client-mismatch-current-tier",
            email: "mismatch-current@example.test",
            projectID: nil
        )
        try await seedCredentials(in: keychain, for: mismatchCurrentTierAccount, accessToken: "SYNTHETIC_MISMATCH_CURRENT")
        let mismatchCurrentBody = try jsonData([
            "currentTier": ["id": "standard-tier", "name": "Standard"],
            "ineligibleTiers": [
                [
                    "tier": "free-tier",
                    "reasonCode": "GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT",
                    "reasonMessage": "Google Terms of Service is not supported by this client.",
                ],
            ],
        ])
        let mismatchCurrentAdapter = makeAdapter(
            root: root.appendingPathComponent("mismatch-current", isDirectory: true),
            keychain: keychain,
            transport: MockHTTPTransport { _, _ in HTTPResponse(statusCode: 200, body: mismatchCurrentBody) }
        )
        do {
            _ = try await mismatchCurrentAdapter.fetchQuota(for: mismatchCurrentTierAccount)
            Issue.record("Expected .quarantinable(.oauthClientMismatch) for currentTier standard-tier + GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(reason == .oauthClientMismatch)
        }
        let mismatchCurrentMeta = await mismatchCurrentAdapter.cachedCodeAssistMetadata(for: mismatchCurrentTierAccount.id)
        #expect(mismatchCurrentMeta?.hasIdentifiableTier == false)

        // 2. HTTP 403 with GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT -> .oauthClientMismatch (not .accountSuspended or generic 403).
        let mismatch403Account = makeDowngradedUltraAccount(
            id: "agy-client-mismatch-403",
            email: "mismatch-403@example.test",
            projectID: nil
        )
        try await seedCredentials(in: keychain, for: mismatch403Account, accessToken: "SYNTHETIC_MISMATCH_403")
        let mismatch403Body = try jsonData([
            "ineligibleTiers": [
                [
                    "tier": "free-tier",
                    "reasonCode": "GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT",
                    "reasonMessage": "Google Terms of Service is not supported by this client.",
                ],
            ],
        ])
        let mismatch403Transport = MockHTTPTransport { _, _ in
            HTTPResponse(statusCode: 403, body: mismatch403Body)
        }
        let mismatch403Adapter = makeAdapter(
            root: root.appendingPathComponent("mismatch-403", isDirectory: true),
            keychain: keychain,
            transport: mismatch403Transport
        )
        do {
            _ = try await mismatch403Adapter.fetchQuota(for: mismatch403Account)
            Issue.record("Expected .quarantinable(.oauthClientMismatch) for HTTP 403 GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, message) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(reason == .oauthClientMismatch)
            #expect(message.contains("HTTP 403"))
        }

        // 3. GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT alongside valid paidTier + cloudaicompanionProject succeeds.
        let paidSuccessAccount = makeDowngradedUltraAccount(
            id: "agy-client-mismatch-paid-ok",
            email: "mismatch-paid-ok@example.test",
            projectID: nil
        )
        try await seedCredentials(in: keychain, for: paidSuccessAccount, accessToken: "SYNTHETIC_PAID_OK")
        let paidWithIneligibleBody = try jsonData([
            "cloudaicompanionProject": "proj-ultra-20x",
            "paidTier": ["id": "g1-ultra-tier", "name": "Google AI Ultra"],
            "ineligibleTiers": [
                [
                    "tier": "free-tier",
                    "reasonCode": "GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT",
                    "reasonMessage": "Google Terms of Service is not supported by this client.",
                ],
            ],
        ])
        let paidSuccessTransport = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                return HTTPResponse(statusCode: 200, body: paidWithIneligibleBody)
            }
            if request.url.path.contains("retrieveUserQuotaSummary") {
                return HTTPResponse(statusCode: 200, body: Data("{}".utf8))
            }
            return HTTPResponse(statusCode: 200, body: modelsSuccessBody)
        }
        let paidSuccessAdapter = makeAdapter(
            root: root.appendingPathComponent("mismatch-paid-ok", isDirectory: true),
            keychain: keychain,
            transport: paidSuccessTransport
        )
        let paidSnap = try await paidSuccessAdapter.fetchQuota(for: paidSuccessAccount)
        #expect(paidSnap.tier == .ultra20x)
        #expect(paidSnap.rawTier == "g1-ultra-tier")
        #expect(abs(paidSnap.primaryWindow.remainingFraction - 0.85) < 1e-6)
        let paidMeta = await paidSuccessAdapter.cachedCodeAssistMetadata(for: paidSuccessAccount.id)
        #expect(paidMeta?.hasIdentifiableTier == true)
        #expect(paidMeta?.tier == .ultra20x)

        // 4. Genuine TOS_VIOLATION in ineligibleTiers (both 200 loadCodeAssist and HTTP 403) still throws .accountSuspended.
        let tos200Account = makeDowngradedUltraAccount(
            id: "agy-tos-violation-200",
            email: "tos-200@example.test",
            projectID: nil
        )
        try await seedCredentials(in: keychain, for: tos200Account, accessToken: "SYNTHETIC_TOS_200")
        let tosViolationBody = try jsonData([
            "ineligibleTiers": [
                [
                    "tier": "g1-ultra-tier",
                    "reasonCode": "TOS_VIOLATION",
                    "reasonMessage": "Account rejected.",
                ],
            ],
        ])
        let tos200Adapter = makeAdapter(
            root: root.appendingPathComponent("tos-200", isDirectory: true),
            keychain: keychain,
            transport: MockHTTPTransport { _, _ in HTTPResponse(statusCode: 200, body: tosViolationBody) }
        )
        do {
            _ = try await tos200Adapter.fetchQuota(for: tos200Account)
            Issue.record("Expected .quarantinable(.accountSuspended) for 200 TOS_VIOLATION")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(reason == .accountSuspended)
        }

        let tos403Account = makeDowngradedUltraAccount(
            id: "agy-tos-violation-403",
            email: "tos-403@example.test",
            projectID: nil
        )
        try await seedCredentials(in: keychain, for: tos403Account, accessToken: "SYNTHETIC_TOS_403")
        let tos403Adapter = makeAdapter(
            root: root.appendingPathComponent("tos-403", isDirectory: true),
            keychain: keychain,
            transport: MockHTTPTransport { _, _ in HTTPResponse(statusCode: 403, body: tosViolationBody) }
        )
        do {
            _ = try await tos403Adapter.fetchQuota(for: tos403Account)
            Issue.record("Expected .quarantinable(.accountSuspended) for 403 TOS_VIOLATION")
        } catch let error as ProviderAdapterError {
            guard case let .quarantinable(reason, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(reason == .accountSuspended)
        }
    }

    @Test("Ultra 5x (g1-ultra-lite-tier), Ultra 20x (g1-ultra-tier), g1Tier, and generic Ultra classification")
    func ultra5xUltra20xG1TierAndGenericUltraClassification() async throws {
        let root = try makeSandboxRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let keychain = InMemoryKeychainStore()
        let modelsBody = Data(
            #"{"models":{"gemini-pro":{"displayName":"Gemini Pro","quotaInfo":{"remainingFraction":0.70}}}}"#.utf8
        )

        let cases: [(id: String, token: String, loadPayload: [String: Any], expectedTier: SubscriptionTier, expectedRaw: String)] = [
            (
                "agy-u5x",
                "SYNTHETIC_U5X",
                [
                    "cloudaicompanionProject": "proj-u5x",
                    "paidTier": ["id": "g1-ultra-lite-tier", "name": "Google AI Ultra Lite"],
                ],
                .ultra5x,
                "g1-ultra-lite-tier"
            ),
            (
                "agy-u20x",
                "SYNTHETIC_U20X",
                [
                    "cloudaicompanionProject": "proj-u20x",
                    "paidTier": ["id": "g1-ultra-tier", "name": "Google AI Ultra"],
                ],
                .ultra20x,
                "g1-ultra-tier"
            ),
            (
                "agy-g1tier",
                "SYNTHETIC_G1TIER",
                [
                    "g1Tier": ["id": "g1-ultra-tier", "name": "Google AI Ultra"],
                    "ineligibleTiers": [
                        [
                            "tier": "free-tier",
                            "reasonCode": "GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT",
                            "reasonMessage": "Google Terms of Service is not supported by this client.",
                        ],
                    ],
                ],
                .ultra20x,
                "g1-ultra-tier"
            ),
            (
                "agy-g1tier-snake",
                "SYNTHETIC_G1TIER_SNAKE",
                [
                    "g1_tier": "g1_ultra_lite_tier",
                    "currentTier": ["id": "free-tier", "name": "Free"],
                ],
                .ultra5x,
                "g1_ultra_lite_tier"
            ),
            (
                "agy-generic-ultra",
                "SYNTHETIC_GENERIC_ULTRA",
                [
                    "cloudaicompanionProject": "proj-generic-u",
                    "paidTier": ["id": "ultra-tier", "name": "Ultra"],
                ],
                .ultra,
                "ultra-tier"
            ),
            (
                "agy-generic-paid-refined-by-g1tier-20x",
                "SYNTHETIC_GENERIC_PAID_G1_20X",
                [
                    "cloudaicompanionProject": "proj-generic-g1-20x",
                    "paidTier": ["id": "ultra-tier", "name": "Google AI Ultra"],
                    "g1Tier": "g1-ultra-tier",
                ],
                .ultra20x,
                "g1-ultra-tier"
            ),
            (
                "agy-generic-paid-refined-by-g1tier-5x",
                "SYNTHETIC_GENERIC_PAID_G1_5X",
                [
                    "cloudaicompanionProject": "proj-generic-g1-5x",
                    "paidTier": ["id": "ultra-tier", "name": "Google AI Ultra"],
                    "g1_tier": "g1-ultra-lite-tier",
                    "currentTier": ["id": "free-tier", "name": "Free"],
                ],
                .ultra5x,
                "g1-ultra-lite-tier"
            ),
            (
                "agy-generic-paid-refined-by-name-20x",
                "SYNTHETIC_GENERIC_PAID_NAME_20X",
                [
                    "cloudaicompanionProject": "proj-generic-name-20x",
                    "paidTier": ["id": "ultra-tier", "name": "Google AI Ultra 20x"],
                ],
                .ultra20x,
                "ultra-tier"
            ),
            (
                "agy-helium",
                "SYNTHETIC_HELIUM",
                [
                    "cloudaicompanionProject": "proj-helium",
                    "paidTier": ["id": "helium-2026"],
                ],
                .ultra,
                "helium-2026"
            ),
        ]

        let payloadsByToken: [String: Data] = try Dictionary(
            uniqueKeysWithValues: cases.map { ($0.token, try jsonData($0.loadPayload)) }
        )

        let transport = MockHTTPTransport { request, _ in
            if request.url.path.contains("loadCodeAssist") {
                let auth = request.headers["Authorization"] ?? ""
                let bearerToken = auth.hasPrefix("Bearer ")
                    ? String(auth.dropFirst("Bearer ".count))
                    : auth
                if let body = payloadsByToken[bearerToken] {
                    return HTTPResponse(statusCode: 200, body: body)
                }
                return HTTPResponse(statusCode: 200, body: Data("{}".utf8))
            }
            if request.url.path.contains("retrieveUserQuotaSummary") {
                return HTTPResponse(statusCode: 200, body: Data("{}".utf8))
            }
            return HTTPResponse(statusCode: 200, body: modelsBody)
        }
        let adapter = makeAdapter(root: root, keychain: keychain, transport: transport)

        for entry in cases {
            let account = makeDowngradedUltraAccount(
                id: entry.id,
                email: "\(entry.id)@example.test",
                projectID: nil
            )
            try await seedCredentials(in: keychain, for: account, accessToken: entry.token)
            let snap = try await adapter.fetchQuota(for: account)
            #expect(snap.tier == entry.expectedTier)
            #expect(snap.rawTier == entry.expectedRaw)
        }
    }
}
