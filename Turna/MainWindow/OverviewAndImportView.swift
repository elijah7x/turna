import SwiftUI
import TurnaCore

struct OverviewAndImportView: View {
    @Bindable var viewModel: MainWindowViewModel
    @State private var addSheetContext: AddAccountSheetContext?
    @State private var pendingRemovalAccount: AccountProfile?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            overviewHeader

            VStack(alignment: .leading, spacing: TurnaDesignMetrics.sectionSpacing) {
                ForEach(ProviderID.allCases, id: \.self) { provider in
                    OverviewProviderGroupView(
                        provider: provider,
                        viewModel: viewModel,
                        onRequestAddAccount: {
                            addSheetContext = AddAccountSheetContext(
                                provider: provider,
                                mode: .addNew,
                                prefillLabel: nil,
                                prefillClientKey: provider == .antigravity ? .enterprise : nil
                            )
                        },
                        onRequestReauthorize: { account in
                            addSheetContext = AddAccountSheetContext(
                                provider: provider,
                                mode: .reauthorize(account),
                                prefillLabel: account.label,
                                prefillClientKey: account.oauthClientKey
                                    ?? (provider == .antigravity ? .enterprise : nil)
                            )
                        },
                        onRequestRemove: { account in
                            pendingRemovalAccount = account
                        }
                    )
                }
            }
        }
        .sheet(item: $addSheetContext) { context in
            AddOrReauthorizeAccountSheet(
                provider: context.provider,
                context: context,
                viewModel: viewModel
            )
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
    let onRequestAddAccount: () -> Void
    let onRequestReauthorize: (AccountProfile) -> Void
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

                HStack(alignment: .center, spacing: 6) {
                    if !orderedAccounts.isEmpty {
                        TurnaCircularIconButton(
                            systemImage: "plus",
                            helpText: String(localized: "Add \(provider.displayName) Account"),
                            size: .compact,
                            action: onRequestAddAccount
                        )
                    }

                    OverviewManageLinkButton(
                        title: String(localized: "Manage"),
                        action: { viewModel.navigateToProvider(provider) }
                    )
                }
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
                                onRequestReauthorize(account)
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
                action: onRequestAddAccount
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
