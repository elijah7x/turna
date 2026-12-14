import Foundation
import Testing
import TurnaCore

// MARK: - Deterministic Virtual-Clock Test Doubles (Zero Real-Time Sleeps)

private final class VirtualSchedulerClock: SchedulerClock, @unchecked Sendable {
    struct ScheduledTimerRecord: Sendable {
        let id: UInt64
        let fireDate: Date
        let delaySeconds: TimeInterval
        let toleranceSeconds: TimeInterval
    }

    private struct TimerEntry {
        let record: ScheduledTimerRecord
        let handler: @Sendable () -> Void
    }

    private final class Handle: SchedulerTimerCancellable, @unchecked Sendable {
        private weak var clock: VirtualSchedulerClock?
        private let id: UInt64
        init(clock: VirtualSchedulerClock, id: UInt64) { self.clock = clock; self.id = id }
        func cancel() { clock?.cancelTimer(id: id) }
    }

    private let lock = NSLock()
    private var currentTime: Date
    private var nextID: UInt64 = 0
    private var activeEntries: [UInt64: TimerEntry] = [:]
    private var scheduledRecords: [ScheduledTimerRecord] = []
    private var peakConcurrentTimers = 0

    init(start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { self.currentTime = start }

    func now() -> Date { lock.withLock { currentTime } }

    func scheduleTimer(
        after delaySeconds: TimeInterval,
        toleranceSeconds: TimeInterval,
        handler: @escaping @Sendable () -> Void
    ) -> any SchedulerTimerCancellable {
        let clampedDelay = max(0.0, delaySeconds)
        let id: UInt64 = lock.withLock {
            nextID &+= 1
            let allocatedID = nextID
            let record = ScheduledTimerRecord(
                id: allocatedID,
                fireDate: currentTime.addingTimeInterval(clampedDelay),
                delaySeconds: clampedDelay,
                toleranceSeconds: toleranceSeconds
            )
            activeEntries[allocatedID] = TimerEntry(record: record, handler: handler)
            scheduledRecords.append(record)
            peakConcurrentTimers = max(peakConcurrentTimers, activeEntries.count)
            return allocatedID
        }
        return Handle(clock: self, id: id)
    }

    @discardableResult
    func advance(by seconds: TimeInterval) -> Int {
        let due: [TimerEntry] = lock.withLock {
            currentTime = currentTime.addingTimeInterval(seconds)
            let cutoff = currentTime.addingTimeInterval(1e-9)
            let ready = activeEntries.values
                .filter { $0.record.fireDate <= cutoff }
                .sorted { $0.record.fireDate != $1.record.fireDate ? $0.record.fireDate < $1.record.fireDate : $0.record.id < $1.record.id }
            for entry in ready { activeEntries.removeValue(forKey: entry.record.id) }
            return ready
        }
        for entry in due { entry.handler() }
        return due.count
    }

    var activeTimerCount: Int { lock.withLock { activeEntries.count } }
    var maxConcurrentTimers: Int { lock.withLock { peakConcurrentTimers } }
    var allScheduledRecords: [ScheduledTimerRecord] { lock.withLock { scheduledRecords } }
    var latestScheduledRecord: ScheduledTimerRecord? { lock.withLock { scheduledRecords.last } }

    private func cancelTimer(id: UInt64) { lock.withLock { _ = activeEntries.removeValue(forKey: id) } }
}

private final class MockNetworkPathMonitor: NetworkPathMonitoring, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (Bool) -> Void)?
    private var startedCount = 0
    private var stoppedCount = 0

    func start(onChange: @escaping @Sendable (Bool) -> Void) { lock.withLock { startedCount += 1; handler = onChange } }
    func stop() { lock.withLock { stoppedCount += 1; handler = nil } }
    func emit(isSatisfied: Bool) { let cb = lock.withLock { handler }; cb?(isSatisfied) }

    var startCallCount: Int { lock.withLock { startedCount } }
    var stopCallCount: Int { lock.withLock { stoppedCount } }
    var isStarted: Bool { lock.withLock { handler != nil } }
}

