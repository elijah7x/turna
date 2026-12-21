import SwiftUI
import TurnaCore

struct SettingsAndDiagnosticsView: View {
    @Bindable var viewModel: MainWindowViewModel

    @State private var showOAuthClientSetup = false

    var body: some View {
        VStack(alignment: .leading, spacing: TurnaDesignMetrics.sectionSpacing) {
            switch viewModel.selectedSettingsTab {
            case .general:
                generalSection
            case .policy:
                policySection
            case .providers:
                providersSection
            case .about:
                TurnaAboutColophonView()
            case .hushwood:
                HushwoodStudioPage()
            }
        }
        .sheet(isPresented: $showOAuthClientSetup) {
            AntigravityOAuthClientSetupSheet(
                initialChannel: .enterprise,
                viewModel: viewModel
            )
        }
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
                localized: "Showing \(selectedMenuBarProviders.count) providers side by side in the menu bar. Click any icon to jump directly to it."
            )
        } else if let pinnedProvider = viewModel.snapshot.menuBarProviders.first {
            menuBarProvidersSubtitle = String(
                localized: "Showing \(pinnedProvider.displayName) in the menu bar. Select more to display multiple providers side by side."
            )
        } else {
            menuBarProvidersSubtitle = String(
                localized: "Shows the focused provider by default. Select multiple to display them side by side."
            )
        }
        let menuBarUsageDisplaySubtitle = hasExplicitMenuBarProviders
            ? String(localized: "Applies to every provider selected for the menu bar.")
            : String(localized: "Follows the provider currently focused in the menu bar.")

        return VStack(alignment: .leading, spacing: 12) {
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

                TurnaSettingsRow(
                    String(localized: "Auto-Switch Notifications"),
                    subtitle: String(
                        localized: "Show a macOS notification when Turna automatically switches accounts or a session expires."
                    ),
                    showTopDivider: true
                ) {
                    Toggle(
                        String(localized: "Auto-Switch Notifications"),
                        isOn: Binding(
                            get: { viewModel.snapshot.enableSwitchNotifications },
                            set: { viewModel.setEnableSwitchNotifications($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - 2. Auto-Switch Policy (.policy)

    private var policySection: some View {
        let provider = viewModel.policySettingsProvider
        let currentPolicy = viewModel.policy(for: provider)
        let cooldownMinutes = max(1, min(15, Int((currentPolicy.cooldownSeconds / 60.0).rounded())))
        let isPolicyActive = currentPolicy.isEnabled
        let dependentRowOpacity: Double = isPolicyActive ? 1.0 : 0.45

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                sectionTitle(String(localized: "Auto-Switch Policy"))

                Spacer(minLength: 12)

                TurnaSegmentedPicker(
                    String(localized: "Select Provider Policy"),
                    selection: $viewModel.policySettingsProvider,
                    options: ProviderID.allCases.map { item in
                        TurnaSegmentOption(item.displayName, value: item)
                    }
                )
            }

            TurnaSettingsTray {
                TurnaSettingsRow(
                    String(localized: "\(provider.displayName) Auto-Switch"),
                    showTopDivider: false
                ) {
                    Toggle(
                        String(localized: "\(provider.displayName) Auto-Switch"),
                        isOn: Binding(
                            get: { currentPolicy.isEnabled },
                            set: { newValue in
                                var updated = currentPolicy
                                updated.isEnabled = newValue
                                viewModel.updatePolicy(updated, for: provider)
                            }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                TurnaSettingsRow(
                    String(localized: "Trigger Threshold"),
                    subtitle: String(
                        localized: "Switch when the active account's 5h remaining quota drops to or below this level (weekly quota triggers at 5%)."
                    ),
                    showTopDivider: true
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
                .opacity(dependentRowOpacity)
                .disabled(!currentPolicy.isEnabled)

                TurnaSettingsRow(
                    String(localized: "Minimum Quota Advantage"),
                    subtitle: String(
                        localized: "Only switch if the next account has at least this much more remaining quota."
                    ),
                    showTopDivider: true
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
                .opacity(dependentRowOpacity)
                .disabled(!currentPolicy.isEnabled)

                TurnaSettingsRow(
                    String(localized: "Switch Cooldown"),
                    subtitle: String(
                        localized: "Minimum wait time between automatic switches for the same provider."
                    ),
                    showTopDivider: true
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
                .opacity(dependentRowOpacity)
                .disabled(!currentPolicy.isEnabled)

                TurnaSettingsRow(
                    String(localized: "Candidate Ranking"),
                    subtitle: String(
                        localized: "Breaks ties after account health and your drag-and-drop card order."
                    ),
                    showTopDivider: true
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
                .opacity(dependentRowOpacity)
                .disabled(!currentPolicy.isEnabled)
            }
        }
    }

    // MARK: - 3. Providers & Sign-In (.providers)

    private var codexDesktopStrategySubtitle: String {
        switch viewModel.snapshot.codexAppRestartStrategy {
        case .notifyOnly:
            return String(
                localized: "Shows a reminder banner so you can restart Codex.app when convenient."
            )
        case .gracefulRestart:
            return String(
                localized: "Asks Codex.app to quit cleanly and reopen after switching; active CLI sessions are never interrupted."
            )
        }
    }

    private var providersSection: some View {
        VStack(alignment: .leading, spacing: TurnaDesignMetrics.sectionSpacing) {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle(String(localized: "Provider Behavior"))

                TurnaSettingsTray {
                    TurnaSettingsRow(
                        String(localized: "Codex Desktop After Switch"),
                        subtitle: codexDesktopStrategySubtitle,
                        showTopDivider: false
                    ) {
                        TurnaSegmentedPicker(
                            String(localized: "Codex Desktop After Switch"),
                            selection: Binding(
                                get: { viewModel.snapshot.codexAppRestartStrategy },
                                set: { viewModel.setCodexAppRestartStrategy($0) }
                            ),
                            options: [
                                TurnaSegmentOption(
                                    String(localized: "Notify Only"),
                                    value: CodexAppRestartStrategy.notifyOnly
                                ),
                                TurnaSegmentOption(
                                    String(localized: "Graceful Restart"),
                                    value: .gracefulRestart
                                ),
                            ]
                        )
                    }

                    TurnaSettingsRow(
                        String(localized: "Claude Backup Quota Check"),
                        subtitle: String(
                            localized: "When standard usage lookup is rate-limited, sends a minimal Haiku check on the active account only."
                        ),
                        showTopDivider: true
                    ) {
                        Toggle(
                            String(localized: "Claude Backup Quota Check"),
                            isOn: Binding(
                                get: { viewModel.snapshot.enableClaudeHaikuProbe },
                                set: { viewModel.setEnableClaudeHaikuProbe($0) }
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
            }

            VStack(alignment: .leading, spacing: 12) {
                sectionTitle(String(localized: "Sign-In & Discovery"))

                TurnaSettingsTray {
                    TurnaSettingsRow(
                        String(localized: "Scan Local Logins & Supported Tools"),
                        subtitle: String(
                            localized: "Read-only discovery of local Claude, Codex, and Antigravity CLI logins and compatible switchers."
                        ),
                        showTopDivider: false
                    ) {
                        TurnaPillButton(
                            String(localized: "Scan"),
                            size: .standard,
                            prominence: .secondary,
                            action: { viewModel.openImportWizardAndRescan() }
                        )
                    }

                    TurnaSettingsRow(
                        String(localized: "Antigravity Browser OAuth Client (Optional)"),
                        subtitle: antigravityOAuthStatusSubtitle,
                        showTopDivider: true
                    ) {
                        TurnaPillButton(
                            String(localized: "Configure…"),
                            size: .standard,
                            prominence: .secondary,
                            action: { showOAuthClientSetup = true }
                        )
                    }
                }
            }
        }
    }

    private var antigravityOAuthStatusSubtitle: String {
        let configured = viewModel.configuredAntigravityOAuthChannels
        if configured.contains(.enterprise) && configured.contains(.gcp) {
            return String(localized: "Configured for Standard and Google Cloud (GCP) channels.")
        }
        if configured.contains(.enterprise) {
            return String(localized: "Configured for Standard channel.")
        }
        if configured.contains(.gcp) {
            return String(localized: "Configured for Google Cloud (GCP) channel.")
        }
        return String(
            localized: "Local agy CLI logins work out of the box. Configure a custom OAuth client only if you need direct in-app browser sign-in."
        )
    }

    // MARK: - Helpers

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(TurnaDesignPalette.inkSecondary)
            .padding(.leading, 2)
    }
}
