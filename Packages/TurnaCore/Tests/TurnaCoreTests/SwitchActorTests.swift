import Foundation
import Testing
import TurnaCore

// MARK: - Deterministic Concurrency Test Doubles

private enum SyntheticSwitchFailure: Error, Sendable { case injectedStateJSONWriteFailure }

/// Arms the injected `state.json` commit-write failure AFTER seeding, so only the switch transaction's
/// `updateState` fails while `accounts.json` writes (seed, commit, rollback) keep succeeding.
private final class StateWriteFailureSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false

    func arm() { lock.withLock { armed = true } }
    func isArmed() -> Bool { lock.withLock { armed } }
}

private actor SwitchGate {
    private var entered = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func arriveAndWait() async {
        entered = true
        let waiters = enteredWaiters
        enteredWaiters.removeAll()
        for waiter in waiters { waiter.resume() }

        guard !released else { return }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { continuation in
            enteredWaiters.append(continuation)
        }
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
}

private actor CommitSignal {
    private var event: SwitchCommitEvent?
    private var waiters: [CheckedContinuation<SwitchCommitEvent, Never>] = []

    func fire(_ event: SwitchCommitEvent) {
        self.event = event
        let current = waiters
        waiters.removeAll()
        for waiter in current { waiter.resume(returning: event) }
    }

    func wait() async -> SwitchCommitEvent {
        if let event { return event }
        return await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}

private actor PrepareRecorder {
    struct Call: Equatable, Sendable {
        let accountID: AccountID
        let isActive: Bool
        let now: Date
    }

    private(set) var calls: [Call] = []
    func record(accountID: AccountID, isActive: Bool, now: Date) {
        calls.append(Call(accountID: accountID, isActive: isActive, now: now))
    }
}

@MainActor
private final class MainActorBox<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}

private actor MockManagedAdapter: ManagedProviderAdapter {
    nonisolated let providerID: ProviderID

    private var gatesByTarget: [AccountID: SwitchGate]
    private var errorsByTarget: [AccountID: ProviderAdapterError]
    private var resultsByTarget: [AccountID: ProviderSwitchResult]
    private var sideEffectsByTarget: [AccountID: @Sendable (AccountProfile) async throws -> Void] = [:]

    private(set) var executedTargetIDs: [AccountID] = []
    private(set) var receivedTargets: [AccountProfile] = []
    private(set) var completedCount = 0

    init(
        providerID: ProviderID,
        gatesByTarget: [AccountID: SwitchGate] = [:],
        errorsByTarget: [AccountID: ProviderAdapterError] = [:],
        resultsByTarget: [AccountID: ProviderSwitchResult] = [:]
    ) {
        self.providerID = providerID
        self.gatesByTarget = gatesByTarget
        self.errorsByTarget = errorsByTarget
        self.resultsByTarget = resultsByTarget
    }

    /// Runs `sideEffect` while `performAtomicSwitch` for `accountID` is in flight (i.e. INSIDE the switch
    /// transaction, after it snapshotted the provider's accounts and before it commits) - used to simulate
    /// other writers touching the state store concurrently.
    func setSwitchSideEffect(
        for accountID: AccountID,
        _ sideEffect: @escaping @Sendable (AccountProfile) async throws -> Void
    ) {
        sideEffectsByTarget[accountID] = sideEffect
    }

    func fetchQuota(for account: AccountProfile) async throws -> QuotaSnapshot {
        throw ProviderAdapterError.unsupportedOperation("fetchQuota unused in SwitchActorTests")
    }

    func refreshCredentialsIfNeeded(
        for account: AccountProfile, isActive: Bool, force: Bool, now: Date
    ) async throws -> AccountProfile {
        account
    }

    func performAtomicSwitch(
        to targetAccount: AccountProfile, knownAccounts: [AccountProfile], now: Date
    ) async throws -> ProviderSwitchResult {
        executedTargetIDs.append(targetAccount.id)
        receivedTargets.append(targetAccount)

        if let gate = gatesByTarget[targetAccount.id] { await gate.arriveAndWait() }
        if let error = errorsByTarget[targetAccount.id] { throw error }
        if let sideEffect = sideEffectsByTarget[targetAccount.id] { try await sideEffect(targetAccount) }

        completedCount += 1
        return resultsByTarget[targetAccount.id] ?? ProviderSwitchResult()
    }

    func observeExternalLiveState(
        expectedActive: AccountProfile?, knownAccounts: [AccountProfile],
        recordedFingerprints: [String: FileFingerprint], now: Date
    ) async throws -> ExternalLiveStateObservation {
        .unchanged
    }
}

// MARK: - Test Harness

private struct SandboxHarness {
    let rootURL: URL
    let stateStore: TurnaStateStore
    let logger: TurnaLogger
    let baseTime: Date

    init(
        baseTime: Date = Date(timeIntervalSince1970: 1_800_000_000),
        fileStore: AtomicFileStore = AtomicFileStore()
    ) throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("turna-switch-actor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        self.rootURL = rootURL
        self.stateStore = TurnaStateStore(paths: .sandbox(rootDirectory: rootURL), fileStore: fileStore)
        self.logger = TurnaLogger(logFileURL: nil)
        self.baseTime = baseTime
    }

    func seed(
        accounts: [AccountProfile],
        active: [ProviderID: AccountID],
        snapshots: [AccountID: QuotaSnapshot] = [:]
    ) async throws {
        try await stateStore.saveAccounts(AccountsDocument(accounts: accounts, updatedAt: baseTime))
        try await stateStore.saveState(StateDocument(activeAccountIDs: active, snapshots: snapshots, updatedAt: baseTime))
    }

    @MainActor
    func makePair(
        adapters: [ProviderID: any ManagedProviderAdapter],
        initialActive: [ProviderID: AccountID],
        preSwitchPrepare: PreSwitchPrepareHook? = nil
    ) -> (SwitchActor, OptimisticSwitchCoordinator) {
        let fixedNow = baseTime
        let actor = SwitchActor(
            adapters: adapters, stateStore: stateStore, logger: logger,
            clock: { fixedNow }, preSwitchPrepare: preSwitchPrepare
        )
        let coordinator = OptimisticSwitchCoordinator(
            switchActor: actor, initialActiveAccountIDs: initialActive, clock: { fixedNow }
        )
        return (actor, coordinator)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

private func makeAccount(
    _ id: String,
    provider: ProviderID = .claude,
    health: AccountHealth = .ready,
    tokenExpiresAt: Date? = nil
) -> AccountProfile {
    AccountProfile(id: AccountID(id), provider: provider, label: id, health: health, tokenExpiresAt: tokenExpiresAt)
}

// MARK: - SwitchActor & OptimisticSwitchCoordinator Tests

@Suite("SwitchActor and OptimisticSwitchCoordinator")
struct SwitchActorTests {
    @Test("Optimistic switch updates MainActor synchronously before slow adapter finishes")
    @MainActor
    func optimisticSwitchUpdatesMainActorBeforeSlowAdapter() async throws {
        let harness = try SandboxHarness()
        defer { harness.cleanup() }

        let accountA = makeAccount("claude-a", health: .active)
        let accountB = makeAccount("claude-b")
        try await harness.seed(accounts: [accountA, accountB], active: [.claude: accountA.id])

        let gateB = SwitchGate()
        let adapter = MockManagedAdapter(providerID: .claude, gatesByTarget: [accountB.id: gateB])
        let (switchActor, coordinator) = harness.makePair(
            adapters: [.claude: adapter], initialActive: [.claude: accountA.id]
        )

        let observed = MainActorBox<[OptimisticSwitchSnapshot]>([])
        let token = coordinator.addObserver { observed.value.append($0) }
        defer { coordinator.removeObserver(token: token) }

        let start = ContinuousClock.now
        let gen = coordinator.requestSwitch(provider: .claude, to: accountB.id, reason: .manual)
        let elapsed = start.duration(to: .now)

        // Synchronous optimistic update happens immediately with zero I/O blocking.
        #expect(gen == 1)
        #expect(elapsed < .milliseconds(50))
        #expect(coordinator.displayedActiveAccountIDs[.claude] == accountB.id)
        #expect(coordinator.committedActiveAccountIDs[.claude] == accountA.id)
        #expect(coordinator.switchingStates[.claude] == SwitchingProgress(
            provider: .claude, targetAccountID: accountB.id, previousAccountID: accountA.id,
            generation: 1, reason: .manual, startedAt: harness.baseTime
        ))
        #expect(observed.value.count == 1)
        #expect(observed.value.first?.displayedActiveAccountID(for: .claude) == accountB.id)
        #expect(observed.value.first?.isSwitching(.claude) == true)

        await gateB.waitUntilEntered()
        #expect(await adapter.completedCount == 0)
        #expect(coordinator.committedActiveAccountIDs[.claude] == accountA.id)

        await gateB.release()
        #expect(await switchActor.drainInFlight(timeoutSeconds: 2.0))

        #expect(coordinator.committedActiveAccountIDs[.claude] == accountB.id)
        #expect(coordinator.displayedActiveAccountIDs[.claude] == accountB.id)
        #expect(coordinator.switchingStates[.claude] == nil)
        #expect(coordinator.latestCommitEvents[.claude]?.activeAccountID == accountB.id)
        #expect(coordinator.latestCommitEvents[.claude]?.previousAccountID == accountA.id)

        let persistedState = try await harness.stateStore.loadState()
        #expect(persistedState.activeAccountIDs[.claude] == accountB.id)
        #expect(persistedState.lastSwitchTimestamps[.claude] == harness.baseTime)
    }

    @Test("Rapid multi-click A -> B -> C -> D while A->B is in-flight skips C and lands on D")
    @MainActor
    func rapidMultiClickGenerationFoldingSkipsIntermediateTarget() async throws {
        let harness = try SandboxHarness()
        defer { harness.cleanup() }

        let a = makeAccount("acct-a", health: .active)
        let b = makeAccount("acct-b")
        let c = makeAccount("acct-c")
        let d = makeAccount("acct-d")
        try await harness.seed(accounts: [a, b, c, d], active: [.claude: a.id])

        let gateB = SwitchGate()
        let adapter = MockManagedAdapter(providerID: .claude, gatesByTarget: [b.id: gateB])
        let (switchActor, coordinator) = harness.makePair(
            adapters: [.claude: adapter], initialActive: [.claude: a.id]
        )

        let g1 = coordinator.requestSwitch(provider: .claude, to: b.id, reason: .manual)
        await gateB.waitUntilEntered()

        // Rapidly click C then D while A->B is in-flight.
        let g2 = coordinator.requestSwitch(provider: .claude, to: c.id, reason: .manual)
        let g3 = coordinator.requestSwitch(provider: .claude, to: d.id, reason: .manual)

        #expect(g1 == 1)
        #expect(g2 == 2)
        #expect(g3 == 3)
        #expect(coordinator.displayedActiveAccountIDs[.claude] == d.id)
        #expect(coordinator.switchingStates[.claude]?.targetAccountID == d.id)
        #expect(coordinator.switchingStates[.claude]?.generation == 3)

        await gateB.release()
        #expect(await switchActor.drainInFlight(timeoutSeconds: 2.0))

        // Intermediate target C was folded away; only B (already in-flight) and D executed.
        let executed = await adapter.executedTargetIDs
        #expect(executed == [b.id, d.id])
        #expect(!executed.contains(c.id))

        #expect(coordinator.committedActiveAccountIDs[.claude] == d.id)
        #expect(coordinator.displayedActiveAccountIDs[.claude] == d.id)
        #expect(coordinator.switchingStates[.claude] == nil)
        #expect(coordinator.latestCommitEvents[.claude]?.generation == 3)

        let persistedState = try await harness.stateStore.loadState()
        #expect(persistedState.activeAccountIDs[.claude] == d.id)

        let persistedAccounts = try await harness.stateStore.loadAccounts().accounts
        #expect(persistedAccounts.first(where: { $0.id == d.id })?.health == .active)
        #expect(persistedAccounts.first(where: { $0.id == a.id })?.health == .ready)
    }

    @Test("Failure injection rolls back displayedActiveAccountIDs and publishes redacted notice")
    @MainActor
    func failureInjectionRollsBackAndPublishesRedactedNotice() async throws {
        let harness = try SandboxHarness()
        defer { harness.cleanup() }

        let a = makeAccount("acct-a", health: .active)
        let b = makeAccount("acct-b")
        let c = makeAccount("acct-c")
        try await harness.seed(accounts: [a, b, c], active: [.claude: a.id])

        let injectedError = ProviderAdapterError.switchTransactionFailed(
            step: "keychain", rolledBack: true,
            message: "Keychain rejected token sk-ant-oat01-secret999 for alice@example.com"
        )
        let adapter = MockManagedAdapter(providerID: .claude, errorsByTarget: [b.id: injectedError])
        let (switchActor, coordinator) = harness.makePair(
            adapters: [.claude: adapter], initialActive: [.claude: a.id]
        )

        let gen1 = coordinator.requestSwitch(provider: .claude, to: b.id, reason: .manual)
        #expect(coordinator.displayedActiveAccountIDs[.claude] == b.id)

        #expect(await switchActor.drainInFlight(timeoutSeconds: 2.0))
        #expect(coordinator.committedActiveAccountIDs[.claude] == a.id)
        #expect(coordinator.displayedActiveAccountIDs[.claude] == a.id)
        #expect(coordinator.switchingStates[.claude] == nil)

        let notice = try #require(coordinator.rollbackNotices[.claude])
        #expect(notice.failedTargetID == b.id)
        #expect(notice.restoredAccountID == a.id)
        #expect(notice.generation == gen1)
        #expect(!notice.message.contains("sk-ant-oat01-secret999"))
        #expect(!notice.message.contains("alice@example.com"))

        let entries = await harness.logger.recentEntries()
        #expect(entries.contains { $0.level == .error && !$0.message.contains("sk-ant-oat01-secret999") })

        let persistedState = try await harness.stateStore.loadState()
        #expect(persistedState.activeAccountIDs[.claude] == a.id)

        // Starting a new switch synchronously clears the stale rollback notice.
        _ = coordinator.requestSwitch(provider: .claude, to: c.id, reason: .manual)
        #expect(coordinator.rollbackNotices[.claude] == nil)
        await switchActor.drainInFlight(timeoutSeconds: 2.0)
        #expect(coordinator.committedActiveAccountIDs[.claude] == c.id)
    }

    @Test("Pre-switch prepare, metadata merge, desktop advisory, and NoReturnRecord semantics")
    @MainActor
    func autoSwitchMergesMetadataAndWritesNoReturnRecord() async throws {
        let harness = try SandboxHarness()
        defer { harness.cleanup() }

        let resetAt = harness.baseTime.addingTimeInterval(3600)
        let a = makeAccount("codex-a", provider: .codex, health: .active)
        let b = makeAccount("codex-b", provider: .codex, tokenExpiresAt: harness.baseTime.addingTimeInterval(120))
        let detected = makeAccount("codex-detected", provider: .codex)
        let snapshotA = QuotaSnapshot(
            accountID: a.id, provider: .codex, fetchedAt: harness.baseTime,
            primaryWindow: QuotaWindow(utilization: 0.92, resetsAt: resetAt)
        )
        try await harness.seed(accounts: [a, b], active: [.codex: a.id], snapshots: [a.id: snapshotA])

        let fingerprint = FileFingerprint(path: "/tmp/codex-auth.json", mtimeNanoseconds: 42, sha256Hex: "abc123")
        let result = ProviderSwitchResult(
            newlyDetectedAccounts: [detected],
            liveFileFingerprints: ["auth.json": fingerprint],
            requiresDesktopRestartAdvisory: true
        )
        let adapter = MockManagedAdapter(providerID: .codex, resultsByTarget: [b.id: result])
        let recorder = PrepareRecorder()
        let refreshedExpiry = harness.baseTime.addingTimeInterval(7200)

        let (switchActor, coordinator) = harness.makePair(
            adapters: [.codex: adapter],
            initialActive: [.codex: a.id],
            preSwitchPrepare: { profile, isActive, now in
                await recorder.record(accountID: profile.id, isActive: isActive, now: now)
                var updated = profile
                updated.tokenExpiresAt = refreshedExpiry
                return updated
            }
        )

        _ = coordinator.requestSwitch(provider: .codex, to: b.id, reason: .quotaThreshold)
        await switchActor.drainInFlight(timeoutSeconds: 2.0)

        #expect(await recorder.calls == [PrepareRecorder.Call(accountID: b.id, isActive: false, now: harness.baseTime)])
        #expect(await adapter.receivedTargets.first?.tokenExpiresAt == refreshedExpiry)
        #expect(coordinator.desktopRestartAdvisories.contains(.codex))

        let stateAfterAuto = try await harness.stateStore.loadState()
        #expect(stateAfterAuto.liveFileFingerprints[.codex]?["auth.json"] == fingerprint)
        let noReturn = try #require(stateAfterAuto.noReturnRecords[a.id])
        #expect(abs(noReturn.switchedOutUsedFraction - 0.92) < 1e-6)
        #expect(noReturn.previousResetsAt == resetAt)

        let accountsAfterAuto = try await harness.stateStore.loadAccounts().accounts
        #expect(accountsAfterAuto.contains(where: { $0.id == detected.id }))
        #expect(accountsAfterAuto.first(where: { $0.id == a.id })?.lastSwitchedOutAt == harness.baseTime)
        #expect(accountsAfterAuto.first(where: { $0.id == b.id })?.tokenExpiresAt == refreshedExpiry)

        // Manual switch back clears A's NoReturnRecord and does not create one for B.
        _ = coordinator.requestSwitch(provider: .codex, to: a.id, reason: .manual)
        await switchActor.drainInFlight(timeoutSeconds: 2.0)
        let stateAfterManual = try await harness.stateStore.loadState()
        #expect(stateAfterManual.noReturnRecords[a.id] == nil)
        #expect(stateAfterManual.noReturnRecords[b.id] == nil)
        #expect(!coordinator.desktopRestartAdvisories.contains(.codex))
    }

    @Test("Cross-provider switches run independently and drainInFlight honors timeout")
    @MainActor
    func crossProviderIndependenceAndDrainTimeout() async throws {
        let harness = try SandboxHarness()
        defer { harness.cleanup() }

        let claudeA = makeAccount("claude-a", provider: .claude, health: .active)
        let claudeB = makeAccount("claude-b", provider: .claude)
        let codexX = makeAccount("codex-x", provider: .codex, health: .active)
        let codexY = makeAccount("codex-y", provider: .codex)
        try await harness.seed(
            accounts: [claudeA, claudeB, codexX, codexY],
            active: [.claude: claudeA.id, .codex: codexX.id]
        )

        let claudeGate = SwitchGate()
        let claudeAdapter = MockManagedAdapter(providerID: .claude, gatesByTarget: [claudeB.id: claudeGate])
        let codexAdapter = MockManagedAdapter(providerID: .codex)
        let (switchActor, coordinator) = harness.makePair(
            adapters: [.claude: claudeAdapter, .codex: codexAdapter],
            initialActive: [.claude: claudeA.id, .codex: codexX.id]
        )

        let codexCommitSignal = CommitSignal()
        let commitToken = coordinator.addCommitObserver { event in
            if event.provider == .codex { Task { await codexCommitSignal.fire(event) } }
        }
        defer { coordinator.removeCommitObserver(token: commitToken) }

        _ = coordinator.requestSwitch(provider: .claude, to: claudeB.id, reason: .manual)
        await claudeGate.waitUntilEntered()

        // Codex commits independently while Claude remains blocked inside its adapter.
        _ = coordinator.requestSwitch(provider: .codex, to: codexY.id, reason: .manual)
        let codexEvent = await codexCommitSignal.wait()
        #expect(codexEvent.activeAccountID == codexY.id)
        #expect(coordinator.committedActiveAccountIDs[.codex] == codexY.id)
        #expect(coordinator.switchingStates[.codex] == nil)
        #expect(coordinator.switchingStates[.claude]?.targetAccountID == claudeB.id)
        #expect(coordinator.committedActiveAccountIDs[.claude] == claudeA.id)

        // drainInFlight returns false on timeout while Claude is still blocked, then true after release.
        #expect(await switchActor.drainInFlight(timeoutSeconds: 0.05) == false)
        await claudeGate.release()
        #expect(await switchActor.drainInFlight(timeoutSeconds: 2.0))
        #expect(coordinator.committedActiveAccountIDs[.claude] == claudeB.id)

        let persistedState = try await harness.stateStore.loadState()
        #expect(persistedState.activeAccountIDs[.claude] == claudeB.id)
        #expect(persistedState.activeAccountIDs[.codex] == codexY.id)
    }

    @Test("Observer unregister cleanup prevents stale callbacks and leaks")
    @MainActor
    func observerUnregisterCleanup() async throws {
        let harness = try SandboxHarness()
        defer { harness.cleanup() }

        let a = makeAccount("acct-a", health: .active)
        let b = makeAccount("acct-b")
        try await harness.seed(accounts: [a, b], active: [.claude: a.id])

        let adapter = MockManagedAdapter(providerID: .claude)
        let (switchActor, coordinator) = harness.makePair(
            adapters: [.claude: adapter], initialActive: [.claude: a.id]
        )

        let count1 = MainActorBox(0)
        let count2 = MainActorBox(0)
        let token1 = coordinator.addObserver { _ in count1.value += 1 }
        let token2 = coordinator.addObserver { _ in count2.value += 1 }
        #expect(coordinator.observerCount == 2)

        _ = coordinator.requestSwitch(provider: .claude, to: b.id, reason: .manual)
        await switchActor.drainInFlight(timeoutSeconds: 2.0)
        let count1AfterFirst = count1.value
        let count2AfterFirst = count2.value
        #expect(count1AfterFirst >= 2)
        #expect(count2AfterFirst == count1AfterFirst)

        coordinator.removeObserver(token: token1)
        #expect(coordinator.observerCount == 1)

        _ = coordinator.requestSwitch(provider: .claude, to: a.id, reason: .manual)
        await switchActor.drainInFlight(timeoutSeconds: 2.0)
        #expect(count1.value == count1AfterFirst)
        #expect(count2.value > count2AfterFirst)

        coordinator.removeObserver(token: token2)
        coordinator.removeObserver(token: UUID())
        #expect(coordinator.observerCount == 0)
    }

    @Test("Rejects disabled or quarantined target accounts and always notifies commit observers across rapid switches")
    @MainActor
    func rejectsIneligibleTargetsAndAlwaysNotifiesCommitObservers() async throws {
        let harness = try SandboxHarness()
        defer { harness.cleanup() }

        let active = makeAccount("acct-a", health: .active)
        let disabled = AccountProfile(id: AccountID("acct-dis"), provider: .claude, label: "dis", isEnabled: false, health: .disabled)
        let quarantined = AccountProfile(
            id: AccountID("acct-quar"), provider: .claude, label: "quar", health: .quarantined,
            quarantine: QuarantineInfo(reasonCode: .invalidGrant, quarantinedAt: harness.baseTime)
        )
        let readyB = makeAccount("acct-b")
        let readyC = makeAccount("acct-c")
        try await harness.seed(accounts: [active, disabled, quarantined, readyB, readyC], active: [.claude: active.id])

        let gateB = SwitchGate()
        let adapter = MockManagedAdapter(providerID: .claude, gatesByTarget: [readyB.id: gateB])
        let (switchActor, coordinator) = harness.makePair(
            adapters: [.claude: adapter], initialActive: [.claude: active.id]
        )

        // Disabled target rejected
        _ = coordinator.requestSwitch(provider: .claude, to: disabled.id, reason: .manual)
        #expect(await switchActor.drainInFlight(timeoutSeconds: 2.0))
        #expect(coordinator.committedActiveAccountIDs[.claude] == active.id)
        #expect(coordinator.rollbackNotices[.claude]?.failedTargetID == disabled.id)

        // Quarantined target rejected
        _ = coordinator.requestSwitch(provider: .claude, to: quarantined.id, reason: .manual)
        #expect(await switchActor.drainInFlight(timeoutSeconds: 2.0))
        #expect(coordinator.committedActiveAccountIDs[.claude] == active.id)
        #expect(coordinator.rollbackNotices[.claude]?.failedTargetID == quarantined.id)

        // Rapid B -> C must still invoke commitObservers for both B and C
        let committedIDs = MainActorBox<[AccountID]>([])
        let commitToken = coordinator.addCommitObserver { event in
            committedIDs.value.append(event.activeAccountID)
        }
        defer { coordinator.removeCommitObserver(token: commitToken) }

        _ = coordinator.requestSwitch(provider: .claude, to: readyB.id, reason: .manual)
        await gateB.waitUntilEntered()
        _ = coordinator.requestSwitch(provider: .claude, to: readyC.id, reason: .manual)
        await gateB.release()
        #expect(await switchActor.drainInFlight(timeoutSeconds: 2.0))

        #expect(committedIDs.value == [readyB.id, readyC.id])
    }

    @Test("state.json commit write failure rolls back only the accounts involved in the switch and keeps same-provider accounts concurrently added/modified during the transaction")
    @MainActor
    func stateWriteFailureRollbackPreservesConcurrentSameProviderChanges() async throws {
        let stateWriteFailure = StateWriteFailureSwitch()
        // accounts.json and state.json live in the same sandbox directory: fail ONLY the state.json commit rename.
        let fileStore = AtomicFileStore { tempURL in
            if tempURL.lastPathComponent.contains(".state.json."), stateWriteFailure.isArmed() {
                throw SyntheticSwitchFailure.injectedStateJSONWriteFailure
            }
        }
        let harness = try SandboxHarness(fileStore: fileStore)
        defer { harness.cleanup() }

        let active = makeAccount("claude-active", health: .active)
        let target = makeAccount("claude-target")
        let sibling = makeAccount("claude-sibling")
        let otherProvider = makeAccount("codex-other", provider: .codex, health: .active)
        try await harness.seed(
            accounts: [active, target, sibling, otherProvider],
            active: [.claude: active.id, .codex: otherProvider.id]
        )

        // Another writer (import / manual edit) touches the SAME provider's accounts while the switch is in flight.
        let concurrentlyAdded = makeAccount("claude-concurrent-added", tokenExpiresAt: harness.baseTime.addingTimeInterval(5400))
        var renamedSibling = sibling
        renamedSibling.label = "claude-sibling-renamed"
        renamedSibling.priority = 7
        let concurrentlyModified = renamedSibling
        let stateStore = harness.stateStore
        let baseTime = harness.baseTime

        let adapter = MockManagedAdapter(providerID: .claude)
        await adapter.setSwitchSideEffect(for: target.id) { _ in
            _ = try await stateStore.updateAccounts(now: baseTime) { document in
                document.accounts.append(concurrentlyAdded)
                if let idx = document.accounts.firstIndex(where: { $0.id == sibling.id }) {
                    document.accounts[idx] = concurrentlyModified
                }
            }
        }
        let (switchActor, coordinator) = harness.makePair(
            adapters: [.claude: adapter], initialActive: [.claude: active.id]
        )

        // Arm the failure AFTER seeding so only the transaction's state.json commit fails.
        stateWriteFailure.arm()
        _ = coordinator.requestSwitch(provider: .claude, to: target.id, reason: .manual)
        #expect(await switchActor.drainInFlight(timeoutSeconds: 2.0))

        // Rollback is signalled to the UI and state.json never advanced to the failed target.
        #expect(coordinator.committedActiveAccountIDs[.claude] == active.id)
        #expect(coordinator.displayedActiveAccountIDs[.claude] == active.id)
        #expect(coordinator.switchingStates[.claude] == nil)
        let notice = try #require(coordinator.rollbackNotices[.claude])
        #expect(notice.failedTargetID == target.id)
        #expect(notice.restoredAccountID == active.id)
        let persistedState = try await harness.stateStore.loadState()
        #expect(persistedState.activeAccountIDs[.claude] == active.id)

        // The switch participants were restored: previous active is active again, failed target is not.
        let persistedAccounts = try await harness.stateStore.loadAccounts().accounts
        let byID = Dictionary(persistedAccounts.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        #expect(byID[active.id]?.health == .active)
        #expect(byID[target.id] != nil)
        #expect(byID[target.id]?.health != .active)
        // Other providers are untouched.
        #expect(byID[otherProvider.id]?.health == .active)
        // The SAME-provider account added concurrently during the transaction was NOT wiped by the rollback...
        #expect(byID[concurrentlyAdded.id] != nil)
        #expect(byID[concurrentlyAdded.id]?.tokenExpiresAt == harness.baseTime.addingTimeInterval(5400))
        // ...and the concurrent modification of an uninvolved sibling account was NOT reverted either.
        #expect(byID[sibling.id]?.label == "claude-sibling-renamed")
        #expect(byID[sibling.id]?.priority == 7)
        #expect(persistedAccounts.count == 5)
    }
}
