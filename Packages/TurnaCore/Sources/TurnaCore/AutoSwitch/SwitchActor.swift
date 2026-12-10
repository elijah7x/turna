import Foundation

// MARK: - Switch Value Types

public struct SwitchingProgress: Codable, Equatable, Hashable, Sendable {
    public let provider: ProviderID
    public let targetAccountID: AccountID
    public let previousAccountID: AccountID?
    public let generation: UInt64
    public let reason: SwitchReason
    public let startedAt: Date

    public init(
        provider: ProviderID, targetAccountID: AccountID, previousAccountID: AccountID?,
        generation: UInt64, reason: SwitchReason, startedAt: Date
    ) {
        self.provider = provider
        self.targetAccountID = targetAccountID
        self.previousAccountID = previousAccountID
        self.generation = generation
        self.reason = reason
        self.startedAt = startedAt
    }
}

public struct SwitchRollbackNotice: Codable, Equatable, Hashable, Sendable {
    public let provider: ProviderID
    public let failedTargetID: AccountID
    public let restoredAccountID: AccountID?
    public let generation: UInt64
    public let message: String
    public let occurredAt: Date

    public init(
        provider: ProviderID, failedTargetID: AccountID, restoredAccountID: AccountID?,
        generation: UInt64, message: String, occurredAt: Date
    ) {
        self.provider = provider
        self.failedTargetID = failedTargetID
        self.restoredAccountID = restoredAccountID
        self.generation = generation
        self.message = message
        self.occurredAt = occurredAt
    }
}

public struct SwitchCommitEvent: Codable, Equatable, Hashable, Sendable {
    public let provider: ProviderID
    public let previousAccountID: AccountID?
    public let activeAccountID: AccountID
    public let generation: UInt64
    public let reason: SwitchReason
    public let requiresDesktopRestartAdvisory: Bool
    public let committedAt: Date

    public init(
        provider: ProviderID, previousAccountID: AccountID?, activeAccountID: AccountID,
        generation: UInt64, reason: SwitchReason, requiresDesktopRestartAdvisory: Bool,
        committedAt: Date
    ) {
        self.provider = provider
        self.previousAccountID = previousAccountID
        self.activeAccountID = activeAccountID
        self.generation = generation
        self.reason = reason
        self.requiresDesktopRestartAdvisory = requiresDesktopRestartAdvisory
        self.committedAt = committedAt
    }
}

public struct OptimisticSwitchSnapshot: Equatable, Sendable {
    public let committedActiveAccountIDs: [ProviderID: AccountID]
    public let displayedActiveAccountIDs: [ProviderID: AccountID]
    public let switchingStates: [ProviderID: SwitchingProgress]
    public let rollbackNotices: [ProviderID: SwitchRollbackNotice]
    public let desktopRestartAdvisories: Set<ProviderID>
    public let latestCommitEvents: [ProviderID: SwitchCommitEvent]

    public init(
        committedActiveAccountIDs: [ProviderID: AccountID] = [:],
        displayedActiveAccountIDs: [ProviderID: AccountID] = [:],
        switchingStates: [ProviderID: SwitchingProgress] = [:],
        rollbackNotices: [ProviderID: SwitchRollbackNotice] = [:],
        desktopRestartAdvisories: Set<ProviderID> = [],
        latestCommitEvents: [ProviderID: SwitchCommitEvent] = [:]
    ) {
        self.committedActiveAccountIDs = committedActiveAccountIDs
        self.displayedActiveAccountIDs = displayedActiveAccountIDs
        self.switchingStates = switchingStates
        self.rollbackNotices = rollbackNotices
        self.desktopRestartAdvisories = desktopRestartAdvisories
        self.latestCommitEvents = latestCommitEvents
    }

    public func displayedActiveAccountID(for provider: ProviderID) -> AccountID? {
        displayedActiveAccountIDs[provider]
    }

    public func isSwitching(_ provider: ProviderID) -> Bool {
        switchingStates[provider] != nil
    }
}

