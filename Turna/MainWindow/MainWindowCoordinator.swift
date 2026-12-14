import AppKit
import Darwin
import Observation
import SwiftUI
import TurnaCore

// MARK: - Custom Main Window (macOS 15+ Traffic-Light Alignment)

/// Custom `NSWindow` subclass that anchors traffic-light buttons at a stable inset coordinate
/// (`x = 22pt`, `y = 21pt` from window top-left) so they stay clear of the inset rounded
/// secondary settings sidebar on macOS 15+ (Sequoia and Tahoe) while preserving Apple's native inter-button pitch.
@MainActor
private final class TurnaMainWindow: NSWindow {
    private static let targetTrafficLightLeft: CGFloat = 22.0
    private static let targetTrafficLightTop: CGFloat = 21.0
    private static let defaultButtonPitch: CGFloat = 20.0

    private var nativeMinOffset: CGFloat?
    private var nativeZoomOffset: CGFloat?
    private var isRepositioningTrafficLights = false
    private weak var observedTitlebarContainer: NSView?
    private weak var observedCloseButton: NSButton?

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func tearDownTrafficLightObservers() {
        NotificationCenter.default.removeObserver(self)
        observedTitlebarContainer = nil
        observedCloseButton = nil
    }

    override func layoutIfNeeded() {
        super.layoutIfNeeded()
        repositionTrafficLights()
    }

    @objc private func handleTitlebarFrameDidChange(_ notification: Notification) {
        repositionTrafficLights()
    }

    private func installFrameObserversIfNeeded(container: NSView, closeButton: NSButton) {
        let center = NotificationCenter.default
        if observedTitlebarContainer !== container {
            if let oldContainer = observedTitlebarContainer {
                center.removeObserver(self, name: NSView.frameDidChangeNotification, object: oldContainer)
            }
            observedTitlebarContainer = container
            container.postsFrameChangedNotifications = true
            center.addObserver(
                self,
                selector: #selector(handleTitlebarFrameDidChange(_:)),
                name: NSView.frameDidChangeNotification,
                object: container
            )
        }
        if observedCloseButton !== closeButton {
            if let oldClose = observedCloseButton {
                center.removeObserver(self, name: NSView.frameDidChangeNotification, object: oldClose)
            }
            observedCloseButton = closeButton
            closeButton.postsFrameChangedNotifications = true
            center.addObserver(
                self,
                selector: #selector(handleTitlebarFrameDidChange(_:)),
                name: NSView.frameDidChangeNotification,
                object: closeButton
            )
        }
    }

    func repositionTrafficLights() {
        guard !isRepositioningTrafficLights else { return }
        guard !styleMask.contains(.fullScreen),
              let closeBtn = standardWindowButton(.closeButton),
              let minBtn = standardWindowButton(.miniaturizeButton),
              let zoomBtn = standardWindowButton(.zoomButton),
              let container = closeBtn.superview,
              minBtn.superview === container,
              zoomBtn.superview === container,
              container.bounds.height > 0,
              closeBtn.frame.height > 0
        else {
            return
        }

        installFrameObserversIfNeeded(container: container, closeButton: closeBtn)

        if nativeMinOffset == nil || nativeZoomOffset == nil {
            let measuredMin = minBtn.frame.minX - closeBtn.frame.minX
            let measuredZoom = zoomBtn.frame.minX - closeBtn.frame.minX
            if measuredMin >= 14.0, measuredZoom > measuredMin {
                let pitch = max(18.0, measuredMin)
                nativeMinOffset = pitch
                nativeZoomOffset = max(pitch * 2.0, measuredZoom)
            }
        }

        let minOffset = nativeMinOffset ?? Self.defaultButtonPitch
        let zoomOffset = nativeZoomOffset ?? (minOffset * 2.0)

        let targetY: CGFloat = if container.isFlipped {
            Self.targetTrafficLightTop
        } else {
            container.bounds.height - Self.targetTrafficLightTop - closeBtn.frame.height
        }

        let targets: [(NSButton, CGFloat)] = [
            (closeBtn, Self.targetTrafficLightLeft),
            (minBtn, Self.targetTrafficLightLeft + minOffset),
            (zoomBtn, Self.targetTrafficLightLeft + zoomOffset),
        ]

        isRepositioningTrafficLights = true
        defer { isRepositioningTrafficLights = false }

        for (button, targetX) in targets {
            if abs(button.frame.origin.x - targetX) > 0.25 || abs(button.frame.origin.y - targetY) > 0.25 {
                button.setFrameOrigin(NSPoint(x: targetX, y: targetY))
            }
        }
    }
}

// MARK: - On-Demand Destroy-on-Close Main Window Coordinator

/// Single-instance coordinator for Turna's on-demand SwiftUI main window.
///
/// The coordinator creates no SwiftUI views, view models, or `NSWindow` instances at app launch.
/// Opening the window promotes the app activation policy to `.regular`; closing the window
/// tears down all observations, breaks all view-controller/window references, returns to
/// `.accessory`, and asynchronously releases freed heap pages back to the kernel.
@MainActor
public final class MainWindowCoordinator: NSObject, NSWindowDelegate {
    private let runtime: TurnaRuntime
    private var window: TurnaMainWindow?
    private var hostingController: NSHostingController<MainWindowRootView>?
    private var viewModel: MainWindowViewModel?
    private var activationTask: Task<Void, Never>?
    private var pressureReliefTask: Task<Void, Never>?

