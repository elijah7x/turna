import AppKit
import AppUpdateKit
import SwiftUI
import TurnaCore

// MARK: - Design Contract Metrics & Liquid Glass v2 Palette

enum TurnaDesignMetrics {
    static let defaultWindowWidth: CGFloat = 1060
    static let defaultWindowHeight: CGFloat = 720
    static let minWindowWidth: CGFloat = 960
    static let minWindowHeight: CGFloat = 600
    static let navColumnWidth: CGFloat = 88
    static let pillRailWidth: CGFloat = 46
    static let settingsSidebarWidth: CGFloat = 228
    static let sectionSpacing: CGFloat = 36
    static let minRowHeight: CGFloat = 48
    static let standardPillHeight: CGFloat = 28
    static let compactPillHeight: CGFloat = 24
    static let trayCornerRadius: CGFloat = 16
    static let modalTrayCornerRadius: CGFloat = 14
    static let cardCornerRadius: CGFloat = 14
    static let podCornerRadius: CGFloat = 10
    static let quotaPodWidth: CGFloat = 186
    static let switchSlotWidth: CGFloat = 64
    static let modalSheetWidth: CGFloat = 560
}

enum TurnaDesignPalette {
    // Adaptive 4-tier neutral ink ladder (Light / Dark)
    static let inkPrimary = dynamicColor(
        light: (17.0 / 255.0, 22.0 / 255.0, 31.0 / 255.0, 1.0),
        dark: (241.0 / 255.0, 244.0 / 255.0, 249.0 / 255.0, 1.0)
    )
    static let inkSecondary = dynamicColor(
        light: (67.0 / 255.0, 78.0 / 255.0, 94.0 / 255.0, 1.0),
        dark: (184.0 / 255.0, 193.0 / 255.0, 208.0 / 255.0, 1.0)
    )
    static let inkTertiary = dynamicColor(
        light: (104.0 / 255.0, 115.0 / 255.0, 133.0 / 255.0, 1.0),
        dark: (134.0 / 255.0, 144.0 / 255.0, 162.0 / 255.0, 1.0)
    )
    static let inkQuaternary = dynamicColor(
        light: (149.0 / 255.0, 160.0 / 255.0, 176.0 / 255.0, 1.0),
        dark: (92.0 / 255.0, 102.0 / 255.0, 120.0 / 255.0, 1.0)
    )

    // Top-level Liquid Glass window adaptive tint wash over .underWindowBackground
    static let windowGlassTint = dynamicColor(
        light: (248.0 / 255.0, 250.0 / 255.0, 253.0 / 255.0, 0.42),
        dark: (27.0 / 255.0, 31.0 / 255.0, 39.0 / 255.0, 0.42)
    )

    // Inner flat shadowless washes (zero nested blur, zero card drop shadows)
    static let trayFill = dynamicColor(
        light: (15.0 / 255.0, 23.0 / 255.0, 42.0 / 255.0, 0.036),
        dark: (1.0, 1.0, 1.0, 0.048)
    )
    static let trayHoverFill = dynamicColor(
        light: (15.0 / 255.0, 23.0 / 255.0, 42.0 / 255.0, 0.052),
        dark: (1.0, 1.0, 1.0, 0.068)
    )
    static let trayHairline = dynamicColor(
        light: (15.0 / 255.0, 23.0 / 255.0, 42.0 / 255.0, 0.075),
        dark: (1.0, 1.0, 1.0, 0.08)
    )

    static let cardActiveFill = dynamicColor(
        light: (1.0, 1.0, 1.0, 0.95),
        dark: (1.0, 1.0, 1.0, 0.095)
    )
    static let cardStandbyFill = dynamicColor(
        light: (15.0 / 255.0, 23.0 / 255.0, 42.0 / 255.0, 0.032),
        dark: (1.0, 1.0, 1.0, 0.036)
    )
    static let cardStandbyHoverFill = dynamicColor(
        light: (1.0, 1.0, 1.0, 0.52),
        dark: (1.0, 1.0, 1.0, 0.064)
    )

    // Floating pill rail & secondary settings sidebar
    static let pillRailFill = dynamicColor(
        light: (1.0, 1.0, 1.0, 0.50),
        dark: (1.0, 1.0, 1.0, 0.065)
    )
    static let pillRailBorder = dynamicColor(
        light: (15.0 / 255.0, 23.0 / 255.0, 42.0 / 255.0, 0.08),
        dark: (1.0, 1.0, 1.0, 0.11)
    )
    static let pillRailActiveFill = dynamicColor(
        light: (1.0, 1.0, 1.0, 0.95),
        dark: (1.0, 1.0, 1.0, 0.17)
    )
    static let pillRailActiveBorder = dynamicColor(
        light: (15.0 / 255.0, 23.0 / 255.0, 42.0 / 255.0, 0.075),
        dark: (1.0, 1.0, 1.0, 0.14)
    )
    static let railDotRing = dynamicColor(
        light: (248.0 / 255.0, 250.0 / 255.0, 253.0 / 255.0, 0.92),
        dark: (31.0 / 255.0, 35.0 / 255.0, 44.0 / 255.0, 0.95)
    )

    static let settingsSidebarFill = dynamicColor(
        light: (15.0 / 255.0, 23.0 / 255.0, 42.0 / 255.0, 0.042),
        dark: (1.0, 1.0, 1.0, 0.052)
    )
    static let settingsNavActiveFill = dynamicColor(
        light: (1.0, 1.0, 1.0, 0.82),
        dark: (1.0, 1.0, 1.0, 0.13)
    )

    static let rowHoverFill = dynamicColor(
        light: (15.0 / 255.0, 23.0 / 255.0, 42.0 / 255.0, 0.048),
        dark: (1.0, 1.0, 1.0, 0.065)
    )
    static let chipFill = dynamicColor(
        light: (15.0 / 255.0, 23.0 / 255.0, 42.0 / 255.0, 0.052),
        dark: (1.0, 1.0, 1.0, 0.072)
    )
    static let podFill = dynamicColor(
        light: (15.0 / 255.0, 23.0 / 255.0, 42.0 / 255.0, 0.034),
        dark: (1.0, 1.0, 1.0, 0.044)
    )
    static let podActiveFill = podFill
    static let ringTrack = dynamicColor(
        light: (15.0 / 255.0, 23.0 / 255.0, 42.0 / 255.0, 0.085),
        dark: (1.0, 1.0, 1.0, 0.11)
    )
    static let inputFill = dynamicColor(
        light: (1.0, 1.0, 1.0, 0.86),
        dark: (14.0 / 255.0, 17.0 / 255.0, 24.0 / 255.0, 0.68)
    )
    static let inputStroke = dynamicColor(
        light: (15.0 / 255.0, 23.0 / 255.0, 42.0 / 255.0, 0.11),
        dark: (1.0, 1.0, 1.0, 0.13)
    )
    static let inputFocusHalo = dynamicColor(
        light: (56.0 / 255.0, 116.0 / 255.0, 203.0 / 255.0, 0.24),
        dark: (92.0 / 255.0, 154.0 / 255.0, 242.0 / 255.0, 0.32)
    )

    static let surfaceFill = trayFill
    static let surfaceHoverFill = trayHoverFill
    static let surfaceStroke = trayHairline

    static let subtlePillFill = dynamicColor(
        light: (15.0 / 255.0, 23.0 / 255.0, 42.0 / 255.0, 0.055),
        dark: (1.0, 1.0, 1.0, 0.08)
    )
    static let subtlePillHoverFill = dynamicColor(
        light: (15.0 / 255.0, 23.0 / 255.0, 42.0 / 255.0, 0.095),
        dark: (1.0, 1.0, 1.0, 0.13)
    )
    static let subtlePillBorder = dynamicColor(
        light: (15.0 / 255.0, 23.0 / 255.0, 42.0 / 255.0, 0.06),
        dark: (1.0, 1.0, 1.0, 0.08)
    )

    static let primaryActionFill = dynamicColor(
        light: (27.0 / 255.0, 116.0 / 255.0, 228.0 / 255.0, 1.0),
        dark: (43.0 / 255.0, 132.0 / 255.0, 246.0 / 255.0, 1.0)
    )
    static let primaryActionHoverFill = dynamicColor(
        light: (21.0 / 255.0, 101.0 / 255.0, 204.0 / 255.0, 1.0),
        dark: (61.0 / 255.0, 144.0 / 255.0, 250.0 / 255.0, 1.0)
    )

    // Desaturated neutral slate for standby concentric ring telemetry
    static let standbyTelemetryAccent = dynamicColor(
        light: (124.0 / 255.0, 135.0 / 255.0, 153.0 / 255.0, 1.0),
        dark: (136.0 / 255.0, 147.0 / 255.0, 166.0 / 255.0, 1.0)
    )

    // Neutral desaturated gray for quarantined account telemetry (avoids miscoloring high remaining quota as exhausted red)
    static let quarantinedTelemetryAccent = dynamicColor(
        light: (141.0 / 255.0, 151.0 / 255.0, 168.0 / 255.0, 1.0),
        dark: (108.0 / 255.0, 118.0 / 255.0, 136.0 / 255.0, 1.0)
    )

    // Calm low-saturation semantic colors (Light / Dark)
    static let semanticOK = dynamicColor(
        light: (23.0 / 255.0, 135.0 / 255.0, 80.0 / 255.0, 1.0),
        dark: (59.0 / 255.0, 209.0 / 255.0, 132.0 / 255.0, 1.0)
    )
    static let healthyFill = semanticOK
    static let warningAmber = dynamicColor(
        light: (181.0 / 255.0, 106.0 / 255.0, 20.0 / 255.0, 1.0),
        dark: (230.0 / 255.0, 166.0 / 255.0, 76.0 / 255.0, 1.0)
    )
    static let warningSoftFill = dynamicColor(
        light: (181.0 / 255.0, 106.0 / 255.0, 20.0 / 255.0, 0.095),
        dark: (230.0 / 255.0, 166.0 / 255.0, 76.0 / 255.0, 0.13)
    )
    static let criticalCoral = dynamicColor(
        light: (197.0 / 255.0, 73.0 / 255.0, 66.0 / 255.0, 1.0),
        dark: (230.0 / 255.0, 112.0 / 255.0, 106.0 / 255.0, 1.0)
    )
    static let criticalSoftFill = dynamicColor(
        light: (197.0 / 255.0, 73.0 / 255.0, 66.0 / 255.0, 0.10),
        dark: (230.0 / 255.0, 112.0 / 255.0, 106.0 / 255.0, 0.14)
    )

    // Restrained adaptive provider accents
    private static let accentClaude = dynamicColor(
        light: (212.0 / 255.0, 115.0 / 255.0, 83.0 / 255.0, 1.0),   // #D47353
        dark: (228.0 / 255.0, 137.0 / 255.0, 106.0 / 255.0, 1.0)    // #E4896A
    )
    private static let accentCodex = dynamicColor(
        light: (81.0 / 255.0, 126.0 / 255.0, 209.0 / 255.0, 1.0),   // #517ED1
        dark: (109.0 / 255.0, 152.0 / 255.0, 232.0 / 255.0, 1.0)    // #6D98E8
    )
    private static let accentAntigravity = dynamicColor(
        light: (163.0 / 255.0, 92.0 / 255.0, 192.0 / 255.0, 1.0),   // #A35CC0
        dark: (189.0 / 255.0, 120.0 / 255.0, 217.0 / 255.0, 1.0)    // #BD78D9
    )