public enum SwitchActorError: Error, LocalizedError, Equatable, Sendable {
    case adapterNotRegistered(ProviderID)
    case targetAccountNotFound(provider: ProviderID, accountID: AccountID)
    case targetAccountDisabled(provider: ProviderID, accountID: AccountID)
    case targetAccountQuarantined(provider: ProviderID, accountID: AccountID, reason: QuarantineReasonCode?)

    public var errorDescription: String? {
        switch self {
        case let .adapterNotRegistered(provider):
            return "No provider adapter registered for \(provider.displayName)."
        case let .targetAccountNotFound(provider, accountID):
            return "Account \(accountID.rawValue) was not found for \(provider.displayName)."
        case let .targetAccountDisabled(provider, accountID):
            return "Account \(accountID.rawValue) for \(provider.displayName) is disabled."
        case let .targetAccountQuarantined(provider, accountID, reason):
            if let reason {
                return "Account \(accountID.rawValue) for \(provider.displayName) is quarantined (\(reason.rawValue))."
            }
            return "Account \(accountID.rawValue) for \(provider.displayName) is quarantined."
        }
    }
}

public typealias PreSwitchPrepareHook = @Sendable (AccountProfile, Bool, Date) async throws -> AccountProfile

// MARK: - MainActor Optimistic Switch Coordinator

@MainActor
public final class OptimisticSwitchCoordinator {
    public private(set) var committedActiveAccountIDs: [ProviderID: AccountID]
    public private(set) var displayedActiveAccountIDs: [ProviderID: AccountID]
    public private(set) var switchingStates: [ProviderID: SwitchingProgress] = [:]
    public private(set) var rollbackNotices: [ProviderID: SwitchRollbackNotice] = [:]
    public private(set) var desktopRestartAdvisories: Set<ProviderID> = []
    public private(set) var latestCommitEvents: [ProviderID: SwitchCommitEvent] = [:]

    private let switchActor: SwitchActor
    private let clock: @Sendable () -> Date
    private var generations: [ProviderID: UInt64] = [:]
    private var observers: [(id: UUID, handler: @MainActor (OptimisticSwitchSnapshot) -> Void)] = []
    private var commitObservers: [(id: UUID, handler: @MainActor (SwitchCommitEvent) -> Void)] = []

    public init(
        switchActor: SwitchActor,
        initialActiveAccountIDs: [ProviderID: AccountID] = [:],
        clock: @escaping @Sendable () -> Date = Date.init
    ) {
        self.switchActor = switchActor
        self.committedActiveAccountIDs = initialActiveAccountIDs
        self.displayedActiveAccountIDs = initialActiveAccountIDs
        self.clock = clock
    }

    public var snapshot: OptimisticSwitchSnapshot {
        OptimisticSwitchSnapshot(
            committedActiveAccountIDs: committedActiveAccountIDs,
            displayedActiveAccountIDs: displayedActiveAccountIDs,
            switchingStates: switchingStates,
            rollbackNotices: rollbackNotices,
            desktopRestartAdvisories: desktopRestartAdvisories,
            latestCommitEvents: latestCommitEvents
        )
    }

    public var observerCount: Int { observers.count }
    public var commitObserverCount: Int { commitObservers.count }
    public func currentGeneration(for provider: ProviderID) -> UInt64 { generations[provider] ?? 0 }

    @discardableResult
    public func addObserver(
        emitImmediately: Bool = false,
        _ observer: @escaping @MainActor (OptimisticSwitchSnapshot) -> Void
    ) -> UUID {
        let token = UUID()
        observers.append((id: token, handler: observer))
        if emitImmediately { observer(snapshot) }
        return token
    }

    public func removeObserver(token: UUID) {
        observers.removeAll { $0.id == token }
    }

    @discardableResult
    public func addCommitObserver(_ observer: @escaping @MainActor (SwitchCommitEvent) -> Void) -> UUID {
        let token = UUID()
        commitObservers.append((id: token, handler: observer))
        return token
    }

