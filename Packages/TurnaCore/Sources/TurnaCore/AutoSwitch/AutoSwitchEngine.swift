import Foundation

// MARK: - AutoSwitch State Machine Types

public enum AutoSwitchState: Equatable, Hashable, Sendable {
    case idle
    case evaluating
    case degradedNoCandidate(circuitTripped: Bool)
    case preFreshening(candidateID: AccountID)
    case switching(candidateID: AccountID)
    case cooldown(until: Date)
}

public enum AutoSwitchStayReason: String, Codable, Equatable, Hashable, Sendable {
    case policyDisabled
    case aboveThreshold
    case awaitingConsecutiveBreach
    case inCooldown
    case circuitBreakerTripped
    case switchInProgress
    case noEligibleCandidate
    case insufficientHysteresis
}

public enum AutoSwitchDecision: Equatable, Sendable {
    case stay(reason: AutoSwitchStayReason, state: AutoSwitchState)
    case selectCandidate(from: AccountID?, to: AccountID, reason: SwitchReason, isEmergencyBypass: Bool, state: AutoSwitchState)

    public var switchOutcome: SwitchOutcome {
        switch self {
        case let .stay(reason, _):
            switch reason {
            case .policyDisabled: return .stay(reason: .policyDisabled)
            case .aboveThreshold, .awaitingConsecutiveBreach, .switchInProgress: return .stay(reason: .aboveThreshold)
            case .inCooldown: return .stay(reason: .inCooldown)
            case .noEligibleCandidate, .circuitBreakerTripped: return .stay(reason: .noEligibleCandidate)
            case .insufficientHysteresis: return .stay(reason: .insufficientHysteresis)
            }
        case let .selectCandidate(from, to, reason, _, _):
            return .switchAccount(from: from, to: to, reason: reason)
        }
    }
}

public struct RankedSwitchCandidate: Equatable, Sendable {
    public let account: AccountProfile
    public let snapshot: QuotaSnapshot
    public let effectiveHeadroom: Double
    public let effectiveResetsAt: Date?

    public init(account: AccountProfile, snapshot: QuotaSnapshot, effectiveHeadroom: Double, effectiveResetsAt: Date?) {
        self.account = account
        self.snapshot = snapshot
        self.effectiveHeadroom = effectiveHeadroom
        self.effectiveResetsAt = effectiveResetsAt
    }
}

public enum CandidatePreparationResult: Equatable, Sendable {
    case readyToSwitch(
        candidate: AccountProfile, didRefresh: Bool,
        updatedAccounts: [AccountProfile], quarantinedAccounts: [AccountProfile], refreshedAccounts: [AccountProfile]
    )
    case noEligibleCandidate(
        updatedAccounts: [AccountProfile], quarantinedAccounts: [AccountProfile],
        refreshedAccounts: [AccountProfile], lastError: ProviderAdapterError?
    )
    case cancelled(
        updatedAccounts: [AccountProfile], quarantinedAccounts: [AccountProfile], refreshedAccounts: [AccountProfile]
    )
}

public struct SplitBrainAuditEvent: Codable, Equatable, Hashable, Sendable {
    public let provider: ProviderID
    public let previousActiveAccountID: AccountID?
    public let detectedAccountID: AccountID?
    public let externalLabel: String?
    public let detectedAt: Date
    public let message: String

    public init(
        provider: ProviderID, previousActiveAccountID: AccountID?, detectedAccountID: AccountID?,
        externalLabel: String?, detectedAt: Date, message: String
    ) {
        self.provider = provider
        self.previousActiveAccountID = previousActiveAccountID
        self.detectedAccountID = detectedAccountID
        self.externalLabel = externalLabel
        self.detectedAt = detectedAt
        self.message = message
    }
}

public enum ExternalReconciliationDecision: Equatable, Sendable {
    case noAction
    case liveCredentialsMissing(provider: ProviderID, previousActiveID: AccountID?)
    case silentlySyncedSameAccount(updatedAccount: AccountProfile, updatedFingerprints: [String: FileFingerprint])
    case healedStaleSessionWriteback(
        harvestedStandbyAccount: AccountProfile,
        harvestedActiveAccount: AccountProfile? = nil,
        updatedFingerprints: [String: FileFingerprint]
    )
    case adoptedExternalSwitch(
        newActiveAccountID: AccountID?, updatedFingerprints: [String: FileFingerprint],
        auditEvent: SplitBrainAuditEvent, shouldWarnLegacySwitcher: Bool
    )
}

// MARK: - AutoSwitchEngine

