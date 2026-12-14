import Dispatch
import Foundation
import Network

// MARK: - Clock & Timer Abstractions

/// Handle that cancels a single scheduled timer when invoked or deallocated.
public protocol SchedulerTimerCancellable: Sendable {
    func cancel()
}

/// Injectable clock and one-shot timer abstraction enabling deterministic virtual-clock tests.
public protocol SchedulerClock: Sendable {
    func now() -> Date
    func scheduleTimer(
        after delaySeconds: TimeInterval,
        toleranceSeconds: TimeInterval,
        handler: @escaping @Sendable () -> Void
    ) -> any SchedulerTimerCancellable
}

/// Production `SchedulerClock` backed by a utility `DispatchSourceTimer` with explicit
/// `>= max(0.25s, delay * 20%)` leeway for macOS timer coalescing and 0.0% idle CPU.
public final class SystemSchedulerClock: SchedulerClock, @unchecked Sendable {
    public static let minimumToleranceSeconds: TimeInterval = 0.25
    public static let minimumToleranceRatio: Double = 0.20

    private let queue: DispatchQueue

    public init(queue: DispatchQueue = DispatchQueue(label: "io.github.elijah7x.Turna.scheduler.timer", qos: .utility)) {
        self.queue = queue
    }

    public func now() -> Date { Date() }

    /// Enforces Guardrail 4 coalescing leeway (`>= max(0.25s, delay * 20%)`).
    public static func enforcedTolerance(for delaySeconds: TimeInterval, requested: TimeInterval) -> TimeInterval {
        let clampedDelay = max(0.0, delaySeconds)
        return max(requested, max(minimumToleranceSeconds, clampedDelay * minimumToleranceRatio))
    }

    public func scheduleTimer(
        after delaySeconds: TimeInterval,
        toleranceSeconds: TimeInterval,
        handler: @escaping @Sendable () -> Void
    ) -> any SchedulerTimerCancellable {
        DispatchTimerHandle(queue: queue, delaySeconds: delaySeconds, toleranceSeconds: toleranceSeconds, handler: handler)
    }
}

private final class DispatchTimerHandle: SchedulerTimerCancellable, @unchecked Sendable {
    private static let maxDelaySeconds: TimeInterval = 31_536_000.0
    private let lock = NSLock()
    private var source: DispatchSourceTimer?
    private var isFinished = false

    init(
        queue: DispatchQueue,
        delaySeconds: TimeInterval,
        toleranceSeconds: TimeInterval,
        handler: @escaping @Sendable () -> Void
    ) {
        let clampedDelay = min(max(0.0, delaySeconds), Self.maxDelaySeconds)
        let effectiveTolerance = SystemSchedulerClock.enforcedTolerance(for: clampedDelay, requested: toleranceSeconds)
        let delayMillis = max(0, Int((clampedDelay * 1000.0).rounded()))
        let leewayMillis = max(1, Int((effectiveTolerance * 1000.0).rounded()))

        let timer = DispatchSource.makeTimerSource(flags: [], queue: queue)
        self.source = timer
        timer.schedule(deadline: .now() + .milliseconds(delayMillis), repeating: .never, leeway: .milliseconds(leewayMillis))
        timer.setEventHandler { [weak self] in
            guard let self, let active = self.takeTimer() else { return }
            active.setEventHandler(handler: nil)
            active.cancel()
            handler()
        }
        timer.resume()
    }

    deinit { cancel() }

    func cancel() {
        guard let active = takeTimer() else { return }
        active.setEventHandler(handler: nil)
        active.cancel()
    }

    private func takeTimer() -> DispatchSourceTimer? {
        lock.withLock {
            guard !isFinished else { return nil }
            isFinished = true
            let current = source
            source = nil
            return current
        }
    }
}

// MARK: - Network Path Monitoring

/// Injectable reachability monitor reporting `NWPath.Status == .satisfied` changes.
public protocol NetworkPathMonitoring: Sendable {
    func start(onChange: @escaping @Sendable (Bool) -> Void)
    func stop()
}

/// Concrete `NetworkPathMonitoring` wrapping `Network.NWPathMonitor` on a utility queue.
public final class NWPathMonitorAdapter: NetworkPathMonitoring, @unchecked Sendable {
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var monitor: NWPathMonitor?
    private var generation: UInt64 = 0

    public init(queue: DispatchQueue = DispatchQueue(label: "io.github.elijah7x.Turna.scheduler.network", qos: .utility)) {
        self.queue = queue
    }

