import Foundation

public protocol ProviderAdapter: Sendable {
    var providerID: ProviderID { get }

    func fetchQuota(for account: AccountProfile) async throws -> QuotaSnapshot
    func activate(account: AccountProfile) async throws
}

public protocol LegacyAccountImporter: Sendable {
    var sourceName: String { get }
    var supportedProviders: [ProviderID] { get }

    func discoverAccounts() async throws -> [AccountProfile]
}

public struct AutoSwitchEvaluator: Equatable, Sendable {
    public struct RankedCandidate: Equatable, Sendable {
        public let account: AccountProfile
        public let snapshot: QuotaSnapshot
        public let remainingFraction: Double

        public init(account: AccountProfile, snapshot: QuotaSnapshot) {
            self.account = account
            self.snapshot = snapshot
            self.remainingFraction = snapshot.effectiveRemainingFraction
        }
    }

    private static let epsilon: Double = 1e-9

    public init() {}

    /// Filters eligible same-provider candidates with positive remaining quota and ranks them
    /// by highest remaining headroom, breaking ties by earliest reset time and then account ID.
    public func rankedCandidates(
        provider: ProviderID,
        excluding activeAccountID: AccountID?,
        accounts: [AccountProfile],
        snapshots: [AccountID: QuotaSnapshot],
        now: Date
    ) -> [RankedCandidate] {
        accounts
            .compactMap { account -> RankedCandidate? in
                guard account.provider == provider,
                      account.id != activeAccountID,
                      account.isEligible(at: now),
                      let snapshot = snapshots[account.id],
                      snapshot.provider == provider,
                      snapshot.effectiveRemainingFraction > Self.epsilon
                else {
                    return nil
                }
                return RankedCandidate(account: account, snapshot: snapshot)
            }
            .sorted(by: Self.isHigherPriority)
    }

    public func evaluate(
        provider: ProviderID,
        activeAccountID: AccountID?,
        accounts: [AccountProfile],
        snapshots: [AccountID: QuotaSnapshot],
        policy: AutoSwitchPolicy,
        lastSwitchAt: Date? = nil,
        now: Date
    ) -> SwitchOutcome {
        guard policy.isEnabled else {
            return .stay(reason: .policyDisabled)
        }

        let activeAccount = activeAccountID.flatMap { id in
            accounts.first { $0.id == id && $0.provider == provider }
        }
        let activeSnapshot = activeAccountID.flatMap { id -> QuotaSnapshot? in
            guard let snapshot = snapshots[id], snapshot.provider == provider else {
                return nil
            }
            return snapshot
        }

        let switchReason: SwitchReason
        let activeRemaining: Double?

        if let activeAccount {
            if !activeAccount.isEnabled {
                switchReason = .accountDisabled
                activeRemaining = nil
            } else if activeAccount.isQuarantined(at: now) {
                switchReason = .accountQuarantined
                activeRemaining = nil
            } else {
                guard let activeSnapshot else {
                    return .stay(reason: .aboveThreshold)
                }
                let remaining = activeSnapshot.effectiveRemainingFraction
                if remaining > policy.triggerRemainingFraction + Self.epsilon {
                    return .stay(reason: .aboveThreshold)
                }
                switchReason = remaining <= Self.epsilon ? .accountExhausted : .quotaThreshold
                activeRemaining = remaining
            }
        } else {
            switchReason = .quotaThreshold
            activeRemaining = nil
        }

        if let lastSwitchAt,
           switchReason == .quotaThreshold || switchReason == .accountExhausted,
           now.timeIntervalSince(lastSwitchAt) < policy.cooldownSeconds
        {
            return .stay(reason: .inCooldown)
        }

        let candidates = rankedCandidates(
            provider: provider,
            excluding: activeAccountID,
            accounts: accounts,
            snapshots: snapshots,
            now: now
        )

        guard let bestCandidate = candidates.first else {
            return .stay(reason: .noEligibleCandidate)
        }

        if let activeRemaining {
            let gain = bestCandidate.remainingFraction - activeRemaining
            if gain < policy.hysteresisFraction - Self.epsilon {
                return .stay(reason: .insufficientHysteresis)
            }
        }

        return .switchAccount(from: activeAccountID, to: bestCandidate.account.id, reason: switchReason)
    }

    private static func isHigherPriority(_ lhs: RankedCandidate, _ rhs: RankedCandidate) -> Bool {
        if abs(lhs.remainingFraction - rhs.remainingFraction) > epsilon {
            return lhs.remainingFraction > rhs.remainingFraction
        }
        switch (lhs.snapshot.primaryWindow.resetsAt, rhs.snapshot.primaryWindow.resetsAt) {
        case let (lDate?, rDate?) where lDate != rDate:
            return lDate < rDate
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        default:
            return lhs.account.id.rawValue < rhs.account.id.rawValue
        }
    }
}