/// Unified per-provider auto-switch state machine (docs/providers.md sections 1.2 & 1.3.5).
public actor AutoSwitchEngine {
    public static let defaultPreExpiryWindowSeconds: TimeInterval = 600.0
    public static let resetGraceSeconds: TimeInterval = 15.0
    public static let emergencyBypassWindowSeconds: TimeInterval = 600.0
    public static let emergencyBypassCircuitBreakerLimit: Int = 3
    public static let degradedCandidateMaxStalenessSeconds: TimeInterval = 900.0
    public static let validationBlockedCooldownSeconds: TimeInterval = 600.0
    public static let maxAuditEvents: Int = 64

    private static let epsilon: Double = 1e-9
    private static let logCategory = "autoswitch.engine"

    private struct ProviderMachine {
        var state: AutoSwitchState = .idle
        var consecutiveBreachCount: Int = 0
        var lastBreachSampleFetchedAt: Date?
        var lastTrackedActiveID: AccountID?
        var emergencyBypassTimestamps: [Date] = []
    }

    private struct SnapshotBreach {
        let isSoftBreached: Bool
        let isHardExhausted: Bool
        let effectiveHeadroom: Double
        var isBreached: Bool { isSoftBreached || isHardExhausted }
    }

    private enum TriggerAssessment {
        case healthy(recovered: Bool)
        case missingSnapshot
        case noActiveAccount
        case softBreach(activeRemaining: Double, fetchedAt: Date)
        case hardTrigger(reason: SwitchReason, activeRemaining: Double?)
    }

    public let preExpiryWindowSeconds: TimeInterval
    public let logger: TurnaLogger

    private var machines: [ProviderID: ProviderMachine] = [:]
    private var noReturnRecords: [AccountID: NoReturnRecord] = [:]
    private var recentAuditEvents: [SplitBrainAuditEvent] = []
    private let refreshSingleFlight = SingleFlightCoordinator<AccountID, AccountProfile>()

    public init(
        preExpiryWindowSeconds: TimeInterval = AutoSwitchEngine.defaultPreExpiryWindowSeconds,
        logger: TurnaLogger = .shared
    ) {
        self.preExpiryWindowSeconds = max(0.0, preExpiryWindowSeconds)
        self.logger = logger
        for provider in ProviderID.allCases { machines[provider] = ProviderMachine() }
    }

    // MARK: - State Inspection & Persistence Hydration

    public func state(for provider: ProviderID) -> AutoSwitchState { machines[provider]?.state ?? .idle }

    public func effectiveState(for provider: ProviderID, at now: Date) -> AutoSwitchState {
        let current = machines[provider]?.state ?? .idle
        if case let .cooldown(until) = current, now >= until { return .idle }
        return current
    }

    public func consecutiveBreachCount(for provider: ProviderID) -> Int { machines[provider]?.consecutiveBreachCount ?? 0 }

    public func emergencyBypassCount(for provider: ProviderID, at now: Date) -> Int {
        (machines[provider]?.emergencyBypassTimestamps ?? []).filter { now.timeIntervalSince($0) < Self.emergencyBypassWindowSeconds }.count
    }

    public func noReturnRecord(for accountID: AccountID) -> NoReturnRecord? { noReturnRecords[accountID] }
    public func allNoReturnRecords() -> [AccountID: NoReturnRecord] { noReturnRecords }
    public func recentSplitBrainEvents() -> [SplitBrainAuditEvent] { recentAuditEvents }

    /// Hydrates persisted no-return records and active cooldowns from `StateDocument`.
    public func restore(
        noReturnRecords: [AccountID: NoReturnRecord],
        lastSwitchTimestamps: [ProviderID: Date] = [:],
        policies: [ProviderID: AutoSwitchPolicy] = [:],
        now: Date
    ) {
        self.noReturnRecords = noReturnRecords
        for provider in ProviderID.allCases {
            var machine = machines[provider] ?? ProviderMachine()
            if let lastSwitchAt = lastSwitchTimestamps[provider] {
                let until = lastSwitchAt.addingTimeInterval((policies[provider] ?? .default).cooldownSeconds)
                if until > now { machine.state = .cooldown(until: until) }
                else if case .cooldown = machine.state { machine.state = .idle }
            }
            machines[provider] = machine
        }
    }

    public func advanceClock(now: Date) {
        for provider in ProviderID.allCases {
            guard var machine = machines[provider], case let .cooldown(until) = machine.state, now >= until else { continue }
            machine.state = .idle
            machines[provider] = machine
        }
    }

    public func resetCircuitBreaker(for provider: ProviderID) {
        var machine = machines[provider] ?? ProviderMachine()
        machine.emergencyBypassTimestamps.removeAll()
        if machine.state == .degradedNoCandidate(circuitTripped: true) { machine.state = .idle }
        machines[provider] = machine
    }

    public func clearNoReturnBar(for accountID: AccountID) { noReturnRecords.removeValue(forKey: accountID) }

    // MARK: - Core State Machine Evaluation

    public func evaluate(
        provider: ProviderID, activeAccountID: AccountID?, accounts: [AccountProfile],
        snapshots: [AccountID: QuotaSnapshot], policy: AutoSwitchPolicy, now: Date,
        excludingAccountIDs: Set<AccountID> = []
    ) -> AutoSwitchDecision {
        var machine = machines[provider] ?? ProviderMachine()

        if machine.lastTrackedActiveID != activeAccountID {
            machine.consecutiveBreachCount = 0
            machine.lastBreachSampleFetchedAt = nil
            machine.lastTrackedActiveID = activeAccountID
        }
        if case let .cooldown(until) = machine.state, now >= until { machine.state = .idle }

        switch machine.state {
        case .preFreshening, .switching:
            machines[provider] = machine
            return .stay(reason: .switchInProgress, state: machine.state)
        default:
            break
        }

        guard policy.isEnabled else {
            if machine.state == .evaluating { machine.state = .idle }
            machines[provider] = machine
            return .stay(reason: .policyDisabled, state: machine.state)
        }

        let assessment = assessActiveAccount(
            provider: provider, activeAccountID: activeAccountID,
            accounts: accounts, snapshots: snapshots, policy: policy, now: now
        )

        let switchReason: SwitchReason
        let activeRemaining: Double?
        let isHardTrigger: Bool
        var softBreachFetchedAt: Date?

        switch assessment {
        case let .healthy(recovered):
            machine.consecutiveBreachCount = 0
            machine.lastBreachSampleFetchedAt = nil
            if recovered {
                if case .degradedNoCandidate = machine.state {
                    machine.emergencyBypassTimestamps.removeAll()
                    machine.state = .idle
                }
            }
            if !isCooldownOrTripped(machine.state) { machine.state = .idle }
            machines[provider] = machine
            return .stay(reason: .aboveThreshold, state: machine.state)

        case .missingSnapshot:
            if !isCooldownOrTripped(machine.state) { machine.state = .idle }
            machines[provider] = machine
            return .stay(reason: .aboveThreshold, state: machine.state)

        case let .hardTrigger(reason, remaining):
            switchReason = reason
            activeRemaining = remaining
            isHardTrigger = true

        case let .softBreach(remaining, fetchedAt):
            switchReason = .quotaThreshold
            activeRemaining = remaining
            isHardTrigger = false
            softBreachFetchedAt = fetchedAt

        case .noActiveAccount:
            if !isCooldownOrTripped(machine.state) { machine.state = .idle }
            machines[provider] = machine
            return .stay(reason: .noEligibleCandidate, state: machine.state)
        }

        if machine.state == .degradedNoCandidate(circuitTripped: true) {
            machines[provider] = machine
            return .stay(reason: .circuitBreakerTripped, state: machine.state)
        }

        // Cooldown suppression check (section 1.2.3).
        // Defer emergency bypass recording and state transition until an eligible candidate is confirmed.
        let originalState = machine.state
        let inCooldown: Bool
        if case .cooldown = originalState {
            guard isHardTrigger else {
                machines[provider] = machine
                return .stay(reason: .inCooldown, state: originalState)
            }
            inCooldown = true
        } else {
            inCooldown = false
        }

        // Consecutive independent breach confirmation for soft triggers (section 1.2.2).
        if let fetchedAt = softBreachFetchedAt {
            if machine.lastBreachSampleFetchedAt.map({ fetchedAt > $0 }) ?? true {
                machine.consecutiveBreachCount += 1
                machine.lastBreachSampleFetchedAt = fetchedAt
            }
            if machine.consecutiveBreachCount < policy.consecutiveBreachRequired {
                machine.state = .idle
                machines[provider] = machine
                return .stay(reason: .awaitingConsecutiveBreach, state: machine.state)
            }
        }

        pruneUnlockedNoReturnRecords(provider: provider, accounts: accounts, snapshots: snapshots, policy: policy, now: now)

        let baseCandidates = eligibleBaseCandidates(
            provider: provider, activeAccountID: activeAccountID, accounts: accounts,
            snapshots: snapshots, policy: policy, now: now, excludingAccountIDs: excludingAccountIDs
        )

        let gainQualified: [RankedSwitchCandidate]
        if !baseCandidates.isEmpty {
            if let activeRemaining {
                gainQualified = baseCandidates.filter { $0.effectiveHeadroom - activeRemaining >= policy.hysteresisFraction - Self.epsilon }
                if gainQualified.isEmpty {
                    machine.state = inCooldown ? originalState : .idle
                    machines[provider] = machine
                    return .stay(reason: .insufficientHysteresis, state: machine.state)
                }
            } else {
                gainQualified = baseCandidates
            }
        } else {
            // All eligible candidates are also below trigger thresholds; allow switching to a
            // meaningfully healthier non-exhausted fallback candidate rather than staying stuck.
            gainQualified = lowHeadroomFallbackCandidates(
                provider: provider, activeAccountID: activeAccountID, activeRemaining: activeRemaining,
                accounts: accounts, snapshots: snapshots, policy: policy, now: now,
                excludingAccountIDs: excludingAccountIDs
            )
            if gainQualified.isEmpty {
                machine.state = inCooldown ? originalState : .degradedNoCandidate(circuitTripped: false)
                machines[provider] = machine
                return .stay(reason: .noEligibleCandidate, state: machine.state)
            }
        }

        guard let selected = sortCandidates(gainQualified, policy: policy).first else {
            machine.state = inCooldown ? originalState : .degradedNoCandidate(circuitTripped: false)
            machines[provider] = machine
            return .stay(reason: .noEligibleCandidate, state: machine.state)
        }

        var isEmergencyBypass = false
        if inCooldown {
            machine.emergencyBypassTimestamps = machine.emergencyBypassTimestamps.filter {
                now.timeIntervalSince($0) < Self.emergencyBypassWindowSeconds
            }
            machine.emergencyBypassTimestamps.append(now)

            if machine.emergencyBypassTimestamps.count >= Self.emergencyBypassCircuitBreakerLimit {
                machine.state = .degradedNoCandidate(circuitTripped: true)
                machines[provider] = machine
                log(.warning, "Circuit breaker tripped for \(provider.rawValue) after \(machine.emergencyBypassTimestamps.count) emergency bypasses within 600s.", at: now)
                return .stay(reason: .circuitBreakerTripped, state: machine.state)
            }
            isEmergencyBypass = true
            log(.notice, "Emergency bypass #\(machine.emergencyBypassTimestamps.count) for \(provider.rawValue) due to \(switchReason.rawValue).", at: now)
        }

        machine.state = .preFreshening(candidateID: selected.account.id)
        machines[provider] = machine
        return .selectCandidate(
            from: activeAccountID, to: selected.account.id,
            reason: switchReason, isEmergencyBypass: isEmergencyBypass, state: machine.state
        )
    }

    // MARK: - Candidate Filtering, Ranking & No-Return Bar

    public func rankedCandidates(
        provider: ProviderID, activeAccountID: AccountID?, activeRemaining: Double? = nil,
        accounts: [AccountProfile], snapshots: [AccountID: QuotaSnapshot], policy: AutoSwitchPolicy,
        now: Date, excludingAccountIDs: Set<AccountID> = []
    ) -> [RankedSwitchCandidate] {
        let base = eligibleBaseCandidates(
            provider: provider, activeAccountID: activeAccountID, accounts: accounts,
            snapshots: snapshots, policy: policy, now: now, excludingAccountIDs: excludingAccountIDs
        )
        if !base.isEmpty {
            let filtered = activeRemaining.map { active in
                base.filter { $0.effectiveHeadroom - active >= policy.hysteresisFraction - Self.epsilon }
            } ?? base
            return sortCandidates(filtered, policy: policy)
        }
        let fallback = lowHeadroomFallbackCandidates(
            provider: provider, activeAccountID: activeAccountID, activeRemaining: activeRemaining,
            accounts: accounts, snapshots: snapshots, policy: policy, now: now,
            excludingAccountIDs: excludingAccountIDs
        )
        return sortCandidates(fallback, policy: policy)
    }

    /// Checks whether `accountID` is blocked by the No-Return Bar (section 1.2.4).
    public func isBlockedByNoReturnBar(
        accountID: AccountID, snapshot: QuotaSnapshot, policy: AutoSwitchPolicy, now: Date
    ) -> Bool {
        guard let record = noReturnRecords[accountID] else { return false }
        let latestRemaining = Self.effectiveHeadroom(for: snapshot, policy: policy)

        // (a) Crossed previous window reset + 15s grace AND confirmed recovered.
        if let previousResetsAt = record.previousResetsAt,
           now >= previousResetsAt.addingTimeInterval(Self.resetGraceSeconds),
           latestRemaining >= policy.recoverRemainingFraction - Self.epsilon
        { return false }

        // (b) Quota rebounded >= noReturnMinRemainingFraction after noReturnMinDurationSeconds.
        if latestRemaining >= policy.noReturnMinRemainingFraction - Self.epsilon,
           now.timeIntervalSince(record.switchedOutAt) >= policy.noReturnMinDurationSeconds - Self.epsilon
        { return false }

        return true
    }

    // MARK: - Switch Commit & Rollback Lifecycle

    public func recordSwitchCommitted(
        provider: ProviderID, from previousActiveID: AccountID?, to newActiveID: AccountID,
        reason: SwitchReason, previousActiveSnapshot: QuotaSnapshot? = nil,
        policy: AutoSwitchPolicy, now: Date
    ) {
        var machine = machines[provider] ?? ProviderMachine()
        machine.consecutiveBreachCount = 0
        machine.lastBreachSampleFetchedAt = nil
        machine.lastTrackedActiveID = newActiveID
        noReturnRecords.removeValue(forKey: newActiveID)

        if reason == .manual {
            machine.emergencyBypassTimestamps.removeAll()
        } else if let previousActiveID, previousActiveID != newActiveID {
            let usedFraction = previousActiveSnapshot.map {
                min(max(1.0 - Self.effectiveHeadroom(for: $0, policy: policy), 0.0), 1.0)
            } ?? 1.0
            let resetsAt = previousActiveSnapshot.flatMap { Self.breachingWindowResetDate(for: $0, policy: policy) }
            noReturnRecords[previousActiveID] = NoReturnRecord(
                switchedOutAt: now, switchedOutUsedFraction: usedFraction, previousResetsAt: resetsAt
            )
        }

        machine.state = policy.cooldownSeconds > 0.0
            ? .cooldown(until: now.addingTimeInterval(policy.cooldownSeconds))
            : .idle
        machines[provider] = machine
        log(.notice, "Switch committed for \(provider.rawValue): \(previousActiveID?.rawValue ?? "none") -> \(newActiveID.rawValue) (\(reason.rawValue)).", at: now)
    }

    public func recordSwitchRolledBack(provider: ProviderID, failedCandidateID: AccountID, now: Date) {
        setProviderState(.evaluating, for: provider)
        log(.warning, "Switch rolled back for \(provider.rawValue) candidate \(failedCandidateID.rawValue); returning to evaluating.", at: now)
    }

    // MARK: - Pre-Expiry 10m Freshen & Pre-Switch Freshen Gate (Section 1.2.5)

    /// Returns non-quarantined, non-disabled accounts whose token expires within 600s, active accounts first.
    public nonisolated func scanDueTokenRefreshes(
        accounts: [AccountProfile], activeAccountIDs: [ProviderID: AccountID], now: Date
    ) -> [AccountProfile] {
        accounts
            .filter { $0.isEnabled && $0.health != .disabled && !$0.isQuarantined(at: now) && needsPreExpiryFreshen(account: $0, now: now) }
            .sorted { lhs, rhs in
                let lhsActive = activeAccountIDs[lhs.provider] == lhs.id
                let rhsActive = activeAccountIDs[rhs.provider] == rhs.id
                if lhsActive != rhsActive { return lhsActive }
                if let lExp = lhs.tokenExpiresAt, let rExp = rhs.tokenExpiresAt, lExp != rExp { return lExp < rExp }
                if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
                return lhs.id.rawValue < rhs.id.rawValue
            }
    }

    public nonisolated func needsPreExpiryFreshen(account: AccountProfile, now: Date) -> Bool {
        guard let expiresAt = account.tokenExpiresAt else { return false }
        return expiresAt.timeIntervalSince(now) <= preExpiryWindowSeconds + Self.epsilon
    }

    /// Coalesced per-account token refresh using `SingleFlightCoordinator<AccountID, AccountProfile>`.
    public func freshenAccount(
        _ account: AccountProfile, isActive: Bool, force: Bool = false,
        using adapter: any ManagedProviderAdapter, now: Date
    ) async throws -> AccountProfile {
        if account.isQuarantined(at: now) {
            throw ProviderAdapterError.quarantinable(
                reason: account.quarantine?.reasonCode ?? .revoked,
                message: account.quarantine?.message ?? "Account is quarantined."
            )
        }
        guard account.isEnabled && account.health != .disabled else { return account }
        if !force && !needsPreExpiryFreshen(account: account, now: now) { return account }

        return try await refreshSingleFlight.run(for: account.id) {
            try await adapter.refreshCredentialsIfNeeded(for: account, isActive: isActive, force: force, now: now)
        }
    }

    /// Pre-Switch Freshen Gate: refreshes expired/expiring (`<= 600s`) candidates before switching;
    /// quarantines and automatically re-selects on `ProviderAdapterError.quarantinable`.
    public func prepareCandidateForSwitch(
        provider: ProviderID, initialCandidateID: AccountID, activeAccountID: AccountID?,
        accounts: [AccountProfile], snapshots: [AccountID: QuotaSnapshot], policy: AutoSwitchPolicy,
        using adapter: any ManagedProviderAdapter, now: Date
    ) async -> CandidatePreparationResult {
        var workingAccounts = accounts
        var quarantinedAccounts: [AccountProfile] = []
        var refreshedAccounts: [AccountProfile] = []
        var failedCandidateIDs: Set<AccountID> = []
        var lastError: ProviderAdapterError?

        let activeRemaining: Double? = activeAccountID.flatMap { activeID in
            guard let active = workingAccounts.first(where: { $0.id == activeID && $0.provider == provider }),
                  active.isEnabled, active.health != .disabled, !active.isQuarantined(at: now),
                  let snapshot = snapshots[activeID], snapshot.provider == provider
            else { return nil }
            return Self.effectiveHeadroom(for: snapshot, policy: policy)
        }
        var currentCandidateID: AccountID? = initialCandidateID

        while true {
            if Task.isCancelled {
                setProviderState(.idle, for: provider)
                return .cancelled(updatedAccounts: workingAccounts, quarantinedAccounts: quarantinedAccounts, refreshedAccounts: refreshedAccounts)
            }

            let candidate: AccountProfile
            if let preferredID = currentCandidateID, !failedCandidateIDs.contains(preferredID),
               let index = workingAccounts.firstIndex(where: { $0.id == preferredID && $0.provider == provider }),
               workingAccounts[index].isEligible(at: now)
            {
                candidate = workingAccounts[index]
                currentCandidateID = nil
            } else {
                currentCandidateID = nil
                setProviderState(.evaluating, for: provider)
                let nextCandidates = rankedCandidates(
                    provider: provider, activeAccountID: activeAccountID, activeRemaining: activeRemaining,
                    accounts: workingAccounts, snapshots: snapshots, policy: policy, now: now,
                    excludingAccountIDs: failedCandidateIDs
                )
                guard let nextBest = nextCandidates.first else {
                    setProviderState(.degradedNoCandidate(circuitTripped: false), for: provider)
                    return .noEligibleCandidate(
                        updatedAccounts: workingAccounts, quarantinedAccounts: quarantinedAccounts,
                        refreshedAccounts: refreshedAccounts, lastError: lastError
                    )
                }
                candidate = nextBest.account
            }

            setProviderState(.preFreshening(candidateID: candidate.id), for: provider)
            if !needsPreExpiryFreshen(account: candidate, now: now) {
                setProviderState(.switching(candidateID: candidate.id), for: provider)
                return .readyToSwitch(
                    candidate: candidate, didRefresh: false, updatedAccounts: workingAccounts,
                    quarantinedAccounts: quarantinedAccounts, refreshedAccounts: refreshedAccounts
                )
            }

            do {
                let refreshed = try await freshenAccount(candidate, isActive: false, force: false, using: adapter, now: now)
                replaceAccount(refreshed, in: &workingAccounts)
                if refreshed.isQuarantined(at: now) {
                    failedCandidateIDs.insert(refreshed.id)
                    quarantinedAccounts.append(refreshed)
                    lastError = .quarantinable(
                        reason: refreshed.quarantine?.reasonCode ?? .revoked,
                        message: refreshed.quarantine?.message ?? "Candidate became quarantined during refresh."
                    )
                    setProviderState(.evaluating, for: provider)
                    continue
                }
                refreshedAccounts.append(refreshed)
                setProviderState(.switching(candidateID: refreshed.id), for: provider)
                return .readyToSwitch(
                    candidate: refreshed, didRefresh: true, updatedAccounts: workingAccounts,
                    quarantinedAccounts: quarantinedAccounts, refreshedAccounts: refreshedAccounts
                )
            } catch is CancellationError {
                setProviderState(.idle, for: provider)
                return .cancelled(updatedAccounts: workingAccounts, quarantinedAccounts: quarantinedAccounts, refreshedAccounts: refreshedAccounts)
            } catch {
                let adapterError = (error as? ProviderAdapterError) ?? .transientNetwork(message: error.localizedDescription)
                let updated = applyAdapterError(adapterError, to: candidate, now: now)
                replaceAccount(updated, in: &workingAccounts)
                failedCandidateIDs.insert(candidate.id)
                lastError = adapterError
                if case let .quarantinable(reason, _) = adapterError {
                    quarantinedAccounts.append(updated)
                    log(.warning, "Pre-switch freshen quarantined \(provider.rawValue) candidate \(candidate.id.rawValue) (\(reason.rawValue)); re-selecting.", at: now)
                } else {
                    log(.notice, "Pre-switch freshen failed transiently for \(provider.rawValue) candidate \(candidate.id.rawValue); re-selecting.", at: now)
                }
                setProviderState(.evaluating, for: provider)
            }
        }
    }

    // MARK: - Failure Quarantine Classification (Section 1.2.6)

    public nonisolated func applyAdapterError(_ error: ProviderAdapterError, to account: AccountProfile, now: Date) -> AccountProfile {
        var updated = account
        updated.updatedAt = now
        switch error {
        case let .quarantinable(reason, message):
            let rawExtractedURL = Self.extractFirstHTTPSURL(from: message)
            let safeActionURL = rawExtractedURL.flatMap(Self.sanitizeActionURL(_:))
            let redactedMessage = LogRedactor.redact(message)
            updated.health = .quarantined
            updated.quarantine = QuarantineInfo(
                reasonCode: reason,
                message: redactedMessage,
                quarantinedAt: now,
                actionURL: safeActionURL
            )
            updated.quarantinedUntil = (reason == .validationBlocked)
                ? now.addingTimeInterval(Self.validationBlockedCooldownSeconds)
                : nil
            logger.log(.warning, category: Self.logCategory, "Quarantined \(account.provider.rawValue) account \(account.id.rawValue) (\(reason.rawValue)).", timestamp: now)
        case .rateLimited:
            if !updated.isQuarantined(at: now), updated.isEnabled, updated.health != .disabled { updated.health = .rateLimited }
        case .transientNetwork, .invalidResponse, .binaryNotFound, .switchTransactionFailed,
             .missingCredentials, .mismatchedProvider, .unsupportedOperation:
            if !updated.isQuarantined(at: now), updated.isEnabled, updated.health != .disabled { updated.health = .degraded }
        }
        return updated
    }

    public nonisolated func clearQuarantine(for account: AccountProfile, now: Date) -> AccountProfile {
        var updated = account
        updated.quarantine = nil
        updated.quarantinedUntil = nil
        if updated.isEnabled && updated.health == .quarantined { updated.health = .ready }
        updated.updatedAt = now
        return updated
    }

    // MARK: - Split-Brain Guard (Section 1.3.5)

    public func reconcileExternalLiveState(
        _ observation: ExternalLiveStateObservation, provider: ProviderID,
        currentActiveID: AccountID?, accounts: [AccountProfile], now: Date
    ) -> ExternalReconciliationDecision {
        switch observation {
        case .unchanged:
            return .noAction

        case .missing:
            log(.warning, "Live credentials missing for \(provider.rawValue) (expected active: \(currentActiveID?.rawValue ?? "none")).", at: now)
            return .liveCredentialsMissing(provider: provider, previousActiveID: currentActiveID)

        case let .sameAccountRefreshed(updatedAccount, liveFileFingerprints):
            log(.debug, "Silently synced CLI-refreshed credentials for \(provider.rawValue) account \(updatedAccount.id.rawValue).", at: now)
            return .silentlySyncedSameAccount(updatedAccount: updatedAccount, updatedFingerprints: liveFileFingerprints)

        case let .healedStaleSessionWriteback(harvestedStandbyAccount, harvestedActiveAccount, liveFileFingerprints):
            log(
                .info,
                "Harvested stale session refreshed credentials for \(provider.rawValue) standby account \(harvestedStandbyAccount.id.rawValue) and restored active live state (active: \(currentActiveID?.rawValue ?? "none")).",
                at: now
            )
            return .healedStaleSessionWriteback(
                harvestedStandbyAccount: harvestedStandbyAccount,
                harvestedActiveAccount: harvestedActiveAccount,
                updatedFingerprints: liveFileFingerprints
            )

        case let .switchedExternally(matchingAccountID, externalLabel, liveFileFingerprints):
            let resolvedActiveID = matchingAccountID.flatMap { candidateID in
                accounts.contains(where: { $0.id == candidateID && $0.provider == provider }) ? candidateID : nil
            }
            let safeLabel = externalLabel.map { LogRedactor.redact($0) }
            let labelSuffix = safeLabel.map { " (\($0))" } ?? ""
            let message = resolvedActiveID.map {
                "External tool changed live \(provider.rawValue) account to \($0.rawValue); adopted pointer without overwriting."
            } ?? "External tool changed live \(provider.rawValue) account to an unmanaged account\(labelSuffix); paused blind overwrite."

            let auditEvent = SplitBrainAuditEvent(
                provider: provider, previousActiveAccountID: currentActiveID, detectedAccountID: resolvedActiveID,
                externalLabel: safeLabel, detectedAt: now, message: message
            )
            appendAuditEvent(auditEvent)

            var machine = machines[provider] ?? ProviderMachine()
            machine.consecutiveBreachCount = 0
            machine.lastBreachSampleFetchedAt = nil
            machine.lastTrackedActiveID = resolvedActiveID
            machine.emergencyBypassTimestamps.removeAll()
            if case .degradedNoCandidate = machine.state { machine.state = .idle }
            machines[provider] = machine

            if let resolvedActiveID { noReturnRecords.removeValue(forKey: resolvedActiveID) }

            log(.warning, "Split-brain detected for \(provider.rawValue): \(message)", at: now)
            return .adoptedExternalSwitch(
                newActiveAccountID: resolvedActiveID, updatedFingerprints: liveFileFingerprints,
                auditEvent: auditEvent, shouldWarnLegacySwitcher: true
            )
        }
    }

    // MARK: - Static Quota & Ranking Helpers

    public static func effectiveHeadroom(for snapshot: QuotaSnapshot, policy: AutoSwitchPolicy) -> Double {
        var headroom = snapshot.effectiveRemainingFraction
        if !policy.criticalBucketIDs.isEmpty {
            let criticalIDs = Set(policy.criticalBucketIDs)
            for bucket in snapshot.modelBuckets where criticalIDs.contains(bucket.bucketID) {
                headroom = min(headroom, bucket.window.remainingFraction)
            }
        }
        return headroom
    }

    // MARK: - Private Internals

    private func isCooldownOrTripped(_ state: AutoSwitchState) -> Bool {
        if case .cooldown = state { return true }
        return state == .degradedNoCandidate(circuitTripped: true)
    }

    private func assessActiveAccount(
        provider: ProviderID, activeAccountID: AccountID?, accounts: [AccountProfile],
        snapshots: [AccountID: QuotaSnapshot], policy: AutoSwitchPolicy, now: Date
    ) -> TriggerAssessment {
        guard let activeAccountID,
              let activeAccount = accounts.first(where: { $0.id == activeAccountID && $0.provider == provider })
        else { return .noActiveAccount }

        if !activeAccount.isEnabled || activeAccount.health == .disabled {
            return .hardTrigger(reason: .accountDisabled, activeRemaining: nil)
        }
        if activeAccount.isQuarantined(at: now) {
            return .hardTrigger(reason: .accountQuarantined, activeRemaining: nil)
        }
        guard let activeSnapshot = snapshots[activeAccountID], activeSnapshot.provider == provider else {
            return .missingSnapshot
        }

        let breach = Self.evaluateSnapshotBreach(activeSnapshot, policy: policy)
        if breach.isHardExhausted { return .hardTrigger(reason: .accountExhausted, activeRemaining: breach.effectiveHeadroom) }
        if breach.isSoftBreached { return .softBreach(activeRemaining: breach.effectiveHeadroom, fetchedAt: activeSnapshot.fetchedAt) }
        return .healthy(recovered: breach.effectiveHeadroom >= max(policy.recoverRemainingFraction, policy.triggerRemainingFraction) - Self.epsilon)
    }

    private func eligibleBaseCandidates(
        provider: ProviderID, activeAccountID: AccountID?, accounts: [AccountProfile],
        snapshots: [AccountID: QuotaSnapshot], policy: AutoSwitchPolicy, now: Date, excludingAccountIDs: Set<AccountID>
    ) -> [RankedSwitchCandidate] {
        accounts.compactMap { account in
            guard account.provider == provider, account.id != activeAccountID,
                  !excludingAccountIDs.contains(account.id), account.isEligible(at: now),
                  account.health != .rateLimited,
                  let snapshot = snapshots[account.id], snapshot.provider == provider
            else { return nil }

            if account.health == .degraded,
               snapshot.staleness(at: now) > Self.degradedCandidateMaxStalenessSeconds + Self.epsilon
            {
                return nil
            }

            let breach = Self.evaluateSnapshotBreach(snapshot, policy: policy)
            guard !breach.isBreached, breach.effectiveHeadroom > Self.epsilon,
                  !isBlockedByNoReturnBar(accountID: account.id, snapshot: snapshot, policy: policy, now: now)
            else { return nil }

            return RankedSwitchCandidate(
                account: account, snapshot: snapshot, effectiveHeadroom: breach.effectiveHeadroom,
                effectiveResetsAt: Self.effectiveResetDate(for: snapshot, policy: policy)
            )
        }
    }

    private func lowHeadroomFallbackCandidates(
        provider: ProviderID, activeAccountID: AccountID?, activeRemaining: Double?, accounts: [AccountProfile],
        snapshots: [AccountID: QuotaSnapshot], policy: AutoSwitchPolicy, now: Date, excludingAccountIDs: Set<AccountID>
    ) -> [RankedSwitchCandidate] {
        let eligible = accounts.compactMap { account -> RankedSwitchCandidate? in
            guard account.provider == provider, account.id != activeAccountID,
                  !excludingAccountIDs.contains(account.id), account.isEligible(at: now),
                  account.health != .rateLimited,
                  let snapshot = snapshots[account.id], snapshot.provider == provider
            else { return nil }

            if account.health == .degraded,
               snapshot.staleness(at: now) > Self.degradedCandidateMaxStalenessSeconds + Self.epsilon
            {
                return nil
            }

            let breach = Self.evaluateSnapshotBreach(snapshot, policy: policy)
            guard !breach.isHardExhausted,
                  snapshot.effectiveRemainingFraction > policy.hardExhaustedRemainingFraction + Self.epsilon,
                  breach.effectiveHeadroom > policy.hardExhaustedRemainingFraction + Self.epsilon,
                  !isBlockedByNoReturnBar(accountID: account.id, snapshot: snapshot, policy: policy, now: now)
            else { return nil }

            return RankedSwitchCandidate(
                account: account, snapshot: snapshot, effectiveHeadroom: breach.effectiveHeadroom,
                effectiveResetsAt: Self.effectiveResetDate(for: snapshot, policy: policy)
            )
        }

        guard let activeRemaining else {
            return eligible
        }

        return eligible.filter { candidate in
            let candidateRemaining = candidate.effectiveHeadroom
            let minGain = max(0.03, activeRemaining)
            let exceedsMinGain = candidateRemaining - activeRemaining >= minGain - Self.epsilon
            let satisfiesRatioOrHysteresis =
                (candidateRemaining >= activeRemaining * 2.0 - Self.epsilon)
                || (candidateRemaining - activeRemaining >= policy.hysteresisFraction - Self.epsilon)
            return exceedsMinGain && satisfiesRatioOrHysteresis
        }
    }

    private func pruneUnlockedNoReturnRecords(
        provider: ProviderID, accounts: [AccountProfile],
        snapshots: [AccountID: QuotaSnapshot], policy: AutoSwitchPolicy, now: Date
    ) {
        for account in accounts where account.provider == provider {
            guard noReturnRecords[account.id] != nil,
                  let snapshot = snapshots[account.id], snapshot.provider == provider
            else { continue }
            if !isBlockedByNoReturnBar(accountID: account.id, snapshot: snapshot, policy: policy, now: now) {
                noReturnRecords.removeValue(forKey: account.id)
            }
        }
    }

    private func sortCandidates(_ candidates: [RankedSwitchCandidate], policy: AutoSwitchPolicy) -> [RankedSwitchCandidate] {
        let ampleThreshold = max(policy.recoverRemainingFraction, policy.noReturnMinRemainingFraction)
        return candidates.sorted { lhs, rhs in
            let (lhsHealth, rhsHealth) = (Self.healthRank(lhs.account.health), Self.healthRank(rhs.account.health))
            if lhsHealth != rhsHealth { return lhsHealth > rhsHealth }
            if lhs.account.priority != rhs.account.priority { return lhs.account.priority > rhs.account.priority }

            let (lhsBucket, rhsBucket) = (Self.quantizedHeadroom(lhs.effectiveHeadroom), Self.quantizedHeadroom(rhs.effectiveHeadroom))
            switch policy.rankingStrategy {
            case .balanced:
                if lhsBucket != rhsBucket { return lhsBucket > rhsBucket }
            case .burnSoonestReset:
                let lhsAmple = lhs.effectiveHeadroom >= ampleThreshold - Self.epsilon
                let rhsAmple = rhs.effectiveHeadroom >= ampleThreshold - Self.epsilon
                if lhsAmple != rhsAmple { return lhsAmple }
                if lhsAmple {
                    if let resetOrder = Self.compareEarlierDate(lhs.effectiveResetsAt, rhs.effectiveResetsAt) { return resetOrder }
                    if lhsBucket != rhsBucket { return lhsBucket > rhsBucket }
                } else {
                    if lhsBucket != rhsBucket { return lhsBucket > rhsBucket }
                    if let resetOrder = Self.compareEarlierDate(lhs.effectiveResetsAt, rhs.effectiveResetsAt) { return resetOrder }
                }
            }
            if lhs.snapshot.fetchedAt != rhs.snapshot.fetchedAt { return lhs.snapshot.fetchedAt > rhs.snapshot.fetchedAt }
            return lhs.account.id.rawValue < rhs.account.id.rawValue
        }
    }

    private func setProviderState(_ newState: AutoSwitchState, for provider: ProviderID) {
        var machine = machines[provider] ?? ProviderMachine()
        machine.state = newState
        machines[provider] = machine
    }

    private func replaceAccount(_ updated: AccountProfile, in accounts: inout [AccountProfile]) {
        if let index = accounts.firstIndex(where: { $0.id == updated.id }) { accounts[index] = updated }
    }

    private func appendAuditEvent(_ event: SplitBrainAuditEvent) {
        if recentAuditEvents.count >= Self.maxAuditEvents {
            recentAuditEvents.removeFirst(recentAuditEvents.count - Self.maxAuditEvents + 1)
        }
        recentAuditEvents.append(event)
    }

    private func log(_ level: LogLevel, _ message: String, at timestamp: Date) {
        logger.log(level, category: Self.logCategory, message, timestamp: timestamp)
    }

    private static func primaryTriggerThreshold(for snapshot: QuotaSnapshot, policy: AutoSwitchPolicy) -> Double {
        if (snapshot.primaryWindow.windowSeconds ?? 0) >= 86_400 {
            return policy.secondaryTriggerRemainingFraction
        }
        return policy.triggerRemainingFraction
    }

    private static func evaluateSnapshotBreach(_ snapshot: QuotaSnapshot, policy: AutoSwitchPolicy) -> SnapshotBreach {
        let primaryRemaining = snapshot.primaryWindow.remainingFraction
        let primaryThreshold = primaryTriggerThreshold(for: snapshot, policy: policy)
        var isHardExhausted = primaryRemaining <= policy.hardExhaustedRemainingFraction + epsilon
        var isSoftBreached = primaryRemaining <= primaryThreshold + epsilon

        if let secondary = snapshot.secondaryWindow {
            let rem = secondary.remainingFraction
            if rem <= policy.hardExhaustedRemainingFraction + epsilon { isHardExhausted = true }
            if rem <= policy.secondaryTriggerRemainingFraction + epsilon { isSoftBreached = true }
        }
        if !policy.criticalBucketIDs.isEmpty {
            let criticalIDs = Set(policy.criticalBucketIDs)
            for bucket in snapshot.modelBuckets where criticalIDs.contains(bucket.bucketID) {
                let rem = bucket.window.remainingFraction
                if bucket.isDepleted || rem <= policy.hardExhaustedRemainingFraction + epsilon { isHardExhausted = true }
                if rem <= policy.criticalBucketTriggerRemainingFraction + epsilon { isSoftBreached = true }
            }
        }
        return SnapshotBreach(
            isSoftBreached: isSoftBreached, isHardExhausted: isHardExhausted,
            effectiveHeadroom: effectiveHeadroom(for: snapshot, policy: policy)
        )
    }

    private static func effectiveResetDate(for snapshot: QuotaSnapshot, policy: AutoSwitchPolicy) -> Date? {
        if let primaryReset = snapshot.primaryWindow.resetsAt { return primaryReset }
        if !policy.criticalBucketIDs.isEmpty {
            let criticalIDs = Set(policy.criticalBucketIDs)
            if let earliest = snapshot.modelBuckets.filter({ criticalIDs.contains($0.bucketID) }).compactMap(\.window.resetsAt).min() {
                return earliest
            }
        }
        return snapshot.secondaryWindow?.resetsAt ?? snapshot.modelBuckets.compactMap(\.window.resetsAt).min()
    }

    private static func breachingWindowResetDate(for snapshot: QuotaSnapshot, policy: AutoSwitchPolicy) -> Date? {
        if snapshot.primaryWindow.remainingFraction <= primaryTriggerThreshold(for: snapshot, policy: policy) + epsilon {
            return snapshot.primaryWindow.resetsAt
        }
        if let secondary = snapshot.secondaryWindow, secondary.remainingFraction <= policy.secondaryTriggerRemainingFraction + epsilon {
            return secondary.resetsAt ?? snapshot.primaryWindow.resetsAt
        }
        if !policy.criticalBucketIDs.isEmpty {
            let criticalIDs = Set(policy.criticalBucketIDs)
            let breaching = snapshot.modelBuckets
                .filter { criticalIDs.contains($0.bucketID) && ($0.isDepleted || $0.window.remainingFraction <= policy.criticalBucketTriggerRemainingFraction + epsilon) }
                .min { $0.window.remainingFraction < $1.window.remainingFraction }
            if let bucketReset = breaching?.window.resetsAt { return bucketReset }
        }
        return snapshot.primaryWindow.resetsAt
    }

    private static func healthRank(_ health: AccountHealth) -> Int {
        switch health {
        case .ready, .active: return 2
        case .degraded: return 1
        case .rateLimited: return 0
        case .quarantined, .disabled: return -1
        }
    }

    private static func quantizedHeadroom(_ headroom: Double) -> Int64 { Int64((headroom * 1_000_000.0).rounded()) }

    private static func compareEarlierDate(_ lhs: Date?, _ rhs: Date?) -> Bool? {
        switch (lhs, rhs) {
        case let (l?, r?) where l != r: return l < r
        case (_?, nil): return true
        case (nil, _?): return false
        default: return nil
        }
    }

    private static let forbiddenActionURLQueryNames: Set<String> = [
        "access_token", "access-token", "accesstoken",
        "refresh_token", "refresh-token", "refreshtoken",
        "id_token", "id-token", "idtoken",
        "client_secret", "client-secret", "clientsecret",
        "api_key", "api-key", "apikey", "primaryapikey",
        "password",
        "session_key", "session-key", "sessionkey",
        "authorization", "cookie",
        "code_verifier", "code-verifier", "codeverifier",
    ]

    private static func sanitizeActionURL(_ raw: String) -> String? {
        guard var components = URLComponents(string: raw),
              components.scheme?.lowercased() == "https",
              let host = components.host,
              !host.isEmpty
        else {
            return nil
        }

        components.user = nil
        components.password = nil

        if let items = components.queryItems {
            let filtered = items.filter { item in
                !forbiddenActionURLQueryNames.contains(item.name.lowercased())
            }
            components.queryItems = filtered.isEmpty ? nil : filtered
        }

        guard let cleaned = components.url?.absoluteString,
              (try? TurnaStateStore.assertNoPlaintextSecrets(in: cleaned)) != nil,
              cleaned.range(of: #"AIza[0-9A-Za-z_-]{30,}"#, options: .regularExpression) == nil,
              cleaned.range(of: #"\bsk-[A-Za-z0-9_-]{12,}"#, options: .regularExpression) == nil
        else {
            return nil
        }

        return cleaned
    }

    private static func extractFirstHTTPSURL(from text: String) -> String? {
        guard !text.isEmpty else { return nil }
        let trailingPunctuation = CharacterSet(charactersIn: ".,;:!?)]}\"'")
        var searchStart = text.startIndex
        while let schemeRange = text.range(of: "https://", options: [.caseInsensitive], range: searchStart..<text.endIndex) {
            var endIndex = schemeRange.upperBound
            while endIndex < text.endIndex {
                let ch = text[endIndex]
                if ch.isWhitespace || ch.isNewline || ch == "<" || ch == ">" || ch == "\"" || ch == "'" || ch == "`" {
                    break
                }
                endIndex = text.index(after: endIndex)
            }
            var candidate = String(text[schemeRange.lowerBound..<endIndex])
            while let last = candidate.unicodeScalars.last, trailingPunctuation.contains(last) {
                candidate.removeLast()
            }
            if let url = URL(string: candidate),
               url.scheme?.lowercased() == "https",
               let host = url.host,
               !host.isEmpty
            {
                return url.absoluteString
            }
            searchStart = schemeRange.upperBound
        }
        return nil
    }
}
