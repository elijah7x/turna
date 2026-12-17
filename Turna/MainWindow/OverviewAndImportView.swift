import SwiftUI
import TurnaCore

struct OverviewAndImportView: View {
    @Bindable var viewModel: MainWindowViewModel
    @State private var pendingRemovalAccount: AccountProfile?

    private var hidesEmptyProviderGroups: Bool {
        viewModel.shouldShowImportWizard && viewModel.snapshot.accounts.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            overviewHeader

            if viewModel.shouldShowImportWizard {
                ReadOnlyImportWizardCard(viewModel: viewModel)
                    .task {
                        viewModel.scanImportCandidatesIfNeeded()
                    }
                    .padding(.bottom, hidesEmptyProviderGroups ? 0 : 10)
            }

            if !hidesEmptyProviderGroups {
                VStack(alignment: .leading, spacing: TurnaDesignMetrics.sectionSpacing) {
                    ForEach(ProviderID.allCases, id: \.self) { provider in
                        OverviewProviderGroupView(
                            provider: provider,
                            viewModel: viewModel,
                            onRequestRemove: { account in
                                pendingRemovalAccount = account
                            }
                        )
                    }
                }
            }
        }
        .alert(
            String(localized: "Remove Account?"),
            isPresented: Binding(
                get: { pendingRemovalAccount != nil },
                set: { if !$0 { pendingRemovalAccount = nil } }
            ),
            presenting: pendingRemovalAccount
        ) { account in
            Button(String(localized: "Remove"), role: .destructive) {
                viewModel.removeAccount(id: account.id)
                pendingRemovalAccount = nil
            }
            Button(String(localized: "Cancel"), role: .cancel) {
                pendingRemovalAccount = nil
            }
        } message: { account in
            Text(
                String(
                    localized: "Remove \"\(account.label)\" from Turna? Original CLI or external tool files are not deleted."
                )
            )
        }
    }

    // MARK: - Calm Top Status Bar (No Redundant "All" H1)

    private var autoSwitchStatus: OverviewAutoSwitchStatus {
        let now = Date()
        let anyProviderPolicyEnabled = ProviderID.allCases.contains { provider in
            viewModel.snapshot.policy(for: provider).isEnabled
        }
        guard anyProviderPolicyEnabled else {
            return .paused
        }
        let hasEligibleAutoSwitchPair = ProviderID.allCases.contains { provider in
            viewModel.snapshot.policy(for: provider).isEnabled
                && viewModel.snapshot.enabledAccounts(for: provider)
                    .filter { !$0.isQuarantined(at: now) }
                    .count >= 2
        }
        return hasEligibleAutoSwitchPair ? .active : .needsMoreAccounts
    }

    private var overviewHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            OverviewAutoSwitchStatusButton(
                status: autoSwitchStatus,
                action: { viewModel.openSettings(tab: .policy) }
            )

            WindowDragArea()
                .frame(minWidth: 12, maxWidth: .infinity, minHeight: 32, maxHeight: 32)

            HStack(alignment: .center, spacing: 10) {
                TimelineView(.everyMinute) { context in
                    Text(syncStatusText(now: context.date))
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(
                            viewModel.snapshot.isNetworkOnline
                                ? TurnaDesignPalette.inkTertiary
                                : TurnaDesignPalette.warningAmber
                        )
                        .lineLimit(1)
                }

                TurnaCircularIconButton(
                    systemImage: "arrow.clockwise",
                    helpText: String(localized: "Refresh quota now"),
                    size: .standard,
                    isLoading: viewModel.snapshot.isRefreshing,
                    isDisabled: !viewModel.snapshot.isNetworkOnline,
                    action: { viewModel.refreshAll() }
                )
            }
        }
        .frame(minHeight: 32)
    }

    private func syncStatusText(now: Date) -> String {
        TurnaMainWindowFormat.syncFreshnessText(
            isNetworkOnline: viewModel.snapshot.isNetworkOnline,
            isRefreshing: viewModel.snapshot.isRefreshing,
            latestFetch: viewModel.snapshot.snapshots.values.map(\.fetchedAt).max(),
            now: now
        )
    }
}

private enum OverviewAutoSwitchStatus: Equatable {
    case active
    case needsMoreAccounts
    case paused

    var isActiveGreen: Bool {
        self == .active
    }