    public init(runtime: TurnaRuntime) {
        self.runtime = runtime
        super.init()
    }

    public var isWindowLoaded: Bool {
        window != nil
    }

    public func showWindow(
        selecting section: MainWindowSection? = nil,
        pendingAction: MainWindowPendingAction? = nil
    ) {
        runtime.noteUserInteractiveActivity()
        runtime.refreshLaunchAtLoginStatus()
        pressureReliefTask?.cancel()
        pressureReliefTask = nil

        if let existingWindow = window, let existingViewModel = viewModel {
            if let pendingAction {
                existingViewModel.applyPendingAction(pendingAction)
            } else if let section {
                if section == .settings {
                    existingViewModel.openSettings(tab: existingViewModel.selectedSettingsTab)
                } else {
                    existingViewModel.selectPrimarySection(section)
                }
            }
            activateAndPresent(existingWindow)
            return
        }

        let resolvedSection: MainWindowSection
        if let pendingAction {
            resolvedSection = MainWindowViewModel.section(for: pendingAction)
        } else {
            resolvedSection = section ?? .overview
        }

        createAndPresentWindow(
            initialSection: resolvedSection,
            initialSettingsTab: .general,
            initialPendingAction: pendingAction
        )
    }

    public func openWindow(
        selecting section: MainWindowSection? = nil,
        pendingAction: MainWindowPendingAction? = nil
    ) {
        showWindow(selecting: section, pendingAction: pendingAction)
    }

    public func openSettings(selecting tab: SettingsTab = .general) {
        runtime.noteUserInteractiveActivity()
        runtime.refreshLaunchAtLoginStatus()
        pressureReliefTask?.cancel()
        pressureReliefTask = nil

        if let existingWindow = window, let existingViewModel = viewModel {
            existingViewModel.openSettings(tab: tab)
            activateAndPresent(existingWindow)
            return
        }

        createAndPresentWindow(
            initialSection: .settings,
            initialSettingsTab: tab,
            initialPendingAction: nil
        )
    }

    public func toggleSettings(defaultTab: SettingsTab = .general) {
        if let existingWindow = window,
           existingWindow.isVisible,
           let existingViewModel = viewModel,
           existingViewModel.selectedSection == .settings
        {
            runtime.noteUserInteractiveActivity()
            existingViewModel.closeSettings()
            activateAndPresent(existingWindow)
            return
        }
        openSettings(selecting: defaultTab)
    }

    public func handleMenuRefresh() {
        if let existingViewModel = viewModel {
            existingViewModel.refreshAll()
        } else {
            runtime.refreshAll()
        }
    }

    public func handleMenuNewAccount() {
        let targetProvider: ProviderID
        if let existingViewModel = viewModel {
            switch existingViewModel.selectedSection {
            case .claude:
                targetProvider = .claude
            case .codex:
                targetProvider = .codex
            case .antigravity:
                targetProvider = .antigravity
            case .settings:
                switch existingViewModel.lastPrimarySection {
                case .claude:
                    targetProvider = .claude
                case .codex:
                    targetProvider = .codex
                case .antigravity:
                    targetProvider = .antigravity
                case .overview, .settings:
                    targetProvider = runtime.snapshot.resolvedMenuBarProvider()
                }
            case .overview:
                targetProvider = runtime.snapshot.resolvedMenuBarProvider()
            }
        } else {
            targetProvider = runtime.snapshot.resolvedMenuBarProvider()
        }
        showWindow(
            selecting: MainWindowViewModel.section(for: targetProvider),
            pendingAction: .addAccount(targetProvider)
        )
    }

    public func handleMenuSelectSection(_ section: MainWindowSection) {
        showWindow(selecting: section)
    }