    private static func dynamicColor(
        light: (CGFloat, CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat, CGFloat)
    ) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let c = isDark ? dark : light
                return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: c.3)
            }
        )
    }

    static func providerAccent(for provider: ProviderID) -> Color {
        switch provider {
        case .claude:
            return accentClaude
        case .codex:
            return accentCodex
        case .antigravity:
            return accentAntigravity
        }
    }

    enum QuotaSeverity {
        case normal
        case warning
        case critical
    }

    static func severity(for remainingFraction: Double, isQuarantined: Bool = false) -> QuotaSeverity {
        if isQuarantined {
            return .critical
        }
        let clamped = remainingFraction.isNaN ? 0.0 : min(max(remainingFraction, 0.0), 1.0)
        let pct = Int((clamped * 100.0).rounded())
        if pct <= 5 {
            return .critical
        }
        if pct <= 20 {
            return .warning
        }
        return .normal
    }
}

// MARK: - Centralized Formatting Bridge (TurnaFormatting)

enum TurnaMainWindowFormat {
    static func remainingPercent(_ remainingFraction: Double) -> String {
        TurnaFormatting.percentString(remainingFraction: remainingFraction)
    }

    static func resetCountdown(until resetsAt: Date?, now: Date = Date()) -> String {
        guard let resetsAt else {
            return String(localized: "Reset time unavailable")
        }
        return TurnaFormatting.resetCountdownString(until: resetsAt, now: now)
    }

    static func tierDisplayName(_ tier: SubscriptionTier, rawTier: String? = nil) -> String? {
        if let badge = TurnaFormatting.tierBadgeText(for: tier.refined(withRawTier: rawTier)) {
            return badge
        }
        let trimmed = rawTier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    static func antigravityChannelLabel(_ key: AntigravityOAuthClientKey) -> String {
        switch key {
        case .enterprise:
            return String(localized: "Standard Channel")
        case .gcp:
            return String(localized: "Google Cloud (GCP)")
        }
    }

    static func importSourceLabel(_ source: AccountImportSource, fallback: String? = nil) -> String {
        switch source {
        case .claudeSwap:
            return String(localized: "Claude Swap")
        case .codexSwitcher:
            return String(localized: "Codex Account Switcher")
        case .antigravityTools:
            return String(localized: "Antigravity Tools")
        case .liveDetected:
            return String(localized: "Current CLI Login")
        case .manual:
            if let fallback, !fallback.isEmpty {
                return fallback
            }
            return String(localized: "Manual")
        }
    }

    static func quarantineSummary(for info: QuarantineInfo?) -> String {
        guard let reason = info?.reasonCode else {
            return String(localized: "Authorization expired — sign in again to resume.")
        }
        switch reason {
        case .invalidGrant, .invalidToken:
            return String(localized: "Session expired — sign in again to resume.")
        case .revoked:
            return String(localized: "Access was revoked — sign in again to resume.")
        case .oauthClientMismatch:
            return String(localized: "Sign-in channel mismatch — re-authorize with the matching account type.")
        case .validationBlocked:
            return String(localized: "Account verification is required before quota checks can resume.")
        case .accountSuspended:
            return String(localized: "This account is currently unavailable for automatic switching.")
        }
    }

    static func compactRingWindowLabel(for window: QuotaWindow?, isPrimary: Bool, now: Date = Date()) -> String {
        if let window {
            return TurnaFormatting.unifiedShortWindowLabel(for: window, isPrimary: isPrimary, now: now)
        }
        return isPrimary ? "5h" : String(localized: "WeeklyPeriodShort")
    }

    static func syncFreshnessText(
        isNetworkOnline: Bool,
        isRefreshing: Bool,
        latestFetch: Date?,
        now: Date = Date()
    ) -> String {
        if !isNetworkOnline {
            return String(localized: "Network offline")
        }
        if isRefreshing {
            return String(localized: "Syncing…")
        }
        if let latestFetch {
            let elapsed = max(0, now.timeIntervalSince(latestFetch))
            if elapsed < 60 {
                return String(localized: "Updated just now")
            }
            if elapsed < 3_600 {
                let mins = max(1, Int(elapsed / 60))
                return String(localized: "Updated \(mins)m ago")
            }
            if elapsed < 86_400 {
                let hours = max(1, Int(elapsed / 3_600))
                return String(localized: "Updated \(hours)h ago")
            }
            let days = max(1, Int(elapsed / 86_400))
            return String(localized: "Updated \(days)d ago")
        }
        return String(localized: "Not synced yet")
    }
}

// MARK: - Root Window View (Liquid Glass v2 + Two-Level Routing)

struct MainWindowRootView: View {
    @Bindable var viewModel: MainWindowViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var checker: UpdateChecker { TurnaUpdates.checker }
    private var updater: AppUpdater { TurnaUpdates.updater }

    private var hasAvailableUpdate: Bool {
        if case .ready = updater.phase {
            return true
        }
        if case .available = checker.state {
            return true
        }
        return false
    }