    var titleText: String {
        switch self {
        case .active:
            return String(localized: "Auto-switch active · Local direct, zero proxy")
        case .needsMoreAccounts:
            return String(localized: "Add 2+ accounts to auto-switch · Local direct, zero proxy")
        case .paused:
            return String(localized: "Auto-switch paused · Local direct, zero proxy")
        }
    }
}

private struct OverviewAutoSwitchStatusButton: View {
    let status: OverviewAutoSwitchStatus
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Circle()
                    .fill(status.isActiveGreen ? TurnaDesignPalette.semanticOK : TurnaDesignPalette.inkQuaternary)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)

                Text(status.titleText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isHovered ? TurnaDesignPalette.inkPrimary : TurnaDesignPalette.inkSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .frame(height: TurnaDesignMetrics.standardPillHeight)
            .background(
                Capsule()
                    .fill(isHovered ? TurnaDesignPalette.subtlePillHoverFill : TurnaDesignPalette.trayFill)
            )
            .overlay(
                Capsule()
                    .strokeBorder(TurnaDesignPalette.trayHairline, lineWidth: 0.5)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(String(localized: "Open Switching Policy"))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Provider Group Section (All Overview)

private struct OverviewProviderGroupView: View {
    let provider: ProviderID
    @Bindable var viewModel: MainWindowViewModel
    let onRequestRemove: (AccountProfile) -> Void

    private var accounts: [AccountProfile] {
        viewModel.accounts(for: provider)
    }

    private var activeAccountID: AccountID? {
        viewModel.snapshot.activeAccountIDs[provider]
    }

    private var orderedAccounts: [AccountProfile] {
        let activeID = activeAccountID
        return accounts.enumerated().sorted { lhs, rhs in
            let lScore = sortBucket(for: lhs.element, activeID: activeID)
            let rScore = sortBucket(for: rhs.element, activeID: activeID)
            if lScore != rScore {
                return lScore < rScore
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private func sortBucket(for account: AccountProfile, activeID: AccountID?) -> Int {
        if account.id == activeID && account.isEnabled {
            return 0
        }
        if account.isEnabled {
            return 1
        }
        return 2
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 10) {
                HStack(spacing: 7) {
                    ProviderIconView(provider: provider, size: 15)

                    Text(provider.displayName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(TurnaDesignPalette.inkSecondary)

                    Text("\(accounts.count)")
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(TurnaDesignPalette.inkQuaternary)
                }

                Spacer(minLength: 10)

                OverviewManageLinkButton(
                    title: String(localized: "Manage"),
                    action: { viewModel.navigateToProvider(provider) }
                )
            }
            .padding(.leading, 2)
            .padding(.trailing, 0)

            groupStatusBanners

            if orderedAccounts.isEmpty {
                emptyStateCard
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(orderedAccounts, id: \.id) { account in
                        TurnaAccountCardView(
                            account: account,
                            quota: viewModel.quotaSnapshot(for: account.id),
                            accountError: viewModel.snapshot.accountErrors[account.id],
                            isActive: activeAccountID == account.id,
                            isSwitchingTarget: viewModel.snapshot.switchingStates[provider]?.targetAccountID == account.id,
                            isOverview: true,
                            isDropTarget: false,
                            canReorder: false,
                            onSwitch: {
                                viewModel.switchAccount(provider: provider, to: account.id)
                            },
                            onRename: { newLabel in
                                viewModel.renameAccount(id: account.id, label: newLabel)
                            },
                            onToggleEnabled: { enabled in
                                viewModel.setAccountEnabled(id: account.id, isEnabled: enabled)
                            },
                            onReauthorize: {
                                viewModel.beginReauthorizeAccount(account)
                            },
                            onRemove: {
                                onRequestRemove(account)
                            }
                        )
                    }
                }
            }
        }
    }

    private var emptyStateCard: some View {
        HStack(spacing: 12) {
            Text(String(localized: "No accounts added for \(provider.displayName)."))
                .font(.system(size: 13))
                .foregroundStyle(TurnaDesignPalette.inkTertiary)

            Spacer(minLength: 10)

            TurnaPillButton(
                String(localized: "Add Account"),
                systemImage: "plus",
                size: .compact,
                prominence: .secondary,
                action: {
                    viewModel.beginAddAccount(for: provider)
                }
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, minHeight: TurnaDesignMetrics.minRowHeight, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: TurnaDesignMetrics.trayCornerRadius, style: .continuous)
                .fill(TurnaDesignPalette.trayFill)
        )
    }

    @ViewBuilder
    private var groupStatusBanners: some View {
        if let rollback = viewModel.snapshot.rollbackNotices[provider] {
            TurnaCalmBanner(
                severity: .critical,
                text: TurnaFormatting.localizedRollbackMessage(from: rollback.message),
                actionTitle: String(localized: "Dismiss"),
                onAction: { viewModel.dismissRollbackNotice(for: provider) }
            )
        }

        if let splitBrainWarning = viewModel.snapshot.splitBrainWarnings[provider] {
            TurnaCalmBanner(
                severity: .warning,
                text: splitBrainWarning,
                actionTitle: String(localized: "Dismiss"),
                onAction: { viewModel.dismissSplitBrainWarning(for: provider) }
            )
        }

        if viewModel.snapshot.desktopRestartAdvisories.contains(provider) {
            TurnaCalmBanner(
                severity: .neutral,
                text: provider == .codex
                    ? String(localized: "Restart Codex desktop app when convenient so it picks up the newly active account.")
                    : String(localized: "Running agy sessions keep the previous account until restarted or reopened."),
                actionTitle: provider == .codex ? String(localized: "Restart Codex.app") : nil,
                onAction: provider == .codex ? { viewModel.restartCodexDesktop() } : nil,
                secondaryActionTitle: String(localized: "Dismiss"),
                onSecondaryAction: { viewModel.dismissDesktopRestartAdvisory(for: provider) }
            )
        }
    }
}

private struct OverviewManageLinkButton: View {
    let title: String
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)

                TurnaRoundedWedgeShape()
                    .fill(isHovered ? TurnaDesignPalette.inkPrimary : TurnaDesignPalette.inkTertiary.opacity(0.76))
                    .frame(width: 8, height: 9)
                    .offset(x: isHovered ? 2 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isHovered)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(isHovered ? TurnaDesignPalette.inkPrimary : TurnaDesignPalette.inkTertiary)
            .padding(.horizontal, 8)
            .frame(height: TurnaDesignMetrics.compactPillHeight)
            .background(
                Capsule()
                    .fill(isHovered ? TurnaDesignPalette.rowHoverFill : .clear)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Inline Non-Modal First-Run Read-Only Local Discovery Card

private struct ReadOnlyImportWizardCard: View {
    @Bindable var viewModel: MainWindowViewModel

    private var showsHeaderRescanButton: Bool {
        !viewModel.isScanningImportCandidates
            && !viewModel.isImportingCandidates
            && viewModel.lastImportSummary == nil
            && (viewModel.hasCompletedInteractiveImportScan || !viewModel.discoveredCandidates.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TurnaSectionHeader(
                title: String(localized: "Discover Local Accounts"),
                subtitle: String(localized: "Import existing Claude, Codex, and Antigravity CLI logins in read-only mode.")
            ) {
                if showsHeaderRescanButton {
                    TurnaPillButton(
                        String(localized: "Re-scan"),
                        size: .compact,
                        prominence: .secondary,
                        action: { viewModel.scanImportCandidates(allowInteractivePrompt: true) }
                    )
                }
            }

            TurnaSectionCard {
                VStack(alignment: .leading, spacing: 14) {
                    if let error = viewModel.importErrorMessage {
                        TurnaCalmBanner(severity: .critical, text: error)
                    }

                    if let summary = viewModel.lastImportSummary {
                        readOnlyAssuranceRow
                        importSummaryView(summary)
                        wizardSummaryActionBar
                    } else if viewModel.isScanningImportCandidates {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                            Text(String(localized: "Scanning local tools and CLI logins…"))
                                .font(.system(size: 13))
                                .foregroundStyle(TurnaDesignPalette.inkTertiary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                    } else if viewModel.discoveredCandidates.isEmpty {
                        emptyDiscoveryContent
                    } else {
                        readOnlyAssuranceRow
                        discoveredCandidatesList
                        wizardCandidatesActionBar
                    }
                }
            }
        }
    }

    private var readOnlyAssuranceRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(TurnaDesignPalette.inkTertiary)
                .accessibilityHidden(true)

            Text(
                String(
                    localized: "Read-only copy into Turna — original tool files and login states are never modified or deleted."
                )
            )
            .font(.system(size: 12.5))
            .foregroundStyle(TurnaDesignPalette.inkTertiary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var emptyDiscoveryContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !viewModel.hasCompletedInteractiveImportScan {
                HStack(spacing: 10) {
                    Image(systemName: "key.horizontal")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(TurnaDesignPalette.inkTertiary)
                        .accessibilityHidden(true)

                    Text(
                        String(
                            localized: "macOS may ask once for permission to read existing CLI Keychain items. Original files and logins are never modified."
                        )
                    )
                    .font(.system(size: 12.5))
                    .foregroundStyle(TurnaDesignPalette.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 10) {
                    TurnaPillButton(
                        String(localized: "Scan Keychain & Local Logins"),
                        systemImage: "magnifyingglass",
                        size: .standard,
                        prominence: .primary,
                        action: { viewModel.scanImportCandidates(allowInteractivePrompt: true) }
                    )

                    if !viewModel.snapshot.accounts.isEmpty {
                        TurnaPillButton(
                            String(localized: "Dismiss"),
                            size: .standard,
                            prominence: .secondary,
                            action: { viewModel.dismissImportWizard() }
                        )
                    }

                    Spacer(minLength: 8)
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    Text(
                        String(
                            localized: "No existing local CLI logins or compatible switcher accounts were found on this Mac."
                        )
                    )
                    .font(.system(size: 12.5))
                    .foregroundStyle(TurnaDesignPalette.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 8)

                    if !viewModel.snapshot.accounts.isEmpty {
                        TurnaPillButton(
                            String(localized: "Dismiss"),
                            size: .compact,
                            prominence: .secondary,
                            action: { viewModel.dismissImportWizard() }
                        )
                    }
                }
            }

            if viewModel.snapshot.accounts.isEmpty {
                Rectangle()
                    .fill(TurnaDesignPalette.trayHairline)
                    .frame(height: 0.5)

                HStack(alignment: .center, spacing: 8) {
                    Text(String(localized: "Or add an account:"))
                        .font(.system(size: 12))
                        .foregroundStyle(TurnaDesignPalette.inkTertiary)

                    TurnaPillButton(
                        String(localized: "Add Claude"),
                        systemImage: "plus",
                        size: .compact,
                        prominence: .secondary,
                        action: { viewModel.beginAddAccount(for: .claude) }
                    )

                    TurnaPillButton(
                        String(localized: "Add Codex"),
                        systemImage: "plus",
                        size: .compact,
                        prominence: .secondary,
                        action: { viewModel.beginAddAccount(for: .codex) }
                    )

                    TurnaPillButton(
                        String(localized: "Add Antigravity"),
                        systemImage: "plus",
                        size: .compact,
                        prominence: .secondary,
                        action: { viewModel.beginAddAccount(for: .antigravity) }
                    )

                    Spacer(minLength: 4)
                }
            }
        }
    }

    private var discoveredCandidatesList: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(ProviderID.allCases, id: \.self) { provider in
                let providerCandidates = viewModel.discoveredCandidates.filter {
                    $0.profile.provider == provider
                }
                if !providerCandidates.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 7) {
                            ProviderIconView(provider: provider, size: 15)
                            Text(provider.displayName)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(TurnaDesignPalette.inkSecondary)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(providerCandidates) { candidate in
                                ImportCandidateRow(
                                    candidate: candidate,
                                    isSelected: viewModel.selectedCandidateIDs.contains(candidate.id),
                                    isAlreadyManaged: viewModel.isExistingManagedAccount(candidate),
                                    onToggle: { viewModel.toggleCandidateSelection(candidate.id) }
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    private func importSummaryView(_ summary: LegacyImportSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TurnaRowContainer {
                HStack(spacing: 16) {
                    summaryMetric(
                        label: String(localized: "Imported"),
                        count: summary.importedCount
                    )
                    summaryMetric(
                        label: String(localized: "Updated"),
                        count: summary.updatedCount
                    )
                    summaryMetric(
                        label: String(localized: "Skipped"),
                        count: summary.skippedDuplicateCount
                    )
                    if summary.requiresAttentionCount > 0 {
                        summaryMetric(
                            label: String(localized: "Needs Attention"),
                            count: summary.requiresAttentionCount,
                            isWarning: true
                        )
                    }
                    Spacer(minLength: 8)
                }
            }

            if !summary.attentionItems.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(summary.attentionItems, id: \.self) { item in
                        Text("• \(item)")
                            .font(.system(size: 12))
                            .foregroundStyle(TurnaDesignPalette.warningAmber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func summaryMetric(label: String, count: Int, isWarning: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(count)")
                .font(.system(size: 17, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(isWarning ? TurnaDesignPalette.warningAmber : TurnaDesignPalette.inkPrimary)

            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(TurnaDesignPalette.inkTertiary)
        }
    }

    private var wizardSummaryActionBar: some View {
        HStack(spacing: 10) {
            TurnaPillButton(
                String(localized: "Done"),
                size: .standard,
                prominence: .primary,
                action: { viewModel.dismissImportWizard() }
            )

            Spacer(minLength: 8)
        }
        .padding(.top, 2)
    }

    private var wizardCandidatesActionBar: some View {
        let selectedCount = viewModel.selectedCandidateIDs.count
        let importTitle = selectedCount > 0
            ? String(localized: "Import Selected (\(selectedCount))")
            : String(localized: "Import Selected")

        return HStack(spacing: 10) {
            TurnaPillButton(
                viewModel.isImportingCandidates
                    ? String(localized: "Importing…")
                    : importTitle,
                size: .standard,
                prominence: .primary,
                isDisabled: selectedCount == 0
                    || viewModel.isScanningImportCandidates
                    || viewModel.isImportingCandidates,
                action: { viewModel.importSelectedCandidates() }
            )

            if !viewModel.hasCompletedInteractiveImportScan {
                TurnaPillButton(
                    String(localized: "Scan Keychain & Local Logins"),
                    size: .standard,
                    prominence: .secondary,
                    isDisabled: viewModel.isImportingCandidates,
                    action: { viewModel.scanImportCandidates(allowInteractivePrompt: true) }
                )
            }

            TurnaPillButton(
                viewModel.snapshot.accounts.isEmpty
                    ? String(localized: "Add Manually Later")
                    : String(localized: "Dismiss"),
                size: .standard,
                prominence: .secondary,
                isDisabled: viewModel.isImportingCandidates,
                action: { viewModel.dismissImportWizard() }
            )

            Spacer(minLength: 8)
        }
        .padding(.top, 2)
    }
}

private struct ImportCandidateRow: View {
    let candidate: DiscoveredImportCandidate
    let isSelected: Bool
    let isAlreadyManaged: Bool
    let onToggle: () -> Void

    var body: some View {
        TurnaRowContainer {
            HStack(alignment: .center, spacing: 12) {
                Toggle(
                    candidate.profile.label,
                    isOn: Binding(
                        get: { isSelected },
                        set: { _ in onToggle() }
                    )
                )
                .labelsHidden()
                .toggleStyle(.checkbox)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(candidate.profile.label)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(TurnaDesignPalette.inkPrimary)
                            .lineLimit(1)

                        if candidate.isCurrentlyActiveInSource {
                            TurnaStatusBadge(
                                text: String(localized: "Currently Active"),
                                severity: .neutral
                            )
                        }

                        if isAlreadyManaged {
                            TurnaStatusBadge(
                                text: String(localized: "Already in Turna"),
                                severity: .neutral
                            )
                        }
                    }

                    HStack(spacing: 8) {
                        if let email = candidate.profile.email,
                           !email.isEmpty,
                           email.caseInsensitiveCompare(candidate.profile.label) != .orderedSame
                        {
                            Text(email)
                                .font(.system(size: 12))
                                .foregroundStyle(TurnaDesignPalette.inkTertiary)
                                .lineLimit(1)
                        }

                        Text(
                            TurnaMainWindowFormat.importSourceLabel(
                                candidate.profile.importSource,
                                fallback: candidate.sourceName
                            )
                        )
                        .font(.system(size: 11.5))
                        .foregroundStyle(TurnaDesignPalette.inkTertiary)
                        .lineLimit(1)

                        if candidate.profile.oauthClientKey == .gcp {
                            TurnaAssetTagView(text: "GCP")
                        }
                    }

                    if let attention = candidate.attentionMessage, !attention.isEmpty {
                        Text(attention)
                            .font(.system(size: 11.5))
                            .foregroundStyle(TurnaDesignPalette.warningAmber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 8)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? TurnaDesignPalette.cardActiveFill.opacity(0.65) : TurnaDesignPalette.cardStandbyFill)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .onTapGesture {
                onToggle()
            }
        }
    }
}