    private func createAndPresentWindow(
        initialSection: MainWindowSection,
        initialSettingsTab: SettingsTab,
        initialPendingAction: MainWindowPendingAction? = nil
    ) {
        let createdViewModel = MainWindowViewModel(
            runtime: runtime,
            initialSection: initialSection,
            initialSettingsTab: initialSettingsTab,
            initialPendingAction: initialPendingAction
        )
        let rootView = MainWindowRootView(viewModel: createdViewModel)
        let createdHostingController = NSHostingController(rootView: rootView)
        createdHostingController.safeAreaRegions = []
        // Prevent NSHostingController from propagating SwiftUI hover/intrinsic fittingSize changes
        // back into NSWindow contentMinSize or resizing the window on initial attach / cursor movement.
        createdHostingController.sizingOptions = []

        let defaultContentSize = NSSize(
            width: TurnaDesignMetrics.defaultWindowWidth,
            height: TurnaDesignMetrics.defaultWindowHeight
        )
        let minContentSize = NSSize(
            width: TurnaDesignMetrics.minWindowWidth,
            height: TurnaDesignMetrics.minWindowHeight
        )
        let initialRect = NSRect(origin: .zero, size: defaultContentSize)
        let createdWindow = TurnaMainWindow(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        createdWindow.identifier = NSUserInterfaceItemIdentifier("io.github.elijah7x.Turna.MainWindow")
        createdWindow.title = String(localized: "Turna")
        createdWindow.titleVisibility = .hidden
        createdWindow.titlebarAppearsTransparent = true
        createdWindow.isMovableByWindowBackground = false
        createdWindow.isReleasedWhenClosed = false
        createdWindow.tabbingMode = .disallowed

        let toolbar = NSToolbar(identifier: "TurnaMainToolbar")
        toolbar.allowsUserCustomization = false
        toolbar.displayMode = .iconOnly
        createdWindow.toolbar = toolbar
        createdWindow.toolbarStyle = .unified
        createdWindow.titlebarSeparatorStyle = .none

        createdWindow.contentViewController = createdHostingController
        // Apply minSize and explicit default content size AFTER assigning contentViewController
        // (AppKit's contentViewController setter otherwise shrinks the window to fittingSize).
        createdWindow.contentMinSize = minContentSize
        createdWindow.minSize = minContentSize
        createdWindow.setContentSize(defaultContentSize)
        createdWindow.delegate = self
        createdWindow.center()
        _ = createdWindow.setFrameAutosaveName("TurnaMainWindowV2_1")
        if createdWindow.frame.width < minContentSize.width || createdWindow.frame.height < minContentSize.height {
            createdWindow.setContentSize(
                NSSize(
                    width: max(createdWindow.frame.width, defaultContentSize.width),
                    height: max(createdWindow.frame.height, defaultContentSize.height)
                )
            )
            createdWindow.center()
        }

        self.viewModel = createdViewModel
        self.hostingController = createdHostingController
        self.window = createdWindow

        activateAndPresent(createdWindow)
    }

    private func activateAndPresent(_ targetWindow: TurnaMainWindow) {
        activationTask?.cancel()
        activationTask = nil

        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if targetWindow.isMiniaturized {
            targetWindow.deminiaturize(nil)
        }
        targetWindow.makeKeyAndOrderFront(nil)
        targetWindow.repositionTrafficLights()

        activationTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self, let activeWindow = self.window else {
                return
            }
            NSApp.activate(ignoringOtherApps: true)
            if activeWindow.isMiniaturized {
                activeWindow.deminiaturize(nil)
            }
            activeWindow.makeKeyAndOrderFront(nil)
            activeWindow.repositionTrafficLights()
            self.activationTask = nil
        }
    }

    public func closeWindowIfOpen() {
        activationTask?.cancel()
        activationTask = nil
        window?.close()
    }

    // MARK: - NSWindowDelegate

    public func windowDidResize(_ notification: Notification) {
        repositionTrafficLightsIfNeeded(for: notification)
    }

    public func windowDidEndLiveResize(_ notification: Notification) {
        repositionTrafficLightsIfNeeded(for: notification)
    }

    public func windowDidExitFullScreen(_ notification: Notification) {
        repositionTrafficLightsIfNeeded(for: notification)
    }

    private func repositionTrafficLightsIfNeeded(for notification: Notification) {
        guard let targetWindow = notification.object as? TurnaMainWindow,
              targetWindow === window
        else {
            return
        }
        targetWindow.repositionTrafficLights()
    }

    public func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow,
              closingWindow === window
        else {
            return
        }

        // 0) Cancel any pending foreground-activation task before returning to accessory mode.
        activationTask?.cancel()
        activationTask = nil

        // 1) Tear down ViewModel observer & cancel all in-flight view tasks.
        viewModel?.teardown()

        // 2) Sever window delegate, toolbar, traffic-light observers, and hosting view / controller references.
        (closingWindow as? TurnaMainWindow)?.tearDownTrafficLightObservers()
        closingWindow.delegate = nil
        closingWindow.toolbar?.delegate = nil
        closingWindow.toolbar = nil
        closingWindow.contentViewController = nil
        closingWindow.contentView = nil

        // 3) Release strong references to NSHostingController, ViewModel, and NSWindow.
        hostingController = nil
        viewModel = nil
        window = nil

        // 4) Immediately return activation policy to background menu-bar accessory mode.
        NSApp.setActivationPolicy(.accessory)

        // 5) After 250ms, if no main window has reopened, ask libmalloc to return freed pages.
        pressureReliefTask?.cancel()
        pressureReliefTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self, self.window == nil else {
                return
            }
            DispatchQueue.global(qos: .utility).async {
                malloc_zone_pressure_relief(nil, 0)
            }
        }
    }
}

// MARK: - Ephemeral Main Window ViewModel

/// Ephemeral `@Observable` state container created exclusively while the main window is open.
@MainActor
@Observable
final class MainWindowViewModel {
    struct PendingActionTicket: Equatable {
        let id = UUID()
        let action: MainWindowPendingAction
    }

    let runtime: TurnaRuntime

    var snapshot: TurnaUISnapshot
    var selectedSection: MainWindowSection
    var lastPrimarySection: MainWindowSection
    var selectedSettingsTab: SettingsTab
    var policySettingsProvider: ProviderID
    var diagnosticLogDiskBytes: Int = 0
    var pendingActionTicket: PendingActionTicket?
    private(set) var isAntigravityCLILoginAvailable: Bool = false

