import Foundation
import Testing
import TurnaCore

// MARK: - Deterministic Virtual Clock & Mock Adapter

private struct VirtualClock: Sendable {
    var now: Date
    init(epochSeconds: TimeInterval = 1_800_000_000) { self.now = Date(timeIntervalSince1970: epochSeconds) }

    @discardableResult
    mutating func advance(by seconds: TimeInterval) -> Date {
        now = now.addingTimeInterval(seconds)
        return now
    }
}

private actor MockManagedAdapter: ManagedProviderAdapter {
    nonisolated let providerID: ProviderID

    private var refreshOutcomes: [AccountID: Result<AccountProfile, ProviderAdapterError>] = [:]
    private var refreshCalls: [AccountID: Int] = [:]
    private var holdAccountID: AccountID?
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var hasEnteredHold = false
    private var isReleased = false

    init(providerID: ProviderID = .claude) { self.providerID = providerID }

    func setRefreshResult(_ result: Result<AccountProfile, ProviderAdapterError>, for accountID: AccountID) {
        refreshOutcomes[accountID] = result
    }

    func holdRefresh(for accountID: AccountID) {
        holdAccountID = accountID
        hasEnteredHold = false
        isReleased = false
    }

    func waitUntilRefreshEntered() async {
        if hasEnteredHold { return }
        await withCheckedContinuation { enteredWaiters.append($0) }
    }

    func releaseRefresh() {
        isReleased = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    func refreshCallCount(for accountID: AccountID) -> Int { refreshCalls[accountID] ?? 0 }

    func fetchQuota(for account: AccountProfile) async throws -> QuotaSnapshot {
        throw ProviderAdapterError.unsupportedOperation("Unused in AutoSwitchEngineTests")
    }

    func refreshCredentialsIfNeeded(
        for account: AccountProfile, isActive: Bool, force: Bool, now: Date
    ) async throws -> AccountProfile {
        refreshCalls[account.id, default: 0] += 1
        if holdAccountID == account.id {
            hasEnteredHold = true
            let waiters = enteredWaiters
            enteredWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
            if !isReleased { await withCheckedContinuation { releaseWaiters.append($0) } }
        }
        if let outcome = refreshOutcomes[account.id] { return try outcome.get() }
        var refreshed = account
        refreshed.tokenExpiresAt = now.addingTimeInterval(7200)
        refreshed.lastRefreshedAt = now
        refreshed.updatedAt = now
        return refreshed
    }

    func performAtomicSwitch(
        to targetAccount: AccountProfile, knownAccounts: [AccountProfile], now: Date
    ) async throws -> ProviderSwitchResult { ProviderSwitchResult() }

    func observeExternalLiveState(
        expectedActive: AccountProfile?, knownAccounts: [AccountProfile],
        recordedFingerprints: [String: FileFingerprint], now: Date
    ) async throws -> ExternalLiveStateObservation { .unchanged }
}

private actor LaunchCounter {
    private var count = 0
    private var target = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func markLaunched() {
        count += 1
        if count >= target && !waiters.isEmpty {
            let pending = waiters
            waiters.removeAll()
            for waiter in pending { waiter.resume() }
        }
    }

    func waitUntil(count expected: Int) async {
        target = expected
        if count >= expected { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}

// MARK: - AutoSwitchEngine Virtual-Clock Tests

@Suite("AutoSwitchEngine")
struct AutoSwitchEngineTests {
    private func makeEngine() -> AutoSwitchEngine { AutoSwitchEngine(logger: TurnaLogger(logFileURL: nil)) }

    private func makePolicy(
        isEnabled: Bool = true, trigger: Double = 0.10, hysteresis: Double = 0.15, cooldown: TimeInterval = 300,
        secondaryTrigger: Double = 0.05, criticalTrigger: Double = 0.05, hardExhausted: Double = 0.005,
        recover: Double = 0.20, consecutive: Int = 2, noReturnMinRemaining: Double = 0.25,
        noReturnMinDuration: TimeInterval = 900, rankingStrategy: CandidateRankingStrategy = .balanced,
        criticalBucketIDs: [String] = []
    ) -> AutoSwitchPolicy {
        AutoSwitchPolicy(
            isEnabled: isEnabled, triggerRemainingFraction: trigger, hysteresisFraction: hysteresis,
            cooldownSeconds: cooldown, secondaryTriggerRemainingFraction: secondaryTrigger,
            criticalBucketTriggerRemainingFraction: criticalTrigger, hardExhaustedRemainingFraction: hardExhausted,
            recoverRemainingFraction: recover, consecutiveBreachRequired: consecutive,
            noReturnMinRemainingFraction: noReturnMinRemaining, noReturnMinDurationSeconds: noReturnMinDuration,
            rankingStrategy: rankingStrategy, criticalBucketIDs: criticalBucketIDs
        )
    }

    private func makeAccount(
        _ id: String, provider: ProviderID = .claude, isEnabled: Bool = true, health: AccountHealth = .ready,
        quarantine: QuarantineInfo? = nil, priority: Int = 100, autoSwitchEligible: Bool = true,
        tokenExpiresAt: Date? = nil
    ) -> AccountProfile {
        AccountProfile(
            id: AccountID(id), provider: provider, label: id, isEnabled: isEnabled, health: health,
            quarantine: quarantine, priority: priority, autoSwitchEligible: autoSwitchEligible,
            tokenExpiresAt: tokenExpiresAt
        )
    }

    private func makeSnapshot(
        _ id: String, provider: ProviderID = .claude, fetchedAt: Date, primaryRemaining: Double,
        primaryResetsAt: Date? = nil, primaryWindowSeconds: Int? = nil,
        secondaryRemaining: Double? = nil, secondaryResetsAt: Date? = nil,
        secondaryWindowSeconds: Int? = nil, modelBuckets: [ModelQuotaBucket] = []
    ) -> QuotaSnapshot {
        QuotaSnapshot(
            accountID: AccountID(id), provider: provider, fetchedAt: fetchedAt,
            primaryWindow: QuotaWindow(
                utilization: 1.0 - primaryRemaining,
                resetsAt: primaryResetsAt,
                windowSeconds: primaryWindowSeconds
            ),
            secondaryWindow: secondaryRemaining.map {
                QuotaWindow(
                    utilization: 1.0 - $0,
                    resetsAt: secondaryResetsAt,
                    windowSeconds: secondaryWindowSeconds
                )
            },
            modelBuckets: modelBuckets
        )
    }

    @Test("Soft breach requires N=2 independent samples, respects secondary window, and resets on recovery")
    func consecutiveSoftBreachAndRecoveryReset() async {
        let engine = makeEngine()
        var clock = VirtualClock()
        let policy = makePolicy(trigger: 0.10, hysteresis: 0.15, secondaryTrigger: 0.05, recover: 0.20, consecutive: 2)
        let a = makeAccount("a"), b = makeAccount("b")

        // Sample 1: primary 80% remaining, secondary 4% (<= 5%) -> soft breach N=1
        let t0 = clock.now
        let snapA1 = makeSnapshot("a", fetchedAt: t0, primaryRemaining: 0.80, secondaryRemaining: 0.04)
        let snapB = makeSnapshot("b", fetchedAt: t0, primaryRemaining: 0.80, secondaryRemaining: 0.90)
        let d1 = await engine.evaluate(provider: .claude, activeAccountID: a.id, accounts: [a, b], snapshots: [a.id: snapA1, b.id: snapB], policy: policy, now: t0)
        #expect(d1 == .stay(reason: .awaitingConsecutiveBreach, state: .idle))
        #expect(await engine.consecutiveBreachCount(for: .claude) == 1)

        // Same fetchedAt snapshot must NOT double-count
        clock.advance(by: 15)
        let dDup = await engine.evaluate(provider: .claude, activeAccountID: a.id, accounts: [a, b], snapshots: [a.id: snapA1, b.id: snapB], policy: policy, now: clock.now)
        #expect(dDup == .stay(reason: .awaitingConsecutiveBreach, state: .idle))
        #expect(await engine.consecutiveBreachCount(for: .claude) == 1)

        // Non-breaching sample above trigger (15%, even below recover 20%) resets consecutive breach count to 0
        let tDead = clock.advance(by: 60)
        let dDead = await engine.evaluate(
            provider: .claude, activeAccountID: a.id, accounts: [a, b],
            snapshots: [a.id: makeSnapshot("a", fetchedAt: tDead, primaryRemaining: 0.15), b.id: snapB],
            policy: policy, now: tDead
        )
        #expect(dDead == .stay(reason: .aboveThreshold, state: .idle))
        #expect(await engine.consecutiveBreachCount(for: .claude) == 0)

        // Recovery (>= 20%) resets consecutive count to 0
        let tRec = clock.advance(by: 60)
        _ = await engine.evaluate(
            provider: .claude, activeAccountID: a.id, accounts: [a, b],
            snapshots: [a.id: makeSnapshot("a", fetchedAt: tRec, primaryRemaining: 0.22), b.id: snapB],
            policy: policy, now: tRec
        )
        #expect(await engine.consecutiveBreachCount(for: .claude) == 0)

        // Two independent soft breach samples trigger switch
        let tB1 = clock.advance(by: 60)
        #expect(await engine.evaluate(provider: .claude, activeAccountID: a.id, accounts: [a, b], snapshots: [a.id: makeSnapshot("a", fetchedAt: tB1, primaryRemaining: 0.09), b.id: snapB], policy: policy, now: tB1) == .stay(reason: .awaitingConsecutiveBreach, state: .idle))
        let tB2 = clock.advance(by: 60)
        let dB2 = await engine.evaluate(provider: .claude, activeAccountID: a.id, accounts: [a, b], snapshots: [a.id: makeSnapshot("a", fetchedAt: tB2, primaryRemaining: 0.07), b.id: snapB], policy: policy, now: tB2)
        #expect(dB2 == .selectCandidate(from: a.id, to: b.id, reason: .quotaThreshold, isEmergencyBypass: false, state: .preFreshening(candidateID: b.id)))
    }

    @Test("Hard exhaustion, quarantined, and disabled active accounts trigger immediately on N=1")
    func hardTriggersBypassConsecutiveDelay() async {
        let engine = makeEngine()
        let now = VirtualClock().now
        let policy = makePolicy(trigger: 0.10, hysteresis: 0.15, hardExhausted: 0.005, consecutive: 3)

        // Hard-exhausted (0.5% remaining via utilization 0.995) triggers on N=1
        let cA = makeAccount("c-a", provider: .claude), cB = makeAccount("c-b", provider: .claude)
        let dHard = await engine.evaluate(
            provider: .claude, activeAccountID: cA.id, accounts: [cA, cB],
            snapshots: [
                cA.id: makeSnapshot("c-a", fetchedAt: now, primaryRemaining: 0.005),
                cB.id: makeSnapshot("c-b", fetchedAt: now, primaryRemaining: 0.50),
            ],
            policy: policy, now: now
        )
        #expect(dHard == .selectCandidate(from: cA.id, to: cB.id, reason: .accountExhausted, isEmergencyBypass: false, state: .preFreshening(candidateID: cB.id)))

        // Quarantined active triggers on N=1 without hysteresis block
        let xA = makeAccount("x-a", provider: .codex, health: .quarantined, quarantine: QuarantineInfo(reasonCode: .invalidGrant, quarantinedAt: now))
        let xB = makeAccount("x-b", provider: .codex)
        let dQuar = await engine.evaluate(
            provider: .codex, activeAccountID: xA.id, accounts: [xA, xB],
            snapshots: [xB.id: makeSnapshot("x-b", provider: .codex, fetchedAt: now, primaryRemaining: 0.18)],
            policy: policy, now: now
        )
        #expect(dQuar == .selectCandidate(from: xA.id, to: xB.id, reason: .accountQuarantined, isEmergencyBypass: false, state: .preFreshening(candidateID: xB.id)))

        // Disabled active triggers on N=1; excludes candidate breaching critical bucket
        let gPolicy = makePolicy(trigger: 0.10, hysteresis: 0.15, criticalTrigger: 0.05, consecutive: 2, criticalBucketIDs: ["gemini_pro"])
        let gA = makeAccount("g-a", provider: .antigravity, isEnabled: false, health: .disabled)
        let gBad = makeAccount("g-bad", provider: .antigravity), gGood = makeAccount("g-good", provider: .antigravity)
        let dDis = await engine.evaluate(
            provider: .antigravity, activeAccountID: gA.id, accounts: [gA, gBad, gGood],
            snapshots: [
                gBad.id: makeSnapshot("g-bad", provider: .antigravity, fetchedAt: now, primaryRemaining: 0.90, modelBuckets: [ModelQuotaBucket(bucketID: "gemini_pro", displayName: "Pro", window: QuotaWindow(utilization: 0.96))]),
                gGood.id: makeSnapshot("g-good", provider: .antigravity, fetchedAt: now, primaryRemaining: 0.60, modelBuckets: [ModelQuotaBucket(bucketID: "gemini_pro", displayName: "Pro", window: QuotaWindow(utilization: 0.30))]),
            ],
            policy: gPolicy, now: now
        )
        #expect(dDis == .selectCandidate(from: gA.id, to: gGood.id, reason: .accountDisabled, isEmergencyBypass: false, state: .preFreshening(candidateID: gGood.id)))
    }

    @Test("Hysteresis min-gain and balanced vs burnSoonestReset ranking with tie-breakers")
    func hysteresisAndRankingStrategies() async {
        let engine = makeEngine()
        let now = VirtualClock().now
        let active = makeAccount("active"), close = makeAccount("close")

        // Active 10%, candidate 22% (+12% < 15% hysteresis)
        let dHyst = await engine.evaluate(
            provider: .claude, activeAccountID: active.id, accounts: [active, close],
            snapshots: [
                active.id: makeSnapshot("active", fetchedAt: now, primaryRemaining: 0.10),
                close.id: makeSnapshot("close", fetchedAt: now, primaryRemaining: 0.22),
            ],
            policy: makePolicy(trigger: 0.10, hysteresis: 0.15, consecutive: 1), now: now
        )
        #expect(dHyst == .stay(reason: .insufficientHysteresis, state: .idle))

        // Ranking: ready > degraded, priority, balanced vs burnSoonestReset, fetchedAt tie-break
        let degradedHi = makeAccount("degraded-hi", health: .degraded, priority: 200)
        let readyLowPri = makeAccount("ready-lowpri", health: .ready, priority: 50)
        let soonReset = makeAccount("soon-reset", health: .ready, priority: 100)
        let moreQuota = makeAccount("more-quota", health: .ready, priority: 100)
        let nonAmple = makeAccount("non-ample", health: .ready, priority: 100)
        let accounts = [active, degradedHi, readyLowPri, soonReset, moreQuota, nonAmple]
        let snapshots: [AccountID: QuotaSnapshot] = [
            active.id: makeSnapshot("active", fetchedAt: now, primaryRemaining: 0.05),
            degradedHi.id: makeSnapshot("degraded-hi", fetchedAt: now, primaryRemaining: 0.99),
            readyLowPri.id: makeSnapshot("ready-lowpri", fetchedAt: now, primaryRemaining: 0.95),
            soonReset.id: makeSnapshot("soon-reset", fetchedAt: now, primaryRemaining: 0.55, primaryResetsAt: now.addingTimeInterval(1800)),
            moreQuota.id: makeSnapshot("more-quota", fetchedAt: now, primaryRemaining: 0.85, primaryResetsAt: now.addingTimeInterval(14400)),
            nonAmple.id: makeSnapshot("non-ample", fetchedAt: now, primaryRemaining: 0.22, primaryResetsAt: now.addingTimeInterval(600)),
        ]

        let balanced = await engine.rankedCandidates(provider: .claude, activeAccountID: active.id, activeRemaining: 0.05, accounts: accounts, snapshots: snapshots, policy: makePolicy(rankingStrategy: .balanced), now: now)
        #expect(balanced.map(\.account.id) == [moreQuota.id, soonReset.id, nonAmple.id, readyLowPri.id, degradedHi.id])

        let burnSoon = await engine.rankedCandidates(provider: .claude, activeAccountID: active.id, activeRemaining: 0.05, accounts: accounts, snapshots: snapshots, policy: makePolicy(rankingStrategy: .burnSoonestReset), now: now)
        #expect(burnSoon.map(\.account.id) == [soonReset.id, moreQuota.id, nonAmple.id, readyLowPri.id, degradedHi.id])

        // Tie-break: newer fetchedAt wins
        let tieOld = makeAccount("tie-a"), tieNew = makeAccount("tie-b")
        let tieRanked = await engine.rankedCandidates(
            provider: .claude, activeAccountID: active.id, activeRemaining: 0.05, accounts: [active, tieOld, tieNew],
            snapshots: [
                active.id: makeSnapshot("active", fetchedAt: now, primaryRemaining: 0.05),
                tieOld.id: makeSnapshot("tie-a", fetchedAt: now.addingTimeInterval(-30), primaryRemaining: 0.70),
                tieNew.id: makeSnapshot("tie-b", fetchedAt: now, primaryRemaining: 0.70),
            ],
            policy: makePolicy(rankingStrategy: .balanced), now: now
        )
        #expect(tieRanked.map(\.account.id) == [tieNew.id, tieOld.id])
    }

    @Test("Cooldown suppression, emergency bypass, and 3-in-10m circuit breaker with provider isolation")
    func cooldownEmergencyBypassAndCircuitBreaker() async {
        let engine = makeEngine()
        var clock = VirtualClock()
        let policy = makePolicy(trigger: 0.10, hysteresis: 0.15, cooldown: 300, hardExhausted: 0.005, consecutive: 1)
        let a = makeAccount("a"), b = makeAccount("b"), c = makeAccount("c"), d = makeAccount("d")

        await engine.recordSwitchCommitted(provider: .claude, from: a.id, to: b.id, reason: .manual, policy: policy, now: clock.now)
        #expect(await engine.state(for: .claude) == .cooldown(until: clock.now.addingTimeInterval(300)))

        // Soft breach suppressed during cooldown
        clock.advance(by: 60)
        let softCD = await engine.evaluate(
            provider: .claude, activeAccountID: b.id, accounts: [a, b, c, d],
            snapshots: [b.id: makeSnapshot("b", fetchedAt: clock.now, primaryRemaining: 0.08), c.id: makeSnapshot("c", fetchedAt: clock.now, primaryRemaining: 0.90)],
            policy: policy, now: clock.now
        )
        #expect(softCD == .stay(reason: .inCooldown, state: .cooldown(until: clock.now.addingTimeInterval(240))))

        // Emergency Bypass #1 (hard exhausted)
        clock.advance(by: 10)
        let b1 = await engine.evaluate(
            provider: .claude, activeAccountID: b.id, accounts: [a, b, c, d],
            snapshots: [b.id: makeSnapshot("b", fetchedAt: clock.now, primaryRemaining: 0.002), c.id: makeSnapshot("c", fetchedAt: clock.now, primaryRemaining: 0.90), d.id: makeSnapshot("d", fetchedAt: clock.now, primaryRemaining: 0.85)],
            policy: policy, now: clock.now
        )
        #expect(b1 == .selectCandidate(from: b.id, to: c.id, reason: .accountExhausted, isEmergencyBypass: true, state: .preFreshening(candidateID: c.id)))
        await engine.recordSwitchCommitted(provider: .claude, from: b.id, to: c.id, reason: .accountExhausted, policy: policy, now: clock.now)

        // Emergency Bypass #2 (quarantined)
        clock.advance(by: 60)
        let cQuar = makeAccount("c", health: .quarantined, quarantine: QuarantineInfo(reasonCode: .revoked, quarantinedAt: clock.now))
        let b2 = await engine.evaluate(
            provider: .claude, activeAccountID: c.id, accounts: [a, b, cQuar, d],
            snapshots: [d.id: makeSnapshot("d", fetchedAt: clock.now, primaryRemaining: 0.85)],
            policy: policy, now: clock.now
        )
        #expect(b2 == .selectCandidate(from: c.id, to: d.id, reason: .accountQuarantined, isEmergencyBypass: true, state: .preFreshening(candidateID: d.id)))
        await engine.recordSwitchCommitted(provider: .claude, from: c.id, to: d.id, reason: .accountQuarantined, policy: policy, now: clock.now)

        // Emergency Bypass #3 within 600s trips circuit breaker; Codex remains isolated
        clock.advance(by: 60)
        let b3 = await engine.evaluate(
            provider: .claude, activeAccountID: d.id, accounts: [a, b, cQuar, d],
            snapshots: [d.id: makeSnapshot("d", fetchedAt: clock.now, primaryRemaining: 0.0), a.id: makeSnapshot("a", fetchedAt: clock.now, primaryRemaining: 0.95)],
            policy: policy, now: clock.now
        )
        #expect(b3 == .stay(reason: .circuitBreakerTripped, state: .degradedNoCandidate(circuitTripped: true)))
        #expect(await engine.state(for: .codex) == .idle)

        // Healthy recovery untrips circuit breaker
        clock.advance(by: 60)
        let rec = await engine.evaluate(provider: .claude, activeAccountID: d.id, accounts: [a, d], snapshots: [d.id: makeSnapshot("d", fetchedAt: clock.now, primaryRemaining: 0.50)], policy: policy, now: clock.now)
        #expect(rec == .stay(reason: .aboveThreshold, state: .idle))
    }

    @Test("No-Return Bar blocks A->B->A ping-pong and unlocks on reset+15s, rebound+duration, or manual switch")
    func noReturnBarPingPongAndUnlockRules() async {
        let engine = makeEngine()
        var clock = VirtualClock()
        let policy = makePolicy(trigger: 0.10, hysteresis: 0.15, cooldown: 0, recover: 0.20, consecutive: 1, noReturnMinRemaining: 0.25, noReturnMinDuration: 900)
        let a = makeAccount("a"), b = makeAccount("b")
        let resetAt = clock.now.addingTimeInterval(3600)

        let snapAOut = makeSnapshot("a", fetchedAt: clock.now, primaryRemaining: 0.05, primaryResetsAt: resetAt)
        await engine.recordSwitchCommitted(provider: .claude, from: a.id, to: b.id, reason: .quotaThreshold, previousActiveSnapshot: snapAOut, policy: policy, now: clock.now)
        #expect(await engine.noReturnRecord(for: a.id)?.previousResetsAt == resetAt)

        // B exhausts: A is still blocked by No-Return Bar
        clock.advance(by: 120)
        let blocked = await engine.evaluate(
            provider: .claude, activeAccountID: b.id, accounts: [a, b],
            snapshots: [b.id: makeSnapshot("b", fetchedAt: clock.now, primaryRemaining: 0.002), a.id: makeSnapshot("a", fetchedAt: clock.now, primaryRemaining: 0.40, primaryResetsAt: resetAt)],
            policy: policy, now: clock.now
        )
        #expect(blocked == .stay(reason: .noEligibleCandidate, state: .degradedNoCandidate(circuitTripped: false)))

        // Condition (b): >= 900s elapsed AND >= 25% remaining
        clock.now = snapAOut.fetchedAt.addingTimeInterval(899)
        #expect(await engine.isBlockedByNoReturnBar(accountID: a.id, snapshot: makeSnapshot("a", fetchedAt: clock.now, primaryRemaining: 0.30), policy: policy, now: clock.now) == true)
        clock.advance(by: 1)
        #expect(await engine.isBlockedByNoReturnBar(accountID: a.id, snapshot: makeSnapshot("a", fetchedAt: clock.now, primaryRemaining: 0.24), policy: policy, now: clock.now) == true)
        #expect(await engine.isBlockedByNoReturnBar(accountID: a.id, snapshot: makeSnapshot("a", fetchedAt: clock.now, primaryRemaining: 0.25), policy: policy, now: clock.now) == false)

        // Condition (a): resetAt + 15s grace AND >= recover (20%)
        let resetOnlyPolicy = makePolicy(trigger: 0.10, hysteresis: 0.15, cooldown: 0, recover: 0.20, consecutive: 1, noReturnMinRemaining: 0.90, noReturnMinDuration: 99_999)
        clock.now = resetAt.addingTimeInterval(14)
        #expect(await engine.isBlockedByNoReturnBar(accountID: a.id, snapshot: makeSnapshot("a", fetchedAt: clock.now, primaryRemaining: 0.80), policy: resetOnlyPolicy, now: clock.now) == true)
        clock.now = resetAt.addingTimeInterval(15)
        #expect(await engine.isBlockedByNoReturnBar(accountID: a.id, snapshot: makeSnapshot("a", fetchedAt: clock.now, primaryRemaining: 0.19), policy: resetOnlyPolicy, now: clock.now) == true)
        #expect(await engine.isBlockedByNoReturnBar(accountID: a.id, snapshot: makeSnapshot("a", fetchedAt: clock.now, primaryRemaining: 0.20), policy: resetOnlyPolicy, now: clock.now) == false)

        // Manual switch overrides and clears No-Return Bar
        await engine.recordSwitchCommitted(provider: .claude, from: b.id, to: a.id, reason: .manual, policy: policy, now: clock.now)
        #expect(await engine.noReturnRecord(for: a.id) == nil)
    }

    @Test("Pre-expiry 10m scan, pre-switch freshen gate with invalid_grant quarantine re-selection, and error mapping")
    func preSwitchFreshenGateAndQuarantineReselection() async {
        let engine = makeEngine()
        let now = VirtualClock().now
        let adapter = MockManagedAdapter(providerID: .claude)

        let active = makeAccount("active", tokenExpiresAt: now.addingTimeInterval(300))
        let expiringBad = makeAccount("cand-bad", priority: 200, tokenExpiresAt: now.addingTimeInterval(120))
        let expiringGood = makeAccount("cand-good", priority: 100, tokenExpiresAt: now.addingTimeInterval(500))
        let freshLater = makeAccount("cand-fresh", priority: 50, tokenExpiresAt: now.addingTimeInterval(3600))
        let quarantined = makeAccount("cand-quar", health: .quarantined, quarantine: QuarantineInfo(reasonCode: .revoked, quarantinedAt: now), tokenExpiresAt: now.addingTimeInterval(60))
        let disabled = makeAccount("cand-dis", isEnabled: false, health: .disabled, tokenExpiresAt: now.addingTimeInterval(60))

        let due = engine.scanDueTokenRefreshes(
            accounts: [expiringGood, freshLater, quarantined, disabled, expiringBad, active],
            activeAccountIDs: [.claude: active.id], now: now
        )
        #expect(due.map(\.id) == [active.id, expiringBad.id, expiringGood.id])

        await adapter.setRefreshResult(.failure(.quarantinable(reason: .invalidGrant, message: "Token revoked")), for: expiringBad.id)
        let snapshots: [AccountID: QuotaSnapshot] = [
            active.id: makeSnapshot("active", fetchedAt: now, primaryRemaining: 0.05),
            expiringBad.id: makeSnapshot("cand-bad", fetchedAt: now, primaryRemaining: 0.90),
            expiringGood.id: makeSnapshot("cand-good", fetchedAt: now, primaryRemaining: 0.70),
            freshLater.id: makeSnapshot("cand-fresh", fetchedAt: now, primaryRemaining: 0.60),
        ]
        let prep = await engine.prepareCandidateForSwitch(
            provider: .claude, initialCandidateID: expiringBad.id, activeAccountID: active.id,
            accounts: [active, expiringBad, expiringGood, freshLater], snapshots: snapshots,
            policy: makePolicy(consecutive: 1), using: adapter, now: now
        )
        guard case let .readyToSwitch(candidate, didRefresh, _, quarantinedAccounts, refreshedAccounts) = prep else {
            Issue.record("Expected readyToSwitch after re-selection, got \(prep)")
            return
        }
        #expect(candidate.id == expiringGood.id)
        #expect(didRefresh)
        #expect(candidate.tokenExpiresAt == now.addingTimeInterval(7200))
        #expect(quarantinedAccounts.map(\.id) == [expiringBad.id])
        #expect(quarantinedAccounts[0].health == .quarantined)
        #expect(quarantinedAccounts[0].quarantine?.reasonCode == .invalidGrant)
        #expect(refreshedAccounts.map(\.id) == [expiringGood.id])
        #expect(await engine.state(for: .claude) == .switching(candidateID: expiringGood.id))

        let rateLimited = engine.applyAdapterError(.rateLimited(retryAfterSeconds: 60, message: "429"), to: freshLater, now: now)
        #expect(rateLimited.health == .rateLimited && !rateLimited.isQuarantined(at: now))
        let transient = engine.applyAdapterError(.transientNetwork(message: "timeout"), to: freshLater, now: now)
        #expect(transient.health == .degraded && !transient.isQuarantined(at: now))
    }

    @Test("Single-flight coalesces concurrent refresh calls for the same AccountID into one adapter call")
    func singleFlightCoalescesConcurrentRefreshes() async throws {
        let engine = makeEngine()
        let now = VirtualClock().now
        let adapter = MockManagedAdapter(providerID: .claude)
        let account = makeAccount("shared", tokenExpiresAt: now.addingTimeInterval(200))

        await adapter.holdRefresh(for: account.id)
        let counter = LaunchCounter()
        let firstTask = Task<AccountProfile, Error> {
            try await engine.freshenAccount(account, isActive: true, force: false, using: adapter, now: now)
        }
        await adapter.waitUntilRefreshEntered()

        let concurrentTasks: [Task<AccountProfile, Error>] = (0..<3).map { _ in
            Task<AccountProfile, Error> {
                await counter.markLaunched()
                return try await engine.freshenAccount(account, isActive: true, force: false, using: adapter, now: now)
            }
        }
        await counter.waitUntil(count: 3)
        try await Task.sleep(for: .milliseconds(50))
        await adapter.releaseRefresh()

        let firstResult = try await firstTask.value
        for task in concurrentTasks { #expect(try await task.value == firstResult) }
        #expect(await adapter.refreshCallCount(for: account.id) == 1)
        #expect(firstResult.tokenExpiresAt == now.addingTimeInterval(7200))
    }

    @Test("Split-Brain reconciliation handles unchanged, missing, sameAccountRefreshed, and switchedExternally")
    func splitBrainReconciliation() async {
        let engine = makeEngine()
        let now = VirtualClock().now
        let a = makeAccount("a"), b = makeAccount("b")
        let fp = ["live": FileFingerprint(path: "~/.claude.json", mtimeNanoseconds: 100, sha256Hex: "abc", recordedAccountKey: "b")]

        #expect(await engine.reconcileExternalLiveState(.unchanged, provider: .claude, currentActiveID: a.id, accounts: [a, b], now: now) == .noAction)
        #expect(await engine.reconcileExternalLiveState(.missing, provider: .claude, currentActiveID: a.id, accounts: [a, b], now: now) == .liveCredentialsMissing(provider: .claude, previousActiveID: a.id))

        var refreshedA = a
        refreshedA.tokenExpiresAt = now.addingTimeInterval(7200)
        #expect(await engine.reconcileExternalLiveState(.sameAccountRefreshed(updatedAccount: refreshedA, liveFileFingerprints: fp), provider: .claude, currentActiveID: a.id, accounts: [a, b], now: now) == .silentlySyncedSameAccount(updatedAccount: refreshedA, updatedFingerprints: fp))
        #expect(await engine.recentSplitBrainEvents().isEmpty)

        let adopted = await engine.reconcileExternalLiveState(
            .switchedExternally(matchingAccountID: b.id, externalLabel: "other@example.com", liveFileFingerprints: fp),
            provider: .claude, currentActiveID: a.id, accounts: [a, b], now: now
        )
        guard case let .adoptedExternalSwitch(newID, fingerprints, audit, shouldWarn) = adopted else {
            Issue.record("Expected adoptedExternalSwitch, got \(adopted)")
            return
        }
        #expect(newID == b.id && fingerprints == fp && shouldWarn)
        #expect(audit.previousActiveAccountID == a.id && audit.detectedAccountID == b.id)
        #expect(audit.externalLabel == "<redacted-email>")
        #expect(await engine.recentSplitBrainEvents().count == 1)
    }

    @Test("Does not auto-switch when activeAccountID is nil, excludes rateLimited and stale degraded candidates, and preserves cooldown without candidates")
    func guardrailsForNilActiveStaleDegradedAndCooldownNoCandidate() async {
        let engine = makeEngine()
        var clock = VirtualClock()
        let now = clock.now
        let policy = makePolicy(trigger: 0.15, hysteresis: 0.10, cooldown: 300, consecutive: 1)

        let a = makeAccount("a", health: .active)
        let b = makeAccount("b", health: .ready)
        let rateLimited = makeAccount("rl", health: .rateLimited)
        let staleDegraded = makeAccount("deg-stale", health: .degraded)

        // 1. activeAccountID == nil must never trigger auto-switch.
        let nilActive = await engine.evaluate(
            provider: .claude, activeAccountID: nil, accounts: [a, b],
            snapshots: [b.id: makeSnapshot("b", fetchedAt: now, primaryRemaining: 0.90)],
            policy: policy, now: now
        )
        #expect(nilActive == .stay(reason: .noEligibleCandidate, state: .idle))

        // 2. .rateLimited and stale .degraded (>900s) candidates are excluded.
        let ranked = await engine.rankedCandidates(
            provider: .claude, activeAccountID: a.id, activeRemaining: 0.05,
            accounts: [a, rateLimited, staleDegraded],
            snapshots: [
                a.id: makeSnapshot("a", fetchedAt: now, primaryRemaining: 0.05),
                rateLimited.id: makeSnapshot("rl", fetchedAt: now, primaryRemaining: 0.95),
                staleDegraded.id: makeSnapshot("deg-stale", fetchedAt: now.addingTimeInterval(-901), primaryRemaining: 0.95),
            ],
            policy: policy, now: now
        )
        #expect(ranked.isEmpty)

        // 3. Hard trigger during cooldown with no eligible candidate preserves cooldown and does NOT record emergency bypass.
        await engine.recordSwitchCommitted(provider: .claude, from: b.id, to: a.id, reason: .manual, policy: policy, now: now)
        let cooldownUntil = now.addingTimeInterval(300)
        clock.advance(by: 30)
        let noCandDuringCooldown = await engine.evaluate(
            provider: .claude, activeAccountID: a.id, accounts: [a, rateLimited],
            snapshots: [
                a.id: makeSnapshot("a", fetchedAt: clock.now, primaryRemaining: 0.0),
                rateLimited.id: makeSnapshot("rl", fetchedAt: clock.now, primaryRemaining: 0.90),
            ],
            policy: policy, now: clock.now
        )
        #expect(noCandDuringCooldown == .stay(reason: .noEligibleCandidate, state: .cooldown(until: cooldownUntil)))
        #expect(await engine.emergencyBypassCount(for: .claude, at: clock.now) == 0)
    }

    @Test("Weekly-only primary windows (>= 86400s) evaluate against secondaryTriggerRemainingFraction")
    func weeklyPrimaryWindowUsesSecondaryThreshold() async {
        let engine = makeEngine()
        let now = VirtualClock().now
        let policy = makePolicy(trigger: 0.15, hysteresis: 0.10, secondaryTrigger: 0.05, consecutive: 1)
        let a = makeAccount("a", provider: .codex)
        let b = makeAccount("b", provider: .codex)

        // 10% remaining on a 7d primary window (604,800s) is above secondaryTrigger (5%), so it must NOT breach.
        let stay = await engine.evaluate(
            provider: .codex, activeAccountID: a.id, accounts: [a, b],
            snapshots: [
                a.id: makeSnapshot("a", provider: .codex, fetchedAt: now, primaryRemaining: 0.10, primaryWindowSeconds: 604_800),
                b.id: makeSnapshot("b", provider: .codex, fetchedAt: now, primaryRemaining: 0.80, primaryWindowSeconds: 604_800),
            ],
            policy: policy, now: now
        )
        #expect(stay == .stay(reason: .aboveThreshold, state: .idle))

        // 4% remaining on a 7d primary window (<= 5% secondaryTrigger) triggers switch to b.
        let switched = await engine.evaluate(
            provider: .codex, activeAccountID: a.id, accounts: [a, b],
            snapshots: [
                a.id: makeSnapshot("a", provider: .codex, fetchedAt: now.addingTimeInterval(60), primaryRemaining: 0.04, primaryWindowSeconds: 604_800),
                b.id: makeSnapshot("b", provider: .codex, fetchedAt: now.addingTimeInterval(60), primaryRemaining: 0.80, primaryWindowSeconds: 604_800),
            ],
            policy: policy, now: now.addingTimeInterval(60)
        )
        #expect(switched == .selectCandidate(from: a.id, to: b.id, reason: .quotaThreshold, isEmergencyBypass: false, state: .preFreshening(candidateID: b.id)))
    }

    @Test("Low-headroom fallback switches when all candidates are below trigger but best meaningfully exceeds active")
    func lowHeadroomFallbackCandidateSelection() async {
        let now = VirtualClock().now
        let policy = makePolicy(trigger: 0.15, hysteresis: 0.10, hardExhausted: 0.005, consecutive: 1)
        let active = makeAccount("active", provider: .claude)
        let candGood = makeAccount("cand-good", provider: .claude)
        let candTiny = makeAccount("cand-tiny", provider: .claude)

        // 1. Active exhausted (0%), candidate at 8% (< 15% trigger, gain 8% >= max(3%, 0%), 8% >= 0%*2) -> switches!
        let engine1 = makeEngine()
        let d1 = await engine1.evaluate(
            provider: .claude, activeAccountID: active.id, accounts: [active, candGood],
            snapshots: [
                active.id: makeSnapshot("active", fetchedAt: now, primaryRemaining: 0.0),
                candGood.id: makeSnapshot("cand-good", fetchedAt: now, primaryRemaining: 0.08),
            ],
            policy: policy, now: now
        )
        #expect(d1 == .selectCandidate(from: active.id, to: candGood.id, reason: .accountExhausted, isEmergencyBypass: false, state: .preFreshening(candidateID: candGood.id)))

        // 2. Active at 4%, candidate at 9% (< 15% trigger, gain 5% >= max(3%, 4%) and 9% >= 8%) -> switches!
        let engine2 = makeEngine()
        let d2 = await engine2.evaluate(
            provider: .claude, activeAccountID: active.id, accounts: [active, candGood],
            snapshots: [
                active.id: makeSnapshot("active", fetchedAt: now, primaryRemaining: 0.04),
                candGood.id: makeSnapshot("cand-good", fetchedAt: now, primaryRemaining: 0.09),
            ],
            policy: policy, now: now
        )
        #expect(d2 == .selectCandidate(from: active.id, to: candGood.id, reason: .quotaThreshold, isEmergencyBypass: false, state: .preFreshening(candidateID: candGood.id)))

        // 3. Active exhausted (0%), candidate at 2% (< 3% minimum gain) -> stays with noEligibleCandidate.
        let engine3 = makeEngine()
        let d3 = await engine3.evaluate(
            provider: .claude, activeAccountID: active.id, accounts: [active, candTiny],
            snapshots: [
                active.id: makeSnapshot("active", fetchedAt: now, primaryRemaining: 0.0),
                candTiny.id: makeSnapshot("cand-tiny", fetchedAt: now, primaryRemaining: 0.02),
            ],
            policy: policy, now: now
        )
        #expect(d3 == .stay(reason: .noEligibleCandidate, state: .degradedNoCandidate(circuitTripped: false)))

        // 4. Active at 4%, candidate at 7% (gain 3% < max(3%, 4%) and 7% < 8%) -> stays with noEligibleCandidate.
        let engine4 = makeEngine()
        let d4 = await engine4.evaluate(
            provider: .claude, activeAccountID: active.id, accounts: [active, candTiny],
            snapshots: [
                active.id: makeSnapshot("active", fetchedAt: now, primaryRemaining: 0.04),
                candTiny.id: makeSnapshot("cand-tiny", fetchedAt: now, primaryRemaining: 0.07),
            ],
            policy: policy, now: now
        )
        #expect(d4 == .stay(reason: .noEligibleCandidate, state: .degradedNoCandidate(circuitTripped: false)))
    }

    @Test("Split-Brain reconciliation handles healedStaleSessionWriteback without audit events, breach reset, or clearing No-Return records")
    func reconcileHealedStaleSessionWritebackPreservesStateWithoutAuditEvent() async {
        let engine = makeEngine()
        var clock = VirtualClock()
        let policy = makePolicy(
            trigger: 0.10, hysteresis: 0.15, cooldown: 0, recover: 0.20,
            consecutive: 2, noReturnMinRemaining: 0.25, noReturnMinDuration: 900
        )

        let alice = makeAccount("alice", provider: .antigravity)
        let bob = makeAccount("bob", provider: .antigravity)
        let carol = makeAccount("carol", provider: .antigravity)
        let t0 = clock.now
        let resetAt = t0.addingTimeInterval(3_600)

        // Switch Alice -> Bob via auto-switch so Alice has an active No-Return record.
        let snapAliceOut = makeSnapshot("alice", provider: .antigravity, fetchedAt: t0, primaryRemaining: 0.05, primaryResetsAt: resetAt)
        await engine.recordSwitchCommitted(
            provider: .antigravity, from: alice.id, to: bob.id, reason: .quotaThreshold,
            previousActiveSnapshot: snapAliceOut, policy: policy, now: t0
        )
        #expect(await engine.noReturnRecord(for: alice.id)?.previousResetsAt == resetAt)

        // Accumulate consecutive breach count = 1 on active account Bob.
        let t1 = clock.advance(by: 60)
        let d1 = await engine.evaluate(
            provider: .antigravity, activeAccountID: bob.id, accounts: [alice, bob, carol],
            snapshots: [
                bob.id: makeSnapshot("bob", provider: .antigravity, fetchedAt: t1, primaryRemaining: 0.08),
                carol.id: makeSnapshot("carol", provider: .antigravity, fetchedAt: t1, primaryRemaining: 0.80),
            ],
            policy: policy, now: t1
        )
        #expect(d1 == .stay(reason: .awaitingConsecutiveBreach, state: .idle))
        #expect(await engine.consecutiveBreachCount(for: .antigravity) == 1)

        // Reconcile healed stale session writeback for standby account Alice.
        var harvestedAlice = alice
        harvestedAlice.tokenExpiresAt = t1.addingTimeInterval(7_200)
        harvestedAlice.lastRefreshedAt = t1
        let fp = [
            "agy": FileFingerprint(
                path: "~/.gemini/antigravity-cli/antigravity-oauth-token",
                mtimeNanoseconds: 200,
                sha256Hex: "healed-sha256",
                recordedAccountKey: "antigravity:bob@example.test"
            ),
        ]

        let decision = await engine.reconcileExternalLiveState(
            .healedStaleSessionWriteback(harvestedStandbyAccount: harvestedAlice, liveFileFingerprints: fp),
            provider: .antigravity, currentActiveID: bob.id, accounts: [alice, bob, carol], now: t1
        )
        #expect(decision == .healedStaleSessionWriteback(harvestedStandbyAccount: harvestedAlice, updatedFingerprints: fp))
        #expect(await engine.recentSplitBrainEvents().isEmpty)
        #expect(await engine.consecutiveBreachCount(for: .antigravity) == 1)
        #expect(await engine.noReturnRecord(for: alice.id)?.previousResetsAt == resetAt)

        // Next soft breach sample reaches N=2 immediately and selects Carol while Alice remains blocked by No-Return Bar.
        let t2 = clock.advance(by: 60)
        let d2 = await engine.evaluate(
            provider: .antigravity, activeAccountID: bob.id, accounts: [harvestedAlice, bob, carol],
            snapshots: [
                bob.id: makeSnapshot("bob", provider: .antigravity, fetchedAt: t2, primaryRemaining: 0.07),
                harvestedAlice.id: makeSnapshot("alice", provider: .antigravity, fetchedAt: t2, primaryRemaining: 0.95, primaryResetsAt: resetAt),
                carol.id: makeSnapshot("carol", provider: .antigravity, fetchedAt: t2, primaryRemaining: 0.80),
            ],
            policy: policy, now: t2
        )
        #expect(d2 == .selectCandidate(from: bob.id, to: carol.id, reason: .quotaThreshold, isEmergencyBypass: false, state: .preFreshening(candidateID: carol.id)))
    }

    @Test(".validationBlocked quarantine carries the https verification link as actionURL, is active immediately, and auto-releases after 10 minutes (unlike invalid_grant)")
    func validationBlockedQuarantineActionURLAndTenMinuteAutoRelease() {
        let engine = makeEngine()
        let now = VirtualClock().now
        let candidate = makeAccount("vb-candidate", tokenExpiresAt: now.addingTimeInterval(120))
        let message = "SYNTHETIC: Organization verification required. Complete it at https://console.example.test/settings/organization/verify then retry."

        // Same entry point the pre-switch freshen gate uses when an adapter throws .quarantinable(.validationBlocked).
        let quarantined = engine.applyAdapterError(
            .quarantinable(reason: .validationBlocked, message: message), to: candidate, now: now
        )

        #expect(quarantined.id == candidate.id)
        #expect(quarantined.health == .quarantined)
        let info = quarantined.quarantine
        #expect(info?.reasonCode == .validationBlocked)
        #expect(info?.quarantinedAt == now)
        // The first https link in the provider message becomes the one-click window action.
        #expect(info?.actionURL == "https://console.example.test/settings/organization/verify")

        // Quarantined right now and for the next ~10 minutes: never auto-selected as a switch candidate.
        #expect(quarantined.isQuarantined(at: now))
        #expect(!quarantined.isEligible(at: now))
        #expect(quarantined.isQuarantined(at: now.addingTimeInterval(599)))
        #expect(!quarantined.isEligible(at: now.addingTimeInterval(599)))

        // ...but automatically released once the verification window has had time to complete (> 600s), without a manual clear.
        #expect(!quarantined.isQuarantined(at: now.addingTimeInterval(601)))
        #expect(quarantined.isEligible(at: now.addingTimeInterval(601)))

        // Scope: a credential-level quarantine (invalid_grant) has nothing to "verify" and is NOT time-released.
        let revoked = engine.applyAdapterError(
            .quarantinable(reason: .invalidGrant, message: "SYNTHETIC: refresh token revoked"), to: candidate, now: now
        )
        #expect(revoked.quarantine?.reasonCode == .invalidGrant)
        #expect(revoked.quarantine?.actionURL == nil)
        #expect(revoked.isQuarantined(at: now.addingTimeInterval(601)))

        // A validation_blocked message without any link still quarantines (actionURL simply stays nil).
        let noLink = engine.applyAdapterError(
            .quarantinable(reason: .validationBlocked, message: "SYNTHETIC: verification required, see the provider console"),
            to: candidate, now: now
        )
        #expect(noLink.quarantine?.reasonCode == .validationBlocked)
        #expect(noLink.quarantine?.actionURL == nil)
        #expect(noLink.isQuarantined(at: now))

        // Verification URLs containing `code` challenge params must survive intact in `actionURL` while
        // sensitive bearer query params (`access_token`) are stripped and `message` remains redacted.
        let withCodeAndToken = engine.applyAdapterError(
            .quarantinable(
                reason: .validationBlocked,
                message: "SYNTHETIC: Verify at https://accounts.example.test/verify?code=challenge_987&access_token=SYNTHETIC_SECRET&continue=dashboard to restore access."
            ),
            to: candidate,
            now: now
        )
        #expect(withCodeAndToken.quarantine?.actionURL == "https://accounts.example.test/verify?code=challenge_987&continue=dashboard")
        #expect(withCodeAndToken.quarantine?.message?.contains("challenge_987") == false)
        #expect(withCodeAndToken.quarantine?.message?.contains("SYNTHETIC_SECRET") == false)
    }
}