    var body: some View {
        ZStack(alignment: .top) {
            WindowGlassBackdrop()
                .ignoresSafeArea(.all)

            TurnaDesignPalette.windowGlassTint
                .ignoresSafeArea(.all)

            WindowDragArea()
                .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36)
                .ignoresSafeArea(.container, edges: .top)

            if viewModel.isShowingSettings {
                settingsSecondaryRoute
                    .transition(.opacity)
                    .background(
                        SettingsEscapeKeyMonitor {
                            returnToMainWithTransition()
                        }
                    )
            } else {
                mainInterfaceRoute
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .animation(
            reduceMotion ? nil : .easeOut(duration: 0.16),
            value: viewModel.isShowingSettings
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func openSettingsWithTransition(tab: SettingsTab = .general) {
        if reduceMotion {
            viewModel.openSettings(tab: tab)
        } else {
            withAnimation(.easeOut(duration: 0.16)) {
                viewModel.openSettings(tab: tab)
            }
        }
    }

    private func returnToMainWithTransition() {
        if reduceMotion {
            viewModel.returnToMainInterface()
        } else {
            withAnimation(.easeOut(duration: 0.16)) {
                viewModel.returnToMainInterface()
            }
        }
    }

    // MARK: - Primary Route: Floating Pill Rail + Main Canvas

    private var mainInterfaceRoute: some View {
        HStack(spacing: 0) {
            navColumn
                .frame(width: TurnaDesignMetrics.navColumnWidth)

            mainCanvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var navColumn: some View {
        VStack(spacing: 0) {
            WindowDragArea()
                .frame(maxWidth: .infinity, minHeight: 64, maxHeight: 64)

            floatingProviderPillRail

            WindowDragArea()
                .frame(maxWidth: .infinity, minHeight: 16, maxHeight: .infinity)

            SettingsGearFABButton(
                hasUpdateDot: hasAvailableUpdate,
                action: { openSettingsWithTransition(tab: .general) }
            )
        }
        .padding(.bottom, 18)
        .frame(maxHeight: .infinity)
    }

    private var floatingProviderPillRail: some View {
        VStack(spacing: 4) {
            RailIconButton(
                isSelected: viewModel.selectedSection == .overview,
                helpText: String(localized: "All"),
                attentionSeverity: nil,
                action: { viewModel.selectPrimarySection(.overview) }
            ) {
                AllGridIconView(size: 18)
            }

            Rectangle()
                .fill(TurnaDesignPalette.trayHairline)
                .frame(width: 20, height: 0.5)
                .padding(.vertical, 2)

            ForEach(ProviderID.allCases, id: \.self) { provider in
                let targetSection = section(for: provider)
                RailIconButton(
                    isSelected: viewModel.selectedSection == targetSection,
                    helpText: provider.displayName,
                    attentionSeverity: railAttentionSeverity(for: provider),
                    action: { viewModel.selectPrimarySection(targetSection) }
                ) {
                    ProviderIconView(provider: provider, size: 18)
                }
            }
        }
        .padding(5)
        .frame(width: TurnaDesignMetrics.pillRailWidth)
        .background(
            Capsule()
                .fill(TurnaDesignPalette.pillRailFill)
        )
        .overlay(
            Capsule()
                .strokeBorder(TurnaDesignPalette.pillRailBorder, lineWidth: 1)
        )
    }

    private func section(for provider: ProviderID) -> MainWindowSection {
        switch provider {
        case .claude:
            return .claude
        case .codex:
            return .codex
        case .antigravity:
            return .antigravity
        }
    }

    private func railAttentionSeverity(for provider: ProviderID) -> TurnaDesignPalette.QuotaSeverity? {
        let now = Date()
        if !viewModel.quarantinedAccounts(for: provider, now: now).isEmpty
            || viewModel.snapshot.rollbackNotices[provider] != nil
        {
            return .critical
        }

        var worst: TurnaDesignPalette.QuotaSeverity? = viewModel.snapshot.splitBrainWarnings[provider] != nil
            ? .warning
            : nil

        if let active = viewModel.activeAccount(for: provider),
           active.isEnabled
        {
            let fraction: Double?
            switch viewModel.snapshot.menuBarWindowMode {
            case .weekly:
                fraction = viewModel.snapshot.menuBarRemainingFraction(for: provider, mode: .weekly, at: now)
            case .both:
                fraction = viewModel.snapshot.menuBarRemainingFraction(for: provider, mode: .both, at: now)
            case .fiveHour, .off:
                fraction = viewModel.snapshot.menuBarRemainingFraction(for: provider, mode: .fiveHour, at: now)
                    ?? viewModel.quotaSnapshot(for: active.id)?.primaryWindow.remainingFraction
            }
            if let fraction {
                let sev = TurnaDesignPalette.severity(for: fraction, isQuarantined: active.isQuarantined(at: now))
                switch sev {
                case .critical:
                    return .critical
                case .warning:
                    worst = .warning
                case .normal:
                    break
                }
            }
        }

        return worst
    }

    private var mainCanvas: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                WindowDragArea()
                    .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20)

                VStack(alignment: .leading, spacing: 18) {
                    if let error = viewModel.transientErrorMessage {
                        TurnaCalmBanner(
                            severity: .critical,
                            text: error,
                            actionTitle: String(localized: "Dismiss"),
                            onAction: { viewModel.clearTransientMessages() }
                        )
                    } else if let status = viewModel.transientStatusMessage {
                        TurnaCalmBanner(
                            severity: .neutral,
                            text: status,
                            actionTitle: String(localized: "Dismiss"),
                            onAction: { viewModel.clearTransientMessages() }
                        )
                    }

                    switch viewModel.selectedSection {
                    case .overview, .settings:
                        OverviewAndImportView(viewModel: viewModel)
                    case .claude:
                        ProviderAccountsView(provider: .claude, viewModel: viewModel)
                    case .codex:
                        ProviderAccountsView(provider: .codex, viewModel: viewModel)
                    case .antigravity:
                        ProviderAccountsView(provider: .antigravity, viewModel: viewModel)
                    }
                }
                .padding(.trailing, 30)
                .padding(.bottom, 34)
                .padding(.leading, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .scrollIndicators(.never)
    }

    // MARK: - Secondary Route: Floating Pale-Gray Settings Sidebar + Content

    private var settingsSecondaryRoute: some View {
        let topDragHeight: CGFloat = viewModel.selectedSettingsTab == .hushwood ? 20 : 56

        return HStack(spacing: 0) {
            settingsSidebar
                .frame(width: TurnaDesignMetrics.settingsSidebarWidth)
                .padding(.top, 8)
                .padding(.bottom, 8)
                .padding(.leading, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    WindowDragArea()
                        .frame(maxWidth: .infinity, minHeight: topDragHeight, maxHeight: topDragHeight)

                    SettingsAndDiagnosticsView(viewModel: viewModel)
                        .frame(maxWidth: 680, alignment: .topLeading)
                        .padding(.leading, 32)
                        .padding(.trailing, 32)
                        .padding(.bottom, 36)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            .id(viewModel.selectedSettingsTab)
            .scrollIndicators(.never)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(
                reduceMotion ? nil : .easeOut(duration: 0.16),
                value: viewModel.selectedSettingsTab
            )
        }
    }

    private var settingsSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            WindowDragArea()
                .frame(maxWidth: .infinity, minHeight: 48, maxHeight: 48)

            SettingsBackButton(
                title: String(localized: "Main"),
                action: { returnToMainWithTransition() }
            )

            VStack(alignment: .leading, spacing: 2) {
                ForEach(settingsCategories, id: \.tab) { item in
                    SettingsCategoryNavButton(
                        title: item.title,
                        isSelected: viewModel.selectedSettingsTab == item.tab,
                        showsUpdateDot: item.tab == .about && hasAvailableUpdate,
                        action: { viewModel.selectedSettingsTab = item.tab }
                    )
                }
            }
            .padding(.top, 8)

            WindowDragArea()
                .frame(maxWidth: .infinity, minHeight: 16, maxHeight: .infinity)

            SettingsHushwoodFooterButton(
                isSelected: viewModel.selectedSettingsTab == .hushwood,
                action: { viewModel.selectedSettingsTab = .hushwood }
            )
            .padding(.top, 6)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: TurnaDesignMetrics.trayCornerRadius, style: .continuous)
                .fill(TurnaDesignPalette.settingsSidebarFill)
        )
    }

    private var settingsCategories: [(tab: SettingsTab, title: String)] {
        [
            (.general, String(localized: "General")),
            (.policy, String(localized: "Switching Policy")),
            (.providers, String(localized: "Providers & Sign-In")),
            (.about, String(localized: "About")),
        ]
    }
}

// MARK: - Window Single-Layer Glass Backdrop, Drag Area & Escape Key Monitor

struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        WindowDragNSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowDragNSView: NSView {
        override var mouseDownCanMoveWindow: Bool {
            true
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

private struct WindowGlassBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private struct SettingsEscapeKeyMonitor: NSViewRepresentable {
    let onEscape: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onEscape: onEscape)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.install(for: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onEscape = onEscape
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    @MainActor
    final class Coordinator {
        var onEscape: @MainActor () -> Void
        private weak var hostView: NSView?
        nonisolated(unsafe) private var monitor: Any?

        init(onEscape: @escaping @MainActor () -> Void) {
            self.onEscape = onEscape
        }

        deinit {
            if let monitor {
                self.monitor = nil
                NSEvent.removeMonitor(monitor)
            }
        }

        func install(for view: NSView) {
            hostView = view
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53,
                      event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty
                else {
                    return event
                }
                let eventWindowNumber = event.windowNumber
                let shouldConsume = MainActor.assumeIsolated { () -> Bool in
                    guard let self,
                          let window = self.hostView?.window,
                          window.windowNumber == eventWindowNumber,
                          window.attachedSheet == nil,
                          !(window.firstResponder is NSTextView)
                    else {
                        return false
                    }
                    self.onEscape()
                    return true
                }
                return shouldConsume ? nil : event
            }
        }

        func teardown() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            hostView = nil
        }
    }
}

// MARK: - Navigation Chrome Primitives & Custom Vectors

private struct RailIconButton<Icon: View>: View {
    let isSelected: Bool
    let helpText: String
    let attentionSeverity: TurnaDesignPalette.QuotaSeverity?
    let action: () -> Void
    let icon: Icon

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    init(
        isSelected: Bool,
        helpText: String,
        attentionSeverity: TurnaDesignPalette.QuotaSeverity?,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) {
        self.isSelected = isSelected
        self.helpText = helpText
        self.attentionSeverity = attentionSeverity
        self.action = action
        self.icon = icon()
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(backgroundColor)

                if isSelected {
                    Circle()
                        .strokeBorder(TurnaDesignPalette.pillRailActiveBorder, lineWidth: 0.5)
                }

                icon
                    .foregroundStyle(isSelected || isHovered ? TurnaDesignPalette.inkPrimary : TurnaDesignPalette.inkSecondary)
            }
            .frame(width: 36, height: 36)
            .overlay(alignment: .topTrailing) {
                if let attentionSeverity, attentionSeverity != .normal {
                    Circle()
                        .fill(
                            attentionSeverity == .critical
                                ? TurnaDesignPalette.criticalCoral
                                : TurnaDesignPalette.warningAmber
                        )
                        .frame(width: 5, height: 5)
                        .overlay(
                            Circle()
                                .stroke(TurnaDesignPalette.railDotRing, lineWidth: 1.5)
                        )
                        .offset(x: -5, y: 5)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(helpText)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }

    private var backgroundColor: Color {
        if isSelected {
            return TurnaDesignPalette.pillRailActiveFill
        }
        if isHovered {
            return TurnaDesignPalette.rowHoverFill
        }
        return .clear
    }
}

private struct SettingsGearFABButton: View {
    let hasUpdateDot: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(isHovered ? TurnaDesignPalette.pillRailActiveFill : TurnaDesignPalette.pillRailFill)
                Circle()
                    .strokeBorder(
                        isHovered ? TurnaDesignPalette.pillRailActiveBorder : TurnaDesignPalette.pillRailBorder,
                        lineWidth: 1
                    )
                Image(systemName: "gearshape")
                    .font(.system(size: 16.5, weight: .regular))
                    .foregroundStyle(isHovered ? TurnaDesignPalette.inkPrimary : TurnaDesignPalette.inkSecondary)
            }
            .frame(width: 40, height: 40)
            .overlay(alignment: .topTrailing) {
                if hasUpdateDot {
                    Circle()
                        .fill(TurnaDesignPalette.primaryActionFill)
                        .frame(width: 6, height: 6)
                        .overlay(
                            Circle()
                                .stroke(TurnaDesignPalette.railDotRing, lineWidth: 1.5)
                        )
                        .offset(x: -4, y: 4)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(String(localized: "Settings"))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }
}

private struct SettingsBackButton: View {
    let title: String
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                OortBackWedgeShape()
                    .fill(isHovered ? TurnaDesignPalette.inkPrimary : TurnaDesignPalette.inkTertiary)
                    .frame(width: 12, height: 12)
                    .offset(x: isHovered ? -1.5 : 0)

                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(isHovered ? TurnaDesignPalette.inkPrimary : TurnaDesignPalette.inkSecondary)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            .frame(maxWidth: .infinity, minHeight: 32, maxHeight: 32, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovered ? TurnaDesignPalette.rowHoverFill : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }
}

private struct SettingsCategoryNavButton: View {
    let title: String
    let isSelected: Bool
    let showsUpdateDot: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    init(
        title: String,
        isSelected: Bool,
        showsUpdateDot: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.isSelected = isSelected
        self.showsUpdateDot = showsUpdateDot
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected || isHovered ? TurnaDesignPalette.inkPrimary : TurnaDesignPalette.inkSecondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if showsUpdateDot {
                    Circle()
                        .fill(TurnaDesignPalette.primaryActionFill)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, 22)
            .padding(.trailing, 10)
            .frame(maxWidth: .infinity, minHeight: 32, maxHeight: 32, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(backgroundColor)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }

    private var backgroundColor: Color {
        if isSelected {
            return TurnaDesignPalette.settingsNavActiveFill
        }
        if isHovered {
            return TurnaDesignPalette.rowHoverFill
        }
        return .clear
    }
}

/// 2x2 rounded-square grid icon matching `data-and-icons.js` `allGrid`.
struct AllGridIconView: View {
    let size: CGFloat

    var body: some View {
        Canvas { context, canvasSize in
            let scaleX = canvasSize.width / 24.0
            let scaleY = canvasSize.height / 24.0
            let rects: [(CGFloat, CGFloat)] = [
                (3.2, 3.2), (13.6, 3.2),
                (3.2, 13.6), (13.6, 13.6),
            ]
            for (x, y) in rects {
                let rect = CGRect(
                    x: x * scaleX,
                    y: y * scaleY,
                    width: 7.2 * scaleX,
                    height: 7.2 * scaleY
                )
                let path = Path(roundedRect: rect, cornerRadius: 2.35 * min(scaleX, scaleY))
                context.fill(path, with: .foreground)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Sculpted Oort swallowtail left wedge reproducing `BACK_WEDGE_PATH` from `data-and-icons.js`.
struct OortBackWedgeShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 16.0
        let sy = rect.height / 16.0
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }

        var path = Path()
        path.move(to: pt(2.35, 7.15))
        path.addLine(to: pt(11.95, 2.25))
        path.addCurve(to: pt(13.65, 3.95), control1: pt(13.15, 1.65), control2: pt(14.35, 2.75))
        path.addCurve(to: pt(9.2, 8.0), control1: pt(12.3, 5.5), control2: pt(9.2, 6.65))
        path.addCurve(to: pt(13.65, 12.05), control1: pt(9.2, 9.35), control2: pt(12.3, 10.5))
        path.addCurve(to: pt(11.95, 13.75), control1: pt(14.35, 13.25), control2: pt(13.15, 14.35))
        path.addLine(to: pt(2.35, 8.85))
        path.addCurve(to: pt(2.35, 7.15), control1: pt(1.3, 8.32), control2: pt(1.3, 7.68))
        path.closeSubpath()
        return path
    }
}

/// Sculpted rounded geometric triangle wedge (`8×9` viewBox) used for disclosure & "Manage" navigation links.
struct TurnaRoundedWedgeShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 8.0
        let sy = rect.height / 9.0
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }

        var path = Path()
        path.move(to: pt(1.8, 1.45))
        path.addCurve(to: pt(2.64, 1.01), control1: pt(1.8, 1.02), control2: pt(2.28, 0.77))
        path.addLine(to: pt(6.72, 3.81))
        path.addCurve(to: pt(6.72, 4.69), control1: pt(7.03, 4.02), control2: pt(7.03, 4.48))
        path.addLine(to: pt(2.64, 7.49))
        path.addCurve(to: pt(1.8, 7.05), control1: pt(2.28, 7.73), control2: pt(1.8, 7.48))
        path.addLine(to: pt(1.8, 1.45))
        path.closeSubpath()
        return path
    }
}

/// 4-point star emblem for Flagship S-Tier subscription badges (`Ultra`, `Max 20×`, `Max 5×`).
private struct FourPointStarCrestShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 10.0
        let sy = rect.height / 10.0
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }

        var path = Path()
        path.move(to: pt(5.0, 0.8))
        path.addLine(to: pt(6.3, 3.7))
        path.addLine(to: pt(9.2, 5.0))
        path.addLine(to: pt(6.3, 6.3))
        path.addLine(to: pt(5.0, 9.2))
        path.addLine(to: pt(3.7, 6.3))
        path.addLine(to: pt(0.8, 5.0))
        path.addLine(to: pt(3.7, 3.7))
        path.closeSubpath()
        return path
    }
}

/// 6-sided hexagon prism emblem for Codex `Pro` Flagship S-Tier subscription badges.
private struct HexagonPrismCrestShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 10.0
        let sy = rect.height / 10.0
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }

        var path = Path()
        path.move(to: pt(5.0, 0.8))
        path.addLine(to: pt(8.64, 2.9))
        path.addLine(to: pt(8.64, 7.1))
        path.addLine(to: pt(5.0, 9.2))
        path.addLine(to: pt(1.36, 7.1))
        path.addLine(to: pt(1.36, 2.9))
        path.closeSubpath()
        return path
    }
}

/// Three-line drag grip icon matching `Icons.grip`.
struct DragGripIconView: View {
    var size: CGFloat = 12

    var body: some View {
        Canvas { context, canvasSize in
            let sx = canvasSize.width / 16.0
            let sy = canvasSize.height / 16.0
            let ys: [CGFloat] = [4.75, 8.0, 11.25]
            var path = Path()
            for y in ys {
                path.move(to: CGPoint(x: 3.25 * sx, y: y * sy))
                path.addLine(to: CGPoint(x: 12.75 * sx, y: y * sy))
            }
            context.stroke(
                path,
                with: .foreground,
                style: StrokeStyle(lineWidth: 1.4, lineCap: .round)
            )
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - 4-Tier Porcelain & Glaze Subscription Crest & Asset Tag System

struct TurnaTierCrestView: View {
    let provider: ProviderID
    let tier: SubscriptionTier
    let rawTierFallback: String?

    @Environment(\.colorScheme) private var colorScheme

    init(
        provider: ProviderID,
        tier: SubscriptionTier,
        rawTierFallback: String? = nil
    ) {
        self.provider = provider
        self.tier = tier
        self.rawTierFallback = rawTierFallback
    }

    private enum CrestVariant {
        case flagshipUltra
        case flagshipMax20
        case flagshipCodexPro
        case highMax5
        case highTeam
        case highEnterprise
        case standard
        case lightGo
        case entryFree
        case neutralFallback
    }

    private var labelText: String? {
        TurnaMainWindowFormat.tierDisplayName(tier, rawTier: rawTierFallback)
    }

    private var variant: CrestVariant {
        switch tier {
        case .ultra, .ultra5x, .ultra20x:
            return .flagshipUltra
        case .max20x:
            return .flagshipMax20
        case .pro:
            return provider == .codex ? .flagshipCodexPro : .standard
        case .max5x:
            return .highMax5
        case .team:
            return .highTeam
        case .enterprise:
            return .highEnterprise
        case .plus:
            return .standard
        case .go:
            return .lightGo
        case .free:
            return .entryFree
        case .unknown:
            return .neutralFallback
        }
    }

    var body: some View {
        if let labelText, !labelText.isEmpty {
            let isDark = colorScheme == .dark
            HStack(spacing: 3) {
                emblemView
                Text(labelText)
                    .font(.system(size: 10.5, weight: fontWeight))
                    .tracking(0.15)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .foregroundStyle(foregroundColor(isDark: isDark))
            .padding(.horizontal, 6.5)
            .frame(height: 18)
            .background {
                backgroundShape(isDark: isDark)
            }
            .overlay {
                borderOverlay(isDark: isDark)
            }
            .fixedSize()
        }
    }

    @ViewBuilder
    private var emblemView: some View {
        switch variant {
        case .flagshipUltra, .flagshipMax20, .highMax5:
            FourPointStarCrestShape()
                .fill(.foreground)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
        case .flagshipCodexPro:
            HexagonPrismCrestShape()
                .fill(.foreground)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
        default:
            EmptyView()
        }
    }

    private var fontWeight: Font.Weight {
        switch variant {
        case .flagshipUltra, .flagshipMax20, .flagshipCodexPro, .highMax5, .highTeam, .highEnterprise:
            return .semibold
        case .standard, .lightGo, .entryFree, .neutralFallback:
            return .medium
        }
    }

    private func foregroundColor(isDark: Bool) -> Color {
        switch variant {
        case .flagshipUltra:
            return isDark
                ? Color(red: 210.0 / 255.0, green: 184.0 / 255.0, blue: 1.0)
                : Color(red: 109.0 / 255.0, green: 60.0 / 255.0, blue: 196.0 / 255.0)
        case .flagshipMax20, .highMax5:
            return isDark
                ? Color(red: 244.0 / 255.0, green: 179.0 / 255.0, blue: 153.0 / 255.0)
                : Color(red: 168.0 / 255.0, green: 76.0 / 255.0, blue: 46.0 / 255.0)
        case .flagshipCodexPro:
            return isDark
                ? Color(red: 147.0 / 255.0, green: 197.0 / 255.0, blue: 1.0)
                : Color(red: 29.0 / 255.0, green: 78.0 / 255.0, blue: 184.0 / 255.0)
        case .highTeam, .highEnterprise:
            return isDark
                ? Color(red: 156.0 / 255.0, green: 192.0 / 255.0, blue: 250.0 / 255.0)
                : Color(red: 54.0 / 255.0, green: 99.0 / 255.0, blue: 184.0 / 255.0)
        case .standard:
            return TurnaDesignPalette.inkSecondary
        case .lightGo:
            return isDark
                ? Color(red: 110.0 / 255.0, green: 231.0 / 255.0, blue: 212.0 / 255.0)
                : Color(red: 15.0 / 255.0, green: 126.0 / 255.0, blue: 105.0 / 255.0)
        case .entryFree, .neutralFallback:
            return TurnaDesignPalette.inkTertiary
        }
    }

    @ViewBuilder
    private func backgroundShape(isDark: Bool) -> some View {
        switch variant {
        case .flagshipUltra:
            Capsule()
                .fill(
                    LinearGradient(
                        colors: isDark
                            ? [
                                Color(red: 167.0 / 255.0, green: 139.0 / 255.0, blue: 250.0 / 255.0).opacity(0.22),
                                Color(red: 96.0 / 255.0, green: 165.0 / 255.0, blue: 250.0 / 255.0).opacity(0.20),
                            ]
                            : [
                                Color(red: 139.0 / 255.0, green: 92.0 / 255.0, blue: 246.0 / 255.0).opacity(0.16),
                                Color(red: 59.0 / 255.0, green: 130.0 / 255.0, blue: 246.0 / 255.0).opacity(0.16),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        case .flagshipMax20, .highMax5:
            Capsule()
                .fill(
                    LinearGradient(
                        colors: isDark
                            ? [
                                Color(red: 228.0 / 255.0, green: 137.0 / 255.0, blue: 106.0 / 255.0).opacity(0.24),
                                Color(red: 235.0 / 255.0, green: 184.0 / 255.0, blue: 96.0 / 255.0).opacity(0.18),
                            ]
                            : [
                                Color(red: 212.0 / 255.0, green: 115.0 / 255.0, blue: 83.0 / 255.0).opacity(0.18),
                                Color(red: 217.0 / 255.0, green: 159.0 / 255.0, blue: 67.0 / 255.0).opacity(0.16),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        case .flagshipCodexPro:
            Capsule()
                .fill(
                    LinearGradient(
                        colors: isDark
                            ? [
                                Color(red: 59.0 / 255.0, green: 130.0 / 255.0, blue: 246.0 / 255.0).opacity(0.24),
                                Color(red: 56.0 / 255.0, green: 189.0 / 255.0, blue: 248.0 / 255.0).opacity(0.18),
                            ]
                            : [
                                Color(red: 37.0 / 255.0, green: 99.0 / 255.0, blue: 235.0 / 255.0).opacity(0.16),
                                Color(red: 14.0 / 255.0, green: 142.0 / 255.0, blue: 233.0 / 255.0).opacity(0.14),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        case .highTeam, .highEnterprise:
            Capsule()
                .fill(
                    (isDark
                        ? Color(red: 109.0 / 255.0, green: 152.0 / 255.0, blue: 232.0 / 255.0)
                        : Color(red: 81.0 / 255.0, green: 126.0 / 255.0, blue: 209.0 / 255.0)
                    ).opacity(isDark ? 0.16 : 0.10)
                )
        case .standard:
            Capsule()
                .fill(
                    isDark
                        ? Color.white.opacity(0.085)
                        : Color(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0).opacity(0.055)
                )
        case .lightGo:
            Capsule()
                .fill(
                    (isDark
                        ? Color(red: 45.0 / 255.0, green: 212.0 / 255.0, blue: 191.0 / 255.0)
                        : Color(red: 20.0 / 255.0, green: 158.0 / 255.0, blue: 132.0 / 255.0)
                    ).opacity(isDark ? 0.14 : 0.11)
                )
        case .entryFree:
            Color.clear
        case .neutralFallback:
            Capsule()
                .fill(TurnaDesignPalette.trayFill)
        }
    }

    @ViewBuilder
    private func borderOverlay(isDark: Bool) -> some View {
        switch variant {
        case .flagshipUltra:
            Capsule()
                .strokeBorder(
                    (isDark
                        ? Color(red: 167.0 / 255.0, green: 139.0 / 255.0, blue: 250.0 / 255.0)
                        : Color(red: 139.0 / 255.0, green: 92.0 / 255.0, blue: 246.0 / 255.0)
                    ).opacity(isDark ? 0.36 : 0.30),
                    lineWidth: 0.5
                )
        case .flagshipMax20, .highMax5:
            Capsule()
                .strokeBorder(
                    (isDark
                        ? Color(red: 228.0 / 255.0, green: 137.0 / 255.0, blue: 106.0 / 255.0)
                        : Color(red: 212.0 / 255.0, green: 115.0 / 255.0, blue: 83.0 / 255.0)
                    ).opacity(isDark ? 0.36 : 0.32),
                    lineWidth: 0.5
                )
        case .flagshipCodexPro:
            Capsule()
                .strokeBorder(
                    (isDark
                        ? Color(red: 96.0 / 255.0, green: 165.0 / 255.0, blue: 250.0 / 255.0)
                        : Color(red: 37.0 / 255.0, green: 99.0 / 255.0, blue: 235.0 / 255.0)
                    ).opacity(isDark ? 0.38 : 0.30),
                    lineWidth: 0.5
                )
        case .highTeam, .highEnterprise:
            Capsule()
                .strokeBorder(
                    (isDark
                        ? Color(red: 109.0 / 255.0, green: 152.0 / 255.0, blue: 232.0 / 255.0)
                        : Color(red: 81.0 / 255.0, green: 126.0 / 255.0, blue: 209.0 / 255.0)
                    ).opacity(isDark ? 0.32 : 0.26),
                    lineWidth: 0.5
                )
        case .standard:
            Capsule()
                .strokeBorder(
                    isDark
                        ? Color.white.opacity(0.11)
                        : Color(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0).opacity(0.08),
                    lineWidth: 0.5
                )
        case .lightGo:
            Capsule()
                .strokeBorder(
                    (isDark
                        ? Color(red: 45.0 / 255.0, green: 212.0 / 255.0, blue: 191.0 / 255.0)
                        : Color(red: 20.0 / 255.0, green: 158.0 / 255.0, blue: 132.0 / 255.0)
                    ).opacity(isDark ? 0.28 : 0.24),
                    lineWidth: 0.5
                )
        case .entryFree:
            Capsule()
                .strokeBorder(
                    (isDark
                        ? Color.white
                        : Color(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0)
                    ).opacity(0.22),
                    style: StrokeStyle(lineWidth: 0.75, dash: [2.5, 2.0])
                )
        case .neutralFallback:
            Capsule()
                .strokeBorder(TurnaDesignPalette.trayHairline, lineWidth: 0.5)
        }
    }
}

/// Distinct 4pt small-cornered neutral rectangular tag for functional attributes (`GCP`, `Reset ×N`).
struct TurnaAssetTagView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(TurnaDesignPalette.inkTertiary)
            .padding(.horizontal, 5.5)
            .frame(height: 18)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(TurnaDesignPalette.chipFill)
            )
            .fixedSize()
    }
}

// MARK: - Scheme A: Concentric Dual Rings Pod (Fixed 186pt Width & Dotless 3-Subcolumn Tabular Readout)

struct ConcentricDualRingPodView: View {
    let provider: ProviderID
    let primaryWindow: QuotaWindow
    let secondaryWindow: QuotaWindow?
    let poolTitle: String?
    let isActiveCard: Bool
    let isQuarantined: Bool

    private var now: Date { Date() }

    /// Detects weekly-only primary snapshots (e.g. Antigravity Free tier) so the outer 5h slot stays `-`
    /// while the inner weekly ring and row display the weekly quota consistently.
    private var isWeeklyOnlyPrimary: Bool {
        secondaryWindow == nil
            && TurnaFormatting.isWeeklyPeriodWindow(primaryWindow, isPrimary: true, now: now)
    }

    private var resolvedTopWindow: QuotaWindow? {
        isWeeklyOnlyPrimary ? nil : primaryWindow
    }

    private var resolvedBottomWindow: QuotaWindow? {
        isWeeklyOnlyPrimary ? primaryWindow : secondaryWindow
    }

    private var topFraction: Double? {
        guard let resolvedTopWindow else { return nil }
        let value = resolvedTopWindow.remainingFraction
        return value.isNaN ? 0.0 : min(max(value, 0.0), 1.0)
    }

    private var bottomFraction: Double? {
        guard let resolvedBottomWindow else { return nil }
        let value = resolvedBottomWindow.remainingFraction
        return value.isNaN ? 0.0 : min(max(value, 0.0), 1.0)
    }

    private var topSeverity: TurnaDesignPalette.QuotaSeverity? {
        guard let topFraction else { return nil }
        if isQuarantined {
            return .normal
        }
        return TurnaDesignPalette.severity(for: topFraction, isQuarantined: false)
    }

    private var bottomSeverity: TurnaDesignPalette.QuotaSeverity? {
        guard let bottomFraction else { return nil }
        if isQuarantined {
            return .normal
        }
        return TurnaDesignPalette.severity(for: bottomFraction, isQuarantined: false)
    }

    private var baseAccent: Color {
        if isQuarantined {
            return TurnaDesignPalette.quarantinedTelemetryAccent
        }
        return isActiveCard
            ? TurnaDesignPalette.providerAccent(for: provider)
            : TurnaDesignPalette.standbyTelemetryAccent
    }

    private var outerColor: Color {
        guard let topSeverity else {
            return TurnaDesignPalette.ringTrack
        }
        if isQuarantined {
            return TurnaDesignPalette.quarantinedTelemetryAccent
        }
        switch topSeverity {
        case .critical:
            return TurnaDesignPalette.criticalCoral
        case .warning:
            return TurnaDesignPalette.warningAmber
        case .normal:
            return baseAccent
        }
    }

    private var innerColor: Color {
        guard let bottomSeverity else {
            return TurnaDesignPalette.ringTrack
        }
        if isQuarantined {
            return TurnaDesignPalette.quarantinedTelemetryAccent.opacity(0.72)
        }
        switch bottomSeverity {
        case .critical:
            return TurnaDesignPalette.criticalCoral
        case .warning:
            return TurnaDesignPalette.warningAmber
        case .normal:
            return baseAccent.opacity(isActiveCard ? 0.56 : 0.68)
        }
    }

    private func percentColor(for severity: TurnaDesignPalette.QuotaSeverity?) -> Color {
        guard let severity else {
            return TurnaDesignPalette.inkQuaternary
        }
        if isQuarantined {
            return TurnaDesignPalette.inkTertiary
        }
        switch severity {
        case .critical:
            return TurnaDesignPalette.criticalCoral
        case .warning:
            return TurnaDesignPalette.warningAmber
        case .normal:
            return TurnaDesignPalette.inkPrimary
        }
    }

    private func resetStatusText(for window: QuotaWindow?, remainingFraction: Double?) -> String {
        guard let window else { return "" }
        if let duration = TurnaFormatting.compactResetDuration(until: window.resetsAt, now: now),
           !duration.isEmpty
        {
            return duration
        }
        if let remainingFraction, remainingFraction >= 0.995 {
            return String(localized: "Idle")
        }
        return ""
    }

    var body: some View {
        let currentNow = now
        HStack(alignment: .center, spacing: 8) {
            concentricRings
                .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                if let poolTitle, !poolTitle.isEmpty {
                    Text(poolTitle)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(TurnaDesignPalette.inkTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                        .padding(.bottom, 1)
                }

                readoutRow(
                    label: TurnaMainWindowFormat.compactRingWindowLabel(
                        for: resolvedTopWindow,
                        isPrimary: true,
                        now: currentNow
                    ),
                    percentText: topFraction.map { TurnaMainWindowFormat.remainingPercent($0) } ?? "-",
                    percentColor: percentColor(for: topSeverity),
                    resetText: resetStatusText(for: resolvedTopWindow, remainingFraction: topFraction)
                )

                readoutRow(
                    label: TurnaMainWindowFormat.compactRingWindowLabel(
                        for: resolvedBottomWindow,
                        isPrimary: false,
                        now: currentNow
                    ),
                    percentText: bottomFraction.map { TurnaMainWindowFormat.remainingPercent($0) } ?? "-",
                    percentColor: percentColor(for: bottomSeverity),
                    resetText: resetStatusText(for: resolvedBottomWindow, remainingFraction: bottomFraction)
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 5)
        .padding(.leading, 7)
        .padding(.trailing, 10)
        .frame(width: TurnaDesignMetrics.quotaPodWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: TurnaDesignMetrics.podCornerRadius, style: .continuous)
                .fill(isActiveCard ? TurnaDesignPalette.podActiveFill : TurnaDesignPalette.podFill)
        )
    }

    private var concentricRings: some View {
        ZStack {
            // Outer 5h track (radius 15 -> diameter 30, stroke 3)
            Circle()
                .stroke(TurnaDesignPalette.ringTrack, lineWidth: 3)
                .frame(width: 30, height: 30)

            if let topFraction, topFraction > 0 {
                Circle()
                    .trim(from: 0, to: CGFloat(topFraction))
                    .stroke(outerColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 30, height: 30)
            }

            // Inner weekly track (radius 10 -> diameter 20, stroke 2.5)
            Circle()
                .stroke(TurnaDesignPalette.ringTrack, lineWidth: 2.5)
                .frame(width: 20, height: 20)

            if let bottomFraction, bottomFraction > 0 {
                Circle()
                    .trim(from: 0, to: CGFloat(bottomFraction))
                    .stroke(innerColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 20, height: 20)
            }
        }
        .accessibilityHidden(true)
    }

    private func readoutRow(
        label: String,
        percentText: String,
        percentColor: Color,
        resetText: String
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(TurnaDesignPalette.inkTertiary)
                .frame(width: 18, alignment: .leading)
                .lineLimit(1)

            Text(percentText)
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(percentColor)
                .frame(width: 36, alignment: .trailing)
                .lineLimit(1)

            Text(resetText)
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(TurnaDesignPalette.inkQuaternary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

// MARK: - Unified Account Card (3-Column Right-Anchored Grid Shared by Overview & Single Provider Page)

struct TurnaAccountCardView: View {
    let account: AccountProfile
    let quota: QuotaSnapshot?
    let accountError: String?
    let isActive: Bool
    let isSwitchingTarget: Bool
    let isOverview: Bool
    let isDropTarget: Bool
    let canReorder: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onSwitch: () -> Void
    let onRename: ((String) -> Void)?
    let onToggleEnabled: ((Bool) -> Void)?
    let onReauthorize: (() -> Void)?
    let onMoveUp: (() -> Void)?
    let onMoveDown: (() -> Void)?
    let onRemove: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var isRenamePopoverPresented = false

    init(
        account: AccountProfile,
        quota: QuotaSnapshot?,
        accountError: String?,
        isActive: Bool,
        isSwitchingTarget: Bool,
        isOverview: Bool,
        isDropTarget: Bool,
        canReorder: Bool,
        canMoveUp: Bool = false,
        canMoveDown: Bool = false,
        onSwitch: @escaping () -> Void,
        onRename: ((String) -> Void)?,
        onToggleEnabled: ((Bool) -> Void)?,
        onReauthorize: (() -> Void)?,
        onMoveUp: (() -> Void)? = nil,
        onMoveDown: (() -> Void)? = nil,
        onRemove: (() -> Void)?
    ) {
        self.account = account
        self.quota = quota
        self.accountError = accountError
        self.isActive = isActive
        self.isSwitchingTarget = isSwitchingTarget
        self.isOverview = isOverview
        self.isDropTarget = isDropTarget
        self.canReorder = canReorder
        self.canMoveUp = canMoveUp
        self.canMoveDown = canMoveDown
        self.onSwitch = onSwitch
        self.onRename = onRename
        self.onToggleEnabled = onToggleEnabled
        self.onReauthorize = onReauthorize
        self.onMoveUp = onMoveUp
        self.onMoveDown = onMoveDown
        self.onRemove = onRemove
    }

    private var isLiveActive: Bool {
        isActive && account.isEnabled
    }

    private var isQuarantined: Bool {
        account.isQuarantined(at: Date())
    }

    private var providerAccent: Color {
        TurnaDesignPalette.providerAccent(for: account.provider)
    }

    private var cardBackgroundColor: Color {
        if isLiveActive {
            return TurnaDesignPalette.cardActiveFill
        }
        if !account.isEnabled {
            return TurnaDesignPalette.cardStandbyFill
        }
        return isHovered ? TurnaDesignPalette.cardStandbyHoverFill : TurnaDesignPalette.cardStandbyFill
    }

    private var cardBorderColor: Color {
        if isDropTarget {
            return providerAccent.opacity(0.55)
        }
        if isLiveActive {
            return providerAccent.opacity(colorScheme == .dark ? 0.34 : 0.26)
        }
        return .clear
    }

    private var cardBorderLineWidth: CGFloat {
        isDropTarget ? 1.5 : (isLiveActive ? 0.75 : 0)
    }

    private var standbyContentOpacity: Double {
        if isLiveActive || !account.isEnabled {
            return 1.0
        }
        return isHovered ? 0.98 : 0.78
    }

    private var cardBackgroundLayer: some View {
        RoundedRectangle(cornerRadius: TurnaDesignMetrics.cardCornerRadius, style: .continuous)
            .fill(cardBackgroundColor)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                identityColumn
                    .opacity(standbyContentOpacity)

                telemetryColumn
                    .opacity(standbyContentOpacity)

                actionsCluster
            }

            if let quota {
                let visibleGroups = visibleModelGroups(for: quota)
                if !visibleGroups.isEmpty {
                    modelChipsRow(groups: visibleGroups)
                        .opacity(standbyContentOpacity)
                        .padding(.top, 9)
                }
            }

            statusFooterRow
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
        .overlay(alignment: .leading) {
            ZStack(alignment: .leading) {
                if isLiveActive {
                    Capsule(style: .continuous)
                        .fill(providerAccent.opacity(colorScheme == .dark ? 0.92 : 0.88))
                        .frame(width: 3)
                        .padding(.vertical, 11)
                        .padding(.leading, 5)
                        .opacity((!isOverview && canReorder && isHovered) ? 0.0 : 1.0)
                        .allowsHitTesting(false)
                }

                if !isOverview && canReorder {
                    DragGripIconView(size: 12)
                        .foregroundStyle(TurnaDesignPalette.inkTertiary)
                        .padding(.leading, 4)
                        .opacity(isHovered ? 0.48 : 0.0)
                        .allowsHitTesting(false)
                }
            }
        }
        .background(cardBackgroundLayer)
        .overlay(
            RoundedRectangle(cornerRadius: TurnaDesignMetrics.cardCornerRadius, style: .continuous)
                .strokeBorder(cardBorderColor, lineWidth: cardBorderLineWidth)
        )
        .opacity(account.isEnabled ? 1.0 : (isHovered ? 0.62 : 0.48))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
        .contextMenu {
            accountCardContextMenu
        }
    }

    @ViewBuilder
    private var accountCardContextMenu: some View {
        let canActivate = !isLiveActive && account.isEnabled && !isQuarantined
        let hasPrimaryAction = canActivate || (isQuarantined && onReauthorize != nil)
        let hasPropertyActions = onRename != nil || onToggleEnabled != nil

        if canActivate {
            Button(String(localized: "Switch to This Account")) {
                onSwitch()
            }
        }

        if isQuarantined, let onReauthorize {
            Button(String(localized: "Re-authorize…")) {
                onReauthorize()
            }
        }

        if hasPrimaryAction && hasPropertyActions {
            Divider()
        }

        if onRename != nil {
            Button(String(localized: "Rename…")) {
                isRenamePopoverPresented = true
            }
        }

        if let onToggleEnabled {
            Button(
                account.isEnabled
                    ? String(localized: "Exclude from Auto-Switch")
                    : String(localized: "Include in Auto-Switch")
            ) {
                onToggleEnabled(!account.isEnabled)
            }
        }

        if canReorder && (onMoveUp != nil || onMoveDown != nil) {
            if hasPrimaryAction || hasPropertyActions {
                Divider()
            }

            Button(String(localized: "Move Up")) {
                onMoveUp?()
            }
            .disabled(!canMoveUp || onMoveUp == nil)

            Button(String(localized: "Move Down")) {
                onMoveDown?()
            }
            .disabled(!canMoveDown || onMoveDown == nil)
        }

        if let onRemove {
            if hasPrimaryAction || hasPropertyActions || (canReorder && (onMoveUp != nil || onMoveDown != nil)) {
                Divider()
            }

            Button(role: .destructive) {
                onRemove()
            } label: {
                Text(String(localized: "Remove Account…"))
            }
        }
    }

    // MARK: Identity Column (Vertically Aligned Name & Email)

    private var identityColumn: some View {
        let resolvedTier = TurnaFormatting.resolvedTier(snapshot: quota, account: account)
        let showGCPTag = account.oauthClientKey == .gcp
        let resetCreditsCount = quota?.resetCredits?.availableCount ?? 0
        let showRenameButton = onRename != nil && (isHovered || isRenamePopoverPresented)
        let subtitleEmail: String? = {
            guard let email = account.email?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !email.isEmpty,
                  email.caseInsensitiveCompare(account.label) != .orderedSame
            else {
                return nil
            }
            return email
        }()

        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center, spacing: 6) {
                Text(account.label)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(TurnaDesignPalette.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                TurnaTierCrestView(
                    provider: account.provider,
                    tier: resolvedTier.tier,
                    rawTierFallback: resolvedTier.rawTier
                )

                if showGCPTag {
                    TurnaAssetTagView(text: "GCP")
                }

                if resetCreditsCount > 0 {
                    TurnaAssetTagView(text: String(localized: "Reset ×\(resetCreditsCount)"))
                }

                if isSwitchingTarget {
                    TurnaAssetTagView(text: String(localized: "Switching…"))
                }

                if let onRename {
                    Button {
                        isRenamePopoverPresented = true
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(TurnaDesignPalette.inkTertiary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .opacity(showRenameButton ? 0.88 : 0.0)
                    .allowsHitTesting(showRenameButton)
                    .help(String(localized: "Rename account"))
                    .background(
                        AppKitPopoverAnchor(isPresented: $isRenamePopoverPresented) {
                            RenameAccountPopoverContent(
                                initialLabel: account.label,
                                onSave: { updated in
                                    onRename(updated)
                                    isRenamePopoverPresented = false
                                },
                                onCancel: {
                                    isRenamePopoverPresented = false
                                }
                            )
                        }
                    )
                }
            }

            if let subtitleEmail {
                Text(subtitleEmail)
                    .font(.system(size: 12))
                    .foregroundStyle(TurnaDesignPalette.inkTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Telemetry Column (Right-Anchored 186pt Pods + Explicit Single-Pool Gemini Header)

    @ViewBuilder
    private var telemetryColumn: some View {
        if let quota {
            let antigravityPools = account.provider == .antigravity
                ? TurnaFormatting.resolvedAntigravityPools(for: quota)
                : []

            if antigravityPools.count >= 2 {
                HStack(spacing: 8) {
                    ForEach(Array(antigravityPools.prefix(2))) { pool in
                        ConcentricDualRingPodView(
                            provider: account.provider,
                            primaryWindow: pool.primaryWindow,
                            secondaryWindow: pool.secondaryWindow,
                            poolTitle: TurnaFormatting.antigravityPoolTitle(for: pool),
                            isActiveCard: isLiveActive,
                            isQuarantined: isQuarantined
                        )
                    }
                }
                .fixedSize()
            } else if let singlePool = antigravityPools.first {
                ConcentricDualRingPodView(
                    provider: account.provider,
                    primaryWindow: singlePool.primaryWindow,
                    secondaryWindow: singlePool.secondaryWindow,
                    poolTitle: TurnaFormatting.antigravityPoolTitle(for: singlePool),
                    isActiveCard: isLiveActive,
                    isQuarantined: isQuarantined
                )
                .fixedSize()
            } else {
                ConcentricDualRingPodView(
                    provider: account.provider,
                    primaryWindow: quota.primaryWindow,
                    secondaryWindow: quota.secondaryWindow,
                    poolTitle: account.provider == .antigravity ? "Gemini" : nil,
                    isActiveCard: isLiveActive,
                    isQuarantined: isQuarantined
                )
                .fixedSize()
            }
        }
    }

    // MARK: Fixed-Width Right Action Column

    private var actionsCluster: some View {
        HStack(spacing: 8) {
            ZStack(alignment: .trailing) {
                if isLiveActive {
                    Text(String(localized: "Active"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(providerAccent)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(height: TurnaDesignMetrics.compactPillHeight)
                        .background(
                            Capsule()
                                .fill(providerAccent.opacity(colorScheme == .dark ? 0.19 : 0.11))
                        )
                } else {
                    TurnaPillButton(
                        String(localized: "Switch"),
                        size: .compact,
                        prominence: .secondary,
                        isDisabled: !account.isEnabled || isQuarantined,
                        action: onSwitch
                    )
                }
            }
            .frame(width: TurnaDesignMetrics.switchSlotWidth, alignment: .trailing)

            if !isOverview {
                if let onToggleEnabled {
                    Toggle(
                        String(localized: "Enable \(account.label)"),
                        isOn: Binding(
                            get: { account.isEnabled },
                            set: { onToggleEnabled($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help(
                        account.isEnabled
                            ? String(localized: "Included in auto-switch")
                            : String(localized: "Excluded from auto-switch")
                    )
                }

                if let onRemove {
                    HoverDangerPillButton(
                        String(localized: "Remove"),
                        size: .compact,
                        style: .ghost,
                        action: onRemove
                    )
                }
            }
        }
        .fixedSize()
    }

    // MARK: Model Chips Row

    private func visibleModelGroups(for quota: QuotaSnapshot) -> [FoldedModelQuotaGroup] {
        let foldedGroups = TurnaFormatting.foldedModelBuckets(
            for: account.provider,
            buckets: quota.modelBuckets
        )
        guard foldedGroups.count == 1, let only = foldedGroups.first else {
            return foldedGroups
        }

        let chipPercent = roundedPercent(only.remainingFraction)
        switch account.provider {
        case .antigravity:
            let pools = TurnaFormatting.resolvedAntigravityPools(for: quota)
            guard pools.count <= 1 else {
                return foldedGroups
            }
            let isGeminiGroup = only.id == "gemini"
                || only.displayName.caseInsensitiveCompare("Gemini") == .orderedSame
            let primaryWindow = pools.first?.primaryWindow ?? quota.primaryWindow
            let secondaryWindow = pools.first?.secondaryWindow ?? quota.secondaryWindow
            let matchesPod = chipPercent == roundedPercent(primaryWindow.remainingFraction)
                || secondaryWindow.map { chipPercent == roundedPercent($0.remainingFraction) } == true
            if isGeminiGroup && matchesPod {
                return []
            }
            return foldedGroups

        case .claude, .codex:
            let matchesPrimary = chipPercent == roundedPercent(quota.primaryWindow.remainingFraction)
            let matchesSecondary = quota.secondaryWindow.map {
                chipPercent == roundedPercent($0.remainingFraction)
            } == true
            if matchesPrimary || matchesSecondary {
                return []
            }
            return foldedGroups
        }
    }

    private func roundedPercent(_ remainingFraction: Double) -> Int {
        let clamped = remainingFraction.isNaN ? 0.0 : min(max(remainingFraction, 0.0), 1.0)
        return Int((clamped * 100.0).rounded())
    }

    private func modelChipsRow(groups: [FoldedModelQuotaGroup]) -> some View {
        TurnaFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(groups) { group in
                modelChipView(group: group)
            }
        }
    }

    private func modelChipView(group: FoldedModelQuotaGroup) -> some View {
        let severity = isQuarantined
            ? .normal
            : TurnaDesignPalette.severity(
                for: group.remainingFraction,
                isQuarantined: group.isDepleted
            )
        let chipName = account.provider == .claude ? group.shortDisplayName : group.displayName

        let pctColor: Color = {
            if isQuarantined {
                return TurnaDesignPalette.inkTertiary
            }
            switch severity {
            case .critical:
                return TurnaDesignPalette.criticalCoral
            case .warning:
                return TurnaDesignPalette.warningAmber
            case .normal:
                return TurnaDesignPalette.inkPrimary
            }
        }()

        return HStack(spacing: 5) {
            Text(chipName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(TurnaDesignPalette.inkSecondary)
                .lineLimit(1)

            Text(TurnaMainWindowFormat.remainingPercent(group.remainingFraction))
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(pctColor)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .frame(height: 21)
        .background(Capsule().fill(TurnaDesignPalette.chipFill))
        .help(group.tooltipText)
    }

    // MARK: Calm Status / Quarantine Footer

    private var resolvedQuarantineActionURL: URL? {
        account.quarantine?.resolvedActionURL(accountEmail: account.email)
    }

    @ViewBuilder
    private var statusFooterRow: some View {
        if isQuarantined {
            HStack(spacing: 8) {
                Text(TurnaMainWindowFormat.quarantineSummary(for: account.quarantine))
                    .font(.system(size: 11.5))
                    .foregroundStyle(TurnaDesignPalette.criticalCoral)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                if let actionURL = resolvedQuarantineActionURL {
                    TurnaPillButton(
                        String(localized: "Open Verification"),
                        systemImage: "arrow.up.right",
                        size: .compact,
                        prominence: .secondary,
                        action: { NSWorkspace.shared.open(actionURL) }
                    )
                }

                if let onReauthorize {
                    TurnaPillButton(
                        String(localized: "Re-authorize"),
                        size: .compact,
                        prominence: .secondary,
                        action: onReauthorize
                    )
                }
            }
            .padding(.top, 8)
        } else if account.health == .rateLimited {
            Text(String(localized: "Temporarily rate-limited — Turna will check again automatically."))
                .font(.system(size: 11.5))
                .foregroundStyle(TurnaDesignPalette.warningAmber)
                .padding(.top, 8)
        } else if account.health == .degraded {
            Text(
                quota != nil
                    ? String(localized: "Last quota check did not succeed — displaying latest known values.")
                    : TurnaFormatting.localizedDegradedNoQuotaText(accountError: accountError)
            )
            .font(.system(size: 11.5))
            .foregroundStyle(TurnaDesignPalette.warningAmber)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 8)
        } else if let partialError = TurnaFormatting.localizedPartialError(quota?.partialError) {
            Text(partialError)
                .font(.system(size: 11.5))
                .foregroundStyle(TurnaDesignPalette.warningAmber)
                .padding(.top, 8)
        }
    }
}

// MARK: - Porcelain Text Field & Native AppKit Anchored NSPopover

struct TurnaPorcelainTextField: View {
    let placeholder: String
    @Binding var text: String
    let isFocused: Bool
    let isDisabled: Bool

    init(
        placeholder: String,
        text: Binding<String>,
        isFocused: Bool,
        isDisabled: Bool = false
    ) {
        self.placeholder = placeholder
        self._text = text
        self.isFocused = isFocused
        self.isDisabled = isDisabled
    }

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(TurnaDesignPalette.inkPrimary)
            .disabled(isDisabled)
            .padding(.horizontal, 11)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(TurnaDesignPalette.inputFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        isFocused
                            ? TurnaDesignPalette.primaryActionFill.opacity(0.45)
                            : TurnaDesignPalette.inputStroke,
                        lineWidth: 1
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                    .stroke(
                        isFocused ? TurnaDesignPalette.inputFocusHalo : .clear,
                        lineWidth: 2.5
                    )
                    .padding(-1.5)
            )
            .opacity(isDisabled ? 0.55 : 1.0)
    }
}

private struct RenameAccountPopoverContent: View {
    let initialLabel: String
    let onSave: (String) -> Void
    let onCancel: () -> Void

    @State private var draftLabel: String
    @FocusState private var isFieldFocused: Bool

    init(
        initialLabel: String,
        onSave: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.initialLabel = initialLabel
        self.onSave = onSave
        self.onCancel = onCancel
        _draftLabel = State(initialValue: initialLabel)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "Rename Account"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(TurnaDesignPalette.inkPrimary)

            TurnaPorcelainTextField(
                placeholder: String(localized: "Account label"),
                text: $draftLabel,
                isFocused: isFieldFocused
            )
            .focused($isFieldFocused)
            .frame(width: 228)
            .onSubmit {
                commit()
            }

            HStack(spacing: 8) {
                Spacer()
                TurnaPillButton(
                    String(localized: "Cancel"),
                    size: .compact,
                    prominence: .secondary,
                    action: onCancel
                )
                TurnaPillButton(
                    String(localized: "Save"),
                    size: .compact,
                    prominence: .primary,
                    isDisabled: draftLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    action: { commit() }
                )
            }
        }
        .padding(14)
        .onAppear {
            isFieldFocused = true
            Task { @MainActor in
                await Task.yield()
                isFieldFocused = true
            }
        }
        .onExitCommand {
            onCancel()
        }
    }

    private func commit() {
        let trimmed = draftLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSave(trimmed)
    }
}

struct AppKitPopoverAnchor<PopoverContent: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    let content: () -> PopoverContent

    func makeCoordinator() -> Coordinator {
        Coordinator(isPresented: $isPresented)
    }

    func makeNSView(context: Context) -> NSView {
        NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isPresented = $isPresented
        if isPresented {
            context.coordinator.showIfNeeded(from: nsView, content: content)
        } else {
            context.coordinator.closeIfShown()
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    @MainActor
    final class Coordinator: NSObject, NSPopoverDelegate {
        var isPresented: Binding<Bool>
        private var popover: NSPopover?

        init(isPresented: Binding<Bool>) {
            self.isPresented = isPresented
        }

        func showIfNeeded(from anchorView: NSView, content: () -> PopoverContent) {
            guard popover == nil, anchorView.window != nil else { return }
            let created = NSPopover()
            created.behavior = .transient
            created.animates = true
            created.delegate = self

            let hosting = NSHostingController(rootView: content())
            created.contentViewController = hosting
            self.popover = created

            created.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .maxY)
        }

        func closeIfShown() {
            guard let popover else { return }
            if popover.isShown {
                popover.performClose(nil)
            } else {
                cleanupPopover()
            }
        }

        func teardown() {
            if let popover {
                popover.delegate = nil
                if popover.isShown {
                    popover.close()
                }
                popover.contentViewController = nil
                self.popover = nil
            }
        }

        func popoverDidClose(_ notification: Notification) {
            cleanupPopover()
            if isPresented.wrappedValue {
                isPresented.wrappedValue = false
            }
        }

        private func cleanupPopover() {
            popover?.delegate = nil
            popover?.contentViewController = nil
            popover = nil
        }
    }
}

// MARK: - Wrapping Flow Layout for Model Chips

struct TurnaFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                maxRowWidth = max(maxRowWidth, currentX - horizontalSpacing)
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }

        maxRowWidth = max(maxRowWidth, max(0, currentX - horizontalSpacing))
        return CGSize(width: min(maxWidth, maxRowWidth), height: currentY + rowHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(size)
            )
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Flat Shadowless Pale-Gray Settings Trays

struct TurnaSettingsTray<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: TurnaDesignMetrics.trayCornerRadius, style: .continuous)
                .fill(TurnaDesignPalette.trayFill)
        )
        .clipShape(RoundedRectangle(cornerRadius: TurnaDesignMetrics.trayCornerRadius, style: .continuous))
    }
}

struct TurnaSettingsHairline: View {
    var body: some View {
        Rectangle()
            .fill(TurnaDesignPalette.trayHairline)
            .frame(height: 0.5)
            .padding(.leading, 16)
    }
}

struct TurnaSettingsRow<Control: View>: View {
    let title: String
    let subtitle: String?
    let showTopDivider: Bool
    let control: Control

    init(
        _ title: String,
        subtitle: String? = nil,
        showTopDivider: Bool = true,
        @ViewBuilder control: () -> Control
    ) {
        self.title = title
        self.subtitle = subtitle
        self.showTopDivider = showTopDivider
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(TurnaDesignPalette.inkPrimary)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(TurnaDesignPalette.inkTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            control
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: TurnaDesignMetrics.minRowHeight, alignment: .leading)
        .overlay(alignment: .top) {
            if showTopDivider {
                TurnaSettingsHairline()
            }
        }
    }
}

// MARK: - Reusable Design-Contract Primitives

struct TurnaSectionCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: TurnaDesignMetrics.trayCornerRadius, style: .continuous)
                .fill(TurnaDesignPalette.trayFill)
        )
    }
}

struct TurnaSectionHeader<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let trailing: Trailing

    init(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(TurnaDesignPalette.inkSecondary)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(TurnaDesignPalette.inkTertiary)
                }
            }

            Spacer(minLength: 12)

            trailing
        }
    }
}

struct TurnaRowContainer<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, minHeight: TurnaDesignMetrics.minRowHeight, alignment: .leading)
    }
}

enum TurnaPillSize {
    case standard // 28 pt
    case compact  // 24 pt

    var height: CGFloat {
        switch self {
        case .standard: TurnaDesignMetrics.standardPillHeight
        case .compact: TurnaDesignMetrics.compactPillHeight
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .standard: 12
        case .compact: 10
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .standard: 12.5
        case .compact: 12
        }
    }
}

enum TurnaPillProminence {
    case primary
    case secondary
    case selected
}

struct TurnaSegmentOption<Value: Hashable>: Identifiable {
    let value: Value
    let label: String

    var id: Value { value }

    init(_ label: String, value: Value) {
        self.label = label
        self.value = value
    }
}

struct TurnaSegmentedPicker<SelectionValue: Hashable>: View {
    let accessibilityLabel: String
    @Binding var selection: SelectionValue
    let options: [TurnaSegmentOption<SelectionValue>]
    let isDisabled: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var segmentNamespace

    init(
        _ accessibilityLabel: String,
        selection: Binding<SelectionValue>,
        options: [TurnaSegmentOption<SelectionValue>],
        isDisabled: Bool = false
    ) {
        self.accessibilityLabel = accessibilityLabel
        self._selection = selection
        self.options = options
        self.isDisabled = isDisabled
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                TurnaSegmentedPickerItem(
                    label: option.label,
                    isSelected: selection == option.value,
                    isDisabled: isDisabled,
                    namespace: segmentNamespace
                ) {
                    guard selection != option.value else { return }
                    if reduceMotion {
                        selection = option.value
                    } else {
                        withAnimation(.easeOut(duration: 0.14)) {
                            selection = option.value
                        }
                    }
                }
            }
        }
        .padding(2)
        .frame(height: TurnaDesignMetrics.standardPillHeight)
        .background(
            Capsule()
                .fill(TurnaDesignPalette.pillRailFill)
        )
        .overlay(
            Capsule()
                .strokeBorder(TurnaDesignPalette.pillRailBorder, lineWidth: 0.5)
        )
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selection)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1.0)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }
}

private struct TurnaSegmentedPickerItem: View {
    let label: String
    let isSelected: Bool
    let isDisabled: Bool
    let namespace: Namespace.ID
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12.5, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(foregroundColor)
                .padding(.horizontal, 10)
                .frame(maxHeight: .infinity)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(TurnaDesignPalette.pillRailActiveFill)
                            .overlay(
                                Capsule()
                                    .strokeBorder(TurnaDesignPalette.pillRailActiveBorder, lineWidth: 0.5)
                            )
                            .matchedGeometryEffect(id: "activeSegment", in: namespace)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }

    private var foregroundColor: Color {
        if isSelected || (isHovered && !isDisabled) {
            return TurnaDesignPalette.inkPrimary
        }
        return TurnaDesignPalette.inkSecondary
    }
}

struct TurnaMenuPicker<SelectionValue: Hashable>: View {
    let accessibilityLabel: String
    @Binding var selection: SelectionValue
    let options: [TurnaSegmentOption<SelectionValue>]
    let isDisabled: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var environmentIsEnabled
    @State private var isHovered = false