    // Inline Read-Only Import Wizard state
    var showImportWizardManually: Bool = false
    var discoveredCandidates: [DiscoveredImportCandidate] = []
    var selectedCandidateIDs: Set<String> = []
    var hasCompletedInitialScan: Bool = false
    private(set) var hasCompletedInteractiveImportScan: Bool = false
    var isScanningImportCandidates: Bool = false
    var isImportingCandidates: Bool = false
    var lastImportSummary: LegacyImportSummary?
    var importErrorMessage: String?

    // Ephemeral inline feedback state (cleared on teardown)
    var transientStatusMessage: String?
    var transientErrorMessage: String?

    @ObservationIgnored
    private var observerToken: UUID?

    @ObservationIgnored
    private var activeTasks: [UUID: Task<Void, Never>] = [:]

    @ObservationIgnored
    private var isTornDown: Bool = false

    init(
        runtime: TurnaRuntime,
        initialSection: MainWindowSection,
        initialSettingsTab: SettingsTab = .general,
        initialPendingAction: MainWindowPendingAction? = nil
    ) {
        let resolvedSection = initialPendingAction.map(Self.section(for:)) ?? initialSection
        self.runtime = runtime
        self.snapshot = runtime.snapshot
        self.selectedSection = resolvedSection
        self.lastPrimarySection = resolvedSection == .settings ? .overview : resolvedSection
        self.selectedSettingsTab = initialSettingsTab
        self.policySettingsProvider = Self.provider(for: resolvedSection) ?? .claude
        self.pendingActionTicket = initialPendingAction.map { PendingActionTicket(action: $0) }

        self.observerToken = runtime.addObserver { [weak self] updatedSnapshot in
            guard let self, !self.isTornDown else { return }
            self.snapshot = updatedSnapshot
        }

        refreshAntigravityOAuthConfigurationState()
    }

    func teardown() {
        guard !isTornDown else { return }
        isTornDown = true

        if let token = observerToken {
            runtime.removeObserver(token: token)
            observerToken = nil
        }

        for task in activeTasks.values {
            task.cancel()
        }
        activeTasks.removeAll()
    }

    // MARK: - Routing Helpers

    var isShowingSettings: Bool {
        selectedSection == .settings
    }

    func selectPrimarySection(_ section: MainWindowSection) {
        guard section != .settings else {
            openSettings(tab: selectedSettingsTab)
            return
        }
        lastPrimarySection = section
        if let provider = Self.provider(for: section) {
            policySettingsProvider = provider
        }
        selectedSection = section
    }

    func openSettings(tab: SettingsTab = .general) {
        if selectedSection != .settings {
            lastPrimarySection = selectedSection
            if let provider = Self.provider(for: selectedSection) {
                policySettingsProvider = provider
            }
        }
        selectedSettingsTab = tab
        selectedSection = .settings
    }

    func returnToMainInterface() {
        selectedSection = lastPrimarySection == .settings ? .overview : lastPrimarySection
    }

    func closeSettings() {
        returnToMainInterface()
    }

    func beginAddAccount(for provider: ProviderID) {
        applyPendingAction(.addAccount(provider))
    }

    func beginReauthorizeAccount(_ account: AccountProfile) {
        applyPendingAction(.reauthorizeAccount(account.provider, account.id))
    }

    func applyPendingAction(_ pendingAction: MainWindowPendingAction?) {
        guard let pendingAction else { return }
        runtime.noteUserInteractiveActivity()
        let targetSection = Self.section(for: pendingAction)
        selectPrimarySection(targetSection)
        pendingActionTicket = PendingActionTicket(action: pendingAction)
    }

    func consumePendingAction(for provider: ProviderID) -> MainWindowPendingAction? {
        guard let ticket = pendingActionTicket else { return nil }
        switch ticket.action {
        case let .addAccount(targetProvider) where targetProvider == provider:
            pendingActionTicket = nil
            return ticket.action
        case let .reauthorizeAccount(targetProvider, _) where targetProvider == provider:
            pendingActionTicket = nil
            return ticket.action
        default:
            return nil
        }
    }

    static func section(for pendingAction: MainWindowPendingAction) -> MainWindowSection {
        switch pendingAction {
        case let .addAccount(provider), let .reauthorizeAccount(provider, _):
            return section(for: provider)
        }
    }

    static func section(for provider: ProviderID) -> MainWindowSection {
        switch provider {
        case .claude:
            return .claude
        case .codex:
            return .codex
        case .antigravity:
            return .antigravity
        }
    }

    private static func provider(for section: MainWindowSection) -> ProviderID? {
        switch section {
        case .claude:
            return .claude
        case .codex:
            return .codex
        case .antigravity:
            return .antigravity
        case .overview, .settings:
            return nil
        }
    }

    // MARK: - Derived Read-Only Helpers

    var shouldShowImportWizard: Bool {
        showImportWizardManually
            || isImportingCandidates
            || lastImportSummary != nil
            || (snapshot.accounts.isEmpty && !snapshot.hasDismissedImportWizard)
    }