private actor AsyncGate {
    private var isOpen = false
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]

    func wait() async throws {
        if isOpen { return }
        if Task.isCancelled { throw CancellationError() }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if isOpen { continuation.resume() }
                else if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                else { waiters[id] = continuation }
            }
        } onCancel: { Task { await self.cancelWaiter(id: id) } }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        pending.values.forEach { $0.resume() }
    }

    private func cancelWaiter(id: UUID) {
        waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }
}

private actor AsyncSignal {
    private var count = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        count += 1
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }

    func wait(untilAtLeast target: Int) async {
        while count < target { await withCheckedContinuation { waiters.append($0) } }
    }
}

private struct ProbeCall: Equatable, Sendable {
    let provider: ProviderID
    let reason: RefreshTriggerReason
    let timestamp: Date
}

private actor ProbeRecorder {
    private(set) var calls: [ProbeCall] = []
    private(set) var tokenCheckDates: [Date] = []

    func record(provider: ProviderID, reason: RefreshTriggerReason, at date: Date) {
        calls.append(ProbeCall(provider: provider, reason: reason, timestamp: date))
    }
    func recordTokenCheck(at date: Date) { tokenCheckDates.append(date) }
    func count(for provider: ProviderID) -> Int { calls.filter { $0.provider == provider }.count }
}

private actor FailureScript {
    private var queued: [ProviderID: [any Error]] = [:]

    func enqueue(_ error: any Error, for provider: ProviderID, times: Int = 1) {
        queued[provider, default: []].append(contentsOf: Array(repeating: error, count: times))
    }

    func nextError(for provider: ProviderID) -> (any Error)? {
        guard var list = queued[provider], !list.isEmpty else { return nil }
        let first = list.removeFirst()
        queued[provider] = list
        return first
    }
}

// MARK: - RefreshScheduler Tests

@Suite("RefreshScheduler")
struct RefreshSchedulerTests {
    private func makeScheduler(
        config: RefreshSchedulerConfiguration,
        clock: VirtualSchedulerClock,
        monitor: (any NetworkPathMonitoring)? = nil,
        onTokenPreExpiryCheck: RefreshScheduler.TokenPreExpiryCheckHandler? = nil,
        refreshHandler: @escaping RefreshScheduler.ProviderRefreshHandler
    ) -> RefreshScheduler {
        RefreshScheduler(
            configuration: config,
            clock: clock,
            networkMonitor: monitor,
            logger: TurnaLogger(logFileURL: nil, maxEntries: 64),
            onTokenPreExpiryCheck: onTokenPreExpiryCheck,
            refreshHandler: refreshHandler
        )
    }

    private func advanceAndSettle(
        clock: VirtualSchedulerClock,
        scheduler: RefreshScheduler,
        by seconds: TimeInterval,
        expectedFires: Int
    ) async {
        let before = await scheduler.snapshot().processedTimerFireCount
        let fired = clock.advance(by: seconds)
        #expect(fired == expectedFires)
        if fired > 0 { await scheduler.waitForProcessedTimerFires(atLeast: before + fired) }
        await scheduler.waitUntilIdle()
    }

    @Test("Maintains at most one active timer with >=20% tolerance across staggered providers and 60s token check")
    func singleTimerWithToleranceAndTokenPreExpiryCheck() async {
        #expect(SystemSchedulerClock.enforcedTolerance(for: 0.5, requested: 0.01) >= 0.25)
        #expect(SystemSchedulerClock.enforcedTolerance(for: 180.0, requested: 1.0) >= 36.0)

        let clock = VirtualSchedulerClock()
        let recorder = ProbeRecorder()
        let config = RefreshSchedulerConfiguration(
            enabledProviders: [.claude, .codex, .antigravity],
            providerBaseIntervals: [.claude: 180, .codex: 240, .antigravity: 300],
            tokenPreExpiryCheckIntervalSeconds: 60,
            triggerInitialRefreshOnStart: false
        )
        let scheduler = makeScheduler(
            config: config,
            clock: clock,
            onTokenPreExpiryCheck: { date in await recorder.recordTokenCheck(at: date) },
            refreshHandler: { p, r, d in await recorder.record(provider: p, reason: r, at: d) }
        )

        await scheduler.start()
        #expect(clock.activeTimerCount == 1 && clock.latestScheduledRecord?.delaySeconds == 60)

        for _ in 0..<5 {
            await advanceAndSettle(clock: clock, scheduler: scheduler, by: 60, expectedFires: 1)
            #expect(clock.activeTimerCount == 1)
        }

        #expect(clock.maxConcurrentTimers == 1)
        for record in clock.allScheduledRecords {
            #expect(record.toleranceSeconds >= max(0.25, record.delaySeconds * 0.20) - 1e-9)
        }
        #expect(await recorder.tokenCheckDates.count == 5)
        #expect(await recorder.count(for: .claude) == 1)
        #expect(await recorder.count(for: .codex) == 1)
        #expect(await recorder.count(for: .antigravity) == 1)

        await scheduler.stop()
        #expect(clock.activeTimerCount == 0)
    }

