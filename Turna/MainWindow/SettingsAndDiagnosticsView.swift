import AppKit
import AppUpdateKit
import SwiftUI
import TurnaCore

struct SettingsAndDiagnosticsView: View {
    @Bindable var viewModel: MainWindowViewModel
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var checker: UpdateChecker { TurnaUpdates.checker }
    private var updater: AppUpdater { TurnaUpdates.updater }

    @State private var isWhatsNewExpanded = false
    @State private var showOAuthClientSetup = false
    @State private var isDismissBannerHovered = false
    @State private var autoUpdateRefreshTick: Int = 0
    @State private var channelRefreshTick: Int = 0

    @MainActor
    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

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
                aboutSection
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

    // MARK: - 4. About (.about)

    private var aboutSection: some View {
        let availableUpdate = activeAvailableUpdate
        let currentNotes = currentVersionNotes
        let hasCurrentNotes = !currentNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let currentDigest = hasCurrentNotes ? ReleaseNotesDigest.parse(currentNotes) : ReleaseNotesDigest(sections: [])
        let availableNotes = availableUpdate != nil ? availableUpdateNotes : ""
        let hasAvailableNotes = availableUpdate != nil && !availableNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let availableDigest = hasAvailableNotes ? ReleaseNotesDigest.parse(availableNotes) : ReleaseNotesDigest(sections: [])

        let _ = checker.channel
        let _ = channelRefreshTick
        let activeChannel = TurnaUpdates.selectedChannel

        return VStack(alignment: .leading, spacing: TurnaDesignMetrics.sectionSpacing) {
            if matchingJustUpdatedNotice != nil || (availableUpdate != nil && hasAvailableNotes) {
                VStack(alignment: .leading, spacing: 14) {
                    if let notice = matchingJustUpdatedNotice {
                        justUpdatedBannerCard(
                            notice: notice,
                            digest: currentDigest,
                            hasNotes: hasCurrentNotes
                        )
                    }

                    if let update = availableUpdate, hasAvailableNotes {
                        availableUpdateNotesCard(
                            update: update,
                            notes: availableNotes,
                            digest: availableDigest
                        )
                    }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                sectionTitle(String(localized: "Version information"))

                TurnaSettingsTray {
                    identityHeaderRow

                    if hasCurrentNotes {
                        whatsNewRow(notes: currentNotes, digest: currentDigest)
                            .overlay(alignment: .top) {
                                TurnaSettingsHairline()
                            }
                    }

                    softwareUpdateRow
                        .overlay(alignment: .top) {
                            TurnaSettingsHairline()
                        }

                    TurnaSettingsRow(
                        String(localized: "Update channel"),
                        subtitle: activeChannel.detail(runningVersion: checker.currentVersion),
                        showTopDivider: true
                    ) {
                        TurnaMenuPicker(
                            String(localized: "Update channel"),
                            selection: Binding(
                                get: {
                                    let _ = checker.channel
                                    let _ = channelRefreshTick
                                    return TurnaUpdates.selectedChannel
                                },
                                set: { newChannel in
                                    TurnaUpdates.selectedChannel = newChannel
                                    channelRefreshTick &+= 1
                                }
                            ),
                            options: UpdateChannel.allCases.map { channel in
                                TurnaSegmentOption(channel.displayName, value: channel)
                            },
                            isDisabled: isUpdaterBusy
                        )
                    }

                    TurnaSettingsRow(
                        String(localized: "Automatically update"),
                        subtitle: String(
                            localized: "Downloads new versions in the background and installs them when you are away."
                        ),
                        showTopDivider: true
                    ) {
                        Toggle(
                            String(localized: "Automatically update"),
                            isOn: Binding(
                                get: {
                                    let _ = autoUpdateRefreshTick
                                    return TurnaUpdates.isAutoUpdateEnabled
                                },
                                set: { newValue in
                                    TurnaUpdates.isAutoUpdateEnabled = newValue
                                    autoUpdateRefreshTick &+= 1
                                }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                }

                Text(verbatim: UpdateChannel.comparisonFootnote)
                    .font(.system(size: 12))
                    .foregroundStyle(TurnaDesignPalette.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }

    // MARK: 4.1 Conditional Top Banners

    private func justUpdatedBannerCard(
        notice: UpdateNotice,
        digest: ReleaseNotesDigest,
        hasNotes: Bool
    ) -> some View {
        let summary = hasNotes ? categorySummary(for: digest) : nil

        return TurnaSettingsTray {
            HStack(alignment: .center, spacing: 12) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(TurnaDesignPalette.primaryActionFill.opacity(0.12))
                    .frame(width: 32, height: 32)
                    .overlay {
                        Image(systemName: "sparkles")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(TurnaDesignPalette.primaryActionFill)
                    }
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Updated to \(notice.version)"))
                        .font(.system(size: 13.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(TurnaDesignPalette.inkPrimary)

                    if let summary {
                        Text(verbatim: summary)
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(TurnaDesignPalette.inkTertiary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 12)

                HStack(spacing: 6) {
                    if hasNotes {
                        TurnaPillButton(
                            String(localized: "about.whatsNew.view", defaultValue: "View"),
                            size: .compact,
                            prominence: .secondary,
                            action: {
                                let expand = {
                                    updater.dismissJustUpdated()
                                    isWhatsNewExpanded = true
                                }
                                if reduceMotion {
                                    expand()
                                } else {
                                    withAnimation(.easeInOut(duration: 0.16), expand)
                                }
                            }
                        )
                    }

                    Button {
                        if reduceMotion {
                            updater.dismissJustUpdated()
                        } else {
                            withAnimation(.easeOut(duration: 0.16)) {
                                updater.dismissJustUpdated()
                            }
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(
                                isDismissBannerHovered
                                    ? TurnaDesignPalette.inkPrimary
                                    : TurnaDesignPalette.inkTertiary
                            )
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Dismiss"))
                    .accessibilityLabel(String(localized: "Dismiss"))
                    .onHover { isDismissBannerHovered = $0 }
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 12)
            .padding(.vertical, 12)
            .frame(minHeight: TurnaDesignMetrics.minRowHeight)
        }
    }

    private func availableUpdateNotesCard(
        update: AvailableUpdate,
        notes: String,
        digest: ReleaseNotesDigest
    ) -> some View {
        let summary = categorySummary(for: digest)

        return TurnaSettingsTray {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "What's New in \(update.version.releaseVersionString)"))
                        .font(.system(size: 13.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(TurnaDesignPalette.inkPrimary)

                    if let summary {
                        Text(verbatim: summary)
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(TurnaDesignPalette.inkTertiary)
                    }
                }

                Spacer(minLength: 12)

                releaseNotesExternalLink(String(localized: "Release notes"))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: TurnaDesignMetrics.minRowHeight)

            TurnaSettingsHairline()

            releaseNotesBody(notes: notes, digest: digest)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 4.2 Version Information Rows

    private var identityHeaderRow: some View {
        HStack(spacing: 14) {
            if let appIcon = NSApplication.shared.applicationIconImage {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: "Turna")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(TurnaDesignPalette.inkPrimary)

                    if let channel = runningPrereleaseChannel {
                        prereleaseChannelBadge(channel)
                    }
                }

                Text(String(localized: "Version \(installedVersionText) (\(installedBuildText))"))
                    .font(.system(size: 13, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(TurnaDesignPalette.inkSecondary)
            }

            Spacer(minLength: 0)
        }
        .padding(16)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func whatsNewRow(notes: String, digest: ReleaseNotesDigest) -> some View {
        let summary = categorySummary(for: digest)
        let rowTitle = String(localized: "What's New in \(installedVersionText)")

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if reduceMotion {
                    isWhatsNewExpanded.toggle()
                } else {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isWhatsNewExpanded.toggle()
                    }
                }
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rowTitle)
                            .font(.system(size: 13.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TurnaDesignPalette.inkPrimary)

                        if let summary {
                            Text(verbatim: summary)
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(TurnaDesignPalette.inkTertiary)
                        }
                    }

                    Spacer(minLength: 12)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(TurnaDesignPalette.inkTertiary)
                        .rotationEffect(.degrees(isWhatsNewExpanded ? 90 : 0))
                        .animation(
                            reduceMotion ? nil : .easeInOut(duration: 0.16),
                            value: isWhatsNewExpanded
                        )
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: TurnaDesignMetrics.minRowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onKeyPress(.leftArrow) {
                guard isWhatsNewExpanded else { return .ignored }
                if reduceMotion {
                    isWhatsNewExpanded = false
                } else {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isWhatsNewExpanded = false
                    }
                }
                return .handled
            }
            .onKeyPress(.rightArrow) {
                guard !isWhatsNewExpanded else { return .ignored }
                if reduceMotion {
                    isWhatsNewExpanded = true
                } else {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isWhatsNewExpanded = true
                    }
                }
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(rowTitle)
            .accessibilityValue(
                isWhatsNewExpanded
                    ? String(localized: "Expanded")
                    : String(localized: "Collapsed")
            )

            if isWhatsNewExpanded {
                VStack(alignment: .leading, spacing: 14) {
                    releaseNotesBody(notes: notes, digest: digest)
                    releaseNotesExternalLink(String(localized: "All release notes"))
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var softwareUpdateRow: some View {
        let _ = autoUpdateRefreshTick
        let autoUpdate = TurnaUpdates.isAutoUpdateEnabled

        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Software update"))
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(TurnaDesignPalette.inkPrimary)

                updateStateSubtitle(autoUpdateEnabled: autoUpdate)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                if case .ready(let ready) = updater.phase {
                    if case .available(let update) = checker.state,
                       update.version > ready.version,
                       !autoUpdate
                    {
                        TurnaPillButton(
                            String(localized: "Update"),
                            size: .standard,
                            prominence: .secondary,
                            action: { TurnaUpdates.prepareAvailableUpdate() }
                        )
                    }

                    TurnaPillButton(
                        String(localized: "Restart now"),
                        size: .standard,
                        prominence: .primary,
                        action: { TurnaUpdates.installUpdateNow() }
                    )
                } else if case .available = checker.state,
                          (!autoUpdate || isUpdaterFailed),
                          !isUpdaterBusy
                {
                    TurnaPillButton(
                        String(localized: "Update"),
                        size: .standard,
                        prominence: .primary,
                        action: { TurnaUpdates.prepareAvailableUpdate() }
                    )
                } else {
                    TurnaPillButton(
                        checker.isChecking
                            ? String(localized: "Checking…")
                            : String(localized: "Check now"),
                        size: .standard,
                        prominence: .secondary,
                        isDisabled: checker.isChecking || checker.state == .unsupported || isUpdaterBusy,
                        action: {
                            Task {
                                await TurnaUpdates.checkForUpdatesNow()
                            }
                        }
                    )
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: TurnaDesignMetrics.minRowHeight, alignment: .leading)
    }

    @ViewBuilder
    private func updateStateSubtitle(autoUpdateEnabled: Bool) -> some View {
        if checker.state == .checking {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(TurnaDesignPalette.primaryActionFill)

                Text(String(localized: "Checking for updates…"))
                    .font(.system(size: 12))
                    .foregroundStyle(TurnaDesignPalette.inkTertiary)
            }
        } else {
            switch updater.phase {
            case .downloading(let fraction):
                let clamped = min(max(fraction, 0), 1)
                let pct = Int((clamped * 100.0).rounded())
                VStack(alignment: .leading, spacing: 5) {
                    Text(String(localized: "Downloading update… \(pct)%"))
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(TurnaDesignPalette.inkTertiary)

                    ProgressView(value: clamped)
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                        .tint(TurnaDesignPalette.primaryActionFill)
                        .frame(maxWidth: 180)
                }

            case .verifying, .installing:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(TurnaDesignPalette.primaryActionFill)

                    Text(verbatim: updater.phase.localizedStatusText ?? "")
                        .font(.system(size: 12))
                        .foregroundStyle(TurnaDesignPalette.inkTertiary)
                }

            case .ready:
                Text(verbatim: updater.phase.localizedStatusText ?? "")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(TurnaDesignPalette.primaryActionFill)

            case .failed(let error):
                if case .available = checker.state {
                    updateErrorSubtitle(error.localizedMessage, isPending: false)
                } else {
                    checkerStateSubtitle(autoUpdateEnabled: autoUpdateEnabled)
                }

            case .idle:
                checkerStateSubtitle(autoUpdateEnabled: autoUpdateEnabled)
            }
        }
    }

    @ViewBuilder
    private func checkerStateSubtitle(autoUpdateEnabled: Bool) -> some View {
        switch checker.state {
        case .checking:
            EmptyView()

        case .idle, .upToDate:
            if let lastCheckedAt = checker.lastCheckedAt {
                TimelineView(.everyMinute) { context in
                    Group {
                        if context.date.timeIntervalSince(lastCheckedAt) < 60 {
                            if autoUpdateEnabled {
                                Text(String(localized: "Checks for new versions a few times a day. Checked just now."))
                            } else {
                                Text(String(localized: "Automatic checks are off. Checked just now."))
                            }
                        } else {
                            let relative = relativeTimestamp(for: lastCheckedAt, relativeTo: context.date)
                            if autoUpdateEnabled {
                                Text(String(localized: "Checks for new versions a few times a day. Checked \(relative)."))
                            } else {
                                Text(String(localized: "Automatic checks are off. Checked \(relative)."))
                            }
                        }
                    }
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(TurnaDesignPalette.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(
                    autoUpdateEnabled
                        ? String(localized: "Checks for new versions a few times a day. Not checked yet.")
                        : String(localized: "Automatic checks are off. Not checked yet.")
                )
                .font(.system(size: 12))
                .foregroundStyle(TurnaDesignPalette.inkTertiary)
                .fixedSize(horizontal: false, vertical: true)
            }

        case .available:
            Text(verbatim: checker.state.localizedStatusText)
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(TurnaDesignPalette.primaryActionFill)

        case .pendingDigest:
            updateErrorSubtitle(checker.state.localizedStatusText, isPending: true)

        case .failed(let error):
            updateErrorSubtitle(error.localizedMessage, isPending: false)

        case .unsupported:
            Text(verbatim: checker.state.localizedStatusText)
                .font(.system(size: 12))
                .foregroundStyle(TurnaDesignPalette.inkTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func updateErrorSubtitle(_ message: String, isPending: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: message)
                .font(.system(size: 12))
                .foregroundStyle(
                    isPending
                        ? TurnaDesignPalette.warningAmber
                        : TurnaDesignPalette.criticalCoral
                )
                .fixedSize(horizontal: false, vertical: true)

            releaseNotesExternalLink(String(localized: "Open Releases"))
        }
    }

    private func prereleaseChannelBadge(_ channel: UpdateChannel) -> some View {
        let foreground: Color
        let background: Color
        switch channel {
        case .preview:
            foreground = TurnaDesignPalette.primaryActionFill
            background = TurnaDesignPalette.primaryActionFill.opacity(0.12)
        case .beta:
            foreground = TurnaDesignPalette.warningAmber
            background = TurnaDesignPalette.warningSoftFill
        case .stable:
            foreground = TurnaDesignPalette.inkSecondary
            background = TurnaDesignPalette.chipFill
        }

        return Text(verbatim: channel.displayName)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(background))
    }

    private func releaseNotesExternalLink(_ title: String) -> some View {
        Link(destination: TurnaUpdates.releasesURL) {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(TurnaDesignPalette.primaryActionFill)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func releaseNotesBody(notes: String, digest: ReleaseNotesDigest) -> some View {
        if digest.isStructuredOnly {
            TurnaReleaseNotesDigestView(digest: digest)
        } else {
            fallbackReleaseNotes(notes)
        }
    }

    private func fallbackReleaseNotes(_ notes: String) -> some View {
        var lines = notes.split(separator: "\n", omittingEmptySubsequences: false)
        if let heading = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
           lines[heading].trimmingCharacters(in: .whitespaces).hasPrefix("## Turna ")
        {
            lines.remove(at: heading)
        }
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeFirst()
        }

        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                let text = line.trimmingCharacters(in: .whitespaces)
                if text.hasPrefix("#### ") {
                    inlineReleaseText(String(text.dropFirst(5)))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TurnaDesignPalette.inkPrimary)
                        .padding(.top, index == 0 ? 0 : 6)
                } else if text.hasPrefix("### ") {
                    inlineReleaseText(String(text.dropFirst(4)))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TurnaDesignPalette.inkPrimary)
                        .padding(.top, index == 0 ? 0 : 6)
                } else if text.hasPrefix("## ") {
                    inlineReleaseText(String(text.dropFirst(3)))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TurnaDesignPalette.inkPrimary)
                        .padding(.top, index == 0 ? 0 : 6)
                } else if let bullet = fallbackBulletText(from: text) {
                    HStack(alignment: .top, spacing: 7) {
                        Circle()
                            .fill(TurnaDesignPalette.inkTertiary)
                            .frame(width: 3.5, height: 3.5)
                            .padding(.top, 6)
                            .accessibilityHidden(true)

                        inlineReleaseText(bullet)
                            .lineSpacing(2.5)
                    }
                } else if text.isEmpty {
                    Color.clear.frame(height: 4)
                } else {
                    inlineReleaseText(text)
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(TurnaDesignPalette.inkSecondary)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fallbackBulletText(from text: String) -> String? {
        for prefix in ["- ", "* ", "• ", "– ", "— "] {
            if text.hasPrefix(prefix) {
                return String(text.dropFirst(prefix.count))
            }
        }
        return nil
    }

    private func inlineReleaseText(_ source: String) -> Text {
        let attributed = (try? AttributedString(
            markdown: source,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        )) ?? AttributedString(source)
        return Text(attributed)
    }

    private func categorySummary(for digest: ReleaseNotesDigest) -> String? {
        guard digest.isStructuredOnly else { return nil }
        var parts: [String] = []
        let newFeatures = digest.count(for: .newFeatures)
        if newFeatures > 0 {
            parts.append(
                newFeatures == 1
                    ? String(localized: "1 new feature")
                    : String(localized: "\(newFeatures) new features")
            )
        }
        let refinements = digest.count(for: .refinements)
        if refinements > 0 {
            parts.append(
                refinements == 1
                    ? String(localized: "1 refinement")
                    : String(localized: "\(refinements) refinements")
            )
        }
        let bugFixes = digest.count(for: .bugFixes)
        if bugFixes > 0 {
            parts.append(
                bugFixes == 1
                    ? String(localized: "1 fix")
                    : String(localized: "\(bugFixes) fixes")
            )
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - Helpers

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(TurnaDesignPalette.inkSecondary)
            .padding(.leading, 2)
    }

    private var preferredLanguageCode: String {
        if let preferred = Bundle.main.preferredLocalizations.first,
           preferred.lowercased().hasPrefix("zh")
        {
            return "zh-Hans"
        }
        if let first = Locale.preferredLanguages.first,
           first.lowercased().hasPrefix("zh")
        {
            return "zh-Hans"
        }
        return "en"
    }

    private var installedVersionText: String {
        if let version = checker.currentVersion {
            return version.releaseVersionString
        }
        return TurnaUpdates.bundleReleaseVersionString()
    }

    private var installedBuildText: String {
        if let version = checker.currentVersion {
            return String(version.build)
        }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    private var runningPrereleaseChannel: UpdateChannel? {
        guard let channel = checker.currentVersion?.channel, channel != .stable else {
            return nil
        }
        return channel
    }

    private var activeAvailableUpdate: AvailableUpdate? {
        switch (updater.phase, checker.state) {
        case (.ready(let ready), .available(let available)) where available.version > ready.version:
            return available
        case (.ready(let ready), _):
            return ready
        case (_, .available(let available)):
            return available
        default:
            return nil
        }
    }

    private var isUpdaterBusy: Bool {
        switch updater.phase {
        case .downloading, .verifying, .installing:
            return true
        case .idle, .ready, .failed:
            return false
        }
    }

    private var isUpdaterFailed: Bool {
        if case .failed = updater.phase {
            return true
        }
        return false
    }

    private func noticeMatchesInstalledVersion(_ notice: UpdateNotice) -> Bool {
        ReleaseNotesDigest.matchesInstalledVersion(
            notice.version,
            installed: checker.currentVersion,
            fallbackVersionText: installedVersionText
        )
    }

    private var matchingJustUpdatedNotice: UpdateNotice? {
        guard let notice = updater.justUpdated,
              noticeMatchesInstalledVersion(notice)
        else {
            return nil
        }
        return notice
    }

    private var storedInstalledNotes: String? {
        if let stored = updater.installedReleaseNotes,
           noticeMatchesInstalledVersion(stored),
           !stored.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return stored.notes
        }
        if let notice = matchingJustUpdatedNotice,
           !notice.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return notice.notes
        }
        return nil
    }

    private var currentVersionNotes: String {
        ReleaseNotesDigest.resolvedNotes(
            remoteNotes: storedInstalledNotes,
            bundledChangelog: TurnaUpdates.bundledChangelogText(),
            versionText: installedVersionText,
            languageCode: preferredLanguageCode
        ) ?? ""
    }

    private var availableUpdateNotes: String {
        ReleaseNotesDigest.selectedNotes(
            activeAvailableUpdate?.feed.notes,
            languageCode: preferredLanguageCode
        ) ?? ""
    }

    private func relativeTimestamp(for date: Date, relativeTo now: Date) -> String {
        Self.relativeDateFormatter.locale = locale
        return Self.relativeDateFormatter.localizedString(for: min(date, now), relativeTo: now)
    }
}

// MARK: - Top-Trailing Porcelain Sticky Status Pills (About Page)

struct TurnaAboutStickyPills: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isActionHovered = false

    private var checker: UpdateChecker { TurnaUpdates.checker }
    private var updater: AppUpdater { TurnaUpdates.updater }

    private var installedVersionText: String {
        if let version = checker.currentVersion {
            return version.releaseVersionString
        }
        return TurnaUpdates.bundleReleaseVersionString()
    }

    var body: some View {
        HStack(spacing: 8) {
            identityPill
            updateStatusPill
        }
    }

    private var identityPill: some View {
        HStack(spacing: 6) {
            if let appIcon = NSApplication.shared.applicationIconImage {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
            }

            Text(verbatim: "v\(installedVersionText)")
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(TurnaDesignPalette.inkPrimary)
                .lineLimit(1)
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .frame(height: TurnaDesignMetrics.standardPillHeight)
        .background(Capsule().fill(TurnaDesignPalette.pillRailFill))
        .overlay(
            Capsule()
                .strokeBorder(TurnaDesignPalette.pillRailBorder, lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "Turna \(installedVersionText)"))
    }

    @ViewBuilder
    private var updateStatusPill: some View {
        if checker.state == .checking {
            progressStatusPill(String(localized: "Checking…"))
        } else {
            switch updater.phase {
            case .downloading(let fraction):
                let clamped = min(max(fraction, 0), 1)
                let pct = Int((clamped * 100.0).rounded())
                progressStatusPill(String(localized: "Downloading update… \(pct)%"))

            case .verifying, .installing:
                progressStatusPill(updater.phase.localizedStatusText ?? "")

            case .ready(let ready):
                interactiveActionPill(
                    title: String(localized: "Restart now"),
                    help: String(localized: "Installs Turna \(ready.version.releaseVersionString) and relaunches"),
                    action: { TurnaUpdates.installUpdateNow() }
                )

            case .failed(let error):
                if case .available(let update) = checker.state {
                    let detail = error.localizedMessage.trimmingCharacters(in: .whitespacesAndNewlines)
                    interactiveActionPill(
                        title: String(localized: "Update"),
                        help: detail.isEmpty
                            ? String(localized: "Downloads Turna \(update.version.releaseVersionString)")
                            : detail,
                        action: { TurnaUpdates.prepareAvailableUpdate() }
                    )
                } else {
                    checkerStatusPill
                }

            case .idle:
                checkerStatusPill
            }
        }
    }

    @ViewBuilder
    private var checkerStatusPill: some View {
        switch checker.state {
        case .available(let update):
            interactiveActionPill(
                title: String(localized: "Update"),
                help: String(localized: "Downloads Turna \(update.version.releaseVersionString)"),
                action: { TurnaUpdates.prepareAvailableUpdate() }
            )

        case .checking:
            progressStatusPill(String(localized: "Checking…"))

        case .upToDate:
            passiveStatusPill(
                symbol: "checkmark.seal.fill",
                symbolColor: TurnaDesignPalette.semanticOK,
                title: String(localized: "No update found"),
                help: String(localized: "No newer version was found for Turna \(installedVersionText).")
            )

        case .failed(let error):
            let detail = error.localizedMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            passiveStatusPill(
                symbol: "exclamationmark.triangle.fill",
                symbolColor: TurnaDesignPalette.warningAmber,
                title: String(localized: "Check failed"),
                help: detail.isEmpty ? String(localized: "The last update check failed.") : detail
            )

        case .pendingDigest:
            passiveStatusPill(
                symbol: "exclamationmark.triangle.fill",
                symbolColor: TurnaDesignPalette.warningAmber,
                title: String(localized: "Check failed"),
                help: checker.state.localizedStatusText
            )

        case .idle:
            passiveStatusPill(
                symbol: "clock",
                symbolColor: TurnaDesignPalette.inkTertiary,
                title: String(localized: "Not checked yet"),
                help: String(localized: "No update check has completed yet.")
            )

        case .unsupported:
            passiveStatusPill(
                symbol: "clock",
                symbolColor: TurnaDesignPalette.inkTertiary,
                title: String(localized: "Not checked yet"),
                help: checker.state.localizedStatusText
            )
        }
    }

    private func progressStatusPill(_ text: String) -> some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.mini)
                .tint(TurnaDesignPalette.primaryActionFill)

            Text(verbatim: text)
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(TurnaDesignPalette.inkSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: TurnaDesignMetrics.standardPillHeight)
        .background(Capsule().fill(TurnaDesignPalette.pillRailFill))
        .overlay(
            Capsule()
                .strokeBorder(TurnaDesignPalette.pillRailBorder, lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
    }

    private func interactiveActionPill(
        title: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(TurnaDesignPalette.primaryActionFill)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TurnaDesignPalette.primaryActionFill)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(height: TurnaDesignMetrics.standardPillHeight)
            .background(
                ZStack {
                    Capsule().fill(TurnaDesignPalette.pillRailFill)
                    Capsule().fill(TurnaDesignPalette.primaryActionFill.opacity(isActionHovered ? 0.18 : 0.12))
                }
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        TurnaDesignPalette.primaryActionFill.opacity(isActionHovered ? 0.34 : 0.24),
                        lineWidth: 0.5
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .help(help)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isActionHovered)
        .onHover { isActionHovered = $0 }
    }

    private func passiveStatusPill(
        symbol: String,
        symbolColor: Color,
        title: String,
        help: String
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(symbolColor)
                .accessibilityHidden(true)

            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(TurnaDesignPalette.inkPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: TurnaDesignMetrics.standardPillHeight)
        .background(Capsule().fill(TurnaDesignPalette.pillRailFill))
        .overlay(
            Capsule()
                .strokeBorder(TurnaDesignPalette.pillRailBorder, lineWidth: 0.5)
        )
        .help(help)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Structured Release Notes Digest Renderer

private struct TurnaReleaseNotesDigestView: View {
    let digest: ReleaseNotesDigest

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(digest.sections) { section in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(dotColor(for: section.category))
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)

                        Text(categoryTitle(for: section.category))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(TurnaDesignPalette.inkPrimary)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(section.bullets.enumerated()), id: \.offset) { _, bullet in
                            HStack(alignment: .top, spacing: 7) {
                                Circle()
                                    .fill(TurnaDesignPalette.inkTertiary)
                                    .frame(width: 3.5, height: 3.5)
                                    .padding(.top, 6)
                                    .accessibilityHidden(true)

                                Text(verbatim: bullet)
                                    .font(.system(size: 12))
                                    .foregroundStyle(TurnaDesignPalette.inkSecondary)
                                    .lineSpacing(2.5)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(.leading, 2)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dotColor(for category: ReleaseNoteCategory) -> Color {
        switch category {
        case .newFeatures:
            return TurnaDesignPalette.primaryActionFill
        case .refinements:
            return TurnaDesignPalette.inkSecondary
        case .bugFixes:
            return TurnaDesignPalette.semanticOK
        }
    }

    private func categoryTitle(for category: ReleaseNoteCategory) -> String {
        switch category {
        case .newFeatures:
            return String(localized: "New features")
        case .refinements:
            return String(localized: "Refinements")
        case .bugFixes:
            return String(localized: "Bug fixes")
        }
    }
}