    init(
        _ accessibilityLabel: String,
        selection: Binding<SelectionValue>,
        options: [TurnaSegmentOption<SelectionValue>],
        isDisabled: Bool = false
    ) {
        self.accessibilityLabel = accessibilityLabel
        self._selection = selection
        self.options = options
        self.isDisabled = isDisabled
    }

    init(
        _ accessibilityLabel: String,
        selection: Binding<SelectionValue>,
        options: [SelectionValue],
        isDisabled: Bool = false,
        label: (SelectionValue) -> String
    ) {
        self.init(
            accessibilityLabel,
            selection: selection,
            options: options.map { TurnaSegmentOption(label($0), value: $0) },
            isDisabled: isDisabled
        )
    }

    private var effectivelyDisabled: Bool {
        isDisabled || !environmentIsEnabled
    }

    private var currentLabelText: String {
        options.first(where: { $0.value == selection })?.label ?? String(describing: selection)
    }

    var body: some View {
        Menu {
            Picker(accessibilityLabel, selection: $selection) {
                ForEach(options) { option in
                    Text(option.label)
                        .tag(option.value)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 6) {
                Text(currentLabelText)
                    .font(.system(size: 12.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(TurnaDesignPalette.inkPrimary)
                    .lineLimit(1)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(TurnaDesignPalette.inkSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(height: TurnaDesignMetrics.standardPillHeight)
            .background(
                Capsule()
                    .fill(
                        (isHovered && !effectivelyDisabled)
                            ? TurnaDesignPalette.subtlePillHoverFill
                            : TurnaDesignPalette.subtlePillFill
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(TurnaDesignPalette.subtlePillBorder, lineWidth: 0.5)
            )
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(isDisabled)
        .opacity(effectivelyDisabled ? 0.45 : 1.0)
        .accessibilityLabel(accessibilityLabel)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }
}

struct TurnaPillButton: View {
    let title: String
    let systemImage: String?
    let size: TurnaPillSize
    let prominence: TurnaPillProminence
    let isDisabled: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    init(
        _ title: String,
        systemImage: String? = nil,
        size: TurnaPillSize = .standard,
        prominence: TurnaPillProminence = .secondary,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.size = size
        self.prominence = prominence
        self.isDisabled = isDisabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: size == .standard ? 11.5 : 10.5, weight: .medium))
                }
                Text(title)
                    .font(.system(size: size.fontSize, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, size.horizontalPadding)
            .frame(height: size.height)
            .background(Capsule().fill(backgroundColor))
            .overlay(
                Capsule()
                    .strokeBorder(borderColor, lineWidth: prominence == .selected ? 1 : 0.5)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1.0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }

    private var foregroundColor: Color {
        switch prominence {
        case .primary:
            return .white
        case .selected:
            return TurnaDesignPalette.primaryActionFill
        case .secondary:
            return isHovered ? TurnaDesignPalette.inkPrimary : TurnaDesignPalette.inkSecondary
        }
    }

    private var backgroundColor: Color {
        switch prominence {
        case .primary:
            return isHovered ? TurnaDesignPalette.primaryActionHoverFill : TurnaDesignPalette.primaryActionFill
        case .selected:
            return TurnaDesignPalette.primaryActionFill.opacity(isHovered ? 0.16 : 0.12)
        case .secondary:
            return isHovered ? TurnaDesignPalette.subtlePillHoverFill : TurnaDesignPalette.subtlePillFill
        }
    }

    private var borderColor: Color {
        switch prominence {
        case .primary:
            return .clear
        case .selected:
            return TurnaDesignPalette.primaryActionFill.opacity(0.28)
        case .secondary:
            return TurnaDesignPalette.subtlePillBorder
        }
    }
}

struct TurnaCircularIconButton: View {
    let systemImage: String
    let helpText: String
    let size: TurnaPillSize
    let isLoading: Bool
    let isDisabled: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    init(
        systemImage: String,
        helpText: String,
        size: TurnaPillSize = .standard,
        isLoading: Bool = false,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.systemImage = systemImage
        self.helpText = helpText
        self.size = size
        self.isLoading = isLoading
        self.isDisabled = isDisabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(isHovered ? TurnaDesignPalette.subtlePillHoverFill : TurnaDesignPalette.subtlePillFill)
                Circle()
                    .strokeBorder(TurnaDesignPalette.subtlePillBorder, lineWidth: 0.5)

                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: size == .standard ? 12 : 10.5, weight: .medium))
                        .foregroundStyle(isHovered ? TurnaDesignPalette.inkPrimary : TurnaDesignPalette.inkSecondary)
                }
            }
            .frame(width: size.height, height: size.height)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled || isLoading)
        .opacity(isDisabled ? 0.45 : 1.0)
        .help(helpText)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }
}

/// Danger action pill whose resting state matches a calm neutral secondary pill,
/// transitioning to a soft coral red ONLY while the pointer hovers over it.
struct HoverDangerPillButton: View {
    enum Style {
        case pill
        case ghost
    }