    @Test("willSleep cancels in-flight probes without recording failure and suppresses ticks while asleep")
    func willSleepCancelsInFlightAndSuppressesTicks() async throws {
        let clock = VirtualSchedulerClock()
        let started = AsyncSignal()
        let cancelled = AsyncSignal()
        let gate = AsyncGate()
        let recorder = ProbeRecorder()
        let config = RefreshSchedulerConfiguration(
            enabledProviders: [.claude],
            defaultBaseIntervalSeconds: 180,
            tokenPreExpiryCheckIntervalSeconds: 0,
            wakeDebounceSeconds: 2.5,
            triggerInitialRefreshOnStart: true
        )
        let scheduler = makeScheduler(config: config, clock: clock) { provider, reason, date in
            await recorder.record(provider: provider, reason: reason, at: date)
            if reason == .initialStartup {
                await started.signal()
                do { try await gate.wait() } catch is CancellationError {
                    await cancelled.signal()
                    throw CancellationError()
                }
            }
        }

        await scheduler.start()
        await started.wait(untilAtLeast: 1)
        #expect(await scheduler.isRefreshing(.claude))

        await scheduler.willSleep()
        await cancelled.wait(untilAtLeast: 1)

        let snap = await scheduler.snapshot()
        #expect(snap.isSleeping && !snap.hasActiveTimer && clock.activeTimerCount == 0)
        #expect(await scheduler.consecutiveFailureCount(for: .claude) == 0)
        #expect(clock.advance(by: 7200) == 0)
        #expect(await recorder.calls.count == 1)

        // After 2h sleep, overdue periodic deadline must still wait for the 2.5s wake debounce.
        await scheduler.didWake()
        let wakeTimer = try #require(clock.latestScheduledRecord)
        #expect(clock.activeTimerCount == 1 && wakeTimer.delaySeconds == 2.5 && wakeTimer.toleranceSeconds >= 0.5)

        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 2.4, expectedFires: 0)
        #expect(await recorder.calls.count == 1)
        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 0.1, expectedFires: 1)
        let calls = await recorder.calls
        #expect(calls.count == 2 && calls.last?.reason == .wakeFromSleep)
        await scheduler.stop()
    }

    @Test("Rapid didWake and network flaps within 2.5s debounce coalesce into one single-flight batch per provider")
    func rapidWakeAndNetworkFlapsCoalesceIntoSingleBatch() async {
        let clock = VirtualSchedulerClock()
        let recorder = ProbeRecorder()
        let config = RefreshSchedulerConfiguration(
            enabledProviders: [.claude, .codex, .antigravity],
            defaultBaseIntervalSeconds: 180,
            tokenPreExpiryCheckIntervalSeconds: 0,
            wakeDebounceSeconds: 2.5,
            networkDebounceSeconds: 2.0,
            triggerInitialRefreshOnStart: false
        )
        let scheduler = makeScheduler(config: config, clock: clock) { p, r, d in
            await recorder.record(provider: p, reason: r, at: d)
        }

        await scheduler.start()
        await scheduler.willSleep()
        await scheduler.didWake() // t=0.0 -> 2.5
        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 0.6, expectedFires: 0)
        await scheduler.handleNetworkSatisfactionChanged(false) // t=0.6 -> disarmed
        #expect(clock.activeTimerCount == 0)

        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 0.4, expectedFires: 0)
        await scheduler.handleNetworkSatisfactionChanged(true) // t=1.0 -> 3.0
        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 0.5, expectedFires: 0)
        await scheduler.didWake() // t=1.5 -> 4.0
        await scheduler.handleNetworkSatisfactionChanged(true) // duplicate -> no-op
        #expect(clock.activeTimerCount == 1)

        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 2.4, expectedFires: 0)
        #expect(await recorder.calls.isEmpty)

        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 0.1, expectedFires: 1)
        #expect(clock.maxConcurrentTimers == 1)
        #expect(await recorder.count(for: .claude) == 1)
        #expect(await recorder.count(for: .codex) == 1)
        #expect(await recorder.count(for: .antigravity) == 1)
        #expect(await recorder.calls.allSatisfy { $0.reason == .wakeFromSleep })
        await scheduler.stop()
    }

    @Test("Offline path suspends periodic polling and reconnect resumes cleanly via debounced single-flight")
    func offlineSuspendsAndReconnectResumes() async {
        let clock = VirtualSchedulerClock()
        let monitor = MockNetworkPathMonitor()
        let recorder = ProbeRecorder()
        let config = RefreshSchedulerConfiguration(
            enabledProviders: [.claude, .codex],
            defaultBaseIntervalSeconds: 120,
            tokenPreExpiryCheckIntervalSeconds: 0,
            networkDebounceSeconds: 2.0,
            triggerInitialRefreshOnStart: false
        )
        let scheduler = makeScheduler(config: config, clock: clock, monitor: monitor) { p, r, d in
            await recorder.record(provider: p, reason: r, at: d)
        }

        await scheduler.start()
        #expect(monitor.startCallCount == 1 && clock.activeTimerCount == 1)

        // Duplicate satisfied path does not trigger .networkRestored; offline disarms timer.
        monitor.emit(isSatisfied: true)
        monitor.emit(isSatisfied: false)
        await scheduler.waitForNetworkSatisfaction(false)
        #expect(clock.activeTimerCount == 0)
        #expect(clock.advance(by: 1200) == 0)
        #expect(await recorder.calls.isEmpty)

        // Reconnect arms 2.0s debounced .networkRestored refresh, then resumes 120s cadence.
        monitor.emit(isSatisfied: true)
        await scheduler.waitForNetworkSatisfaction(true)
        #expect(clock.activeTimerCount == 1)
        #expect(clock.latestScheduledRecord?.delaySeconds == 2.0)

        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 2.0, expectedFires: 1)
        #expect(await recorder.count(for: .claude) == 1)
        #expect(await recorder.count(for: .codex) == 1)
        #expect(await recorder.calls.allSatisfy { $0.reason == .networkRestored })

        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 120, expectedFires: 1)
        #expect(await recorder.count(for: .claude) == 2)
        #expect(await recorder.count(for: .codex) == 2)

        await scheduler.stop()
        #expect(monitor.stopCallCount == 1 && !monitor.isStarted)
    }

    @Test("Per-provider single-flight coalesces concurrent ticks and caps manual clicks at one trailing run")
    func perProviderSingleFlightAndManualTrailingCoalesce() async {
        let clock = VirtualSchedulerClock()
        let firstClaudeStarted = AsyncSignal()
        let codexFinished = AsyncSignal()
        let releaseFirstClaude = AsyncGate()
        let recorder = ProbeRecorder()
        let config = RefreshSchedulerConfiguration(
            enabledProviders: [.claude, .codex],
            defaultBaseIntervalSeconds: 180,
            tokenPreExpiryCheckIntervalSeconds: 0,
            postSwitchDebounceSeconds: 1.5,
            triggerInitialRefreshOnStart: true
        )
        let scheduler = makeScheduler(config: config, clock: clock) { provider, reason, date in
            await recorder.record(provider: provider, reason: reason, at: date)
            if provider == .claude && reason == .initialStartup {
                await firstClaudeStarted.signal()
                try await releaseFirstClaude.wait()
            } else if provider == .codex {
                await codexFinished.signal()
            }
        }

        await scheduler.start()
        await firstClaudeStarted.wait(untilAtLeast: 1)
        await codexFinished.wait(untilAtLeast: 1)
        #expect(await recorder.count(for: .codex) == 1)
        #expect(await scheduler.isRefreshing(.claude))

        // Post-switch verify fires while Claude is in-flight -> coalesces onto active probe.
        await scheduler.notifyAccountSwitched(provider: .claude)
        let before = await scheduler.snapshot().processedTimerFireCount
        #expect(clock.advance(by: 1.5) == 1)
        await scheduler.waitForProcessedTimerFires(atLeast: before + 1)
        #expect(await recorder.count(for: .claude) == 1)

        // Concurrent manual clicks while in-flight -> at most 1 trailing run.
        let manualA = Task { await scheduler.manualRefresh(providers: [.claude]) }
        while !(await scheduler.hasPendingTrailingRefresh(for: .claude)) { await Task.yield() }
        await scheduler.triggerManualRefresh(providers: [.claude])
        #expect(await scheduler.hasPendingTrailingRefresh(for: .claude))

        await releaseFirstClaude.open()
        await manualA.value
        await scheduler.waitUntilIdle()

        let claudeCalls = await recorder.calls.filter { $0.provider == .claude }
        #expect(claudeCalls.map(\.reason) == [.initialStartup, .manualUserRefresh])
        await scheduler.stop()
    }

    @Test("Per-provider exponential backoff caps at 900s and resets immediately on success or manual refresh")
    func perProviderExponentialBackoffAndRecoveryReset() async {
        let clock = VirtualSchedulerClock()
        let recorder = ProbeRecorder()
        let failures = FailureScript()
        await failures.enqueue(ProviderAdapterError.transientNetwork(message: "timeout"), for: .claude, times: 6)

        let config = RefreshSchedulerConfiguration(
            enabledProviders: [.claude, .codex],
            defaultBaseIntervalSeconds: 180,
            tokenPreExpiryCheckIntervalSeconds: 0,
            backoffInitialSeconds: 60,
            backoffMultiplier: 2.0,
            backoffMaxSeconds: 900,
            triggerInitialRefreshOnStart: false
        )
        let scheduler = makeScheduler(config: config, clock: clock) { provider, reason, date in
            await recorder.record(provider: provider, reason: reason, at: date)
            if let error = await failures.nextError(for: provider) { throw error }
        }

        await scheduler.start()
        // t=180 (#1->60s), t=240 (#2->120s), t=360 (#3->240s), t=540 (codex), t=600 (#4->480s).
        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 180, expectedFires: 1)
        #expect(await scheduler.consecutiveFailureCount(for: .claude) == 1)
        #expect(await scheduler.currentRefreshInterval(for: .claude) == 60)
        #expect(await scheduler.consecutiveFailureCount(for: .codex) == 0)
        #expect(await scheduler.currentRefreshInterval(for: .codex) == 180)

        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 60, expectedFires: 1)
        #expect(await scheduler.consecutiveFailureCount(for: .claude) == 2)
        #expect(await scheduler.currentRefreshInterval(for: .claude) == 120)

        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 120, expectedFires: 1)
        #expect(await scheduler.consecutiveFailureCount(for: .claude) == 3)
        #expect(await scheduler.currentRefreshInterval(for: .claude) == 240)

        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 180, expectedFires: 1)
        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 60, expectedFires: 1)
        #expect(await scheduler.consecutiveFailureCount(for: .claude) == 4)
        #expect(await scheduler.currentRefreshInterval(for: .claude) == 480)

        // Codex at 720 (+120), 900 (+180), then Claude #5 + Codex at 1080 (+180) -> capped at 900s.
        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 120, expectedFires: 1)
        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 180, expectedFires: 1)
        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 180, expectedFires: 1)
        #expect(await scheduler.consecutiveFailureCount(for: .claude) == 5)
        #expect(await scheduler.currentRefreshInterval(for: .claude) == 900)

        for _ in 0..<5 { await advanceAndSettle(clock: clock, scheduler: scheduler, by: 180, expectedFires: 1) }
        #expect(await scheduler.consecutiveFailureCount(for: .claude) == 6)
        #expect(await scheduler.currentRefreshInterval(for: .claude) == 900)

        for _ in 0..<5 { await advanceAndSettle(clock: clock, scheduler: scheduler, by: 180, expectedFires: 1) }
        #expect(await scheduler.consecutiveFailureCount(for: .claude) == 0)
        #expect(await scheduler.currentRefreshInterval(for: .claude) == 180)

        // Retry-After rate limit + immediate manualRefresh reset.
        await failures.enqueue(ProviderAdapterError.rateLimited(retryAfterSeconds: 300, message: "429"), for: .claude)
        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 180, expectedFires: 1)
        #expect(await scheduler.snapshot().nextPeriodicDueDates[.claude] == clock.now().addingTimeInterval(300))

        await scheduler.manualRefresh(providers: [.claude])
        #expect(await scheduler.consecutiveFailureCount(for: .claude) == 0)
        #expect(await scheduler.currentRefreshInterval(for: .claude) == 180)
        await scheduler.stop()
    }

    @Test("Post-switch verification debounces rapid switches into a single probe")
    func postSwitchDebouncesRapidSwitches() async {
        let clock = VirtualSchedulerClock()
        let recorder = ProbeRecorder()
        let config = RefreshSchedulerConfiguration(
            enabledProviders: [.codex],
            defaultBaseIntervalSeconds: 300,
            tokenPreExpiryCheckIntervalSeconds: 0,
            postSwitchDebounceSeconds: 1.5,
            triggerInitialRefreshOnStart: false
        )
        let scheduler = makeScheduler(config: config, clock: clock) { p, r, d in
            await recorder.record(provider: p, reason: r, at: d)
        }

        await scheduler.start()
        await scheduler.notifyAccountSwitched(provider: .codex)
        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 1.0, expectedFires: 0)
        await scheduler.notifyAccountSwitched(provider: .codex)
        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 1.4, expectedFires: 0)
        #expect(await recorder.calls.isEmpty)

        await advanceAndSettle(clock: clock, scheduler: scheduler, by: 0.1, expectedFires: 1)
        let calls = await recorder.calls
        #expect(calls.count == 1 && calls.first?.provider == .codex && calls.first?.reason == .postSwitchVerify)
        #expect(clock.maxConcurrentTimers == 1)
        await scheduler.stop()
    }

    @Test("canPollQuota allows manual refresh during validationBlocked cooldown while blocking automatic triggers")
    func canPollQuotaAllowsManualRefreshForValidationBlockedOnly() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cooldownEnd = now.addingTimeInterval(600)
        let account = AccountProfile(
            id: AccountID("synthetic-ag-validation-blocked"),
            provider: .antigravity,
            label: "Synthetic AG",
            email: "synthetic-ag@example.com",
            isEnabled: true,
            quarantinedUntil: cooldownEnd,
            health: .quarantined,
            quarantine: QuarantineInfo(
                reasonCode: .validationBlocked,
                message: "Validation required.",
                quarantinedAt: now
            )
        )

        #expect(account.isQuarantined(at: now))
        #expect(account.canPollQuota(for: .manualUserRefresh, at: now))

        let automaticReasons: [RefreshTriggerReason] = [
            .periodicTick,
            .initialStartup,
            .wakeFromSleep,
            .networkRestored,
            .postSwitchVerify,
        ]
        for reason in automaticReasons {
            #expect(!account.canPollQuota(for: reason, at: now))
        }
    }

    @Test("canPollQuota blocks disabled accounts even for manual refresh during validationBlocked")
    func canPollQuotaBlocksDisabledAccountsEvenOnManualRefresh() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let quarantine = QuarantineInfo(
            reasonCode: .validationBlocked,
            message: "Validation required.",
            quarantinedAt: now
        )
        let flagDisabled = AccountProfile(
            id: AccountID("synthetic-ag-disabled-flag"),
            provider: .antigravity,
            label: "Disabled Flag",
            email: "disabled-flag@example.com",
            isEnabled: false,
            quarantinedUntil: now.addingTimeInterval(600),
            health: .quarantined,
            quarantine: quarantine
        )
        let healthDisabled = AccountProfile(
            id: AccountID("synthetic-ag-disabled-health"),
            provider: .antigravity,
            label: "Disabled Health",
            email: "disabled-health@example.com",
            isEnabled: true,
            quarantinedUntil: now.addingTimeInterval(600),
            health: .disabled,
            quarantine: quarantine
        )

        for reason in RefreshTriggerReason.allCases {
            #expect(!flagDisabled.canPollQuota(for: reason, at: now))
            #expect(!healthDisabled.canPollQuota(for: reason, at: now))
        }
    }

    @Test("canPollQuota allows manual refresh for accountSuspended while blocking automatic triggers and disabled accounts")
    func canPollQuotaAllowsManualRefreshForAccountSuspendedOnly() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let quarantine = QuarantineInfo(
            reasonCode: .accountSuspended,
            message: "Account suspended.",
            quarantinedAt: now
        )
        let account = AccountProfile(
            id: AccountID("synthetic-ag-account-suspended"),
            provider: .antigravity,
            label: "Synthetic Suspended",
            email: "synthetic-suspended@example.com",
            isEnabled: true,
            quarantinedUntil: nil,
            health: .quarantined,
            quarantine: quarantine
        )

        #expect(account.isQuarantined(at: now))
        #expect(account.canPollQuota(for: .manualUserRefresh, at: now))

        let automaticReasons: [RefreshTriggerReason] = [
            .periodicTick,
            .initialStartup,
            .wakeFromSleep,
            .networkRestored,
            .postSwitchVerify,
        ]
        for reason in automaticReasons {
            #expect(!account.canPollQuota(for: reason, at: now))
        }

        let disabledAccount = AccountProfile(
            id: AccountID("synthetic-ag-account-suspended-disabled"),
            provider: .antigravity,
            label: "Synthetic Suspended Disabled",
            email: "synthetic-suspended-disabled@example.com",
            isEnabled: false,
            quarantinedUntil: nil,
            health: .quarantined,
            quarantine: quarantine
        )
        #expect(!disabledAccount.canPollQuota(for: .manualUserRefresh, at: now))
        #expect(!disabledAccount.canPollQuota(for: .periodicTick, at: now))
    }

    @Test("canPollQuota blocks auth/client quarantines even for manual refresh")
    func canPollQuotaBlocksOtherQuarantineReasonsOnManualRefresh() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cooldownEnd = now.addingTimeInterval(600)
        let hardReasons: [QuarantineReasonCode] = [
            .invalidGrant,
            .invalidToken,
            .revoked,
            .oauthClientMismatch,
        ]

        for reasonCode in hardReasons {
            let account = AccountProfile(
                id: AccountID("synthetic-ag-\(reasonCode.rawValue)"),
                provider: .antigravity,
                label: "Synthetic \(reasonCode.rawValue)",
                email: "hard-\(reasonCode.rawValue)@example.com",
                isEnabled: true,
                quarantinedUntil: cooldownEnd,
                health: .quarantined,
                quarantine: QuarantineInfo(
                    reasonCode: reasonCode,
                    message: "Quarantined.",
                    quarantinedAt: now
                )
            )
            #expect(!account.canPollQuota(for: .manualUserRefresh, at: now))
            #expect(!account.canPollQuota(for: .periodicTick, at: now))
        }

        let nilQuarantineInfo = AccountProfile(
            id: AccountID("synthetic-ag-nil-quarantine"),
            provider: .antigravity,
            label: "Synthetic Nil Quarantine",
            email: "nil-quarantine@example.com",
            isEnabled: true,
            quarantinedUntil: cooldownEnd,
            health: .quarantined,
            quarantine: nil
        )
        #expect(!nilQuarantineInfo.canPollQuota(for: .manualUserRefresh, at: now))
        #expect(!nilQuarantineInfo.canPollQuota(for: .periodicTick, at: now))
    }

    @Test("canPollQuota allows periodic and manual polling once validationBlocked cooldown expires")
    func canPollQuotaAllowsPollingAfterCooldownExpires() {
        let quarantinedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let cooldownEnd = quarantinedAt.addingTimeInterval(600)
        let account = AccountProfile(
            id: AccountID("synthetic-ag-expired-cooldown"),
            provider: .antigravity,
            label: "Synthetic Expired",
            email: "expired@example.com",
            isEnabled: true,
            quarantinedUntil: cooldownEnd,
            health: .quarantined,
            quarantine: QuarantineInfo(
                reasonCode: .validationBlocked,
                message: "Validation required.",
                quarantinedAt: quarantinedAt
            )
        )

        #expect(account.canPollQuota(for: .periodicTick, at: cooldownEnd))
        #expect(account.canPollQuota(for: .manualUserRefresh, at: cooldownEnd))

        let afterCooldown = cooldownEnd.addingTimeInterval(1)
        for reason in RefreshTriggerReason.allCases {
            #expect(account.canPollQuota(for: reason, at: afterCooldown))
        }
    }

    @Test("UserIdleTimeResolver prevents deep idle while actively working in another app")
    func userIdleTimeResolverUsesSystemInputWhenWorkingInAnotherApp() {
        let idle = UserIdleTimeResolver.effectiveIdleSeconds(
            systemInputIdleSeconds: 5,
            appInteractiveIdleSeconds: 3600
        )
        #expect(idle == 5)
        #expect(idle < 1800)
    }

    @Test("UserIdleTimeResolver reports deep idle when both system input and app are idle")
    func userIdleTimeResolverReportsDeepIdleWhenAwayFromKeyboardAndMouse() {
        let idle = UserIdleTimeResolver.effectiveIdleSeconds(
            systemInputIdleSeconds: 2400,
            appInteractiveIdleSeconds: 2400
        )
        #expect(idle == 2400)
        #expect(idle >= 1800)
    }

    @Test("UserIdleTimeResolver prefers recent Turna interaction when HID idle is higher")
    func userIdleTimeResolverPrefersRecentAppInteraction() {
        let idle = UserIdleTimeResolver.effectiveIdleSeconds(
            systemInputIdleSeconds: 1900,
            appInteractiveIdleSeconds: 10
        )
        #expect(idle == 10)
    }

    @Test("UserIdleTimeResolver falls back to clamped app idle when system HID idle is invalid or unavailable")
    func userIdleTimeResolverFallsBackAndClampsInvalidValues() {
        let invalidSystemInputs: [TimeInterval?] = [nil, -1, TimeInterval.nan, TimeInterval.infinity, -TimeInterval.infinity]
        for systemIdle in invalidSystemInputs {
            #expect(
                UserIdleTimeResolver.effectiveIdleSeconds(
                    systemInputIdleSeconds: systemIdle,
                    appInteractiveIdleSeconds: 420
                ) == 420
            )
            #expect(
                UserIdleTimeResolver.effectiveIdleSeconds(
                    systemInputIdleSeconds: systemIdle,
                    appInteractiveIdleSeconds: -15
                ) == 0.0
            )
            #expect(
                UserIdleTimeResolver.effectiveIdleSeconds(
                    systemInputIdleSeconds: systemIdle,
                    appInteractiveIdleSeconds: .nan
                ) == 0.0
            )
            #expect(
                UserIdleTimeResolver.effectiveIdleSeconds(
                    systemInputIdleSeconds: systemIdle,
                    appInteractiveIdleSeconds: .infinity
                ) == 0.0
            )
            #expect(
                UserIdleTimeResolver.effectiveIdleSeconds(
                    systemInputIdleSeconds: systemIdle,
                    appInteractiveIdleSeconds: -TimeInterval.infinity
                ) == 0.0
            )
        }

        // Valid system HID idle still clamps invalid app interactive idle to 0.0.
        #expect(
            UserIdleTimeResolver.effectiveIdleSeconds(
                systemInputIdleSeconds: 500,
                appInteractiveIdleSeconds: -10
            ) == 0.0
        )
        #expect(
            UserIdleTimeResolver.effectiveIdleSeconds(
                systemInputIdleSeconds: 500,
                appInteractiveIdleSeconds: .nan
            ) == 0.0
        )
        #expect(
            UserIdleTimeResolver.effectiveIdleSeconds(
                systemInputIdleSeconds: 500,
                appInteractiveIdleSeconds: .infinity
            ) == 0.0
        )
    }
}
