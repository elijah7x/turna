import CryptoKit
import Foundation
import Testing
@testable import TurnaCore

// MARK: - Deterministic Test Doubles

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ initial: Date) { self.current = initial }
    func now() -> Date { lock.withLock { current } }
    func advance(by seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

private final class LockEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [LockEvent] = []
    func record(_ event: LockEvent) { lock.withLock { events.append(event) } }
    func snapshot() -> [LockEvent] { lock.withLock { events } }
}

private actor MockHTTPTransport: HTTPTransport {
    typealias Handler = @Sendable (HTTPRequest) async throws -> HTTPResponse
    private var handler: Handler
    private var requests: [HTTPRequest] = []

    init(handler: @escaping Handler) { self.handler = handler }
    func setHandler(_ newHandler: @escaping Handler) { self.handler = newHandler }
    func recordedRequests() -> [HTTPRequest] { requests }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        return try await handler(request)
    }
}

private actor MockSecuritySubprocessRunner: SubprocessRunning {
    private struct Key: Hashable, Sendable { let service: String; let account: String }
    private var entries: [Key: Data] = [:]
    private var writeCount = 0
    private var deleteCount = 0

    func setSecret(_ data: Data, service: String, account: String) { entries[Key(service: service, account: account)] = data }
    func secret(service: String, account: String) -> Data? { entries[Key(service: service, account: account)] }
    func mutationCounts() -> (writes: Int, deletes: Int) { (writeCount, deleteCount) }

    func run(_ request: SubprocessRequest) async throws -> SubprocessResult {
        #expect(request.executablePath == "/usr/bin/security")
        #expect(request.arguments == ["-i"])

        let command = String(decoding: request.stdinData ?? Data(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if command == "dump-keychain" {
            let output = entries.keys
                .sorted { ($0.service, $0.account) < ($1.service, $1.account) }
                .map { key in
                    "keychain: \"/Library/Keychains/mock.keychain-db\"\nclass: \"genp\"\nattributes:\n    \"acct\"<blob>=\"\(key.account)\"\n    \"svce\"<blob>=\"\(key.service)\""
                }
                .joined(separator: "\n")
            return SubprocessResult(exitCode: 0, stdout: Data(output.utf8))
        }

        guard let service = Self.extractFlag("-s", from: command),
              let account = Self.extractFlag("-a", from: command)
        else { return SubprocessResult(exitCode: 50) }
        let key = Key(service: service, account: account)

        if command.hasPrefix("find-generic-password") {
            guard let data = entries[key] else { return SubprocessResult(exitCode: 44) }
            let payload = data.isEmpty ? "\n" : "0x\(Self.hexEncode(data))\n"
            return SubprocessResult(exitCode: 0, stdout: Data(payload.utf8))
        }
        if command.hasPrefix("add-generic-password") {
            guard let hex = Self.extractFlag("-X", from: command), let decoded = Self.hexDecode(hex) else {
                return SubprocessResult(exitCode: 50)
            }
            entries[key] = decoded
            writeCount += 1
            return SubprocessResult(exitCode: 0)
        }
        if command.hasPrefix("delete-generic-password") {
            entries.removeValue(forKey: key)
            deleteCount += 1
            return SubprocessResult(exitCode: 0)
        }
        return SubprocessResult(exitCode: 99)
    }

    private static func extractFlag(_ flag: String, from command: String) -> String? {
        guard let range = command.range(of: "\(flag) \"") else { return nil }
        var result = ""
        var idx = range.upperBound
        while idx < command.endIndex {
            let ch = command[idx]
            if ch == "\"" { return result }
            if ch == "\\" {
                let next = command.index(after: idx)
                guard next < command.endIndex else { break }
                result.append(command[next])
                idx = command.index(after: next)
            } else {
                result.append(ch)
                idx = command.index(after: idx)
            }
        }
        return nil
    }

    private static func hexEncode(_ data: Data) -> String {
        let alphabet: [UInt8] = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(data.count * 2)
        for b in data { out.append(alphabet[Int(b >> 4)]); out.append(alphabet[Int(b & 0x0F)]) }
        return String(decoding: out, as: UTF8.self)
    }

    private static func hexDecode(_ hex: String) -> Data? {
        let bytes = Array(hex.utf8)
        guard bytes.count.isMultiple(of: 2) else { return nil }
        var out = Data()
        out.reserveCapacity(bytes.count / 2)
        for i in stride(from: 0, to: bytes.count, by: 2) {
            guard let hi = nibble(bytes[i]), let lo = nibble(bytes[i + 1]) else { return nil }
            out.append((hi << 4) | lo)
        }
        return out
    }

    private static func nibble(_ b: UInt8) -> UInt8? {
        switch b {
        case 0x30...0x39: b - 0x30
        case 0x61...0x66: b - 0x61 + 10
        case 0x41...0x46: b - 0x41 + 10
        default: nil
        }
    }
}

private enum SyntheticSwitchFailure: Error, Sendable { case injectedRenameFailure; case injectedVaultWriteFailure }

private actor FailingWriteKeychainStore: KeychainStoring {
    private let backing = InMemoryKeychainStore()
    private var failWrites = false

    func setFailWrites(_ shouldFail: Bool) { failWrites = shouldFail }
    func readData(service: String, account: String) async throws -> Data? {
        try await backing.readData(service: service, account: account)
    }
    func writeData(_ data: Data, service: String, account: String) async throws {
        if failWrites { throw SyntheticSwitchFailure.injectedVaultWriteFailure }
        try await backing.writeData(data, service: service, account: account)
    }
    func deleteData(service: String, account: String) async throws {
        try await backing.deleteData(service: service, account: account)
    }
}

private actor SequentialRefreshGate {
    private var count = 0
    private var usedTokens: [String] = []
    private var firstEntered: CheckedContinuation<Void, Never>?
    private var firstRelease: CheckedContinuation<Void, Never>?
    private var hasFirstEntered = false
    private var isFirstReleased = false

    func onRequest(refreshToken: String) async -> Int {
        count += 1
        let idx = count
        usedTokens.append(refreshToken)
        if idx == 1 {
            hasFirstEntered = true
            firstEntered?.resume()
            firstEntered = nil
            if !isFirstReleased {
                await withCheckedContinuation { cont in
                    firstRelease = cont
                }
            }
        }
        return idx
    }

    func waitForFirst() async {
        if hasFirstEntered { return }
        await withCheckedContinuation { cont in
            firstEntered = cont
        }
    }

    func releaseFirst() {
        isFirstReleased = true
        firstRelease?.resume()
        firstRelease = nil
    }

    func recordedTokens() -> [String] { usedTokens }
}

private func makeTempHome() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("turna-claude-tests-\(UUID().uuidString.lowercased())", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func makeClaudeAccount(
    id: String = "claude-acct-1",
    label: String = "Synthetic Alpha",
    email: String = "alpha@example.test",
    uuid: String = "11111111-1111-1111-1111-111111111111",
    orgID: String? = "org-alpha-001",
    orgName: String = "Alpha Lab",
    expiresAt: Date? = Date(timeIntervalSince1970: 1_800_010_000)
) -> AccountProfile {
    AccountProfile(
        id: AccountID(id), provider: .claude, label: label, email: email, plan: "max",
        providerAccountID: uuid, organizationID: orgID, organizationName: orgName,
        organizationRole: "admin", subscriptionTier: .max5x, rawTier: "default_claude_max_5x",
        tokenExpiresAt: expiresAt
    )
}

private func makeClaudeCredentials(
    access: String = "SYNTHETIC_ACCESS_ALPHA",
    refresh: String = "SYNTHETIC_REFRESH_ALPHA",
    expiresAt: Date = Date(timeIntervalSince1970: 1_800_010_000)
) -> ClaudeOAuthCredentials {
    ClaudeOAuthCredentials(
        accessToken: access, refreshToken: refresh, expiresAt: expiresAt,
        scopes: ["user:inference", "user:profile"], subscriptionType: "max",
        rateLimitTier: "default_claude_max_5x"
    )
}

// MARK: - ClaudeAdapter & ClaudeSwapImporter Tests

@Suite("ClaudeAdapter & ClaudeSwapImporter")
struct ClaudeAdapterTests {
    @Test("Parses /api/oauth/usage windows, model buckets, extra_usage, and unknown future buckets")
    func parsesUsagePayloadAndFutureBuckets() async throws {
        let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))
        let account = makeClaudeAccount()
        let keychain = InMemoryKeychainStore()
        try await keychain.writeCredentials(.claude(makeClaudeCredentials()), slotID: account.credentialSlotID)

        let usageJSON = """
        {
          "five_hour": {"utilization": 34.0, "resets_at": "2027-01-15T12:00:00Z"},
          "seven_day": {"utilization": 12.0, "resets_at": "2027-01-20T00:00:00Z"},
          "seven_day_opus": {"utilization": 5.0, "resets_at": "2027-01-20T00:00:00Z"},
          "seven_day_sonnet": {"utilization": 18.5, "resets_at": "2027-01-20T00:00:00Z"},
          "seven_day_cowork": {"utilization": 1.0, "resets_at": "2027-01-20T00:00:00Z"},
          "seven_day_routines": {"utilization": 0, "resets_at": null},
          "seven_day_claude_routines": {"utilization": 1, "resets_at": null},
          "seven_day_oauth_apps": {"utilization": 0.0, "resets_at": null},
          "five_hour_future_haiku": {"utilization": 42.0, "resets_at": "2027-01-15T12:00:00Z"},
          "seven_day_null_bucket": null,
          "limits": [
            {
              "type": "weekly_scoped",
              "percent": 27.5,
              "resets_at": "2027-01-20T00:00:00Z",
              "scope": {
                "model": {
                  "id": "claude-sonnet-4-6",
                  "display_name": "Sonnet 4.6"
                }
              }
            }
          ],
          "extra_usage": {"is_enabled": true, "monthly_limit": 5000, "used_credits": 120.5, "utilization": 2.41, "currency": "USD", "resets_at": "2027-02-01T00:00:00Z"}
        }
        """
        let transport = MockHTTPTransport { _ in HTTPResponse(statusCode: 200, body: Data(usageJSON.utf8)) }
        let adapter = ClaudeAdapter(
            httpTransport: transport, keychain: keychain, logger: TurnaLogger(logFileURL: nil),
            clock: { clock.now() }, jitterProvider: { 0.0 }
        )

        let snapshot = try await adapter.fetchQuota(for: account)
        #expect(snapshot.source == .oauthUsageAPI)
        #expect(snapshot.partialError == nil)
        #expect(abs(snapshot.primaryWindow.usedPercent - 34.0) < 0.001)
        #expect(snapshot.primaryWindow.windowSeconds == 18_000)
        #expect(abs((snapshot.secondaryWindow?.usedPercent ?? -1) - 12.0) < 0.001)
        #expect(snapshot.secondaryWindow?.windowSeconds == 604_800)

        let buckets = Dictionary(uniqueKeysWithValues: snapshot.modelBuckets.map { ($0.bucketID, $0) })
        #expect(buckets["seven_day_opus"]?.window.usedPercent == 5.0)
        #expect(buckets["seven_day_sonnet"]?.window.usedPercent == 18.5)
        #expect(buckets["seven_day_cowork"]?.displayName == "Cowork (7d)")
        #expect(buckets["seven_day_cowork"]?.window.usedPercent == 1.0)
        #expect(buckets["seven_day_routines"]?.displayName == "Routines (7d)")
        #expect(buckets["seven_day_routines"]?.window.usedPercent == 0.0)
        #expect(buckets["seven_day_claude_routines"]?.displayName == "Routines (7d)")
        #expect(buckets["seven_day_claude_routines"]?.window.usedPercent == 1.0)
        #expect(buckets["seven_day_oauth_apps"]?.window.resetsAt == nil)
        #expect(buckets["seven_day_oauth_apps"]?.window.usedPercent == 0.0)
        #expect(buckets["five_hour_future_haiku"]?.window.usedPercent == 42.0)
        #expect(buckets["five_hour_future_haiku"]?.window.windowSeconds == 18_000)
        #expect(buckets["weekly_scoped_claude_sonnet_4_6"]?.displayName == "Sonnet 4.6 (7d)")
        #expect(abs((buckets["weekly_scoped_claude_sonnet_4_6"]?.window.usedPercent ?? -1) - 27.5) < 0.001)
        #expect(buckets["weekly_scoped_claude_sonnet_4_6"]?.window.windowSeconds == 604_800)
        #expect(buckets["seven_day_null_bucket"] == nil)

        let expectedExtraReset = ISO8601DateFormatter().date(from: "2027-02-01T00:00:00Z")
        #expect(snapshot.extraUsage == ExtraUsageInfo(
            isEnabled: true,
            usedCredits: 1.205,
            monthlyLimit: 50.0,
            usedPercent: 2.41,
            currency: "USD",
            resetsAt: expectedExtraReset
        ))

        let req = try #require((await transport.recordedRequests()).first)
        #expect(req.url == ClaudeAdapterConstants.usageCedarEmberEndpoint)
        #expect(req.url.host == ClaudeAdapterConstants.usageEndpoint.host)
        #expect(req.url.path == ClaudeAdapterConstants.usageEndpoint.path)
        #expect(req.headers["Authorization"] == "Bearer SYNTHETIC_ACCESS_ALPHA")
        #expect(req.headers["anthropic-beta"] == ClaudeAdapterConstants.oauthBetaHeaderValue)
    }

    @Test("Enforces 60m sliding budget ledger, poll intervals, and 429 Retry-After / exponential backoff")
    func enforcesSlidingBudgetPollIntervalsAnd429Backoff() async throws {
        let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))
        let active = makeClaudeAccount(id: "claude-budget")
        let candidate = makeClaudeAccount(id: "claude-exhausted", uuid: "22222222-2222-2222-2222-222222222222")
        let rlAcct = makeClaudeAccount(id: "claude-429", uuid: "33333333-3333-3333-3333-333333333333")

        let keychain = InMemoryKeychainStore()
        for acct in [active, candidate, rlAcct] {
            try await keychain.writeCredentials(.claude(makeClaudeCredentials()), slotID: acct.credentialSlotID)
        }

        let nearJSON = Data(#"{"five_hour":{"utilization":80.0,"resets_at":"2027-01-15T12:00:00Z"}}"#.utf8)
        let transport = MockHTTPTransport { _ in HTTPResponse(statusCode: 200, body: nearJSON) }
        let adapter = ClaudeAdapter(
            httpTransport: transport, keychain: keychain, logger: TurnaLogger(logFileURL: nil),
            clock: { clock.now() }, jitterProvider: { 0.0 }
        )

        #expect(await adapter.usageBudgetRemaining(for: active.id) == 22)
        #expect(await adapter.recommendedPollInterval(for: active, isActive: true) == 240.0)
        #expect(await adapter.recommendedPollInterval(for: active, isActive: false) == 420.0)

        // Near threshold (20% remaining <= 10% + 15%) polls 60s while budget >= 6, then 180s when tight.
        _ = try await adapter.fetchQuota(for: active)
        #expect(await adapter.recommendedPollInterval(for: active, isActive: true, triggerRemainingFraction: 0.10) == 60.0)

        for _ in 0..<16 { clock.advance(by: 1.0); _ = try await adapter.fetchQuota(for: active) }
        #expect(await adapter.usageBudgetRemaining(for: active.id) == 5)
        #expect(await adapter.recommendedPollInterval(for: active, isActive: true, triggerRemainingFraction: 0.10) == 180.0)

        for _ in 0..<5 { clock.advance(by: 1.0); _ = try await adapter.fetchQuota(for: active) }
        #expect(await adapter.usageBudgetRemaining(for: active.id) == 0)

        // 23rd request within 60m is locally soft-throttled: the recent successful snapshot is re-served as
        // .cachedFallback without touching the HTTP transport or surfacing a server-side .rateLimited.
        let beforeCap = (await transport.recordedRequests()).count
        let softThrottled = try await adapter.fetchQuota(for: active)
        #expect(softThrottled.source == .cachedFallback)
        #expect(softThrottled.accountID == active.id)
        #expect(abs(softThrottled.primaryWindow.usedPercent - 80.0) < 0.001)
        #expect((await transport.recordedRequests()).count == beforeCap)

        // Exhausted candidate schedules to min(resetsAt + 15s, 600s).
        let isoReset = ISO8601DateFormatter().string(from: clock.now().addingTimeInterval(600.0))
        await transport.setHandler { _ in
            HTTPResponse(statusCode: 200, body: Data("{\"five_hour\":{\"utilization\":100.0,\"resets_at\":\"\(isoReset)\"}}".utf8))
        }
        _ = try await adapter.fetchQuota(for: candidate)
        #expect(abs((await adapter.recommendedPollInterval(for: candidate, isActive: false)) - 600.0) < 2.0)

        // HTTP 429 with Retry-After honors Retry-After + margin (capped at 4500s) and blocks retries during backoff.
        await transport.setHandler { _ in HTTPResponse(statusCode: 429, headers: ["Retry-After": "95"]) }
        do {
            _ = try await adapter.fetchQuota(for: rlAcct)
            Issue.record("Expected 429")
        } catch let err as ProviderAdapterError {
            guard case let .rateLimited(retryAfter, _) = err else { Issue.record("Unexpected: \(err)"); return }
            #expect(retryAfter == 100.0)
        }
        let duringBackoff = (await transport.recordedRequests()).count
        do { _ = try await adapter.fetchQuota(for: rlAcct); Issue.record("Expected backoff gate") } catch is ProviderAdapterError {}
        #expect((await transport.recordedRequests()).count == duringBackoff)

        // Subsequent 429s without Retry-After follow exponential backoff (120s, then 240s).
        clock.advance(by: 101.0)
        await transport.setHandler { _ in HTTPResponse(statusCode: 429) }
        do { _ = try await adapter.fetchQuota(for: rlAcct); Issue.record("Expected 2nd 429") } catch let err as ProviderAdapterError {
            if case let .rateLimited(retryAfter, _) = err { #expect(retryAfter == 120.0) } else { Issue.record("\(err)") }
        }
        clock.advance(by: 121.0)
        do { _ = try await adapter.fetchQuota(for: rlAcct); Issue.record("Expected 3rd 429") } catch let err as ProviderAdapterError {
            if case let .rateLimited(retryAfter, _) = err { #expect(retryAfter == 240.0) } else { Issue.record("\(err)") }
        }

        // After 429 backoff expires, enforce 1-hour post-429 minimum poll floor (360s) even for active account.
        clock.advance(by: 241.0)
        #expect(await adapter.recommendedPollInterval(for: rlAcct, isActive: true) == 360.0)

        // Advancing past 60m window replenishes the budget ledger and lifts the 1-hour post-429 poll floor.
        clock.advance(by: 3601.0)
        #expect(await adapter.usageBudgetRemaining(for: active.id) == 22)
        #expect(await adapter.recommendedPollInterval(for: rlAcct, isActive: true) == 240.0)
    }

    @Test("Caches /api/oauth/profile for 6 hours and refreshes on TTL expiry or force")
    func cachesProfileForSixHours() async throws {
        let baseTime = Date(timeIntervalSince1970: 1_800_000_000)
        let account = makeClaudeAccount(label: "", orgID: nil, expiresAt: baseTime.addingTimeInterval(28_800))
        let keychain = InMemoryKeychainStore()
        try await keychain.writeCredentials(
            .claude(makeClaudeCredentials(expiresAt: baseTime.addingTimeInterval(28_800))),
            slotID: account.credentialSlotID
        )

        let profileJSON = """
        {
          "account": {"uuid": "11111111-1111-1111-1111-111111111111", "email": "profile@example.test", "display_name": "Profile User", "has_claude_max": true},
          "organization": {"uuid": "org-profile-20x", "name": "Max20x Org", "organization_type": "claude_max", "rate_limit_tier": "default_claude_max_20x"}
        }
        """
        let transport = MockHTTPTransport { _ in HTTPResponse(statusCode: 200, body: Data(profileJSON.utf8)) }
        let adapter = ClaudeAdapter(httpTransport: transport, keychain: keychain, logger: TurnaLogger(logFileURL: nil), clock: { baseTime })

        let first = try await adapter.fetchProfileIfNeeded(for: account, force: false, now: baseTime)
        #expect(first.email == "profile@example.test" && first.organizationID == "org-profile-20x" && first.subscriptionTier == .max20x)
        #expect((await transport.recordedRequests()).count == 1)

        // Hit within 6h TTL (21599s < 21600s).
        let cached = try await adapter.fetchProfileIfNeeded(for: first, force: false, now: baseTime.addingTimeInterval(21_599))
        #expect(cached.organizationName == "Max20x Org")
        #expect((await transport.recordedRequests()).count == 1)

        // Refetch after 6h TTL and on force.
        _ = try await adapter.fetchProfileIfNeeded(for: cached, force: false, now: baseTime.addingTimeInterval(21_601))
        #expect((await transport.recordedRequests()).count == 2)
        _ = try await adapter.fetchProfileIfNeeded(for: cached, force: true, now: baseTime.addingTimeInterval(21_602))
        #expect((await transport.recordedRequests()).count == 3)
    }

    @Test("OAuth refresh skips remote call when live Keychain already refreshed and quarantines on 400/401 invalid_grant")
    func refreshDoubleCheckRaceSkipAndInvalidGrantQuarantine() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let account = makeClaudeAccount(expiresAt: now.addingTimeInterval(120))
        let keychain = InMemoryKeychainStore()
        try await keychain.writeCredentials(
            .claude(makeClaudeCredentials(access: "SYNTHETIC_STALE_ACCESS", expiresAt: now.addingTimeInterval(120))),
            slotID: account.credentialSlotID
        )

        let freshExpiry = now.addingTimeInterval(7200)
        let freshExpiryMs = Int64(freshExpiry.timeIntervalSince1970 * 1000)
        let securityRunner = MockSecuritySubprocessRunner()
        await securityRunner.setSecret(
            Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_LIVE_FRESH","refreshToken":"SYNTHETIC_LIVE_REFRESH","expiresAt":\#(freshExpiryMs)}}"#.utf8),
            service: TurnaKeychainConstants.claudeSharedService,
            account: "test-user"
        )
        try Data(#"{"oauthAccount":{"accountUuid":"11111111-1111-1111-1111-111111111111","emailAddress":"alpha@example.test"}}"#.utf8)
            .write(to: tempHome.appendingPathComponent(".claude.json"))

        let transport = MockHTTPTransport { _ in HTTPResponse(statusCode: 500) }
        let adapter = ClaudeAdapter(
            httpTransport: transport, keychain: keychain,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: securityRunner),
            logger: TurnaLogger(logFileURL: nil), homeDirectory: tempHome, macOSUsername: "test-user", clock: { now }
        )

        // Active double-check adopts fresher live Keychain credentials and skips remote HTTP call.
        let adopted = try await adapter.refreshCredentialsIfNeeded(for: account, isActive: true, force: false, now: now)
        #expect((await transport.recordedRequests()).isEmpty)
        #expect(adopted.tokenExpiresAt == freshExpiry)
        if case let .claude(stored) = try await keychain.readCredentials(slotID: account.credentialSlotID) {
            #expect(stored.accessToken == "SYNTHETIC_LIVE_FRESH" && stored.refreshToken == "SYNTHETIC_LIVE_REFRESH")
        } else {
            Issue.record("Expected adopted live credentials in Turna Keychain")
        }

        // HTTP 400 and 401 with invalid_grant -> ProviderAdapterError.quarantinable(.invalidGrant).
        let revoked = makeClaudeAccount(id: "claude-revoked", uuid: "44444444-4444-4444-4444-444444444444", expiresAt: now.addingTimeInterval(60))
        try await keychain.writeCredentials(.claude(makeClaudeCredentials(expiresAt: now.addingTimeInterval(60))), slotID: revoked.credentialSlotID)

        for status in [400, 401] {
            await transport.setHandler { _ in
                HTTPResponse(statusCode: status, body: Data(#"{"error":"invalid_grant","error_description":"Token revoked"}"#.utf8))
            }
            do {
                _ = try await adapter.refreshCredentialsIfNeeded(for: revoked, isActive: false, force: false, now: now)
                Issue.record("Expected quarantinable error for HTTP \(status)")
            } catch let err as ProviderAdapterError {
                guard case let .quarantinable(reason, _) = err else { Issue.record("Unexpected: \(err)"); continue }
                #expect(reason == .invalidGrant)
            }
        }
    }

    @Test("3-lock performAtomicSwitch preserves ONLY 5 allowlisted shared keys, deletes legacy Claude Code Keychain with rollback, restores full oauthAccount snapshot, respects .credentials.json existence, strips primaryApiKey, and rolls back on failure")
    func threeLockAtomicSwitchPreservesSharedFieldsAndRollsBack() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let target = makeClaudeAccount(id: "claude-beta", label: "Beta", email: "beta@example.test", uuid: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb", orgID: "org-beta", expiresAt: now.addingTimeInterval(7200))
        let gamma = makeClaudeAccount(id: "claude-gamma", label: "Gamma", email: "gamma@example.test", uuid: "cccccccc-cccc-cccc-cccc-cccccccccccc", orgID: "org-gamma", expiresAt: now.addingTimeInterval(7200))
        let keychain = InMemoryKeychainStore()
        var betaCreds = makeClaudeCredentials(access: "SYNTHETIC_BETA", refresh: "SYNTHETIC_REF_B", expiresAt: now.addingTimeInterval(7200))
        betaCreds.refreshTokenExpiresAt = now.addingTimeInterval(86_400)
        betaCreds.rawOAuthObjectJSON = #"{"accessToken":"SYNTHETIC_BETA","customOAuthFlag":"keep-me","refreshToken":"SYNTHETIC_REF_B"}"#
        betaCreds.oauthAccountSnapshotJSON = #"{"accountUuid":"bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb","displayName":"Beta Full","emailAddress":"beta@example.test","hasExtraUsageEnabled":true,"organizationUuid":"org-beta"}"#
        try await keychain.writeCredentials(.claude(betaCreds), slotID: target.credentialSlotID)
        try await keychain.writeCredentials(.claude(makeClaudeCredentials(access: "SYNTHETIC_GAMMA", refresh: "SYNTHETIC_REF_G", expiresAt: now.addingTimeInterval(7200))), slotID: gamma.credentialSlotID)

        let initialKC = """
        {
          "claudeAiOauth": {"accessToken": "SYNTHETIC_OLD", "refreshToken": "SYNTHETIC_OLD_R"},
          "mcpOAuth": {"srv": {"token": "SYNTHETIC_MCP"}},
          "mcpOAuthClientConfig": {"client": "cfg-1"},
          "mcpXaaIdp": {"issuer": "idp.example.test"},
          "mcpXaaIdpConfig": {"enabled": true},
          "pluginSecrets": {"plug": "SYNTHETIC_PLUGIN"},
          "keychainOverflow": {"slot": "1", "key": "overflow-k"},
          "trustedDeviceToken": "SYNTHETIC_OUTGOING_DEVICE_TOKEN",
          "nonAllowlistedTopLevelKey": {"v": 9}
        }
        """
        let securityRunner = MockSecuritySubprocessRunner()
        await securityRunner.setSecret(Data(initialKC.utf8), service: TurnaKeychainConstants.claudeSharedService, account: "test-user")
        await securityRunner.setSecret(Data("SYNTHETIC_LEGACY_API_KEY".utf8), service: ClaudeAdapterConstants.claudeCodeLegacyKeychainService, account: "test-user")

        let claudeJSONURL = tempHome.appendingPathComponent(".claude.json")
        let credsFileURL = tempHome.appendingPathComponent(".claude/.credentials.json")
        try Data(#"{"theme":"dark","primaryApiKey":"SYNTHETIC_CONFLICT_KEY","oauthAccount":{"accountUuid":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa","emailAddress":"old@example.test"}}"#.utf8)
            .write(to: claudeJSONURL)

        let lockRecorder = LockEventRecorder()
        let adapter = ClaudeAdapter(
            httpTransport: MockHTTPTransport { _ in HTTPResponse(statusCode: 200) },
            keychain: keychain, sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: securityRunner),
            lockManager: CrossProcessLockManager(onEvent: { lockRecorder.record($0) }),
            logger: TurnaLogger(logFileURL: nil), homeDirectory: tempHome, macOSUsername: "test-user", clock: { now }
        )

        // Switch while ~/.claude/.credentials.json is absent -> must NOT create it.
        _ = try await adapter.performAtomicSwitch(to: target, knownAccounts: [target, gamma], now: now)
        #expect(lockRecorder.snapshot().map { "\($0.kind):\($0.url.lastPathComponent)" } == [
            "acquired:.oauth_refresh.lock", "acquired:.claude.lock", "acquired:.claude.json.lock",
            "released:.claude.json.lock", "released:.claude.lock", "released:.oauth_refresh.lock",
        ])
        #expect(!FileManager.default.fileExists(atPath: credsFileURL.path))

        // Legacy Keychain service "Claude Code" must be deleted on switch.
        #expect(await securityRunner.secret(service: ClaudeAdapterConstants.claudeCodeLegacyKeychainService, account: "test-user") == nil)

        let kcData = try #require(await securityRunner.secret(service: TurnaKeychainConstants.claudeSharedService, account: "test-user"))
        let kcObj = try #require(JSONSerialization.jsonObject(with: kcData) as? [String: Any])
        let oauthObj = try #require(kcObj["claudeAiOauth"] as? [String: Any])
        #expect(oauthObj["accessToken"] as? String == "SYNTHETIC_BETA")
        #expect(oauthObj["customOAuthFlag"] as? String == "keep-me")
        #expect(oauthObj["refreshTokenExpiresAt"] != nil)
        for key in ClaudeAdapterConstants.machineSharedKeychainKeys { #expect(kcObj[key] != nil) }
        #expect(kcObj["trustedDeviceToken"] == nil)
        #expect(kcObj["nonAllowlistedTopLevelKey"] == nil)

        let cfgObj = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: claudeJSONURL)) as? [String: Any])
        #expect(cfgObj["primaryApiKey"] == nil && cfgObj["theme"] as? String == "dark")
        let cfgOAuth = try #require(cfgObj["oauthAccount"] as? [String: Any])
        #expect(cfgOAuth["accountUuid"] as? String == target.providerAccountID)
        #expect(cfgOAuth["hasExtraUsageEnabled"] as? Bool == true)
        #expect(cfgOAuth["displayName"] as? String == "Beta Full")

        // When ~/.claude/.credentials.json exists, it IS updated.
        try FileManager.default.createDirectory(at: credsFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_FILE_OLD"}}"#.utf8).write(to: credsFileURL)
        _ = try await adapter.performAtomicSwitch(to: gamma, knownAccounts: [target, gamma], now: now)
        let updatedFileObj = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: credsFileURL)) as? [String: Any])
        #expect((updatedFileObj["claudeAiOauth"] as? [String: Any])?["accessToken"] as? String == "SYNTHETIC_GAMMA")
        #expect(updatedFileObj["pluginSecrets"] != nil)

        // Seed legacy "Claude Code" Keychain again and inject failure on ~/.claude.json rename ->
        // Keychain, legacy "Claude Code", .credentials.json, and ~/.claude.json all roll back.
        let legacyBackup = Data("SYNTHETIC_LEGACY_ROLLBACK_KEY".utf8)
        await securityRunner.setSecret(legacyBackup, service: ClaudeAdapterConstants.claudeCodeLegacyKeychainService, account: "test-user")
        let preKC = try #require(await securityRunner.secret(service: TurnaKeychainConstants.claudeSharedService, account: "test-user"))
        let preCreds = try Data(contentsOf: credsFileURL)
        let preCfg = try Data(contentsOf: claudeJSONURL)

        let failingAdapter = ClaudeAdapter(
            httpTransport: MockHTTPTransport { _ in HTTPResponse(statusCode: 200) },
            keychain: keychain, sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: securityRunner),
            atomicFileStore: AtomicFileStore { url in if url.lastPathComponent.contains(".claude.json") { throw SyntheticSwitchFailure.injectedRenameFailure } },
            logger: TurnaLogger(logFileURL: nil), homeDirectory: tempHome, macOSUsername: "test-user", clock: { now }
        )
        do {
            _ = try await failingAdapter.performAtomicSwitch(to: target, knownAccounts: [target, gamma], now: now)
            Issue.record("Expected switchTransactionFailed")
        } catch let err as ProviderAdapterError {
            guard case let .switchTransactionFailed(step, rolledBack, _) = err else { Issue.record("\(err)"); return }
            #expect(step == "write-claude-json" && rolledBack == true)
        }
        #expect(await securityRunner.secret(service: TurnaKeychainConstants.claudeSharedService, account: "test-user") == preKC)
        #expect(await securityRunner.secret(service: ClaudeAdapterConstants.claudeCodeLegacyKeychainService, account: "test-user") == legacyBackup)
        #expect(try Data(contentsOf: credsFileURL) == preCreds)
        #expect(try Data(contentsOf: claudeJSONURL) == preCfg)
    }

    @Test("ClaudeSwapImporter is strictly read-only, flags undecryptable .enc files, deduplicates live fresher tokens, and merges via LegacyImportMerger")
    func claudeSwapImporterReadOnlyAndLegacyMerger() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let backupDir = tempHome.appendingPathComponent(".claude-swap-backup", isDirectory: true)
        let encDir = backupDir.appendingPathComponent("credentials", isDirectory: true)
        try FileManager.default.createDirectory(at: encDir, withIntermediateDirectories: true)

        let seqURL = backupDir.appendingPathComponent("sequence.json")
        let seqData = Data("""
        {
          "activeAccountNumber": 1, "sequence": [1, 2],
          "accounts": {
            "1": {"email": "Alpha@Example.test", "uuid": "11111111-1111-1111-1111-111111111111", "organizationUuid": "org-a", "organizationName": "Alpha Org"},
            "2": {"email": "beta@example.test", "accountUuid": "22222222-2222-2222-2222-222222222222", "organizationUuid": "org-b", "organizationName": "Beta Org"}
          }
        }
        """.utf8)
        try seqData.write(to: seqURL)

        let encURL = encDir.appendingPathComponent(".creds-2.enc")
        let encData = Data([0x53, 0x61, 0x6C, 0x74, 0x65, 0x64, 0x5F, 0x5F, 0xDE, 0xAD, 0xBE, 0xEF])
        try encData.write(to: encURL)

        let claudeJSONURL = tempHome.appendingPathComponent(".claude.json")
        let liveData = Data(#"{"oauthAccount":{"accountUuid":"11111111-1111-1111-1111-111111111111","emailAddress":"alpha@example.test","organizationUuid":"org-a","organizationName":"Alpha Org"}}"#.utf8)
        try liveData.write(to: claudeJSONURL)

        let securityRunner = MockSecuritySubprocessRunner()
        let oldMs = Int64(now.addingTimeInterval(1800).timeIntervalSince1970 * 1000)
        let freshMs = Int64(now.addingTimeInterval(7200).timeIntervalSince1970 * 1000)
        await securityRunner.setSecret(
            Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_SWAP_OLD","refreshToken":"SYNTHETIC_SWAP_REF","expiresAt":\#(oldMs),"subscriptionType":"pro"}}"#.utf8),
            service: TurnaKeychainConstants.claudeSwapService, account: "account-1-Alpha@Example.test"
        )
        await securityRunner.setSecret(
            Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_LIVE_FRESH","refreshToken":"SYNTHETIC_LIVE_REF","expiresAt":\#(freshMs),"subscriptionType":"max","rateLimitTier":"default_claude_max_20x"}}"#.utf8),
            service: TurnaKeychainConstants.claudeSharedService, account: "test-user"
        )

        let importer = ClaudeSwapImporter(
            homeDirectory: tempHome, macOSUsername: "test-user",
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: securityRunner),
            logger: TurnaLogger(logFileURL: nil)
        )
        #expect(importer.sourceName == "claude-swap" && importer.supportedProviders == [.claude])

        let candidates = try await importer.scanCandidates(now: now)
        #expect(candidates.count == 2)

        let alpha = try #require(candidates.first { $0.profile.providerAccountID == "11111111-1111-1111-1111-111111111111" })
        #expect(alpha.isCurrentlyActiveInSource && alpha.attentionMessage == nil && alpha.profile.subscriptionTier == .max20x)
        if case let .claude(creds) = alpha.credentials {
            #expect(creds.accessToken == "SYNTHETIC_LIVE_FRESH" && creds.expiresAt == now.addingTimeInterval(7200))
        } else { Issue.record("Expected fresher live credentials for alpha") }

        let beta = try #require(candidates.first { $0.profile.providerAccountID == "22222222-2222-2222-2222-222222222222" })
        #expect(beta.credentials == nil && beta.attentionMessage?.contains(".creds-2.enc") == true)

        // Strictly read-only: zero Keychain writes/deletes and untouched source files.
        let mutations = await securityRunner.mutationCounts()
        #expect(mutations.writes == 0 && mutations.deletes == 0)
        #expect(try Data(contentsOf: seqURL) == seqData)
        #expect(try Data(contentsOf: encURL) == encData)
        #expect(try Data(contentsOf: claudeJSONURL) == liveData)

        // LegacyImportMerger persists fresher credentials, reports attention item, and is idempotent.
        let turnaKeychain = InMemoryKeychainStore()
        let first = try await LegacyImportMerger.merge(candidates: candidates, existingAccounts: [], into: turnaKeychain, now: now)
        #expect(first.accounts.count == 2 && first.summary.importedCount == 2 && first.summary.requiresAttentionCount == 1)
        #expect(first.suggestedActiveIDs[.claude] == alpha.profile.id)
        if case let .claude(stored) = try await turnaKeychain.readCredentials(slotID: alpha.profile.credentialSlotID) {
            #expect(stored.accessToken == "SYNTHETIC_LIVE_FRESH")
        } else { Issue.record("Expected alpha credentials stored in Turna Keychain") }
        #expect(try await turnaKeychain.readCredentials(slotID: beta.profile.credentialSlotID) == nil)

        let second = try await LegacyImportMerger.merge(candidates: candidates, existingAccounts: first.accounts, into: turnaKeychain, now: now.addingTimeInterval(60))
        #expect(second.accounts.count == 2 && second.summary.importedCount == 0 && second.summary.skippedDuplicateCount == 2)
    }

    @Test("ClaudeSwapImporter skips .prev and backup Keychain snapshots, falling back only when primary is missing or corrupt")
    func claudeSwapImporterSkipsPrevDuplicateSlotsAndFallsBackWhenPrimaryCorrupt() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let backupDir = tempHome.appendingPathComponent(".claude-swap-backup", isDirectory: true)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)

        let seqURL = backupDir.appendingPathComponent("sequence.json")
        let seqData = Data("""
        {
          "activeAccountNumber": 1,
          "sequence": [1, 2],
          "accounts": {
            "1": {"email": "synthetic-user@example.test"},
            "2": {"email": "synthetic-missing-primary@example.test"}
          }
        }
        """.utf8)
        try seqData.write(to: seqURL)

        let securityRunner = MockSecuritySubprocessRunner()
        let primaryExpiryMs = Int64(now.addingTimeInterval(3600).timeIntervalSince1970 * 1000)
        let backupExpiryMs = Int64(now.addingTimeInterval(7200).timeIntervalSince1970 * 1000)

        func payload(_ token: String, expiresAtMs: Int64) -> Data {
            Data(#"{"claudeAiOauth":{"accessToken":"\#(token)","refreshToken":"SYNTHETIC_REF","expiresAt":\#(expiresAtMs),"subscriptionType":"max"}}"#.utf8)
        }

        // Sequence-indexed account 1: both primary and `.prev`/`.bak` exist -> keep primary only.
        await securityRunner.setSecret(
            payload("SYNTHETIC_PRIMARY_USER_1", expiresAtMs: primaryExpiryMs),
            service: TurnaKeychainConstants.claudeSwapService,
            account: "synthetic-user@example.test"
        )
        await securityRunner.setSecret(
            payload("SYNTHETIC_PREV_USER_1", expiresAtMs: backupExpiryMs),
            service: TurnaKeychainConstants.claudeSwapService,
            account: "synthetic-user@example.test.prev"
        )
        await securityRunner.setSecret(
            payload("SYNTHETIC_BAK_USER_1", expiresAtMs: backupExpiryMs),
            service: TurnaKeychainConstants.claudeSwapService,
            account: "synthetic-user@example.test.bak"
        )

        // Sequence-indexed account 2: primary slot missing, `.prev` valid -> recover under canonical email.
        await securityRunner.setSecret(
            payload("SYNTHETIC_SEQ_PREV_2", expiresAtMs: primaryExpiryMs),
            service: TurnaKeychainConstants.claudeSwapService,
            account: "synthetic-missing-primary@example.test.prev"
        )

        // Unindexed Keychain account 3: both primary and `.prev`/`.backup`/`~` exist -> keep primary only.
        await securityRunner.setSecret(
            payload("SYNTHETIC_PRIMARY_USER_3", expiresAtMs: primaryExpiryMs),
            service: TurnaKeychainConstants.claudeSwapService,
            account: "synthetic-second@example.test"
        )
        await securityRunner.setSecret(
            payload("SYNTHETIC_PREV_USER_3", expiresAtMs: backupExpiryMs),
            service: TurnaKeychainConstants.claudeSwapService,
            account: "synthetic-second@example.test.prev"
        )
        await securityRunner.setSecret(
            payload("SYNTHETIC_BACKUP_USER_3", expiresAtMs: backupExpiryMs),
            service: TurnaKeychainConstants.claudeSwapService,
            account: "synthetic-second@example.test.backup"
        )
        await securityRunner.setSecret(
            payload("SYNTHETIC_TILDE_USER_3", expiresAtMs: backupExpiryMs),
            service: TurnaKeychainConstants.claudeSwapService,
            account: "synthetic-second@example.test~"
        )

        // Unindexed Keychain account 4: primary slot corrupt, `.prev` valid -> recover under canonical email.
        await securityRunner.setSecret(
            Data("not-valid-json".utf8),
            service: TurnaKeychainConstants.claudeSwapService,
            account: "synthetic-corrupt@example.test"
        )
        await securityRunner.setSecret(
            payload("SYNTHETIC_RECOVERED_PREV_4", expiresAtMs: primaryExpiryMs),
            service: TurnaKeychainConstants.claudeSwapService,
            account: "synthetic-corrupt@example.test.prev"
        )

        // Unindexed orphan `.prev` + `.bak` snapshots with no primary -> grouped into ONE recoverable candidate.
        await securityRunner.setSecret(
            payload("SYNTHETIC_ORPHAN_PREV", expiresAtMs: backupExpiryMs),
            service: TurnaKeychainConstants.claudeSwapService,
            account: "synthetic-orphan@example.test.prev"
        )
        await securityRunner.setSecret(
            payload("SYNTHETIC_ORPHAN_BAK", expiresAtMs: primaryExpiryMs),
            service: TurnaKeychainConstants.claudeSwapService,
            account: "synthetic-orphan@example.test.bak"
        )

        let importer = ClaudeSwapImporter(
            homeDirectory: tempHome,
            macOSUsername: "test-user",
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: securityRunner),
            logger: TurnaLogger(logFileURL: nil)
        )

        let candidates = try await importer.scanCandidates(now: now)
        #expect(candidates.count == 5)

        let emails = Set(candidates.compactMap(\.profile.email))
        #expect(emails == [
            "synthetic-user@example.test",
            "synthetic-missing-primary@example.test",
            "synthetic-second@example.test",
            "synthetic-corrupt@example.test",
            "synthetic-orphan@example.test",
        ])

        for candidate in candidates {
            let email = try #require(candidate.profile.email)
            #expect(!email.hasSuffix(".prev") && !email.hasSuffix(".bak") && !email.hasSuffix(".backup") && !email.hasSuffix("~"))
            #expect(!candidate.profile.label.contains(".prev") && !candidate.profile.label.contains(".bak") && !candidate.profile.label.contains(".backup") && !candidate.profile.label.hasSuffix("~"))
            #expect(!candidate.profile.deduplicationKey.contains(".prev"))
            #expect(!candidate.id.contains(".prev"))
        }

        let byEmail = Dictionary(uniqueKeysWithValues: candidates.compactMap { candidate in
            candidate.profile.email.map { ($0, candidate) }
        })

        if case let .claude(creds1) = byEmail["synthetic-user@example.test"]?.credentials {
            #expect(creds1.accessToken == "SYNTHETIC_PRIMARY_USER_1")
        } else { Issue.record("Expected primary credentials for synthetic-user@example.test") }

        if case let .claude(creds2) = byEmail["synthetic-missing-primary@example.test"]?.credentials {
            #expect(creds2.accessToken == "SYNTHETIC_SEQ_PREV_2")
        } else { Issue.record("Expected .prev fallback credentials for synthetic-missing-primary@example.test") }

        if case let .claude(creds3) = byEmail["synthetic-second@example.test"]?.credentials {
            #expect(creds3.accessToken == "SYNTHETIC_PRIMARY_USER_3")
        } else { Issue.record("Expected primary credentials for synthetic-second@example.test") }

        if case let .claude(creds4) = byEmail["synthetic-corrupt@example.test"]?.credentials {
            #expect(creds4.accessToken == "SYNTHETIC_RECOVERED_PREV_4")
        } else { Issue.record("Expected .prev fallback credentials for synthetic-corrupt@example.test") }

        if case let .claude(creds5) = byEmail["synthetic-orphan@example.test"]?.credentials {
            #expect(creds5.accessToken == "SYNTHETIC_ORPHAN_PREV")
        } else { Issue.record("Expected grouped .prev recovery for synthetic-orphan@example.test") }

        let mutations = await securityRunner.mutationCounts()
        #expect(mutations.writes == 0 && mutations.deletes == 0)
    }

    @Test("ClaudeSwapImporter isolates distinct numbered slots sharing an email, recovers unindexed encrypted backups, and preserves .backup email domains")
    func claudeSwapImporterSlotIsolationEncryptedRecoveryAndBackupTLD() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let backupDir = tempHome.appendingPathComponent(".claude-swap-backup", isDirectory: true)
        let encDir = backupDir.appendingPathComponent("credentials", isDirectory: true)
        try FileManager.default.createDirectory(at: encDir, withIntermediateDirectories: true)

        let seqURL = backupDir.appendingPathComponent("sequence.json")
        try Data("""
        {
          "activeAccountNumber": 1,
          "sequence": [1, 3, 4],
          "accounts": {
            "1": {"email": "shared@example.test", "uuid": "11111111-1111-1111-1111-111111111111", "organizationUuid": "org-slot-1"},
            "3": {"email": "user@company.backup", "uuid": "33333333-3333-3333-3333-333333333333"},
            "4": {"email": "user@company", "uuid": "44444444-4444-4444-4444-444444444444"}
          }
        }
        """.utf8).write(to: seqURL)

        let expiryMs = Int64(now.addingTimeInterval(3600).timeIntervalSince1970 * 1000)
        func payload(_ token: String) -> Data {
            Data(#"{"claudeAiOauth":{"accessToken":"\#(token)","refreshToken":"SYNTHETIC_REF","expiresAt":\#(expiryMs),"subscriptionType":"pro"}}"#.utf8)
        }

        let securityRunner = MockSecuritySubprocessRunner()
        // Finding 1: slot #1 primary is corrupt; unindexed slot #2 `.prev` shares the same email and MUST NOT leak into slot #1.
        await securityRunner.setSecret(
            Data("corrupt-slot-1".utf8),
            service: TurnaKeychainConstants.claudeSwapService,
            account: "account-1-shared@example.test"
        )
        await securityRunner.setSecret(
            payload("SYNTHETIC_SLOT_2_PREV_TOKEN"),
            service: TurnaKeychainConstants.claudeSwapService,
            account: "account-2-shared@example.test.prev"
        )

        // Finding 3: `.backup` TLD preserved on both metadata and backup Keychain slot without merging into `user@company`.
        await securityRunner.setSecret(
            payload("SYNTHETIC_COMPANY_BACKUP_TLD"),
            service: TurnaKeychainConstants.claudeSwapService,
            account: "account-3-user@company.backup.prev"
        )
        await securityRunner.setSecret(
            payload("SYNTHETIC_COMPANY_BARE"),
            service: TurnaKeychainConstants.claudeSwapService,
            account: "account-4-user@company"
        )
        await securityRunner.setSecret(
            payload("SYNTHETIC_UNINDEXED_BACKUP_TLD"),
            service: TurnaKeychainConstants.claudeSwapService,
            account: "account-5-ops@company.backup"
        )

        // Finding 2: unindexed encrypted `.prev` backup with no primary `.enc` emits one recoverable candidate.
        try payload("SYNTHETIC_ENC_PREV_8").write(to: encDir.appendingPathComponent(".creds-8.prev.enc"))
        try Data("not-json".utf8).write(to: encDir.appendingPathComponent(".creds-8.bak.enc"))

        let importer = ClaudeSwapImporter(
            homeDirectory: tempHome,
            macOSUsername: "test-user",
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: securityRunner),
            logger: TurnaLogger(logFileURL: nil)
        )

        let candidates = try await importer.scanCandidates(now: now)
        #expect(candidates.count == 6)

        let slot1 = try #require(candidates.first { $0.profile.providerAccountID == "11111111-1111-1111-1111-111111111111" })
        #expect(slot1.credentials == nil && slot1.profile.health == .degraded)

        let slot2 = try #require(candidates.first {
            $0.profile.email == "shared@example.test" && $0.profile.providerAccountID == nil
        })
        if case let .claude(slot2Creds) = slot2.credentials {
            #expect(slot2Creds.accessToken == "SYNTHETIC_SLOT_2_PREV_TOKEN")
        } else { Issue.record("Expected slot 2 .prev credentials to remain isolated on slot 2") }

        let companyBackup = try #require(candidates.first { $0.profile.providerAccountID == "33333333-3333-3333-3333-333333333333" })
        #expect(companyBackup.profile.email == "user@company.backup")
        if case let .claude(cbCreds) = companyBackup.credentials {
            #expect(cbCreds.accessToken == "SYNTHETIC_COMPANY_BACKUP_TLD")
        } else { Issue.record("Expected credentials for user@company.backup") }

        let companyBare = try #require(candidates.first { $0.profile.providerAccountID == "44444444-4444-4444-4444-444444444444" })
        #expect(companyBare.profile.email == "user@company")

        let opsBackupTLD = try #require(candidates.first { $0.profile.email == "ops@company.backup" })
        #expect(opsBackupTLD.profile.email == "ops@company.backup")

        let enc8 = try #require(candidates.first { $0.profile.label == "Claude Swap (8)" })
        if case let .claude(encCreds) = enc8.credentials {
            #expect(encCreds.accessToken == "SYNTHETIC_ENC_PREV_8")
        } else { Issue.record("Expected .creds-8.prev.enc to emit one recoverable candidate") }
    }

    @Test("Handles macOS NSNumber/Bool bridging (0/1 vs true/false), null five_hour, negative rejection, and extra_usage edge cases")
    func usageParsingZeroOneBridgingNullFiveHourNegativeRejectionAndExtraUsage() async throws {
        let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))
        let account = makeClaudeAccount(id: "claude-edge")
        let keychain = InMemoryKeychainStore()
        try await keychain.writeCredentials(.claude(makeClaudeCredentials()), slotID: account.credentialSlotID)

        // 1. five_hour = null (Ultra weekly-only), seven_day utilization = 0 (integer 0), extra_usage disabled ->
        //    seven_day promoted to primaryWindow (604_800s), secondaryWindow == nil, partialError == nil, extraUsage == nil.
        let nullFiveHourJSON = """
        {
          "five_hour": null,
          "seven_day": {"utilization": 0, "resets_at": "2027-01-20T00:00:00Z"},
          "seven_day_sonnet": {"utilization": 1, "resets_at": null},
          "extra_usage": {"is_enabled": false, "monthly_limit": 5000, "used_credits": 100, "utilization": 2.0}
        }
        """
        let transport = MockHTTPTransport { _ in HTTPResponse(statusCode: 200, body: Data(nullFiveHourJSON.utf8)) }
        let adapter = ClaudeAdapter(
            httpTransport: transport, keychain: keychain, logger: TurnaLogger(logFileURL: nil),
            clock: { clock.now() }, jitterProvider: { 0.0 }
        )

        let snap1 = try await adapter.fetchQuota(for: account)
        let expectedSevenDayReset = ISO8601DateFormatter().date(from: "2027-01-20T00:00:00Z")
        #expect(snap1.partialError == nil)
        #expect(snap1.primaryWindow == QuotaWindow(utilization: 0.0, resetsAt: expectedSevenDayReset, windowSeconds: 604_800))
        #expect(snap1.secondaryWindow == nil)
        #expect(snap1.modelBuckets.first(where: { $0.bucketID == "seven_day_sonnet" })?.window.usedPercent == 1.0)
        #expect(snap1.extraUsage == nil)

        // 1b. five_hour = {utilization: 0.0, resets_at: null} keeps 5h as primaryWindow and 7d as secondaryWindow.
        await transport.setHandler { _ in
            HTTPResponse(statusCode: 200, body: Data(#"{"five_hour":{"utilization":0.0,"resets_at":null},"seven_day":{"utilization":22.0,"resets_at":"2027-01-20T00:00:00Z"}}"#.utf8))
        }
        let snap1b = try await adapter.fetchQuota(for: account)
        #expect(snap1b.partialError == nil)
        #expect(snap1b.primaryWindow == QuotaWindow(utilization: 0.0, resetsAt: nil, windowSeconds: 18_000))
        #expect(snap1b.secondaryWindow == QuotaWindow(utilization: 0.22, resetsAt: expectedSevenDayReset, windowSeconds: 604_800))

        // 2. five_hour with utilization: null and extra_usage missing monthly_limit -> partialError == nil, extraUsage == nil.
        await transport.setHandler { _ in
            HTTPResponse(statusCode: 200, body: Data(#"{"five_hour":{"utilization":null,"resets_at":null},"seven_day":{"utilization":15.0},"extra_usage":{"is_enabled":true,"monthly_limit":null,"used_credits":50}}"#.utf8))
        }
        let snap2 = try await adapter.fetchQuota(for: account)
        #expect(snap2.partialError == nil)
        #expect(snap2.primaryWindow == QuotaWindow(utilization: 0.0, resetsAt: nil, windowSeconds: 18_000))
        #expect(snap2.secondaryWindow?.usedPercent == 15.0)
        #expect(snap2.extraUsage == nil)

        // 3. JSON boolean true/false or negative utilization with NO valid windows/buckets/extraUsage throws invalidResponse.
        await transport.setHandler { _ in
            HTTPResponse(statusCode: 200, body: Data(#"{"five_hour":{"utilization":true},"seven_day":{"utilization":-5.0}}"#.utf8))
        }
        do {
            _ = try await adapter.fetchQuota(for: account)
            Issue.record("Expected invalidResponse when no valid windows/buckets/extraUsage exist")
        } catch let err as ProviderAdapterError {
            guard case .invalidResponse = err else { Issue.record("Unexpected: \(err)"); return }
        }

        // 3b. Partially malformed response (valid seven_day + malformed five_hour) returns snapshot with partialError != nil.
        await transport.setHandler { _ in
            HTTPResponse(statusCode: 200, body: Data(#"{"five_hour":{"utilization":true},"seven_day":{"utilization":20.0}}"#.utf8))
        }
        let snap3b = try await adapter.fetchQuota(for: account)
        #expect(snap3b.partialError != nil)
        #expect(snap3b.primaryWindow.utilization == 0.0)
        #expect(snap3b.secondaryWindow?.usedPercent == 20.0)

        // 4. Malformed non-dict five_hour with no other valid data (and empty `{}`) throws invalidResponse.
        for emptyOrMalformed in [#"{"five_hour":"not-an-object"}"#, #"{}"#] {
            await transport.setHandler { _ in
                HTTPResponse(statusCode: 200, body: Data(emptyOrMalformed.utf8))
            }
            do {
                _ = try await adapter.fetchQuota(for: account)
                Issue.record("Expected invalidResponse for \(emptyOrMalformed)")
            } catch let err as ProviderAdapterError {
                guard case .invalidResponse = err else { Issue.record("Unexpected: \(err)"); return }
            }
        }
    }

    @Test("Routes inference-only setup-tokens, pre-refreshes within 300s, retries once on 401, and classifies exact JSON auth errors")
    func setupTokenRoutingPreRefresh401RetryAndExactErrorClassification() async throws {
        let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))
        let keychain = InMemoryKeychainStore()

        // 1. Inference-only setup-token throws .unsupportedOperation when Haiku probe is disabled (no quarantine).
        let setupAcct = makeClaudeAccount(id: "claude-setup", uuid: "55555555-5555-5555-5555-555555555555")
        let setupCreds = ClaudeOAuthCredentials(
            accessToken: "SYNTHETIC_SETUP_TOKEN",
            refreshToken: "",
            expiresAt: nil,
            scopes: ["user:inference"]
        )
        try await keychain.writeCredentials(.claude(setupCreds), slotID: setupAcct.credentialSlotID)

        let setupTransport = MockHTTPTransport { _ in
            HTTPResponse(
                statusCode: 200,
                headers: [
                    "anthropic-ratelimit-unified-5h-utilization": "0.25",
                    "anthropic-ratelimit-unified-5h-reset": "1800018000",
                ]
            )
        }
        let disabledAdapter = ClaudeAdapter(
            httpTransport: setupTransport, keychain: keychain, logger: TurnaLogger(logFileURL: nil),
            clock: { clock.now() }, enableHaikuFallback: false
        )
        do {
            _ = try await disabledAdapter.fetchQuota(for: setupAcct)
            Issue.record("Expected unsupportedOperation for inference-only setup-token when Haiku probe is disabled")
        } catch let err as ProviderAdapterError {
            guard case .unsupportedOperation = err else { Issue.record("Unexpected: \(err)"); return }
        }
        #expect((await setupTransport.recordedRequests()).isEmpty)

        // When Haiku probe is enabled, inference-only setup-token routes directly to /v1/messages.
        let enabledAdapter = ClaudeAdapter(
            httpTransport: setupTransport, keychain: keychain, logger: TurnaLogger(logFileURL: nil),
            clock: { clock.now() }, enableHaikuFallback: true
        )
        let setupSnap = try await enabledAdapter.fetchQuota(for: setupAcct)
        #expect(setupSnap.source == .haikuHeaderProbe)
        #expect(abs(setupSnap.primaryWindow.usedPercent - 25.0) < 0.001)
        let haikuReq = try #require((await setupTransport.recordedRequests()).first)
        #expect(haikuReq.url == ClaudeAdapterConstants.messagesEndpoint)
        #expect(haikuReq.headers["User-Agent"] == "claude-code/\(ClaudeAdapterConstants.defaultClaudeCodeVersion)")
        let haikuBody = try #require(haikuReq.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect(haikuBody["model"] as? String == "claude-haiku-5-5")
        #expect(haikuBody["system"] as? String == "You are Claude Code, Anthropic's official CLI for Claude.")

        // 2a. Non-expired token (expiresAt = now + 120) tries /api/oauth/usage FIRST without burning a refresh grant.
        let soonExpiringAcct = makeClaudeAccount(id: "claude-soon-expiring", uuid: "66666666-5555-6666-6666-666666666666", expiresAt: clock.now().addingTimeInterval(120))
        try await keychain.writeCredentials(
            .claude(makeClaudeCredentials(access: "SYNTHETIC_SOON_ACCESS", refresh: "SYNTHETIC_SOON_REFRESH", expiresAt: clock.now().addingTimeInterval(120))),
            slotID: soonExpiringAcct.credentialSlotID
        )
        let noPreRefreshTransport = MockHTTPTransport { req in
            if req.url == ClaudeAdapterConstants.tokenRefreshEndpoint {
                Issue.record("Must not pre-refresh non-expired token before trying /api/oauth/usage")
                return HTTPResponse(statusCode: 500)
            }
            return HTTPResponse(statusCode: 200, body: Data(#"{"five_hour":{"utilization":11.0}}"#.utf8))
        }
        let noPreRefreshAdapter = ClaudeAdapter(
            httpTransport: noPreRefreshTransport, keychain: keychain, logger: TurnaLogger(logFileURL: nil),
            clock: { clock.now() }, jitterProvider: { 0.0 }
        )
        let soonSnap = try await noPreRefreshAdapter.fetchQuota(for: soonExpiringAcct)
        #expect(abs(soonSnap.primaryWindow.usedPercent - 11.0) < 0.001)
        #expect((await noPreRefreshTransport.recordedRequests()).count == 1)

        // 2b. Already-expired token (`expiresAt <= now`) pre-refreshes and preserves refresh_token_expires_at,
        //     unknown rawOAuthObjectJSON keys, and oauthAccountSnapshotJSON.
        let expiringAcct = makeClaudeAccount(id: "claude-expiring", uuid: "66666666-6666-6666-6666-666666666666", expiresAt: clock.now().addingTimeInterval(-10))
        var expiringCreds = makeClaudeCredentials(access: "SYNTHETIC_OLD_ACCESS", refresh: "SYNTHETIC_OLD_REFRESH", expiresAt: clock.now().addingTimeInterval(-10))
        expiringCreds.rawOAuthObjectJSON = #"{"accessToken":"SYNTHETIC_OLD_ACCESS","extraOAuthKey":"preserve-value","refreshToken":"SYNTHETIC_OLD_REFRESH"}"#
        expiringCreds.oauthAccountSnapshotJSON = #"{"accountUuid":"66666666-6666-6666-6666-666666666666","customOrgMeta":true}"#
        try await keychain.writeCredentials(.claude(expiringCreds), slotID: expiringAcct.credentialSlotID)

        let refreshAndUsageTransport = MockHTTPTransport { req in
            if req.url == ClaudeAdapterConstants.tokenRefreshEndpoint {
                return HTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"access_token":"SYNTHETIC_FRESH_ACCESS","refresh_token":"SYNTHETIC_FRESH_REFRESH","expires_in":7200,"refresh_token_expires_in":86400}"#.utf8)
                )
            }
            #expect(req.headers["Authorization"] == "Bearer SYNTHETIC_FRESH_ACCESS")
            return HTTPResponse(statusCode: 200, body: Data(#"{"five_hour":{"utilization":10.0}}"#.utf8))
        }
        let refreshAdapter = ClaudeAdapter(
            httpTransport: refreshAndUsageTransport, keychain: keychain, logger: TurnaLogger(logFileURL: nil),
            clock: { clock.now() }, jitterProvider: { 0.0 }
        )
        let refreshedSnap = try await refreshAdapter.fetchQuota(for: expiringAcct)
        #expect(abs(refreshedSnap.primaryWindow.usedPercent - 10.0) < 0.001)
        if case let .claude(storedAfterRefresh) = try await keychain.readCredentials(slotID: expiringAcct.credentialSlotID) {
            #expect(storedAfterRefresh.accessToken == "SYNTHETIC_FRESH_ACCESS")
            #expect(storedAfterRefresh.refreshToken == "SYNTHETIC_FRESH_REFRESH")
            #expect(storedAfterRefresh.refreshTokenExpiresAt == clock.now().addingTimeInterval(86_400))
            #expect(storedAfterRefresh.oauthAccountSnapshotJSON == expiringCreds.oauthAccountSnapshotJSON)
            let rawDict = try #require(storedAfterRefresh.rawOAuthObjectJSON?.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
            #expect(rawDict["extraOAuthKey"] as? String == "preserve-value")
            #expect(rawDict["refreshTokenExpiresAt"] != nil)
        } else {
            Issue.record("Expected refreshed credentials stored in Keychain")
        }

        // 3. HTTP 401 on /usage triggers ONE refresh and retries; bare 401 after refresh NEVER quarantines.
        let retryAcct = makeClaudeAccount(id: "claude-401-retry", uuid: "77777777-7777-7777-7777-777777777777", expiresAt: clock.now().addingTimeInterval(7200))
        try await keychain.writeCredentials(.claude(makeClaudeCredentials(access: "SYNTHETIC_STALE_401", refresh: "SYNTHETIC_VALID_REF", expiresAt: clock.now().addingTimeInterval(7200))), slotID: retryAcct.credentialSlotID)

        let retryTransport = MockHTTPTransport { req in
            if req.url == ClaudeAdapterConstants.tokenRefreshEndpoint {
                return HTTPResponse(statusCode: 200, body: Data(#"{"access_token":"SYNTHETIC_RETRIED_ACCESS","refresh_token":"SYNTHETIC_VALID_REF_2","expires_in":7200}"#.utf8))
            }
            if req.headers["Authorization"] == "Bearer SYNTHETIC_STALE_401" {
                return HTTPResponse(statusCode: 401, body: Data(#"{"error":{"type":"authentication_error","message":"This message mentions invalid_grant in free text only"}}"#.utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(#"{"five_hour":{"utilization":22.0}}"#.utf8))
        }
        let retryAdapter = ClaudeAdapter(
            httpTransport: retryTransport, keychain: keychain, logger: TurnaLogger(logFileURL: nil),
            clock: { clock.now() }, jitterProvider: { 0.0 }
        )
        let retriedSnap = try await retryAdapter.fetchQuota(for: retryAcct)
        #expect(abs(retriedSnap.primaryWindow.usedPercent - 22.0) < 0.001)

        // Bare 401 even after refresh must return transientNetwork, NOT quarantinable.
        await retryTransport.setHandler { req in
            if req.url == ClaudeAdapterConstants.tokenRefreshEndpoint {
                return HTTPResponse(statusCode: 200, body: Data(#"{"access_token":"SYNTHETIC_STILL_401","refresh_token":"SYNTHETIC_VALID_REF_3","expires_in":7200}"#.utf8))
            }
            return HTTPResponse(statusCode: 401, body: Data(#"{"error":{"type":"authentication_error","message":"invalid_grant mentioned in prose"}}"#.utf8))
        }
        do {
            _ = try await retryAdapter.fetchQuota(for: retryAcct)
            Issue.record("Expected non-quarantinable error on persistent bare 401")
        } catch let err as ProviderAdapterError {
            guard case .transientNetwork = err else { Issue.record("Bare 401 after refresh must not quarantine; got \(err)"); return }
        }

        // 4. invalid_client -> transientNetwork (never quarantine); 403 oauth_not_allowed_for_organization -> quarantinable(.validationBlocked).
        await retryTransport.setHandler { _ in
            HTTPResponse(statusCode: 400, body: Data(#"{"error":"invalid_client","error_description":"Client mismatch"}"#.utf8))
        }
        do {
            _ = try await retryAdapter.refreshCredentialsIfNeeded(for: retryAcct, isActive: false, force: true, now: clock.now())
            Issue.record("Expected transientNetwork for invalid_client")
        } catch let err as ProviderAdapterError {
            guard case .transientNetwork = err else { Issue.record("invalid_client must not quarantine; got \(err)"); return }
        }

        await retryTransport.setHandler { _ in
            HTTPResponse(
                statusCode: 403,
                body: Data(#"{"error":{"type":"permission_error","message":"Blocked","details":{"error_code":"oauth_not_allowed_for_organization"}}}"#.utf8)
            )
        }
        do {
            _ = try await retryAdapter.fetchQuota(for: retryAcct)
            Issue.record("Expected quarantinable(.validationBlocked) for 403 oauth_not_allowed_for_organization")
        } catch let err as ProviderAdapterError {
            guard case let .quarantinable(reason, _) = err else { Issue.record("Unexpected: \(err)"); return }
            #expect(reason == .validationBlocked)
        }
    }

    @Test("Profile enforces ultra/orgType tier precedence, UUID guard, label update from email, 401 refresh retry, and 15m failure backoff")
    func profileTierPrecedenceUUIDGuardLabelUpdateAndFailureBackoff() async throws {
        let baseTime = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()

        // 1. Live organization_type ("claude_pro") beats stale credentials.subscriptionType ("max") & rateLimitTier ("default_claude_max_20x");
        //    label equal to email updates to display_name.
        let proAcct = makeClaudeAccount(
            id: "claude-downgraded",
            label: "downgraded@example.test",
            email: "downgraded@example.test",
            uuid: "88888888-8888-8888-8888-888888888888",
            orgID: "org-pro"
        )
        let staleMaxCreds = ClaudeOAuthCredentials(
            accessToken: "SYNTHETIC_PRO_ACCESS",
            refreshToken: "SYNTHETIC_PRO_REFRESH",
            expiresAt: baseTime.addingTimeInterval(7200),
            scopes: ["user:inference", "user:profile"],
            subscriptionType: "max",
            rateLimitTier: "default_claude_max_20x"
        )
        try await keychain.writeCredentials(.claude(staleMaxCreds), slotID: proAcct.credentialSlotID)

        let transport = MockHTTPTransport { _ in
            HTTPResponse(
                statusCode: 200,
                body: Data("""
                {
                  "account": {"uuid": "88888888-8888-8888-8888-888888888888", "email": "downgraded@example.test", "display_name": "Pro Display"},
                  "organization": {"uuid": "org-pro", "name": "Pro Org", "organization_type": "claude_pro"}
                }
                """.utf8)
            )
        }
        let adapter = ClaudeAdapter(httpTransport: transport, keychain: keychain, logger: TurnaLogger(logFileURL: nil), clock: { baseTime })
        let updatedPro = try await adapter.fetchProfileIfNeeded(for: proAcct, force: true, now: baseTime)
        #expect(updatedPro.subscriptionTier == .pro)
        #expect(updatedPro.label == "Pro Display")

        // 2. plan_display_name containing "ultra" maps to .ultra; custom alias label is preserved.
        let ultraAcct = makeClaudeAccount(
            id: "claude-ultra",
            label: "My Custom Alias",
            email: "ultra@example.test",
            uuid: "99999999-9999-9999-9999-999999999999",
            orgID: "org-ultra"
        )
        try await keychain.writeCredentials(.claude(makeClaudeCredentials(expiresAt: baseTime.addingTimeInterval(7200))), slotID: ultraAcct.credentialSlotID)
        await transport.setHandler { _ in
            HTTPResponse(
                statusCode: 200,
                body: Data("""
                {
                  "account": {"uuid": "99999999-9999-9999-9999-999999999999", "email": "ultra@example.test", "display_name": "Ultra User"},
                  "organization": {"uuid": "org-ultra", "name": "Ultra Org", "organization_type": "claude_max", "plan_display_name": "Claude Ultra"}
                }
                """.utf8)
            )
        }
        let updatedUltra = try await adapter.fetchProfileIfNeeded(for: ultraAcct, force: true, now: baseTime)
        #expect(updatedUltra.subscriptionTier == .ultra)
        #expect(updatedUltra.label == "My Custom Alias")

        // 3. Mismatched account.uuid refuses to mutate and throws invalidResponse.
        let guardedAcct = makeClaudeAccount(id: "claude-guard", uuid: "aaaaaaaa-1111-1111-1111-111111111111")
        try await keychain.writeCredentials(.claude(makeClaudeCredentials(expiresAt: baseTime.addingTimeInterval(7200))), slotID: guardedAcct.credentialSlotID)
        await transport.setHandler { _ in
            HTTPResponse(
                statusCode: 200,
                body: Data("""
                {
                  "account": {"uuid": "bbbbbbbb-2222-2222-2222-222222222222", "email": "wrong@example.test", "display_name": "Wrong User"},
                  "organization": {"uuid": "org-wrong", "organization_type": "claude_enterprise"}
                }
                """.utf8)
            )
        }
        do {
            _ = try await adapter.fetchProfileIfNeeded(for: guardedAcct, force: true, now: baseTime)
            Issue.record("Expected invalidResponse on account.uuid mismatch")
        } catch let err as ProviderAdapterError {
            guard case .invalidResponse = err else { Issue.record("Unexpected: \(err)"); return }
        }

        // 4. 15-minute failure backoff skips HTTP calls within 900s when force == false, then retries after 900s.
        let backoffAcct = makeClaudeAccount(id: "claude-prof-backoff", uuid: "cccccccc-3333-3333-3333-333333333333")
        try await keychain.writeCredentials(.claude(makeClaudeCredentials(expiresAt: baseTime.addingTimeInterval(7200))), slotID: backoffAcct.credentialSlotID)
        await transport.setHandler { _ in HTTPResponse(statusCode: 500) }
        do {
            _ = try await adapter.fetchProfileIfNeeded(for: backoffAcct, force: false, now: baseTime)
            Issue.record("Expected transientNetwork on 500")
        } catch is ProviderAdapterError {}

        let countAfterFail = (await transport.recordedRequests()).count
        let skipped = try await adapter.fetchProfileIfNeeded(for: backoffAcct, force: false, now: baseTime.addingTimeInterval(300))
        #expect(skipped == backoffAcct)
        #expect((await transport.recordedRequests()).count == countAfterFail)

        // After 15 minutes (901s), retries and recovers on 200.
        await transport.setHandler { _ in
            HTTPResponse(
                statusCode: 200,
                body: Data(#"{"account":{"uuid":"cccccccc-3333-3333-3333-333333333333","email":"recovered@example.test"},"organization":{"organization_type":"claude_team"}}"#.utf8)
            )
        }
        let recovered = try await adapter.fetchProfileIfNeeded(for: backoffAcct, force: false, now: baseTime.addingTimeInterval(901))
        #expect(recovered.subscriptionTier == .team)
        #expect((await transport.recordedRequests()).count == countAfterFail + 1)

        // 5. HTTP 401 (or expired token) on /api/oauth/profile NEVER triggers an OAuth refresh grant.
        let profile401Acct = makeClaudeAccount(
            id: "claude-prof-401",
            uuid: "cccccccc-4444-4444-4444-444444444444",
            expiresAt: baseTime.addingTimeInterval(-60)
        )
        try await keychain.writeCredentials(
            .claude(makeClaudeCredentials(access: "SYNTHETIC_PROF_401_OLD", refresh: "SYNTHETIC_PROF_REF", expiresAt: baseTime.addingTimeInterval(-60))),
            slotID: profile401Acct.credentialSlotID
        )
        let reqsBeforeProfile401 = (await transport.recordedRequests()).count
        await transport.setHandler { req in
            if req.url == ClaudeAdapterConstants.tokenRefreshEndpoint {
                Issue.record("Must never call /v1/oauth/token solely for /api/oauth/profile")
                return HTTPResponse(statusCode: 500)
            }
            return HTTPResponse(statusCode: 401, body: Data(#"{"error":{"type":"authentication_error","message":"Expired"}}"#.utf8))
        }
        do {
            _ = try await adapter.fetchProfileIfNeeded(for: profile401Acct, force: true, now: baseTime)
            Issue.record("Expected transientNetwork on 401 from /api/oauth/profile without refresh")
        } catch let err as ProviderAdapterError {
            guard case .transientNetwork = err else { Issue.record("Unexpected: \(err)"); return }
        }
        let reqsAfterProfile401 = (await transport.recordedRequests()).dropFirst(reqsBeforeProfile401)
        #expect(reqsAfterProfile401.count == 1)
        #expect(reqsAfterProfile401.first?.url == ClaudeAdapterConstants.profileEndpoint)
    }

    @Test("Haiku probe handles rejected status + unified-reset, 429 Retry-After floors/caps, and 5xx Retry-After")
    func haikuRejectedHeadersRetryAfterFloorsCapsAnd5xxRetryAfter() async throws {
        let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))
        let acct1 = makeClaudeAccount(id: "claude-haiku-rej", uuid: "dddddddd-1111-1111-1111-111111111111")
        let acct2 = makeClaudeAccount(id: "claude-rl-zero", uuid: "dddddddd-2222-2222-2222-222222222222")
        let acct3 = makeClaudeAccount(id: "claude-rl-cap", uuid: "dddddddd-3333-3333-3333-333333333333")
        let acct4 = makeClaudeAccount(id: "claude-5xx-ra", uuid: "dddddddd-4444-4444-4444-444444444444")
        let keychain = InMemoryKeychainStore()
        for acct in [acct1, acct2, acct3, acct4] {
            try await keychain.writeCredentials(.claude(makeClaudeCredentials()), slotID: acct.credentialSlotID)
        }

        // 1. Haiku probe handles anthropic-ratelimit-unified-status == "rejected" + anthropic-ratelimit-unified-reset.
        let resetUnix = Int(clock.now().addingTimeInterval(3600).timeIntervalSince1970)
        let haikuTransport = MockHTTPTransport { _ in
            HTTPResponse(
                statusCode: 429,
                headers: [
                    "anthropic-ratelimit-unified-status": "rejected",
                    "anthropic-ratelimit-unified-reset": "\(resetUnix)",
                ]
            )
        }
        let haikuAdapter = ClaudeAdapter(
            httpTransport: haikuTransport, keychain: keychain, logger: TurnaLogger(logFileURL: nil),
            clock: { clock.now() }, enableHaikuFallback: true, jitterProvider: { 0.0 }
        )
        let rejSnap = try await haikuAdapter.probeQuotaViaHaikuHeaders(for: acct1, now: clock.now())
        #expect(rejSnap.source == .haikuHeaderProbe)
        #expect(rejSnap.primaryWindow.utilization == 1.0)
        #expect(rejSnap.primaryWindow.resetsAt == Date(timeIntervalSince1970: TimeInterval(resetUnix)))

        // 2. 429 with Retry-After <= 0 uses 300s floor; Retry-After: 9000 caps at 4500s; 503 honors Retry-After.
        let rlTransport = MockHTTPTransport { _ in HTTPResponse(statusCode: 429, headers: ["Retry-After": "0"]) }
        let rlAdapter = ClaudeAdapter(
            httpTransport: rlTransport, keychain: keychain, logger: TurnaLogger(logFileURL: nil),
            clock: { clock.now() }, jitterProvider: { 0.0 }
        )
        do {
            _ = try await rlAdapter.fetchQuota(for: acct2)
            Issue.record("Expected 429")
        } catch let err as ProviderAdapterError {
            guard case let .rateLimited(retryAfter, _) = err else { Issue.record("Unexpected: \(err)"); return }
            #expect(retryAfter == 300.0)
        }

        await rlTransport.setHandler { _ in HTTPResponse(statusCode: 429, headers: ["Retry-After": "9000"]) }
        do {
            _ = try await rlAdapter.fetchQuota(for: acct3)
            Issue.record("Expected 429")
        } catch let err as ProviderAdapterError {
            guard case let .rateLimited(retryAfter, _) = err else { Issue.record("Unexpected: \(err)"); return }
            #expect(retryAfter == 4500.0)
        }

        await rlTransport.setHandler { _ in HTTPResponse(statusCode: 503, headers: ["Retry-After": "45"]) }
        do {
            _ = try await rlAdapter.fetchQuota(for: acct4)
            Issue.record("Expected rateLimited for 503 with Retry-After")
        } catch let err as ProviderAdapterError {
            guard case let .rateLimited(retryAfter, _) = err else { Issue.record("Unexpected: \(err)"); return }
            #expect(retryAfter == 50.0)
        }
    }

    @Test("Save-Before-Switch detects refreshToken rotation, captures oauthAccountSnapshotJSON, propagates vault write errors, and observeExternalLiveState returns .unchanged on empty knownAccounts")
    func saveBeforeSwitchFidelityAndObserveExternalLiveStateEmptyGuard() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let prev = makeClaudeAccount(id: "claude-prev", label: "Prev", email: "prev@example.test", uuid: "eeeeeeee-1111-1111-1111-111111111111", expiresAt: now.addingTimeInterval(7200))
        let next = makeClaudeAccount(id: "claude-next", label: "Next", email: "next@example.test", uuid: "eeeeeeee-2222-2222-2222-222222222222", expiresAt: now.addingTimeInterval(7200))

        let failingKeychain = FailingWriteKeychainStore()
        try await failingKeychain.writeCredentials(.claude(makeClaudeCredentials(access: "SYNTHETIC_PREV_A", refresh: "SYNTHETIC_PREV_REF_1", expiresAt: now.addingTimeInterval(7200))), slotID: prev.credentialSlotID)
        try await failingKeychain.writeCredentials(.claude(makeClaudeCredentials(access: "SYNTHETIC_NEXT_A", refresh: "SYNTHETIC_NEXT_REF_1", expiresAt: now.addingTimeInterval(7200))), slotID: next.credentialSlotID)

        let fresherExpiryMs = Int64(now.addingTimeInterval(7800).timeIntervalSince1970 * 1000)
        let securityRunner = MockSecuritySubprocessRunner()
        await securityRunner.setSecret(
            Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_PREV_A","refreshToken":"SYNTHETIC_PREV_REF_ROTATED","expiresAt":\#(fresherExpiryMs)}}"#.utf8),
            service: TurnaKeychainConstants.claudeSharedService,
            account: "test-user"
        )
        let claudeJSONURL = tempHome.appendingPathComponent(".claude.json")
        try Data(#"{"oauthAccount":{"accountUuid":"eeeeeeee-1111-1111-1111-111111111111","emailAddress":"prev@example.test","hasExtraUsageEnabled":true,"billingType":"stripe"}}"#.utf8)
            .write(to: claudeJSONURL)

        let adapter = ClaudeAdapter(
            httpTransport: MockHTTPTransport { _ in HTTPResponse(statusCode: 200) },
            keychain: failingKeychain,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: securityRunner),
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: tempHome,
            macOSUsername: "test-user",
            clock: { now }
        )

        // 1. observeExternalLiveState returns .unchanged when knownAccounts is empty.
        let emptyObs = try await adapter.observeExternalLiveState(
            expectedActive: nil,
            knownAccounts: [],
            recordedFingerprints: [:],
            now: now
        )
        #expect(emptyObs == .unchanged)

        // 2. When vault write fails during Save-Before-Switch, switch MUST abort with switchTransactionFailed (not swallow with try?).
        await failingKeychain.setFailWrites(true)
        do {
            _ = try await adapter.performAtomicSwitch(to: next, knownAccounts: [prev, next], now: now)
            Issue.record("Expected Save-Before-Switch vault write failure to abort switch")
        } catch let err as ProviderAdapterError {
            guard case let .switchTransactionFailed(step, rolledBack, _) = err else { Issue.record("Unexpected: \(err)"); return }
            #expect(step == "save-before-switch" && rolledBack == true)
        }

        // 3. When vault write succeeds, rotated refreshToken (same expiresAt) + oauthAccountSnapshotJSON are saved back to prev slot.
        await failingKeychain.setFailWrites(false)
        _ = try await adapter.performAtomicSwitch(to: next, knownAccounts: [prev, next], now: now)
        if case let .claude(savedPrev) = try await failingKeychain.readCredentials(slotID: prev.credentialSlotID) {
            #expect(savedPrev.refreshToken == "SYNTHETIC_PREV_REF_ROTATED")
            #expect(savedPrev.oauthAccountSnapshotJSON?.contains("stripe") == true)
            #expect(savedPrev.oauthAccountSnapshotJSON?.contains("hasExtraUsageEnabled") == true)
        } else {
            Issue.record("Expected Save-Before-Switch to persist rotated refreshToken and oauthAccountSnapshotJSON")
        }
    }

    @Test("ClaudeSwapImporter base64-decodes .enc, prefers fresher .enc over Keychain, parses disabled/alias, enriches from configs/, and falls back to .credentials.json when Keychain lacks claudeAiOauth")
    func claudeSwapImporterBase64EncFresherDisabledAliasConfigsAndCredentialsFallback() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let backupDir = tempHome.appendingPathComponent(".claude-swap-backup", isDirectory: true)
        let encDir = backupDir.appendingPathComponent("credentials", isDirectory: true)
        let configsDir = backupDir.appendingPathComponent("configs", isDirectory: true)
        let claudeDir = tempHome.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: encDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: configsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)

        let seqURL = backupDir.appendingPathComponent("sequence.json")
        try Data("""
        {
          "activeAccountNumber": 1,
          "sequence": [1, 2],
          "accounts": {
            "1": {"email": "work@example.test", "uuid": "11111111-aaaa-1111-1111-111111111111", "alias": "Work Primary"},
            "2": {"email": "paused@example.test", "uuid": "22222222-bbbb-2222-2222-222222222222", "disabled": true}
          }
        }
        """.utf8).write(to: seqURL)

        let staleMs = Int64(now.addingTimeInterval(1800).timeIntervalSince1970 * 1000)
        let freshMs = Int64(now.addingTimeInterval(9000).timeIntervalSince1970 * 1000)

        // Slot 1: Keychain has stale token; Base64-encoded `.creds-1.enc` has fresher token!
        let securityRunner = MockSecuritySubprocessRunner()
        await securityRunner.setSecret(
            Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_KC_STALE","refreshToken":"SYNTHETIC_REF_STALE","expiresAt":\#(staleMs),"subscriptionType":"pro"}}"#.utf8),
            service: TurnaKeychainConstants.claudeSwapService,
            account: "account-1-work@example.test"
        )
        let freshEncJSON = Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_B64_FRESH","refreshToken":"SYNTHETIC_REF_FRESH","expiresAt":\#(freshMs),"subscriptionType":"max","rateLimitTier":"default_claude_max_20x"}}"#.utf8)
        try Data(freshEncJSON.base64EncodedString().utf8).write(to: encDir.appendingPathComponent(".creds-1.enc"))

        // Slot 2: disabled account with valid base64 `.creds-2.enc` and slot config backup enriching metadata & tier.
        let slot2EncJSON = Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_DISABLED_ACCESS","refreshToken":"SYNTHETIC_DISABLED_REF","expiresAt":\#(freshMs)}}"#.utf8)
        try Data(slot2EncJSON.base64EncodedString().utf8).write(to: encDir.appendingPathComponent(".creds-2.enc"))

        try Data("""
        {
          "oauthAccount": {
            "accountUuid": "11111111-aaaa-1111-1111-111111111111",
            "emailAddress": "work@example.test",
            "displayName": "Work Display",
            "organizationUuid": "org-work-1",
            "organizationName": "Work Corp",
            "organizationRole": "owner",
            "workspaceRole": "developer",
            "hasExtraUsageEnabled": true
          }
        }
        """.utf8).write(to: configsDir.appendingPathComponent(".claude-config-1-work@example.test.json"))

        try Data("""
        {
          "oauthAccount": {
            "accountUuid": "22222222-bbbb-2222-2222-222222222222",
            "emailAddress": "paused@example.test",
            "displayName": "Paused Display",
            "organizationUuid": "org-paused-2",
            "organizationName": "Paused Team",
            "organizationRole": "member",
            "workspaceRole": "viewer",
            "organizationType": "claude_team"
          }
        }
        """.utf8).write(to: configsDir.appendingPathComponent(".claude-config-2-paused@example.test.json"))

        // Live Keychain has ONLY `mcpOAuth` (no `claudeAiOauth`) -> scanLiveFallback must fall back to `~/.claude/.credentials.json`!
        await securityRunner.setSecret(
            Data(#"{"mcpOAuth":{"srv":{"token":"SYNTHETIC_MCP_ONLY"}}}"#.utf8),
            service: TurnaKeychainConstants.claudeSharedService,
            account: "test-user"
        )
        try Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_LIVE_FILE_FALLBACK","refreshToken":"SYNTHETIC_LIVE_FILE_REF","expiresAt":\#(freshMs),"subscriptionType":"pro"}}"#.utf8)
            .write(to: claudeDir.appendingPathComponent(".credentials.json"))
        try Data(#"{"oauthAccount":{"accountUuid":"33333333-cccc-3333-3333-333333333333","emailAddress":"livefile@example.test","displayName":"Live File User","customFlag":42}}"#.utf8)
            .write(to: tempHome.appendingPathComponent(".claude.json"))

        let importer = ClaudeSwapImporter(
            homeDirectory: tempHome,
            macOSUsername: "test-user",
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: securityRunner),
            logger: TurnaLogger(logFileURL: nil)
        )

        let candidates = try await importer.scanCandidates(now: now)
        #expect(candidates.count == 3)

        let work = try #require(candidates.first { $0.profile.providerAccountID == "11111111-aaaa-1111-1111-111111111111" })
        #expect(work.profile.label == "Work Primary")
        #expect(work.profile.organizationRole == "owner")
        #expect(work.profile.workspaceRole == "developer")
        #expect(work.profile.subscriptionTier == .max20x)
        #expect(work.profile.isEnabled == true && work.profile.health == .ready)
        if case let .claude(workCreds) = work.credentials {
            #expect(workCreds.accessToken == "SYNTHETIC_B64_FRESH")
            #expect(workCreds.oauthAccountSnapshotJSON?.contains("hasExtraUsageEnabled") == true)
        } else { Issue.record("Expected fresher base64 .enc credentials for work slot") }

        let paused = try #require(candidates.first { $0.profile.providerAccountID == "22222222-bbbb-2222-2222-222222222222" })
        #expect(paused.profile.isEnabled == false && paused.profile.health == .disabled)
        #expect(paused.profile.label == "Paused Display")
        #expect(paused.profile.organizationRole == "member")
        #expect(paused.profile.workspaceRole == "viewer")
        #expect(paused.profile.subscriptionTier == .team)
        if case let .claude(pausedCreds) = paused.credentials {
            #expect(pausedCreds.accessToken == "SYNTHETIC_DISABLED_ACCESS")
            #expect(pausedCreds.oauthAccountSnapshotJSON?.contains("Paused Team") == true)
        } else { Issue.record("Expected base64 .enc credentials for disabled slot") }

        let liveFile = try #require(candidates.first { $0.profile.providerAccountID == "33333333-cccc-3333-3333-333333333333" })
        #expect(liveFile.isCurrentlyActiveInSource == true)
        if case let .claude(liveCreds) = liveFile.credentials {
            #expect(liveCreds.accessToken == "SYNTHETIC_LIVE_FILE_FALLBACK")
            #expect(liveCreds.oauthAccountSnapshotJSON?.contains("customFlag") == true)
        } else { Issue.record("Expected fallback to ~/.claude/.credentials.json when live Keychain lacked claudeAiOauth") }

        let mutations = await securityRunner.mutationCounts()
        #expect(mutations.writes == 0 && mutations.deletes == 0)
    }

    @Test("Usage ?cedar_ember=1 falls back on 400 and non-scope 403, keeps scope 403 fatal, parses cedar_ember ResetCreditsInfo, and filters reservedKeys and limits")
    func usageCedarEmberFallbackResetCreditsAndLimitsFiltering() async throws {
        let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))
        let account = makeClaudeAccount(id: "claude-cedar", uuid: "12121212-1111-1111-1111-111111111111")
        let keychain = InMemoryKeychainStore()
        try await keychain.writeCredentials(.claude(makeClaudeCredentials()), slotID: account.credentialSlotID)

        // 1. Parse cedar_ember grants + eligible into ResetCreditsInfo; ignore seven_day_breakdown/cedar_ember/iguana_necktie;
        //    filter limits "all-models"/"All models" and non-weekly groups.
        let cedarJSON = """
        {
          "five_hour": {"utilization": 15.0, "resets_at": "2027-01-15T12:00:00Z"},
          "seven_day": {"utilization": 40.0, "resets_at": "2027-01-20T00:00:00Z"},
          "seven_day_breakdown": {"utilization": 99.0},
          "iguana_necktie": {"utilization": 88.0},
          "cedar_ember": {
            "eligible": true,
            "grants": [
              {"id": "grant-later", "expires_at": "2027-03-01T00:00:00Z", "consumed_at": null},
              {"id": "grant-soonest", "expires_at": "2027-02-10T00:00:00Z", "consumed_at": null},
              {"id": "grant-used", "expires_at": "2027-02-05T00:00:00Z", "consumed_at": "2027-01-10T08:00:00Z"}
            ]
          },
          "limits": [
            {"type": "weekly_scoped", "group": "weekly", "percent": 50.0, "scope": {"model": {"id": "all-models", "display_name": "All models"}}},
            {"type": "weekly_scoped", "group": "five_hour", "percent": 30.0, "scope": {"model": {"id": "claude-opus-4-6", "display_name": "Opus 4.6"}}},
            {"type": "weekly_scoped", "group": "weekly", "percent": 19.0, "scope": {"model": {"id": "claude-sonnet-4-6", "display_name": "Sonnet 4.6"}}}
          ]
        }
        """
        let transport = MockHTTPTransport { _ in HTTPResponse(statusCode: 200, body: Data(cedarJSON.utf8)) }
        let adapter = ClaudeAdapter(
            httpTransport: transport, keychain: keychain, logger: TurnaLogger(logFileURL: nil),
            clock: { clock.now() }, jitterProvider: { 0.0 }
        )

        let snap = try await adapter.fetchQuota(for: account)
        #expect(snap.modelBuckets.map(\.bucketID) == ["weekly_scoped_claude_sonnet_4_6"])
        let expectedNextExp = ISO8601DateFormatter().date(from: "2027-02-10T00:00:00Z")
        let expectedLastConsumed = ISO8601DateFormatter().date(from: "2027-01-10T08:00:00Z")
        #expect(snap.resetCredits == ResetCreditsInfo(
            availableCount: 2,
            expiresAt: expectedNextExp,
            lastConsumedAt: expectedLastConsumed,
            autoConsumeEligible: true,
            nextCreditID: "grant-soonest"
        ))

        // 2. HTTP 400 on ?cedar_ember=1 falls back to bare /api/oauth/usage.
        await transport.setHandler { req in
            if req.url == ClaudeAdapterConstants.usageCedarEmberEndpoint {
                return HTTPResponse(statusCode: 400, body: Data(#"{"error":{"type":"invalid_request_error","message":"Unsupported query"}}"#.utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(#"{"five_hour":{"utilization":25.0}}"#.utf8))
        }
        let fallback400 = try await adapter.fetchQuota(for: account)
        #expect(abs(fallback400.primaryWindow.usedPercent - 25.0) < 0.001)

        // 3. Non-scope HTTP 403 on ?cedar_ember=1 falls back to bare /api/oauth/usage.
        await transport.setHandler { req in
            if req.url == ClaudeAdapterConstants.usageCedarEmberEndpoint {
                return HTTPResponse(statusCode: 403, body: Data(#"{"error":{"type":"permission_error","message":"Feature flag disabled"}}"#.utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(#"{"five_hour":{"utilization":31.0}}"#.utf8))
        }
        let fallback403 = try await adapter.fetchQuota(for: account)
        #expect(abs(fallback403.primaryWindow.usedPercent - 31.0) < 0.001)

        // 4. Scope HTTP 403 does NOT fall back to bare /api/oauth/usage.
        let beforeScope403 = (await transport.recordedRequests()).count
        await transport.setHandler { _ in
            HTTPResponse(statusCode: 403, body: Data(#"{"error":{"type":"permission_error","code":"insufficient_scope","message":"Missing user:profile scope"}}"#.utf8))
        }
        do {
            _ = try await adapter.fetchQuota(for: account)
            Issue.record("Expected scope 403 error without fallback")
        } catch let err as ProviderAdapterError {
            guard case .invalidResponse = err else { Issue.record("Unexpected: \(err)"); return }
        }
        #expect((await transport.recordedRequests()).count == beforeScope403 + 1)
    }

    @Test("Safe single-use refresh: inactive live adoption, rotated live refresh+writeback, mid-flight invalid_grant -> transientNetwork, and non-coalescing force/isActive")
    func safeSingleUseRefreshLiveCoordinationAndMidFlightInvalidGrant() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let securityRunner = MockSecuritySubprocessRunner()
        let claudeDir = tempHome.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)

        // 1. Inactive account matches live `~/.claude/.credentials.json` via refreshToken with expiresAt > now + 60 -> adopts without HTTP refresh.
        let acct1 = makeClaudeAccount(id: "claude-live-file-adopt", uuid: "21212121-1111-1111-1111-111111111111", orgID: "org-adopt", expiresAt: now.addingTimeInterval(30))
        try await keychain.writeCredentials(
            .claude(makeClaudeCredentials(access: "SYNTHETIC_STALE", refresh: "SYNTHETIC_SHARED_REF", expiresAt: now.addingTimeInterval(30))),
            slotID: acct1.credentialSlotID
        )
        let liveFreshExp = now.addingTimeInterval(3600)
        let liveFreshMs = Int64(liveFreshExp.timeIntervalSince1970 * 1000)
        try Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_FILE_FRESH","refreshToken":"SYNTHETIC_SHARED_REF","expiresAt":\#(liveFreshMs)}}"#.utf8)
            .write(to: claudeDir.appendingPathComponent(".credentials.json"))

        let transport = MockHTTPTransport { _ in HTTPResponse(statusCode: 500) }
        let adapter = ClaudeAdapter(
            httpTransport: transport, keychain: keychain,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: securityRunner),
            logger: TurnaLogger(logFileURL: nil), homeDirectory: tempHome, macOSUsername: "test-user", clock: { now }
        )

        let adopted1 = try await adapter.refreshCredentialsIfNeeded(for: acct1, isActive: false, force: false, now: now)
        #expect((await transport.recordedRequests()).isEmpty)
        #expect(adopted1.tokenExpiresAt == liveFreshExp)

        // 2. Live rotated refreshToken and still needs refresh (expiresAt <= now + 60) -> refreshes using live's rotated refreshToken and writes back to live!
        let expiringSoonMs = Int64(now.addingTimeInterval(20).timeIntervalSince1970 * 1000)
        try Data(#"{"oauthAccount":{"accountUuid":"21212121-1111-1111-1111-111111111111","organizationUuid":"org-adopt","emailAddress":"alpha@example.test"}}"#.utf8)
            .write(to: tempHome.appendingPathComponent(".claude.json"))
        await securityRunner.setSecret(
            Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_LIVE_OLD","refreshToken":"SYNTHETIC_LIVE_ROTATED_REF","expiresAt":\#(expiringSoonMs)}}"#.utf8),
            service: TurnaKeychainConstants.claudeSharedService,
            account: "test-user"
        )
        try await keychain.writeCredentials(
            .claude(makeClaudeCredentials(access: "SYNTHETIC_VAULT_OLD", refresh: "SYNTHETIC_VAULT_OLD_REF", expiresAt: now.addingTimeInterval(20))),
            slotID: acct1.credentialSlotID
        )
        await transport.setHandler { req in
            let bodyDict = (try? JSONSerialization.jsonObject(with: req.body ?? Data())) as? [String: String]
            #expect(bodyDict?["refresh_token"] == "SYNTHETIC_LIVE_ROTATED_REF")
            return HTTPResponse(statusCode: 200, body: Data(#"{"access_token":"SYNTHETIC_ROTATED_ACCESS_3","refresh_token":"SYNTHETIC_ROTATED_REF_3","expires_in":7200}"#.utf8))
        }
        _ = try await adapter.refreshCredentialsIfNeeded(for: acct1, isActive: false, force: false, now: now)
        let writtenLiveKC = try #require(await securityRunner.secret(service: TurnaKeychainConstants.claudeSharedService, account: "test-user"))
        let writtenLiveJSON = try #require(JSONSerialization.jsonObject(with: writtenLiveKC) as? [String: Any])
        #expect((writtenLiveJSON["claudeAiOauth"] as? [String: Any])?["refreshToken"] as? String == "SYNTHETIC_ROTATED_REF_3")

        // 3. On invalid_grant, if live/vault refreshToken changed mid-flight, throw .transientNetwork instead of .quarantinable.
        let midFlightAcct = makeClaudeAccount(id: "claude-midflight", uuid: "31313131-1111-1111-1111-111111111111", orgID: "org-mid", expiresAt: now.addingTimeInterval(10))
        try await keychain.writeCredentials(
            .claude(makeClaudeCredentials(access: "SYNTHETIC_MF_1", refresh: "SYNTHETIC_MF_REF_1", expiresAt: now.addingTimeInterval(10))),
            slotID: midFlightAcct.credentialSlotID
        )
        await transport.setHandler { _ in
            // Simulate concurrent process rotating vault refreshToken mid-flight before invalid_grant arrives.
            try await keychain.writeCredentials(
                .claude(makeClaudeCredentials(access: "SYNTHETIC_MF_2", refresh: "SYNTHETIC_MF_REF_2", expiresAt: now.addingTimeInterval(7200))),
                slotID: midFlightAcct.credentialSlotID
            )
            return HTTPResponse(statusCode: 400, body: Data(#"{"error":"invalid_grant"}"#.utf8))
        }
        do {
            _ = try await adapter.refreshCredentialsIfNeeded(for: midFlightAcct, isActive: false, force: true, now: now)
            Issue.record("Expected transientNetwork when refreshToken changed mid-flight")
        } catch let err as ProviderAdapterError {
            guard case .transientNetwork = err else { Issue.record("Expected transientNetwork, got \(err)"); return }
        }

        // 4. inFlightRefreshes does NOT coalesce a (force: true, isActive: true) caller onto a (force: false, isActive: false) task,
        //    and serializes them so the single-use refresh token is never double-spent.
        let coalesceAcct = makeClaudeAccount(id: "claude-coalesce", uuid: "32323232-1111-1111-1111-111111111111", orgID: "org-coal", expiresAt: now.addingTimeInterval(30))
        try await keychain.writeCredentials(
            .claude(makeClaudeCredentials(access: "SYNTHETIC_COAL_A1", refresh: "SYNTHETIC_COAL_REF1", expiresAt: now.addingTimeInterval(30))),
            slotID: coalesceAcct.credentialSlotID
        )
        let gate = SequentialRefreshGate()
        let coalTransport = MockHTTPTransport { req in
            let body = (try? JSONSerialization.jsonObject(with: req.body ?? Data())) as? [String: String]
            let idx = await gate.onRequest(refreshToken: body?["refresh_token"] ?? "")
            if idx == 1 {
                return HTTPResponse(statusCode: 200, body: Data(#"{"access_token":"SYNTHETIC_COAL_A2","refresh_token":"SYNTHETIC_COAL_REF2","expires_in":7200}"#.utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(#"{"access_token":"SYNTHETIC_COAL_A3","refresh_token":"SYNTHETIC_COAL_REF3","expires_in":7200}"#.utf8))
        }
        let coalAdapter = ClaudeAdapter(
            httpTransport: coalTransport, keychain: keychain,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: securityRunner),
            logger: TurnaLogger(logFileURL: nil), homeDirectory: tempHome, macOSUsername: "test-user", clock: { now }
        )
        let weakTask = Task {
            try await coalAdapter.refreshCredentialsIfNeeded(for: coalesceAcct, isActive: false, force: false, now: now)
        }
        await gate.waitForFirst()
        let strongTask = Task {
            try await coalAdapter.refreshCredentialsIfNeeded(for: coalesceAcct, isActive: true, force: true, now: now)
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        await gate.releaseFirst()
        _ = try await weakTask.value
        _ = try await strongTask.value

        #expect(await gate.recordedTokens() == ["SYNTHETIC_COAL_REF1", "SYNTHETIC_COAL_REF2"])
    }

    @Test("Multi-org isolation, save-before-switch ownership/refreshToken guard, and observeExternalLiveState semantic fingerprints & nil oauthAccount")
    func multiOrgIsolationOwnershipGuardsAndSemanticFingerprints() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let securityRunner = MockSecuritySubprocessRunner()

        let orgA = makeClaudeAccount(id: "claude-org-a", label: "Org A", email: "multi@example.test", uuid: "41414141-1111-1111-1111-111111111111", orgID: "org-A", expiresAt: now.addingTimeInterval(7200))
        let orgB = makeClaudeAccount(id: "claude-org-b", label: "Org B", email: "multi@example.test", uuid: "41414141-1111-1111-1111-111111111111", orgID: "org-B", expiresAt: now.addingTimeInterval(7200))
        try await keychain.writeCredentials(.claude(makeClaudeCredentials(access: "SYNTHETIC_ORG_A", refresh: "SYNTHETIC_REF_ORG_A", expiresAt: now.addingTimeInterval(7200))), slotID: orgA.credentialSlotID)
        try await keychain.writeCredentials(.claude(makeClaudeCredentials(access: "SYNTHETIC_ORG_B", refresh: "SYNTHETIC_REF_ORG_B", expiresAt: now.addingTimeInterval(7200))), slotID: orgB.credentialSlotID)

        // 1. fetchProfileIfNeeded rejects mismatched organization.uuid for same account.uuid.
        let transport = MockHTTPTransport { _ in
            HTTPResponse(statusCode: 200, body: Data(#"{"account":{"uuid":"41414141-1111-1111-1111-111111111111","email_address":"multi@example.test"},"organization":{"uuid":"org-B","organization_type":"claude_pro"}}"#.utf8))
        }
        let adapter = ClaudeAdapter(
            httpTransport: transport, keychain: keychain,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: securityRunner),
            logger: TurnaLogger(logFileURL: nil), homeDirectory: tempHome, macOSUsername: "test-user", clock: { now }
        )
        do {
            _ = try await adapter.fetchProfileIfNeeded(for: orgA, force: true, now: now)
            Issue.record("Expected invalidResponse on organization.uuid mismatch")
        } catch let err as ProviderAdapterError {
            guard case .invalidResponse = err else { Issue.record("Unexpected: \(err)"); return }
        }

        // 2. Save-before-switch rejects live refreshToken belonging to another managed account (orgB's token while ~/.claude.json still says orgA).
        let claudeJSONURL = tempHome.appendingPathComponent(".claude.json")
        let fresherMs = Int64(now.addingTimeInterval(9000).timeIntervalSince1970 * 1000)
        await securityRunner.setSecret(
            Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_ORG_B_NEW","refreshToken":"SYNTHETIC_REF_ORG_B","expiresAt":\#(fresherMs)}}"#.utf8),
            service: TurnaKeychainConstants.claudeSharedService,
            account: "test-user"
        )
        try Data(#"{"oauthAccount":{"accountUuid":"41414141-1111-1111-1111-111111111111","organizationUuid":"org-A","emailAddress":"multi@example.test"}}"#.utf8)
            .write(to: claudeJSONURL)

        let switchRes = try await adapter.performAtomicSwitch(to: orgB, knownAccounts: [orgA, orgB], now: now)
        if case let .claude(storedA) = try await keychain.readCredentials(slotID: orgA.credentialSlotID) {
            #expect(storedA.refreshToken == "SYNTHETIC_REF_ORG_A")
        } else {
            Issue.record("Expected orgA vault credentials preserved without cross-account overwrite")
        }

        // 3. Routine Claude Code edits to ~/.claude.json (numStartups, projects) MUST return .unchanged (semantic fingerprints).
        var cfgDict = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: claudeJSONURL)) as? [String: Any])
        cfgDict["numStartups"] = 99
        cfgDict["projects"] = ["/tmp/synthetic-project": ["hasTrustDialogAccepted": true]]
        try JSONSerialization.data(withJSONObject: cfgDict, options: [.prettyPrinted, .sortedKeys]).write(to: claudeJSONURL)

        let routineObs = try await adapter.observeExternalLiveState(
            expectedActive: orgB,
            knownAccounts: [orgA, orgB],
            recordedFingerprints: switchRes.liveFileFingerprints,
            now: now.addingTimeInterval(30)
        )
        #expect(routineObs == .unchanged)

        // 4. When oauthAccount is nil in ~/.claude.json and live Keychain holds an unknown refreshToken, do NOT assume isSameAccount = true.
        try Data(#"{"numStartups":100}"#.utf8).write(to: claudeJSONURL)
        await securityRunner.setSecret(
            Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_UNKNOWN_LIVE","refreshToken":"SYNTHETIC_UNKNOWN_REF","expiresAt":\#(fresherMs)}}"#.utf8),
            service: TurnaKeychainConstants.claudeSharedService,
            account: "test-user"
        )
        let unknownObs = try await adapter.observeExternalLiveState(
            expectedActive: orgB,
            knownAccounts: [orgA, orgB],
            recordedFingerprints: switchRes.liveFileFingerprints,
            now: now.addingTimeInterval(60)
        )
        if case let .switchedExternally(matchingAccountID, _, _) = unknownObs {
            #expect(matchingAccountID == nil)
        } else {
            Issue.record("Expected .switchedExternally when oauthAccount is nil and refreshToken is unknown; got \(unknownObs)")
        }
    }

    @Test("Haiku overage clamping, seven_day_overage_included, 429 >600s margin, default_claude_ai free tier, rawRootSiblingsJSON, raw sk-ant Keychain, and ~/.claude/.config.json fallback")
    func haikuOverageLongRetryAfterFreeTierSiblingsRawKeychainAndFallbackConfig() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let securityRunner = MockSecuritySubprocessRunner()

        let acct = makeClaudeAccount(id: "claude-polish", uuid: "51515151-1111-1111-1111-111111111111", orgID: "org-polish", expiresAt: now.addingTimeInterval(7200))
        var creds = makeClaudeCredentials(access: "SYNTHETIC_POLISH", refresh: "SYNTHETIC_POLISH_REF", expiresAt: now.addingTimeInterval(7200))
        creds.rawRootSiblingsJSON = #"{"trustedDeviceToken":"SYNTHETIC_ACCT_DEVICE_TOKEN"}"#
        try await keychain.writeCredentials(.claude(creds), slotID: acct.credentialSlotID)

        // 1. Haiku overage utilization > 1.0 clamps to 1.0 (never divides by 100!) and seven_day_overage_included does not force 7d to 1.0.
        let transport = MockHTTPTransport { _ in
            HTTPResponse(
                statusCode: 429,
                headers: [
                    "anthropic-ratelimit-unified-5h-utilization": "1.18",
                    "anthropic-ratelimit-unified-7d-utilization": "0.62",
                    "anthropic-ratelimit-unified-status": "rejected",
                    "anthropic-ratelimit-unified-representative-claim": "seven_day_overage_included",
                ]
            )
        }
        let adapter = ClaudeAdapter(
            httpTransport: transport, keychain: keychain,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: securityRunner),
            logger: TurnaLogger(logFileURL: nil), homeDirectory: tempHome, macOSUsername: "test-user",
            clock: { now }, enableHaikuFallback: true, jitterProvider: { 0.0 }
        )
        let haikuSnap = try await adapter.probeQuotaViaHaikuHeaders(for: acct, now: now)
        #expect(haikuSnap.primaryWindow.utilization == 1.0)
        #expect(abs((haikuSnap.secondaryWindow?.utilization ?? -1) - 0.62) < 0.001)

        // 2. 429 Retry-After > 600s adds 900s margin capped at 4500s.
        let rlAcct = makeClaudeAccount(id: "claude-long-ra", uuid: "51515151-2222-2222-2222-222222222222")
        try await keychain.writeCredentials(.claude(makeClaudeCredentials()), slotID: rlAcct.credentialSlotID)
        await transport.setHandler { _ in HTTPResponse(statusCode: 429, headers: ["Retry-After": "1200"]) }
        let noFallbackAdapter = ClaudeAdapter(
            httpTransport: transport, keychain: keychain, logger: TurnaLogger(logFileURL: nil),
            clock: { now }, enableHaikuFallback: false, jitterProvider: { 0.0 }
        )
        do {
            _ = try await noFallbackAdapter.fetchQuota(for: rlAcct)
            Issue.record("Expected 429 rateLimited")
        } catch let err as ProviderAdapterError {
            guard case let .rateLimited(retryAfter, _) = err else { Issue.record("Unexpected: \(err)"); return }
            #expect(retryAfter == 2100.0)
        }

        // 3. default_claude_ai without paid orgType (or with subscription_status == "canceled") maps to .free; email_address parsed.
        let freeAcct = makeClaudeAccount(id: "claude-free-tier", label: "", email: "", uuid: "51515151-3333-3333-3333-333333333333", orgID: nil)
        try await keychain.writeCredentials(.claude(makeClaudeCredentials()), slotID: freeAcct.credentialSlotID)
        await transport.setHandler { _ in
            HTTPResponse(statusCode: 200, body: Data(#"{"account":{"uuid":"51515151-3333-3333-3333-333333333333","email_address":"free@example.test"},"organization":{"uuid":"org-free","organization_type":"claude_pro","rate_limit_tier":"default_claude_ai","subscription_status":"canceled"}}"#.utf8))
        }
        let updatedFree = try await noFallbackAdapter.fetchProfileIfNeeded(for: freeAcct, force: true, now: now)
        #expect(updatedFree.subscriptionTier == .free)
        #expect(updatedFree.email == "free@example.test")

        // 4. Switch handles raw non-JSON `sk-ant-...` live Keychain without crashing, restores per-account rawRootSiblingsJSON,
        //    and uses `~/.claude/.config.json` fallback when regular non-empty file exists without `~/.claude.json`.
        await securityRunner.setSecret(
            Data("sk-ant-api03-SYNTHETIC_RAW_KEYCHAIN_STRING".utf8),
            service: TurnaKeychainConstants.claudeSharedService,
            account: "test-user"
        )
        let claudeDir = tempHome.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let fallbackConfigURL = claudeDir.appendingPathComponent(".config.json")
        try Data(#"{"theme":"light"}"#.utf8).write(to: fallbackConfigURL)

        _ = try await adapter.performAtomicSwitch(to: acct, knownAccounts: [acct], now: now)
        #expect(!FileManager.default.fileExists(atPath: tempHome.appendingPathComponent(".claude.json").path))
        let fallbackObj = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fallbackConfigURL)) as? [String: Any])
        #expect(fallbackObj["theme"] as? String == "light")
        #expect((fallbackObj["oauthAccount"] as? [String: Any])?["accountUuid"] as? String == acct.providerAccountID)

        let kcData = try #require(await securityRunner.secret(service: TurnaKeychainConstants.claudeSharedService, account: "test-user"))
        let kcObj = try #require(JSONSerialization.jsonObject(with: kcData) as? [String: Any])
        #expect(kcObj["trustedDeviceToken"] as? String == "SYNTHETIC_ACCT_DEVICE_TOKEN")
    }

    @Test("ClaudeSwapImporter Round 2: directPrimaryCandidates, .enc tie-break, api_key detection, subscription_plans.json, sessions/ fresher tokens, multi-org IDs, and overrideActiveFlag")
    func claudeSwapImporterRound2EnrichmentsAndGuards() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let backupDir = tempHome.appendingPathComponent(".claude-swap-backup", isDirectory: true)
        let encDir = backupDir.appendingPathComponent("credentials", isDirectory: true)
        let sessionsDir = backupDir.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: encDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)

        try Data("""
        {
          "activeAccountNumber": 1,
          "sequence": [1, 2, 3, 4],
          "accounts": {
            "1": {"email": "same@example.test", "uuid": "61616161-1111-1111-1111-111111111111", "organizationUuid": "org-1"},
            "2": {"email": "same@example.test", "uuid": "61616161-1111-1111-1111-111111111111", "organizationUuid": "org-2"},
            "3": {"email": "apikey@example.test", "kind": "api_key"},
            "4": {"email": "session@example.test", "uuid": "64646464-4444-4444-4444-444444444444"}
          }
        }
        """.utf8).write(to: backupDir.appendingPathComponent("sequence.json"))

        try Data("""
        {
          "61616161-1111-1111-1111-111111111111": {"rate_limit_tier": "default_claude_max_20x"},
          "session@example.test": "claude_team"
        }
        """.utf8).write(to: backupDir.appendingPathComponent("subscription_plans.json"))

        let equalMs = Int64(now.addingTimeInterval(3600).timeIntervalSince1970 * 1000)
        let sessionFreshMs = Int64(now.addingTimeInterval(9600).timeIntervalSince1970 * 1000)

        // Slot 1: equal expiresAt in Keychain vs `.enc` -> prefers `.enc`!
        let enc1JSON = Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_ENC_TIEBREAK","refreshToken":"SYNTHETIC_ENC_REF","expiresAt":\#(equalMs)}}"#.utf8)
        try Data(enc1JSON.base64EncodedString().utf8).write(to: encDir.appendingPathComponent(".creds-1.enc"))

        // Slot 4: older token in `.enc`, fresher token in `~/.claude-swap-backup/sessions/`.
        let enc4JSON = Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_OLD_SLOT4","refreshToken":"SYNTHETIC_OLD_REF4","expiresAt":\#(equalMs)}}"#.utf8)
        try Data(enc4JSON.base64EncodedString().utf8).write(to: encDir.appendingPathComponent(".creds-4.enc"))
        try Data(#"{"accountUuid":"64646464-4444-4444-4444-444444444444","claudeAiOauth":{"accessToken":"SYNTHETIC_SESSION_FRESH","refreshToken":"SYNTHETIC_SESSION_REF","expiresAt":\#(sessionFreshMs)}}"#.utf8)
            .write(to: sessionsDir.appendingPathComponent("account-4-session@example.test.json"))

        // Live `~/.claude.json` exists WITHOUT live credentials (raw sk-ant API key in live Keychain) ->
        // must NOT clobber active flag from sequence.json (`overrideActiveFlag: liveCandidate.credentials != nil`)!
        try Data(#"{"oauthAccount":{"accountUuid":"99999999-live-only","emailAddress":"live-no-creds@example.test"}}"#.utf8)
            .write(to: tempHome.appendingPathComponent(".claude.json"))

        // Custom keychainReader + keychainAccountLister simulating `dump-keychain` returning slot 1 ONLY
        // while slot 2 exists via directPrimaryCandidates lookup!
        let slot1KC = Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_KC_TIEBREAK","refreshToken":"SYNTHETIC_KC_REF","expiresAt":\#(equalMs)}}"#.utf8)
        let slot2KC = Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_DIRECT_SLOT2","refreshToken":"SYNTHETIC_DIRECT_REF2","expiresAt":\#(equalMs)}}"#.utf8)
        let liveAPIKey = Data("sk-ant-api03-SYNTHETIC_LIVE_KEY".utf8)

        let importer = ClaudeSwapImporter(
            homeDirectory: tempHome,
            macOSUsername: "test-user",
            keychainReader: { service, account in
                if service == TurnaKeychainConstants.claudeSharedService {
                    return liveAPIKey
                }
                if service == TurnaKeychainConstants.claudeSwapService {
                    if account == "account-1-same@example.test" { return slot1KC }
                    if account == "account-2-same@example.test" { return slot2KC }
                }
                return nil
            },
            keychainAccountLister: { service in
                // Non-empty list that omits slot 2 -> directPrimaryCandidates must still resolve slot 2!
                service == TurnaKeychainConstants.claudeSwapService ? ["account-1-same@example.test"] : []
            },
            logger: TurnaLogger(logFileURL: nil)
        )

        let candidates = try await importer.scanCandidates(now: now)
        #expect(candidates.count == 5)

        let org1 = try #require(candidates.first { $0.profile.organizationID == "org-1" })
        let org2 = try #require(candidates.first { $0.profile.organizationID == "org-2" })
        #expect(org1.profile.id != org2.profile.id)
        #expect(org1.isCurrentlyActiveInSource == true)
        #expect(org1.profile.subscriptionTier == .max20x)
        if case let .claude(c1) = org1.credentials {
            #expect(c1.accessToken == "SYNTHETIC_ENC_TIEBREAK")
        } else { Issue.record("Expected .enc to win on equal expiresAt") }
        if case let .claude(c2) = org2.credentials {
            #expect(c2.accessToken == "SYNTHETIC_DIRECT_SLOT2")
        } else { Issue.record("Expected directPrimaryCandidates to resolve slot 2 despite non-empty listedAccounts") }

        let apiKeyCandidate = try #require(candidates.first { $0.profile.email == "apikey@example.test" })
        #expect(apiKeyCandidate.credentials == nil)
        #expect(apiKeyCandidate.attentionMessage?.contains("api_key") == true)

        let sessionCandidate = try #require(candidates.first { $0.profile.providerAccountID == "64646464-4444-4444-4444-444444444444" })
        #expect(sessionCandidate.profile.subscriptionTier == .team)
        if case let .claude(c4) = sessionCandidate.credentials {
            #expect(c4.accessToken == "SYNTHETIC_SESSION_FRESH")
        } else { Issue.record("Expected fresher token from sessions/") }

        let liveNoCreds = try #require(candidates.first { $0.profile.providerAccountID == "99999999-live-only" })
        #expect(liveNoCreds.credentials == nil)
        #expect(liveNoCreds.isCurrentlyActiveInSource == false)
        #expect(liveNoCreds.attentionMessage?.contains("API key") == true)
    }

    @Test("purgeCachedState(for:) is callable on cold and warm caches, for unknown accounts, and repeatedly without crashing; the adapter stays usable afterwards")
    func purgeCachedStateIsCallableWithoutCrashing() async throws {
        let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))
        let account = makeClaudeAccount(id: "claude-purge", uuid: "71717171-1111-1111-1111-111111111111")
        let keychain = InMemoryKeychainStore()
        try await keychain.writeCredentials(.claude(makeClaudeCredentials()), slotID: account.credentialSlotID)

        let transport = MockHTTPTransport { _ in
            HTTPResponse(statusCode: 200, body: Data(#"{"five_hour":{"utilization":12.0},"seven_day":{"utilization":34.0}}"#.utf8))
        }
        let adapter = ClaudeAdapter(
            httpTransport: transport, keychain: keychain, logger: TurnaLogger(logFileURL: nil),
            clock: { clock.now() }, jitterProvider: { 0.0 }
        )

        // Cold cache: purging before any activity, for an unknown account, and twice in a row must not crash.
        // Signature assumed: purgeCachedState(for accountID: AccountID).
        _ = await adapter.purgeCachedState(for: account.id)
        _ = await adapter.purgeCachedState(for: AccountID("claude-never-seen-account"))
        _ = await adapter.purgeCachedState(for: account.id)

        // Warm the snapshot / ledger / profile caches, then purge again.
        let warmed = try await adapter.fetchQuota(for: account)
        #expect(warmed.source == .oauthUsageAPI)
        #expect(await adapter.usageBudgetRemaining(for: account.id) == ClaudeAdapterConstants.maxUsageRequestsPer60Minutes - 1)
        _ = await adapter.purgeCachedState(for: account.id)
        _ = await adapter.purgeCachedState(for: account.id)

        // The adapter remains fully usable after a purge.
        clock.advance(by: 1.0)
        let after = try await adapter.fetchQuota(for: account)
        #expect(after.source == .oauthUsageAPI)
        #expect(abs(after.primaryWindow.usedPercent - 12.0) < 0.001)
        #expect(abs((after.secondaryWindow?.usedPercent ?? -1) - 34.0) < 0.001)
        // Whether or not the purge resets the request ledger, the follow-up fetch must not be blocked.
        #expect(await adapter.usageBudgetRemaining(for: account.id) >= ClaudeAdapterConstants.maxUsageRequestsPer60Minutes - 2)
    }

    @Test("Local 60m sliding budget soft-throttles: a recent successful snapshot is re-served as .cachedFallback (no HTTP, no server .rateLimited), while accounts without a snapshot stay hard-capped")
    func slidingBudgetSoftThrottleServesRecentSnapshotAsCachedFallback() async throws {
        let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))
        let softThrottled = makeClaudeAccount(id: "claude-soft-throttle", uuid: "81818181-1111-1111-1111-111111111111")
        let noSnapshot = makeClaudeAccount(id: "claude-no-snapshot", uuid: "82828282-2222-2222-2222-222222222222")
        let keychain = InMemoryKeychainStore()
        try await keychain.writeCredentials(
            .claude(makeClaudeCredentials(access: "SYNTHETIC_SOFT_ACCESS", refresh: "SYNTHETIC_SOFT_REFRESH")),
            slotID: softThrottled.credentialSlotID
        )
        try await keychain.writeCredentials(
            .claude(makeClaudeCredentials(access: "SYNTHETIC_NOSNAPSHOT_ACCESS", refresh: "SYNTHETIC_NOSNAPSHOT_REFRESH")),
            slotID: noSnapshot.credentialSlotID
        )

        let transport = MockHTTPTransport { request in
            // The no-snapshot account never gets a usable response, so it never has a cached snapshot to fall back on.
            if request.headers["Authorization"] == "Bearer SYNTHETIC_NOSNAPSHOT_ACCESS" {
                throw ProviderAdapterError.transientNetwork(message: "SYNTHETIC_OFFLINE")
            }
            return HTTPResponse(
                statusCode: 200,
                body: Data(
                    #"{"five_hour":{"utilization":41.0,"resets_at":"2027-01-15T12:00:00Z"},"seven_day":{"utilization":23.0,"resets_at":"2027-01-20T00:00:00Z"}}"#.utf8
                )
            )
        }
        let adapter = ClaudeAdapter(
            httpTransport: transport, keychain: keychain, logger: TurnaLogger(logFileURL: nil),
            clock: { clock.now() }, jitterProvider: { 0.0 }
        )
        let budget = ClaudeAdapterConstants.maxUsageRequestsPer60Minutes

        // Drain the 60m budget with successful fetches.
        for _ in 0..<(budget - 1) {
            clock.advance(by: 1.0)
            _ = try await adapter.fetchQuota(for: softThrottled)
        }
        clock.advance(by: 1.0)
        let lastSuccessful = try await adapter.fetchQuota(for: softThrottled)
        #expect(lastSuccessful.source == .oauthUsageAPI)
        #expect(await adapter.usageBudgetRemaining(for: softThrottled.id) == 0)
        let requestsBeforeCap = (await transport.recordedRequests()).count
        #expect(requestsBeforeCap == budget)

        // Budget exhausted: the recent snapshot is re-served as .cachedFallback - no HTTP call and no .rateLimited.
        clock.advance(by: 1.0)
        let cached = try await adapter.fetchQuota(for: softThrottled)
        #expect(cached.source == .cachedFallback)
        #expect(cached.accountID == softThrottled.id && cached.provider == .claude)
        #expect(abs(cached.primaryWindow.usedPercent - 41.0) < 0.001)
        #expect(cached.primaryWindow.windowSeconds == 18_000)
        #expect(abs((cached.secondaryWindow?.usedPercent ?? -1) - 23.0) < 0.001)
        #expect(cached.secondaryWindow?.windowSeconds == 604_800)
        #expect((await transport.recordedRequests()).count == requestsBeforeCap)

        // Without any successful snapshot there is nothing to fall back on: the local cap still applies
        // (never a fabricated 0% snapshot, never an extra HTTP request).
        for _ in 0..<budget {
            clock.advance(by: 1.0)
            do {
                _ = try await adapter.fetchQuota(for: noSnapshot)
                Issue.record("Expected transientNetwork while the no-snapshot account drains its budget")
            } catch let err as ProviderAdapterError {
                guard case .transientNetwork = err else { Issue.record("Unexpected: \(err)"); return }
            }
        }
        #expect(await adapter.usageBudgetRemaining(for: noSnapshot.id) == 0)
        let requestsBeforeHardCap = (await transport.recordedRequests()).count
        #expect(requestsBeforeHardCap == requestsBeforeCap + budget)
        clock.advance(by: 1.0)
        do {
            _ = try await adapter.fetchQuota(for: noSnapshot)
            Issue.record("Expected local .rateLimited when the budget is exhausted and no cached snapshot exists")
        } catch let err as ProviderAdapterError {
            guard case .rateLimited = err else { Issue.record("Unexpected: \(err)"); return }
        }
        #expect((await transport.recordedRequests()).count == requestsBeforeHardCap)

        // Once the 60m window has slid past every ledgered request, real fetches resume with fresh data.
        clock.advance(by: ClaudeAdapterConstants.budgetWindowSeconds)
        #expect(await adapter.usageBudgetRemaining(for: softThrottled.id) == budget)
        #expect(await adapter.usageBudgetRemaining(for: noSnapshot.id) == budget)
        await transport.setHandler { _ in
            HTTPResponse(statusCode: 200, body: Data(#"{"five_hour":{"utilization":7.0}}"#.utf8))
        }
        let fresh = try await adapter.fetchQuota(for: softThrottled)
        #expect(fresh.source == .oauthUsageAPI)
        #expect(abs(fresh.primaryWindow.usedPercent - 7.0) < 0.001)
        #expect((await transport.recordedRequests()).count == requestsBeforeHardCap + 1)
    }

    @Test("OAuth refresh response carrying account/organization is extracted onto the refreshed profile without needing /api/oauth/profile")
    func refreshResponseAccountAndOrganizationExtraction() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        // Account starts with NO identity metadata: email / organization can only come from the refresh response.
        let account = AccountProfile(
            id: AccountID("claude-refresh-meta"),
            provider: .claude,
            label: "Claude Account",
            providerAccountID: "73737373-1111-1111-1111-111111111111",
            tokenExpiresAt: now.addingTimeInterval(30)
        )
        #expect(account.email == nil && account.organizationID == nil && account.organizationName == nil)
        try await keychain.writeCredentials(
            .claude(makeClaudeCredentials(
                access: "SYNTHETIC_META_OLD_ACCESS",
                refresh: "SYNTHETIC_META_REFRESH_1",
                expiresAt: now.addingTimeInterval(30)
            )),
            slotID: account.credentialSlotID
        )

        let refreshJSON = """
        {
          "access_token": "SYNTHETIC_META_FRESH_ACCESS",
          "refresh_token": "SYNTHETIC_META_REFRESH_2",
          "expires_in": 7200,
          "account": {"uuid": "73737373-1111-1111-1111-111111111111", "email": "refresh-meta@example.test", "display_name": "Refresh Meta"},
          "organization": {"uuid": "org-refresh-meta", "name": "Refresh Meta Org", "organization_type": "claude_max", "rate_limit_tier": "default_claude_max_20x"}
        }
        """
        let transport = MockHTTPTransport { request in
            if request.url == ClaudeAdapterConstants.tokenRefreshEndpoint {
                return HTTPResponse(statusCode: 200, body: Data(refreshJSON.utf8))
            }
            // /api/oauth/profile and /api/oauth/usage are unavailable: metadata can only come from the refresh response.
            return HTTPResponse(statusCode: 500)
        }
        let adapter = ClaudeAdapter(
            httpTransport: transport, keychain: keychain,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: MockSecuritySubprocessRunner()),
            logger: TurnaLogger(logFileURL: nil), homeDirectory: tempHome, macOSUsername: "test-user", clock: { now }
        )

        let refreshed = try await adapter.refreshCredentialsIfNeeded(for: account, isActive: false, force: true, now: now)
        #expect(refreshed.id == account.id)
        #expect(refreshed.tokenExpiresAt == now.addingTimeInterval(7200))
        #expect(refreshed.email == "refresh-meta@example.test")
        #expect(refreshed.organizationID == "org-refresh-meta")
        #expect(refreshed.organizationName == "Refresh Meta Org")

        let tokenRequests = (await transport.recordedRequests()).filter { $0.url == ClaudeAdapterConstants.tokenRefreshEndpoint }
        #expect(tokenRequests.count == 1)
        let tokenBody = try #require(tokenRequests.first?.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] })
        #expect(tokenBody["refresh_token"] == "SYNTHETIC_META_REFRESH_1")
        #expect(tokenBody["grant_type"] == "refresh_token")

        if case let .claude(stored) = try await keychain.readCredentials(slotID: account.credentialSlotID) {
            #expect(stored.accessToken == "SYNTHETIC_META_FRESH_ACCESS")
            #expect(stored.refreshToken == "SYNTHETIC_META_REFRESH_2")
        } else {
            Issue.record("Expected rotated credentials persisted to the Turna Keychain vault")
        }

        // Active refresh holds `.oauth_refresh.lock` across remote HTTP while releasing `.claude.lock` during HTTP,
        // and settles delayed concurrent rotation writeback before classifying `invalid_grant` as quarantine.
        let lockRecorder = LockEventRecorder()
        let delayedAccount = makeClaudeAccount(
            id: "claude-delayed-settle",
            uuid: "74747474-1111-1111-1111-111111111111",
            orgID: "org-settle",
            expiresAt: now.addingTimeInterval(20)
        )
        try await keychain.writeCredentials(
            .claude(makeClaudeCredentials(
                access: "SYNTHETIC_SETTLE_OLD_A",
                refresh: "SYNTHETIC_SETTLE_OLD_R",
                expiresAt: now.addingTimeInterval(20)
            )),
            slotID: delayedAccount.credentialSlotID
        )
        let oauthLockPath = tempHome.appendingPathComponent(".claude/.oauth_refresh.lock").path
        let switchLockPath = tempHome.appendingPathComponent(".claude.lock").path
        final class LockObservationBox: @unchecked Sendable {
            private let lock = NSLock()
            var oauthLockHeldDuringHTTP = false
            var switchLockHeldDuringHTTP = true
        }
        let obsBox = LockObservationBox()
        let settleTransport = MockHTTPTransport { _ in
            obsBox.oauthLockHeldDuringHTTP = FileManager.default.fileExists(atPath: oauthLockPath)
            obsBox.switchLockHeldDuringHTTP = FileManager.default.fileExists(atPath: switchLockPath)
            // Simulate concurrent CLI rotation landing 80ms AFTER our HTTP 400 invalid_grant returns.
            Task {
                try? await Task.sleep(for: .milliseconds(80))
                try? await keychain.writeCredentials(
                    .claude(makeClaudeCredentials(
                        access: "SYNTHETIC_SETTLE_NEW_A",
                        refresh: "SYNTHETIC_SETTLE_NEW_R",
                        expiresAt: now.addingTimeInterval(7200)
                    )),
                    slotID: delayedAccount.credentialSlotID
                )
            }
            return HTTPResponse(statusCode: 400, body: Data(#"{"error":"invalid_grant"}"#.utf8))
        }
        let settleAdapter = ClaudeAdapter(
            httpTransport: settleTransport,
            keychain: keychain,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: MockSecuritySubprocessRunner()),
            lockManager: CrossProcessLockManager(onEvent: { lockRecorder.record($0) }),
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: tempHome,
            macOSUsername: "test-user",
            clock: { now }
        )
        do {
            _ = try await settleAdapter.refreshCredentialsIfNeeded(for: delayedAccount, isActive: true, force: true, now: now)
            Issue.record("Expected transientNetwork when delayed concurrent rotation lands during settle window")
        } catch let err as ProviderAdapterError {
            guard case .transientNetwork = err else {
                Issue.record("Expected transientNetwork, got \(err)")
                return
            }
        }
        #expect(obsBox.oauthLockHeldDuringHTTP == true)
        #expect(obsBox.switchLockHeldDuringHTTP == false)
    }

    @Test("ClaudePayloadCodec.inferSubscriptionTier keeps default_claude_ai Pro accounts as .pro and bare default_claude_ai as .free")
    func inferSubscriptionTierDefaultClaudeAIProAndFreePrecedence() {
        #expect(
            ClaudePayloadCodec.inferSubscriptionTier(
                subscriptionType: "pro",
                rateLimitTier: "default_claude_ai",
                organizationType: nil,
                hasClaudeMax: nil,
                hasClaudePro: nil
            ) == .pro
        )
        #expect(
            ClaudePayloadCodec.inferSubscriptionTier(
                subscriptionType: nil,
                rateLimitTier: "default_claude_ai",
                organizationType: nil,
                hasClaudeMax: nil,
                hasClaudePro: nil
            ) == .free
        )
        #expect(
            ClaudePayloadCodec.inferSubscriptionTier(
                subscriptionType: "pro",
                rateLimitTier: "default_claude_ai",
                organizationType: "claude_pro",
                hasClaudeMax: nil,
                hasClaudePro: true,
                subscriptionStatus: "canceled"
            ) == .pro
        )
        #expect(
            ClaudePayloadCodec.inferSubscriptionTier(
                subscriptionType: "pro",
                rateLimitTier: "default_claude_ai",
                organizationType: "claude_pro",
                hasClaudeMax: nil,
                hasClaudePro: nil,
                subscriptionStatus: "canceled"
            ) == .free
        )
    }

    @Test("OAuth token refresh with partial embedded account/organization lacking organization_type does not downgrade Pro to Free, poison Keychain subscriptionType, or stamp profileFetchedAt")
    func tokenRefreshPartialEmbeddedProfileDoesNotPoisonProAccount() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let account = AccountProfile(
            id: AccountID("claude-pro-partial-refresh"),
            provider: .claude,
            label: "Pro User",
            email: "pro@example.test",
            plan: "claude_pro",
            providerAccountID: "84848484-1111-1111-1111-111111111111",
            organizationID: "org-pro-partial",
            organizationName: "Pro Org",
            subscriptionTier: .pro,
            rawTier: "default_claude_ai",
            tokenExpiresAt: now.addingTimeInterval(30),
            profileFetchedAt: nil
        )
        let proCreds = ClaudeOAuthCredentials(
            accessToken: "SYNTHETIC_PRO_OLD_ACCESS",
            refreshToken: "SYNTHETIC_PRO_REFRESH_1",
            expiresAt: now.addingTimeInterval(30),
            scopes: ["user:inference", "user:profile"],
            subscriptionType: "pro",
            rateLimitTier: "default_claude_ai"
        )
        try await keychain.writeCredentials(.claude(proCreds), slotID: account.credentialSlotID)

        let partialRefreshJSON = """
        {
          "access_token": "SYNTHETIC_PRO_FRESH_ACCESS",
          "refresh_token": "SYNTHETIC_PRO_REFRESH_2",
          "expires_in": 7200,
          "account": {"uuid": "84848484-1111-1111-1111-111111111111", "email_address": "pro@example.test"},
          "organization": {"uuid": "org-pro-partial", "name": "Pro Org"}
        }
        """
        let transport = MockHTTPTransport { request in
            if request.url == ClaudeAdapterConstants.tokenRefreshEndpoint {
                return HTTPResponse(statusCode: 200, body: Data(partialRefreshJSON.utf8))
            }
            return HTTPResponse(statusCode: 500)
        }
        let adapter = ClaudeAdapter(
            httpTransport: transport,
            keychain: keychain,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: MockSecuritySubprocessRunner()),
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: tempHome,
            macOSUsername: "test-user",
            clock: { now }
        )

        let refreshed = try await adapter.refreshCredentialsIfNeeded(for: account, isActive: false, force: true, now: now)
        #expect(refreshed.subscriptionTier == .pro)
        #expect(refreshed.plan == "claude_pro")
        #expect(refreshed.profileFetchedAt == nil)

        if case let .claude(stored) = try await keychain.readCredentials(slotID: account.credentialSlotID) {
            #expect(stored.accessToken == "SYNTHETIC_PRO_FRESH_ACCESS")
            #expect(stored.refreshToken == "SYNTHETIC_PRO_REFRESH_2")
            #expect(stored.subscriptionType == "pro")
            #expect(stored.rateLimitTier == "default_claude_ai")
        } else {
            Issue.record("Expected refreshed Pro credentials persisted in Keychain")
        }

        let planlessPro = AccountProfile(
            id: AccountID("claude-pro-planless-refresh"),
            provider: .claude,
            label: "Planless Pro",
            email: "planless-pro@example.test",
            plan: nil,
            providerAccountID: "85858585-1111-1111-1111-111111111111",
            organizationID: "org-pro-planless",
            subscriptionTier: .pro,
            rawTier: "default_claude_ai",
            tokenExpiresAt: now.addingTimeInterval(30),
            profileFetchedAt: nil
        )
        let planlessCreds = ClaudeOAuthCredentials(
            accessToken: "SYNTHETIC_PLANLESS_OLD",
            refreshToken: "SYNTHETIC_PLANLESS_REF_1",
            expiresAt: now.addingTimeInterval(30),
            scopes: ["user:inference", "user:profile"],
            subscriptionType: nil,
            rateLimitTier: "default_claude_ai"
        )
        try await keychain.writeCredentials(.claude(planlessCreds), slotID: planlessPro.credentialSlotID)
        await transport.setHandler { request in
            if request.url == ClaudeAdapterConstants.tokenRefreshEndpoint {
                return HTTPResponse(
                    statusCode: 200,
                    body: Data("""
                    {
                      "access_token": "SYNTHETIC_PLANLESS_NEW",
                      "refresh_token": "SYNTHETIC_PLANLESS_REF_2",
                      "expires_in": 7200,
                      "account": {"uuid": "85858585-1111-1111-1111-111111111111", "email_address": "planless-pro@example.test"},
                      "organization": {"uuid": "org-pro-planless", "name": "Planless Org"}
                    }
                    """.utf8)
                )
            }
            return HTTPResponse(statusCode: 500)
        }

        let refreshedPlanless = try await adapter.refreshCredentialsIfNeeded(for: planlessPro, isActive: false, force: true, now: now)
        #expect(refreshedPlanless.subscriptionTier == .pro)
        #expect(refreshedPlanless.profileFetchedAt == nil)
        if case let .claude(storedPlanless) = try await keychain.readCredentials(slotID: planlessPro.credentialSlotID) {
            #expect(storedPlanless.subscriptionType != "free")
            #expect(storedPlanless.rateLimitTier == "default_claude_ai")
        } else {
            Issue.record("Expected planless Pro credentials persisted in Keychain")
        }
    }

    @Test("fetchProfileIfNeeded(force: false) bypasses recent profileFetchedAt for poisoned Free/claude_pro accounts and heals both profile and Keychain")
    func fetchProfileBypassesFreshTimestampWhenPoisonedAndHealsKeychain() async throws {
        let baseTime = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()
        let poisonedAccount = AccountProfile(
            id: AccountID("claude-poisoned-pro"),
            provider: .claude,
            label: "Poisoned Pro",
            email: "poisoned@example.test",
            plan: "claude_pro",
            providerAccountID: "86868686-1111-1111-1111-111111111111",
            organizationID: "org-poisoned-pro",
            organizationName: "Pro Org",
            subscriptionTier: .free,
            rawTier: "default_claude_ai",
            tokenExpiresAt: baseTime.addingTimeInterval(7200),
            profileFetchedAt: baseTime.addingTimeInterval(-60)
        )
        let poisonedCreds = ClaudeOAuthCredentials(
            accessToken: "SYNTHETIC_POISONED_ACCESS",
            refreshToken: "SYNTHETIC_POISONED_REFRESH",
            expiresAt: baseTime.addingTimeInterval(7200),
            scopes: ["user:inference", "user:profile"],
            subscriptionType: "free",
            rateLimitTier: "default_claude_ai",
            rawOAuthObjectJSON: #"{"accessToken":"SYNTHETIC_POISONED_ACCESS","rateLimitTier":"default_claude_ai","refreshToken":"SYNTHETIC_POISONED_REFRESH","subscriptionType":"free"}"#
        )
        try await keychain.writeCredentials(.claude(poisonedCreds), slotID: poisonedAccount.credentialSlotID)

        let profileJSON = """
        {
          "account": {"uuid": "86868686-1111-1111-1111-111111111111", "email": "poisoned@example.test", "display_name": "Poisoned Pro", "has_claude_pro": true},
          "organization": {"uuid": "org-poisoned-pro", "name": "Pro Org", "organization_type": "claude_pro", "rate_limit_tier": "default_claude_ai"}
        }
        """
        let transport = MockHTTPTransport { _ in
            HTTPResponse(statusCode: 200, body: Data(profileJSON.utf8))
        }
        let adapter = ClaudeAdapter(
            httpTransport: transport,
            keychain: keychain,
            logger: TurnaLogger(logFileURL: nil),
            clock: { baseTime }
        )

        let healed = try await adapter.fetchProfileIfNeeded(for: poisonedAccount, force: false, now: baseTime)
        #expect((await transport.recordedRequests()).count == 1)
        #expect(healed.subscriptionTier == .pro)
        #expect(healed.plan == "claude_pro")
        #expect(healed.profileFetchedAt == baseTime)

        if case let .claude(stored) = try await keychain.readCredentials(slotID: poisonedAccount.credentialSlotID) {
            #expect(stored.subscriptionType == "pro")
            #expect(stored.rateLimitTier == "default_claude_ai")
            let rawDict = try #require(
                stored.rawOAuthObjectJSON?.data(using: .utf8)
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            )
            #expect(rawDict["subscriptionType"] as? String == "pro")
        } else {
            Issue.record("Expected healed Pro credentials persisted in Keychain")
        }
    }

    @Test("fetchProfileIfNeeded preserves concurrently rotated tokens, keeps Pro on partial profile, and resets plan to claude_free on authoritative cancellation without organization_type")
    func fetchProfileConcurrentRotationPartialProfileAndCanceledPlanReset() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keychain = InMemoryKeychainStore()

        // 1. Concurrent token rotation during in-flight /api/oauth/profile HTTP must not be clobbered by profile tier write.
        let raceAccount = AccountProfile(
            id: AccountID("claude-profile-refresh-race"),
            provider: .claude,
            label: "Race Pro",
            email: "race@example.test",
            plan: "claude_pro",
            providerAccountID: "87878787-1111-1111-1111-111111111111",
            organizationID: "org-race-pro",
            subscriptionTier: .free,
            rawTier: "default_claude_ai",
            tokenExpiresAt: now.addingTimeInterval(30)
        )
        let oldCreds = ClaudeOAuthCredentials(
            accessToken: "SYNTHETIC_RACE_OLD_ACCESS",
            refreshToken: "SYNTHETIC_RACE_OLD_REFRESH",
            expiresAt: now.addingTimeInterval(30),
            scopes: ["user:inference", "user:profile"],
            subscriptionType: "free",
            rateLimitTier: "default_claude_ai"
        )
        try await keychain.writeCredentials(.claude(oldCreds), slotID: raceAccount.credentialSlotID)

        let transport = MockHTTPTransport { request in
            if request.url == ClaudeAdapterConstants.profileEndpoint {
                // Simulate concurrent OAuth rotation landing while /api/oauth/profile is suspended in HTTP.
                let rotated = ClaudeOAuthCredentials(
                    accessToken: "SYNTHETIC_RACE_ROTATED_ACCESS",
                    refreshToken: "SYNTHETIC_RACE_ROTATED_REFRESH",
                    expiresAt: now.addingTimeInterval(7200),
                    scopes: ["user:inference", "user:profile"],
                    subscriptionType: "free",
                    rateLimitTier: "default_claude_ai",
                    rawOAuthObjectJSON: #"{"accessToken":"SYNTHETIC_RACE_ROTATED_ACCESS","refreshToken":"SYNTHETIC_RACE_ROTATED_REFRESH","subscriptionType":"free"}"#
                )
                try? await keychain.writeCredentials(.claude(rotated), slotID: raceAccount.credentialSlotID)
                return HTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"account":{"uuid":"87878787-1111-1111-1111-111111111111","has_claude_pro":true},"organization":{"uuid":"org-race-pro","organization_type":"claude_pro","rate_limit_tier":"default_claude_ai"}}"#.utf8)
                )
            }
            return HTTPResponse(statusCode: 500)
        }
        let adapter = ClaudeAdapter(
            httpTransport: transport,
            keychain: keychain,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: MockSecuritySubprocessRunner()),
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: tempHome,
            macOSUsername: "test-user",
            clock: { now }
        )

        let healedRace = try await adapter.fetchProfileIfNeeded(for: raceAccount, force: true, now: now)
        #expect(healedRace.subscriptionTier == .pro)
        if case let .claude(storedRace) = try await keychain.readCredentials(slotID: raceAccount.credentialSlotID) {
            #expect(storedRace.accessToken == "SYNTHETIC_RACE_ROTATED_ACCESS")
            #expect(storedRace.refreshToken == "SYNTHETIC_RACE_ROTATED_REFRESH")
            #expect(storedRace.subscriptionType == "pro")
        } else {
            Issue.record("Expected rotated credentials preserved after profile tier heal")
        }

        // 2. Partial /api/oauth/profile lacking organization_type and paid flags must preserve known Pro tier.
        let partialPro = AccountProfile(
            id: AccountID("claude-partial-profile-pro"),
            provider: .claude,
            label: "Partial Pro",
            email: "partial@example.test",
            plan: nil,
            providerAccountID: "88888888-1111-1111-1111-111111111111",
            organizationID: "org-partial-pro",
            subscriptionTier: .pro,
            rawTier: "default_claude_ai",
            tokenExpiresAt: now.addingTimeInterval(7200)
        )
        try await keychain.writeCredentials(
            .claude(ClaudeOAuthCredentials(
                accessToken: "SYNTHETIC_PARTIAL_ACCESS",
                refreshToken: "SYNTHETIC_PARTIAL_REFRESH",
                expiresAt: now.addingTimeInterval(7200),
                scopes: ["user:inference", "user:profile"],
                subscriptionType: nil,
                rateLimitTier: "default_claude_ai"
            )),
            slotID: partialPro.credentialSlotID
        )
        await transport.setHandler { _ in
            HTTPResponse(
                statusCode: 200,
                body: Data(#"{"account":{"uuid":"88888888-1111-1111-1111-111111111111","email":"partial@example.test"},"organization":{"uuid":"org-partial-pro","rate_limit_tier":"default_claude_ai"}}"#.utf8)
            )
        }
        let afterPartial = try await adapter.fetchProfileIfNeeded(for: partialPro, force: true, now: now)
        #expect(afterPartial.subscriptionTier == .pro)
        if case let .claude(storedPartial) = try await keychain.readCredentials(slotID: partialPro.credentialSlotID) {
            #expect(storedPartial.subscriptionType != "free")
        } else {
            Issue.record("Expected partial profile credentials in Keychain")
        }

        // 3. Authoritative canceled response without organization_type downgrades to .free AND replaces stale paid plan with claude_free.
        let canceledPro = AccountProfile(
            id: AccountID("claude-canceled-no-orgtype"),
            provider: .claude,
            label: "Canceled Pro",
            email: "canceled@example.test",
            plan: "claude_pro",
            providerAccountID: "89898989-1111-1111-1111-111111111111",
            organizationID: "org-canceled-pro",
            subscriptionTier: .pro,
            rawTier: "default_claude_ai",
            tokenExpiresAt: now.addingTimeInterval(7200)
        )
        try await keychain.writeCredentials(
            .claude(ClaudeOAuthCredentials(
                accessToken: "SYNTHETIC_CANCELED_ACCESS",
                refreshToken: "SYNTHETIC_CANCELED_REFRESH",
                expiresAt: now.addingTimeInterval(7200),
                scopes: ["user:inference", "user:profile"],
                subscriptionType: "pro",
                rateLimitTier: "default_claude_ai"
            )),
            slotID: canceledPro.credentialSlotID
        )
        await transport.setHandler { _ in
            HTTPResponse(
                statusCode: 200,
                body: Data(#"{"account":{"uuid":"89898989-1111-1111-1111-111111111111"},"organization":{"uuid":"org-canceled-pro","rate_limit_tier":"default_claude_ai","subscription_status":"canceled"}}"#.utf8)
            )
        }
        let afterCanceled = try await adapter.fetchProfileIfNeeded(for: canceledPro, force: true, now: now)
        #expect(afterCanceled.subscriptionTier == .free)
        #expect(afterCanceled.plan == "claude_free")
    }
}

// MARK: - Wave 1 Regressions: Live-Only Import Scan, Loopback Login Robustness, Haiku Model Fallback & Captive Portal

/// Forwards to the shared `/usr/bin/security -i` mock while recording every request (command + timeout).
private actor RecordingSecuritySubprocessRunner: SubprocessRunning {
    private let backing: MockSecuritySubprocessRunner
    private var recorded: [SubprocessRequest] = []

    init(backing: MockSecuritySubprocessRunner) {
        self.backing = backing
    }

    func requests() -> [SubprocessRequest] {
        recorded
    }

    func run(_ request: SubprocessRequest) async throws -> SubprocessResult {
        recorded.append(request)
        return try await backing.run(request)
    }
}

private final class LoopbackProbeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var probeTask: Task<[String], Never>?

    func store(_ task: Task<[String], Never>) {
        lock.withLock { probeTask = task }
    }

    func awaitNotes() async -> [String] {
        let task = lock.withLock { probeTask }
        guard let task else { return [] }
        return await task.value
    }
}

/// Resolves `host` the way a browser would and connects to the first loopback address that accepts.
private func claudeTestConnectToHost(_ host: String, port: UInt16) -> Int32 {
    var hints = addrinfo()
    hints.ai_family = AF_UNSPEC
    hints.ai_socktype = SOCK_STREAM
    var result: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, String(port), &hints, &result) == 0, let first = result else {
        return -1
    }
    defer { freeaddrinfo(result) }
    var candidate: UnsafeMutablePointer<addrinfo>? = first
    while let info = candidate {
        let fd = Darwin.socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
        if fd >= 0 {
            if Darwin.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 {
                return fd
            }
            Darwin.close(fd)
        }
        candidate = info.pointee.ai_next
    }
    return -1
}

private func claudeTestSend(_ text: String, to fd: Int32) {
    let bytes = Array(text.utf8)
    bytes.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var offset = 0
        while offset < raw.count {
            let written = Darwin.write(fd, base + offset, raw.count - offset)
            if written <= 0 { return }
            offset += written
        }
    }
}

private func claudeTestReadResponse(from fd: Int32, timeoutSeconds: Int = 5) -> String {
    var timeout = timeval(tv_sec: Int(timeoutSeconds), tv_usec: 0)
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var buffer = [UInt8](repeating: 0, count: 8_192)
    var received = Data()
    while received.count < buffer.count {
        let count = buffer.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return Darwin.read(fd, base, raw.count)
        }
        if count <= 0 { break }
        received.append(contentsOf: buffer[0..<count])
    }
    return String(decoding: received, as: UTF8.self)
}

/// `true` when the peer closes `fd` without ever sending a byte (EOF) within the timeout.
private func claudeTestWaitForHangup(fd: Int32, timeoutMilliseconds: Int) -> Bool {
    var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    guard Darwin.poll(&pfd, 1, Int32(timeoutMilliseconds)) > 0 else { return false }
    var byte: UInt8 = 0
    let count = withUnsafeMutableBytes(of: &byte) { raw in
        Darwin.recv(fd, raw.baseAddress, 1, 0)
    }
    return count == 0
}

private func claudeTestJSONString(_ data: Data?, key: String) -> String? {
    guard let data,
          let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else {
        return nil
    }
    return object[key] as? String
}

private func claudeTestHaikuProbeModel(_ request: HTTPRequest) -> String? {
    claudeTestJSONString(request.body, key: "model")
}

private func claudeTestHaikuHeaderResponse(resetUnix: Int) -> HTTPResponse {
    HTTPResponse(
        statusCode: 200,
        headers: [
            "anthropic-ratelimit-unified-5h-utilization": "0.42",
            "anthropic-ratelimit-unified-5h-reset": "\(resetUnix)",
            "anthropic-ratelimit-unified-7d-utilization": "0.10",
            "anthropic-ratelimit-unified-7d-reset": "\(resetUnix + 604_800)",
        ]
    )
}

@Suite("Claude live-only import scan, loopback login, Haiku model fallback and captive-portal regressions")
struct ClaudeWave1RegressionTests {
    // MARK: scanLiveCandidateOnly

    @Test("scanLiveCandidateOnly discovers only the live Claude login with zero dump-keychain/listAccountNames calls and ignores ~/.claude-swap-backup/sequence.json")
    func scanLiveCandidateOnlySkipsDumpKeychainAndSequence() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // A claude-swap backup that a full scan imports (two numbered accounts); the live-only scan must ignore it.
        let backupDir = tempHome.appendingPathComponent(".claude-swap-backup", isDirectory: true)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let sequenceURL = backupDir.appendingPathComponent("sequence.json", isDirectory: false)
        let sequenceData = Data(#"{"activeAccountNumber": 2, "sequence": [1, 2], "accounts": {"1": {"email": "swap-one@example.test", "uuid": "aaaaaaaa-1111-1111-1111-111111111111"}, "2": {"email": "swap-two@example.test", "accountUuid": "aaaaaaaa-2222-2222-2222-222222222222"}}}"#.utf8)
        try sequenceData.write(to: sequenceURL)

        let swapExpiryMs = Int64(now.addingTimeInterval(3600).timeIntervalSince1970 * 1000)
        let liveExpiryMs = Int64(now.addingTimeInterval(7200).timeIntervalSince1970 * 1000)
        let securityRunner = MockSecuritySubprocessRunner()
        for swapSlot in ["swap-one@example.test", "swap-two@example.test"] {
            await securityRunner.setSecret(
                Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_SWAP_IGNORED","refreshToken":"SYNTHETIC_SWAP_REFRESH","expiresAt":\#(swapExpiryMs)}}"#.utf8),
                service: TurnaKeychainConstants.claudeSwapService,
                account: swapSlot
            )
        }
        await securityRunner.setSecret(
            Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_LIVE_ONLY_ACCESS","refreshToken":"SYNTHETIC_LIVE_ONLY_REFRESH","expiresAt":\#(liveExpiryMs),"subscriptionType":"max","rateLimitTier":"default_claude_max_20x"}}"#.utf8),
            service: TurnaKeychainConstants.claudeSharedService,
            account: "test-user"
        )

        let claudeJSONURL = tempHome.appendingPathComponent(".claude.json", isDirectory: false)
        let liveConfigData = Data(#"{"oauthAccount":{"accountUuid":"11111111-1111-1111-1111-111111111111","emailAddress":"alpha@example.test","organizationUuid":"org-alpha-001","organizationName":"Alpha Lab"}}"#.utf8)
        try liveConfigData.write(to: claudeJSONURL)

        func makeImporter(recorder: RecordingSecuritySubprocessRunner, home: URL = tempHome) -> ClaudeSwapImporter {
            ClaudeSwapImporter(
                homeDirectory: home,
                macOSUsername: "test-user",
                sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: recorder),
                logger: TurnaLogger(logFileURL: nil)
            )
        }

        func commands(_ recorder: RecordingSecuritySubprocessRunner) async -> [String] {
            let requests = await recorder.requests()
            return requests.map { String(decoding: $0.stdinData ?? Data(), as: UTF8.self) }
        }

        // 1. Default (interactive prompt allowed): only the live login is returned, via a single targeted Keychain read.
        let liveRecorder = RecordingSecuritySubprocessRunner(backing: securityRunner)
        let candidates = await makeImporter(recorder: liveRecorder).scanLiveCandidateOnly(now: now)
        #expect(candidates.count == 1)
        let live = try #require(candidates.first)
        #expect(live.profile.email == "alpha@example.test")
        #expect(live.profile.providerAccountID == "11111111-1111-1111-1111-111111111111")
        #expect(live.profile.importSource == .liveDetected)
        #expect(live.sourceName == "claude-swap")
        #expect(live.isCurrentlyActiveInSource)
        #expect(live.attentionMessage == nil)
        #expect(live.profile.subscriptionTier == .max20x)
        guard case let .claude(liveCredentials)? = live.credentials else {
            Issue.record("Expected the live Claude OAuth credentials")
            return
        }
        #expect(liveCredentials.accessToken == "SYNTHETIC_LIVE_ONLY_ACCESS")
        #expect(liveCredentials.refreshToken == "SYNTHETIC_LIVE_ONLY_REFRESH")
        #expect(liveCredentials.expiresAt == now.addingTimeInterval(7200))

        let liveCommands = await commands(liveRecorder)
        #expect(liveCommands == ["find-generic-password -w -s \"Claude Code-credentials\" -a \"test-user\"\n"])
        #expect(!liveCommands.contains { $0.contains("dump-keychain") })
        let liveRequests = await liveRecorder.requests()
        #expect(liveRequests.allSatisfy { $0.timeoutSeconds >= 45.0 })

        // 2. Non-interactive variant keeps the 8s subprocess budget and still never lists Keychain accounts.
        let nonInteractiveRecorder = RecordingSecuritySubprocessRunner(backing: securityRunner)
        let nonInteractiveCandidates = await makeImporter(recorder: nonInteractiveRecorder).scanLiveCandidateOnly(now: now, allowInteractivePrompt: false)
        #expect(nonInteractiveCandidates.count == 1)
        let nonInteractiveRequests = await nonInteractiveRecorder.requests()
        #expect(nonInteractiveRequests.count == 1)
        #expect(nonInteractiveRequests.first?.timeoutSeconds == 8.0)
        #expect((await commands(nonInteractiveRecorder)) == liveCommands)

        // Control: the full scan really does see the claude-swap backup and issues dump-keychain for it.
        let fullRecorder = RecordingSecuritySubprocessRunner(backing: securityRunner)
        let fullCandidates = try await makeImporter(recorder: fullRecorder).scanCandidates(now: now)
        let fullEmails = Set(fullCandidates.compactMap(\.profile.email))
        #expect(fullEmails.contains("swap-one@example.test") && fullEmails.contains("swap-two@example.test"))
        #expect((await commands(fullRecorder)).contains { $0.contains("dump-keychain") })

        // Strictly read-only: source files untouched and zero Keychain mutations across every scan.
        #expect(try Data(contentsOf: sequenceURL) == sequenceData)
        #expect(try Data(contentsOf: claudeJSONURL) == liveConfigData)
        let mutations = await securityRunner.mutationCounts()
        #expect(mutations.writes == 0 && mutations.deletes == 0)

        // 3. No live login at all: empty result after the single targeted Keychain read.
        let emptyHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: emptyHome) }
        let emptyRecorder = RecordingSecuritySubprocessRunner(backing: MockSecuritySubprocessRunner())
        let emptyCandidates = await makeImporter(recorder: emptyRecorder, home: emptyHome).scanLiveCandidateOnly(now: now)
        #expect(emptyCandidates.isEmpty)
        #expect((await commands(emptyRecorder)) == ["find-generic-password -w -s \"Claude Code-credentials\" -a \"test-user\"\n"])

        // 4. Keychain missing the live entry: falls back to ~/.claude/.credentials.json (still zero dump-keychain).
        let fileHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: fileHome) }
        try FileManager.default.createDirectory(at: fileHome.appendingPathComponent(".claude", isDirectory: true), withIntermediateDirectories: true)
        let fileExpiryMs = Int64(now.addingTimeInterval(5400).timeIntervalSince1970 * 1000)
        try Data(#"{"claudeAiOauth":{"accessToken":"SYNTHETIC_LIVE_FILE_ACCESS","refreshToken":"SYNTHETIC_LIVE_FILE_REFRESH","expiresAt":\#(fileExpiryMs),"subscriptionType":"pro"}}"#.utf8)
            .write(to: fileHome.appendingPathComponent(".claude/.credentials.json", isDirectory: false))
        try Data(#"{"oauthAccount":{"accountUuid":"77777777-1111-1111-1111-111111111111","emailAddress":"file-fallback@example.test"}}"#.utf8)
            .write(to: fileHome.appendingPathComponent(".claude.json", isDirectory: false))
        let fileRecorder = RecordingSecuritySubprocessRunner(backing: MockSecuritySubprocessRunner())
        let fileCandidates = await makeImporter(recorder: fileRecorder, home: fileHome).scanLiveCandidateOnly(now: now)
        #expect(fileCandidates.count == 1)
        guard case let .claude(fileCredentials)? = fileCandidates.first?.credentials else {
            Issue.record("Expected credentials from ~/.claude/.credentials.json")
            return
        }
        #expect(fileCredentials.accessToken == "SYNTHETIC_LIVE_FILE_ACCESS")
        #expect((await commands(fileRecorder)) == ["find-generic-password -w -s \"Claude Code-credentials\" -a \"test-user\"\n"])

        // 5. API-key Keychain entry: degraded, inactive candidate with an attention note, still without dump-keychain.
        let apiKeyHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: apiKeyHome) }
        let apiKeyRunner = MockSecuritySubprocessRunner()
        await apiKeyRunner.setSecret(
            Data(#"{"primaryApiKey":"sk-ant-SYNTHETIC_LIVE_API_KEY"}"#.utf8),
            service: TurnaKeychainConstants.claudeSharedService,
            account: "test-user"
        )
        try Data(#"{"oauthAccount":{"accountUuid":"99999999-1111-1111-1111-111111999999","emailAddress":"apikey-user@example.test"}}"#.utf8)
            .write(to: apiKeyHome.appendingPathComponent(".claude.json", isDirectory: false))
        let apiKeyRecorder = RecordingSecuritySubprocessRunner(backing: apiKeyRunner)
        let apiKeyCandidates = await makeImporter(recorder: apiKeyRecorder, home: apiKeyHome).scanLiveCandidateOnly(now: now)
        #expect(apiKeyCandidates.count == 1)
        let apiKeyCandidate = try #require(apiKeyCandidates.first)
        #expect(apiKeyCandidate.credentials == nil)
        #expect(apiKeyCandidate.isCurrentlyActiveInSource == false)
        #expect(apiKeyCandidate.profile.health == .degraded)
        #expect(apiKeyCandidate.attentionMessage?.contains("API key") == true)
        #expect((await commands(apiKeyRecorder)) == ["find-generic-password -w -s \"Claude Code-credentials\" -a \"test-user\"\n"])
    }

    // MARK: Loopback login

    private func performLoopbackLogin(
        using adapter: ClaudeAdapter,
        now: Date,
        callbackTarget: @escaping @Sendable (_ state: String) -> String
    ) async -> Result<ClaudeOAuthAuthorizationResult, ProviderAdapterError> {
        do {
            let result = try await adapter.authorizeAccountInteractive(timeoutSeconds: 20, now: now) { authURL in
                let queryItems = URLComponents(url: authURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let state = queryItems.first { $0.name == "state" }?.value ?? ""
                let redirectURI = queryItems.first { $0.name == "redirect_uri" }?.value ?? ""
                let port = URL(string: redirectURI)?.port ?? 0
                let targetPath = callbackTarget(state)
                Task.detached {
                    let fd = claudeTestConnectToHost("localhost", port: UInt16(port))
                    if fd >= 0 {
                        claudeTestSend("GET \(targetPath) HTTP/1.1\r\nHost: localhost\r\n\r\n", to: fd)
                        _ = claudeTestReadResponse(from: fd)
                        Darwin.close(fd)
                    }
                }
            }
            return .success(result)
        } catch let error as ProviderAdapterError {
            return .failure(error)
        } catch {
            Issue.record("Unexpected non-ProviderAdapterError: \(error)")
            return .failure(.invalidResponse(message: "SYNTHETIC_UNEXPECTED_ERROR"))
        }
    }

    @Test("Claude loopback login survives idle 0-byte speculative preconnects and non-callback probes before the real localhost /callback, then completes the PKCE exchange")
    func loopbackLoginSurvivesIdlePreconnects() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let keychain = InMemoryKeychainStore()
        let transport = MockHTTPTransport { request in
            if request.url == ClaudeAdapterConstants.tokenRefreshEndpoint {
                return HTTPResponse(statusCode: 200, body: Data(#"{"access_token":"SYNTHETIC_LOOPBACK_ACCESS","refresh_token":"SYNTHETIC_LOOPBACK_REFRESH","expires_in":3600,"scope":"user:inference user:profile"}"#.utf8))
            }
            if request.url == ClaudeAdapterConstants.profileEndpoint {
                return HTTPResponse(statusCode: 200, body: Data(#"{"account":{"uuid":"bbbbbbbb-1111-1111-1111-111111111111","email":"loopback@example.test","display_name":"Loopback User"},"organization":{"uuid":"org-loopback-001","name":"Loopback Lab","organization_type":"claude_max","rate_limit_tier":"default_claude_max_20x"}}"#.utf8))
            }
            Issue.record("Unexpected URL: \(request.url)")
            return HTTPResponse(statusCode: 404)
        }
        let adapter = ClaudeAdapter(
            httpTransport: transport,
            keychain: keychain,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: MockSecuritySubprocessRunner()),
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: tempHome,
            macOSUsername: "test-user",
            clock: { now }
        )
        let recorder = LoopbackProbeRecorder()

        let result = try await adapter.authorizeAccountInteractive(timeoutSeconds: 20, now: now) { authURL in
            let queryItems = URLComponents(url: authURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func queryValue(_ name: String) -> String? {
                queryItems.first { $0.name == name }?.value
            }
            guard let redirectURI = queryValue("redirect_uri"),
                  let state = queryValue("state"),
                  let challenge = queryValue("code_challenge"),
                  let redirectURL = URL(string: redirectURI),
                  let port = redirectURL.port
            else {
                Issue.record("Malformed Claude authorization URL: \(authURL)")
                return
            }
            recorder.store(Task.detached { () -> [String] in
                var notes = [
                    "redirect=\(redirectURL.scheme ?? "")://\(redirectURL.host ?? "")\(redirectURL.path)",
                    "port=\(port)",
                    "state=\(state)",
                    "challenge=\(challenge)",
                ]

                // A. Speculative idle preconnect: never sends a byte; the listener must drop it and keep waiting.
                let idleFD = claudeTestConnectToHost("localhost", port: UInt16(port))
                if idleFD >= 0 {
                    notes.append(claudeTestWaitForHangup(fd: idleFD, timeoutMilliseconds: 5_000) ? "idle-preconnect-dropped" : "idle-preconnect-not-dropped")
                    Darwin.close(idleFD)
                } else {
                    notes.append("idle-preconnect-connect-failed")
                }

                // A2. Second speculative connection, closed immediately (0 bytes + EOF).
                let eofFD = claudeTestConnectToHost("localhost", port: UInt16(port))
                if eofFD >= 0 {
                    Darwin.close(eofFD)
                    notes.append("zero-byte-eof-preconnect-sent")
                }
                try? await Task.sleep(nanoseconds: 150_000_000)

                // B. Browser probe for /favicon.ico is answered with 404 and must not consume the single callback.
                let probeFD = claudeTestConnectToHost("localhost", port: UInt16(port))
                if probeFD >= 0 {
                    claudeTestSend("GET /favicon.ico HTTP/1.1\r\nHost: localhost\r\n\r\n", to: probeFD)
                    notes.append(claudeTestReadResponse(from: probeFD).contains("404 Not Found") ? "favicon-probe-404" : "favicon-probe-unexpected")
                    Darwin.close(probeFD)
                }
                try? await Task.sleep(nanoseconds: 150_000_000)

                // C. The real browser callback.
                let callbackFD = claudeTestConnectToHost("localhost", port: UInt16(port))
                if callbackFD >= 0 {
                    claudeTestSend("GET /callback?code=SYNTHETIC_CALLBACK_CODE&state=\(state) HTTP/1.1\r\nHost: localhost\r\n\r\n", to: callbackFD)
                    notes.append(claudeTestReadResponse(from: callbackFD).contains("Authorization Complete") ? "callback-200" : "callback-unexpected")
                    Darwin.close(callbackFD)
                }
                return notes
            })
        }
        let notes = await recorder.awaitNotes()

        func noteValue(_ key: String) -> String? {
            notes.first { $0.hasPrefix("\(key)=") }.map { String($0.dropFirst(key.count + 1)) }
        }
        #expect(noteValue("redirect") == "http://localhost/callback")
        #expect(notes.contains("idle-preconnect-dropped"))
        #expect(notes.contains("zero-byte-eof-preconnect-sent"))
        #expect(notes.contains("favicon-probe-404"))
        #expect(notes.contains("callback-200"))
        #expect(!notes.contains { $0.hasSuffix("-unexpected") || $0.hasSuffix("-failed") })

        // The login completes and is persisted.
        #expect(result.credentials.accessToken == "SYNTHETIC_LOOPBACK_ACCESS")
        #expect(result.credentials.refreshToken == "SYNTHETIC_LOOPBACK_REFRESH")
        #expect(result.credentials.expiresAt == now.addingTimeInterval(3600))
        #expect(result.credentials.scopes == ["user:inference", "user:profile"])
        #expect(result.profile.email == "loopback@example.test")
        #expect(result.profile.label == "Loopback User")
        #expect(result.profile.providerAccountID == "bbbbbbbb-1111-1111-1111-111111111111")
        #expect(result.profile.organizationID == "org-loopback-001")
        #expect(result.profile.subscriptionTier == .max20x)
        #expect(result.profile.importSource == .manual)
        #expect(result.profile.health == .ready)
        #expect(result.profile.lastRefreshedAt == now)
        let stored = try await keychain.readCredentials(slotID: result.profile.credentialSlotID)
        #expect(stored == .claude(result.credentials))

        // Exactly one token exchange + one profile fetch, with the callback code, state, redirect URI and a PKCE verifier
        // that hashes (S256) to the challenge advertised in the authorization URL.
        let requests = await transport.recordedRequests()
        #expect(requests.count == 2)
        let tokenRequest = try #require(requests.first)
        #expect(tokenRequest.url == ClaudeAdapterConstants.tokenRefreshEndpoint)
        #expect(tokenRequest.method == .post)
        #expect(tokenRequest.headers["Content-Type"] == "application/json")
        let tokenBody = tokenRequest.body
        let tokenObject = try #require((try? JSONSerialization.jsonObject(with: tokenBody ?? Data())) as? [String: Any])
        #expect(tokenObject["grant_type"] as? String == "authorization_code")
        #expect(tokenObject["code"] as? String == "SYNTHETIC_CALLBACK_CODE")
        #expect(tokenObject["state"] as? String == noteValue("state"))
        #expect(tokenObject["client_id"] as? String == ClaudeAdapterConstants.publicOAuthClientID)
        #expect(tokenObject["redirect_uri"] as? String == "http://localhost:\(noteValue("port") ?? "")/callback")
        let codeVerifier = try #require(tokenObject["code_verifier"] as? String)
        let recomputedChallenge = Data(SHA256.hash(data: Data(codeVerifier.utf8)))
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        #expect(recomputedChallenge == noteValue("challenge"))
        #expect(requests.last?.url == ClaudeAdapterConstants.profileEndpoint)
        #expect(requests.last?.headers["Authorization"] == "Bearer SYNTHETIC_LOOPBACK_ACCESS")
    }

    @Test("Claude loopback login rejects a mismatched state and a declined callback before any token exchange, and maps a captive-portal token endpoint to transientNetwork")
    func loopbackCallbackValidationAndCaptivePortalTokenExchange() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let transport = MockHTTPTransport { request in
            if request.url == ClaudeAdapterConstants.tokenRefreshEndpoint {
                return HTTPResponse(statusCode: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data("<html><body>Captive Portal</body></html>".utf8))
            }
            Issue.record("Unexpected URL: \(request.url)")
            return HTTPResponse(statusCode: 404)
        }
        let keychain = InMemoryKeychainStore()
        let adapter = ClaudeAdapter(
            httpTransport: transport,
            keychain: keychain,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: MockSecuritySubprocessRunner()),
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: tempHome,
            macOSUsername: "test-user",
            clock: { now }
        )

        // 1. State mismatch: the callback page is still served, but the exchange is refused before any HTTP call.
        let mismatch = await performLoopbackLogin(using: adapter, now: now) { _ in
            "/callback?code=SYNTHETIC_CALLBACK_CODE&state=SYNTHETIC_WRONG_STATE"
        }
        guard case let .failure(mismatchError) = mismatch else {
            Issue.record("Expected a state mismatch to fail the login")
            return
        }
        guard case let .invalidResponse(mismatchMessage) = mismatchError else {
            Issue.record("Unexpected error: \(mismatchError)")
            return
        }
        #expect(mismatchMessage.contains("state mismatch"))
        #expect((await transport.recordedRequests()).isEmpty)

        // 2. Declined by the user (error=access_denied).
        let declined = await performLoopbackLogin(using: adapter, now: now) { _ in
            "/callback?error=access_denied&error_description=SYNTHETIC_DECLINED_BY_USER"
        }
        guard case let .failure(declinedError) = declined else {
            Issue.record("Expected access_denied to fail the login")
            return
        }
        guard case let .invalidResponse(declinedMessage) = declinedError else {
            Issue.record("Unexpected error: \(declinedError)")
            return
        }
        #expect(declinedMessage == "Claude authorization was declined: SYNTHETIC_DECLINED_BY_USER")
        #expect((await transport.recordedRequests()).isEmpty)

        // 3. Valid callback, but the token endpoint answers with a captive-portal page instead of JSON.
        let captive = await performLoopbackLogin(using: adapter, now: now) { state in
            "/callback?code=SYNTHETIC_CALLBACK_CODE&state=\(state)"
        }
        guard case let .failure(captiveError) = captive else {
            Issue.record("Expected a captive-portal token endpoint to fail the login")
            return
        }
        guard case let .transientNetwork(captiveMessage) = captiveError else {
            Issue.record("Unexpected error: \(captiveError)")
            return
        }
        #expect(captiveMessage.contains("HTML") && captiveMessage.contains("captive portal"))
        let requests = await transport.recordedRequests()
        #expect(requests.count == 1)
        #expect(requests.first?.url == ClaudeAdapterConstants.tokenRefreshEndpoint)
        // Nothing was persisted for any of the failed logins.
        #expect(try await keychain.listAccounts(forService: TurnaKeychainConstants.ownService).isEmpty)
    }

    // MARK: Haiku probe

    @Test("Haiku probe falls back from a 404 model-not-found primary to claude-haiku-4-5-20251001 and remembers the resolved model")
    func haikuProbeFallsBackTo45HaikuOn404() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }
        let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))
        let keychain = InMemoryKeychainStore()
        let account = makeClaudeAccount(id: "claude-haiku-404", uuid: "cccccccc-1111-1111-1111-111111111111", expiresAt: clock.now().addingTimeInterval(28_800))
        try await keychain.writeCredentials(
            .claude(makeClaudeCredentials(access: "SYNTHETIC_HAIKU_404_ACCESS", expiresAt: clock.now().addingTimeInterval(28_800))),
            slotID: account.credentialSlotID
        )

        let resetUnix = Int(clock.now().addingTimeInterval(3600).timeIntervalSince1970)
        let transport = MockHTTPTransport { request in
            let body = String(decoding: request.body ?? Data(), as: UTF8.self)
            if body.contains("\"model\":\"claude-haiku-5-5\"") {
                return HTTPResponse(statusCode: 404, body: Data(#"{"type":"error","error":{"type":"not_found_error","message":"model: claude-haiku-5-5"}}"#.utf8))
            }
            return claudeTestHaikuHeaderResponse(resetUnix: resetUnix)
        }
        let adapter = ClaudeAdapter(
            httpTransport: transport,
            keychain: keychain,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: MockSecuritySubprocessRunner()),
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: tempHome,
            macOSUsername: "test-user",
            clock: { clock.now() },
            enableHaikuFallback: true,
            jitterProvider: { 0.0 }
        )

        let snapshot = try await adapter.probeQuotaViaHaikuHeaders(for: account, now: clock.now())
        #expect(snapshot.source == .haikuHeaderProbe)
        #expect(snapshot.accountID == account.id)
        #expect(abs(snapshot.primaryWindow.utilization - 0.42) < 1e-6)
        #expect(snapshot.primaryWindow.resetsAt == Date(timeIntervalSince1970: TimeInterval(resetUnix)))
        #expect(abs((snapshot.secondaryWindow?.utilization ?? 1.0) - 0.10) < 1e-6)

        var requests = await transport.recordedRequests()
        #expect(requests.count == 2)
        #expect(requests.map { claudeTestHaikuProbeModel($0) } == ["claude-haiku-5-5", "claude-haiku-4-5-20251001"])
        #expect(requests.allSatisfy { $0.url == ClaudeAdapterConstants.messagesEndpoint && $0.headers["Authorization"] == "Bearer SYNTHETIC_HAIKU_404_ACCESS" })

        // The accepted fallback model is remembered: the next probe (after the 300s cooldown) skips the rejected primary.
        clock.advance(by: ClaudeAdapterConstants.haikuProbeCooldownSeconds)
        let second = try await adapter.probeQuotaViaHaikuHeaders(for: account, now: clock.now())
        #expect(second.source == .haikuHeaderProbe)
        requests = await transport.recordedRequests()
        #expect(requests.count == 3)
        #expect(claudeTestHaikuProbeModel(requests[2]) == "claude-haiku-4-5-20251001")
    }

    @Test("Haiku probe walks the whole model ladder on 400 not_found_error / 404, keeps 403 and 401 semantics, fails once every candidate is unknown, and honours the 300s cooldown")
    func haikuProbeModelLadderEdges() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }
        let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))
        let keychain = InMemoryKeychainStore()
        let resetUnix = Int(clock.now().addingTimeInterval(3600).timeIntervalSince1970)
        let notFound400 = Data(#"{"type":"error","error":{"type":"not_found_error","message":"The model does not exist or you do not have access to it."}}"#.utf8)

        // 1. 400 not_found_error on the primary and 404 on the 4-5 fallback -> third candidate succeeds.
        let ladderAccount = makeClaudeAccount(id: "claude-haiku-ladder", uuid: "cccccccc-2222-2222-2222-222222222222", expiresAt: clock.now().addingTimeInterval(28_800))
        try await keychain.writeCredentials(.claude(makeClaudeCredentials(access: "SYNTHETIC_HAIKU_LADDER_ACCESS", expiresAt: clock.now().addingTimeInterval(28_800))), slotID: ladderAccount.credentialSlotID)
        let ladderTransport = MockHTTPTransport { request in
            switch claudeTestHaikuProbeModel(request) {
            case "claude-haiku-5-5":
                return HTTPResponse(statusCode: 400, body: notFound400)
            case "claude-haiku-4-5-20251001":
                return HTTPResponse(statusCode: 404)
            default:
                return claudeTestHaikuHeaderResponse(resetUnix: resetUnix)
            }
        }
        let ladderAdapter = ClaudeAdapter(
            httpTransport: ladderTransport, keychain: keychain,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: MockSecuritySubprocessRunner()),
            logger: TurnaLogger(logFileURL: nil), homeDirectory: tempHome, macOSUsername: "test-user",
            clock: { clock.now() }, enableHaikuFallback: true, jitterProvider: { 0.0 }
        )
        let ladderSnapshot = try await ladderAdapter.probeQuotaViaHaikuHeaders(for: ladderAccount, now: clock.now())
        #expect(ladderSnapshot.source == .haikuHeaderProbe)
        let ladderRequests = await ladderTransport.recordedRequests()
        #expect(ladderRequests.map { claudeTestHaikuProbeModel($0) } == [
            "claude-haiku-5-5",
            "claude-haiku-4-5-20251001",
            "claude-3-5-haiku-20241022",
        ])

        // 2. Every candidate unknown -> invalidResponse after exactly three requests (no infinite ladder).
        let exhaustedAccount = makeClaudeAccount(id: "claude-haiku-exhausted", uuid: "cccccccc-3333-3333-3333-333333333333", expiresAt: clock.now().addingTimeInterval(28_800))
        try await keychain.writeCredentials(.claude(makeClaudeCredentials(access: "SYNTHETIC_HAIKU_EXHAUSTED_ACCESS", expiresAt: clock.now().addingTimeInterval(28_800))), slotID: exhaustedAccount.credentialSlotID)
        let exhaustedTransport = MockHTTPTransport { _ in HTTPResponse(statusCode: 404) }
        let exhaustedAdapter = ClaudeAdapter(
            httpTransport: exhaustedTransport, keychain: keychain,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: MockSecuritySubprocessRunner()),
            logger: TurnaLogger(logFileURL: nil), homeDirectory: tempHome, macOSUsername: "test-user",
            clock: { clock.now() }, enableHaikuFallback: true, jitterProvider: { 0.0 }
        )
        do {
            _ = try await exhaustedAdapter.probeQuotaViaHaikuHeaders(for: exhaustedAccount, now: clock.now())
            Issue.record("Expected invalidResponse once every Haiku candidate is unknown")
        } catch let err as ProviderAdapterError {
            guard case let .invalidResponse(message) = err else {
                Issue.record("Unexpected error: \(err)")
                return
            }
            #expect(message.contains("did not contain unified ratelimit headers"))
        }
        #expect((await exhaustedTransport.recordedRequests()).count == ClaudeAdapterConstants.haikuFallbackModels.count + 1)

        // 3. A 403 on the probe is an auth classification, not a model fallback.
        let forbiddenTransport = MockHTTPTransport { _ in
            HTTPResponse(
                statusCode: 403,
                body: Data(#"{"error":{"type":"permission_error","message":"SYNTHETIC blocked","details":{"error_code":"oauth_not_allowed_for_organization"}}}"#.utf8)
            )
        }
        let forbiddenAdapter = ClaudeAdapter(
            httpTransport: forbiddenTransport, keychain: keychain,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: MockSecuritySubprocessRunner()),
            logger: TurnaLogger(logFileURL: nil), homeDirectory: tempHome, macOSUsername: "test-user",
            clock: { clock.now() }, enableHaikuFallback: true, jitterProvider: { 0.0 }
        )
        do {
            _ = try await forbiddenAdapter.probeQuotaViaHaikuHeaders(for: exhaustedAccount, now: clock.now())
            Issue.record("Expected quarantinable(.validationBlocked) for a 403 probe")
        } catch let err as ProviderAdapterError {
            guard case let .quarantinable(reason, _) = err else {
                Issue.record("Unexpected error: \(err)")
                return
            }
            #expect(reason == .validationBlocked)
        }
        #expect((await forbiddenTransport.recordedRequests()).count == 1)

        // 4. Cooldown: an immediate second probe is rate-limited to the remaining 300s window without any HTTP call.
        do {
            _ = try await ladderAdapter.probeQuotaViaHaikuHeaders(for: ladderAccount, now: clock.now().addingTimeInterval(30))
            Issue.record("Expected rateLimited during the Haiku probe cooldown")
        } catch let err as ProviderAdapterError {
            guard case let .rateLimited(retryAfter, _) = err else {
                Issue.record("Unexpected error: \(err)")
                return
            }
            #expect(abs((retryAfter ?? 0) - 270.0) < 1.0)
        }
        #expect((await ladderTransport.recordedRequests()).count == 3)

        // 5. Per-account isolation: another account on the same adapter still tries the primary `claude-haiku-5-5` first.
        let siblingAccount = makeClaudeAccount(id: "claude-haiku-sibling", uuid: "cccccccc-4444-4444-4444-444444444444", expiresAt: clock.now().addingTimeInterval(28_800))
        try await keychain.writeCredentials(.claude(makeClaudeCredentials(access: "SYNTHETIC_HAIKU_SIBLING_ACCESS", expiresAt: clock.now().addingTimeInterval(28_800))), slotID: siblingAccount.credentialSlotID)
        _ = try await ladderAdapter.probeQuotaViaHaikuHeaders(for: siblingAccount, now: clock.now())
        let allLadderModels = (await ladderTransport.recordedRequests()).map { claudeTestHaikuProbeModel($0) }
        #expect(Array(allLadderModels.suffix(3)) == [
            "claude-haiku-5-5",
            "claude-haiku-4-5-20251001",
            "claude-3-5-haiku-20241022",
        ])
    }

    // MARK: Captive portal

    @Test("200 text/html from the Claude usage API, profile API and OAuth token endpoint maps to transientNetwork instead of invalidResponse")
    func captivePortalHTMLIsTransientNetwork() async throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let html = "<!DOCTYPE html><html><head><title>Captive Portal</title></head><body>Sign in to the network.</body></html>"

        let keychain = InMemoryKeychainStore()
        let account = makeClaudeAccount(id: "claude-captive", uuid: "eeeeeeee-1111-1111-1111-111111111111", expiresAt: now.addingTimeInterval(28_800))
        try await keychain.writeCredentials(
            .claude(makeClaudeCredentials(access: "SYNTHETIC_CLAUDE_CAPTIVE_ACCESS", expiresAt: now.addingTimeInterval(28_800))),
            slotID: account.credentialSlotID
        )
        let expiredAccount = makeClaudeAccount(id: "claude-captive-expired", uuid: "eeeeeeee-2222-2222-2222-222222222222", expiresAt: now.addingTimeInterval(-60))
        try await keychain.writeCredentials(
            .claude(makeClaudeCredentials(access: "SYNTHETIC_CLAUDE_CAPTIVE_EXPIRED_ACCESS", expiresAt: now.addingTimeInterval(-60))),
            slotID: expiredAccount.credentialSlotID
        )

        let transport = MockHTTPTransport { _ in HTTPResponse(statusCode: 500) }
        let adapter = ClaudeAdapter(
            httpTransport: transport,
            keychain: keychain,
            sharedKeychainBridge: SharedKeychainBridge(subprocessRunner: MockSecuritySubprocessRunner()),
            logger: TurnaLogger(logFileURL: nil),
            homeDirectory: tempHome,
            macOSUsername: "test-user",
            clock: { now }
        )

        func expectTransientNetwork(_ label: String, _ operation: () async throws -> Void) async -> ProviderAdapterError? {
            do {
                try await operation()
                Issue.record("[\(label)] Expected transientNetwork")
                return nil
            } catch let error as ProviderAdapterError {
                guard case let .transientNetwork(message) = error else {
                    Issue.record("[\(label)] Unexpected error: \(error)")
                    return error
                }
                #expect(message.contains("HTML"))
                #expect(message.contains("captive portal"))
                return error
            } catch {
                Issue.record("[\(label)] Unexpected non-ProviderAdapterError: \(error)")
                return nil
            }
        }

        // 1. Usage API with an explicit text/html Content-Type.
        await transport.setHandler { request in
            #expect(request.url.path == "/api/oauth/usage")
            return HTTPResponse(statusCode: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(html.utf8))
        }
        _ = await expectTransientNetwork("usage / Content-Type") { _ = try await adapter.fetchQuota(for: account) }
        #expect((await transport.recordedRequests()).count == 1)

        // 2. Usage API without a Content-Type header: the HTML body is sniffed.
        await transport.setHandler { _ in HTTPResponse(statusCode: 200, body: Data(("\u{FEFF}  \n" + html).utf8)) }
        _ = await expectTransientNetwork("usage / sniffed body") { _ = try await adapter.fetchQuota(for: account) }
        #expect((await transport.recordedRequests()).count == 2)

        // 3. Profile API; the failure also arms the 15-minute backoff so no retry HTTP is issued.
        await transport.setHandler { _ in HTTPResponse(statusCode: 200, headers: ["Content-Type": "text/html"], body: Data(html.utf8)) }
        _ = await expectTransientNetwork("profile") { _ = try await adapter.fetchProfileIfNeeded(for: account, force: true, now: now) }
        let afterProfileFailure = try await adapter.fetchProfileIfNeeded(for: account, force: false, now: now.addingTimeInterval(60))
        #expect(afterProfileFailure == account)
        #expect((await transport.recordedRequests()).count == 3)

        // 4. OAuth token endpoint during a forced refresh of an expired token.
        _ = await expectTransientNetwork("token refresh") {
            _ = try await adapter.refreshCredentialsIfNeeded(for: expiredAccount, isActive: false, force: true, now: now)
        }
        let refreshRequests = await transport.recordedRequests()
        #expect(refreshRequests.count == 4)
        #expect(refreshRequests.last?.url == ClaudeAdapterConstants.tokenRefreshEndpoint)
        // The expired vault token was not replaced by the HTML response.
        guard case let .claude(storedAfterRefresh)? = try await keychain.readCredentials(slotID: expiredAccount.credentialSlotID) else {
            Issue.record("Expected the vault credential to survive the captive-portal refresh")
            return
        }
        #expect(storedAfterRefresh.accessToken == "SYNTHETIC_CLAUDE_CAPTIVE_EXPIRED_ACCESS")
        #expect(storedAfterRefresh.expiresAt == now.addingTimeInterval(-60))
    }
}