    func accounts(for provider: ProviderID) -> [AccountProfile] {
        snapshot.accounts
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

    func activeAccount(for provider: ProviderID) -> AccountProfile? {
        guard let activeID = snapshot.activeAccountIDs[provider] else {
            return nil
        }
        return snapshot.accounts.first { $0.id == activeID && $0.provider == provider }
    }

    func quotaSnapshot(for accountID: AccountID) -> QuotaSnapshot? {
        snapshot.snapshots[accountID]
    }

    func policy(for provider: ProviderID) -> AutoSwitchPolicy {
        snapshot.policies[provider] ?? .default
    }

    func isExistingManagedAccount(_ candidate: DiscoveredImportCandidate) -> Bool {
        let profile = candidate.profile
        let key = profile.deduplicationKey
        let candidateEmail = Self.normalizedLowercased(profile.email)
        let candidateAccountID = Self.normalizedLowercased(profile.providerAccountID)
        let candidateUserID = Self.normalizedLowercased(profile.providerUserID)
        let candidateOrgID = Self.normalizedTrimmed(profile.organizationID)

        return snapshot.accounts.contains { existing in
            guard existing.provider == profile.provider else { return false }
            if existing.deduplicationKey == key {
                return true
            }

            let existingEmail = Self.normalizedLowercased(existing.email)
            let existingAccountID = Self.normalizedLowercased(existing.providerAccountID)
            let existingUserID = Self.normalizedLowercased(existing.providerUserID)
            let existingOrgID = Self.normalizedTrimmed(existing.organizationID)

            // Never conflate two distinct Claude organizations or two distinct Codex Team seats.
            if profile.provider == .claude,
               let existingOrgID, let candidateOrgID,
               existingOrgID != candidateOrgID
            {
                return false
            }
            if profile.provider == .codex {
                if let existingUserID, let candidateUserID, existingUserID != candidateUserID {
                    return false
                }
                if let existingEmail, let candidateEmail, existingEmail != candidateEmail {
                    return false
                }
            }

            if let existingAccountID, let candidateAccountID, existingAccountID == candidateAccountID {
                return true
            }
            if let existingEmail, let candidateEmail, existingEmail == candidateEmail {
                if existingAccountID == nil || candidateAccountID == nil {
                    return true
                }
            }
            return false
        }
    }

    private static func normalizedTrimmed(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func normalizedLowercased(_ value: String?) -> String? {
        normalizedTrimmed(value)?.lowercased()
    }

    func latestSplitBrainEvent(for provider: ProviderID) -> SplitBrainAuditEvent? {
        snapshot.splitBrainEvents.last { $0.provider == provider }
    }

    func quarantinedAccounts(for provider: ProviderID, now: Date = Date()) -> [AccountProfile] {
        accounts(for: provider).filter { $0.isQuarantined(at: now) }
    }

    // MARK: - Task Tracking

    @discardableResult
    private func trackTask(_ operation: @escaping @MainActor () async -> Void) -> UUID {
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            defer {
                self?.activeTasks.removeValue(forKey: id)
            }
            guard let self, !self.isTornDown else { return }
            await operation()
        }
        activeTasks[id] = task
        return id
    }

    // MARK: - Runtime Actions

    func clearTransientMessages() {
        transientStatusMessage = nil
        transientErrorMessage = nil
    }

    func navigateToProvider(_ provider: ProviderID) {
        switch provider {
        case .claude:
            selectPrimarySection(.claude)
        case .codex:
            selectPrimarySection(.codex)
        case .antigravity:
            selectPrimarySection(.antigravity)
        }
    }

    func refreshAll() {
        clearTransientMessages()
        runtime.refreshAll()
    }

    func refresh(provider: ProviderID) {
        clearTransientMessages()
        runtime.refresh(provider: provider)
    }

    /// Triggers an immediate `<1ms` optimistic account switch on `@MainActor`.
    func switchAccount(provider: ProviderID, to accountID: AccountID) {
        clearTransientMessages()
        runtime.switchAccount(provider: provider, to: accountID, reason: .manual)
    }

    func updatePolicy(_ policy: AutoSwitchPolicy, for provider: ProviderID) {
        runtime.updatePolicy(policy, for: provider)
    }

    func reorderAccounts(provider: ProviderID, orderedIDs: [AccountID]) {
        runtime.reorderAccounts(provider: provider, orderedIDs: orderedIDs)
    }

    func moveAccount(provider: ProviderID, id: AccountID, direction: Int) {
        guard direction != 0 else { return }
        var ordered = accounts(for: provider).map(\.id)
        guard let currentIndex = ordered.firstIndex(of: id) else { return }
        let targetIndex = max(0, min(ordered.count - 1, currentIndex + direction))
        guard targetIndex != currentIndex else { return }
        let moved = ordered.remove(at: currentIndex)
        ordered.insert(moved, at: targetIndex)
        reorderAccounts(provider: provider, orderedIDs: ordered)
    }

    func renameAccount(id: AccountID, label: String) {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        runtime.renameAccount(id: id, label: trimmed)
    }

    func setAccountEnabled(id: AccountID, isEnabled: Bool) {
        runtime.setAccountEnabled(id: id, isEnabled: isEnabled)
    }

    func removeAccount(id: AccountID) {
        runtime.removeAccount(id: id)
    }

    func dismissRollbackNotice(for provider: ProviderID) {
        runtime.dismissRollbackNotice(for: provider)
    }

    func restartCodexDesktop() {
        runtime.restartCodexDesktopGracefully()
    }

    func dismissDesktopRestartAdvisory(for provider: ProviderID) {
        runtime.dismissDesktopRestartAdvisory(for: provider)
    }

    func dismissSplitBrainWarning(for provider: ProviderID) {
        runtime.dismissSplitBrainWarning(for: provider)
    }

    // MARK: - Import Wizard Actions

    func openImportWizardAndRescan() {
        showImportWizardManually = true
        lastImportSummary = nil
        importErrorMessage = nil
        selectPrimarySection(.overview)
        scanImportCandidates()
    }

    func scanImportCandidatesIfNeeded() {
        guard !hasCompletedInitialScan, !isScanningImportCandidates else { return }
        scanImportCandidates(allowInteractivePrompt: false)
    }

    func scanImportCandidates(allowInteractivePrompt: Bool = true) {
        guard !isScanningImportCandidates else { return }
        isScanningImportCandidates = true
        importErrorMessage = nil
        lastImportSummary = nil

        trackTask {
            defer { self.isScanningImportCandidates = false }
            let candidates = await self.runtime.scanLegacyImportCandidates(
                allowInteractivePrompt: allowInteractivePrompt
            )
            guard !Task.isCancelled, !self.isTornDown else { return }
            self.discoveredCandidates = candidates
            self.selectedCandidateIDs = Set(
                candidates
                    .filter { $0.credentials != nil && !self.isExistingManagedAccount($0) }
                    .map(\.id)
            )
            self.hasCompletedInitialScan = true
            if allowInteractivePrompt {
                self.hasCompletedInteractiveImportScan = true
            }
        }
    }

    func toggleCandidateSelection(_ candidateID: String) {
        if selectedCandidateIDs.contains(candidateID) {
            selectedCandidateIDs.remove(candidateID)
        } else {
            selectedCandidateIDs.insert(candidateID)
        }
    }

    func importSelectedCandidates() {
        guard !isImportingCandidates else { return }
        let selected = discoveredCandidates.filter { selectedCandidateIDs.contains($0.id) }
        guard !selected.isEmpty else { return }

        showImportWizardManually = true
        isImportingCandidates = true
        importErrorMessage = nil

        trackTask {
            defer { self.isImportingCandidates = false }
            do {
                let summary = try await self.runtime.importLegacyCandidates(selected)
                guard !Task.isCancelled, !self.isTornDown else { return }
                self.lastImportSummary = summary
            } catch {
                guard !Task.isCancelled, !self.isTornDown else { return }
                self.importErrorMessage = Self.cleanUserError(error)
            }
        }
    }

    func dismissImportWizard() {
        showImportWizardManually = false
        lastImportSummary = nil
        importErrorMessage = nil
        runtime.dismissImportWizard()
    }

    // MARK: - User-Initiated Sign-In, Live Sync & Manual Account Entry

    func startOAuthLogin(
        provider: ProviderID,
        label: String?,
        antigravityClientKey: AntigravityOAuthClientKey?,
        openURL: (@MainActor (URL) -> Void)? = nil,
        onObservedBrowserURL: (@MainActor (URL) -> Void)? = nil
    ) async throws -> AccountProfile {
        runtime.noteUserInteractiveActivity()
        let trimmedLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedLabel = (trimmedLabel?.isEmpty == false) ? trimmedLabel : nil
        return try await runtime.startOAuthLogin(
            provider: provider,
            label: resolvedLabel,
            antigravityClientKey: provider == .antigravity ? (antigravityClientKey ?? .enterprise) : nil,
            openURL: { url in
                if let openURL {
                    openURL(url)
                } else {
                    NSWorkspace.shared.open(url)
                }
            },
            onObservedBrowserURL: onObservedBrowserURL
        )
    }

    func reauthorizeAccountInteractively(
        accountID: AccountID,
        preferredLabel: String? = nil,
        antigravityClientKey: AntigravityOAuthClientKey? = nil,
        openURL: (@MainActor (URL) -> Void)? = nil,
        onObservedBrowserURL: (@MainActor (URL) -> Void)? = nil
    ) async throws -> AccountProfile {
        runtime.noteUserInteractiveActivity()
        let trimmedLabel = preferredLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedLabel = (trimmedLabel?.isEmpty == false) ? trimmedLabel : nil
        return try await runtime.reauthorizeAccountInteractively(
            accountID: accountID,
            preferredLabel: resolvedLabel,
            antigravityClientKey: antigravityClientKey,
            openURL: { url in
                if let openURL {
                    openURL(url)
                } else {
                    NSWorkspace.shared.open(url)
                }
            },
            onObservedBrowserURL: onObservedBrowserURL
        )
    }

    func syncLiveAccount(
        provider: ProviderID,
        reauthorizing existingAccount: AccountProfile? = nil,
        preferredLabel: String? = nil,
        antigravityClientKey: AntigravityOAuthClientKey? = nil
    ) async throws -> AccountProfile {
        runtime.noteUserInteractiveActivity()
        let trimmedPreferredLabel = Self.normalizedTrimmed(preferredLabel)

        guard let existingAccount else {
            var synced = try await runtime.syncLiveAccount(provider: provider)
            if let trimmedPreferredLabel, trimmedPreferredLabel != synced.label {
                renameAccount(id: synced.id, label: trimmedPreferredLabel)
                synced.label = trimmedPreferredLabel
            }
            return synced
        }

        let scannedLiveCandidate = await Self.inspectCurrentLiveCLICandidate(for: provider)
        let liveCandidate: DiscoveredImportCandidate?
        if let scannedLiveCandidate, provider == .antigravity {
            liveCandidate = await runtime.enrichAntigravityLiveCandidateIfNeeded(scannedLiveCandidate)
        } else {
            liveCandidate = scannedLiveCandidate
        }
        guard let liveCandidate, let liveCredentials = liveCandidate.credentials else {
            throw ProviderAdapterError.invalidResponse(
                message: String(localized: "No active local CLI login was found for \(provider.displayName).")
            )
        }

        try Self.validateReauthorizationIdentity(
            liveProfile: liveCandidate.profile,
            target: existingAccount,
            allProviderAccounts: accounts(for: provider)
        )

        if LegacyImportMerger.matchesExistingAccount(liveCandidate.profile, in: [existingAccount]) {
            var synced = try await runtime.syncLiveAccount(provider: provider)
            if let trimmedPreferredLabel, trimmedPreferredLabel != synced.label {
                renameAccount(id: existingAccount.id, label: trimmedPreferredLabel)
                synced.label = trimmedPreferredLabel
            }
            return synced
        }

        let resolvedLabel = trimmedPreferredLabel ?? existingAccount.label
        let resolvedClientKey = liveCandidate.profile.oauthClientKey
            ?? antigravityClientKey
            ?? existingAccount.oauthClientKey
        return try await addManualAccount(
            provider: provider,
            existingAccountID: existingAccount.id,
            label: resolvedLabel,
            email: liveCandidate.profile.email ?? existingAccount.email,
            credentials: liveCredentials,
            antigravityClientKey: provider == .antigravity ? (resolvedClientKey ?? .enterprise) : nil
        )
    }

    private nonisolated static func inspectCurrentLiveCLICandidate(
        for provider: ProviderID
    ) async -> DiscoveredImportCandidate? {
        let now = Date()
        let homeDir = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        let skippedLegacyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("__turna-live-verify-\(UUID().uuidString)__", isDirectory: true)
        let keychainBridge = SharedKeychainBridge()

        switch provider {
        case .claude:
            let importer = ClaudeSwapImporter(
                homeDirectory: homeDir,
                sharedKeychainBridge: keychainBridge
            )
            return (await importer.scanLiveCandidateOnly(now: now, allowInteractivePrompt: true)).first

        case .codex:
            let importer = CodexSwitcherImporter(
                homeDirectory: homeDir,
                switcherDirectoryURL: skippedLegacyDir
            )
            return (try? await importer.scanCandidates(now: now))?.first

        case .antigravity:
            let liveOnlyEnv = AntigravityEnvironment(
                homeDirectory: homeDir,
                antigravityToolsDirURL: skippedLegacyDir
            )
            let importer = AntigravityToolsImporter(
                environment: liveOnlyEnv,
                sharedKeychainBridge: keychainBridge
            )
            return await importer.scanLiveCandidateOnly(now: now, preferAuthoritativeKeychain: true)
        }
    }

    private nonisolated static func validateReauthorizationIdentity(
        liveProfile: AccountProfile,
        target: AccountProfile,
        allProviderAccounts: [AccountProfile]
    ) throws {
        func trimmed(_ raw: String?) -> String? {
            guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
                return nil
            }
            return s
        }
        func lower(_ raw: String?) -> String? {
            trimmed(raw)?.lowercased()
        }

        let targetEmail = lower(target.email)
        let liveEmail = lower(liveProfile.email)
        let targetAcctID = trimmed(target.providerAccountID)
        let liveAcctID = trimmed(liveProfile.providerAccountID)
        let targetUserID = lower(target.providerUserID)
        let liveUserID = lower(liveProfile.providerUserID)
        let targetOrgID = trimmed(target.organizationID)
        let liveOrgID = trimmed(liveProfile.organizationID)

        var isMismatch = false

        if let targetEmail, let liveEmail, targetEmail != liveEmail {
            isMismatch = true
        }
        if let targetAcctID, let liveAcctID {
            if target.provider == .codex {
                if targetAcctID.lowercased() != liveAcctID.lowercased() {
                    isMismatch = true
                }
            } else if targetAcctID != liveAcctID {
                isMismatch = true
            }
        }
        if target.provider == .claude, let targetOrgID, let liveOrgID, targetOrgID != liveOrgID {
            isMismatch = true
        }
        if target.provider == .codex, let targetUserID, let liveUserID, targetUserID != liveUserID {
            isMismatch = true
        }

        let targetHasKnownIdentity = (targetEmail != nil || targetAcctID != nil || targetUserID != nil)
        if !isMismatch && targetHasKnownIdentity {
            let matchesEmail = (targetEmail != nil && targetEmail == liveEmail)
            let matchesAcctID: Bool = {
                guard let targetAcctID, let liveAcctID else { return false }
                return target.provider == .codex
                    ? targetAcctID.lowercased() == liveAcctID.lowercased()
                    : targetAcctID == liveAcctID
            }()
            let matchesUserID = (targetUserID != nil && targetUserID == liveUserID)
            if !matchesEmail && !matchesAcctID && !matchesUserID {
                isMismatch = true
            }
        }

        if !isMismatch {
            let matchesAnotherAccount = allProviderAccounts.contains { other in
                other.id != target.id && LegacyImportMerger.matchesExistingAccount(liveProfile, in: [other])
            }
            if matchesAnotherAccount && !LegacyImportMerger.matchesExistingAccount(liveProfile, in: [target]) {
                isMismatch = true
            }
        }

        if isMismatch {
            let expectedDisplay = trimmed(target.email) ?? target.label
            let actualDisplay = trimmed(liveProfile.email)
                ?? trimmed(liveProfile.label)
                ?? String(localized: "unmanaged account")
            throw ProviderAdapterError.invalidResponse(
                message: String(
                    localized: "Account identity mismatch: signed in as \(actualDisplay), expected \(expectedDisplay). Please sign in with the matching account."
                )
            )
        }
    }