    public func removeCommitObserver(token: UUID) {
        commitObservers.removeAll { $0.id == token }
    }

    /// Performs a synchronous `<1ms` optimistic UI state transition on `@MainActor`
    /// with zero disk, Keychain, or network I/O, then enqueues the serial transaction to `SwitchActor`.
    @discardableResult
    public func requestSwitch(
        provider: ProviderID,
        to targetID: AccountID,
        reason: SwitchReason
    ) -> UInt64 {
        let nextGeneration = (generations[provider] ?? 0) &+ 1
        generations[provider] = nextGeneration

        displayedActiveAccountIDs[provider] = targetID
        switchingStates[provider] = SwitchingProgress(
            provider: provider, targetAccountID: targetID,
            previousAccountID: committedActiveAccountIDs[provider],
            generation: nextGeneration, reason: reason, startedAt: clock()
        )
        rollbackNotices.removeValue(forKey: provider)
        notifyObservers()

        switchActor.submit(SwitchEnvelope(
            provider: provider, targetAccountID: targetID,
            generation: nextGeneration, reason: reason,
            coordinatorBox: WeakCoordinatorBox(self)
        ))
        return nextGeneration
    }

    public func synchronizeCommittedActiveAccountIDs(_ activeAccountIDs: [ProviderID: AccountID]) {
        committedActiveAccountIDs = activeAccountIDs
        for provider in ProviderID.allCases where switchingStates[provider] == nil {
            if let committedID = activeAccountIDs[provider] {
                displayedActiveAccountIDs[provider] = committedID
            } else {
                displayedActiveAccountIDs.removeValue(forKey: provider)
            }
        }
        notifyObservers()
    }

    public func clearRollbackNotice(for provider: ProviderID) {
        guard rollbackNotices.removeValue(forKey: provider) != nil else { return }
        notifyObservers()
    }

    public func clearDesktopRestartAdvisory(for provider: ProviderID) {
        guard desktopRestartAdvisories.remove(provider) != nil else { return }
        notifyObservers()
    }

    fileprivate func handleSwitchCommitted(_ event: SwitchCommitEvent) {
        committedActiveAccountIDs[event.provider] = event.activeAccountID

        let isLatestGeneration = generations[event.provider] == event.generation
        if isLatestGeneration {
            displayedActiveAccountIDs[event.provider] = event.activeAccountID
            switchingStates.removeValue(forKey: event.provider)
            rollbackNotices.removeValue(forKey: event.provider)
            if event.requiresDesktopRestartAdvisory {
                desktopRestartAdvisories.insert(event.provider)
            } else {
                desktopRestartAdvisories.remove(event.provider)
            }
            latestCommitEvents[event.provider] = event
        }

        notifyObservers()
        for entry in commitObservers { entry.handler(event) }
    }

    fileprivate func handleSwitchFailed(
        provider: ProviderID,
        failedTargetID: AccountID,
        generation: UInt64,
        message: String,
        occurredAt: Date
    ) {
        guard generations[provider] == generation else { return }

        let restoredAccountID = committedActiveAccountIDs[provider]
        if let restoredAccountID {
            displayedActiveAccountIDs[provider] = restoredAccountID
        } else {
            displayedActiveAccountIDs.removeValue(forKey: provider)
        }

        switchingStates.removeValue(forKey: provider)
        rollbackNotices[provider] = SwitchRollbackNotice(
            provider: provider, failedTargetID: failedTargetID,
            restoredAccountID: restoredAccountID, generation: generation,
            message: message, occurredAt: occurredAt
        )
        notifyObservers()
    }

    private func notifyObservers() {
        let currentSnapshot = snapshot
        for entry in observers { entry.handler(currentSnapshot) }
    }
}

// MARK: - Synchronous Generation-Folding Intake Mailbox