    let title: String
    let size: TurnaPillSize
    let style: Style
    let isDisabled: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    init(
        _ title: String,
        size: TurnaPillSize = .compact,
        style: Style = .pill,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.size = size
        self.style = style
        self.isDisabled = isDisabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: size.fontSize, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(foregroundColor)
                .padding(.horizontal, horizontalPadding)
                .frame(height: size.height)
                .background(
                    Capsule().fill(backgroundColor)
                )
                .overlay(
                    Capsule().strokeBorder(borderColor, lineWidth: 0.5)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1.0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }

    private var horizontalPadding: CGFloat {
        if style == .ghost && size == .compact {
            return 9
        }
        return size.horizontalPadding
    }

    private var foregroundColor: Color {
        if isHovered && !isDisabled {
            return TurnaDesignPalette.criticalCoral
        }
        return style == .ghost ? TurnaDesignPalette.inkTertiary : TurnaDesignPalette.inkSecondary
    }

    private var backgroundColor: Color {
        if isHovered && !isDisabled {
            return TurnaDesignPalette.criticalSoftFill
        }
        return style == .ghost ? .clear : TurnaDesignPalette.subtlePillFill
    }

    private var borderColor: Color {
        if isHovered && !isDisabled {
            return TurnaDesignPalette.criticalCoral.opacity(style == .ghost ? 0.28 : 0.34)
        }
        return style == .ghost ? .clear : TurnaDesignPalette.subtlePillBorder
    }
}

enum TurnaBannerSeverity {
    case neutral
    case warning
    case critical
}

struct TurnaCalmBanner: View {
    let severity: TurnaBannerSeverity
    let text: String
    let actionTitle: String?
    let onAction: (() -> Void)?
    let secondaryActionTitle: String?
    let onSecondaryAction: (() -> Void)?

