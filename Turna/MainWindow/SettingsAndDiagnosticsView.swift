import Foundation
import SwiftUI
import TurnaCore

struct SettingsAndDiagnosticsView: View {
    private static let scrollTopAnchorID = "settingsScrollTop"

    private struct NormalizedRuleSignature: Equatable {
        let triggerPercent: Int
        let hysteresisPercent: Int
        let cooldownMinutes: Int
        let rankingStrategy: CandidateRankingStrategy

        init(policy: AutoSwitchPolicy) {
            self.triggerPercent = min(max(Int((policy.triggerRemainingFraction * 100.0).rounded()), 5), 50)
            self.hysteresisPercent = min(max(Int((policy.hysteresisFraction * 100.0).rounded()), 5), 40)
            self.cooldownMinutes = max(1, min(15, Int((policy.cooldownSeconds / 60.0).rounded())))
            self.rankingStrategy = policy.rankingStrategy
        }
    }

    @Bindable var viewModel: MainWindowViewModel
    let onBack: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSwitchingRulesExpanded = false
    @State private var scrollTask: Task<Void, Never>?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    Color.clear
                        .frame(height: 0)
                        .id(Self.scrollTopAnchorID)

                    WindowDragArea()
                        .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)

                    if viewModel.selectedSettingsTab == .hushwood {
                        hushwoodColumn
                            .transition(reduceMotion ? .identity : .opacity)
                    } else {
                        settingsColumn
                            .transition(reduceMotion ? .identity : .opacity)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .onAppear {
                scheduleScroll(to: viewModel.selectedSettingsTab, using: proxy)
            }
            .onChange(of: viewModel.selectedSettingsTab) { _, newTab in
                scheduleScroll(to: newTab, using: proxy)
            }
            .onChange(of: viewModel.settingsNavigationTick) { _, _ in
                scheduleScroll(to: viewModel.selectedSettingsTab, using: proxy)
            }
            .onDisappear {
                scrollTask?.cancel()
                scrollTask = nil
            }
        }
    }

    // MARK: - Hushwood Studio Sub-Route (.hushwood)

    private var hushwoodColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                TurnaWhisperBackButton(title: String(localized: "Settings")) {
                    selectSettingsTab(.general)
                }
                .padding(.leading, -6)

                WindowDragArea()
                    .frame(minWidth: 12, maxWidth: .infinity, minHeight: 30, maxHeight: 30)
            }

            HushwoodStudioPage()
        }
        .frame(maxWidth: 640, alignment: .leading)
        .padding(.horizontal, 36)
        .padding(.bottom, 56)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    // MARK: - Single-Page Trayless Settings Column

    private var settingsColumn: some View {
        VStack(alignment: .leading, spacing: 30) {
            headerBar

            generalSection

            autoSwitchSection

            aboutSection
        }
        .frame(maxWidth: 580, alignment: .leading)
        .padding(.horizontal, 36)
        .padding(.bottom, 56)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 12) {
            TurnaWhisperBackButton(
                title: String(localized: "Back"),
                action: onBack
            )
            .padding(.leading, -6)

            WindowDragArea()
                .frame(minWidth: 12, maxWidth: .infinity, minHeight: 30, maxHeight: 30)

            TurnaHushwoodHeaderButton {
                selectSettingsTab(.hushwood)
            }
            .padding(.trailing, -8)
        }
        .padding(.bottom, -8)
    }

    // MARK: - 1. General (.general)

    private var generalSection: some View {
        let selectedMenuBarProviders = viewModel.snapshot.resolvedMenuBarProviders()
        let selectedProviderSet = Set(selectedMenuBarProviders)
        let isMultiProviderMenuBar = viewModel.snapshot.isMultiProviderMenuBar
        let hasExplicitMenuBarProviders = viewModel.snapshot.hasExplicitMenuBarProviders
        let menuBarProvidersSubtitle: String
        if isMultiProviderMenuBar {
            menuBarProvidersSubtitle = String(
                localized: "Multi-select · Showing \(selectedMenuBarProviders.count) providers side by side. Click an icon to jump to it."
            )
        } else if let pinnedProvider = viewModel.snapshot.menuBarProviders.first {
            menuBarProvidersSubtitle = String(
                localized: "Multi-select · Showing \(pinnedProvider.displayName) only. Select more to display side by side."
            )
        } else {
            menuBarProvidersSubtitle = String(
                localized: "Multi-select · Follows the focused provider by default. Select multiple to show side by side."
            )
        }
        let menuBarUsageDisplaySubtitle = hasExplicitMenuBarProviders
            ? String(localized: "Applies to every provider selected for the menu bar.")
            : String(localized: "Follows the provider currently focused in the menu bar.")

        return VStack(alignment: .leading, spacing: 10) {
            sectionTitle(String(localized: "General"))

            TurnaSettingsTray {
                TurnaSettingsRow(
                    String(localized: "Launch at Login"),
                    subtitle: String(
                        localized: "Automatically start Turna in the menu bar when you sign in to macOS."
                    ),
                    showTopDivider: false
                ) {
                    Toggle(
                        String(localized: "Launch at Login"),
                        isOn: Binding(
                            get: { viewModel.snapshot.launchAtLoginEnabled },
                            set: { viewModel.setLaunchAtLoginEnabled($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                TurnaSettingsRow(
                    String(localized: "Menu Bar Providers"),
                    subtitle: menuBarProvidersSubtitle,
                    showTopDivider: true
                ) {
                    HStack(spacing: 6) {
                        ForEach(ProviderID.allCases, id: \.self) { provider in
                            let isSelected = selectedProviderSet.contains(provider)
                            let isSoleSelected = isSelected && selectedMenuBarProviders.count == 1
                            TurnaPillButton(
                                provider.displayName,
                                systemImage: isSelected ? "checkmark" : nil,
                                size: .standard,
                                prominence: isSelected ? .selected : .secondary,
                                action: {
                                    guard !isSoleSelected else { return }
                                    viewModel.toggleMenuBarProvider(provider)
                                }
                            )
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                }

                TurnaSettingsRow(
                    String(localized: "Menu Bar Usage Display"),
                    subtitle: menuBarUsageDisplaySubtitle,
                    showTopDivider: true
                ) {
                    TurnaSegmentedPicker(
                        String(localized: "Menu Bar Usage Display"),
                        selection: Binding(
                            get: { viewModel.snapshot.menuBarWindowMode },
                            set: { viewModel.setMenuBarWindowMode($0) }
                        ),
                        options: [
                            TurnaSegmentOption(String(localized: "Icon Only"), value: MenuBarWindowMode.off),
                            TurnaSegmentOption(String(localized: "5h"), value: .fiveHour),
                            TurnaSegmentOption(String(localized: "Weekly"), value: .weekly),
                            TurnaSegmentOption(String(localized: "5h + Weekly"), value: .both),
                        ]
                    )
                }
            }
        }
        .id(SettingsTab.general)
    }

    // MARK: - 2. Auto-Switch (.policy)

    private var autoSwitchSection: some View {
        let enabledProviders = ProviderID.allCases.filter { viewModel.policy(for: $0).isEnabled }
        let enabledProvidersSubtitle: String
        if enabledProviders.count == ProviderID.allCases.count {
            enabledProvidersSubtitle = String(
                localized: "Multi-select · Auto-switch is enabled for all 3 providers."
            )
        } else if !enabledProviders.isEmpty {
            let enabledNames = enabledProviders.map(\.displayName).formatted(.list(type: .and))
            enabledProvidersSubtitle = String(
                localized: "Multi-select · Auto-switch is enabled for \(enabledNames)."
            )
        } else {
            enabledProvidersSubtitle = String(
                localized: "Multi-select · Auto-switch is paused for all providers."
            )
        }

        return VStack(alignment: .leading, spacing: 10) {
            sectionTitle(String(localized: "Auto-Switch"))

            TurnaSettingsTray {
                TurnaSettingsRow(
                    String(localized: "Enabled Providers"),
                    subtitle: enabledProvidersSubtitle,
                    showTopDivider: false
                ) {
                    HStack(spacing: 6) {
                        ForEach(ProviderID.allCases, id: \.self) { provider in
                            let providerPolicy = viewModel.policy(for: provider)
                            let isEnabled = providerPolicy.isEnabled
                            TurnaPillButton(
                                provider.displayName,
                                systemImage: isEnabled ? "checkmark" : nil,
                                size: .standard,
                                prominence: isEnabled ? .selected : .secondary,
                                action: {
                                    var updated = providerPolicy
                                    updated.isEnabled.toggle()
                                    viewModel.updatePolicy(updated, for: provider)
                                }
                            )
                            .accessibilityAddTraits(isEnabled ? .isSelected : [])
                        }
                    }
                }

                TurnaSettingsRow(
                    String(localized: "Switch Notifications"),
                    subtitle: String(
                        localized: "Show a macOS notification when Turna automatically switches accounts or a session expires."
                    ),
                    showTopDivider: true
                ) {
                    Toggle(
                        String(localized: "Switch Notifications"),
                        isOn: Binding(
                            get: { viewModel.snapshot.enableSwitchNotifications },
                            set: { viewModel.setEnableSwitchNotifications($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                TurnaSettingsRow(
                    String(localized: "Auto-Use Expiring Codex Reset Credits"),
                    subtitle: String(
                        localized: "Automatically applies an expiring reset credit on a depleted active Codex account before it expires."
                    ),
                    showTopDivider: true
                ) {
                    Toggle(
                        String(localized: "Auto-Use Expiring Codex Reset Credits"),
                        isOn: Binding(
                            get: { viewModel.snapshot.autoConsumeCodexResetCredits },
                            set: { viewModel.setAutoConsumeCodexResetCredits($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
            }

            switchingRulesDisclosureTray
        }
        .id(SettingsTab.policy)
    }

    private var switchingRulesSummary: String {
        let signatures = ProviderID.allCases.map { NormalizedRuleSignature(policy: viewModel.policy(for: $0)) }
        guard let first = signatures.first,
              signatures.dropFirst().allSatisfy({ $0 == first })
        else {
            return String(localized: "Custom per provider")
        }

        let triggerText = TurnaMainWindowFormat.remainingPercent(Double(first.triggerPercent) / 100.0)
        let cooldownText = String(localized: "\(first.cooldownMinutes) min")
        let rankingText: String = switch first.rankingStrategy {
        case .balanced:
            String(localized: "Balanced")
        case .burnSoonestReset:
            String(localized: "Soonest Reset")
        }
        return "\(triggerText) · \(cooldownText) · \(rankingText)"
    }

    private var switchingRulesDisclosureTray: some View {
        let provider = viewModel.policySettingsProvider
        let currentPolicy = viewModel.policy(for: provider)
        let cooldownMinutes = max(1, min(15, Int((currentPolicy.cooldownSeconds / 60.0).rounded())))
        let isPolicyActive = currentPolicy.isEnabled

        return ColophonMistDisclosureTray(
            title: String(localized: "Switching Rules"),
            summary: switchingRulesSummary,
            isExpanded: isSwitchingRulesExpanded,
            onToggle: {
                if reduceMotion {
                    isSwitchingRulesExpanded.toggle()
                } else {
                    withAnimation(.easeInOut(duration: 0.20)) {
                        isSwitchingRulesExpanded.toggle()
                    }
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 16) {
                    Text(String(localized: "Provider"))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(TurnaDesignPalette.inkPrimary)

                    Spacer(minLength: 12)

                    TurnaSegmentedPicker(
                        String(localized: "Provider"),
                        selection: $viewModel.policySettingsProvider,
                        options: ProviderID.allCases.map { item in
                            TurnaSegmentOption(item.displayName, value: item)
                        }
                    )
                }

                if !isPolicyActive {
                    Text(
                        String(
                            localized: "Auto-switch is off for this provider. Rules apply once enabled."
                        )
                    )
                    .font(.system(size: 12))
                    .foregroundStyle(TurnaDesignPalette.inkTertiary)
                    .lineLimit(1)
                }

                disclosureRuleRow(
                    String(localized: "Trigger Threshold"),
                    subtitle: String(
                        localized: "Switch when the active account's 5h remaining quota drops to or below this level (weekly quota triggers at 5%)."
                    ),
                    isEnabled: isPolicyActive
                ) {
                    HStack(spacing: 10) {
                        Slider(
                            value: Binding(
                                get: { min(max((currentPolicy.triggerRemainingFraction * 100.0).rounded(), 5), 50) },
                                set: { percent in
                                    var updated = currentPolicy
                                    updated.triggerRemainingFraction = min(max(percent / 100.0, 0.05), 0.50)
                                    viewModel.updatePolicy(updated, for: provider)
                                }
                            ),
                            in: 5...50,
                            step: 5
                        )
                        .frame(width: 132)

                        Text(TurnaMainWindowFormat.remainingPercent(currentPolicy.triggerRemainingFraction))
                            .font(.system(size: 12.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TurnaDesignPalette.inkSecondary)
                            .frame(minWidth: 48, alignment: .trailing)
                    }
                }

                disclosureRuleRow(
                    String(localized: "Minimum Quota Advantage"),
                    subtitle: String(
                        localized: "Only switch if the next account has at least this much more remaining quota."
                    ),
                    isEnabled: isPolicyActive
                ) {
                    HStack(spacing: 10) {
                        Slider(
                            value: Binding(
                                get: { min(max((currentPolicy.hysteresisFraction * 100.0).rounded(), 5), 40) },
                                set: { percent in
                                    var updated = currentPolicy
                                    updated.hysteresisFraction = min(max(percent / 100.0, 0.05), 0.40)
                                    viewModel.updatePolicy(updated, for: provider)
                                }
                            ),
                            in: 5...40,
                            step: 5
                        )
                        .frame(width: 132)

                        Text(TurnaMainWindowFormat.remainingPercent(currentPolicy.hysteresisFraction))
                            .font(.system(size: 12.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TurnaDesignPalette.inkSecondary)
                            .frame(minWidth: 48, alignment: .trailing)
                    }
                }

                disclosureRuleRow(
                    String(localized: "Switch Cooldown"),
                    subtitle: String(
                        localized: "Minimum wait time between automatic switches for the same provider."
                    ),
                    isEnabled: isPolicyActive
                ) {
                    HStack(spacing: 10) {
                        Slider(
                            value: Binding(
                                get: { Double(cooldownMinutes * 60) },
                                set: { seconds in
                                    var updated = currentPolicy
                                    updated.cooldownSeconds = min(max(seconds.rounded(), 60), 900)
                                    viewModel.updatePolicy(updated, for: provider)
                                }
                            ),
                            in: 60...900,
                            step: 60
                        )
                        .frame(width: 132)

                        Text(String(localized: "\(cooldownMinutes) min"))
                            .font(.system(size: 12.5, weight: .medium))
                            .monospacedDigit()
                            .lineLimit(1)
                            .foregroundStyle(TurnaDesignPalette.inkSecondary)
                            .frame(minWidth: 48, alignment: .trailing)
                    }
                }

                disclosureRuleRow(
                    String(localized: "Candidate Ranking"),
                    subtitle: String(
                        localized: "Breaks ties after account health and your drag-and-drop card order."
                    ),
                    isEnabled: isPolicyActive
                ) {
                    TurnaSegmentedPicker(
                        String(localized: "Candidate Ranking"),
                        selection: Binding(
                            get: { currentPolicy.rankingStrategy },
                            set: { strategy in
                                var updated = currentPolicy
                                updated.rankingStrategy = strategy
                                viewModel.updatePolicy(updated, for: provider)
                            }
                        ),
                        options: [
                            TurnaSegmentOption(String(localized: "Balanced"), value: CandidateRankingStrategy.balanced),
                            TurnaSegmentOption(String(localized: "Soonest Reset"), value: .burnSoonestReset),
                        ]
                    )
                }
            }
            .padding(.top, 2)
        }
    }

    // MARK: - 3. About (.about)

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(String(localized: "About"))

            TurnaAboutColophonView()
        }
        .id(SettingsTab.about)
    }

    // MARK: - Navigation & Row Helpers

    private func selectSettingsTab(_ tab: SettingsTab) {
        if reduceMotion {
            viewModel.selectedSettingsTab = tab
        } else {
            withAnimation(.easeOut(duration: 0.18)) {
                viewModel.selectedSettingsTab = tab
            }
        }
    }

    private func scheduleScroll(to tab: SettingsTab, using proxy: ScrollViewProxy) {
        scrollTask?.cancel()
        scrollTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            let action = {
                if tab == .policy {
                    proxy.scrollTo(SettingsTab.policy, anchor: .top)
                } else if tab == .about {
                    proxy.scrollTo(SettingsTab.about, anchor: .top)
                } else {
                    proxy.scrollTo(Self.scrollTopAnchorID, anchor: .top)
                }
            }
            if reduceMotion {
                action()
            } else {
                withAnimation(.easeInOut(duration: 0.22)) {
                    action()
                }
            }
            scrollTask = nil
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(TurnaDesignPalette.inkSecondary)
            .padding(.leading, 4)
    }

    private func disclosureRuleRow<Control: View>(
        _ title: String,
        subtitle: String,
        isEnabled: Bool,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(TurnaDesignPalette.inkPrimary)

                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(TurnaDesignPalette.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            control()
                .fixedSize()
        }
        .opacity(isEnabled ? 1.0 : 0.45)
        .disabled(!isEnabled)
    }
}