fileprivate final class WeakCoordinatorBox: @unchecked Sendable {
    private weak var storage: OptimisticSwitchCoordinator?
    @MainActor init(_ coordinator: OptimisticSwitchCoordinator?) { self.storage = coordinator }
    @MainActor var coordinator: OptimisticSwitchCoordinator? { storage }
}

fileprivate struct SwitchEnvelope: Sendable {
    let provider: ProviderID
    let targetAccountID: AccountID
    let generation: UInt64
    let reason: SwitchReason
    let coordinatorBox: WeakCoordinatorBox
}

fileprivate final class PendingSwitchMailbox: @unchecked Sendable {
    private struct ProviderSlot {
        var highestSeenGeneration: UInt64 = 0
        var pending: SwitchEnvelope?
        var isRunning = false
    }

    private struct DrainWaiter {
        let continuation: CheckedContinuation<Bool, Never>
        var timeoutTask: Task<Void, Never>?
    }

    private let lock = NSLock()
    private var slots: [ProviderID: ProviderSlot] = [:]
    private var drainWaiters: [UUID: DrainWaiter] = [:]

    /// Synchronously folds older queued requests for the same provider and returns
    /// whether the caller must launch a per-provider serial pump task.
    func enqueue(_ envelope: SwitchEnvelope) -> Bool {
        lock.withLock {
            var slot = slots[envelope.provider] ?? ProviderSlot()
            guard envelope.generation >= slot.highestSeenGeneration else { return false }
            slot.highestSeenGeneration = envelope.generation
            slot.pending = envelope
            let shouldSpawnPump = !slot.isRunning
            if shouldSpawnPump { slot.isRunning = true }
            slots[envelope.provider] = slot
            return shouldSpawnPump
        }
    }

    /// Pops the latest pending request for `provider`, or marks `provider` idle and
    /// resumes all `drainInFlight` waiters once every provider is idle.
    func dequeueNext(for provider: ProviderID) -> SwitchEnvelope? {
        let (nextEnvelope, completedWaiters): (SwitchEnvelope?, [DrainWaiter]) = lock.withLock {
            var slot = slots[provider] ?? ProviderSlot()
            if let pending = slot.pending {
                slot.pending = nil
                slots[provider] = slot
                return (pending, [])
            }

            slot.isRunning = false
            slots[provider] = slot

            guard !hasActiveWorkLocked() && !drainWaiters.isEmpty else { return (nil, []) }
            let waiters = Array(drainWaiters.values)
            drainWaiters.removeAll(keepingCapacity: false)
            return (nil, waiters)
        }

        for waiter in completedWaiters {
            waiter.timeoutTask?.cancel()
            waiter.continuation.resume(returning: true)
        }
        return nextEnvelope
    }

    func hasActiveWork() -> Bool { lock.withLock { hasActiveWorkLocked() } }

    func registerDrainWaiter(id: UUID, continuation: CheckedContinuation<Bool, Never>) -> Bool {
        lock.withLock {
            guard hasActiveWorkLocked() else { return false }
            drainWaiters[id] = DrainWaiter(continuation: continuation, timeoutTask: nil)
            return true
        }
    }

    func attachTimeoutTask(_ task: Task<Void, Never>, for id: UUID) {
        let shouldCancel = lock.withLock { () -> Bool in
            guard var waiter = drainWaiters[id] else { return true }
            waiter.timeoutTask = task
            drainWaiters[id] = waiter
            return false
        }
        if shouldCancel { task.cancel() }
    }

    func removeDrainWaiter(id: UUID) -> CheckedContinuation<Bool, Never>? {
        lock.withLock { drainWaiters.removeValue(forKey: id)?.continuation }
    }

    private func hasActiveWorkLocked() -> Bool {
        slots.values.contains { $0.isRunning || $0.pending != nil }
    }
}