    deinit { stop() }

    public func start(onChange: @escaping @Sendable (Bool) -> Void) {
        let previous: NWPathMonitor? = lock.withLock {
            let old = monitor
            generation &+= 1
            let activeGeneration = generation
            let fresh = NWPathMonitor()
            fresh.pathUpdateHandler = { [weak self] path in
                guard let self, self.isCurrentGeneration(activeGeneration) else { return }
                onChange(path.status == .satisfied)
            }
            monitor = fresh
            fresh.start(queue: queue)
            return old
        }
        previous?.pathUpdateHandler = nil
        previous?.cancel()
    }

    public func stop() {
        let existing: NWPathMonitor? = lock.withLock {
            generation &+= 1
            let current = monitor
            monitor = nil
            return current
        }
        existing?.pathUpdateHandler = nil
        existing?.cancel()
    }

    private func isCurrentGeneration(_ candidate: UInt64) -> Bool {
        lock.withLock { monitor != nil && generation == candidate }
    }
}

// MARK: - Trigger Reason, Configuration & Snapshot

public enum RefreshTriggerReason: String, Sendable, Equatable, Hashable, CaseIterable {
    case initialStartup
    case periodicTick
    case wakeFromSleep
    case networkRestored
    case manualUserRefresh
    case postSwitchVerify
}

public extension AccountProfile {
    /// Returns whether this account may be polled for quota under `reason` at `now`.
    /// Manual user refreshes bypass an active `.validationBlocked` or `.accountSuspended`
    /// quarantine so the user can verify recovery immediately (e.g. after completing browser
    /// verification or clearing a false suspension), while automatic triggers continue
    /// respecting `quarantinedUntil` and auth/client quarantines stay skipped.
    func canPollQuota(for reason: RefreshTriggerReason, at now: Date) -> Bool {
        guard isEnabled && health != .disabled else {
            return false
        }
        if !isQuarantined(at: now) {
            return true
        }
        guard reason == .manualUserRefresh, let reasonCode = quarantine?.reasonCode else {
            return false
        }
        return reasonCode == .validationBlocked || reasonCode == .accountSuspended
    }
}

public struct RefreshSchedulerConfiguration: Equatable, Sendable {
    public var enabledProviders: Set<ProviderID>
    public var defaultBaseIntervalSeconds: TimeInterval
    public var providerBaseIntervals: [ProviderID: TimeInterval]
    public var tokenPreExpiryCheckIntervalSeconds: TimeInterval
    public var wakeDebounceSeconds: TimeInterval
    public var networkDebounceSeconds: TimeInterval
    public var postSwitchDebounceSeconds: TimeInterval
    public var toleranceRatio: Double
    public var minimumToleranceSeconds: TimeInterval
    public var backoffInitialSeconds: TimeInterval
    public var backoffMultiplier: Double
    public var backoffMaxSeconds: TimeInterval
    public var triggerInitialRefreshOnStart: Bool

    public init(
        enabledProviders: Set<ProviderID> = Set(ProviderID.allCases),
        defaultBaseIntervalSeconds: TimeInterval = 180.0,
        providerBaseIntervals: [ProviderID: TimeInterval] = [:],
        tokenPreExpiryCheckIntervalSeconds: TimeInterval = 60.0,
        wakeDebounceSeconds: TimeInterval = 2.5,
        networkDebounceSeconds: TimeInterval = 2.0,
        postSwitchDebounceSeconds: TimeInterval = 1.5,
        toleranceRatio: Double = 0.20,
        minimumToleranceSeconds: TimeInterval = 0.25,
        backoffInitialSeconds: TimeInterval = 60.0,
        backoffMultiplier: Double = 2.0,
        backoffMaxSeconds: TimeInterval = 900.0,
        triggerInitialRefreshOnStart: Bool = true
    ) {
        self.enabledProviders = enabledProviders
        self.defaultBaseIntervalSeconds = max(1.0, defaultBaseIntervalSeconds)
        self.providerBaseIntervals = providerBaseIntervals.mapValues { max(1.0, $0) }
        self.tokenPreExpiryCheckIntervalSeconds = max(0.0, tokenPreExpiryCheckIntervalSeconds)
        self.wakeDebounceSeconds = max(0.1, wakeDebounceSeconds)
        self.networkDebounceSeconds = max(0.1, networkDebounceSeconds)
        self.postSwitchDebounceSeconds = max(0.1, postSwitchDebounceSeconds)
        self.toleranceRatio = max(SystemSchedulerClock.minimumToleranceRatio, toleranceRatio)
        self.minimumToleranceSeconds = max(SystemSchedulerClock.minimumToleranceSeconds, minimumToleranceSeconds)
        self.backoffInitialSeconds = max(1.0, backoffInitialSeconds)
        self.backoffMultiplier = max(1.5, backoffMultiplier)
        self.backoffMaxSeconds = max(self.backoffInitialSeconds, backoffMaxSeconds)
        self.triggerInitialRefreshOnStart = triggerInitialRefreshOnStart
    }

