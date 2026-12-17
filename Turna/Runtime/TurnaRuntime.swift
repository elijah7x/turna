import AppKit
import AppUpdateKit
import CoreGraphics
import Foundation
import ServiceManagement
import TurnaCore
import UserNotifications

// MARK: - Main Window Section & UI Snapshot Contract

public enum MainWindowSection: String, CaseIterable, Equatable, Hashable, Sendable {
    case overview
    case claude
    case codex
    case antigravity
    case settings
}

public enum SettingsTab: String, CaseIterable, Equatable, Hashable, Sendable {
    case general
    case policy
    case providers
    case data
}

public enum MainWindowPendingAction: Equatable, Hashable, Sendable {
    case addAccount(ProviderID)
    case reauthorizeAccount(ProviderID, AccountID)
}

public struct MenuBarDualQuotaReadout: Equatable, Sendable {
    public let fiveHourRemainingFraction: Double?
    public let weeklyRemainingFraction: Double?
    public let otherPrimaryRemainingFraction: Double?
    public let otherPrimaryWindowLabel: String?

    public init(
        fiveHourRemainingFraction: Double?,
        weeklyRemainingFraction: Double?,
        otherPrimaryRemainingFraction: Double? = nil,
        otherPrimaryWindowLabel: String? = nil
    ) {
        self.fiveHourRemainingFraction = fiveHourRemainingFraction
        self.weeklyRemainingFraction = weeklyRemainingFraction
        self.otherPrimaryRemainingFraction = otherPrimaryRemainingFraction
        self.otherPrimaryWindowLabel = otherPrimaryWindowLabel
    }

    public var hasAnyValue: Bool {
        fiveHourRemainingFraction != nil
            || weeklyRemainingFraction != nil
            || otherPrimaryRemainingFraction != nil
    }

    public var worstRemainingFraction: Double? {
        let values = [
            fiveHourRemainingFraction,
            weeklyRemainingFraction,
            otherPrimaryRemainingFraction,
        ].compactMap { $0 }
        return values.min()
    }
}

public struct TurnaUISnapshot: Equatable, Sendable {
    public var accounts: [AccountProfile]
    public var activeAccountIDs: [ProviderID: AccountID]
    public var committedActiveAccountIDs: [ProviderID: AccountID]
    public var snapshots: [AccountID: QuotaSnapshot]
    public var policies: [ProviderID: AutoSwitchPolicy]
    public var showMenuBarPercentage: Bool
    public var menuBarWindowMode: MenuBarWindowMode
    public var menuBarProvider: ProviderID
    public var codexAppRestartStrategy: CodexAppRestartStrategy
    public var enableClaudeHaikuProbe: Bool
    public var autoConsumeCodexResetCredits: Bool
    public var switchingStates: [ProviderID: SwitchingProgress]
    public var rollbackNotices: [ProviderID: SwitchRollbackNotice]
    public var desktopRestartAdvisories: Set<ProviderID>
    public var providerErrors: [ProviderID: String]
    public var accountErrors: [AccountID: String]
    public var splitBrainWarnings: [ProviderID: String]
    public var splitBrainEvents: [SplitBrainAuditEvent]
    public var refreshingProviders: Set<ProviderID>
    public var isNetworkOnline: Bool
    public var hasDismissedImportWizard: Bool
    public var configuredAntigravityOAuthChannels: Set<AntigravityOAuthClientKey>
    public var enableSwitchNotifications: Bool
    public var launchAtLoginEnabled: Bool

    public var displayedActiveAccountIDs: [ProviderID: AccountID] {
        activeAccountIDs
    }

    public init(
        accounts: [AccountProfile] = [],
        activeAccountIDs: [ProviderID: AccountID] = [:],
        committedActiveAccountIDs: [ProviderID: AccountID] = [:],
        snapshots: [AccountID: QuotaSnapshot] = [:],
        policies: [ProviderID: AutoSwitchPolicy] = [:],
        showMenuBarPercentage: Bool = true,
        menuBarWindowMode: MenuBarWindowMode = .fiveHour,
        menuBarProvider: ProviderID = .claude,
        codexAppRestartStrategy: CodexAppRestartStrategy = .notifyOnly,
        enableClaudeHaikuProbe: Bool = false,
        autoConsumeCodexResetCredits: Bool = false,
        switchingStates: [ProviderID: SwitchingProgress] = [:],
        rollbackNotices: [ProviderID: SwitchRollbackNotice] = [:],
        desktopRestartAdvisories: Set<ProviderID> = [],
        providerErrors: [ProviderID: String] = [:],
        splitBrainWarnings: [ProviderID: String] = [:],
        splitBrainEvents: [SplitBrainAuditEvent] = [],
        refreshingProviders: Set<ProviderID> = [],
        isNetworkOnline: Bool = true,
        hasDismissedImportWizard: Bool = false,
        accountErrors: [AccountID: String] = [:],
        configuredAntigravityOAuthChannels: Set<AntigravityOAuthClientKey> = [],
        enableSwitchNotifications: Bool = false,
        launchAtLoginEnabled: Bool = false
    ) {
        self.accounts = accounts
        self.activeAccountIDs = activeAccountIDs
        self.committedActiveAccountIDs = committedActiveAccountIDs
        self.snapshots = snapshots
        self.policies = policies
        self.showMenuBarPercentage = showMenuBarPercentage
        self.menuBarWindowMode = menuBarWindowMode
        self.menuBarProvider = menuBarProvider
        self.codexAppRestartStrategy = codexAppRestartStrategy
        self.enableClaudeHaikuProbe = enableClaudeHaikuProbe
        self.autoConsumeCodexResetCredits = autoConsumeCodexResetCredits
        self.switchingStates = switchingStates
        self.rollbackNotices = rollbackNotices
        self.desktopRestartAdvisories = desktopRestartAdvisories
        self.providerErrors = providerErrors
        self.accountErrors = accountErrors
        self.splitBrainWarnings = splitBrainWarnings
        self.splitBrainEvents = splitBrainEvents
        self.refreshingProviders = refreshingProviders
        self.isNetworkOnline = isNetworkOnline
        self.hasDismissedImportWizard = hasDismissedImportWizard
        self.configuredAntigravityOAuthChannels = configuredAntigravityOAuthChannels
        self.enableSwitchNotifications = enableSwitchNotifications
        self.launchAtLoginEnabled = launchAtLoginEnabled
    }

    public var isRefreshing: Bool {
        !refreshingProviders.isEmpty
    }

    public func accounts(for provider: ProviderID) -> [AccountProfile] {
        accounts
            .filter { $0.provider == provider }
            .sorted { lhs, rhs in
                if lhs.priority != rhs.priority {
                    return lhs.priority > rhs.priority
                }
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.id.rawValue < rhs.id.rawValue
            }
    }

    public func enabledAccounts(for provider: ProviderID) -> [AccountProfile] {
        accounts(for: provider).filter { $0.isEnabled && $0.health != .disabled }
    }

    public func activeAccount(for provider: ProviderID) -> AccountProfile? {
        guard let activeID = activeAccountIDs[provider] else { return nil }
        return accounts.first { $0.provider == provider && $0.id == activeID }
    }

    public func activeQuotaSnapshot(for provider: ProviderID) -> QuotaSnapshot? {
        guard let activeID = activeAccountIDs[provider],
              let quota = snapshots[activeID],
              quota.provider == provider
        else {
            return nil
        }
        return quota
    }

    public func policy(for provider: ProviderID) -> AutoSwitchPolicy {
        policies[provider] ?? .default
    }

    public func resolvedMenuBarProvider() -> ProviderID {
        if !accounts(for: menuBarProvider).isEmpty {
            return menuBarProvider
        }
        if let firstNonEmpty = ProviderID.allCases.first(where: { !accounts(for: $0).isEmpty }) {
            return firstNonEmpty
        }
        return menuBarProvider
    }

    public func menuBarDualQuotaReadout(
        for provider: ProviderID,
        at now: Date = Date()
    ) -> MenuBarDualQuotaReadout? {
        guard let active = activeAccount(for: provider),
              active.isEnabled,
              active.health != .disabled,
              !active.isQuarantined(at: now),
              let quota = activeQuotaSnapshot(for: provider)
        else {
            return nil
        }

        let fiveHour: Double?
        let weekly: Double?
        let otherPrimary: (fraction: Double, label: String?)?

        switch provider {
        case .antigravity:
            let anchorPrimary: QuotaWindow
            let anchorSecondary: QuotaWindow?
            if let anchorPool = TurnaFormatting.primaryAntigravityPool(for: quota) {
                anchorPrimary = anchorPool.primaryWindow
                anchorSecondary = anchorPool.secondaryWindow
            } else {
                anchorPrimary = quota.primaryWindow
                anchorSecondary = quota.secondaryWindow
            }
            fiveHour = Self.fiveHourRemainingFraction(
                primaryWindow: anchorPrimary,
                secondaryWindow: anchorSecondary
            )
            weekly = Self.weeklyRemainingFraction(
                primaryWindow: anchorPrimary,
                secondaryWindow: anchorSecondary
            )
            otherPrimary = Self.otherPrimaryCandidate(primaryWindow: anchorPrimary)

        case .claude, .codex:
            fiveHour = Self.fiveHourRemainingFraction(
                primaryWindow: quota.primaryWindow,
                secondaryWindow: quota.secondaryWindow
            )
            weekly = Self.weeklyRemainingFraction(
                primaryWindow: quota.primaryWindow,
                secondaryWindow: quota.secondaryWindow
            )
            otherPrimary = Self.otherPrimaryCandidate(primaryWindow: quota.primaryWindow)
        }

        let readout = MenuBarDualQuotaReadout(
            fiveHourRemainingFraction: fiveHour,
            weeklyRemainingFraction: weekly,
            otherPrimaryRemainingFraction: fiveHour == nil ? otherPrimary?.fraction : nil,
            otherPrimaryWindowLabel: fiveHour == nil ? otherPrimary?.label : nil
        )
        return readout.hasAnyValue ? readout : nil
    }

    public func menuBarRemainingFraction(
        for provider: ProviderID,
        mode: MenuBarWindowMode,
        at now: Date = Date()
    ) -> Double? {
        switch mode {
        case .off:
            return nil
        case .fiveHour:
            return menuBarDualQuotaReadout(for: provider, at: now)?.fiveHourRemainingFraction
        case .weekly:
            return menuBarDualQuotaReadout(for: provider, at: now)?.weeklyRemainingFraction
        case .both:
            return menuBarDualQuotaReadout(for: provider, at: now)?.worstRemainingFraction
        }
    }

    private static func isFiveHourWindow(_ window: QuotaWindow) -> Bool {
        guard let seconds = window.windowSeconds, seconds > 0 else { return false }
        return abs(seconds - 18_000) <= 900
    }

    private static func isWeeklyWindow(_ window: QuotaWindow) -> Bool {
        guard let seconds = window.windowSeconds, seconds > 0 else { return false }
        return seconds >= 6 * 86_400 && seconds <= 8 * 86_400
    }

    private static func explicitCompactWindowLabel(for window: QuotaWindow) -> String? {
        guard let seconds = window.windowSeconds, seconds > 0 else { return nil }
        if isWeeklyWindow(window) {
            return "7d"
        }
        if isFiveHourWindow(window) {
            return "5h"
        }
        if seconds >= 2 * 86_400 {
            let days = max(1, Int((Double(seconds) / 86_400.0).rounded()))
            return "\(days)d"
        }
        if seconds < 3_600 {
            let minutes = max(1, Int((Double(seconds) / 60.0).rounded()))
            return "\(minutes)m"
        }
        let hours = max(1, Int((Double(seconds) / 3_600.0).rounded()))
        return "\(hours)h"
    }

    private static func fiveHourRemainingFraction(
        primaryWindow: QuotaWindow,
        secondaryWindow: QuotaWindow?
    ) -> Double? {
        if isFiveHourWindow(primaryWindow) {
            return primaryWindow.remainingFraction
        }
        if let secondaryWindow, isFiveHourWindow(secondaryWindow) {
            return secondaryWindow.remainingFraction
        }
        return nil
    }

    private static func otherPrimaryCandidate(
        primaryWindow: QuotaWindow
    ) -> (fraction: Double, label: String?)? {
        if isFiveHourWindow(primaryWindow) || isWeeklyWindow(primaryWindow) {
            return nil
        }
        return (primaryWindow.remainingFraction, explicitCompactWindowLabel(for: primaryWindow))
    }

    private static func weeklyRemainingFraction(
        primaryWindow: QuotaWindow,
        secondaryWindow: QuotaWindow?
    ) -> Double? {
        if let secondaryWindow, isWeeklyWindow(secondaryWindow) || secondaryWindow.windowSeconds == nil {
            return secondaryWindow.remainingFraction
        }
        if isWeeklyWindow(primaryWindow) {
            return primaryWindow.remainingFraction
        }
        return nil
    }

    public func mostUrgentRemainingPercent(at now: Date = Date()) -> Int? {
        var minimumRemaining: Double?
        for provider in ProviderID.allCases {
            guard let active = activeAccount(for: provider),
                  active.isEnabled,
                  active.health != .disabled,
                  !active.isQuarantined(at: now),
                  let quota = activeQuotaSnapshot(for: provider)
            else { continue }
            let remaining = quota.effectiveRemainingFraction
            if let current = minimumRemaining {
                minimumRemaining = min(current, remaining)
            } else {
                minimumRemaining = remaining
            }
        }
        guard let minimumRemaining else { return nil }
        return Int((minimumRemaining * 100.0).rounded())
    }
}

// MARK: - Live Codex Desktop Controller (Polite Terminate Only, Zero SIGKILL)

public struct LiveCodexDesktopController: CodexDesktopControlling, Sendable {
    public init() {}

    public func isCodexAppRunning() async -> Bool {
        await MainActor.run {
            let apps = NSRunningApplication.runningApplications(
                withBundleIdentifier: CodexAdapterConstants.codexAppBundleID
            )
            return apps.contains { !$0.isTerminated }
        }
    }

    public func requestGracefulTerminate() async -> Bool {
        await MainActor.run {
            let apps = NSRunningApplication.runningApplications(
                withBundleIdentifier: CodexAdapterConstants.codexAppBundleID
            ).filter { !$0.isTerminated }
            guard !apps.isEmpty else { return false }
            var anyAccepted = false
            for app in apps {
                // Polite termination ONLY — never call forceTerminate() or SIGKILL.
                if app.terminate() {
                    anyAccepted = true
                }
            }
            return anyAccepted
        }
    }

    public func relaunchCodexApp() async throws {
        let appURL = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: CodexAdapterConstants.codexAppBundleID
        ) ?? URL(fileURLWithPath: CodexAdapterConstants.codexAppPath)

        guard FileManager.default.fileExists(atPath: appURL.path) else {
            throw ProviderAdapterError.binaryNotFound(
                name: "Codex.app",
                message: "Codex.app was not found at \(appURL.path)."
            )
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    public func restartGracefully(
        timeoutSeconds: TimeInterval = CodexAdapterConstants.defaultDesktopTerminateTimeoutSeconds,
        pollIntervalSeconds: TimeInterval = CodexAdapterConstants.defaultDesktopPollIntervalSeconds
    ) async throws -> Bool {
        let wasRunning = await isCodexAppRunning()
        if wasRunning {
            _ = await requestGracefulTerminate()
            let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(0.0, timeoutSeconds) * 1_000_000_000.0)
            let pollNanos = UInt64(max(0.02, pollIntervalSeconds) * 1_000_000_000.0)

            var exited = !(await isCodexAppRunning())
            while !exited && DispatchTime.now().uptimeNanoseconds < deadline {
                try await Task.sleep(nanoseconds: pollNanos)
                exited = !(await isCodexAppRunning())
            }
            guard exited else {
                return false
            }
        }

        try await relaunchCodexApp()
        return true
    }
}

// MARK: - Single NWPathMonitor Forwarding Adapter

private final class ObservingNetworkPathMonitor: NetworkPathMonitoring, @unchecked Sendable {
    private let base: any NetworkPathMonitoring
    private let onStatusChange: @Sendable (Bool) -> Void

    init(
        base: any NetworkPathMonitoring = NWPathMonitorAdapter(),
        onStatusChange: @escaping @Sendable (Bool) -> Void
    ) {
        self.base = base
        self.onStatusChange = onStatusChange
    }

    func start(onChange: @escaping @Sendable (Bool) -> Void) {
        let observer = onStatusChange
        base.start { isSatisfied in
            observer(isSatisfied)
            onChange(isSatisfied)
        }
    }

    func stop() {
        base.stop()
    }
}

private final class ShutdownCompletionFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false

    func markCompleted() {
        lock.withLock { completed = true }
    }

    var isCompleted: Bool {
        lock.withLock { completed }
    }
}

private struct NoOpKeychainSubprocessRunner: SubprocessRunning {
    func run(_ request: SubprocessRequest) async throws -> SubprocessResult {
        SubprocessResult(exitCode: 44)
    }
}

// MARK: - TurnaRuntime (@MainActor Zero-SwiftUI State Hub)

@MainActor
public final class TurnaRuntime {
    private nonisolated static let logCategory = "runtime"
    private nonisolated static let candidateFallbackPollIntervalSeconds: TimeInterval = 300.0
    private nonisolated static let interactiveStaleRefreshThresholdSeconds: TimeInterval = 120.0
    private nonisolated static let standbyIdleSkipThresholdSeconds: TimeInterval = 600.0
    private nonisolated static let deepIdleThresholdSeconds: TimeInterval = 1_800.0
    private nonisolated static let lowPowerActiveMinPollIntervalSeconds: TimeInterval = 900.0
    private nonisolated static let standbyPreExpiryHeadroomMargin: Double = 0.08
    private nonisolated static let maxConsumedResetCreditKeys: Int = 256
    private nonisolated static let maxDeletedAccountIDHistory: Int = 256
    private nonisolated static let accountBackoffInitialSeconds: TimeInterval = 30.0
    private nonisolated static let accountBackoffMaxSeconds: TimeInterval = 900.0
    private nonisolated static let accountBackoffRetryAfterMaxSeconds: TimeInterval = 4_500.0

    private struct AccountFailureBackoff {
        var consecutiveFailures: Int
        var nextEligibleAt: Date
    }

    public private(set) var snapshot: TurnaUISnapshot
    public var onInitialHydrationCompleted: (@MainActor (TurnaUISnapshot) -> Void)?
    public var onRequestOpenMainWindow: (@MainActor (MainWindowSection) -> Void)?
    public var onRequestOpenMainWindowAction: (@MainActor (MainWindowSection, MainWindowPendingAction?) -> Void)?
    public var onRequestOpenSettings: (@MainActor (SettingsTab) -> Void)?

    public var diagnosticLogger: TurnaLogger { logger }
    public var logsDirectoryURL: URL { paths.logsDirURL }

    private let paths: TurnaPaths
    private let homeDirectory: URL
    private let logger: TurnaLogger
    private let stateStore: TurnaStateStore
    private let keychain: SystemKeychainStore
    private let subprocessRunner: SubprocessRunner
    private let sharedKeychainBridge: SharedKeychainBridge
    private let httpTransport: URLSessionHTTPTransport
    private let lockManager: CrossProcessLockManager
    private let atomicFileStore: AtomicFileStore
    private let codexDesktopController: LiveCodexDesktopController

    private let claudeAdapter: ClaudeAdapter
    private let claudeHaikuAdapter: ClaudeAdapter
    private let codexAdapter: CodexAdapter
    private let antigravityEnvironment: AntigravityEnvironment
    private let antigravityOAuthClientStore: AntigravityOAuthClientConfigStore
    private let antigravityAdapter: AntigravityAdapter
    private let adapters: [ProviderID: any ManagedProviderAdapter]

    private let autoSwitchEngine: AutoSwitchEngine
    private let switchActor: SwitchActor
    private let switchCoordinator: OptimisticSwitchCoordinator
    private var scheduler: RefreshScheduler?

    private var liveFileFingerprints: [ProviderID: [String: FileFingerprint]] = [:]
    private var consumedResetCreditKeys: Set<String> = []
    private var consumedResetCreditKeyOrder: [String] = []
    private var deletedAccountIDs: Set<AccountID> = []
    private var deletedAccountIDOrder: [AccountID] = []
    private var lastReportedRollbackGenerations: [ProviderID: UInt64] = [:]
    private var accountBackoffs: [AccountID: AccountFailureBackoff] = [:]
    private var splitBrainAutoPausedProviders: Set<ProviderID> = []
    private var hasCompletedInitialHydration = false
    private var switchNotificationToggleGeneration: UInt64 = 0

    private let clock: @Sendable () -> Date
    private let systemInputIdleSecondsProvider: @Sendable () -> TimeInterval?
    private var lastUserInteractiveAt: Date
    private var isScreenLocked = false
    private var isDisplayAsleep = false

    private var observers: [(id: UUID, handler: @MainActor (TurnaUISnapshot) -> Void)] = []
    private var switchObserverToken: UUID?
    private var switchCommitObserverToken: UUID?
    private var workspaceObservers: [any NSObjectProtocol] = []
    private var distributedObservers: [any NSObjectProtocol] = []

    private var isStarted = false
    private var isShuttingDown = false
    private var startupTask: Task<Void, Never>?
    private var persistenceTask: Task<Void, Never>?
    private var nextBackgroundTaskID: UInt64 = 0
    private var backgroundTasks: [UInt64: Task<Void, Never>] = [:]