fileprivate final class RollbackAccountsCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var preMutationByID: [AccountID: AccountProfile] = [:]
    private var insertedDetectedIDs: Set<AccountID> = []

    func record(preMutationByID: [AccountID: AccountProfile], insertedDetectedIDs: Set<AccountID>) {
        lock.withLock {
            self.preMutationByID = preMutationByID
            self.insertedDetectedIDs = insertedDetectedIDs
        }
    }

    func snapshot() -> (preMutationByID: [AccountID: AccountProfile], insertedDetectedIDs: Set<AccountID>) {
        lock.withLock { (preMutationByID, insertedDetectedIDs) }
    }
}

// MARK: - Background Serial SwitchActor

public actor SwitchActor {
    private static let logCategory = "SwitchActor"

    private let adapters: [ProviderID: any ManagedProviderAdapter]
    private let stateStore: TurnaStateStore
    private let logger: TurnaLogger
    private let clock: @Sendable () -> Date
    private let preSwitchPrepare: PreSwitchPrepareHook?
    private let mailbox = PendingSwitchMailbox()

    public init(
        adapters: [ProviderID: any ManagedProviderAdapter],
        stateStore: TurnaStateStore,
        logger: TurnaLogger = .shared,
        clock: @escaping @Sendable () -> Date = Date.init,
        preSwitchPrepare: PreSwitchPrepareHook? = nil
    ) {
        self.adapters = adapters
        self.stateStore = stateStore
        self.logger = logger
        self.clock = clock
        self.preSwitchPrepare = preSwitchPrepare
    }

    nonisolated fileprivate func submit(_ envelope: SwitchEnvelope) {
        if mailbox.enqueue(envelope) {
            Task(priority: .userInitiated) {
                await self.pump(provider: envelope.provider)
            }
        }
    }

    /// Waits for all in-flight and queued switch transactions across all providers to
    /// settle (including `@MainActor` commit/rollback notifications) or until `timeoutSeconds` elapses.
    @discardableResult
    public func drainInFlight(timeoutSeconds: TimeInterval = 3.0) async -> Bool {
        if !mailbox.hasActiveWork() { return true }
        let clampedSeconds = min(max(0.0, timeoutSeconds), 86_400.0)
        if clampedSeconds == 0.0 { return !mailbox.hasActiveWork() }

        let waiterID = UUID()
        let timeoutNanoseconds = UInt64((clampedSeconds * 1_000_000_000.0).rounded())

        return await withCheckedContinuation { continuation in
            guard mailbox.registerDrainWaiter(id: waiterID, continuation: continuation) else {
                continuation.resume(returning: true)
                return
            }

            let timeoutTask = Task { [mailbox] in
                do { try await Task.sleep(nanoseconds: timeoutNanoseconds) } catch { return }
                if let timedOutContinuation = mailbox.removeDrainWaiter(id: waiterID) {
                    timedOutContinuation.resume(returning: false)
                }
            }
            mailbox.attachTimeoutTask(timeoutTask, for: waiterID)
        }
    }

    private func pump(provider: ProviderID) async {
        while let envelope = mailbox.dequeueNext(for: provider) {
            await process(envelope)
        }
    }

    private func process(_ envelope: SwitchEnvelope) async {
        logger.debug(category: Self.logCategory, "Starting switch for \(envelope.provider.rawValue) to \(envelope.targetAccountID.rawValue) (gen=\(envelope.generation), reason=\(envelope.reason.rawValue)).")

        do {
            let commitEvent = try await executeSwitchTransaction(envelope)
            logger.info(category: Self.logCategory, "Committed switch for \(envelope.provider.rawValue) to \(envelope.targetAccountID.rawValue) (gen=\(envelope.generation), reason=\(envelope.reason.rawValue)).")
            await MainActor.run {
                envelope.coordinatorBox.coordinator?.handleSwitchCommitted(commitEvent)
            }
        } catch {
            let occurredAt = clock()
            let rawMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            let redactedMessage = LogRedactor.redact(rawMessage)
            logger.error(category: Self.logCategory, "Switch failed for \(envelope.provider.rawValue) target \(envelope.targetAccountID.rawValue) (gen=\(envelope.generation)): \(redactedMessage)")
            await MainActor.run {
                envelope.coordinatorBox.coordinator?.handleSwitchFailed(
                    provider: envelope.provider, failedTargetID: envelope.targetAccountID,
                    generation: envelope.generation, message: redactedMessage, occurredAt: occurredAt
                )
            }
        }
    }

    private func executeSwitchTransaction(_ envelope: SwitchEnvelope) async throws -> SwitchCommitEvent {
        guard let adapter = adapters[envelope.provider] else {
            throw SwitchActorError.adapterNotRegistered(envelope.provider)
        }

        let accountsDocument = try await stateStore.loadAccounts()
        let stateDocument = try await stateStore.loadState()
        let now = clock()
        let previousActiveID = stateDocument.activeAccountIDs[envelope.provider]

        guard let originalTarget = accountsDocument.accounts.first(where: { $0.id == envelope.targetAccountID }) else {
            throw SwitchActorError.targetAccountNotFound(provider: envelope.provider, accountID: envelope.targetAccountID)
        }
        guard originalTarget.provider == envelope.provider else {
            throw ProviderAdapterError.mismatchedProvider(expected: envelope.provider, actual: originalTarget.provider)
        }
        guard originalTarget.isEnabled && originalTarget.health != .disabled else {
            throw SwitchActorError.targetAccountDisabled(provider: envelope.provider, accountID: originalTarget.id)
        }
        guard !originalTarget.isQuarantined(at: now) else {
            throw SwitchActorError.targetAccountQuarantined(
                provider: envelope.provider,
                accountID: originalTarget.id,
                reason: originalTarget.quarantine?.reasonCode
            )
        }

        let preparedTarget: AccountProfile
        if let preSwitchPrepare {
            do {
                preparedTarget = try await preSwitchPrepare(originalTarget, previousActiveID == originalTarget.id, now)
            } catch let adapterError as ProviderAdapterError {
                if case let .quarantinable(reason, message) = adapterError {
                    let quarantinedAt = clock()
                    let redactedMessage = LogRedactor.redact(message)
                    do {
                        _ = try await stateStore.updateAccounts(now: quarantinedAt) { document in
                            if let idx = document.accounts.firstIndex(where: { $0.id == originalTarget.id }) {
                                document.accounts[idx].health = .quarantined
                                document.accounts[idx].quarantine = QuarantineInfo(
                                    reasonCode: reason,
                                    message: redactedMessage,
                                    quarantinedAt: quarantinedAt
                                )
                                document.accounts[idx].quarantinedUntil = nil
                                document.accounts[idx].updatedAt = quarantinedAt
                            }
                        }
                    } catch {
                        logger.error(
                            category: Self.logCategory,
                            "Failed to persist quarantine state for \(envelope.provider.rawValue) account \(originalTarget.id.rawValue): \(error.localizedDescription)"
                        )
                    }
                }
                throw adapterError
            }
        } else {
            preparedTarget = originalTarget
        }

        guard preparedTarget.isEnabled && preparedTarget.health != .disabled else {
            throw SwitchActorError.targetAccountDisabled(provider: envelope.provider, accountID: preparedTarget.id)
        }
        if preparedTarget.isQuarantined(at: now) {
            if preparedTarget != originalTarget {
                let quarantinedTarget = preparedTarget
                _ = try? await stateStore.updateAccounts(now: clock()) { document in
                    if let idx = document.accounts.firstIndex(where: { $0.id == quarantinedTarget.id }) {
                        document.accounts[idx] = quarantinedTarget
                    }
                }
            }
            throw SwitchActorError.targetAccountQuarantined(
                provider: envelope.provider,
                accountID: preparedTarget.id,
                reason: preparedTarget.quarantine?.reasonCode
            )
        }

        var knownProviderAccounts = accountsDocument.accounts.filter { $0.provider == envelope.provider }
        if let idx = knownProviderAccounts.firstIndex(where: { $0.id == preparedTarget.id }) {
            knownProviderAccounts[idx] = preparedTarget
        }

        let previousProviderAccounts = try await stateStore.loadAccounts().accounts.filter { $0.provider == envelope.provider }

        let switchResult = try await adapter.performAtomicSwitch(
            to: preparedTarget, knownAccounts: knownProviderAccounts, now: now
        )

        let committedAt = clock()
        let preparedChanged = preparedTarget != originalTarget
        var didMutateAccountsStore = false
        let rollbackCapture = RollbackAccountsCapture()
        var touchedIDs: Set<AccountID> = [envelope.targetAccountID]
        if let previousActiveID {
            touchedIDs.insert(previousActiveID)
        }
        for updated in switchResult.updatedAccounts {
            touchedIDs.insert(updated.id)
        }
        let frozenTouchedIDs = touchedIDs
        let detectedAccounts = switchResult.newlyDetectedAccounts

        do {
            _ = try await stateStore.updateAccounts(now: committedAt) { document in
                var capturedByID: [AccountID: AccountProfile] = [:]
                for account in document.accounts where frozenTouchedIDs.contains(account.id) {
                    capturedByID[account.id] = account
                }
                var insertedIDs: Set<AccountID> = []
                for detected in detectedAccounts {
                    if let existing = document.accounts.first(where: {
                        $0.id == detected.id || $0.deduplicationKey == detected.deduplicationKey
                    }) {
                        capturedByID[detected.id] = existing
                    } else {
                        insertedIDs.insert(detected.id)
                    }
                }
                rollbackCapture.record(preMutationByID: capturedByID, insertedDetectedIDs: insertedIDs)

                Self.mergeAccounts(
                    into: &document.accounts, preparedTarget: preparedChanged ? preparedTarget : nil,
                    updatedAccounts: switchResult.updatedAccounts, newlyDetectedAccounts: switchResult.newlyDetectedAccounts,
                    activeTargetID: envelope.targetAccountID, previousActiveID: previousActiveID,
                    reason: envelope.reason, committedAt: committedAt
                )
            }
            didMutateAccountsStore = true

            _ = try await stateStore.updateState(now: committedAt) { document in
                let effectivePreviousID = document.activeAccountIDs[envelope.provider] ?? previousActiveID
                document.activeAccountIDs[envelope.provider] = envelope.targetAccountID
                document.lastSwitchTimestamps[envelope.provider] = committedAt

                if !switchResult.liveFileFingerprints.isEmpty {
                    var merged = document.liveFileFingerprints[envelope.provider] ?? [:]
                    for (key, fp) in switchResult.liveFileFingerprints { merged[key] = fp }
                    document.liveFileFingerprints[envelope.provider] = merged
                }

                document.noReturnRecords.removeValue(forKey: envelope.targetAccountID)
                if envelope.reason != .manual, let outgoingID = effectivePreviousID, outgoingID != envelope.targetAccountID {
                    document.noReturnRecords[outgoingID] = Self.makeNoReturnRecord(
                        snapshot: document.snapshots[outgoingID], reason: envelope.reason, switchedOutAt: committedAt
                    )
                }
            }
        } catch {
            var rollbackErrors: [String] = []

            if didMutateAccountsStore {
                let (preMutationByID, insertedDetectedIDs) = rollbackCapture.snapshot()
                do {
                    _ = try await stateStore.updateAccounts(now: committedAt) { document in
                        if !insertedDetectedIDs.isEmpty {
                            document.accounts.removeAll { insertedDetectedIDs.contains($0.id) }
                        }
                        for (accountID, previousProfile) in preMutationByID {
                            if let idx = document.accounts.firstIndex(where: { $0.id == accountID }) {
                                document.accounts[idx] = previousProfile
                            }
                        }
                    }
                } catch let accountsRollbackError {
                    rollbackErrors.append("accounts restore failed: \(accountsRollbackError.localizedDescription)")
                }
            }

            if let rollbackLiveState = switchResult.rollbackLiveState {
                do {
                    try await rollbackLiveState()
                } catch let liveRollbackError {
                    rollbackErrors.append("live state rollback failed: \(liveRollbackError.localizedDescription)")
                }
            } else if let previousActiveID,
                      previousActiveID != envelope.targetAccountID,
                      let previousAccount = previousProviderAccounts.first(where: { $0.id == previousActiveID })
            {
                do {
                    _ = try await adapter.performAtomicSwitch(
                        to: previousAccount,
                        knownAccounts: previousProviderAccounts,
                        now: committedAt
                    )
                } catch let fallbackRollbackError {
                    rollbackErrors.append("fallback live switch revert failed: \(fallbackRollbackError.localizedDescription)")
                }
            }

            if !rollbackErrors.isEmpty {
                let primaryMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                throw ProviderAdapterError.switchTransactionFailed(
                    step: "state_persistence",
                    rolledBack: false,
                    message: "\(primaryMessage); rollback error: \(rollbackErrors.joined(separator: "; "))"
                )
            }
            throw error
        }

        return SwitchCommitEvent(
            provider: envelope.provider, previousAccountID: previousActiveID,
            activeAccountID: envelope.targetAccountID, generation: envelope.generation,
            reason: envelope.reason, requiresDesktopRestartAdvisory: switchResult.requiresDesktopRestartAdvisory,
            committedAt: committedAt
        )
    }

    private static func mergeAccounts(
        into accounts: inout [AccountProfile],
        preparedTarget: AccountProfile?,
        updatedAccounts: [AccountProfile],
        newlyDetectedAccounts: [AccountProfile],
        activeTargetID: AccountID,
        previousActiveID: AccountID?,
        reason: SwitchReason,
        committedAt: Date
    ) {
        if let preparedTarget { upsertAccount(preparedTarget, into: &accounts) }
        for updated in updatedAccounts { upsertAccount(updated, into: &accounts) }
        for detected in newlyDetectedAccounts {
            if let idx = accounts.firstIndex(where: {
                $0.id == detected.id || $0.deduplicationKey == detected.deduplicationKey
            }) {
                accounts[idx] = detected
            } else {
                accounts.append(detected)
            }
        }

        if let outgoingID = previousActiveID,
           outgoingID != activeTargetID,
           let outgoingIndex = accounts.firstIndex(where: { $0.id == outgoingID })
        {
            if accounts[outgoingIndex].health == .active { accounts[outgoingIndex].health = .ready }
            if reason != .manual { accounts[outgoingIndex].lastSwitchedOutAt = committedAt }
            accounts[outgoingIndex].updatedAt = committedAt
        }

        if let targetIndex = accounts.firstIndex(where: { $0.id == activeTargetID }) {
            accounts[targetIndex].health = .active
            accounts[targetIndex].updatedAt = committedAt
        }
    }

    private static func upsertAccount(_ profile: AccountProfile, into accounts: inout [AccountProfile]) {
        if let idx = accounts.firstIndex(where: { $0.id == profile.id }) {
            accounts[idx] = profile
        } else {
            accounts.append(profile)
        }
    }

    private static func makeNoReturnRecord(snapshot: QuotaSnapshot?, reason: SwitchReason, switchedOutAt: Date) -> NoReturnRecord {
        guard let snapshot else {
            return NoReturnRecord(switchedOutAt: switchedOutAt, switchedOutUsedFraction: reason == .accountExhausted ? 1.0 : 0.0)
        }
        let usedFraction = min(max(1.0 - snapshot.effectiveRemainingFraction, 0.0), 1.0)
        let resetsAt: Date?
        if let secondary = snapshot.secondaryWindow,
           secondary.remainingFraction < snapshot.primaryWindow.remainingFraction
        {
            resetsAt = secondary.resetsAt ?? snapshot.primaryWindow.resetsAt
        } else {
            resetsAt = snapshot.primaryWindow.resetsAt
        }
        return NoReturnRecord(switchedOutAt: switchedOutAt, switchedOutUsedFraction: usedFraction, previousResetsAt: resetsAt)
    }
}