    public func baseInterval(for provider: ProviderID) -> TimeInterval {
        providerBaseIntervals[provider] ?? defaultBaseIntervalSeconds
    }

    public func backoffInterval(forConsecutiveFailures failureCount: Int) -> TimeInterval {
        guard failureCount > 0 else { return 0.0 }
        let exponent = Double(min(failureCount - 1, 20))
        return min(backoffMaxSeconds, backoffInitialSeconds * pow(backoffMultiplier, exponent))
    }

    public func effectiveTolerance(for delaySeconds: TimeInterval, minimumOverride: TimeInterval = 0.0) -> TimeInterval {
        let clampedDelay = max(0.0, delaySeconds)
        return max(minimumOverride, max(minimumToleranceSeconds, clampedDelay * toleranceRatio))
    }
}

public struct RefreshSchedulerSnapshot: Equatable, Sendable {
    public let isRunning: Bool
    public let isSleeping: Bool
    public let isNetworkSatisfied: Bool
    public let hasActiveTimer: Bool
    public let nextScheduledFireDate: Date?
    public let enabledProviders: Set<ProviderID>
    public let consecutiveFailures: [ProviderID: Int]
    public let nextPeriodicDueDates: [ProviderID: Date]
    public let pendingDebouncedReason: RefreshTriggerReason?
    public let pendingDebouncedFireDate: Date?
    public let processedTimerFireCount: Int
}

// MARK: - RefreshScheduler Actor