    init(
        severity: TurnaBannerSeverity,
        text: String,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil,
        secondaryActionTitle: String? = nil,
        onSecondaryAction: (() -> Void)? = nil
    ) {
        self.severity = severity
        self.text = text
        self.actionTitle = actionTitle
        self.onAction = onAction
        self.secondaryActionTitle = secondaryActionTitle
        self.onSecondaryAction = onSecondaryAction
    }

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)

            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(textColor)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            if (actionTitle != nil && onAction != nil) || (secondaryActionTitle != nil && onSecondaryAction != nil) {
                HStack(spacing: 6) {
                    if let actionTitle, let onAction {
                        TurnaPillButton(
                            actionTitle,
                            size: .compact,
                            prominence: .secondary,
                            action: onAction
                        )
                    }

                    if let secondaryActionTitle, let onSecondaryAction {
                        TurnaPillButton(
                            secondaryActionTitle,
                            size: .compact,
                            prominence: .secondary,
                            action: onSecondaryAction
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(fillColor)
        )
    }

    private var dotColor: Color {
        switch severity {
        case .neutral: TurnaDesignPalette.inkTertiary
        case .warning: TurnaDesignPalette.warningAmber
        case .critical: TurnaDesignPalette.criticalCoral
        }
    }

    private var textColor: Color {
        switch severity {
        case .neutral: TurnaDesignPalette.inkSecondary
        case .warning: TurnaDesignPalette.warningAmber
        case .critical: TurnaDesignPalette.criticalCoral
        }
    }

    private var fillColor: Color {
        switch severity {
        case .neutral: TurnaDesignPalette.trayFill
        case .warning: TurnaDesignPalette.warningSoftFill
        case .critical: TurnaDesignPalette.criticalSoftFill
        }
    }
}

struct TurnaStatusBadge: View {
    let text: String
    let severity: TurnaBannerSeverity

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(backgroundColor))
    }

    private var foregroundColor: Color {
        switch severity {
        case .neutral: TurnaDesignPalette.inkTertiary
        case .warning: TurnaDesignPalette.warningAmber
        case .critical: TurnaDesignPalette.criticalCoral
        }
    }

    private var backgroundColor: Color {
        switch severity {
        case .neutral: TurnaDesignPalette.chipFill
        case .warning: TurnaDesignPalette.warningSoftFill
        case .critical: TurnaDesignPalette.criticalSoftFill
        }
    }
}