    public init(
        paths: TurnaPaths = .live(),
        systemInputIdleSecondsProvider: @escaping @Sendable () -> TimeInterval? = {
            let anyInputEvent = CGEventType(rawValue: ~0) ?? .tapDisabledByUserInput
            let seconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInputEvent)
            return (seconds.isFinite && seconds >= 0.0) ? seconds : nil
        }
    ) {
        let resolvedHome = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        let logger = TurnaLogger(logFileURL: paths.currentLogFileURL)
        let stateStore = TurnaStateStore(paths: paths)
        let keychain = SystemKeychainStore()
        let subprocessRunner = SubprocessRunner()
        let sharedKeychainBridge = SharedKeychainBridge(subprocessRunner: subprocessRunner)
        let httpTransport = URLSessionHTTPTransport()
        let lockManager = CrossProcessLockManager()
        let atomicFileStore = AtomicFileStore()
        let codexDesktopController = LiveCodexDesktopController()

        let claudeAdapter = ClaudeAdapter(
            httpTransport: httpTransport,
            keychain: keychain,
            sharedKeychainBridge: sharedKeychainBridge,
            lockManager: lockManager,
            atomicFileStore: atomicFileStore,
            logger: logger,
            homeDirectory: resolvedHome,
            enableHaikuFallback: false
        )
        let claudeHaikuAdapter = ClaudeAdapter(
            httpTransport: httpTransport,
            keychain: keychain,
            sharedKeychainBridge: sharedKeychainBridge,
            lockManager: lockManager,
            atomicFileStore: atomicFileStore,
            logger: logger,
            homeDirectory: resolvedHome,
            enableHaikuFallback: true
        )
        let codexAdapter = CodexAdapter(
            transport: LiveCodexAppServerTransport(),
            httpTransport: httpTransport,
            keychain: keychain,
            lockManager: lockManager,
            atomicFileStore: atomicFileStore,
            desktopController: codexDesktopController,
            paths: paths,
            logger: logger,
            homeDirectory: resolvedHome
        )
        let antigravityEnvironment = AntigravityEnvironment(
            homeDirectory: resolvedHome,
            turnaPaths: paths
        )
        let antigravityOAuthClientStore = AntigravityOAuthClientConfigStore(
            keychainStore: keychain,
            legacyConfigFileURL: antigravityEnvironment.oauthClientConfigFileURL
        )
        let antigravityAdapter = AntigravityAdapter(
            environment: antigravityEnvironment,
            keychainStore: keychain,
            sharedKeychainBridge: sharedKeychainBridge,
            httpTransport: httpTransport,
            lockManager: lockManager,
            fileStore: atomicFileStore,
            subprocessRunner: subprocessRunner,
            logger: logger
        )
        let adapters: [ProviderID: any ManagedProviderAdapter] = [
            .claude: claudeAdapter,
            .codex: codexAdapter,
            .antigravity: antigravityAdapter,
        ]
        let autoSwitchEngine = AutoSwitchEngine(logger: logger)
        let switchActor = SwitchActor(
            adapters: adapters,
            stateStore: stateStore,
            logger: logger,
            preSwitchPrepare: { account, isActive, now in
                guard let adapter = adapters[account.provider] else {
                    return account
                }
                do {
                    return try await autoSwitchEngine.freshenAccount(
                        account,
                        isActive: isActive,
                        force: false,
                        using: adapter,
                        now: now
                    )
                } catch let adapterError as ProviderAdapterError {
                    if Self.isCredentialIdentityMismatch(adapterError) {
                        _ = try? await stateStore.updateState(now: now) { doc in
                            doc.snapshots.removeValue(forKey: account.id)
                        }
                    }
                    throw adapterError
                }
            }
        )
        let switchCoordinator = OptimisticSwitchCoordinator(switchActor: switchActor)

        self.paths = paths
        self.homeDirectory = resolvedHome
        self.logger = logger
        self.stateStore = stateStore
        self.keychain = keychain
        self.subprocessRunner = subprocessRunner
        self.sharedKeychainBridge = sharedKeychainBridge
        self.httpTransport = httpTransport
        self.lockManager = lockManager
        self.atomicFileStore = atomicFileStore
        self.codexDesktopController = codexDesktopController
        self.claudeAdapter = claudeAdapter
        self.claudeHaikuAdapter = claudeHaikuAdapter
        self.codexAdapter = codexAdapter
        self.antigravityEnvironment = antigravityEnvironment
        self.antigravityOAuthClientStore = antigravityOAuthClientStore
        self.antigravityAdapter = antigravityAdapter
        self.adapters = adapters
        self.autoSwitchEngine = autoSwitchEngine
        self.switchActor = switchActor
        self.switchCoordinator = switchCoordinator
        let runtimeClock: @Sendable () -> Date = Date.init
        self.clock = runtimeClock
        self.systemInputIdleSecondsProvider = systemInputIdleSecondsProvider
        self.lastUserInteractiveAt = runtimeClock()
        self.snapshot = TurnaUISnapshot()

        self.switchObserverToken = switchCoordinator.addObserver(emitImmediately: false) { [weak self] optimistic in
            self?.applyOptimisticSwitchSnapshot(optimistic)
        }
        self.switchCommitObserverToken = switchCoordinator.addCommitObserver { [weak self] event in
            self?.handleSwitchCommitted(event)
        }

        let schedulerConfig = RefreshSchedulerConfiguration(
            enabledProviders: Set(ProviderID.allCases),
            defaultBaseIntervalSeconds: 180.0,
            providerBaseIntervals: [
                .claude: ClaudeAdapterConstants.activeBasePollIntervalSeconds,
                .codex: 180.0,
                .antigravity: 180.0,
            ],
            tokenPreExpiryCheckIntervalSeconds: 60.0,
            wakeDebounceSeconds: 2.5,
            networkDebounceSeconds: 2.0,
            postSwitchDebounceSeconds: 1.5,
            triggerInitialRefreshOnStart: true
        )

        let networkMonitor = ObservingNetworkPathMonitor { [weak self] isOnline in
            Task { @MainActor [weak self] in
                self?.handleNetworkStatusChanged(isOnline)
            }
        }

        self.scheduler = RefreshScheduler(
            configuration: schedulerConfig,
            clock: SystemSchedulerClock(),
            networkMonitor: networkMonitor,
            initialNetworkSatisfied: true,
            logger: logger,
            onTokenPreExpiryCheck: { [weak self] now in
                await self?.runTokenPreExpirySweep(now: now)
            },
            refreshHandler: { [weak self] provider, reason, now in
                guard let self else { return }
                try await self.handleScheduledRefresh(provider: provider, reason: reason, now: now)
            }
        )
    }

    // MARK: - Observer Management

    @discardableResult
    public func addObserver(
        emitImmediately: Bool = true,
        _ observer: @escaping @MainActor (TurnaUISnapshot) -> Void
    ) -> UUID {
        let token = UUID()
        observers.append((id: token, handler: observer))
        if emitImmediately {
            observer(snapshot)
        }
        return token
    }

    public func removeObserver(token: UUID) {
        observers.removeAll { $0.id == token }
    }

    public func removeObserver(_ token: UUID) {
        removeObserver(token: token)
    }

    // MARK: - Lifecycle

    public func start() {
        guard !isStarted, !isShuttingDown else { return }
        isStarted = true

        registerWorkspaceSleepWakeObservers()

        startupTask = Task(priority: .userInitiated) { [weak self] in
            await self?.performStartupHydration()
        }
    }

    public func shutdownForTermination() {
        guard !isShuttingDown else { return }
        isShuttingDown = true

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspaceCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()

        let distributedCenter = DistributedNotificationCenter.default()
        for observer in distributedObservers {
            distributedCenter.removeObserver(observer)
        }
        distributedObservers.removeAll()

        if let token = switchObserverToken {
            switchCoordinator.removeObserver(token: token)
            switchObserverToken = nil
        }
        if let token = switchCommitObserverToken {
            switchCoordinator.removeCommitObserver(token: token)
            switchCommitObserverToken = nil
        }

        observers.removeAll()
        onInitialHydrationCompleted = nil
        onRequestOpenMainWindow = nil
        onRequestOpenMainWindowAction = nil
        onRequestOpenSettings = nil

        startupTask?.cancel()
        startupTask = nil
        for task in backgroundTasks.values {
            task.cancel()
        }
        backgroundTasks.removeAll()

        let scheduler = self.scheduler
        let switchActor = self.switchActor
        let subprocessRunner = self.subprocessRunner
        let logger = self.logger
        let pendingPersistence = self.persistenceTask
        let flag = ShutdownCompletionFlag()

        Task.detached(priority: .userInitiated) {
            if let scheduler {
                await scheduler.stop()
            }
            // Allow any active atomic switch transaction to finish before terminating leftover subprocesses.
            _ = await switchActor.drainInFlight(timeoutSeconds: 1.5)
            subprocessRunner.terminateAllActive()
            await pendingPersistence?.value
            await logger.flushAndClose()
            flag.markCompleted()
        }

        // Pump the Main RunLoop briefly so any final MainActor commit/rollback callbacks
        // from SwitchActor can settle without deadlocking the main thread.
        let deadline = Date().addingTimeInterval(2.0)
        while !flag.isCompleted && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    public func requestOpenMainWindow(
        _ section: MainWindowSection = .overview,
        pendingAction: MainWindowPendingAction? = nil
    ) {
        noteUserInteractiveActivity()
        if let onRequestOpenMainWindowAction {
            onRequestOpenMainWindowAction(section, pendingAction)
        } else {
            onRequestOpenMainWindow?(section)
        }
    }

    public func requestOpenSettings(_ tab: SettingsTab = .general) {
        noteUserInteractiveActivity()
        if let onRequestOpenSettings {
            onRequestOpenSettings(tab)
        } else {
            requestOpenMainWindow(.settings)
        }
    }

    public func noteUserInteractiveActivity() {
        let now = clock()
        lastUserInteractiveAt = now
        guard isStarted, !isShuttingDown, snapshot.isNetworkOnline, let scheduler else { return }

        var staleProviders: Set<ProviderID> = []
        for provider in ProviderID.allCases {
            guard let activeID = snapshot.committedActiveAccountIDs[provider],
                  let activeAccount = snapshot.accounts.first(where: { $0.id == activeID && $0.provider == provider }),
                  activeAccount.isEnabled,
                  activeAccount.health != .disabled,
                  !activeAccount.isQuarantined(at: now),
                  !isAccountInBackoff(activeID, at: now)
            else {
                continue
            }

            if let existingSnap = snapshot.snapshots[activeID], existingSnap.provider == provider {
                if now.timeIntervalSince(existingSnap.fetchedAt) > Self.interactiveStaleRefreshThresholdSeconds {
                    staleProviders.insert(provider)
                }
            } else {
                staleProviders.insert(provider)
            }
        }

        let targets = staleProviders.subtracting(snapshot.refreshingProviders)
        guard !targets.isEmpty else { return }

        spawnBackgroundTask {
            await scheduler.triggerManualRefresh(providers: targets)
        }
    }

    public func clearDiagnosticLogs() async {
        await logger.clearLogs()
        logger.info(category: Self.logCategory, "Diagnostic logs cleared by user.")
    }

    public func diagnosticLogDiskBytes() async -> Int {
        await logger.currentDiskBytes()
    }

    // MARK: - Switching & Desktop Advisories

    public func switchAccount(provider: ProviderID, to accountID: AccountID) {
        switchAccount(provider: provider, to: accountID, reason: .manual)
    }

    public func switchAccount(provider: ProviderID, to accountID: AccountID, reason: SwitchReason) {
        if reason == .manual {
            lastUserInteractiveAt = clock()
        }
        guard let target = snapshot.accounts.first(where: { $0.provider == provider && $0.id == accountID }),
              target.isEnabled,
              target.health != .disabled,
              !target.isQuarantined(at: Date())
        else {
            return
        }

        updateSnapshot { next in
            next.splitBrainWarnings.removeValue(forKey: provider)
            next.providerErrors.removeValue(forKey: provider)
        }

        // Synchronous <1ms optimistic switch on @MainActor; SwitchActor handles serial atomic persistence.
        switchCoordinator.requestSwitch(provider: provider, to: accountID, reason: reason)
    }

    public func dismissRollbackNotice(for provider: ProviderID) {
        switchCoordinator.clearRollbackNotice(for: provider)
    }

    public func dismissDesktopRestartAdvisory(for provider: ProviderID) {
        switchCoordinator.clearDesktopRestartAdvisory(for: provider)
        updateSnapshot { next in
            next.desktopRestartAdvisories.remove(provider)
        }
    }

    public func dismissSplitBrainWarning(for provider: ProviderID) {
        updateSnapshot { next in
            next.splitBrainWarnings.removeValue(forKey: provider)
        }
    }

    // MARK: - Launch at Login & Opt-In Switch Notifications

    public func refreshLaunchAtLoginStatus() {
        let enabled = (SMAppService.mainApp.status == .enabled)
        updateSnapshot { next in
            next.launchAtLoginEnabled = enabled
        }
    }

    public func setLaunchAtLoginEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            let redacted = LogRedactor.redact(error.localizedDescription)
            logger.warning(
                category: Self.logCategory,
                "Failed to \(enabled ? "enable" : "disable") Launch at Login: \(redacted)"
            )
        }
        refreshLaunchAtLoginStatus()
    }

    public func setEnableSwitchNotifications(_ enabled: Bool) {
        switchNotificationToggleGeneration &+= 1
        let generation = switchNotificationToggleGeneration

        if !enabled {
            updateSnapshot { next in
                next.enableSwitchNotifications = false
            }
            persistStateMutation { doc in
                doc.enableSwitchNotifications = false
            }
            return
        }

        updateSnapshot { next in
            next.enableSwitchNotifications = true
        }

        let logger = self.logger
        spawnBackgroundTask { [weak self] in
            let granted: Bool
            do {
                granted = try await Self.requestSwitchNotificationAuthorization()
            } catch {
                let redacted = LogRedactor.redact(error.localizedDescription)
                logger.warning(
                    category: Self.logCategory,
                    "Notification authorization request failed: \(redacted)"
                )
                granted = false
            }

            await MainActor.run {
                guard let self,
                      !self.isShuttingDown,
                      self.switchNotificationToggleGeneration == generation
                else {
                    return
                }
                if granted {
                    self.updateSnapshot { next in
                        next.enableSwitchNotifications = true
                    }
                    self.persistStateMutation { doc in
                        doc.enableSwitchNotifications = true
                    }
                } else {
                    self.updateSnapshot { next in
                        next.enableSwitchNotifications = false
                    }
                    self.persistStateMutation { doc in
                        doc.enableSwitchNotifications = false
                    }
                }
            }
        }
    }

    public func canAuthorizeAntigravityViaLocalCLI() async -> Bool {
        await antigravityAdapter.canAuthorizeViaLocalAgyCLI()
    }

    public func saveAntigravityOAuthClientConfig(
        channel: AntigravityOAuthClientKey,
        clientID: String,
        clientSecret: String
    ) async throws {
        let config = AntigravityOAuthClientConfig(
            clientKey: channel,
            clientID: clientID,
            clientSecret: clientSecret
        )
        try await antigravityOAuthClientStore.save(config)
        let configuredChannels = await antigravityOAuthClientStore.configuredChannels()
        updateSnapshot { next in
            next.configuredAntigravityOAuthChannels = configuredChannels
            next.providerErrors.removeValue(forKey: .antigravity)
            for account in next.accounts where account.provider == .antigravity {
                next.accountErrors.removeValue(forKey: account.id)
            }
        }
        if !snapshot.accounts(for: .antigravity).isEmpty {
            refresh(provider: .antigravity)
        }
    }

    @discardableResult
    public func importAntigravityOAuthClientConfigFile(from url: URL) async throws -> Set<AntigravityOAuthClientKey> {
        let imported = try await antigravityOAuthClientStore.importFromFile(at: url)
        let configuredChannels = await antigravityOAuthClientStore.configuredChannels()
        updateSnapshot { next in
            next.configuredAntigravityOAuthChannels = configuredChannels
            next.providerErrors.removeValue(forKey: .antigravity)
            for account in next.accounts where account.provider == .antigravity {
                next.accountErrors.removeValue(forKey: account.id)
            }
        }
        if !snapshot.accounts(for: .antigravity).isEmpty {
            refresh(provider: .antigravity)
        }
        return imported
    }

    public func restartCodexDesktopGracefully() {
        let controller = codexDesktopController
        let logger = self.logger
        spawnBackgroundTask { [weak self] in
            do {
                let restarted = try await controller.restartGracefully()
                await MainActor.run {
                    guard let self else { return }
                    if restarted {
                        self.switchCoordinator.clearDesktopRestartAdvisory(for: .codex)
                        self.updateSnapshot { next in
                            next.providerErrors.removeValue(forKey: .codex)
                        }
                    } else {
                        self.updateSnapshot { next in
                            next.providerErrors[.codex] = String(
                                localized: "Codex.app did not close within 8 seconds. Please restart Codex.app manually."
                            )
                        }
                    }
                }
            } catch {
                let message = LogRedactor.redact(error.localizedDescription)
                logger.warning(category: Self.logCategory, "Graceful Codex.app restart failed: \(message)")
                await MainActor.run {
                    self?.updateSnapshot { next in
                        next.providerErrors[.codex] = TurnaFormatting.localizedErrorMessage(for: error)
                    }
                }
            }
        }
    }

    // MARK: - Settings & Policy Mutations

    public func setProviderAutoSwitchEnabled(_ enabled: Bool, for provider: ProviderID) {
        var updated = snapshot.policy(for: provider)
        updated.isEnabled = enabled
        updatePolicy(updated, for: provider)
    }

    public func setMenuBarWindowMode(_ mode: MenuBarWindowMode) {
        let showPercentage = (mode != .off)
        updateSnapshot { next in
            next.menuBarWindowMode = mode
            next.showMenuBarPercentage = showPercentage
        }
        persistStateMutation { doc in
            doc.menuBarWindowMode = mode
            doc.showMenuBarPercentage = showPercentage
        }
    }

    public func setMenuBarProvider(_ provider: ProviderID) {
        guard snapshot.menuBarProvider != provider else { return }
        updateSnapshot { next in
            next.menuBarProvider = provider
        }
        persistStateMutation { doc in
            doc.menuBarProvider = provider
        }
    }

    public func setShowMenuBarPercentage(_ show: Bool) {
        setMenuBarWindowMode(show ? .fiveHour : .off)
    }

    public func updatePolicy(_ policy: AutoSwitchPolicy, for provider: ProviderID) {
        let previousIsEnabled = snapshot.policy(for: provider).isEnabled
        let shouldClearAutoPause = policy.isEnabled || (policy.isEnabled != previousIsEnabled)
        let removedAutoPause = shouldClearAutoPause && (splitBrainAutoPausedProviders.remove(provider) != nil)
        let updatedAutoPausedProviders = removedAutoPause ? splitBrainAutoPausedProviders : nil
        updateSnapshot { next in
            next.policies[provider] = policy
        }
        persistStateMutation { doc in
            doc.policies[provider] = policy
            if let updatedAutoPausedProviders {
                doc.splitBrainAutoPausedProviders = updatedAutoPausedProviders
            }
        }
    }

    public func setCodexAppRestartStrategy(_ strategy: CodexAppRestartStrategy) {
        updateSnapshot { next in
            next.codexAppRestartStrategy = strategy
        }
        let codex = codexAdapter
        enqueuePersistence { [stateStore, logger] in
            await codex.setRestartStrategy(strategy)
            do {
                _ = try await stateStore.updateState { doc in
                    doc.codexAppRestartStrategy = strategy
                }
            } catch {
                logger.error(category: Self.logCategory, "Failed to persist codexAppRestartStrategy: \(error.localizedDescription)")
            }
        }
    }

    public func setEnableClaudeHaikuProbe(_ enabled: Bool) {
        updateSnapshot { next in
            next.enableClaudeHaikuProbe = enabled
        }
        persistStateMutation { doc in
            doc.enableClaudeHaikuProbe = enabled
        }
    }

    public func setAutoConsumeCodexResetCredits(_ enabled: Bool) {
        updateSnapshot { next in
            next.autoConsumeCodexResetCredits = enabled
        }
        persistStateMutation { doc in
            doc.autoConsumeCodexResetCredits = enabled
        }
    }

    public func dismissImportWizard() {
        updateSnapshot { next in
            next.hasDismissedImportWizard = true
        }
        persistStateMutation { doc in
            doc.hasDismissedImportWizard = true
        }
    }

    // MARK: - Manual Refresh

    public func triggerManualRefresh(providers: Set<ProviderID> = Set(ProviderID.allCases)) {
        lastUserInteractiveAt = clock()
        guard !providers.isEmpty, let scheduler else { return }
        for account in snapshot.accounts where providers.contains(account.provider) {
            accountBackoffs.removeValue(forKey: account.id)
        }
        spawnBackgroundTask {
            await scheduler.triggerManualRefresh(providers: providers)
        }
    }

    public func refreshAll() {
        triggerManualRefresh()
    }

    public func refresh(provider: ProviderID) {
        triggerManualRefresh(providers: [provider])
    }

    // MARK: - Account Management

    public func reorderAccounts(for provider: ProviderID, orderedIDs: [AccountID]) {
        let currentProviderAccounts = snapshot.accounts(for: provider)
        guard !currentProviderAccounts.isEmpty else { return }

        var seen: Set<AccountID> = []
        var finalOrder: [AccountID] = []
        let validIDs = Set(currentProviderAccounts.map(\.id))

        for id in orderedIDs where validIDs.contains(id) {
            if seen.insert(id).inserted {
                finalOrder.append(id)
            }
        }
        for account in currentProviderAccounts where seen.insert(account.id).inserted {
            finalOrder.append(account.id)
        }

        var priorityMap: [AccountID: Int] = [:]
        let topPriority = max(100, finalOrder.count * 10)
        for (index, id) in finalOrder.enumerated() {
            priorityMap[id] = topPriority - (index * 10)
        }

        let now = Date()
        updateSnapshot { next in
            for idx in next.accounts.indices where next.accounts[idx].provider == provider {
                if let newPriority = priorityMap[next.accounts[idx].id] {
                    next.accounts[idx].priority = newPriority
                    next.accounts[idx].updatedAt = now
                }
            }
        }

        let frozenPriorityMap = priorityMap
        persistAccountsMutation(now: now) { doc in
            for idx in doc.accounts.indices where doc.accounts[idx].provider == provider {
                if let newPriority = frozenPriorityMap[doc.accounts[idx].id] {
                    doc.accounts[idx].priority = newPriority
                    doc.accounts[idx].updatedAt = now
                }
            }
        }
    }

    public func reorderAccounts(provider: ProviderID, orderedIDs: [AccountID]) {
        reorderAccounts(for: provider, orderedIDs: orderedIDs)
    }

    public func renameAccount(id: AccountID, label: String) {
        renameAccount(id: id, newLabel: label)
    }

    public func renameAccount(id: AccountID, newLabel: String) {
        let trimmed = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              snapshot.accounts.contains(where: { $0.id == id })
        else {
            return
        }

        let now = Date()
        updateSnapshot { next in
            if let idx = next.accounts.firstIndex(where: { $0.id == id }) {
                next.accounts[idx].label = trimmed
                next.accounts[idx].updatedAt = now
            }
        }

        persistAccountsMutation(now: now) { doc in
            if let idx = doc.accounts.firstIndex(where: { $0.id == id }) {
                doc.accounts[idx].label = trimmed
                doc.accounts[idx].updatedAt = now
            }
        }
    }

    public func setAccountEnabled(id: AccountID, isEnabled: Bool) {
        guard let existing = snapshot.accounts.first(where: { $0.id == id }) else {
            return
        }
        let now = Date()
        let isActive = snapshot.committedActiveAccountIDs[existing.provider] == id

        func resolvedHealth(for account: AccountProfile) -> AccountHealth {
            if !isEnabled {
                return .disabled
            }
            if account.health == .disabled {
                if account.quarantine != nil {
                    return .quarantined
                }
                return isActive ? .active : .ready
            }
            return account.health
        }

        let targetHealth = resolvedHealth(for: existing)
        if isEnabled {
            accountBackoffs.removeValue(forKey: id)
        }
        updateSnapshot { next in
            if let idx = next.accounts.firstIndex(where: { $0.id == id }) {
                next.accounts[idx].isEnabled = isEnabled
                next.accounts[idx].health = targetHealth
                next.accounts[idx].updatedAt = now
            }
            if isEnabled {
                next.accountErrors.removeValue(forKey: id)
            }
        }

        persistAccountsMutation(now: now) { doc in
            if let idx = doc.accounts.firstIndex(where: { $0.id == id }) {
                doc.accounts[idx].isEnabled = isEnabled
                doc.accounts[idx].health = targetHealth
                doc.accounts[idx].updatedAt = now
            }
        }

        if !isEnabled && isActive {
            let provider = existing.provider
            let pendingPersist = persistenceTask
            spawnBackgroundTask { [weak self] in
                await pendingPersist?.value
                _ = await self?.evaluateAutoSwitchIfEligible(for: provider, now: Date())
            }
        }
    }

    public func removeAccount(id: AccountID) {
        guard let removed = snapshot.accounts.first(where: { $0.id == id }) else {
            return
        }

        let now = Date()
        var updatedCommitted = snapshot.committedActiveAccountIDs
        let removedWasActive = (updatedCommitted[removed.provider] == id) || (snapshot.activeAccountIDs[removed.provider] == id)
        if updatedCommitted[removed.provider] == id {
            updatedCommitted.removeValue(forKey: removed.provider)
        }

        accountBackoffs.removeValue(forKey: id)
        markAccountDeleted(id)
        updateSnapshot { next in
            next.accounts.removeAll { $0.id == id }
            next.snapshots.removeValue(forKey: id)
            next.accountErrors.removeValue(forKey: id)
            if removedWasActive {
                next.activeAccountIDs.removeValue(forKey: removed.provider)
                next.committedActiveAccountIDs.removeValue(forKey: removed.provider)
            }
        }
        if removedWasActive {
            switchCoordinator.synchronizeCommittedActiveAccountIDs(updatedCommitted)
        }

        let slotID = removed.credentialSlotID
        let provider = removed.provider
        let keychain = self.keychain
        let engine = self.autoSwitchEngine
        let switchActor = self.switchActor
        let claudeAdapter = self.claudeAdapter
        let claudeHaikuAdapter = self.claudeHaikuAdapter
        let codexAdapter = self.codexAdapter
        let antigravityAdapter = self.antigravityAdapter

        enqueuePersistence { [stateStore, logger] in
            _ = await switchActor.drainInFlight(timeoutSeconds: 3.0)
            do {
                try await keychain.deleteCredentials(slotID: slotID)
            } catch {
                logger.warning(category: Self.logCategory, "Failed to delete Keychain credentials for removed account \(id.rawValue): \(error.localizedDescription)")
            }
            await claudeAdapter.purgeCachedState(for: id)
            await claudeHaikuAdapter.purgeCachedState(for: id)
            await codexAdapter.purgeCachedState(for: id)
            await antigravityAdapter.purgeCachedState(for: id)
            await engine.clearNoReturnBar(for: id)
            do {
                _ = try await stateStore.updateAccounts(now: now) { doc in
                    doc.accounts.removeAll { $0.id == id }
                }
                _ = try await stateStore.updateState(now: now) { doc in
                    doc.snapshots.removeValue(forKey: id)
                    doc.noReturnRecords.removeValue(forKey: id)
                    if doc.activeAccountIDs[provider] == id {
                        doc.activeAccountIDs.removeValue(forKey: provider)
                    }
                }
            } catch {
                logger.error(category: Self.logCategory, "Failed to persist removal of account \(id.rawValue): \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Live Sync, OAuth Login, Manual Credentials & Legacy Import

    public func syncLiveAccount(for provider: ProviderID) async throws -> AccountProfile? {
        let now = Date()
        guard var candidate = try await scanSingleLiveCandidate(for: provider, now: now) else {
            return nil
        }

        if provider == .antigravity {
            candidate = await enrichAntigravityLiveCandidateIfNeeded(candidate)
        }

        let upserted = try await mergeAndPersistImportedAccount(
            candidate: candidate,
            adoptAsActive: true,
            now: now
        )
        if provider == .antigravity {
            let syncedFingerprints = await antigravityAdapter.captureLiveFileFingerprints(for: upserted)
            liveFileFingerprints[.antigravity] = syncedFingerprints
            persistStateMutation(now: now) { doc in
                doc.liveFileFingerprints[.antigravity] = syncedFingerprints
            }
        }
        triggerManualRefresh(providers: [provider])
        return upserted
    }

    func enrichAntigravityLiveCandidateIfNeeded(
        _ candidate: DiscoveredImportCandidate
    ) async -> DiscoveredImportCandidate {
        guard candidate.profile.provider == .antigravity else {
            return candidate
        }
        let missingEmail = candidate.profile.email?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
        let missingProviderAccountID = candidate.profile.providerAccountID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
        guard (missingEmail || missingProviderAccountID),
              case let .antigravity(creds)? = candidate.credentials,
              !creds.accessToken.isEmpty,
              let userInfo = try? await antigravityAdapter.fetchUserInfo(accessToken: creds.accessToken)
        else {
            return candidate
        }

        let fetchedEmail = userInfo.email.trimmingCharacters(in: .whitespacesAndNewlines)
        let fetchedAccountID = userInfo.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let fetchedName = userInfo.name?.trimmingCharacters(in: .whitespacesAndNewlines)

        var enrichedProfile = candidate.profile
        let previousAccountID = Self.trimmedNonEmpty(enrichedProfile.providerAccountID)
        let previousLabel = enrichedProfile.label.trimmingCharacters(in: .whitespacesAndNewlines)

        if missingEmail, !fetchedEmail.isEmpty {
            enrichedProfile.email = fetchedEmail
        }
        if missingProviderAccountID, !fetchedAccountID.isEmpty {
            enrichedProfile.providerAccountID = fetchedAccountID
        }

        let isDefaultLabel = previousLabel.isEmpty
            || previousLabel == enrichedProfile.id.rawValue
            || previousLabel.hasPrefix("antigravity-live-")
            || (previousAccountID != nil && previousLabel == previousAccountID)
        if isDefaultLabel {
            if let fetchedName, !fetchedName.isEmpty {
                enrichedProfile.label = fetchedName
            } else if let resolvedEmail = Self.trimmedNonEmpty(enrichedProfile.email) {
                enrichedProfile.label = resolvedEmail
            } else if !fetchedAccountID.isEmpty {
                enrichedProfile.label = fetchedAccountID
            }
        }

        if missingEmail && missingProviderAccountID,
           (!fetchedEmail.isEmpty || !fetchedAccountID.isEmpty)
        {
            let freshID = AccountID("antigravity-\(UUID().uuidString.lowercased())")
            enrichedProfile = AccountProfile(
                id: freshID,
                provider: enrichedProfile.provider,
                label: enrichedProfile.label,
                email: enrichedProfile.email,
                plan: enrichedProfile.plan,
                isEnabled: enrichedProfile.isEnabled,
                quarantinedUntil: enrichedProfile.quarantinedUntil,
                providerAccountID: enrichedProfile.providerAccountID,
                organizationID: enrichedProfile.organizationID,
                organizationName: enrichedProfile.organizationName,
                organizationRole: enrichedProfile.organizationRole,
                workspaceRole: enrichedProfile.workspaceRole,
                subscriptionTier: enrichedProfile.subscriptionTier,
                rawTier: enrichedProfile.rawTier,
                oauthClientKey: enrichedProfile.oauthClientKey,
                credentialSlotID: nil,
                health: enrichedProfile.health,
                quarantine: enrichedProfile.quarantine,
                priority: enrichedProfile.priority,
                autoSwitchEligible: enrichedProfile.autoSwitchEligible,
                importSource: enrichedProfile.importSource,
                tokenExpiresAt: enrichedProfile.tokenExpiresAt,
                lastRefreshedAt: enrichedProfile.lastRefreshedAt,
                lastSwitchedOutAt: enrichedProfile.lastSwitchedOutAt,
                deviceProfile: enrichedProfile.deviceProfile,
                cloudCompanionProjectID: enrichedProfile.cloudCompanionProjectID,
                profileFetchedAt: enrichedProfile.profileFetchedAt,
                createdAt: enrichedProfile.createdAt,
                updatedAt: enrichedProfile.updatedAt,
                providerUserID: enrichedProfile.providerUserID
            )
        }

        return DiscoveredImportCandidate(
            profile: enrichedProfile,
            credentials: candidate.credentials,
            sourceName: candidate.sourceName,
            isCurrentlyActiveInSource: candidate.isCurrentlyActiveInSource,
            attentionMessage: candidate.attentionMessage
        )
    }

    public func syncLiveAccount(provider: ProviderID) async throws -> AccountProfile {
        guard let synced = try await syncLiveAccount(for: provider) else {
            throw ProviderAdapterError.invalidResponse(
                message: String(localized: "No active local CLI login was found for \(provider.displayName).")
            )
        }
        return synced
    }

    public func startOAuthLogin(
        provider: ProviderID,
        label: String?,
        antigravityClientKey: AntigravityOAuthClientKey?,
        reauthorizingAccountID: AccountID? = nil,
        openURL: @escaping @MainActor (URL) -> Void,
        onObservedBrowserURL: (@MainActor (URL) -> Void)? = nil
    ) async throws -> AccountProfile {
        if let reauthorizingAccountID {
            return try await performInteractiveReauthorization(
                accountID: reauthorizingAccountID,
                expectedProvider: provider,
                preferredLabel: label,
                antigravityClientKey: antigravityClientKey,
                openURL: openURL,
                onObservedBrowserURL: onObservedBrowserURL
            )
        }
        var created = try await startOAuthLogin(
            for: provider,
            antigravityClientKey: antigravityClientKey,
            reauthorizingAccountID: nil,
            openURL: openURL,
            onObservedBrowserURL: onObservedBrowserURL
        )
        if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            renameAccount(id: created.id, newLabel: label)
            created.label = label
        }
        return created
    }

    public func reauthorizeAccountInteractively(
        accountID: AccountID,
        preferredLabel: String? = nil,
        antigravityClientKey: AntigravityOAuthClientKey? = nil,
        openURL: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) },
        onObservedBrowserURL: (@MainActor (URL) -> Void)? = nil
    ) async throws -> AccountProfile {
        try await performInteractiveReauthorization(
            accountID: accountID,
            expectedProvider: nil,
            preferredLabel: preferredLabel,
            antigravityClientKey: antigravityClientKey,
            openURL: openURL,
            onObservedBrowserURL: onObservedBrowserURL
        )
    }

    public func addManualAccount(
        provider: ProviderID,
        existingAccountID: AccountID? = nil,
        label: String,
        email: String?,
        credentials: AccountCredentials,
        antigravityClientKey: AntigravityOAuthClientKey?
    ) async throws -> AccountProfile {
        switch credentials {
        case let .claude(c):
            return try await saveManualCredentials(
                provider: provider,
                existingAccountID: existingAccountID,
                label: label,
                email: email,
                accessToken: c.accessToken,
                refreshToken: c.refreshToken,
                oauthClientKey: nil
            )
        case let .codex(c):
            return try await saveManualCredentials(
                provider: provider,
                existingAccountID: existingAccountID,
                label: label,
                email: email,
                accessToken: c.accessToken,
                refreshToken: c.refreshToken,
                oauthClientKey: nil
            )
        case let .antigravity(c):
            let key = antigravityClientKey ?? AntigravityOAuthClientKey(rawValue: c.oauthClientKey)
            return try await saveManualCredentials(
                provider: provider,
                existingAccountID: existingAccountID,
                label: label,
                email: email,
                accessToken: c.accessToken,
                refreshToken: c.refreshToken,
                oauthClientKey: key
            )
        case .antigravityOAuthClient:
            throw ProviderAdapterError.unsupportedOperation(
                "OAuth client configuration cannot be stored as an account credential."
            )
        }
    }

    public func importLegacyCandidates(
        _ selectedCandidates: [DiscoveredImportCandidate]
    ) async throws -> LegacyImportSummary {
        try await executeLegacyImport(selectedCandidates: selectedCandidates)
    }

    public func startOAuthLogin(
        for provider: ProviderID,
        antigravityClientKey: AntigravityOAuthClientKey? = nil,
        reauthorizingAccountID: AccountID? = nil,
        openURL: @escaping @MainActor (URL) -> Void,
        onObservedBrowserURL: (@MainActor (URL) -> Void)? = nil
    ) async throws -> AccountProfile {
        if let reauthorizingAccountID {
            return try await performInteractiveReauthorization(
                accountID: reauthorizingAccountID,
                expectedProvider: provider,
                preferredLabel: nil,
                antigravityClientKey: antigravityClientKey,
                openURL: openURL,
                onObservedBrowserURL: onObservedBrowserURL
            )
        }

        let now = Date()
        let shouldActivateFirstAccount = snapshot.accounts(for: provider).isEmpty
            && snapshot.committedActiveAccountIDs[provider] == nil
            && snapshot.splitBrainWarnings[provider] == nil
            && !splitBrainAutoPausedProviders.contains(provider)
        let auth = try await performInteractiveOAuthAuthorization(
            for: provider,
            antigravityClientKey: antigravityClientKey,
            now: now,
            openURL: openURL,
            onObservedBrowserURL: onObservedBrowserURL
        )

        var profile = auth.profile
        profile.priority = (snapshot.accounts(for: provider).map(\.priority).min() ?? 110) - 10
        let candidate = DiscoveredImportCandidate(
            profile: profile,
            credentials: auth.credentials,
            sourceName: auth.sourceName,
            isCurrentlyActiveInSource: false
        )
        let saved = try await mergeAndPersistImportedAccount(
            candidate: candidate,
            adoptAsActive: false,
            now: Date()
        )
        if shouldActivateFirstAccount {
            switchAccount(provider: provider, to: saved.id)
        }
        triggerManualRefresh(providers: [provider])
        return saved
    }

    private func performInteractiveOAuthAuthorization(
        for provider: ProviderID,
        antigravityClientKey: AntigravityOAuthClientKey?,
        now: Date,
        openURL: @escaping @MainActor (URL) -> Void,
        onObservedBrowserURL: (@MainActor (URL) -> Void)? = nil
    ) async throws -> (profile: AccountProfile, credentials: AccountCredentials, sourceName: String) {
        switch provider {
        case .claude:
            let authResult = try await claudeAdapter.authorizeAccountInteractive(
                timeoutSeconds: 300,
                now: now
            ) { authURL in
                await MainActor.run {
                    openURL(authURL)
                }
            }
            return (
                profile: authResult.profile,
                credentials: .claude(authResult.credentials),
                sourceName: "Claude OAuth"
            )

        case .codex:
            let challenge = try await codexAdapter.startInteractiveLogin()
            openURL(challenge.authURL)

            let codexAdapter = self.codexAdapter
            let loginID = challenge.loginID
            let loginResult = try await withTaskCancellationHandler {
                try await codexAdapter.awaitLoginCompletion(loginID: loginID, now: Date())
            } onCancel: {
                Task {
                    await codexAdapter.cancelInteractiveLogin(loginID: loginID)
                }
            }
            return (
                profile: loginResult.profile,
                credentials: .codex(loginResult.credentials),
                sourceName: "Codex OAuth"
            )

        case .antigravity:
            let resolvedClientKey = antigravityClientKey ?? .enterprise
            let observedURLHandler: (@Sendable (URL) async -> Void)?
            if let onObservedBrowserURL {
                observedURLHandler = { url in
                    await MainActor.run {
                        onObservedBrowserURL(url)
                    }
                }
            } else {
                observedURLHandler = nil
            }
            let authResult = try await antigravityAdapter.authorizeAccountInteractive(
                clientKey: resolvedClientKey,
                timeoutSeconds: 300,
                onAuthorizationURL: { authURL in
                    await MainActor.run {
                        openURL(authURL)
                    }
                },
                onObservedBrowserURL: observedURLHandler
            )

            let trimmedName = authResult.userInfo.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = (trimmedName?.isEmpty == false) ? trimmedName! : authResult.userInfo.email

            let profile = AccountProfile(
                id: AccountID("antigravity-\(UUID().uuidString.lowercased())"),
                provider: .antigravity,
                label: label,
                email: authResult.userInfo.email,
                providerAccountID: Self.trimmedNonEmpty(authResult.userInfo.id),
                oauthClientKey: authResult.clientKey,
                health: .ready,
                importSource: .manual,
                tokenExpiresAt: authResult.credentials.expiresAt,
                lastRefreshedAt: now,
                deviceProfile: AntigravityDeviceProfile.generateRandom(),
                createdAt: now,
                updatedAt: now
            )
            return (
                profile: profile,
                credentials: .antigravity(authResult.credentials),
                sourceName: "Antigravity OAuth"
            )
        }
    }

    private func performInteractiveReauthorization(
        accountID: AccountID,
        expectedProvider: ProviderID?,
        preferredLabel: String?,
        antigravityClientKey: AntigravityOAuthClientKey?,
        openURL: @escaping @MainActor (URL) -> Void,
        onObservedBrowserURL: (@MainActor (URL) -> Void)? = nil
    ) async throws -> AccountProfile {
        await persistenceTask?.value

        let initialExisting: AccountProfile
        if let found = snapshot.accounts.first(where: { $0.id == accountID }) {
            initialExisting = found
        } else {
            let loadedAccounts = try await stateStore.loadAccounts()
            guard let found = loadedAccounts.accounts.first(where: { $0.id == accountID }) else {
                throw SwitchActorError.targetAccountNotFound(
                    provider: expectedProvider ?? .antigravity,
                    accountID: accountID
                )
            }
            initialExisting = found
        }

        let provider = initialExisting.provider
        if let expectedProvider, expectedProvider != provider {
            throw ProviderAdapterError.mismatchedProvider(expected: expectedProvider, actual: provider)
        }

        let resolvedClientKey: AntigravityOAuthClientKey? = provider == .antigravity
            ? (antigravityClientKey ?? initialExisting.oauthClientKey ?? .enterprise)
            : nil

        let authStartedAt = Date()
        let auth = try await performInteractiveOAuthAuthorization(
            for: provider,
            antigravityClientKey: resolvedClientKey,
            now: authStartedAt,
            openURL: openURL,
            onObservedBrowserURL: onObservedBrowserURL
        )
        let completedAt = Date()

        await persistenceTask?.value
        let persistedAccountsDoc = try await stateStore.loadAccounts()
        guard let currentExisting = persistedAccountsDoc.accounts.first(where: { $0.id == accountID })
            ?? snapshot.accounts.first(where: { $0.id == accountID })
        else {
            throw SwitchActorError.targetAccountNotFound(provider: provider, accountID: accountID)
        }
        guard currentExisting.provider == provider else {
            throw ProviderAdapterError.mismatchedProvider(expected: provider, actual: currentExisting.provider)
        }

        try Self.validateReauthorizationIdentity(
            candidate: auth.profile,
            target: currentExisting,
            allProviderAccounts: persistedAccountsDoc.accounts.filter { $0.provider == provider },
            logger: logger
        )

        let persistedStateDoc = try await stateStore.loadState()
        let isActive = snapshot.committedActiveAccountIDs[provider] == currentExisting.id
            || persistedStateDoc.activeAccountIDs[provider] == currentExisting.id
        let wasQuarantined = currentExisting.isQuarantined(at: completedAt)

        var updated = currentExisting
        if let trimmedLabel = Self.trimmedNonEmpty(preferredLabel) {
            updated.label = trimmedLabel
        } else if Self.trimmedNonEmpty(updated.label) == nil {
            updated.label = auth.profile.label
        }
        if let email = Self.trimmedNonEmpty(auth.profile.email) {
            updated.email = email
        }
        if let providerAccountID = Self.trimmedNonEmpty(auth.profile.providerAccountID) {
            updated.providerAccountID = providerAccountID
        }
        if let providerUserID = Self.trimmedNonEmpty(auth.profile.providerUserID) {
            updated.providerUserID = providerUserID
        }
        if let organizationID = Self.trimmedNonEmpty(auth.profile.organizationID) {
            updated.organizationID = organizationID
        }
        if let organizationName = Self.trimmedNonEmpty(auth.profile.organizationName) {
            updated.organizationName = organizationName
        }
        if let organizationRole = Self.trimmedNonEmpty(auth.profile.organizationRole) {
            updated.organizationRole = organizationRole
        }
        if let workspaceRole = Self.trimmedNonEmpty(auth.profile.workspaceRole) {
            updated.workspaceRole = workspaceRole
        }
        if let plan = Self.trimmedNonEmpty(auth.profile.plan) {
            updated.plan = plan
        }
        if auth.profile.subscriptionTier != .unknown {
            updated.subscriptionTier = auth.profile.subscriptionTier
        }
        if let rawTier = Self.trimmedNonEmpty(auth.profile.rawTier) {
            updated.rawTier = rawTier
        }
        if let cloudCompanionProjectID = Self.trimmedNonEmpty(auth.profile.cloudCompanionProjectID) {
            updated.cloudCompanionProjectID = cloudCompanionProjectID
        }
        if provider == .antigravity {
            updated.oauthClientKey = auth.profile.oauthClientKey ?? resolvedClientKey ?? updated.oauthClientKey
            if updated.deviceProfile == nil {
                updated.deviceProfile = auth.profile.deviceProfile ?? AntigravityDeviceProfile.generateRandom()
            }
        }
        updated.tokenExpiresAt = auth.profile.tokenExpiresAt
        updated.lastRefreshedAt = completedAt
        updated.updatedAt = completedAt
        updated.quarantine = nil
        updated.quarantinedUntil = nil
        updated.health = updated.isEnabled ? (isActive ? .active : .ready) : .disabled

        try await keychain.writeCredentials(auth.credentials, slotID: updated.credentialSlotID)

        let accountToSave = updated
        let savedAccountsDoc = try await stateStore.updateAccounts(now: completedAt) { doc in
            if let idx = doc.accounts.firstIndex(where: { $0.id == accountToSave.id }) {
                doc.accounts[idx] = accountToSave
            } else {
                doc.accounts.append(accountToSave)
            }
        }
        if wasQuarantined {
            _ = try await stateStore.updateState(now: completedAt) { doc in
                doc.snapshots.removeValue(forKey: accountToSave.id)
            }
        }

        accountBackoffs.removeValue(forKey: accountToSave.id)
        await autoSwitchEngine.clearNoReturnBar(for: accountToSave.id)
        await purgeCachedAdapterState(for: provider, accountID: accountToSave.id)

        updateSnapshot { next in
            next.accounts = savedAccountsDoc.accounts
            next.providerErrors.removeValue(forKey: provider)
            next.accountErrors.removeValue(forKey: accountToSave.id)
            next.splitBrainWarnings.removeValue(forKey: provider)
            if wasQuarantined {
                next.snapshots.removeValue(forKey: accountToSave.id)
            }
        }

        var finalAccount = savedAccountsDoc.accounts.first(where: { $0.id == accountToSave.id }) ?? accountToSave

        if snapshot.committedActiveAccountIDs[provider] == finalAccount.id,
           finalAccount.isEnabled,
           let adapter = adapters[provider]
        {
            _ = await switchActor.drainInFlight(timeoutSeconds: 3.0)
            let knownProviderAccounts = snapshot.accounts(for: provider)
            let syncTime = Date()
            do {
                let switchResult = try await adapter.performAtomicSwitch(
                    to: finalAccount,
                    knownAccounts: knownProviderAccounts,
                    now: syncTime
                )

                if !switchResult.updatedAccounts.isEmpty || !switchResult.newlyDetectedAccounts.isEmpty {
                    let updatedFromSwitch = switchResult.updatedAccounts
                    let detectedFromSwitch = switchResult.newlyDetectedAccounts
                    let activeAccountID = finalAccount.id
                    let syncedAccountsDoc = try await stateStore.updateAccounts(now: syncTime) { doc in
                        for changed in updatedFromSwitch {
                            if let idx = doc.accounts.firstIndex(where: { $0.id == changed.id }) {
                                doc.accounts[idx] = changed
                            }
                        }
                        for detected in detectedFromSwitch {
                            if let idx = doc.accounts.firstIndex(where: {
                                $0.id == detected.id || $0.deduplicationKey == detected.deduplicationKey
                            }) {
                                doc.accounts[idx] = detected
                            } else {
                                doc.accounts.append(detected)
                            }
                        }
                        if let activeIdx = doc.accounts.firstIndex(where: { $0.id == activeAccountID }) {
                            doc.accounts[activeIdx].health = doc.accounts[activeIdx].isEnabled ? .active : .disabled
                            doc.accounts[activeIdx].quarantine = nil
                            doc.accounts[activeIdx].quarantinedUntil = nil
                            doc.accounts[activeIdx].updatedAt = syncTime
                        }
                    }
                    if let refreshed = syncedAccountsDoc.accounts.first(where: { $0.id == activeAccountID }) {
                        finalAccount = refreshed
                    }
                    updateSnapshot { next in
                        next.accounts = syncedAccountsDoc.accounts
                    }
                }

                if !switchResult.liveFileFingerprints.isEmpty {
                    var mergedFingerprints = liveFileFingerprints[provider] ?? [:]
                    for (key, fp) in switchResult.liveFileFingerprints {
                        mergedFingerprints[key] = fp
                    }
                    liveFileFingerprints[provider] = mergedFingerprints
                    let fingerprintsToSave = mergedFingerprints
                    _ = try? await stateStore.updateState(now: syncTime) { doc in
                        doc.liveFileFingerprints[provider] = fingerprintsToSave
                    }
                }

                logger.info(
                    category: Self.logCategory,
                    "Synchronized live CLI credentials after re-authorizing active \(provider.rawValue) account \(finalAccount.id.rawValue)."
                )
            } catch {
                let redacted = LogRedactor.redact(error.localizedDescription)
                logger.warning(
                    category: Self.logCategory,
                    "Re-authorized active \(provider.rawValue) account \(finalAccount.id.rawValue), but live CLI sync failed: \(redacted)"
                )
                updateSnapshot { next in
                    next.providerErrors[provider] = TurnaFormatting.localizedErrorMessage(for: error)
                }
            }
        }

        triggerManualRefresh(providers: [provider])
        return finalAccount
    }

    public func saveManualCredentials(
        provider: ProviderID,
        existingAccountID: AccountID? = nil,
        label: String,
        email: String?,
        accessToken: String,
        refreshToken: String,
        oauthClientKey: AntigravityOAuthClientKey? = nil
    ) async throws -> AccountProfile {
        let trimmedAccess = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRefresh = refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccess.isEmpty || !trimmedRefresh.isEmpty else {
            throw ProviderAdapterError.invalidResponse(
                message: "At least one of accessToken or refreshToken must be provided."
            )
        }

        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEmail = email?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedEmail = (trimmedEmail?.isEmpty == false) ? trimmedEmail : nil
        let now = Date()
        let shouldActivateFirstAccount = existingAccountID == nil
            && snapshot.accounts(for: provider).isEmpty
            && snapshot.committedActiveAccountIDs[provider] == nil
            && snapshot.splitBrainWarnings[provider] == nil
            && !splitBrainAutoPausedProviders.contains(provider)

        let existingAccount: AccountProfile?
        if let existingAccountID {
            guard let found = snapshot.accounts.first(where: { $0.id == existingAccountID }) else {
                throw SwitchActorError.targetAccountNotFound(provider: provider, accountID: existingAccountID)
            }
            guard found.provider == provider else {
                throw ProviderAdapterError.mismatchedProvider(expected: provider, actual: found.provider)
            }
            existingAccount = found
        } else {
            existingAccount = nil
        }

        let resolvedClientKey: AntigravityOAuthClientKey?
        if provider == .antigravity {
            guard let key = oauthClientKey ?? existingAccount?.oauthClientKey else {
                throw ProviderAdapterError.quarantinable(
                    reason: .oauthClientMismatch,
                    message: "Antigravity requires an explicit oauthClientKey (antigravity_enterprise or antigravity_gcp)."
                )
            }
            resolvedClientKey = key
        } else {
            resolvedClientKey = nil
        }

        var profile: AccountProfile
        if var existing = existingAccount {
            if !trimmedLabel.isEmpty {
                existing.label = trimmedLabel
            }
            if let normalizedEmail {
                existing.email = normalizedEmail
            }
            if let resolvedClientKey {
                existing.oauthClientKey = resolvedClientKey
            }
            if provider == .antigravity && existing.deviceProfile == nil {
                existing.deviceProfile = AntigravityDeviceProfile.generateRandom()
            }
            existing = autoSwitchEngine.clearQuarantine(for: existing, now: now)
            if existing.isEnabled && (existing.health == .degraded || existing.health == .rateLimited) {
                let isActive = snapshot.committedActiveAccountIDs[provider] == existing.id
                existing.health = isActive ? .active : .ready
            }
            existing.lastRefreshedAt = now
            existing.updatedAt = now
            profile = existing
        } else {
            let nextPriority = (snapshot.accounts(for: provider).map(\.priority).min() ?? 110) - 10
            let resolvedLabel = !trimmedLabel.isEmpty
                ? trimmedLabel
                : (normalizedEmail ?? "\(provider.displayName) Account")
            profile = AccountProfile(
                id: AccountID("\(provider.rawValue)-\(UUID().uuidString.lowercased())"),
                provider: provider,
                label: resolvedLabel,
                email: normalizedEmail,
                oauthClientKey: resolvedClientKey,
                health: .ready,
                priority: nextPriority,
                importSource: .manual,
                lastRefreshedAt: now,
                deviceProfile: provider == .antigravity ? AntigravityDeviceProfile.generateRandom() : nil,
                createdAt: now,
                updatedAt: now
            )
        }

        let credentials: AccountCredentials
        switch provider {
        case .claude:
            credentials = .claude(
                ClaudeOAuthCredentials(
                    accessToken: trimmedAccess,
                    refreshToken: trimmedRefresh
                )
            )
        case .codex:
            credentials = .codex(
                CodexAuthCredentials(
                    accessToken: trimmedAccess,
                    refreshToken: trimmedRefresh,
                    accountID: profile.providerAccountID,
                    lastRefresh: now
                )
            )
        case .antigravity:
            credentials = .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: trimmedAccess,
                    refreshToken: trimmedRefresh,
                    oauthClientKey: resolvedClientKey?.rawValue ?? ""
                )
            )
        }

        try await keychain.writeCredentials(credentials, slotID: profile.credentialSlotID)

        let savedProfile = profile
        let updatedDoc = try await stateStore.updateAccounts(now: now) { doc in
            if let idx = doc.accounts.firstIndex(where: { $0.id == savedProfile.id }) {
                doc.accounts[idx] = savedProfile
            } else {
                doc.accounts.append(savedProfile)
            }
        }

        accountBackoffs.removeValue(forKey: savedProfile.id)
        clearDeletedAccountMark(for: savedProfile.id)
        await purgeCachedAdapterState(for: provider, accountID: savedProfile.id)
        updateSnapshot { next in
            next.accounts = updatedDoc.accounts
            next.providerErrors.removeValue(forKey: provider)
            next.accountErrors.removeValue(forKey: savedProfile.id)
        }

        if shouldActivateFirstAccount && snapshot.committedActiveAccountIDs[provider] == nil {
            switchAccount(provider: provider, to: savedProfile.id)
        }

        triggerManualRefresh(providers: [provider])
        return savedProfile
    }

    public func scanLegacyImportCandidates(
        allowInteractivePrompt: Bool = false
    ) async -> [DiscoveredImportCandidate] {
        await Self.scanAllLegacyImporters(
            homeDirectory: homeDirectory,
            antigravityEnvironment: antigravityEnvironment,
            sharedKeychainBridge: sharedKeychainBridge,
            subprocessRunner: subprocessRunner,
            allowInteractivePrompt: allowInteractivePrompt,
            logger: logger,
            now: Date()
        )
    }

    public func executeLegacyImport(
        selectedCandidates: [DiscoveredImportCandidate]
    ) async throws -> LegacyImportSummary {
        let now = Date()
        let existingDoc = try await stateStore.loadAccounts()
        let existingState = try await stateStore.loadState()
        let previouslyEmptyProviders = Set(
            ProviderID.allCases.filter { provider in
                !existingDoc.accounts.contains(where: { $0.provider == provider })
            }
        )
        let touchedProviders = Set(selectedCandidates.map(\.profile.provider))

        let merged = try await LegacyImportMerger.merge(
            candidates: selectedCandidates,
            existingAccounts: existingDoc.accounts,
            into: keychain,
            now: now
        )

        var nextAccounts = merged.accounts
        var nextActiveIDs = existingState.activeAccountIDs
        var nextPolicies = existingState.policies
        let liveAdoptedProviders = Set(merged.suggestedActiveIDs.keys)

        for (provider, suggestedID) in merged.suggestedActiveIDs {
            let hasSplitBrainState = splitBrainAutoPausedProviders.contains(provider)
                || existingState.splitBrainAutoPausedProviders.contains(provider)
                || snapshot.splitBrainWarnings[provider] != nil
            if nextActiveIDs[provider] == nil || hasSplitBrainState {
                nextActiveIDs[provider] = suggestedID
            }
        }

        // Assign distinct descending priorities per touched provider (active account highest).
        var restoredAutoPausedProviders: Set<ProviderID> = []
        for provider in touchedProviders {
            let activeID = nextActiveIDs[provider]
            let providerIndices = nextAccounts.indices.filter { nextAccounts[$0].provider == provider }
            let sortedIndices = providerIndices.sorted { lhsIdx, rhsIdx in
                let lhs = nextAccounts[lhsIdx]
                let rhs = nextAccounts[rhsIdx]
                let lhsActive = (lhs.id == activeID)
                let rhsActive = (rhs.id == activeID)
                if lhsActive != rhsActive { return lhsActive }
                if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.id.rawValue < rhs.id.rawValue
            }
            let topPriority = max(100, sortedIndices.count * 10)
            for (rank, accountIndex) in sortedIndices.enumerated() {
                nextAccounts[accountIndex].priority = topPriority - (rank * 10)
            }

            let didAdoptLiveSource = liveAdoptedProviders.contains(provider)
            let wasAutoPausedForSplitBrain = didAdoptLiveSource
                && ((splitBrainAutoPausedProviders.remove(provider) != nil)
                    || existingState.splitBrainAutoPausedProviders.contains(provider))
            if wasAutoPausedForSplitBrain {
                restoredAutoPausedProviders.insert(provider)
            }
            if previouslyEmptyProviders.contains(provider) || wasAutoPausedForSplitBrain {
                var policy = nextPolicies[provider] ?? .default
                policy.isEnabled = true
                nextPolicies[provider] = policy
            }
        }

        for (provider, activeID) in nextActiveIDs {
            for idx in nextAccounts.indices where nextAccounts[idx].provider == provider {
                if nextAccounts[idx].id == activeID,
                   nextAccounts[idx].isEnabled,
                   !nextAccounts[idx].isQuarantined(at: now)
                {
                    nextAccounts[idx].health = .active
                }
            }
        }

        let accountsToSave = nextAccounts
        let activeIDsToSave = nextActiveIDs
        let policiesToSave = nextPolicies
        let restoredAutoPausedSnapshot = restoredAutoPausedProviders
        let shouldDismissWizard = merged.summary.importedCount > 0 || merged.summary.updatedCount > 0

        let savedAccountsDoc = try await stateStore.updateAccounts(now: now) { doc in
            doc.accounts = accountsToSave
        }
        let savedStateDoc = try await stateStore.updateState(now: now) { doc in
            doc.activeAccountIDs = activeIDsToSave
            doc.policies = policiesToSave
            for provider in touchedProviders where liveAdoptedProviders.contains(provider) || previouslyEmptyProviders.contains(provider) {
                doc.liveFileFingerprints.removeValue(forKey: provider)
            }
            for provider in restoredAutoPausedSnapshot {
                doc.splitBrainAutoPausedProviders.remove(provider)
            }
            if shouldDismissWizard {
                doc.hasDismissedImportWizard = true
            }
        }

        if !restoredAutoPausedProviders.isEmpty {
            let currentNoReturn = await autoSwitchEngine.allNoReturnRecords()
            await autoSwitchEngine.restore(
                noReturnRecords: currentNoReturn,
                lastSwitchTimestamps: savedStateDoc.lastSwitchTimestamps,
                policies: savedStateDoc.policies,
                now: now
            )
            for provider in restoredAutoPausedProviders {
                await autoSwitchEngine.resetCircuitBreaker(for: provider)
                logger.info(
                    category: Self.logCategory,
                    "Automatically restored auto-switch for \(provider.rawValue) after importing account and clearing split-brain pause."
                )
            }
        }

        for provider in touchedProviders where liveAdoptedProviders.contains(provider) || previouslyEmptyProviders.contains(provider) {
            liveFileFingerprints.removeValue(forKey: provider)
        }
        for account in savedAccountsDoc.accounts where touchedProviders.contains(account.provider) {
            accountBackoffs.removeValue(forKey: account.id)
            clearDeletedAccountMark(for: account.id)
            if account.provider == .antigravity {
                await antigravityAdapter.purgeCachedState(for: account.id)
            }
        }

        switchCoordinator.synchronizeCommittedActiveAccountIDs(savedStateDoc.activeAccountIDs)
        updateSnapshot { next in
            next.accounts = savedAccountsDoc.accounts
            next.committedActiveAccountIDs = savedStateDoc.activeAccountIDs
            next.activeAccountIDs = switchCoordinator.displayedActiveAccountIDs
            next.policies = savedStateDoc.policies
            next.hasDismissedImportWizard = savedStateDoc.hasDismissedImportWizard
            for provider in touchedProviders {
                if liveAdoptedProviders.contains(provider) {
                    next.splitBrainWarnings.removeValue(forKey: provider)
                }
                next.providerErrors.removeValue(forKey: provider)
            }
            for account in savedAccountsDoc.accounts where touchedProviders.contains(account.provider) {
                next.accountErrors.removeValue(forKey: account.id)
            }
        }

        if !touchedProviders.isEmpty {
            triggerManualRefresh(providers: touchedProviders)
        }

        return merged.summary
    }

    public func exportRedactedDiagnostics() async -> String {
        let currentSnapshot = snapshot
        let auditEvents = await autoSwitchEngine.recentSplitBrainEvents()
        let rawLog = await logger.exportDiagnosticLog()

        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let releaseVersion = TurnaUpdates.bundleReleaseVersionString()
        let buildNumber = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        let updateChannel = TurnaUpdates.selectedChannel.rawValue
        let autoUpdateEnabled = TurnaUpdates.isAutoUpdateEnabled
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let timestamp = Date().formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))

        var lines: [String] = []
        lines.append("=== Turna Redacted Diagnostics ===")
        lines.append("GeneratedAt: \(timestamp)")
        lines.append("AppVersion: \(appVersion) (\(buildNumber))")
        lines.append("ReleaseVersion: \(releaseVersion)")
        lines.append("UpdateChannel: \(updateChannel)")
        lines.append("AutoUpdateEnabled: \(autoUpdateEnabled)")
        lines.append("OS: \(osVersion)")
        lines.append("NetworkOnline: \(currentSnapshot.isNetworkOnline)")
        let autoSwitchSummary = ProviderID.allCases
            .map { "\($0.rawValue)=\(currentSnapshot.policy(for: $0).isEnabled)" }
            .joined(separator: ", ")
        lines.append("AutoSwitchEnabled: \(autoSwitchSummary)")
        lines.append("ShowMenuBarPercentage: \(currentSnapshot.showMenuBarPercentage)")
        lines.append("MenuBarWindowMode: \(currentSnapshot.menuBarWindowMode.rawValue)")
        lines.append("MenuBarProvider: \(currentSnapshot.menuBarProvider.rawValue)")
        lines.append("CodexRestartStrategy: \(currentSnapshot.codexAppRestartStrategy.rawValue)")
        lines.append("EnableClaudeHaikuProbe: \(currentSnapshot.enableClaudeHaikuProbe)")
        lines.append("AutoConsumeCodexResetCredits: \(currentSnapshot.autoConsumeCodexResetCredits)")
        lines.append("EnableSwitchNotifications: \(currentSnapshot.enableSwitchNotifications)")
        lines.append("LaunchAtLoginEnabled: \(currentSnapshot.launchAtLoginEnabled)")
        lines.append("")
        lines.append("--- Providers Summary ---")

        for provider in ProviderID.allCases {
            let providerAccounts = currentSnapshot.accounts(for: provider)
            let activeID = currentSnapshot.activeAccountIDs[provider]?.rawValue ?? "none"
            let committedID = currentSnapshot.committedActiveAccountIDs[provider]?.rawValue ?? "none"
            let policy = currentSnapshot.policy(for: provider)
            let triggerPct = Int((policy.triggerRemainingFraction * 100.0).rounded())
            let hysteresisPct = Int((policy.hysteresisFraction * 100.0).rounded())
            lines.append(
                "[\(provider.rawValue)] accounts=\(providerAccounts.count) active=\(activeID) committed=\(committedID) " +
                "autoSwitch=\(policy.isEnabled) triggerRemaining<=\(triggerPct)% hysteresis>=\(hysteresisPct)% cooldown=\(Int(policy.cooldownSeconds))s"
            )
            if let err = currentSnapshot.providerErrors[provider] {
                lines.append("  lastError: \(err)")
            }
            if let warn = currentSnapshot.splitBrainWarnings[provider] {
                lines.append("  splitBrainWarning: \(warn)")
            }
            for account in providerAccounts {
                let quotaDesc: String
                if let q = currentSnapshot.snapshots[account.id] {
                    let remPct = Int((q.effectiveRemainingFraction * 100.0).rounded())
                    quotaDesc = "remaining=\(remPct)% source=\(q.source.rawValue)"
                } else {
                    quotaDesc = "remaining=unknown"
                }
                let quarantineDesc = account.quarantine.map { " quarantine=\($0.reasonCode.rawValue)" } ?? ""
                lines.append(
                    "  - id=\(account.id.rawValue) priority=\(account.priority) enabled=\(account.isEnabled) " +
                    "health=\(account.health.rawValue) tier=\(account.subscriptionTier.rawValue) \(quotaDesc)\(quarantineDesc)"
                )
            }
        }

        if !auditEvents.isEmpty {
            lines.append("")
            lines.append("--- Recent Split-Brain Audit Events ---")
            for event in auditEvents {
                let ts = event.detectedAt.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
                lines.append("[\(ts)] [\(event.provider.rawValue)] \(event.message)")
            }
        }

        lines.append("")
        lines.append("--- Diagnostic Log ---")
        lines.append(rawLog.isEmpty ? "(no log entries)" : rawLog)

        return LogRedactor.redact(lines.joined(separator: "\n"))
    }

    // MARK: - Startup Hydration & Power/Network Observers

    private func registerWorkspaceSleepWakeObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter

        let sleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { [weak self] in
                await self?.handleWillSleep()
            }
        }

        let wakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { [weak self] in
                await self?.handleDidWake()
            }
        }

        let screensSleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleScreenDisplaySleepChanged(isAsleep: true)
            }
        }

        let screensWakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleScreenDisplaySleepChanged(isAsleep: false)
            }
        }

        workspaceObservers = [sleepObserver, wakeObserver, screensSleepObserver, screensWakeObserver]

        let distributedCenter = DistributedNotificationCenter.default()
        let screenLockedObserver = distributedCenter.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleScreenLockChanged(isLocked: true)
            }
        }

        let screenUnlockedObserver = distributedCenter.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleScreenLockChanged(isLocked: false)
            }
        }

        distributedObservers = [screenLockedObserver, screenUnlockedObserver]
    }

    private func handleScreenLockChanged(isLocked: Bool) {
        guard !isShuttingDown else { return }
        isScreenLocked = isLocked
        if !isLocked {
            isDisplayAsleep = false
            lastUserInteractiveAt = clock()
        }
        logger.debug(category: Self.logCategory, "Screen lock state changed: isLocked=\(isLocked).")
    }

    private func handleScreenDisplaySleepChanged(isAsleep: Bool) {
        guard !isShuttingDown else { return }
        isDisplayAsleep = isAsleep
        logger.debug(category: Self.logCategory, "Display sleep state changed: isAsleep=\(isAsleep).")
    }

    private func handleWillSleep() async {
        guard !isShuttingDown, let scheduler else { return }
        await scheduler.willSleep()
    }

    private func handleDidWake() async {
        guard !isShuttingDown, let scheduler else { return }
        await scheduler.didWake()
    }

    private func handleNetworkStatusChanged(_ isOnline: Bool) {
        updateSnapshot { next in
            next.isNetworkOnline = isOnline
        }
    }

    private func performStartupHydration() async {
        guard !isShuttingDown else { return }

        // Clean up any stale Codex / Antigravity probe directories left by an unexpected power loss.
        _ = await codexAdapter.sweepOrphanProbeDirectories()
        _ = await antigravityAdapter.sweepOrphanRefreshDirectories(olderThanSeconds: 0)

        let loadedAccountsDoc: AccountsDocument
        do {
            loadedAccountsDoc = try await stateStore.loadAccounts()
        } catch {
            logger.warning(category: Self.logCategory, "Failed to load accounts.json on startup; starting with empty accounts: \(error.localizedDescription)")
            loadedAccountsDoc = AccountsDocument()
        }

        let loadedStateDoc: StateDocument
        do {
            loadedStateDoc = try await stateStore.loadState()
        } catch {
            logger.warning(category: Self.logCategory, "Failed to load state.json on startup; starting with default state: \(error.localizedDescription)")
            loadedStateDoc = StateDocument()
        }

        guard !Task.isCancelled, !isShuttingDown else { return }

        let now = Date()
        var hydratedAccountsDoc = loadedAccountsDoc
        var hydratedStateDoc = loadedStateDoc
        var cleanedZeroAccountProviders: Set<ProviderID> = []
        for provider in ProviderID.allCases {
            let hasAccounts = hydratedAccountsDoc.accounts.contains(where: { $0.provider == provider })
            let hasFingerprints = !(hydratedStateDoc.liveFileFingerprints[provider]?.isEmpty ?? true)
            // Recover cleanly from any earlier 0-account split-brain poisoning without overriding user toggles
            // on providers that actually have managed accounts.
            if !hasAccounts && hasFingerprints {
                hydratedStateDoc.liveFileFingerprints.removeValue(forKey: provider)
                hydratedStateDoc.splitBrainAutoPausedProviders.remove(provider)
                if var policy = hydratedStateDoc.policies[provider], !policy.isEnabled {
                    policy.isEnabled = true
                    hydratedStateDoc.policies[provider] = policy
                }
                cleanedZeroAccountProviders.insert(provider)
            }
        }

        var didPersistStartupState = false
        if hydratedStateDoc.legacyRepairVersion < StateDocument.currentLegacyRepairVersion {
            if hydratedAccountsDoc.accounts.isEmpty {
                hydratedStateDoc.legacyRepairVersion = StateDocument.currentLegacyRepairVersion
                let updatedStateSnapshot = hydratedStateDoc
                do {
                    hydratedStateDoc = try await stateStore.updateState(now: now) { doc in
                        doc.liveFileFingerprints = updatedStateSnapshot.liveFileFingerprints
                        doc.splitBrainAutoPausedProviders = updatedStateSnapshot.splitBrainAutoPausedProviders
                        doc.policies = updatedStateSnapshot.policies
                        doc.legacyRepairVersion = StateDocument.currentLegacyRepairVersion
                    }
                    didPersistStartupState = true
                } catch {
                    logger.warning(
                        category: Self.logCategory,
                        "Failed to stamp legacyRepairVersion on empty startup state: \(error.localizedDescription)"
                    )
                }
            } else {
                do {
                    // (a) Restore auto-switch policies only when Turna explicitly recorded a split-brain
                    // auto-pause while a managed active account is already selected, preserving user toggles.
                    for provider in ProviderID.allCases {
                        let hasAccounts = hydratedAccountsDoc.accounts.contains(where: { $0.provider == provider })
                        if hasAccounts,
                           hydratedStateDoc.policies[provider]?.isEnabled == false,
                           hydratedStateDoc.splitBrainAutoPausedProviders.contains(provider),
                           hydratedStateDoc.activeAccountIDs[provider] != nil
                        {
                            var policy = hydratedStateDoc.policies[provider] ?? .default
                            policy.isEnabled = true
                            hydratedStateDoc.policies[provider] = policy
                            hydratedStateDoc.splitBrainAutoPausedProviders.remove(provider)
                        }
                    }

                    // (b) Remove stale cached snapshots affected by the legacy "five_hour bucket missing or null" error.
                    hydratedStateDoc.snapshots = hydratedStateDoc.snapshots.filter { _, snap in
                        !(snap.partialError?.contains("five_hour bucket missing or null") == true)
                    }

                    // (c) Re-scan legacy importers for providers with legacy-imported accounts;
                    // keep all matches to existing accounts plus enabled unmatched new candidates.
                    let legacySources: Set<AccountImportSource> = [.claudeSwap, .codexSwitcher, .antigravityTools]
                    let legacyProviders = Set(
                        hydratedAccountsDoc.accounts
                            .filter { legacySources.contains($0.importSource) }
                            .map(\.provider)
                    )
                    var touchedProviders = legacyProviders

                    if !legacyProviders.isEmpty {
                        let scannedCandidates = await Self.scanLegacyImporters(
                            for: legacyProviders,
                            homeDirectory: homeDirectory,
                            antigravityEnvironment: antigravityEnvironment,
                            sharedKeychainBridge: sharedKeychainBridge,
                            subprocessRunner: subprocessRunner,
                            allowInteractivePrompt: false,
                            logger: logger,
                            now: now
                        )
                        let existingAccounts = hydratedAccountsDoc.accounts
                        let filteredCandidates = scannedCandidates.filter { candidate in
                            LegacyImportMerger.matchesExistingAccount(candidate.profile, in: existingAccounts)
                                || candidate.profile.isEnabled
                        }
                        if !filteredCandidates.isEmpty {
                            let merged = try await LegacyImportMerger.merge(
                                candidates: filteredCandidates,
                                existingAccounts: existingAccounts,
                                into: keychain,
                                now: now,
                                repairLegacyDisabledQuarantined: true
                            )
                            hydratedAccountsDoc.accounts = merged.accounts
                            for (provider, suggestedID) in merged.suggestedActiveIDs where hydratedStateDoc.activeAccountIDs[provider] == nil {
                                hydratedStateDoc.activeAccountIDs[provider] = suggestedID
                            }
                            touchedProviders.formUnion(filteredCandidates.map(\.profile.provider))
                        }
                    }

                    // (d) Normalize tied priorities per touched provider (active highest),
                    // reset .degraded accounts without cached snapshots to .active/.ready,
                    // and clear stale liveFileFingerprints for touched providers.
                    for provider in touchedProviders {
                        let providerIndices = hydratedAccountsDoc.accounts.indices.filter {
                            hydratedAccountsDoc.accounts[$0].provider == provider
                        }
                        let distinctPriorities = Set(providerIndices.map { hydratedAccountsDoc.accounts[$0].priority })
                        if providerIndices.count > 1 && distinctPriorities.count < providerIndices.count {
                            let activeID = hydratedStateDoc.activeAccountIDs[provider]
                            let sortedIndices = providerIndices.sorted { lhsIdx, rhsIdx in
                                let lhs = hydratedAccountsDoc.accounts[lhsIdx]
                                let rhs = hydratedAccountsDoc.accounts[rhsIdx]
                                let lhsActive = (lhs.id == activeID)
                                let rhsActive = (rhs.id == activeID)
                                if lhsActive != rhsActive { return lhsActive }
                                if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
                                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                                return lhs.id.rawValue < rhs.id.rawValue
                            }
                            let topPriority = max(100, sortedIndices.count * 10)
                            for (rank, accountIndex) in sortedIndices.enumerated() {
                                hydratedAccountsDoc.accounts[accountIndex].priority = topPriority - (rank * 10)
                                hydratedAccountsDoc.accounts[accountIndex].updatedAt = now
                            }
                        }

                        hydratedStateDoc.liveFileFingerprints.removeValue(forKey: provider)
                    }

                    for idx in hydratedAccountsDoc.accounts.indices {
                        let account = hydratedAccountsDoc.accounts[idx]
                        if account.health == .degraded,
                           account.isEnabled,
                           !account.isQuarantined(at: now),
                           hydratedStateDoc.snapshots[account.id] == nil
                        {
                            let isActive = hydratedStateDoc.activeAccountIDs[account.provider] == account.id
                            hydratedAccountsDoc.accounts[idx].health = isActive ? .active : .ready
                            hydratedAccountsDoc.accounts[idx].updatedAt = now
                        }
                    }

                    hydratedStateDoc.legacyRepairVersion = StateDocument.currentLegacyRepairVersion
                    let repairedAccounts = hydratedAccountsDoc.accounts
                    let repairedState = hydratedStateDoc

                    hydratedAccountsDoc = try await stateStore.updateAccounts(now: now) { doc in
                        doc.accounts = repairedAccounts
                    }
                    hydratedStateDoc = try await stateStore.updateState(now: now) { doc in
                        doc.activeAccountIDs = repairedState.activeAccountIDs
                        doc.snapshots = repairedState.snapshots
                        doc.policies = repairedState.policies
                        doc.liveFileFingerprints = repairedState.liveFileFingerprints
                        doc.splitBrainAutoPausedProviders = repairedState.splitBrainAutoPausedProviders
                        doc.legacyRepairVersion = StateDocument.currentLegacyRepairVersion
                    }
                    didPersistStartupState = true
                    logger.info(
                        category: Self.logCategory,
                        "Completed one-time startup legacy repair v\(StateDocument.currentLegacyRepairVersion) (\(hydratedAccountsDoc.accounts.count) accounts)."
                    )
                } catch {
                    logger.warning(
                        category: Self.logCategory,
                        "One-time startup legacy repair failed; will retry next launch: \(error.localizedDescription)"
                    )
                }
            }
        }

        if !cleanedZeroAccountProviders.isEmpty && !didPersistStartupState {
            let cleanedProviders = cleanedZeroAccountProviders
            let updatedPolicies = hydratedStateDoc.policies
            persistStateMutation(now: now) { doc in
                for provider in cleanedProviders {
                    doc.liveFileFingerprints.removeValue(forKey: provider)
                    doc.splitBrainAutoPausedProviders.remove(provider)
                    if let policy = updatedPolicies[provider] {
                        doc.policies[provider] = policy
                    }
                }
            }
        }

        if hydratedStateDoc.keychainPartitionRepairVersion < StateDocument.currentKeychainPartitionRepairVersion {
            var shouldStampRepairVersion = true
            if let activeAGID = hydratedStateDoc.activeAccountIDs[.antigravity],
               let activeAGAccount = hydratedAccountsDoc.accounts.first(where: { $0.id == activeAGID })
            {
                do {
                    let repaired = try await antigravityAdapter.repairLiveKeychainPartitionIfMatching(
                        activeAccount: activeAGAccount,
                        now: now
                    )
                    if repaired {
                        logger.info(
                            category: Self.logCategory,
                            "Repaired live Antigravity Keychain XARA partition via /usr/bin/security."
                        )
                    }
                } catch {
                    shouldStampRepairVersion = false
                    logger.warning(
                        category: Self.logCategory,
                        "Antigravity Keychain partition repair deferred to next launch: \(error.localizedDescription)"
                    )
                }
            }
            if shouldStampRepairVersion {
                hydratedStateDoc.keychainPartitionRepairVersion = StateDocument.currentKeychainPartitionRepairVersion
                if let updated = try? await stateStore.updateState(now: now, { doc in
                    doc.keychainPartitionRepairVersion = StateDocument.currentKeychainPartitionRepairVersion
                }) {
                    hydratedStateDoc = updated
                }
            }
        }

        guard !Task.isCancelled, !isShuttingDown else { return }

        await autoSwitchEngine.restore(
            noReturnRecords: hydratedStateDoc.noReturnRecords,
            lastSwitchTimestamps: hydratedStateDoc.lastSwitchTimestamps,
            policies: hydratedStateDoc.policies,
            now: now
        )
        await codexAdapter.setRestartStrategy(hydratedStateDoc.codexAppRestartStrategy)

        liveFileFingerprints = hydratedStateDoc.liveFileFingerprints
        splitBrainAutoPausedProviders = hydratedStateDoc.splitBrainAutoPausedProviders
        hydrateConsumedResetCreditKeys(hydratedStateDoc.consumedResetCreditKeys)
        switchCoordinator.synchronizeCommittedActiveAccountIDs(hydratedStateDoc.activeAccountIDs)

        let oauthStore = antigravityOAuthClientStore
        let configuredAntigravityChannels = await Task.detached(priority: .utility) {
            _ = try? await oauthStore.migrateToKeychainIfNeeded()
            return await oauthStore.configuredChannels()
        }.value

        let resolvedInitialMenuBarProvider: ProviderID
        if let persistedProvider = hydratedStateDoc.menuBarProvider {
            resolvedInitialMenuBarProvider = persistedProvider
        } else if let firstWithAccounts = ProviderID.allCases.first(where: { provider in
            hydratedAccountsDoc.accounts.contains(where: { $0.provider == provider })
        }) {
            resolvedInitialMenuBarProvider = firstWithAccounts
        } else {
            resolvedInitialMenuBarProvider = .claude
        }

        let identityMismatchAccountIDs = Set(
            hydratedAccountsDoc.accounts
                .filter { Self.isCredentialIdentityMismatch($0.quarantine) }
                .map(\.id)
        )
        var purgedStartupSnapshots = false
        for accountID in identityMismatchAccountIDs where hydratedStateDoc.snapshots.removeValue(forKey: accountID) != nil {
            purgedStartupSnapshots = true
        }
        if purgedStartupSnapshots {
            let idsToPurge = identityMismatchAccountIDs
            persistStateMutation(now: now) { doc in
                for accountID in idsToPurge {
                    doc.snapshots.removeValue(forKey: accountID)
                }
            }
        }

        // Self-heal Claude accounts whose persisted subscriptionTier was previously poisoned
        // to .free/.unknown while account.plan still records a paid Claude plan.
        var repairedClaudeAccountTiers: [AccountID: SubscriptionTier] = [:]
        var repairedClaudeSnapshotTiers: [AccountID: SubscriptionTier] = [:]
        for idx in hydratedAccountsDoc.accounts.indices {
            let account = hydratedAccountsDoc.accounts[idx]
            guard account.provider == .claude,
                  let paidTier = Self.inferredPaidClaudeTierFromPlan(
                      plan: account.plan,
                      rawTier: account.rawTier
                  )
            else {
                continue
            }

            let resolvedTier: SubscriptionTier
            if account.subscriptionTier == .free || account.subscriptionTier == .unknown {
                hydratedAccountsDoc.accounts[idx].subscriptionTier = paidTier
                hydratedAccountsDoc.accounts[idx].profileFetchedAt = nil
                hydratedAccountsDoc.accounts[idx].updatedAt = now
                repairedClaudeAccountTiers[account.id] = paidTier
                resolvedTier = paidTier
            } else {
                resolvedTier = account.subscriptionTier
            }

            if let existingSnap = hydratedStateDoc.snapshots[account.id],
               existingSnap.provider == .claude,
               existingSnap.tier == .free || existingSnap.tier == .unknown
            {
                hydratedStateDoc.snapshots[account.id] = QuotaSnapshot(
                    accountID: existingSnap.accountID,
                    provider: existingSnap.provider,
                    fetchedAt: existingSnap.fetchedAt,
                    primaryWindow: existingSnap.primaryWindow,
                    secondaryWindow: existingSnap.secondaryWindow,
                    modelBuckets: existingSnap.modelBuckets,
                    poolQuotas: existingSnap.poolQuotas,
                    tier: resolvedTier,
                    rawTier: existingSnap.rawTier,
                    resetCredits: existingSnap.resetCredits,
                    extraUsage: existingSnap.extraUsage,
                    source: existingSnap.source,
                    partialError: existingSnap.partialError
                )
                repairedClaudeSnapshotTiers[account.id] = resolvedTier
            }
        }

        if !repairedClaudeAccountTiers.isEmpty || !repairedClaudeSnapshotTiers.isEmpty {
            let store = self.stateStore
            let logger = self.logger
            let repairedTiersByAccountID = repairedClaudeAccountTiers
            let repairedSnapshotTiersByAccountID = repairedClaudeSnapshotTiers
            await runSerializedPersistence {
                if !repairedTiersByAccountID.isEmpty {
                    do {
                        _ = try await store.updateAccounts(now: now) { doc in
                            for idx in doc.accounts.indices {
                                let account = doc.accounts[idx]
                                if account.provider == .claude,
                                   let paidTier = repairedTiersByAccountID[account.id],
                                   account.subscriptionTier == .free || account.subscriptionTier == .unknown
                                {
                                    doc.accounts[idx].subscriptionTier = paidTier
                                    doc.accounts[idx].profileFetchedAt = nil
                                    doc.accounts[idx].updatedAt = now
                                }
                            }
                        }
                    } catch {
                        logger.error(
                            category: Self.logCategory,
                            "Failed to persist self-healed Claude accounts on startup: \(error.localizedDescription)"
                        )
                    }
                }
                if !repairedSnapshotTiersByAccountID.isEmpty {
                    do {
                        _ = try await store.updateState(now: now) { doc in
                            for (accountID, repairedTier) in repairedSnapshotTiersByAccountID {
                                if let current = doc.snapshots[accountID],
                                   current.provider == .claude,
                                   current.tier == .free || current.tier == .unknown
                                {
                                    doc.snapshots[accountID] = QuotaSnapshot(
                                        accountID: current.accountID,
                                        provider: current.provider,
                                        fetchedAt: current.fetchedAt,
                                        primaryWindow: current.primaryWindow,
                                        secondaryWindow: current.secondaryWindow,
                                        modelBuckets: current.modelBuckets,
                                        poolQuotas: current.poolQuotas,
                                        tier: repairedTier,
                                        rawTier: current.rawTier,
                                        resetCredits: current.resetCredits,
                                        extraUsage: current.extraUsage,
                                        source: current.source,
                                        partialError: current.partialError
                                    )
                                }
                            }
                        }
                    } catch {
                        logger.error(
                            category: Self.logCategory,
                            "Failed to persist self-healed Claude snapshots on startup: \(error.localizedDescription)"
                        )
                    }
                }
            }
            logger.info(
                category: Self.logCategory,
                "Self-healed \(repairedClaudeAccountTiers.count) Claude account(s) and \(repairedClaudeSnapshotTiers.count) cached snapshot(s) on startup."
            )
            guard !Task.isCancelled, !isShuttingDown else { return }
        }

        // Normalize cached Antigravity snapshots so top-level primary/secondary windows anchor on
        // Gemini first (falling back to the first pool only when no Gemini pool exists) before
        // the first network refresh completes.
        var repairedAntigravitySnapshotIDs: Set<AccountID> = []
        for (accountID, existingSnap) in hydratedStateDoc.snapshots {
            if let normalized = Self.normalizedAntigravityQuotaSnapshot(existingSnap) {
                hydratedStateDoc.snapshots[accountID] = normalized
                repairedAntigravitySnapshotIDs.insert(accountID)
            }
        }
        if !repairedAntigravitySnapshotIDs.isEmpty {
            let idsToRepair = repairedAntigravitySnapshotIDs
            persistStateMutation(now: now) { doc in
                for accountID in idsToRepair {
                    if let current = doc.snapshots[accountID],
                       let normalized = Self.normalizedAntigravityQuotaSnapshot(current)
                    {
                        doc.snapshots[accountID] = normalized
                    }
                }
            }
            logger.info(
                category: Self.logCategory,
                "Normalized \(repairedAntigravitySnapshotIDs.count) cached Antigravity snapshot(s) to Gemini-first windows on startup."
            )
        }

        let initialLaunchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)

        updateSnapshot { next in
            next.accounts = hydratedAccountsDoc.accounts
            next.committedActiveAccountIDs = hydratedStateDoc.activeAccountIDs
            next.activeAccountIDs = switchCoordinator.displayedActiveAccountIDs
            next.snapshots = hydratedStateDoc.snapshots
            next.policies = hydratedStateDoc.policies
            next.showMenuBarPercentage = hydratedStateDoc.menuBarWindowMode != .off
            next.menuBarWindowMode = hydratedStateDoc.menuBarWindowMode
            next.menuBarProvider = resolvedInitialMenuBarProvider
            next.codexAppRestartStrategy = hydratedStateDoc.codexAppRestartStrategy
            next.enableClaudeHaikuProbe = hydratedStateDoc.enableClaudeHaikuProbe
            next.autoConsumeCodexResetCredits = hydratedStateDoc.autoConsumeCodexResetCredits
            next.hasDismissedImportWizard = hydratedStateDoc.hasDismissedImportWizard
            next.configuredAntigravityOAuthChannels = configuredAntigravityChannels
            next.enableSwitchNotifications = hydratedStateDoc.enableSwitchNotifications
            next.launchAtLoginEnabled = initialLaunchAtLoginEnabled
        }

        hasCompletedInitialHydration = true
        onInitialHydrationCompleted?(self.snapshot)

        logger.info(
            category: Self.logCategory,
            "Hydrated TurnaRuntime (\(hydratedAccountsDoc.accounts.count) accounts, \(hydratedStateDoc.snapshots.count) cached snapshots)."
        )

        guard !Task.isCancelled, !isShuttingDown, let scheduler else { return }
        await scheduler.start()
    }

    // MARK: - Optimistic Switch Coordinator Callbacks

    private func applyOptimisticSwitchSnapshot(_ optimistic: OptimisticSwitchSnapshot) {
        for (provider, notice) in optimistic.rollbackNotices {
            if lastReportedRollbackGenerations[provider] != notice.generation {
                lastReportedRollbackGenerations[provider] = notice.generation
                let engine = autoSwitchEngine
                let store = stateStore
                let failedID = notice.failedTargetID
                let noticeIndicatesIdentityMismatch = notice.message.localizedCaseInsensitiveContains("identity mismatch")
                spawnBackgroundTask { [weak self] in
                    await engine.recordSwitchRolledBack(
                        provider: provider,
                        failedCandidateID: failedID,
                        now: notice.occurredAt
                    )
                    let persistedAccounts = try? await store.loadAccounts()
                    let updatedAccount = persistedAccounts?.accounts.first(where: { $0.id == failedID })
                    let shouldPurgeSnapshot = noticeIndicatesIdentityMismatch
                        || Self.isCredentialIdentityMismatch(updatedAccount?.quarantine)
                    if shouldPurgeSnapshot {
                        _ = try? await store.updateState(now: notice.occurredAt) { doc in
                            doc.snapshots.removeValue(forKey: failedID)
                        }
                    }
                    guard updatedAccount != nil || shouldPurgeSnapshot else { return }
                    await MainActor.run {
                        guard let self else { return }
                        let committedActiveID = self.snapshot.committedActiveAccountIDs[provider]
                        self.updateSnapshot { next in
                            if let updatedAccount,
                               let idx = next.accounts.firstIndex(where: { $0.id == failedID })
                            {
                                Self.applyBackgroundAccountPatch(
                                    from: updatedAccount,
                                    to: &next.accounts[idx],
                                    isActive: next.accounts[idx].id == committedActiveID
                                )
                            }
                            if shouldPurgeSnapshot {
                                next.snapshots.removeValue(forKey: failedID)
                            }
                        }
                    }
                }
            }
        }

        updateSnapshot { next in
            next.committedActiveAccountIDs = optimistic.committedActiveAccountIDs
            next.activeAccountIDs = optimistic.displayedActiveAccountIDs
            next.switchingStates = optimistic.switchingStates
            next.rollbackNotices = optimistic.rollbackNotices
            next.desktopRestartAdvisories = optimistic.desktopRestartAdvisories
        }
    }

    private func handleSwitchCommitted(_ event: SwitchCommitEvent) {
        let policy = snapshot.policy(for: event.provider)
        let previousSnapshot = event.previousAccountID.flatMap { snapshot.snapshots[$0] }
        let engine = autoSwitchEngine
        let store = stateStore
        let scheduler = self.scheduler
        let logger = self.logger

        spawnBackgroundTask { [weak self] in
            await engine.recordSwitchCommitted(
                provider: event.provider,
                from: event.previousAccountID,
                to: event.activeAccountID,
                reason: event.reason,
                previousActiveSnapshot: previousSnapshot,
                policy: policy,
                now: event.committedAt
            )

            let refreshedAccounts = try? await store.loadAccounts()
            let refreshedState = try? await store.loadState()

            let (activeWasDeleted, didRestoreSplitBrainPause, switchNotification): (Bool, Bool, (title: String, body: String)?) = await MainActor.run {
                guard let self else { return (true, false, nil) }
                if let refreshedState {
                    self.liveFileFingerprints = refreshedState.liveFileFingerprints
                }
                let deleted = self.deletedAccountIDs.contains(event.activeAccountID)
                let wasAutoPaused = !deleted && (
                    (self.splitBrainAutoPausedProviders.remove(event.provider) != nil)
                        || (refreshedState?.splitBrainAutoPausedProviders.contains(event.provider) ?? false)
                )
                var restoredPolicy: AutoSwitchPolicy?
                if wasAutoPaused {
                    var policyToRestore = self.snapshot.policy(for: event.provider)
                    policyToRestore.isEnabled = true
                    restoredPolicy = policyToRestore
                }
                self.updateSnapshot { next in
                    if let refreshedAccounts {
                        let provider = event.provider
                        let currentIDs = Set(next.accounts.map(\.id))
                        let latestActiveID = deleted ? nil : next.committedActiveAccountIDs[provider]
                        for loaded in refreshedAccounts.accounts where loaded.provider == provider {
                            guard !self.deletedAccountIDs.contains(loaded.id) else { continue }
                            if let idx = next.accounts.firstIndex(where: { $0.id == loaded.id }) {
                                Self.applyBackgroundAccountPatch(
                                    from: loaded,
                                    to: &next.accounts[idx],
                                    isActive: next.accounts[idx].id == latestActiveID
                                )
                                if let lastSwitchedOutAt = loaded.lastSwitchedOutAt {
                                    next.accounts[idx].lastSwitchedOutAt = lastSwitchedOutAt
                                }
                            } else if !currentIDs.contains(loaded.id) {
                                next.accounts.append(loaded)
                            }
                        }
                    }
                    if deleted {
                        if next.committedActiveAccountIDs[event.provider] == event.activeAccountID {
                            next.committedActiveAccountIDs.removeValue(forKey: event.provider)
                        }
                        if next.activeAccountIDs[event.provider] == event.activeAccountID {
                            next.activeAccountIDs.removeValue(forKey: event.provider)
                        }
                    }
                    if let restoredPolicy {
                        next.policies[event.provider] = restoredPolicy
                    }
                    next.providerErrors.removeValue(forKey: event.provider)
                    next.splitBrainWarnings.removeValue(forKey: event.provider)
                }
                if let restoredPolicy {
                    let frozenAutoPaused = self.splitBrainAutoPausedProviders
                    self.persistStateMutation(now: event.committedAt) { doc in
                        doc.policies[event.provider] = restoredPolicy
                        doc.splitBrainAutoPausedProviders = frozenAutoPaused
                    }
                }
                if deleted && self.switchCoordinator.committedActiveAccountIDs[event.provider] == event.activeAccountID {
                    var cleaned = self.switchCoordinator.committedActiveAccountIDs
                    cleaned.removeValue(forKey: event.provider)
                    self.switchCoordinator.synchronizeCommittedActiveAccountIDs(cleaned)
                }

                let notificationPayload: (title: String, body: String)?
                if !deleted, event.reason != .manual, self.snapshot.enableSwitchNotifications {
                    let targetAccount = self.snapshot.accounts.first(where: { $0.id == event.activeAccountID })
                    let title = String(localized: "Turna Switched Account")
                    let body: String
                    if let safeLabel = targetAccount.flatMap(Self.safeNotificationLabel(for:)) {
                        body = String(localized: "\(event.provider.displayName) switched to \(safeLabel).")
                    } else {
                        body = String(localized: "\(event.provider.displayName) switched to another account.")
                    }
                    notificationPayload = (title: title, body: body)
                } else {
                    notificationPayload = nil
                }

                return (deleted, wasAutoPaused, notificationPayload)
            }

            if didRestoreSplitBrainPause {
                await engine.resetCircuitBreaker(for: event.provider)
                logger.info(
                    category: Self.logCategory,
                    "Automatically restored auto-switch for \(event.provider.rawValue) after explicit switch cleared split-brain pause."
                )
            }

            if let switchNotification {
                await Self.postRedactedNotificationIfAuthorized(
                    identifier: "turna.autoswitch.\(event.provider.rawValue).\(event.generation)",
                    title: switchNotification.title,
                    body: switchNotification.body,
                    logger: logger
                )
            }

            if !activeWasDeleted, let scheduler {
                await scheduler.notifyAccountSwitched(provider: event.provider)
            }
            logger.debug(
                category: Self.logCategory,
                "Post-commit sync completed for \(event.provider.rawValue) -> \(event.activeAccountID.rawValue)."
            )
        }
    }

    // MARK: - Refresh Pipeline & AutoSwitch Execution

    private func handleScheduledRefresh(
        provider: ProviderID,
        reason: RefreshTriggerReason,
        now: Date
    ) async throws {
        guard !isShuttingDown, let adapter = adapters[provider] else { return }

        setProviderRefreshing(provider, isRefreshing: true)
        var shouldClearRefreshing = true
        defer {
            if shouldClearRefreshing {
                setProviderRefreshing(provider, isRefreshing: false)
            }
        }

        // 1. Guard 0-account providers BEFORE Split-Brain observation so unconfigured providers
        // never fire false split-brain warnings or disable auto-switch policies.
        guard !snapshot.accounts(for: provider).isEmpty else {
            updateSnapshot { next in
                next.providerErrors.removeValue(forKey: provider)
                next.splitBrainWarnings.removeValue(forKey: provider)
            }
            return
        }

        // 2. Split-Brain Guard: observe external live state when no Turna switch is in flight.
        if snapshot.switchingStates[provider] == nil {
            await reconcileExternalLiveStateIfChanged(provider: provider, adapter: adapter, now: now)
        }

        // 3. Capture working state after any external live-state reconciliation.
        var workingAccounts = snapshot.accounts(for: provider)
        guard !workingAccounts.isEmpty else {
            updateSnapshot { next in
                next.providerErrors.removeValue(forKey: provider)
            }
            return
        }

        if reason == .manualUserRefresh {
            for account in workingAccounts {
                accountBackoffs.removeValue(forKey: account.id)
            }
        }

        let currentActiveID = snapshot.committedActiveAccountIDs[provider]
        let policy = snapshot.policy(for: provider)
        let enableClaudeHaikuProbe = snapshot.enableClaudeHaikuProbe
        let autoConsumeCodexResetCredits = snapshot.autoConsumeCodexResetCredits
        let existingSnapshots = snapshot.snapshots
        var updatedSnapshots = existingSnapshots
        var mutatedAccountsByID: [AccountID: AccountProfile] = [:]
        var succeededAccountIDs: Set<AccountID> = []
        var failedAccountErrors: [AccountID: String] = [:]
        var purgedSnapshotAccountIDs: Set<AccountID> = []
        var clearedProjectIDAccountIDs: Set<AccountID> = []
        var newlyConsumedResetKeys: [String] = []
        var activeTransientError: ProviderAdapterError?
        var activeSucceeded = false
        var activeFailureMessage: String?

        let accountsToPoll = await selectAccountsToPoll(
            provider: provider,
            accounts: workingAccounts,
            activeAccountID: currentActiveID,
            snapshots: existingSnapshots,
            policy: policy,
            reason: reason,
            now: now
        )

        // 4. Poll active and due candidate accounts without ever opening browsers or login dialogs.
        for account in accountsToPoll {
            try Task.checkCancellation()
            let isActive = (account.id == currentActiveID)
            var currentAccount = mutatedAccountsByID[account.id] ?? account

            // Opportunistically enrich Claude account profile metadata (6-hour cache inside ClaudeAdapter).
            if provider == .claude {
                if let enriched = try? await claudeAdapter.fetchProfileIfNeeded(
                    for: currentAccount,
                    force: false,
                    now: now
                ), enriched != currentAccount {
                    currentAccount = enriched
                    mutatedAccountsByID[currentAccount.id] = currentAccount
                }
            }

            do {
                var quota = try await fetchQuotaWithFallback(
                    provider: provider,
                    account: currentAccount,
                    enableClaudeHaikuProbe: enableClaudeHaikuProbe,
                    now: now
                )

                // Optional idempotent Codex reset credit consumption (4-gate checked inside CodexAdapter).
                if provider == .codex,
                   autoConsumeCodexResetCredits,
                   quota.resetCredits?.autoConsumeEligible == true
                {
                    if let consumeResult = try? await codexAdapter.consumeResetCreditIfEligible(
                        for: currentAccount,
                        snapshot: quota,
                        autoConsumeEnabled: true,
                        consumedKeys: consumedResetCreditKeys,
                        now: now
                    ), consumeResult.consumed {
                        if let key = consumeResult.idempotencyKey {
                            recordConsumedResetCreditKey(key)
                            newlyConsumedResetKeys.append(key)
                        }
                        if let refreshedQuota = consumeResult.updatedSnapshot {
                            quota = refreshedQuota
                        }
                    }
                }

                updatedSnapshots[currentAccount.id] = quota
                accountBackoffs.removeValue(forKey: currentAccount.id)
                succeededAccountIDs.insert(currentAccount.id)

                var updatedProfile = currentAccount
                let antigravityMetadata: AntigravityCodeAssistMetadata? = provider == .antigravity
                    ? await antigravityAdapter.cachedCodeAssistMetadata(for: currentAccount.id)
                    : nil
                let shouldPersistAntigravityTier = provider != .antigravity
                    || antigravityMetadata?.hasIdentifiableTier != false
                    || updatedProfile.subscriptionTier == .unknown

                if shouldPersistAntigravityTier, let rawTier = quota.rawTier, !rawTier.isEmpty {
                    updatedProfile.rawTier = rawTier
                }
                if quota.tier != .unknown && shouldPersistAntigravityTier {
                    if provider == .claude,
                       quota.tier == .free,
                       let inferredPaidTier = Self.inferredPaidClaudeTierFromPlan(
                           plan: updatedProfile.plan,
                           rawTier: updatedProfile.rawTier
                       )
                    {
                        if updatedProfile.subscriptionTier == .free || updatedProfile.subscriptionTier == .unknown {
                            updatedProfile.subscriptionTier = inferredPaidTier
                        }
                    } else {
                        updatedProfile.subscriptionTier = quota.tier
                    }
                }
                if provider == .antigravity {
                    if quota.tier != .unknown,
                       shouldPersistAntigravityTier,
                       let canonicalPlan = AntigravityAdapter.canonicalPlanString(for: quota.tier),
                       !canonicalPlan.isEmpty
                    {
                        updatedProfile.plan = canonicalPlan
                    }
                    if let metadata = antigravityMetadata {
                        if metadata.clearedStaleProjectID && metadata.projectID == nil {
                            updatedProfile.cloudCompanionProjectID = nil
                            clearedProjectIDAccountIDs.insert(currentAccount.id)
                        } else if let trimmedProjectID = metadata.projectID?.trimmingCharacters(in: .whitespacesAndNewlines),
                                  !trimmedProjectID.isEmpty
                        {
                            updatedProfile.cloudCompanionProjectID = trimmedProjectID
                            clearedProjectIDAccountIDs.remove(currentAccount.id)
                        }
                    }
                }
                updatedProfile.lastRefreshedAt = quota.fetchedAt
                updatedProfile.updatedAt = now
                if updatedProfile.isEnabled && (
                    updatedProfile.health == .degraded
                        || updatedProfile.health == .rateLimited
                        || updatedProfile.quarantine?.reasonCode == .validationBlocked
                        || updatedProfile.quarantine?.reasonCode == .accountSuspended
                        || (updatedProfile.health == .quarantined && !updatedProfile.isQuarantined(at: now))
                ) {
                    updatedProfile.health = isActive ? .active : .ready
                    updatedProfile.quarantine = nil
                    updatedProfile.quarantinedUntil = nil
                }
                if updatedProfile != currentAccount {
                    mutatedAccountsByID[updatedProfile.id] = updatedProfile
                }

                if isActive {
                    activeSucceeded = true
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let adapterError = (error as? ProviderAdapterError)
                    ?? .transientNetwork(message: error.localizedDescription)
                var updatedProfile = autoSwitchEngine.applyAdapterError(adapterError, to: currentAccount, now: now)
                if provider == .antigravity,
                   let metadata = await antigravityAdapter.cachedCodeAssistMetadata(for: currentAccount.id)
                {
                    if metadata.hasIdentifiableTier {
                        if let rawTier = metadata.rawTier, !rawTier.isEmpty {
                            updatedProfile.rawTier = rawTier
                        }
                        if metadata.tier != .unknown {
                            updatedProfile.subscriptionTier = metadata.tier
                            if let canonicalPlan = AntigravityAdapter.canonicalPlanString(for: metadata.tier),
                               !canonicalPlan.isEmpty
                            {
                                updatedProfile.plan = canonicalPlan
                            }
                        }
                    }
                    if metadata.clearedStaleProjectID && metadata.projectID == nil {
                        updatedProfile.cloudCompanionProjectID = nil
                        clearedProjectIDAccountIDs.insert(currentAccount.id)
                    } else if let trimmedProjectID = metadata.projectID?.trimmingCharacters(in: .whitespacesAndNewlines),
                              !trimmedProjectID.isEmpty
                    {
                        updatedProfile.cloudCompanionProjectID = trimmedProjectID
                        clearedProjectIDAccountIDs.remove(currentAccount.id)
                    }
                }
                mutatedAccountsByID[updatedProfile.id] = updatedProfile

                if Self.isCredentialIdentityMismatch(adapterError) {
                    updatedSnapshots.removeValue(forKey: currentAccount.id)
                    purgedSnapshotAccountIDs.insert(currentAccount.id)
                }

                recordAccountFailureBackoff(for: currentAccount.id, error: adapterError, now: now)
                let localizedError = TurnaFormatting.localizedErrorMessage(for: adapterError)
                failedAccountErrors[currentAccount.id] = localizedError

                let redactedMessage = LogRedactor.redact(
                    adapterError.errorDescription ?? error.localizedDescription
                )
                logger.warning(
                    category: Self.logCategory,
                    "Quota poll failed for \(provider.rawValue) account \(currentAccount.id.rawValue): \(redactedMessage)"
                )

                if isActive {
                    activeFailureMessage = localizedError
                    switch adapterError {
                    case .rateLimited, .transientNetwork:
                        activeTransientError = adapterError
                    default:
                        break
                    }
                }
            }
        }

        // Apply field-level updates to workingAccounts.
        let clearedProjectIDs = clearedProjectIDAccountIDs
        for idx in workingAccounts.indices {
            if let mutated = mutatedAccountsByID[workingAccounts[idx].id] {
                Self.applyBackgroundAccountPatch(
                    from: mutated,
                    to: &workingAccounts[idx],
                    isActive: workingAccounts[idx].id == currentActiveID,
                    clearCloudCompanionProjectID: clearedProjectIDs.contains(mutated.id)
                )
            }
        }

        // 5. Persist field-level profile updates, snapshots, and consumed reset credit keys serially.
        let mutatedAccountsList = Array(mutatedAccountsByID.values).filter { !deletedAccountIDs.contains($0.id) }
        let newProviderSnapshots = updatedSnapshots.filter {
            !deletedAccountIDs.contains($0.key) && existingSnapshots[$0.key] != $0.value
        }
        let purgedSnapshotIDs = purgedSnapshotAccountIDs
        let consumedKeysBatch = newlyConsumedResetKeys

        // Reflect field-level updates on @MainActor snapshot first so concurrent user edits are preserved.
        let latestCommittedActiveID = snapshot.committedActiveAccountIDs[provider]
        updateSnapshot { next in
            for polled in mutatedAccountsList {
                if let idx = next.accounts.firstIndex(where: { $0.id == polled.id }) {
                    Self.applyBackgroundAccountPatch(
                        from: polled,
                        to: &next.accounts[idx],
                        isActive: next.accounts[idx].id == latestCommittedActiveID,
                        clearCloudCompanionProjectID: clearedProjectIDs.contains(polled.id)
                    )
                }
            }
            for (accountID, quota) in newProviderSnapshots where !self.deletedAccountIDs.contains(accountID) {
                next.snapshots[accountID] = quota
            }
            for accountID in purgedSnapshotIDs {
                next.snapshots.removeValue(forKey: accountID)
            }
            for accountID in succeededAccountIDs {
                next.accountErrors.removeValue(forKey: accountID)
            }
            for (accountID, errorMessage) in failedAccountErrors where !self.deletedAccountIDs.contains(accountID) {
                next.accountErrors[accountID] = errorMessage
            }
            if currentActiveID == latestCommittedActiveID {
                if activeSucceeded {
                    next.providerErrors.removeValue(forKey: provider)
                } else if let activeFailureMessage {
                    next.providerErrors[provider] = activeFailureMessage
                }
            }
        }

        if !mutatedAccountsList.isEmpty || !newProviderSnapshots.isEmpty || !purgedSnapshotIDs.isEmpty || !consumedKeysBatch.isEmpty {
            let store = self.stateStore
            let logger = self.logger
            await runSerializedPersistence {
                if !mutatedAccountsList.isEmpty {
                    do {
                        let persistedState = try? await store.loadState()
                        let persistedActiveID = persistedState?.activeAccountIDs[provider]
                        _ = try await store.updateAccounts(now: now) { doc in
                            for polled in mutatedAccountsList {
                                if let idx = doc.accounts.firstIndex(where: { $0.id == polled.id }) {
                                    Self.applyBackgroundAccountPatch(
                                        from: polled,
                                        to: &doc.accounts[idx],
                                        isActive: doc.accounts[idx].id == persistedActiveID,
                                        clearCloudCompanionProjectID: clearedProjectIDs.contains(polled.id)
                                    )
                                }
                            }
                        }
                    } catch {
                        logger.error(category: Self.logCategory, "Failed to persist updated accounts for \(provider.rawValue): \(error.localizedDescription)")
                    }
                }

                if !newProviderSnapshots.isEmpty || !purgedSnapshotIDs.isEmpty || !consumedKeysBatch.isEmpty {
                    do {
                        _ = try await store.updateState(now: now) { doc in
                            for (accountID, quota) in newProviderSnapshots {
                                doc.snapshots[accountID] = quota
                            }
                            for accountID in purgedSnapshotIDs {
                                doc.snapshots.removeValue(forKey: accountID)
                            }
                            if !consumedKeysBatch.isEmpty {
                                var existing = Set(doc.consumedResetCreditKeys)
                                for key in consumedKeysBatch where existing.insert(key).inserted {
                                    doc.consumedResetCreditKeys.append(key)
                                }
                                if doc.consumedResetCreditKeys.count > Self.maxConsumedResetCreditKeys {
                                    doc.consumedResetCreditKeys.removeFirst(
                                        doc.consumedResetCreditKeys.count - Self.maxConsumedResetCreditKeys
                                    )
                                }
                            }
                        }
                    } catch {
                        logger.error(category: Self.logCategory, "Failed to persist quota snapshots for \(provider.rawValue): \(error.localizedDescription)")
                    }
                }
            }
        }

        // Adapt Claude scheduler interval dynamically based on active account budget & threshold proximity.
        if provider == .claude,
           let activeID = currentActiveID,
           let activeAccount = workingAccounts.first(where: { $0.id == activeID }),
           let scheduler
        {
            let recommended = await claudeAdapter.recommendedPollInterval(
                for: activeAccount,
                isActive: true,
                triggerRemainingFraction: policy.triggerRemainingFraction,
                now: now
            )
            await scheduler.updateBaseInterval(recommended, for: .claude)
        }

        // 6. Evaluate AutoSwitchEngine when per-provider auto-switch is enabled and idle.
        let didInitiateAutoSwitch = await evaluateAutoSwitchIfEligible(for: provider, now: now)

        setProviderRefreshing(provider, isRefreshing: false)
        shouldClearRefreshing = false

        // Propagate transient errors to RefreshScheduler for exponential backoff unless we switched away.
        if let activeTransientError, !didInitiateAutoSwitch, currentActiveID == snapshot.committedActiveAccountIDs[provider] {
            throw activeTransientError
        }
    }

    @discardableResult
    private func evaluateAutoSwitchIfEligible(for provider: ProviderID, now: Date) async -> Bool {
        guard !isShuttingDown,
              let adapter = adapters[provider],
              snapshot.policy(for: provider).isEnabled,
              snapshot.switchingStates[provider] == nil
        else {
            return false
        }

        let policy = snapshot.policy(for: provider)
        let latestAccounts = snapshot.accounts(for: provider)
        let latestSnapshots = snapshot.snapshots
        let activeBeforeEval = snapshot.committedActiveAccountIDs[provider]

        let decision = await autoSwitchEngine.evaluate(
            provider: provider,
            activeAccountID: activeBeforeEval,
            accounts: latestAccounts,
            snapshots: latestSnapshots,
            policy: policy,
            now: now
        )

        guard case let .selectCandidate(_, candidateID, switchReason, _, _) = decision else {
            return false
        }

        let preparation = await autoSwitchEngine.prepareCandidateForSwitch(
            provider: provider,
            initialCandidateID: candidateID,
            activeAccountID: activeBeforeEval,
            accounts: latestAccounts,
            snapshots: latestSnapshots,
            policy: policy,
            using: adapter,
            now: now
        )

        await applyPreparationMutations(preparation, provider: provider, now: now)

        guard case let .readyToSwitch(readyCandidate, _, _, _, _) = preparation else {
            return false
        }

        // Re-validate @MainActor state after async pre-switch preparation before dispatching switch.
        let checkNow = Date()
        guard !isShuttingDown,
              snapshot.policy(for: provider).isEnabled,
              snapshot.switchingStates[provider] == nil,
              snapshot.committedActiveAccountIDs[provider] == activeBeforeEval,
              let currentCandidate = snapshot.accounts.first(where: { $0.id == readyCandidate.id && $0.provider == provider }),
              currentCandidate.isEligible(at: checkNow)
        else {
            await autoSwitchEngine.recordSwitchRolledBack(
                provider: provider,
                failedCandidateID: readyCandidate.id,
                now: checkNow
            )
            logger.notice(
                category: Self.logCategory,
                "Skipped auto-switch for \(provider.rawValue) -> \(readyCandidate.id.rawValue): runtime state changed during pre-switch preparation."
            )
            return false
        }

        logger.notice(
            category: Self.logCategory,
            "Auto-switch dispatching \(provider.rawValue) -> \(readyCandidate.id.rawValue) (reason: \(switchReason.rawValue))."
        )
        switchCoordinator.requestSwitch(
            provider: provider,
            to: readyCandidate.id,
            reason: switchReason
        )
        return true
    }

    private func reconcileExternalLiveStateIfChanged(
        provider: ProviderID,
        adapter: any ManagedProviderAdapter,
        now: Date
    ) async {
        let providerAccounts = snapshot.accounts(for: provider)
        let currentActiveID = snapshot.committedActiveAccountIDs[provider]
        let expectedActive = currentActiveID.flatMap { id in
            providerAccounts.first { $0.id == id }
        }
        let recordedFingerprints = liveFileFingerprints[provider] ?? [:]

        let observation: ExternalLiveStateObservation
        do {
            observation = try await adapter.observeExternalLiveState(
                expectedActive: expectedActive,
                knownAccounts: providerAccounts,
                recordedFingerprints: recordedFingerprints,
                now: now
            )
        } catch {
            if let adapterError = error as? ProviderAdapterError,
               case let .switchTransactionFailed(step, rolledBack, _) = adapterError
            {
                logger.error(
                    category: Self.logCategory,
                    "External live state heal failed for \(provider.rawValue) at step '\(step)' (rolledBack=\(rolledBack)): \(error.localizedDescription)"
                )
                let userMessage = TurnaFormatting.localizedErrorMessage(for: adapterError)
                updateSnapshot { next in
                    next.providerErrors[provider] = userMessage
                }
                return
            }
            logger.debug(
                category: Self.logCategory,
                "External live state observation skipped for \(provider.rawValue): \(error.localizedDescription)"
            )
            return
        }

        let decision = await autoSwitchEngine.reconcileExternalLiveState(
            observation,
            provider: provider,
            currentActiveID: currentActiveID,
            accounts: providerAccounts,
            now: now
        )

        switch decision {
        case .noAction:
            break

        case .liveCredentialsMissing:
            break

        case let .silentlySyncedSameAccount(updatedAccount, updatedFingerprints):
            await applySilentlyReconciledLiveAccounts(
                [updatedAccount],
                updatedFingerprints: updatedFingerprints,
                provider: provider,
                now: now
            )

        case let .healedStaleSessionWriteback(harvestedStandbyAccount, harvestedActiveAccount, updatedFingerprints):
            var patchedAccounts = [harvestedStandbyAccount]
            if let harvestedActiveAccount {
                patchedAccounts.append(harvestedActiveAccount)
            }
            await applySilentlyReconciledLiveAccounts(
                patchedAccounts,
                updatedFingerprints: updatedFingerprints,
                provider: provider,
                now: now
            )

        case let .adoptedExternalSwitch(newActiveAccountID, updatedFingerprints, auditEvent, shouldWarnLegacySwitcher):
            liveFileFingerprints[provider] = updatedFingerprints
            var nextCommitted = snapshot.committedActiveAccountIDs
            var pausedPolicyForUnmanaged: AutoSwitchPolicy?
            var didAutoPauseForSplitBrain = false
            if let newActiveAccountID {
                nextCommitted[provider] = newActiveAccountID
            } else {
                // External tool switched to an unmanaged account: clear active pointer and pause
                // auto-switch for this provider so Turna never overwrites the external login.
                nextCommitted.removeValue(forKey: provider)
                var paused = snapshot.policy(for: provider)
                if paused.isEnabled {
                    didAutoPauseForSplitBrain = true
                    splitBrainAutoPausedProviders.insert(provider)
                }
                paused.isEnabled = false
                pausedPolicyForUnmanaged = paused
            }

            let detectedLabel = newActiveAccountID.flatMap { detectedID in
                snapshot.accounts.first(where: { $0.id == detectedID && $0.provider == provider })?.label
            }
            let localizedSplitBrain = TurnaFormatting.localizedSplitBrainMessage(
                provider: provider,
                detectedAccountLabel: detectedLabel,
                externalLabel: auditEvent.externalLabel
            )

            switchCoordinator.synchronizeCommittedActiveAccountIDs(nextCommitted)

            updateSnapshot { next in
                next.committedActiveAccountIDs = nextCommitted
                next.activeAccountIDs = self.switchCoordinator.displayedActiveAccountIDs
                for idx in next.accounts.indices where next.accounts[idx].provider == provider {
                    if let newActiveAccountID, next.accounts[idx].id == newActiveAccountID {
                        if next.accounts[idx].isEnabled && !next.accounts[idx].isQuarantined(at: now) {
                            next.accounts[idx].health = .active
                        }
                    } else if next.accounts[idx].health == .active {
                        next.accounts[idx].health = .ready
                    }
                }
                if let pausedPolicyForUnmanaged {
                    next.policies[provider] = pausedPolicyForUnmanaged
                }
                if shouldWarnLegacySwitcher {
                    next.splitBrainWarnings[provider] = localizedSplitBrain
                    next.splitBrainEvents.append(auditEvent)
                    if next.splitBrainEvents.count > AutoSwitchEngine.maxAuditEvents {
                        next.splitBrainEvents.removeFirst(next.splitBrainEvents.count - AutoSwitchEngine.maxAuditEvents)
                    }
                }
            }

            persistAccountsMutation(now: now) { doc in
                for idx in doc.accounts.indices where doc.accounts[idx].provider == provider {
                    if let newActiveAccountID, doc.accounts[idx].id == newActiveAccountID {
                        if doc.accounts[idx].isEnabled && !doc.accounts[idx].isQuarantined(at: now) {
                            doc.accounts[idx].health = .active
                        }
                    } else if doc.accounts[idx].health == .active {
                        doc.accounts[idx].health = .ready
                    }
                }
            }

            let frozenPausedPolicy = pausedPolicyForUnmanaged
            let frozenAutoPausedProviders = didAutoPauseForSplitBrain ? splitBrainAutoPausedProviders : nil
            persistStateMutation(now: now) { doc in
                if let newActiveAccountID {
                    doc.activeAccountIDs[provider] = newActiveAccountID
                } else {
                    doc.activeAccountIDs.removeValue(forKey: provider)
                }
                if let frozenPausedPolicy {
                    doc.policies[provider] = frozenPausedPolicy
                }
                if let frozenAutoPausedProviders {
                    doc.splitBrainAutoPausedProviders = frozenAutoPausedProviders
                }
                doc.liveFileFingerprints[provider] = updatedFingerprints
            }
            if provider == .antigravity, let newActiveAccountID {
                await antigravityAdapter.purgeCachedState(for: newActiveAccountID)
            }
        }
    }

    private func applySilentlyReconciledLiveAccounts(
        _ updatedAccounts: [AccountProfile],
        updatedFingerprints: [String: FileFingerprint],
        provider: ProviderID,
        now: Date
    ) async {
        liveFileFingerprints[provider] = updatedFingerprints
        let committedActive = snapshot.committedActiveAccountIDs[provider]
        updateSnapshot { next in
            for updatedAccount in updatedAccounts {
                if let idx = next.accounts.firstIndex(where: { $0.id == updatedAccount.id }) {
                    Self.applyBackgroundAccountPatch(
                        from: updatedAccount,
                        to: &next.accounts[idx],
                        isActive: next.accounts[idx].id == committedActive
                    )
                }
            }
            next.providerErrors.removeValue(forKey: provider)
            next.splitBrainWarnings.removeValue(forKey: provider)
        }
        persistAccountsMutation(now: now) { doc in
            for updatedAccount in updatedAccounts {
                if let idx = doc.accounts.firstIndex(where: { $0.id == updatedAccount.id }) {
                    Self.applyBackgroundAccountPatch(
                        from: updatedAccount,
                        to: &doc.accounts[idx],
                        isActive: doc.accounts[idx].id == committedActive
                    )
                }
            }
        }
        persistStateMutation(now: now) { doc in
            doc.liveFileFingerprints[provider] = updatedFingerprints
        }
        if provider == .antigravity {
            for updatedAccount in updatedAccounts {
                await antigravityAdapter.purgeCachedState(for: updatedAccount.id)
            }
        }
    }

    private func selectAccountsToPoll(
        provider: ProviderID,
        accounts: [AccountProfile],
        activeAccountID: AccountID?,
        snapshots: [AccountID: QuotaSnapshot],
        policy: AutoSwitchPolicy,
        reason: RefreshTriggerReason,
        now: Date
    ) async -> [AccountProfile] {
        let pollAllEligibleCandidates = (reason == .manualUserRefresh || reason == .initialStartup || reason == .wakeFromSleep)
        let bypassAccountBackoff = (reason == .manualUserRefresh)
        let isPeriodicTick = (reason == .periodicTick)
        let appInteractiveIdleSeconds = max(0.0, now.timeIntervalSince(lastUserInteractiveAt))
        let idleSeconds = UserIdleTimeResolver.effectiveIdleSeconds(
            systemInputIdleSeconds: systemInputIdleSecondsProvider(),
            appInteractiveIdleSeconds: appInteractiveIdleSeconds
        )
        let isPowerConstrainedOrDeepIdle = isScreenLocked
            || isDisplayAsleep
            || ProcessInfo.processInfo.isLowPowerModeEnabled
            || idleSeconds >= Self.deepIdleThresholdSeconds
        let effectivePolicyEnabled = policy.isEnabled

        var selected: [AccountProfile] = []
        if let activeID = activeAccountID,
           let active = accounts.first(where: { $0.id == activeID }),
           active.canPollQuota(for: reason, at: now)
        {
            var shouldPollActive = bypassAccountBackoff || !isAccountInBackoff(active.id, at: now)
            if shouldPollActive,
               !pollAllEligibleCandidates,
               isPeriodicTick,
               isPowerConstrainedOrDeepIdle,
               let existingActiveSnap = snapshots[active.id],
               existingActiveSnap.provider == provider,
               now.timeIntervalSince(existingActiveSnap.fetchedAt) < Self.lowPowerActiveMinPollIntervalSeconds
            {
                shouldPollActive = false
            }
            if shouldPollActive {
                selected.append(active)
            }
        }

        if !pollAllEligibleCandidates {
            if isPowerConstrainedOrDeepIdle {
                return selected
            }
            if isPeriodicTick && !effectivePolicyEnabled && idleSeconds >= Self.standbyIdleSkipThresholdSeconds {
                return selected
            }
        }

        for candidate in accounts where candidate.id != activeAccountID {
            guard candidate.canPollQuota(for: reason, at: now) else {
                continue
            }

            if !bypassAccountBackoff && isAccountInBackoff(candidate.id, at: now) {
                continue
            }

            if pollAllEligibleCandidates {
                selected.append(candidate)
                continue
            }

            guard let existingSnap = snapshots[candidate.id], existingSnap.provider == provider else {
                selected.append(candidate)
                continue
            }

            let age = now.timeIntervalSince(existingSnap.fetchedAt)
            if provider == .claude {
                let dueInterval = await claudeAdapter.recommendedPollInterval(
                    for: candidate,
                    isActive: false,
                    triggerRemainingFraction: policy.triggerRemainingFraction,
                    now: now
                )
                if age >= dueInterval {
                    selected.append(candidate)
                }
            } else {
                let crossedReset: Bool = {
                    guard existingSnap.effectiveRemainingFraction <= 0.005,
                          let resetsAt = existingSnap.primaryWindow.resetsAt
                    else {
                        return false
                    }
                    return now >= resetsAt.addingTimeInterval(AutoSwitchEngine.resetGraceSeconds)
                }()
                if crossedReset || age >= Self.candidateFallbackPollIntervalSeconds {
                    selected.append(candidate)
                }
            }
        }

        return selected
    }

    private func fetchQuotaWithFallback(
        provider: ProviderID,
        account: AccountProfile,
        enableClaudeHaikuProbe: Bool,
        now: Date
    ) async throws -> QuotaSnapshot {
        switch provider {
        case .claude:
            do {
                return try await claudeAdapter.fetchQuota(for: account)
            } catch let error as ProviderAdapterError {
                guard enableClaudeHaikuProbe,
                      account.id == snapshot.committedActiveAccountIDs[.claude]
                else {
                    throw error
                }
                switch error {
                case .rateLimited, .transientNetwork:
                    do {
                        return try await claudeHaikuAdapter.probeQuotaViaHaikuHeaders(for: account, now: now)
                    } catch let probeError as ProviderAdapterError {
                        if case .quarantinable = probeError {
                            throw probeError
                        }
                        throw error
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        throw error
                    }
                default:
                    throw error
                }
            }

        case .codex:
            return try await codexAdapter.fetchQuota(for: account)

        case .antigravity:
            return try await antigravityAdapter.fetchQuota(for: account)
        }
    }

    private func applyPreparationMutations(
        _ preparation: CandidatePreparationResult,
        provider: ProviderID,
        now: Date
    ) async {
        let mutated: [AccountProfile]
        let quarantinedAccounts: [AccountProfile]
        switch preparation {
        case let .readyToSwitch(_, _, updatedAccounts, quarantined, refreshed):
            mutated = quarantined.isEmpty && refreshed.isEmpty ? [] : updatedAccounts
            quarantinedAccounts = quarantined
        case let .noEligibleCandidate(updatedAccounts, quarantined, refreshed, _):
            mutated = quarantined.isEmpty && refreshed.isEmpty ? [] : updatedAccounts
            quarantinedAccounts = quarantined
        case let .cancelled(updatedAccounts, quarantined, refreshed):
            mutated = quarantined.isEmpty && refreshed.isEmpty ? [] : updatedAccounts
            quarantinedAccounts = quarantined
        }
        guard !mutated.isEmpty else { return }

        let purgedSnapshotIDs = Set(
            quarantinedAccounts
                .filter { Self.isCredentialIdentityMismatch($0.quarantine) }
                .map(\.id)
        )

        let committedActiveID = snapshot.committedActiveAccountIDs[provider]
        updateSnapshot { next in
            for account in mutated {
                if let idx = next.accounts.firstIndex(where: { $0.id == account.id }) {
                    Self.applyBackgroundAccountPatch(
                        from: account,
                        to: &next.accounts[idx],
                        isActive: next.accounts[idx].id == committedActiveID
                    )
                }
            }
            for id in purgedSnapshotIDs {
                next.snapshots.removeValue(forKey: id)
            }
        }

        let accountsSnapshot = mutated
        let store = self.stateStore
        let logger = self.logger
        await runSerializedPersistence {
            do {
                let persistedState = try? await store.loadState()
                let persistedActiveID = persistedState?.activeAccountIDs[provider]
                _ = try await store.updateAccounts(now: now) { doc in
                    for account in accountsSnapshot {
                        if let idx = doc.accounts.firstIndex(where: { $0.id == account.id }) {
                            Self.applyBackgroundAccountPatch(
                                from: account,
                                to: &doc.accounts[idx],
                                isActive: doc.accounts[idx].id == persistedActiveID
                            )
                        }
                    }
                }
            } catch {
                logger.error(
                    category: Self.logCategory,
                    "Failed to persist pre-switch freshen updates for \(provider.rawValue): \(error.localizedDescription)"
                )
            }

            if !purgedSnapshotIDs.isEmpty {
                do {
                    _ = try await store.updateState(now: now) { doc in
                        for id in purgedSnapshotIDs {
                            doc.snapshots.removeValue(forKey: id)
                        }
                    }
                } catch {
                    logger.error(
                        category: Self.logCategory,
                        "Failed to purge poisoned quota snapshots for \(provider.rawValue): \(error.localizedDescription)"
                    )
                }
            }
        }
    }

    // MARK: - 10-Minute Pre-Expiry Token Freshen Sweep

    private func runTokenPreExpirySweep(now: Date) async {
        guard !isShuttingDown, snapshot.isNetworkOnline else { return }

        let dueAccounts = autoSwitchEngine.scanDueTokenRefreshes(
            accounts: snapshot.accounts,
            activeAccountIDs: snapshot.committedActiveAccountIDs,
            now: now
        )
        guard !dueAccounts.isEmpty else { return }

        var mutated: [AccountProfile] = []
        var succeededIDs: Set<AccountID> = []
        var failedErrors: [AccountID: String] = [:]
        var purgedSnapshotIDs: Set<AccountID> = []

        for account in dueAccounts {
            if Task.isCancelled || isShuttingDown { break }
            guard !isAccountInBackoff(account.id, at: now) else { continue }
            guard let adapter = adapters[account.provider] else { continue }
            let isActive = (snapshot.committedActiveAccountIDs[account.provider] == account.id)
            if isActive && account.provider == .claude {
                continue
            }
            if !isActive && !shouldPreExpiryFreshenStandbyAccount(for: account.provider, now: now) {
                continue
            }
            do {
                let refreshed = try await autoSwitchEngine.freshenAccount(
                    account,
                    isActive: isActive,
                    force: false,
                    using: adapter,
                    now: now
                )
                accountBackoffs.removeValue(forKey: account.id)
                succeededIDs.insert(account.id)
                if refreshed != account {
                    mutated.append(refreshed)
                }
            } catch is CancellationError {
                break
            } catch {
                let adapterError = (error as? ProviderAdapterError)
                    ?? .transientNetwork(message: error.localizedDescription)
                recordAccountFailureBackoff(for: account.id, error: adapterError, now: now)
                failedErrors[account.id] = TurnaFormatting.localizedErrorMessage(for: adapterError)
                let updated = autoSwitchEngine.applyAdapterError(adapterError, to: account, now: now)
                mutated.append(updated)
                if Self.isCredentialIdentityMismatch(adapterError) {
                    purgedSnapshotIDs.insert(account.id)
                }
            }
        }

        guard !mutated.isEmpty || !succeededIDs.isEmpty || !failedErrors.isEmpty || !purgedSnapshotIDs.isEmpty else { return }

        let mutatedBatch = mutated
        let purgedIDs = purgedSnapshotIDs
        let committedMap = snapshot.committedActiveAccountIDs
        updateSnapshot { next in
            for account in mutatedBatch {
                if let idx = next.accounts.firstIndex(where: { $0.id == account.id }) {
                    Self.applyBackgroundAccountPatch(
                        from: account,
                        to: &next.accounts[idx],
                        isActive: committedMap[account.provider] == account.id
                    )
                }
            }
            for id in purgedIDs {
                next.snapshots.removeValue(forKey: id)
            }
            for id in succeededIDs {
                next.accountErrors.removeValue(forKey: id)
            }
            for (id, message) in failedErrors {
                next.accountErrors[id] = message
            }
        }

        guard !mutatedBatch.isEmpty || !purgedIDs.isEmpty else { return }
        let store = self.stateStore
        let logger = self.logger
        await runSerializedPersistence {
            if !mutatedBatch.isEmpty {
                do {
                    let persistedState = try? await store.loadState()
                    let persistedActiveMap = persistedState?.activeAccountIDs ?? [:]
                    _ = try await store.updateAccounts(now: now) { doc in
                        for account in mutatedBatch {
                            if let idx = doc.accounts.firstIndex(where: { $0.id == account.id }) {
                                Self.applyBackgroundAccountPatch(
                                    from: account,
                                    to: &doc.accounts[idx],
                                    isActive: persistedActiveMap[account.provider] == account.id
                                )
                            }
                        }
                    }
                } catch {
                    logger.error(category: Self.logCategory, "Failed to persist token pre-expiry sweep updates: \(error.localizedDescription)")
                }
            }

            if !purgedIDs.isEmpty {
                do {
                    _ = try await store.updateState(now: now) { doc in
                        for id in purgedIDs {
                            doc.snapshots.removeValue(forKey: id)
                        }
                    }
                } catch {
                    logger.error(category: Self.logCategory, "Failed to purge poisoned quota snapshots after token pre-expiry sweep: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Live Candidate & Merge Helpers

    private func scanSingleLiveCandidate(
        for provider: ProviderID,
        now: Date
    ) async throws -> DiscoveredImportCandidate? {
        let skippedLegacyDir = paths.cachesDirURL.appendingPathComponent("__turna-live-only-skip__", isDirectory: true)
        return try await Self.scanLiveCandidateOffMain(
            provider: provider,
            homeDirectory: homeDirectory,
            skippedLegacyDir: skippedLegacyDir,
            paths: paths,
            sharedKeychainBridge: sharedKeychainBridge,
            logger: logger,
            now: now
        )
    }

    private nonisolated static func scanLiveCandidateOffMain(
        provider: ProviderID,
        homeDirectory: URL,
        skippedLegacyDir: URL,
        paths: TurnaPaths,
        sharedKeychainBridge: SharedKeychainBridge,
        logger: TurnaLogger,
        now: Date
    ) async throws -> DiscoveredImportCandidate? {
        switch provider {
        case .claude:
            let importer = ClaudeSwapImporter(
                homeDirectory: homeDirectory,
                sharedKeychainBridge: sharedKeychainBridge,
                logger: logger
            )
            return (await importer.scanLiveCandidateOnly(now: now, allowInteractivePrompt: true)).first

        case .codex:
            let importer = CodexSwitcherImporter(
                homeDirectory: homeDirectory,
                switcherDirectoryURL: skippedLegacyDir
            )
            let candidates = try await importer.scanCandidates(now: now)
            return candidates.first

        case .antigravity:
            let liveOnlyEnv = AntigravityEnvironment(
                homeDirectory: homeDirectory,
                turnaPaths: paths,
                antigravityToolsDirURL: skippedLegacyDir
            )
            let importer = AntigravityToolsImporter(
                environment: liveOnlyEnv,
                sharedKeychainBridge: sharedKeychainBridge,
                logger: logger
            )
            return await importer.scanLiveCandidateOnly(now: now, preferAuthoritativeKeychain: true)
        }
    }

    private nonisolated static func scanAllLegacyImporters(
        homeDirectory: URL,
        antigravityEnvironment: AntigravityEnvironment,
        sharedKeychainBridge: SharedKeychainBridge,
        subprocessRunner: SubprocessRunner,
        allowInteractivePrompt: Bool,
        logger: TurnaLogger,
        now: Date
    ) async -> [DiscoveredImportCandidate] {
        await scanLegacyImporters(
            for: Set(ProviderID.allCases),
            homeDirectory: homeDirectory,
            antigravityEnvironment: antigravityEnvironment,
            sharedKeychainBridge: sharedKeychainBridge,
            subprocessRunner: subprocessRunner,
            allowInteractivePrompt: allowInteractivePrompt,
            logger: logger,
            now: now
        )
    }

    private nonisolated static func scanLegacyImporters(
        for providers: Set<ProviderID>,
        homeDirectory: URL,
        antigravityEnvironment: AntigravityEnvironment,
        sharedKeychainBridge: SharedKeychainBridge,
        subprocessRunner: SubprocessRunner,
        allowInteractivePrompt: Bool,
        logger: TurnaLogger,
        now: Date
    ) async -> [DiscoveredImportCandidate] {
        async let claudeCandidates = scanSingleLegacyImporter(
            provider: .claude,
            enabled: providers.contains(.claude),
            homeDirectory: homeDirectory,
            antigravityEnvironment: antigravityEnvironment,
            sharedKeychainBridge: sharedKeychainBridge,
            subprocessRunner: subprocessRunner,
            allowInteractivePrompt: allowInteractivePrompt,
            logger: logger,
            now: now
        )
        async let codexCandidates = scanSingleLegacyImporter(
            provider: .codex,
            enabled: providers.contains(.codex),
            homeDirectory: homeDirectory,
            antigravityEnvironment: antigravityEnvironment,
            sharedKeychainBridge: sharedKeychainBridge,
            subprocessRunner: subprocessRunner,
            allowInteractivePrompt: allowInteractivePrompt,
            logger: logger,
            now: now
        )
        async let antigravityCandidates = scanSingleLegacyImporter(
            provider: .antigravity,
            enabled: providers.contains(.antigravity),
            homeDirectory: homeDirectory,
            antigravityEnvironment: antigravityEnvironment,
            sharedKeychainBridge: sharedKeychainBridge,
            subprocessRunner: subprocessRunner,
            allowInteractivePrompt: allowInteractivePrompt,
            logger: logger,
            now: now
        )

        let (c, x, a) = await (claudeCandidates, codexCandidates, antigravityCandidates)
        return c + x + a
    }

    private nonisolated static func scanSingleLegacyImporter(
        provider: ProviderID,
        enabled: Bool,
        homeDirectory: URL,
        antigravityEnvironment: AntigravityEnvironment,
        sharedKeychainBridge: SharedKeychainBridge,
        subprocessRunner: SubprocessRunner,
        allowInteractivePrompt: Bool,
        logger: TurnaLogger,
        now: Date
    ) async -> [DiscoveredImportCandidate] {
        guard enabled else { return [] }
        switch provider {
        case .claude:
            let claudeImporter: ClaudeSwapImporter
            if allowInteractivePrompt {
                claudeImporter = ClaudeSwapImporter(
                    homeDirectory: homeDirectory,
                    sharedKeychainBridge: sharedKeychainBridge,
                    logger: logger
                )
            } else {
                claudeImporter = ClaudeSwapImporter(
                    homeDirectory: homeDirectory,
                    sharedKeychainBridge: sharedKeychainBridge,
                    keychainReader: { _, _ in nil },
                    keychainAccountLister: { _ in [] },
                    logger: logger
                )
            }
            do {
                return try await claudeImporter.scanCandidates(
                    now: now,
                    allowInteractivePrompt: allowInteractivePrompt
                )
            } catch {
                logger.warning(category: Self.logCategory, "Claude legacy scan failed: \(error.localizedDescription)")
                return []
            }
        case .codex:
            let codexImporter = CodexSwitcherImporter(homeDirectory: homeDirectory)
            return await safelyScanImporter(codexImporter, label: "Codex", now: now, logger: logger)
        case .antigravity:
            let antigravityKeychainBridge: SharedKeychainBridge
            if allowInteractivePrompt {
                antigravityKeychainBridge = SharedKeychainBridge(
                    subprocessRunner: subprocessRunner,
                    timeoutSeconds: 45.0
                )
            } else {
                antigravityKeychainBridge = SharedKeychainBridge(
                    subprocessRunner: NoOpKeychainSubprocessRunner()
                )
            }
            let antigravityImporter = AntigravityToolsImporter(
                environment: antigravityEnvironment,
                sharedKeychainBridge: antigravityKeychainBridge,
                logger: logger
            )
            return await safelyScanImporter(antigravityImporter, label: "Antigravity", now: now, logger: logger)
        }
    }

    private nonisolated static func safelyScanImporter<Importer: RichLegacyAccountImporter>(
        _ importer: Importer,
        label: String,
        now: Date,
        logger: TurnaLogger
    ) async -> [DiscoveredImportCandidate] {
        do {
            return try await importer.scanCandidates(now: now)
        } catch {
            logger.warning(category: Self.logCategory, "\(label) legacy scan failed: \(error.localizedDescription)")
            return []
        }
    }

    private func mergeAndPersistImportedAccount(
        candidate: DiscoveredImportCandidate,
        adoptAsActive: Bool,
        now: Date
    ) async throws -> AccountProfile {
        let provider = candidate.profile.provider
        let stateStore = self.stateStore
        let keychain = self.keychain
        let deletedBeforeImport = deletedAccountIDs

        struct SerializedImportOutcome: Sendable {
            let resolvedAccount: AccountProfile
            let savedAccountsDoc: AccountsDocument
            let savedStateDoc: StateDocument
            let wasPreviouslyEmpty: Bool
            let didAdoptLiveActiveSource: Bool
            let shouldSetActive: Bool
            let wasAutoPausedForSplitBrain: Bool
        }

        let outcome = try await runSerializedPersistence { () async throws -> SerializedImportOutcome in
            let existingDoc = try await stateStore.loadAccounts()
            let existingState = try await stateStore.loadState()
            let wasPreviouslyEmpty = !existingDoc.accounts.contains(where: { $0.provider == provider })

            let merged = try await LegacyImportMerger.merge(
                candidates: [candidate],
                existingAccounts: existingDoc.accounts,
                into: keychain,
                now: now
            )

            let targetKey = candidate.profile.deduplicationKey
            let resolvedAccount = merged.accounts.first(where: { $0.deduplicationKey == targetKey })
                ?? merged.accounts.first(where: { LegacyImportMerger.matchesExistingAccount(candidate.profile, in: [$0]) })
                ?? merged.accounts.first(where: { $0.id == candidate.profile.id })
                ?? candidate.profile

            var nextAccounts = merged.accounts
            var nextActiveIDs = existingState.activeAccountIDs
            var nextPolicies = existingState.policies
            let didAdoptLiveActiveSource = adoptAsActive || candidate.isCurrentlyActiveInSource
            let runtimeSplitBrain = await MainActor.run {
                (
                    isPaused: self.splitBrainAutoPausedProviders.contains(provider),
                    hasWarning: self.snapshot.splitBrainWarnings[provider] != nil
                )
            }
            let hasSplitBrainState = runtimeSplitBrain.isPaused
                || existingState.splitBrainAutoPausedProviders.contains(provider)
                || runtimeSplitBrain.hasWarning
            let shouldSetActive = adoptAsActive
                || (candidate.isCurrentlyActiveInSource && (nextActiveIDs[resolvedAccount.provider] == nil || hasSplitBrainState))

            if shouldSetActive {
                nextActiveIDs[resolvedAccount.provider] = resolvedAccount.id
                for idx in nextAccounts.indices where nextAccounts[idx].provider == resolvedAccount.provider {
                    if nextAccounts[idx].id == resolvedAccount.id {
                        if nextAccounts[idx].isEnabled && !nextAccounts[idx].isQuarantined(at: now) {
                            nextAccounts[idx].health = .active
                        }
                    } else if nextAccounts[idx].health == .active {
                        nextAccounts[idx].health = .ready
                    }
                }
            }

            let wasAutoPausedForSplitBrain = didAdoptLiveActiveSource
                && (runtimeSplitBrain.isPaused || existingState.splitBrainAutoPausedProviders.contains(provider))

            if wasPreviouslyEmpty || wasAutoPausedForSplitBrain {
                var policy = nextPolicies[provider] ?? .default
                policy.isEnabled = true
                nextPolicies[provider] = policy
            }

            let accountsToSave = nextAccounts
            let activeIDsToSave = nextActiveIDs
            let policiesToSave = nextPolicies

            let savedAccountsDoc = try await stateStore.updateAccounts(now: now) { doc in
                doc.accounts = accountsToSave
            }
            let savedStateDoc = try await stateStore.updateState(now: now) { doc in
                doc.activeAccountIDs = activeIDsToSave
                doc.policies = policiesToSave
                if didAdoptLiveActiveSource || wasPreviouslyEmpty {
                    doc.liveFileFingerprints.removeValue(forKey: provider)
                }
                if wasAutoPausedForSplitBrain {
                    doc.splitBrainAutoPausedProviders.remove(provider)
                }
            }

            return SerializedImportOutcome(
                resolvedAccount: resolvedAccount,
                savedAccountsDoc: savedAccountsDoc,
                savedStateDoc: savedStateDoc,
                wasPreviouslyEmpty: wasPreviouslyEmpty,
                didAdoptLiveActiveSource: didAdoptLiveActiveSource,
                shouldSetActive: shouldSetActive,
                wasAutoPausedForSplitBrain: wasAutoPausedForSplitBrain
            )
        }

        let resolvedAccount = outcome.resolvedAccount
        let savedAccountsDoc = outcome.savedAccountsDoc
        let savedStateDoc = outcome.savedStateDoc
        let wasPreviouslyEmpty = outcome.wasPreviouslyEmpty
        let didAdoptLiveActiveSource = outcome.didAdoptLiveActiveSource
        let shouldSetActive = outcome.shouldSetActive
        let wasAutoPausedForSplitBrain = outcome.wasAutoPausedForSplitBrain

        if wasAutoPausedForSplitBrain {
            splitBrainAutoPausedProviders.remove(provider)
            let currentNoReturn = await autoSwitchEngine.allNoReturnRecords()
            await autoSwitchEngine.restore(
                noReturnRecords: currentNoReturn,
                lastSwitchTimestamps: savedStateDoc.lastSwitchTimestamps,
                policies: savedStateDoc.policies,
                now: now
            )
            await autoSwitchEngine.resetCircuitBreaker(for: provider)
            logger.info(
                category: Self.logCategory,
                "Automatically restored auto-switch for \(provider.rawValue) after adopting account and clearing split-brain pause."
            )
        }

        if didAdoptLiveActiveSource || wasPreviouslyEmpty {
            liveFileFingerprints.removeValue(forKey: provider)
        }
        accountBackoffs.removeValue(forKey: resolvedAccount.id)

        let newlyDeletedDuringImport = deletedAccountIDs.subtracting(deletedBeforeImport)
        if !newlyDeletedDuringImport.contains(resolvedAccount.id) {
            clearDeletedAccountMark(for: resolvedAccount.id)
        }
        if resolvedAccount.provider == .antigravity {
            await antigravityAdapter.purgeCachedState(for: resolvedAccount.id)
        }

        let visibleAccounts = savedAccountsDoc.accounts.filter { !newlyDeletedDuringImport.contains($0.id) }
        let visibleActiveIDs = savedStateDoc.activeAccountIDs.filter { !newlyDeletedDuringImport.contains($0.value) }

        if shouldSetActive {
            switchCoordinator.synchronizeCommittedActiveAccountIDs(visibleActiveIDs)
        }

        updateSnapshot { next in
            next.accounts = visibleAccounts
            next.committedActiveAccountIDs = visibleActiveIDs
            next.activeAccountIDs = switchCoordinator.displayedActiveAccountIDs
            next.policies = savedStateDoc.policies
            next.providerErrors.removeValue(forKey: resolvedAccount.provider)
            next.accountErrors.removeValue(forKey: resolvedAccount.id)
            if didAdoptLiveActiveSource {
                next.splitBrainWarnings.removeValue(forKey: resolvedAccount.provider)
            }
        }

        return savedAccountsDoc.accounts.first(where: { $0.id == resolvedAccount.id }) ?? resolvedAccount
    }

    // MARK: - Internal Snapshot, Persistence & Task Bookkeeping

    private func setProviderRefreshing(_ provider: ProviderID, isRefreshing: Bool) {
        updateSnapshot { next in
            if isRefreshing {
                next.refreshingProviders.insert(provider)
            } else {
                next.refreshingProviders.remove(provider)
            }
        }
    }

    private func updateSnapshot(_ mutate: (inout TurnaUISnapshot) -> Void) {
        let previous = snapshot
        var next = snapshot
        mutate(&next)
        guard next != previous else { return }
        snapshot = next
        emitSnapshot()

        if hasCompletedInitialHydration && next.enableSwitchNotifications {
            let previousByID = Dictionary(uniqueKeysWithValues: previous.accounts.map { ($0.id, $0) })
            for account in next.accounts where account.health == .quarantined {
                guard let prior = previousByID[account.id], prior.health != .quarantined else {
                    continue
                }
                let title = String(localized: "Account Needs Re-authorization")
                let body: String
                if let safeLabel = Self.safeNotificationLabel(for: account) {
                    body = String(localized: "\(account.provider.displayName) account \(safeLabel) requires re-authorization.")
                } else {
                    body = String(localized: "A \(account.provider.displayName) account requires re-authorization.")
                }
                let identifier = "turna.quarantine.\(account.id.rawValue).\(UUID().uuidString)"
                let logger = self.logger
                spawnBackgroundTask {
                    await Self.postRedactedNotificationIfAuthorized(
                        identifier: identifier,
                        title: title,
                        body: body,
                        logger: logger
                    )
                }
            }
        }
    }

    private func emitSnapshot() {
        let current = snapshot
        let listeners = observers
        for listener in listeners {
            listener.handler(current)
        }
    }

    private func persistStateMutation(
        now: Date = Date(),
        _ mutate: @escaping @Sendable (inout StateDocument) -> Void
    ) {
        enqueuePersistence { [stateStore, logger] in
            do {
                _ = try await stateStore.updateState(now: now, mutate)
            } catch {
                logger.error(category: Self.logCategory, "Failed to persist state.json: \(error.localizedDescription)")
            }
        }
    }

    private func persistAccountsMutation(
        now: Date = Date(),
        _ mutate: @escaping @Sendable (inout AccountsDocument) -> Void
    ) {
        enqueuePersistence { [stateStore, logger] in
            do {
                _ = try await stateStore.updateAccounts(now: now, mutate)
            } catch {
                logger.error(category: Self.logCategory, "Failed to persist accounts.json: \(error.localizedDescription)")
            }
        }
    }

    private func enqueuePersistence(_ operation: @escaping @Sendable () async -> Void) {
        let previous = persistenceTask
        persistenceTask = Task(priority: .utility) {
            await previous?.value
            await operation()
        }
    }

    private func runSerializedPersistence(_ operation: @escaping @Sendable () async -> Void) async {
        let previous = persistenceTask
        let task = Task(priority: .utility) {
            await previous?.value
            await operation()
        }
        persistenceTask = task
        await task.value
    }

    private func runSerializedPersistence<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let previous = persistenceTask
        let task = Task<T, Error>(priority: .utility) {
            await previous?.value
            return try await operation()
        }
        persistenceTask = Task<Void, Never>(priority: .utility) {
            _ = try? await task.value
        }
        return try await task.value
    }

    private func isAccountInBackoff(_ accountID: AccountID, at now: Date) -> Bool {
        guard let backoff = accountBackoffs[accountID] else { return false }
        return now < backoff.nextEligibleAt
    }

    private func shouldPreExpiryFreshenStandbyAccount(for provider: ProviderID, now: Date) -> Bool {
        let policy = snapshot.policy(for: provider)
        guard policy.isEnabled else {
            return false
        }
        guard let activeID = snapshot.committedActiveAccountIDs[provider],
              let activeAccount = snapshot.accounts.first(where: { $0.id == activeID && $0.provider == provider })
        else {
            return true
        }
        if !activeAccount.isEnabled
            || activeAccount.isQuarantined(at: now)
            || (activeAccount.health != .active && activeAccount.health != .ready)
        {
            return true
        }
        guard let activeSnapshot = snapshot.snapshots[activeID], activeSnapshot.provider == provider else {
            return false
        }
        let headroom = AutoSwitchEngine.effectiveHeadroom(for: activeSnapshot, policy: policy)
        return headroom <= policy.triggerRemainingFraction + Self.standbyPreExpiryHeadroomMargin + 1e-9
    }

    private func hydrateConsumedResetCreditKeys(_ persisted: [String]) {
        let trimmed = Array(persisted.suffix(Self.maxConsumedResetCreditKeys))
        consumedResetCreditKeys.removeAll(keepingCapacity: false)
        consumedResetCreditKeyOrder.removeAll(keepingCapacity: false)
        for key in trimmed where consumedResetCreditKeys.insert(key).inserted {
            consumedResetCreditKeyOrder.append(key)
        }
    }

    private func recordConsumedResetCreditKey(_ key: String) {
        guard consumedResetCreditKeys.insert(key).inserted else { return }
        consumedResetCreditKeyOrder.append(key)
        if consumedResetCreditKeyOrder.count > Self.maxConsumedResetCreditKeys {
            let evicted = consumedResetCreditKeyOrder.removeFirst()
            consumedResetCreditKeys.remove(evicted)
        }
    }

    private func markAccountDeleted(_ id: AccountID) {
        if deletedAccountIDs.insert(id).inserted {
            deletedAccountIDOrder.append(id)
            if deletedAccountIDOrder.count > Self.maxDeletedAccountIDHistory {
                let evicted = deletedAccountIDOrder.removeFirst()
                deletedAccountIDs.remove(evicted)
            }
        }
    }

    private func clearDeletedAccountMark(for id: AccountID) {
        if deletedAccountIDs.remove(id) != nil {
            deletedAccountIDOrder.removeAll { $0 == id }
        }
    }

    private func recordAccountFailureBackoff(
        for accountID: AccountID,
        error: ProviderAdapterError,
        now: Date
    ) {
        let nextFailures = (accountBackoffs[accountID]?.consecutiveFailures ?? 0) + 1
        let exponent = Double(min(nextFailures - 1, 10))
        let exponentialDelay = min(
            Self.accountBackoffMaxSeconds,
            Self.accountBackoffInitialSeconds * pow(2.0, exponent)
        )
        let delay: TimeInterval
        if case let .rateLimited(retryAfterSeconds?, _) = error,
           retryAfterSeconds.isFinite,
           retryAfterSeconds > 0
        {
            delay = min(Self.accountBackoffRetryAfterMaxSeconds, max(Self.accountBackoffInitialSeconds, retryAfterSeconds))
        } else {
            delay = exponentialDelay
        }
        accountBackoffs[accountID] = AccountFailureBackoff(
            consecutiveFailures: nextFailures,
            nextEligibleAt: now.addingTimeInterval(delay)
        )
    }

    private nonisolated static func isCredentialIdentityMismatch(_ error: ProviderAdapterError) -> Bool {
        guard case let .quarantinable(reason, message) = error else { return false }
        return reason == .invalidToken && message.localizedCaseInsensitiveContains("identity mismatch")
    }

    private nonisolated static func isCredentialIdentityMismatch(_ quarantine: QuarantineInfo?) -> Bool {
        guard let quarantine,
              quarantine.reasonCode == .invalidToken,
              let message = quarantine.message
        else {
            return false
        }
        return message.localizedCaseInsensitiveContains("identity mismatch")
    }

    internal nonisolated static func reauthorizationMismatchUserMessage(from error: Error) -> String? {
        guard case let ProviderAdapterError.invalidResponse(message) = error else { return nil }
        if message.localizedCaseInsensitiveContains("identity mismatch")
            || message.localizedCaseInsensitiveContains("does not match")
            || message.contains("不匹配")
        {
            return message
        }
        return nil
    }

    private nonisolated static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private nonisolated static func normalizedEmail(_ value: String?) -> String? {
        trimmedNonEmpty(value)?.lowercased()
    }

    private nonisolated static func safeNotificationLabel(for account: AccountProfile) -> String? {
        guard let trimmed = trimmedNonEmpty(account.label) else {
            return nil
        }
        if trimmed.contains("@") {
            return nil
        }
        guard LogRedactor.redact(trimmed) == trimmed else {
            return nil
        }
        return trimmed
    }

    private nonisolated static func requestSwitchNotificationAuthorization() async throws -> Bool {
        guard Bundle.main.bundleURL.pathExtension.lowercased() == "app" else {
            return false
        }
        return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    private nonisolated static func postRedactedNotificationIfAuthorized(
        identifier: String,
        title: String,
        body: String,
        logger: TurnaLogger
    ) async {
        guard Bundle.main.bundleURL.pathExtension.lowercased() == "app" else {
            return
        }
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else {
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: nil
        )
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            let redacted = LogRedactor.redact(error.localizedDescription)
            logger.warning(
                category: Self.logCategory,
                "Failed to deliver notification: \(redacted)"
            )
        }
    }

    private nonisolated static func validateReauthorizationIdentity(
        candidate: AccountProfile,
        target: AccountProfile,
        allProviderAccounts: [AccountProfile],
        logger: TurnaLogger
    ) throws {
        let targetEmail = normalizedEmail(target.email)
        let candidateEmail = normalizedEmail(candidate.email)
        let targetAcctID = trimmedNonEmpty(target.providerAccountID)
        let candidateAcctID = trimmedNonEmpty(candidate.providerAccountID)
        let targetUserID = normalizedEmail(target.providerUserID)
        let candidateUserID = normalizedEmail(candidate.providerUserID)
        let targetOrgID = trimmedNonEmpty(target.organizationID)
        let candidateOrgID = trimmedNonEmpty(candidate.organizationID)

        var isMismatch = false

        if let targetEmail, let candidateEmail, targetEmail != candidateEmail {
            isMismatch = true
        }
        if let targetAcctID, let candidateAcctID {
            if target.provider == .codex {
                if targetAcctID.lowercased() != candidateAcctID.lowercased() {
                    isMismatch = true
                }
            } else if targetAcctID != candidateAcctID {
                isMismatch = true
            }
        }
        if target.provider == .claude, let targetOrgID, let candidateOrgID, targetOrgID != candidateOrgID {
            isMismatch = true
        }
        if target.provider == .codex, let targetUserID, let candidateUserID, targetUserID != candidateUserID {
            isMismatch = true
        }

        let targetHasKnownIdentity = (targetEmail != nil || targetAcctID != nil || targetUserID != nil)
        if !isMismatch && targetHasKnownIdentity {
            let matchesEmail = (targetEmail != nil && targetEmail == candidateEmail)
            let matchesAcctID: Bool = {
                guard let targetAcctID, let candidateAcctID else { return false }
                return target.provider == .codex
                    ? targetAcctID.lowercased() == candidateAcctID.lowercased()
                    : targetAcctID == candidateAcctID
            }()
            let matchesUserID = (targetUserID != nil && targetUserID == candidateUserID)
            if !matchesEmail && !matchesAcctID && !matchesUserID {
                isMismatch = true
            }
        }

        if !isMismatch {
            let matchesAnotherAccount = allProviderAccounts.contains { other in
                other.id != target.id && LegacyImportMerger.matchesExistingAccount(candidate, in: [other])
            }
            if matchesAnotherAccount && !LegacyImportMerger.matchesExistingAccount(candidate, in: [target]) {
                isMismatch = true
            }
        }

        if isMismatch {
            let expectedDisplay = trimmedNonEmpty(target.email) ?? target.label
            let actualDisplay = trimmedNonEmpty(candidate.email)
                ?? trimmedNonEmpty(candidate.label)
                ?? String(localized: "unmanaged account")
            logger.warning(
                category: Self.logCategory,
                "Rejected interactive re-authorization for \(target.provider.rawValue) account \(target.id.rawValue): credential identity mismatch."
            )
            throw ProviderAdapterError.invalidResponse(
                message: String(
                    localized: "Account identity mismatch: signed in as \(actualDisplay), expected \(expectedDisplay). Please sign in with the matching account."
                )
            )
        }
    }

    private nonisolated static func inferredPaidClaudeTierFromPlan(
        plan: String?,
        rawTier: String?
    ) -> SubscriptionTier? {
        guard let planLower = trimmedNonEmpty(plan)?.lowercased() else {
            return nil
        }
        if planLower.contains("enterprise") {
            return .enterprise
        }
        if planLower.contains("team") {
            return .team
        }
        if planLower.contains("max") {
            if rawTier?.lowercased().contains("20x") == true || planLower.contains("20x") {
                return .max20x
            }
            return .max5x
        }
        if planLower == "claude_pro" || planLower == "pro" || planLower.contains("pro") {
            return .pro
        }
        return nil
    }

    private func purgeCachedAdapterState(for provider: ProviderID, accountID: AccountID) async {
        switch provider {
        case .claude:
            await claudeAdapter.purgeCachedState(for: accountID)
            await claudeHaikuAdapter.purgeCachedState(for: accountID)
        case .codex:
            await codexAdapter.purgeCachedState(for: accountID)
        case .antigravity:
            await antigravityAdapter.purgeCachedState(for: accountID)
        }
    }

    /// Merges background poll/refresh metadata into an existing `AccountProfile` without clobbering
    /// concurrent user-controlled mutations (`label`, `priority`, `isEnabled`, `autoSwitchEligible`).
    private nonisolated static func applyBackgroundAccountPatch(
        from polled: AccountProfile,
        to target: inout AccountProfile,
        isActive: Bool,
        clearCloudCompanionProjectID: Bool = false
    ) {
        if let email = polled.email, !email.isEmpty { target.email = email }
        if let plan = polled.plan, !plan.isEmpty { target.plan = plan }
        if let providerAccountID = polled.providerAccountID, !providerAccountID.isEmpty {
            target.providerAccountID = providerAccountID
        }
        if let providerUserID = polled.providerUserID, !providerUserID.isEmpty {
            target.providerUserID = providerUserID
        }
        if let organizationID = polled.organizationID, !organizationID.isEmpty {
            target.organizationID = organizationID
        }
        if let organizationName = polled.organizationName, !organizationName.isEmpty {
            target.organizationName = organizationName
        }
        if let organizationRole = polled.organizationRole, !organizationRole.isEmpty {
            target.organizationRole = organizationRole
        }
        if let workspaceRole = polled.workspaceRole, !workspaceRole.isEmpty {
            target.workspaceRole = workspaceRole
        }
        if let rawTier = polled.rawTier, !rawTier.isEmpty {
            target.rawTier = rawTier
        }
        if polled.subscriptionTier != .unknown {
            if target.provider == .claude,
               polled.subscriptionTier == .free,
               let inferredPaidTier = Self.inferredPaidClaudeTierFromPlan(
                   plan: target.plan,
                   rawTier: target.rawTier
               )
            {
                if target.subscriptionTier == .free || target.subscriptionTier == .unknown {
                    target.subscriptionTier = inferredPaidTier
                }
            } else {
                target.subscriptionTier = polled.subscriptionTier
            }
        }
        if let oauthClientKey = polled.oauthClientKey {
            target.oauthClientKey = oauthClientKey
        }
        if let deviceProfile = polled.deviceProfile {
            target.deviceProfile = deviceProfile
        }
        if let cloudCompanionProjectID = polled.cloudCompanionProjectID, !cloudCompanionProjectID.isEmpty {
            target.cloudCompanionProjectID = cloudCompanionProjectID
        } else if clearCloudCompanionProjectID && polled.provider == .antigravity && polled.cloudCompanionProjectID == nil {
            target.cloudCompanionProjectID = nil
        }
        if let profileFetchedAt = polled.profileFetchedAt {
            target.profileFetchedAt = profileFetchedAt
        }
        if let tokenExpiresAt = polled.tokenExpiresAt {
            target.tokenExpiresAt = tokenExpiresAt
        }
        if let lastRefreshedAt = polled.lastRefreshedAt {
            target.lastRefreshedAt = lastRefreshedAt
        }
        target.updatedAt = max(target.updatedAt, polled.updatedAt)

        guard target.isEnabled && target.health != .disabled else {
            target.health = .disabled
            return
        }

        switch polled.health {
        case .quarantined:
            target.health = .quarantined
            target.quarantine = polled.quarantine
            target.quarantinedUntil = polled.quarantinedUntil
        case .rateLimited:
            if target.health != .quarantined {
                target.health = .rateLimited
            }
        case .degraded:
            if target.health != .quarantined {
                target.health = .degraded
            }
        case .ready, .active:
            target.quarantine = nil
            target.quarantinedUntil = nil
            target.health = isActive ? .active : .ready
        case .disabled:
            break
        }
    }

    private nonisolated static func normalizedAntigravityQuotaSnapshot(
        _ snapshot: QuotaSnapshot
    ) -> QuotaSnapshot? {
        guard snapshot.provider == .antigravity else {
            return nil
        }
        let resolvedPools = TurnaFormatting.resolvedAntigravityPools(for: snapshot)
        guard let anchorPool = resolvedPools.first(where: { $0.kind == .gemini }) ?? resolvedPools.first else {
            return nil
        }
        let updatedPoolQuotas = snapshot.poolQuotas.isEmpty ? resolvedPools : snapshot.poolQuotas
        guard snapshot.primaryWindow != anchorPool.primaryWindow
            || snapshot.secondaryWindow != anchorPool.secondaryWindow
            || snapshot.poolQuotas != updatedPoolQuotas
        else {
            return nil
        }
        return QuotaSnapshot(
            accountID: snapshot.accountID,
            provider: snapshot.provider,
            fetchedAt: snapshot.fetchedAt,
            primaryWindow: anchorPool.primaryWindow,
            secondaryWindow: anchorPool.secondaryWindow,
            modelBuckets: snapshot.modelBuckets,
            poolQuotas: updatedPoolQuotas,
            tier: snapshot.tier,
            rawTier: snapshot.rawTier,
            resetCredits: snapshot.resetCredits,
            extraUsage: snapshot.extraUsage,
            source: snapshot.source,
            partialError: snapshot.partialError
        )
    }

    private func spawnBackgroundTask(_ operation: @escaping @Sendable () async -> Void) {
        guard !isShuttingDown else { return }
        nextBackgroundTaskID &+= 1
        let taskID = nextBackgroundTaskID
        backgroundTasks[taskID] = Task { [weak self] in
            await operation()
            await MainActor.run {
                _ = self?.backgroundTasks.removeValue(forKey: taskID)
            }
        }
    }
}