/// Single-timer refresh orchestrator enforcing Guardrail 4:
/// 1. At most one active `SchedulerTimerCancellable` across the process with `>= 20%` tolerance.
/// 2. Sleep/wake pause, in-flight cancellation on `willSleep()`, and debounced wake coalescing.
/// 3. `NWPathMonitor` offline suspension and debounced reconnect refresh.
/// 4. Per-provider single-flight deduplication, trailing manual coalescing, and exponential backoff.
public actor RefreshScheduler {
    public typealias ProviderRefreshHandler = @Sendable (ProviderID, RefreshTriggerReason, Date) async throws -> Void
    public typealias TokenPreExpiryCheckHandler = @Sendable (Date) async -> Void

    private struct PendingDebouncedRefresh {
        var deadline: Date
        var reason: RefreshTriggerReason
    }

    private static let deadlineEpsilon: TimeInterval = 1e-6
    private static let wakeDebounceMinimumTolerance: TimeInterval = 0.5
    private static let retryAfterHardMaxSeconds: TimeInterval = 4_500.0

    private var configuration: RefreshSchedulerConfiguration
    private let clock: any SchedulerClock
    private let networkMonitor: (any NetworkPathMonitoring)?
    private let logger: TurnaLogger
    private let onTokenPreExpiryCheck: TokenPreExpiryCheckHandler?
    private let refreshHandler: ProviderRefreshHandler
    private let singleFlight = SingleFlightCoordinator<ProviderID, Void>()

    private var isRunning = false
    private var hasStopped = false
    private var isSleeping = false
    private var isNetworkSatisfied: Bool
    private var lastWakeAt: Date?

    private var activeTimer: (any SchedulerTimerCancellable)?
    private var activeTimerGeneration: UInt64 = 0
    private var nextScheduledFireDate: Date?

    private var nextPeriodicDueAt: [ProviderID: Date] = [:]
    private var nextTokenPreExpiryCheckAt: Date?
    private var pendingDebouncedRefresh: PendingDebouncedRefresh?
    private var postSwitchDueAt: [ProviderID: Date] = [:]
    private var consecutiveFailures: [ProviderID: Int] = [:]

    private var nextTaskID: UInt64 = 0
    private var trackedTasks: [UInt64: Task<Void, Never>] = [:]
    private var tokenPreExpiryTaskID: UInt64 = 0
    private var tokenPreExpiryTask: Task<Void, Never>?
    private var networkStreamContinuation: AsyncStream<Bool>.Continuation?
    private var networkConsumerTask: Task<Void, Never>?

    private var processedTimerFireCount = 0
    private var stateWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        configuration: RefreshSchedulerConfiguration = RefreshSchedulerConfiguration(),
        clock: any SchedulerClock = SystemSchedulerClock(),
        networkMonitor: (any NetworkPathMonitoring)? = NWPathMonitorAdapter(),
        initialNetworkSatisfied: Bool = true,
        logger: TurnaLogger = .shared,
        onTokenPreExpiryCheck: TokenPreExpiryCheckHandler? = nil,
        refreshHandler: @escaping ProviderRefreshHandler
    ) {
        self.configuration = configuration
        self.clock = clock
        self.networkMonitor = networkMonitor
        self.isNetworkSatisfied = initialNetworkSatisfied
        self.logger = logger
        self.onTokenPreExpiryCheck = onTokenPreExpiryCheck
        self.refreshHandler = refreshHandler
    }

    deinit {
        activeTimer?.cancel()
        networkMonitor?.stop()
        networkStreamContinuation?.finish()
        networkConsumerTask?.cancel()
        tokenPreExpiryTask?.cancel()
        for task in trackedTasks.values { task.cancel() }
    }

    // MARK: - Lifecycle

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        hasStopped = false

        let now = clock.now()
        for provider in configuration.enabledProviders {
            nextPeriodicDueAt[provider] = now.addingTimeInterval(currentRefreshInterval(for: provider))
        }
        nextTokenPreExpiryCheckAt = hasTokenPreExpiryCheckEnabled
            ? now.addingTimeInterval(configuration.tokenPreExpiryCheckIntervalSeconds)
            : nil

        if let networkMonitor {
            let (stream, continuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
            networkStreamContinuation = continuation
            networkConsumerTask = Task { [weak self] in
                for await satisfied in stream {
                    guard let self else { break }
                    await self.handleNetworkSatisfactionChanged(satisfied)
                }
            }
            networkMonitor.start { satisfied in continuation.yield(satisfied) }
        }

        if !isSleeping && isNetworkSatisfied && configuration.triggerInitialRefreshOnStart {
            dispatchSingleFlightBatch(providers: configuration.enabledProviders, reason: .initialStartup)
        }
        rearmSingleTimer()
        logger.info(category: "RefreshScheduler", "Started (\(configuration.enabledProviders.count) providers, online=\(isNetworkSatisfied)).")
    }

    /// Cleanly cancels timers, stops `NWPathMonitor`, and cancels in-flight probes (`applicationWillTerminate`).
    public func stop() async {
        isRunning = false
        hasStopped = true
        cancelActiveTimer()
        pendingDebouncedRefresh = nil
        postSwitchDueAt.removeAll()
        nextPeriodicDueAt.removeAll()
        nextTokenPreExpiryCheckAt = nil

        networkMonitor?.stop()
        networkStreamContinuation?.finish()
        networkStreamContinuation = nil
        networkConsumerTask?.cancel()
        networkConsumerTask = nil

        cancelAllInFlightWorkLocally()
        await singleFlight.cancelAll()
        notifyStateWaiters()
        logger.info(category: "RefreshScheduler", "Stopped scheduler and cancelled in-flight probes.")
    }

    // MARK: - Sleep / Wake & Network Lifecycle

    /// Pauses scheduling and cancels all in-flight probes so lid-close never records bogus errors.
    public func willSleep() async {
        isSleeping = true
        cancelActiveTimer()
        pendingDebouncedRefresh = nil
        postSwitchDueAt.removeAll()
        cancelAllInFlightWorkLocally()
        await singleFlight.cancelAll()
        logger.info(category: "RefreshScheduler", "Entering sleep; paused timer and cancelled in-flight refreshes.")
    }

    /// Resumes after wake by scheduling a single debounced wakeup refresh batch.
    public func didWake() {
        isSleeping = false
        let now = clock.now()
        lastWakeAt = now
        guard isRunning else { return }
        guard isNetworkSatisfied else {
            cancelActiveTimer()
            logger.info(category: "RefreshScheduler", "Woke while offline; remaining disarmed.")
            return
        }
        scheduleDebouncedBatch(delay: configuration.wakeDebounceSeconds, reason: .wakeFromSleep, now: now)
        logger.info(category: "RefreshScheduler", "Woke from sleep; debounced refresh in \(configuration.wakeDebounceSeconds)s.")
    }

    /// Suspends periodic probes and cancels in-flight work when offline; schedules a debounced
    /// single-flight batch on recovery.
    public func handleNetworkSatisfactionChanged(_ isSatisfied: Bool) async {
        let wasSatisfied = isNetworkSatisfied
        isNetworkSatisfied = isSatisfied

        if !isSatisfied {
            cancelActiveTimer()
            pendingDebouncedRefresh = nil
            postSwitchDueAt.removeAll()
            cancelAllInFlightWorkLocally()
            await singleFlight.cancelAll()
            notifyStateWaiters()
            if wasSatisfied { logger.info(category: "RefreshScheduler", "Network unsatisfied; suspended periodic refreshes and cancelled in-flight probes.") }
            return
        }

        if isRunning && !isSleeping {
            if !wasSatisfied {
                let now = clock.now()
                let networkDeadline = now.addingTimeInterval(configuration.networkDebounceSeconds)
                let wakeFloor = lastWakeAt?.addingTimeInterval(configuration.wakeDebounceSeconds)
                let useWakeFloor = wakeFloor.map { $0 > networkDeadline } ?? false
                let targetDeadline = useWakeFloor ? (wakeFloor ?? networkDeadline) : networkDeadline
                let reason: RefreshTriggerReason = useWakeFloor ? .wakeFromSleep : .networkRestored
                let effectiveDelay = max(0.0, targetDeadline.timeIntervalSince(now))
                scheduleDebouncedBatch(delay: effectiveDelay, reason: reason, now: now)
                logger.info(category: "RefreshScheduler", "Network restored; debounced refresh in \(effectiveDelay)s.")
            } else if activeTimer == nil {
                rearmSingleTimer()
            }
        }
        notifyStateWaiters()
    }

    // MARK: - Manual & Post-Switch Triggers

    /// Explicit user refresh: resets backoff immediately and queues at most one trailing run if busy.
    public func manualRefresh(providers: Set<ProviderID> = Set(ProviderID.allCases)) async {
        let targets = prepareManualTargets(providers)
        guard !targets.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            for provider in targets {
                let operation = makeRefreshOperation(for: provider, reason: .manualUserRefresh)
                group.addTask { [singleFlight] in
                    _ = try? await singleFlight.runWithTrailingCoalesce(for: provider, operation: operation)
                }
            }
        }
    }

    /// Non-blocking variant of `manualRefresh(providers:)` using `SingleFlightCoordinator.triggerTrailing`.
    public func triggerManualRefresh(providers: Set<ProviderID> = Set(ProviderID.allCases)) async {
        let targets = prepareManualTargets(providers)
        for provider in targets {
            await singleFlight.triggerTrailing(for: provider, operation: makeRefreshOperation(for: provider, reason: .manualUserRefresh))
        }
    }

    /// Schedules a debounced post-switch verification probe for `provider` on the single timer.
    public func notifyAccountSwitched(provider: ProviderID) {
        consecutiveFailures[provider] = 0
        guard isRunning && !isSleeping && isNetworkSatisfied, configuration.enabledProviders.contains(provider) else { return }
        postSwitchDueAt[provider] = clock.now().addingTimeInterval(configuration.postSwitchDebounceSeconds)
        rearmSingleTimer()
    }

    // MARK: - Configuration & Inspection

    public func setEnabledProviders(_ providers: Set<ProviderID>) {
        configuration.enabledProviders = providers
        let now = clock.now()
        for provider in providers where nextPeriodicDueAt[provider] == nil {
            nextPeriodicDueAt[provider] = now.addingTimeInterval(currentRefreshInterval(for: provider))
        }
        nextPeriodicDueAt = nextPeriodicDueAt.filter { providers.contains($0.key) }
        postSwitchDueAt = postSwitchDueAt.filter { providers.contains($0.key) }
        rearmSingleTimer()
    }

    public func updateBaseInterval(_ intervalSeconds: TimeInterval, for provider: ProviderID) {
        let clamped = max(1.0, intervalSeconds)
        configuration.providerBaseIntervals[provider] = clamped
        guard isRunning && configuration.enabledProviders.contains(provider) && (consecutiveFailures[provider] ?? 0) == 0 else { return }
        let candidate = clock.now().addingTimeInterval(clamped)
        nextPeriodicDueAt[provider] = nextPeriodicDueAt[provider].map { min($0, candidate) } ?? candidate
        rearmSingleTimer()
    }

    public func consecutiveFailureCount(for provider: ProviderID) -> Int { consecutiveFailures[provider] ?? 0 }

    public func currentRefreshInterval(for provider: ProviderID) -> TimeInterval {
        let failures = consecutiveFailures[provider] ?? 0
        return failures > 0 ? configuration.backoffInterval(forConsecutiveFailures: failures) : configuration.baseInterval(for: provider)
    }

    public func isRefreshing(_ provider: ProviderID) async -> Bool { await singleFlight.isInFlight(for: provider) }

    public func hasPendingTrailingRefresh(for provider: ProviderID) async -> Bool { await singleFlight.hasPendingTrailing(for: provider) }

    public func snapshot() -> RefreshSchedulerSnapshot {
        RefreshSchedulerSnapshot(
            isRunning: isRunning,
            isSleeping: isSleeping,
            isNetworkSatisfied: isNetworkSatisfied,
            hasActiveTimer: activeTimer != nil,
            nextScheduledFireDate: nextScheduledFireDate,
            enabledProviders: configuration.enabledProviders,
            consecutiveFailures: consecutiveFailures,
            nextPeriodicDueDates: nextPeriodicDueAt,
            pendingDebouncedReason: pendingDebouncedRefresh?.reason,
            pendingDebouncedFireDate: pendingDebouncedRefresh?.deadline,
            processedTimerFireCount: processedTimerFireCount
        )
    }

    /// Suspends until all scheduler-dispatched refresh and token pre-expiry tasks have settled.
    public func waitUntilIdle() async {
        while true {
            let pending = Array(trackedTasks.values)
            let tokenTask = tokenPreExpiryTask
            if pending.isEmpty && tokenTask == nil { return }
            for task in pending { await task.value }
            if let tokenTask { await tokenTask.value }
        }
    }

    /// Suspends until `processedTimerFireCount >= targetCount` (or until `stop()`).
    public func waitForProcessedTimerFires(atLeast targetCount: Int) async {
        while processedTimerFireCount < targetCount && isRunning {
            await withCheckedContinuation { stateWaiters.append($0) }
        }
    }

    /// Suspends until `isNetworkSatisfied == expected` (or until `stop()`).
    public func waitForNetworkSatisfaction(_ expected: Bool) async {
        while isNetworkSatisfied != expected && isRunning {
            await withCheckedContinuation { stateWaiters.append($0) }
        }
    }

    // MARK: - Single-Timer & Debounce Machinery

    private var hasTokenPreExpiryCheckEnabled: Bool {
        onTokenPreExpiryCheck != nil && configuration.tokenPreExpiryCheckIntervalSeconds > 0
    }

    private func prepareManualTargets(_ providers: Set<ProviderID>) -> Set<ProviderID> {
        guard !hasStopped && !isSleeping else { return [] }
        let targets = providers.intersection(configuration.enabledProviders)
        guard !targets.isEmpty else { return [] }
        let now = clock.now()
        for provider in targets {
            consecutiveFailures[provider] = 0
            if isRunning {
                nextPeriodicDueAt[provider] = now.addingTimeInterval(configuration.baseInterval(for: provider))
            }
        }
        if isRunning {
            rearmSingleTimer()
        }
        return targets
    }

    private func scheduleDebouncedBatch(delay: TimeInterval, reason: RefreshTriggerReason, now: Date) {
        let proposed = now.addingTimeInterval(max(0.0, delay))
        if var existing = pendingDebouncedRefresh {
            existing.deadline = max(existing.deadline, proposed)
            if reason == .wakeFromSleep { existing.reason = .wakeFromSleep }
            pendingDebouncedRefresh = existing
        } else {
            pendingDebouncedRefresh = PendingDebouncedRefresh(deadline: proposed, reason: reason)
        }
        rearmSingleTimer()
    }

    private func cancelActiveTimer() {
        activeTimerGeneration &+= 1
        activeTimer?.cancel()
        activeTimer = nil
        nextScheduledFireDate = nil
    }

    private func rearmSingleTimer() {
        cancelActiveTimer()
        guard isRunning && !isSleeping && isNetworkSatisfied, let nextFire = computeEarliestDeadline() else { return }

        let delay = max(0.0, nextFire.deadline.timeIntervalSince(clock.now()))
        let minOverride: TimeInterval = nextFire.isWakeDebounce ? Self.wakeDebounceMinimumTolerance : 0.0
        let tolerance = configuration.effectiveTolerance(for: delay, minimumOverride: minOverride)
        let generation = activeTimerGeneration

        nextScheduledFireDate = nextFire.deadline
        activeTimer = clock.scheduleTimer(after: delay, toleranceSeconds: tolerance) { [weak self] in
            Task { [weak self] in await self?.handleTimerFired(generation: generation) }
        }
    }

    private func computeEarliestDeadline() -> (deadline: Date, isWakeDebounce: Bool)? {
        // Hold overdue sleep/offline periodic work until any active wake/network debounce settles.
        if let pending = pendingDebouncedRefresh {
            return (pending.deadline, pending.reason == .wakeFromSleep)
        }
        var earliest: Date?
        for provider in configuration.enabledProviders {
            if let dueAt = nextPeriodicDueAt[provider] { earliest = earliest.map { min($0, dueAt) } ?? dueAt }
            if let verifyAt = postSwitchDueAt[provider] { earliest = earliest.map { min($0, verifyAt) } ?? verifyAt }
        }
        if hasTokenPreExpiryCheckEnabled, let tokenCheckAt = nextTokenPreExpiryCheckAt {
            earliest = earliest.map { min($0, tokenCheckAt) } ?? tokenCheckAt
        }
        return earliest.map { ($0, false) }
    }

    private func handleTimerFired(generation: UInt64) {
        guard generation == activeTimerGeneration else { return }
        activeTimer = nil
        nextScheduledFireDate = nil

        guard isRunning && !isSleeping && isNetworkSatisfied else {
            processedTimerFireCount += 1
            notifyStateWaiters()
            return
        }

        let now = clock.now()
        var dispatched: Set<ProviderID> = []

        if let pending = pendingDebouncedRefresh, pending.deadline.timeIntervalSince(now) <= Self.deadlineEpsilon {
            pendingDebouncedRefresh = nil
            let targets = configuration.enabledProviders
            for provider in targets {
                postSwitchDueAt.removeValue(forKey: provider)
                nextPeriodicDueAt[provider] = now.addingTimeInterval(currentRefreshInterval(for: provider))
            }
            dispatched.formUnion(targets)
            dispatchSingleFlightBatch(providers: targets, reason: pending.reason)
        }

        var duePostSwitch: Set<ProviderID> = []
        for (provider, verifyAt) in postSwitchDueAt where verifyAt.timeIntervalSince(now) <= Self.deadlineEpsilon {
            postSwitchDueAt.removeValue(forKey: provider)
            if configuration.enabledProviders.contains(provider) && !dispatched.contains(provider) {
                duePostSwitch.insert(provider)
                nextPeriodicDueAt[provider] = now.addingTimeInterval(currentRefreshInterval(for: provider))
            }
        }
        if !duePostSwitch.isEmpty {
            dispatched.formUnion(duePostSwitch)
            dispatchSingleFlightBatch(providers: duePostSwitch, reason: .postSwitchVerify)
        }

        var duePeriodic: Set<ProviderID> = []
        for provider in configuration.enabledProviders where !dispatched.contains(provider) {
            if let dueAt = nextPeriodicDueAt[provider], dueAt.timeIntervalSince(now) <= Self.deadlineEpsilon {
                duePeriodic.insert(provider)
                nextPeriodicDueAt[provider] = now.addingTimeInterval(currentRefreshInterval(for: provider))
            }
        }
        if !duePeriodic.isEmpty { dispatchSingleFlightBatch(providers: duePeriodic, reason: .periodicTick) }

        if hasTokenPreExpiryCheckEnabled,
           nextTokenPreExpiryCheckAt.map({ $0.timeIntervalSince(now) <= Self.deadlineEpsilon }) ?? true
        {
            nextTokenPreExpiryCheckAt = now.addingTimeInterval(configuration.tokenPreExpiryCheckIntervalSeconds)
            dispatchTokenPreExpiryCheckIfIdle(now: now)
        }

        rearmSingleTimer()
        processedTimerFireCount += 1
        notifyStateWaiters()
    }

    // MARK: - Single-Flight Dispatch & Backoff Accounting

    private func dispatchSingleFlightBatch(providers: Set<ProviderID>, reason: RefreshTriggerReason) {
        for provider in providers {
            let operation = makeRefreshOperation(for: provider, reason: reason)
            spawnTrackedTask { [singleFlight] in _ = try? await singleFlight.run(for: provider, operation: operation) }
        }
    }

    private func makeRefreshOperation(for provider: ProviderID, reason: RefreshTriggerReason) -> @Sendable () async throws -> Void {
        let refreshHandler = self.refreshHandler
        let clock = self.clock
        return { [weak self] in
            if reason == .manualUserRefresh { await self?.resetBackoffForManualRun(for: provider) }
            do {
                try await refreshHandler(provider, reason, clock.now())
                await self?.recordRefreshSuccess(for: provider)
            } catch {
                await self?.recordRefreshFailure(for: provider, error: error, reason: reason)
                throw error
            }
        }
    }

    private func resetBackoffForManualRun(for provider: ProviderID) { consecutiveFailures[provider] = 0 }

    private func recordRefreshSuccess(for provider: ProviderID) {
        consecutiveFailures[provider] = 0
        guard isRunning && configuration.enabledProviders.contains(provider) else { return }
        nextPeriodicDueAt[provider] = clock.now().addingTimeInterval(configuration.baseInterval(for: provider))
        if !isSleeping && isNetworkSatisfied { rearmSingleTimer() }
    }

    private func recordRefreshFailure(for provider: ProviderID, error: any Error, reason: RefreshTriggerReason) {
        if error is CancellationError || Task.isCancelled || isSleeping || !isNetworkSatisfied || !isRunning { return }
        guard configuration.enabledProviders.contains(provider) else { return }

        let nextCount = (consecutiveFailures[provider] ?? 0) + 1
        consecutiveFailures[provider] = nextCount
        var delay = configuration.backoffInterval(forConsecutiveFailures: nextCount)
        if case let ProviderAdapterError.rateLimited(retryAfterSeconds?, _) = error,
           retryAfterSeconds.isFinite,
           retryAfterSeconds > 0
        {
            let maxRetryAfter = max(configuration.backoffMaxSeconds, Self.retryAfterHardMaxSeconds)
            delay = min(maxRetryAfter, max(delay, retryAfterSeconds))
        }

        nextPeriodicDueAt[provider] = clock.now().addingTimeInterval(delay)
        logger.warning(category: "RefreshScheduler", "Transient failure for \(provider.rawValue) (\(reason.rawValue), count=\(nextCount), backoff=\(Int(delay.rounded()))s).")
        if isNetworkSatisfied { rearmSingleTimer() }
    }

    // MARK: - Task Tracking & Waiters

    private func spawnTrackedTask(_ body: @escaping @Sendable () async -> Void) {
        nextTaskID &+= 1
        let id = nextTaskID
        trackedTasks[id] = Task { [weak self] in
            await body()
            await self?.finishTrackedTask(id: id)
        }
    }

    private func finishTrackedTask(id: UInt64) { trackedTasks.removeValue(forKey: id) }

    private func dispatchTokenPreExpiryCheckIfIdle(now: Date) {
        guard let handler = onTokenPreExpiryCheck, tokenPreExpiryTask == nil else { return }
        tokenPreExpiryTaskID &+= 1
        let id = tokenPreExpiryTaskID
        tokenPreExpiryTask = Task { [weak self] in
            await handler(now)
            await self?.finishTokenPreExpiryTask(id: id)
        }
    }

    private func finishTokenPreExpiryTask(id: UInt64) {
        if tokenPreExpiryTaskID == id { tokenPreExpiryTask = nil }
    }

    private func cancelAllInFlightWorkLocally() {
        tokenPreExpiryTaskID &+= 1
        tokenPreExpiryTask?.cancel()
        tokenPreExpiryTask = nil
        let running = trackedTasks
        trackedTasks.removeAll()
        for task in running.values { task.cancel() }
    }

    private func notifyStateWaiters() {
        guard !stateWaiters.isEmpty else { return }
        let waiters = stateWaiters
        stateWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}

// MARK: - User Idle Time Resolution

public enum UserIdleTimeResolver {
    public static func effectiveIdleSeconds(
        systemInputIdleSeconds: TimeInterval?,
        appInteractiveIdleSeconds: TimeInterval
    ) -> TimeInterval {
        let clampedAppIdle = appInteractiveIdleSeconds.isFinite
            ? max(0.0, appInteractiveIdleSeconds)
            : 0.0
        guard let rawSystemIdle = systemInputIdleSeconds,
              rawSystemIdle.isFinite,
              rawSystemIdle >= 0.0
        else {
            return clampedAppIdle
        }
        return min(rawSystemIdle, clampedAppIdle)
    }
}
