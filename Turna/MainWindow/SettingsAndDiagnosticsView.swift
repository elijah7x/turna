import AppKit
import AppUpdateKit
import SwiftUI
import TurnaCore
import UniformTypeIdentifiers

struct SettingsAndDiagnosticsView: View {
    @Bindable var viewModel: MainWindowViewModel
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var checker: UpdateChecker { TurnaUpdates.checker }
    private var updater: AppUpdater { TurnaUpdates.updater }

    @State private var isWhatsNewExpanded = false
    @State private var showOAuthClientSetup = false
    @State private var isExportingDiagnostics = false
    @State private var isClearingLogs = false
    @State private var isConfirmingClearLogs = false
    @State private var diagnosticsFeedback: (severity: TurnaBannerSeverity, text: String)?
    @State private var exportTask: Task<Void, Never>?
    @State private var clearLogsTask: Task<Void, Never>?
    @State private var activeSavePanel: NSSavePanel?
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
            case .data:
                dataAndAboutSection
            }
        }
        .sheet(isPresented: $showOAuthClientSetup) {
            AntigravityOAuthClientSetupSheet(
                initialChannel: .enterprise,
                viewModel: viewModel
            )
        }
        .onDisappear {
            activeSavePanel?.cancel(nil)
            activeSavePanel = nil
            exportTask?.cancel()
            exportTask = nil
            clearLogsTask?.cancel()
            clearLogsTask = nil
            isConfirmingClearLogs = false
        }
    }

    // MARK: - 1. General (.general)

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 12) {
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
                    String(localized: "Menu Bar Usage Display"),
                    subtitle: String(localized: "Follows the provider currently focused in the menu bar."),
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
                    String(localized: "Global Auto-Switch"),
                    subtitle: String(
                        localized: "Temporarily pauses automatic switching across all providers while keeping individual provider rules intact."
                    ),
                    showTopDivider: true
                ) {
                    Toggle(
                        String(localized: "Global Auto-Switch"),
                        isOn: Binding(
                            get: { viewModel.snapshot.globalAutoSwitchEnabled },
                            set: { viewModel.setGlobalAutoSwitchEnabled($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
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
        let isPolicyActive = currentPolicy.isEnabled && viewModel.snapshot.globalAutoSwitchEnabled
        let dependentRowOpacity: Double = isPolicyActive ? 1.0 : (currentPolicy.isEnabled ? 0.6 : 0.45)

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

            if !viewModel.snapshot.globalAutoSwitchEnabled {
                TurnaCalmBanner(
                    severity: .neutral,
                    text: String(localized: "Global Auto-Switch is currently paused in General settings.")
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
                sectionTitle(String(localized: "OAuth Access"))

                TurnaSettingsTray {
                    TurnaSettingsRow(
                        String(localized: "Antigravity Browser OAuth Client (Optional)"),
                        subtitle: antigravityOAuthStatusSubtitle,
                        showTopDivider: false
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

    // MARK: - 4. Data & About (.data)

    private var dataAndAboutSection: some View {
        VStack(alignment: .leading, spacing: TurnaDesignMetrics.sectionSpacing) {
            if let notice = updater.justUpdated {
                justUpdatedSummaryCard(notice: notice)
            }

            aboutAndUpdatesTraySection

            localDataAndDiagnosticsTraySection
        }
        .task {
            await viewModel.refreshLogDiskSize()
        }
    }

    // MARK: 4.1 Just-Updated Summary Card

    private func justUpdatedSummaryCard(notice: UpdateNotice) -> some View {
        let summaryBullets = bannerSummaryBullets(for: notice)

        return TurnaSettingsTray {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(TurnaDesignPalette.primaryActionFill.opacity(0.12))
                    Image(systemName: "sparkles")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(TurnaDesignPalette.primaryActionFill)
                }
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "Updated to v\(notice.version)"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(TurnaDesignPalette.inkPrimary)

                    if !summaryBullets.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(summaryBullets.enumerated()), id: \.offset) { _, bullet in
                                HStack(alignment: .top, spacing: 6) {
                                    Circle()
                                        .fill(TurnaDesignPalette.inkTertiary)
                                        .frame(width: 3.5, height: 3.5)
                                        .padding(.top, 5.5)
                                        .accessibilityHidden(true)

                                    Text(verbatim: bullet)
                                        .font(.system(size: 12))
                                        .foregroundStyle(TurnaDesignPalette.inkSecondary)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                TurnaPillButton(
                    String(localized: "Dismiss"),
                    size: .compact,
                    prominence: .secondary,
                    action: {
                        if reduceMotion {
                            updater.dismissJustUpdated()
                        } else {
                            withAnimation(.easeOut(duration: 0.16)) {
                                updater.dismissJustUpdated()
                            }
                        }
                    }
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    // MARK: 4.2 Unified About & Updates Card

    private var aboutAndUpdatesTraySection: some View {
        let digest = installedNotesDigest
        let hasWhatsNew = !digest.isEmpty
        // Observe checker.channel and local tick so SwiftUI updates when channel switches.
        let _ = checker.channel
        let _ = channelRefreshTick
        let activeChannel = TurnaUpdates.selectedChannel

        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle(String(localized: "About & Updates"))

            TurnaSettingsTray {
                HStack(spacing: 12) {
                    if let appIcon = NSApplication.shared.applicationIconImage {
                        Image(nsImage: appIcon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 36, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .accessibilityHidden(true)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(verbatim: "Turna")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(TurnaDesignPalette.inkPrimary)

                            if let channel = runningPrereleaseChannel {
                                prereleaseChannelBadge(channel)
                            }
                        }

                        Text(verbatim: versionDisplayString)
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(TurnaDesignPalette.inkTertiary)
                    }

                    Spacer(minLength: 12)

                    TurnaPillButton(
                        String(localized: "GitHub Releases"),
                        size: .standard,
                        prominence: .secondary,
                        action: { NSWorkspace.shared.open(TurnaUpdates.releasesURL) }
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(minHeight: TurnaDesignMetrics.minRowHeight)

                if hasWhatsNew {
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            if reduceMotion {
                                isWhatsNewExpanded.toggle()
                            } else {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    isWhatsNewExpanded.toggle()
                                }
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Text(String(localized: "What's New"))
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(TurnaDesignPalette.inkPrimary)

                                Spacer(minLength: 12)

                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(TurnaDesignPalette.inkTertiary)
                                    .rotationEffect(.degrees(isWhatsNewExpanded ? 90 : 0))
                                    .animation(
                                        reduceMotion ? nil : .easeInOut(duration: 0.16),
                                        value: isWhatsNewExpanded
                                    )
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .frame(maxWidth: .infinity, minHeight: TurnaDesignMetrics.minRowHeight, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if isWhatsNewExpanded {
                            TurnaReleaseNotesDigestView(digest: digest)
                                .padding(.horizontal, 16)
                                .padding(.top, 2)
                                .padding(.bottom, 14)
                        }
                    }
                    .overlay(alignment: .top) {
                        TurnaSettingsHairline()
                    }
                }

                updateStatusArea
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: TurnaDesignMetrics.minRowHeight, alignment: .leading)
                    .overlay(alignment: .top) {
                        TurnaSettingsHairline()
                    }

                TurnaSettingsRow(
                    String(localized: "Update Channel"),
                    subtitle: activeChannel.detail(runningVersion: checker.currentVersion),
                    showTopDivider: true
                ) {
                    TurnaSegmentedPicker(
                        String(localized: "Update Channel"),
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
                    String(localized: "Automatic Updates"),
                    showTopDivider: true
                ) {
                    Toggle(
                        String(localized: "Automatic Updates"),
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

    @ViewBuilder
    private var updateStatusArea: some View {
        switch updater.phase {
        case .installing:
            updateProgressRow(String(localized: "Installing update…"))
        case .verifying:
            updateProgressRow(String(localized: "Verifying update…"))
        case .downloading(let fraction):
            downloadingUpdateView(fraction: fraction)
        case .ready(let update):
            readyUpdateView(update: update)
        case .idle:
            checkerStatusView(updaterError: nil)
        case .failed(let error):
            checkerStatusView(updaterError: localizedUpdateError(error))
        }
    }

    private func updateProgressRow(_ title: String) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)

            Text(title)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(TurnaDesignPalette.inkPrimary)

            Spacer(minLength: 0)
        }
        .frame(minHeight: 28)
    }

    private func downloadingUpdateView(fraction: Double) -> some View {
        let clamped = min(max(fraction, 0), 1)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(String(localized: "Downloading update…"))
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(TurnaDesignPalette.inkPrimary)

                Spacer(minLength: 8)

                Text(verbatim: "\(Int((clamped * 100.0).rounded()))%")
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(TurnaDesignPalette.inkTertiary)
            }

            ProgressView(value: clamped)
                .progressViewStyle(.linear)
        }
    }

    private func readyUpdateView(update: AvailableUpdate) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Version \(update.version.releaseVersionString) is ready to install"))
                        .font(.system(size: 13.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(TurnaDesignPalette.inkPrimary)

                    if update.feed.size > 0 {
                        Text(verbatim: Self.formattedByteCount(update.feed.size))
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(TurnaDesignPalette.inkTertiary)
                    }
                }

                Spacer(minLength: 12)

                TurnaPillButton(
                    String(localized: "Restart to Update"),
                    size: .standard,
                    prominence: .primary,
                    action: { TurnaUpdates.installUpdateNow() }
                )
            }

            releaseNotesPreview(for: update.feed.notes)
        }
    }

    @ViewBuilder
    private func checkerStatusView(updaterError: String?) -> some View {
        switch checker.state {
        case .unsupported:
            Text(String(localized: "Updates require a Developer ID signed Release build."))
                .font(.system(size: 12.5))
                .foregroundStyle(TurnaDesignPalette.inkTertiary)
                .frame(minHeight: 28, alignment: .leading)

        case .checking:
            updateProgressRow(String(localized: "Checking for updates…"))

        case .available(let update):
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "Version \(update.version.releaseVersionString) is available"))
                            .font(.system(size: 13.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TurnaDesignPalette.inkPrimary)

                        if update.feed.size > 0 {
                            Text(verbatim: Self.formattedByteCount(update.feed.size))
                                .font(.system(size: 11.5))
                                .monospacedDigit()
                                .foregroundStyle(TurnaDesignPalette.inkTertiary)
                        }
                    }

                    Spacer(minLength: 12)

                    HStack(spacing: 8) {
                        TurnaPillButton(
                            String(localized: "Check Again"),
                            size: .standard,
                            prominence: .secondary,
                            action: {
                                Task {
                                    await checker.checkNow()
                                }
                            }
                        )

                        TurnaPillButton(
                            updaterError != nil
                                ? String(localized: "Retry Download")
                                : String(localized: "Download Update"),
                            size: .standard,
                            prominence: .primary,
                            action: { TurnaUpdates.prepareAvailableUpdate() }
                        )
                    }
                }

                if let updaterError {
                    updateWarningBlock(updaterError, includeOpenReleases: true)
                }

                releaseNotesPreview(for: update.feed.notes)
            }

        case .upToDate:
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 7) {
                            Circle()
                                .fill(TurnaDesignPalette.semanticOK)
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)

                            Text(String(localized: "Turna is up to date"))
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(TurnaDesignPalette.inkPrimary)
                        }

                        lastCheckedCaption
                    }

                    Spacer(minLength: 12)

                    TurnaPillButton(
                        String(localized: "Check for Updates"),
                        size: .standard,
                        prominence: .secondary,
                        action: {
                            Task {
                                await checker.checkNow()
                            }
                        }
                    )
                }

                if let updaterError {
                    updateWarningBlock(updaterError, includeOpenReleases: true)
                }
            }

        case .pendingDigest:
            VStack(alignment: .leading, spacing: 10) {
                updateWarningBlock(
                    String(localized: "A new release is still being finalized. Try again in a moment."),
                    includeOpenReleases: false
                )

                HStack(spacing: 8) {
                    TurnaPillButton(
                        String(localized: "Try Again"),
                        size: .standard,
                        prominence: .secondary,
                        action: {
                            Task {
                                await checker.checkNow()
                            }
                        }
                    )

                    TurnaPillButton(
                        String(localized: "Open Releases"),
                        size: .standard,
                        prominence: .secondary,
                        action: { NSWorkspace.shared.open(TurnaUpdates.releasesURL) }
                    )
                }
            }

        case .failed(let error):
            VStack(alignment: .leading, spacing: 10) {
                updateWarningBlock(localizedUpdateError(error), includeOpenReleases: false)

                HStack(spacing: 8) {
                    TurnaPillButton(
                        String(localized: "Try Again"),
                        size: .standard,
                        prominence: .secondary,
                        action: {
                            Task {
                                await checker.checkNow()
                            }
                        }
                    )

                    TurnaPillButton(
                        String(localized: "Open Releases"),
                        size: .standard,
                        prominence: .secondary,
                        action: { NSWorkspace.shared.open(TurnaUpdates.releasesURL) }
                    )
                }
            }

        case .idle:
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "Check for newer versions of Turna."))
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(TurnaDesignPalette.inkPrimary)

                        lastCheckedCaption
                    }

                    Spacer(minLength: 12)

                    TurnaPillButton(
                        String(localized: "Check for Updates"),
                        size: .standard,
                        prominence: .secondary,
                        action: {
                            Task {
                                await checker.checkNow()
                            }
                        }
                    )
                }

                if let updaterError {
                    updateWarningBlock(updaterError, includeOpenReleases: true)
                }
            }
        }
    }

    private func updateWarningBlock(_ message: String, includeOpenReleases: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .padding(.top, 2)
                    .accessibilityHidden(true)

                Text(verbatim: message)
                    .font(.system(size: 12, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)
            }
            .foregroundStyle(TurnaDesignPalette.warningAmber)

            if includeOpenReleases {
                TurnaPillButton(
                    String(localized: "Open Releases"),
                    size: .compact,
                    prominence: .secondary,
                    action: { NSWorkspace.shared.open(TurnaUpdates.releasesURL) }
                )
            }
        }
    }

    @ViewBuilder
    private var lastCheckedCaption: some View {
        if let lastCheckedAt = checker.lastCheckedAt {
            TimelineView(.everyMinute) { context in
                Group {
                    if context.date.timeIntervalSince(lastCheckedAt) < 60 {
                        Text(String(localized: "Last checked just now"))
                    } else {
                        Text(String(localized: "Last checked \(relativeTimestamp(for: lastCheckedAt, relativeTo: context.date))"))
                    }
                }
                .font(.system(size: 11.5))
                .monospacedDigit()
                .foregroundStyle(TurnaDesignPalette.inkTertiary)
            }
        }
    }

    @ViewBuilder
    private func releaseNotesPreview(for rawNotes: String) -> some View {
        let selected = ReleaseNotesDigest.selectedNotes(rawNotes, languageCode: preferredLanguageCode)
        let digest = ReleaseNotesDigest.parse(selected)
        let trimmedFallback = selected?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if !digest.isEmpty {
            TurnaReleaseNotesDigestView(digest: digest)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(TurnaDesignPalette.podFill)
                )
        } else if !trimmedFallback.isEmpty {
            Text(verbatim: trimmedFallback)
                .font(.system(size: 12))
                .foregroundStyle(TurnaDesignPalette.inkSecondary)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(TurnaDesignPalette.podFill)
                )
        }
    }

    // MARK: 4.3 Local Data & Diagnostics Tray

    private var localDataAndDiagnosticsTraySection: some View {
        let formattedBytes = Self.formattedByteCount(Int64(max(0, viewModel.diagnosticLogDiskBytes)))

        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle(String(localized: "Local Data & Diagnostics"))

            VStack(alignment: .leading, spacing: 10) {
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
                        String(localized: "Export Redacted Diagnostics"),
                        subtitle: String(localized: "Saves bounded local logs with tokens, secrets, email addresses, and personal paths removed."),
                        showTopDivider: true
                    ) {
                        TurnaPillButton(
                            isExportingDiagnostics
                                ? String(localized: "Exporting…")
                                : String(localized: "Export…"),
                            size: .standard,
                            prominence: .secondary,
                            isDisabled: isExportingDiagnostics,
                            action: { exportRedactedDiagnostics() }
                        )
                    }

                    TurnaSettingsRow(
                        String(localized: "Local Diagnostic Logs"),
                        subtitle: String(
                            localized: "Automatically caps log size and redacts tokens, emails, and personal paths · \(formattedBytes)"
                        ),
                        showTopDivider: true
                    ) {
                        HStack(spacing: 8) {
                            if isConfirmingClearLogs {
                                TurnaPillButton(
                                    String(localized: "Cancel"),
                                    size: .standard,
                                    prominence: .secondary,
                                    isDisabled: isClearingLogs,
                                    action: { isConfirmingClearLogs = false }
                                )

                                HoverDangerPillButton(
                                    isClearingLogs
                                        ? String(localized: "Clearing…")
                                        : String(localized: "Confirm Clear"),
                                    size: .standard,
                                    isDisabled: isClearingLogs,
                                    action: { clearLogs() }
                                )
                            } else {
                                TurnaPillButton(
                                    String(localized: "Show in Finder"),
                                    size: .standard,
                                    prominence: .secondary,
                                    action: { viewModel.revealLogsInFinder() }
                                )

                                HoverDangerPillButton(
                                    isClearingLogs
                                        ? String(localized: "Clearing…")
                                        : String(localized: "Clear Logs"),
                                    size: .standard,
                                    isDisabled: isClearingLogs,
                                    action: { isConfirmingClearLogs = true }
                                )
                            }
                        }
                    }
                }

                if let diagnosticsFeedback {
                    TurnaCalmBanner(
                        severity: diagnosticsFeedback.severity,
                        text: diagnosticsFeedback.text,
                        actionTitle: String(localized: "Dismiss"),
                        onAction: { self.diagnosticsFeedback = nil }
                    )
                }
            }
        }
    }

    // MARK: - Helpers

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(TurnaDesignPalette.inkSecondary)
            .padding(.leading, 2)
    }

    private var preferredLanguageCode: String {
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

    private var versionDisplayString: String {
        if let version = checker.currentVersion {
            return "v\(version.releaseVersionString) (\(version.build))"
        }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "v\(installedVersionText) (\(build))"
    }

    private var runningPrereleaseChannel: UpdateChannel? {
        guard let channel = checker.currentVersion?.channel, channel != .stable else {
            return nil
        }
        return channel
    }

    private var isUpdaterBusy: Bool {
        switch updater.phase {
        case .downloading, .verifying, .installing:
            return true
        case .idle, .ready, .failed:
            return false
        }
    }

    private var storedInstalledNotes: String? {
        if let stored = updater.installedReleaseNotes,
           ReleaseNotesDigest.matchesInstalledVersion(
               stored.version,
               installed: checker.currentVersion,
               fallbackVersionText: installedVersionText
           ),
           !stored.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return stored.notes
        }
        if let notice = updater.justUpdated,
           ReleaseNotesDigest.matchesInstalledVersion(
               notice.version,
               installed: checker.currentVersion,
               fallbackVersionText: installedVersionText
           ),
           !notice.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return notice.notes
        }
        return nil
    }

    private var installedNotesDigest: ReleaseNotesDigest {
        let resolved = ReleaseNotesDigest.resolvedNotes(
            remoteNotes: storedInstalledNotes,
            bundledChangelog: TurnaUpdates.bundledChangelogText(),
            versionText: installedVersionText,
            languageCode: preferredLanguageCode
        )
        return ReleaseNotesDigest.parse(resolved)
    }

    private func bannerSummaryBullets(for notice: UpdateNotice) -> [String] {
        let resolved = ReleaseNotesDigest.resolvedNotes(
            remoteNotes: notice.notes,
            bundledChangelog: TurnaUpdates.bundledChangelogText(),
            versionText: notice.version,
            languageCode: preferredLanguageCode
        )
        let digest = ReleaseNotesDigest.parse(resolved)
        if !digest.isEmpty {
            return Array(digest.sections.flatMap(\.bullets).prefix(2))
        }
        if let firstLine = resolved?
            .split(separator: "\n")
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty })
        {
            return [firstLine]
        }
        return []
    }

    private func relativeTimestamp(for date: Date, relativeTo now: Date) -> String {
        Self.relativeDateFormatter.locale = locale
        return Self.relativeDateFormatter.localizedString(for: min(date, now), relativeTo: now)
    }

    private static func formattedByteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func localizedUpdateError(_ error: UpdateError) -> String {
        switch error {
        case .unsupportedEnvironment:
            return String(localized: "Updates are only supported in Developer ID signed builds.")
        case .missingBundleVersion:
            return String(localized: "Could not determine the installed version of Turna.")
        case .invalidResponse:
            return String(localized: "Could not check for updates.")
        case .httpStatus(let code):
            return String(localized: "Update check failed (HTTP \(code)).")
        case .decodingFailed:
            return String(localized: "Could not read update information.")
        case .networkFailure(let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? String(localized: "Could not check for updates.") : trimmed
        case .pendingDigest:
            return String(localized: "A new release is still being finalized. Try again in a moment.")
        case .allSourcesFailed(let errors):
            return errors.first.map(localizedUpdateError) ?? String(localized: "Could not check for updates.")
        case .cancelled:
            return String(localized: "Update cancelled.")
        case .disallowedDownloadURL:
            return String(localized: "The update download URL is not trusted.")
        case .disallowedRedirect:
            return String(localized: "The update download redirected to an untrusted host.")
        case .downloadFailed(let statusCode):
            if let statusCode {
                return String(localized: "Update download failed (HTTP \(statusCode)).")
            }
            return String(localized: "Update download failed.")
        case .allDownloadMirrorsFailed(let errors):
            return errors.last.map(localizedUpdateError) ?? String(localized: "Update download failed.")
        case .fileSizeMismatch:
            return String(localized: "The downloaded update size did not match.")
        case .checksumMismatch:
            return String(localized: "The downloaded update failed its checksum check.")
        case .diskImageAttachFailed:
            return String(localized: "The downloaded disk image could not be opened.")
        case .missingAppBundleInDiskImage:
            return String(localized: "The disk image does not contain Turna.app.")
        case .extractionFailed:
            return String(localized: "The update could not be copied.")
        case .verificationTimedOut:
            return String(localized: "An update verification step timed out.")
        case .unsignedBundle:
            return String(localized: "The downloaded app is not signed.")
        case .invalidSigningRequirement:
            return String(localized: "Could not build the update code-signing requirement.")
        case .invalidCodeSignature:
            return String(localized: "The downloaded app signature is not valid for Turna.")
        case .gatekeeperRejected:
            return String(localized: "Gatekeeper did not accept the downloaded update.")
        case .bundleIdentifierMismatch:
            return String(localized: "The downloaded app bundle identifier did not match Turna.")
        case .bundleVersionMismatch:
            return String(localized: "The downloaded app version did not match the update feed.")
        case .destinationNotWritable(let path):
            let url = URL(fileURLWithPath: path).standardizedFileURL
            if url.path == "/Applications" || url.deletingLastPathComponent().path == "/Applications" {
                return String(
                    localized: "Turna lacks permission to write to /Applications. Update manually from the download page."
                )
            }
            return String(
                localized: "Turna cannot update itself in this folder. Move it to Applications or update manually."
            )
        case .stagingFailed:
            return String(localized: "Could not prepare the update for installation.")
        case .backupFailed:
            return String(localized: "Could not back up the current Turna app before updating.")
        case .swapFailed:
            return String(localized: "Could not replace the current Turna app with the update.")
        case .rollbackFailed:
            return String(
                localized: "Could not restore the previous Turna app after a failed update. Update manually from the download page."
            )
        case .relaunchTimedOut:
            return String(localized: "The update could not restart Turna.")
        case .installHelperFailed:
            return String(localized: "Could not start the update installer.")
        case .ioFailure(let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? String(localized: "Update failed due to a file system error.") : trimmed
        }
    }

    private func exportRedactedDiagnostics() {
        guard !isExportingDiagnostics else { return }
        isExportingDiagnostics = true
        diagnosticsFeedback = nil

        exportTask?.cancel()
        exportTask = Task { @MainActor in
            defer {
                isExportingDiagnostics = false
                exportTask = nil
            }

            let diagnosticsText = await viewModel.exportRedactedDiagnostics()
            guard !Task.isCancelled else { return }

            let panel = NSSavePanel()
            panel.title = String(localized: "Export Redacted Diagnostics")
            panel.nameFieldStringValue = "turna-diagnostics.txt"
            panel.allowedContentTypes = [.plainText]
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            activeSavePanel?.cancel(nil)
            activeSavePanel = panel
            defer {
                if activeSavePanel === panel {
                    activeSavePanel = nil
                }
            }

            let response = await panel.begin()
            guard !Task.isCancelled, response == .OK, let destinationURL = panel.url else {
                return
            }

            let payload = Data(diagnosticsText.utf8)
            do {
                try await Task.detached(priority: .userInitiated) {
                    try payload.write(to: destinationURL, options: [.atomic])
                }.value
                guard !Task.isCancelled else { return }
                diagnosticsFeedback = (
                    severity: .neutral,
                    text: String(localized: "Diagnostics saved to \(destinationURL.lastPathComponent).")
                )
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                diagnosticsFeedback = (
                    severity: .critical,
                    text: MainWindowViewModel.cleanUserError(error)
                )
            }
        }
    }

    private func clearLogs() {
        guard !isClearingLogs else { return }
        isClearingLogs = true
        diagnosticsFeedback = nil

        clearLogsTask?.cancel()
        clearLogsTask = Task { @MainActor in
            defer {
                isClearingLogs = false
                isConfirmingClearLogs = false
                clearLogsTask = nil
            }

            await viewModel.clearDiagnosticLogs()
            guard !Task.isCancelled else { return }

            diagnosticsFeedback = (
                severity: .neutral,
                text: String(localized: "Local diagnostic logs cleared.")
            )
        }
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