    var configuredAntigravityOAuthChannels: Set<AntigravityOAuthClientKey> {
        snapshot.configuredAntigravityOAuthChannels
    }

    func refreshAntigravityOAuthConfigurationState() {
        trackTask {
            let cliLoginAvailable = await self.runtime.canAuthorizeAntigravityViaLocalCLI()
            guard !Task.isCancelled, !self.isTornDown else { return }
            self.isAntigravityCLILoginAvailable = cliLoginAvailable
        }
    }

    func saveAntigravityOAuthClientConfig(
        channel: AntigravityOAuthClientKey,
        clientID: String,
        clientSecret: String
    ) async throws {
        try await runtime.saveAntigravityOAuthClientConfig(
            channel: channel,
            clientID: clientID,
            clientSecret: clientSecret
        )
    }

    @discardableResult
    func importAntigravityOAuthClientConfigFile(from url: URL) async throws -> Set<AntigravityOAuthClientKey> {
        try await runtime.importAntigravityOAuthClientConfigFile(from: url)
    }

    func addManualAccount(
        provider: ProviderID,
        existingAccountID: AccountID? = nil,
        label: String,
        email: String?,
        credentials: AccountCredentials,
        antigravityClientKey: AntigravityOAuthClientKey?
    ) async throws -> AccountProfile {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEmail = email?.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await runtime.addManualAccount(
            provider: provider,
            existingAccountID: existingAccountID,
            label: trimmedLabel,
            email: (trimmedEmail?.isEmpty == false) ? trimmedEmail : nil,
            credentials: credentials,
            antigravityClientKey: provider == .antigravity ? (antigravityClientKey ?? .enterprise) : nil
        )
    }

    // MARK: - Settings & Diagnostics Actions

    func setMenuBarWindowMode(_ mode: MenuBarWindowMode) {
        runtime.setMenuBarWindowMode(mode)
    }

    func setMenuBarProvider(_ provider: ProviderID) {
        runtime.setMenuBarProvider(provider)
    }

    func setCodexAppRestartStrategy(_ strategy: CodexAppRestartStrategy) {
        runtime.setCodexAppRestartStrategy(strategy)
    }

    func setEnableClaudeHaikuProbe(_ enabled: Bool) {
        runtime.setEnableClaudeHaikuProbe(enabled)
    }

    func setAutoConsumeCodexResetCredits(_ enabled: Bool) {
        runtime.setAutoConsumeCodexResetCredits(enabled)
    }

    func setEnableSwitchNotifications(_ enabled: Bool) {
        runtime.setEnableSwitchNotifications(enabled)
    }

    func setLaunchAtLoginEnabled(_ enabled: Bool) {
        runtime.setLaunchAtLoginEnabled(enabled)
    }

    func exportRedactedDiagnostics() async -> String {
        await runtime.exportRedactedDiagnostics()
    }

    func revealLogsInFinder() {
        let logsURL = runtime.logsDirectoryURL
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: logsURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([logsURL])
            return
        }
        let parentURL = logsURL.deletingLastPathComponent()
        if fileManager.fileExists(atPath: parentURL.path) {
            NSWorkspace.shared.open(parentURL)
            return
        }
        let fallbackLogsURL = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
        NSWorkspace.shared.open(fallbackLogsURL)
    }

    func clearDiagnosticLogs() async {
        await runtime.clearDiagnosticLogs()
        await refreshLogDiskSize()
    }

    func refreshLogDiskSize() async {
        let bytes = await runtime.diagnosticLogDiskBytes()
        guard !isTornDown else { return }
        diagnosticLogDiskBytes = bytes
    }

    // MARK: - Calm Error Sanitization

    static func cleanUserError(_ error: Error) -> String {
        TurnaFormatting.localizedErrorMessage(for: error)
    }
}
