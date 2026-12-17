import AppKit
import SwiftUI
import TurnaCore
import UniformTypeIdentifiers

struct ProviderAccountsView: View {
    let provider: ProviderID
    @Bindable var viewModel: MainWindowViewModel

    @State private var addSheetContext: AddAccountSheetContext?
    @State private var draggedAccountID: AccountID?
    @State private var dropTargetAccountID: AccountID?
    @State private var pendingRemovalAccount: AccountProfile?
    @State private var pendingSheetOpenTask: Task<Void, Never>?

    private var accounts: [AccountProfile] {
        viewModel.accounts(for: provider)
    }

    private var activeAccountID: AccountID? {
        viewModel.snapshot.activeAccountIDs[provider]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            providerHeader

            providerStatusBanners

            accountsListBody
        }
        .sheet(item: $addSheetContext) { context in
            AddOrReauthorizeAccountSheet(
                provider: provider,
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
        .onAppear {
            consumePendingActionIfNeeded()
        }
        .onChange(of: provider) { _, _ in
            consumePendingActionIfNeeded()
        }
        .onChange(of: viewModel.pendingActionTicket) { _, _ in
            consumePendingActionIfNeeded()
        }
        .onDisappear {
            pendingSheetOpenTask?.cancel()
            pendingSheetOpenTask = nil
        }
    }

    private func consumePendingActionIfNeeded() {
        guard let action = viewModel.consumePendingAction(for: provider) else {
            return
        }
        pendingSheetOpenTask?.cancel()
        pendingSheetOpenTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            switch action {
            case .addAccount:
                addSheetContext = AddAccountSheetContext(
                    mode: .addNew,
                    prefillLabel: nil,
                    prefillClientKey: provider == .antigravity ? .enterprise : nil
                )
            case let .reauthorizeAccount(_, accountID):
                if let targetAccount = accounts.first(where: { $0.id == accountID }) {
                    addSheetContext = AddAccountSheetContext(
                        mode: .reauthorize(targetAccount),
                        prefillLabel: targetAccount.label,
                        prefillClientKey: targetAccount.oauthClientKey
                            ?? (provider == .antigravity ? .enterprise : nil)
                    )
                } else {
                    addSheetContext = AddAccountSheetContext(
                        mode: .addNew,
                        prefillLabel: nil,
                        prefillClientKey: provider == .antigravity ? .enterprise : nil
                    )
                }
            }
            pendingSheetOpenTask = nil
        }
    }

    // MARK: - Provider Header (No Repeated Provider Icon)

    private var providerHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(provider.displayName)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(TurnaDesignPalette.inkPrimary)

                if accounts.count >= 2 {
                    Text(String(localized: "Drag cards to set auto-switch order"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(TurnaDesignPalette.inkTertiary)
                        .lineLimit(1)
                }
            }

            WindowDragArea()
                .frame(minWidth: 12, maxWidth: .infinity, minHeight: 34, maxHeight: 34)

            HStack(alignment: .center, spacing: 8) {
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
                    helpText: String(localized: "Refresh \(provider.displayName) quota"),
                    size: .standard,
                    isLoading: viewModel.snapshot.refreshingProviders.contains(provider),
                    isDisabled: !viewModel.snapshot.isNetworkOnline,
                    action: { viewModel.refresh(provider: provider) }
                )

                TurnaPillButton(
                    String(localized: "Add Account"),
                    systemImage: "plus",
                    size: .standard,
                    prominence: .primary,
                    action: {
                        addSheetContext = AddAccountSheetContext(
                            mode: .addNew,
                            prefillLabel: nil,
                            prefillClientKey: provider == .antigravity ? .enterprise : nil
                        )
                    }
                )
            }
        }
        .frame(minHeight: 34)
    }

    private func syncStatusText(now: Date) -> String {
        let latestFetch = accounts
            .compactMap { viewModel.quotaSnapshot(for: $0.id)?.fetchedAt }
            .max()
        return TurnaMainWindowFormat.syncFreshnessText(
            isNetworkOnline: viewModel.snapshot.isNetworkOnline,
            isRefreshing: viewModel.snapshot.refreshingProviders.contains(provider),
            latestFetch: latestFetch,
            now: now
        )
    }

    // MARK: - Provider Status Banners

    @ViewBuilder
    private var providerStatusBanners: some View {
        let rollback = viewModel.snapshot.rollbackNotices[provider]
        let splitBrainWarning = viewModel.snapshot.splitBrainWarnings[provider]
        let hasDesktopAdvisory = viewModel.snapshot.desktopRestartAdvisories.contains(provider)

        if rollback != nil || splitBrainWarning != nil || hasDesktopAdvisory {
            VStack(alignment: .leading, spacing: 10) {
                if let rollback {
                    TurnaCalmBanner(
                        severity: .critical,
                        text: TurnaFormatting.localizedRollbackMessage(from: rollback.message),
                        actionTitle: String(localized: "Dismiss"),
                        onAction: { viewModel.dismissRollbackNotice(for: provider) }
                    )
                }

                if let splitBrainWarning {
                    TurnaCalmBanner(
                        severity: .warning,
                        text: splitBrainWarning,
                        actionTitle: String(localized: "Dismiss"),
                        onAction: { viewModel.dismissSplitBrainWarning(for: provider) }
                    )
                }

                if hasDesktopAdvisory {
                    TurnaCalmBanner(
                        severity: .neutral,
                        text: provider == .codex
                            ? String(localized: "Restart Codex desktop app when convenient to use the newly active account.")
                            : String(localized: "Running agy sessions keep the previous account until restarted or reopened."),
                        actionTitle: provider == .codex ? String(localized: "Restart Codex.app") : nil,
                        onAction: provider == .codex ? { viewModel.restartCodexDesktop() } : nil,
                        secondaryActionTitle: String(localized: "Dismiss"),
                        onSecondaryAction: { viewModel.dismissDesktopRestartAdvisory(for: provider) }
                    )
                }
            }
        }
    }

    // MARK: - Accounts List (Drag-and-Drop Priority Reordering)

    @ViewBuilder
    private var accountsListBody: some View {
        if accounts.isEmpty {
            VStack(spacing: 14) {
                Text(String(localized: "No \(provider.displayName) accounts yet. Sign in with your browser or sync your current CLI login."))
                    .font(.system(size: 13))
                    .foregroundStyle(TurnaDesignPalette.inkTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                TurnaPillButton(
                    String(localized: "Add Account"),
                    systemImage: "plus",
                    size: .standard,
                    prominence: .secondary,
                    action: {
                        addSheetContext = AddAccountSheetContext(
                            mode: .addNew,
                            prefillLabel: nil,
                            prefillClientKey: provider == .antigravity ? .enterprise : nil
                        )
                    }
                )
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 36)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: TurnaDesignMetrics.trayCornerRadius, style: .continuous)
                    .fill(TurnaDesignPalette.trayFill)
            )
        } else {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
                    TurnaAccountCardView(
                        account: account,
                        quota: viewModel.quotaSnapshot(for: account.id),
                        accountError: viewModel.snapshot.accountErrors[account.id],
                        isActive: activeAccountID == account.id,
                        isSwitchingTarget: viewModel.snapshot.switchingStates[provider]?.targetAccountID == account.id,
                        isOverview: false,
                        isDropTarget: dropTargetAccountID == account.id && draggedAccountID != account.id,
                        canReorder: accounts.count >= 2,
                        canMoveUp: index > 0,
                        canMoveDown: index < accounts.count - 1,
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
                            addSheetContext = AddAccountSheetContext(
                                mode: .reauthorize(account),
                                prefillLabel: account.label,
                                prefillClientKey: account.oauthClientKey ?? (provider == .antigravity ? .enterprise : nil)
                            )
                        },
                        onMoveUp: {
                            viewModel.moveAccount(provider: provider, id: account.id, direction: -1)
                        },
                        onMoveDown: {
                            viewModel.moveAccount(provider: provider, id: account.id, direction: 1)
                        },
                        onRemove: {
                            pendingRemovalAccount = account
                        }
                    )
                    .draggable(account.id.rawValue) {
                        Text(account.label)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(TurnaDesignPalette.inkPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color(nsColor: .windowBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(TurnaDesignPalette.trayHairline, lineWidth: 1)
                            )
                            .onAppear {
                                draggedAccountID = account.id
                            }
                    }
                    .dropDestination(for: String.self) { items, _ in
                        defer {
                            draggedAccountID = nil
                            dropTargetAccountID = nil
                        }
                        guard let sourceRawID = items.first else { return false }
                        let sourceID = AccountID(sourceRawID)
                        return applyReorder(moving: sourceID, toTarget: account.id)
                    } isTargeted: { targeted in
                        if targeted {
                            dropTargetAccountID = account.id
                        } else if dropTargetAccountID == account.id {
                            dropTargetAccountID = nil
                        }
                    }
                }
            }
        }
    }

    @discardableResult
    private func applyReorder(moving sourceID: AccountID, toTarget targetID: AccountID) -> Bool {
        guard sourceID != targetID else { return false }
        var orderedIDs = accounts.map(\.id)
        guard let fromIndex = orderedIDs.firstIndex(of: sourceID),
              let toIndex = orderedIDs.firstIndex(of: targetID)
        else {
            return false
        }
        let moved = orderedIDs.remove(at: fromIndex)
        orderedIDs.insert(moved, at: toIndex)
        viewModel.reorderAccounts(provider: provider, orderedIDs: orderedIDs)
        return true
    }
}

// MARK: - 560pt Porcelain v2.1 Add / Re-authorize Account Sheet

private struct AddAccountSheetContext: Identifiable {
    enum Mode {
        case addNew
        case reauthorize(AccountProfile)
    }

    let id = UUID()
    let mode: Mode
    let prefillLabel: String?
    let prefillClientKey: AntigravityOAuthClientKey?
}

private struct AddOrReauthorizeAccountSheet: View {
    private enum FieldFocus: Hashable {
        case browserLabel
        case oauthClientID
        case oauthClientSecret
        case manualLabel
        case manualEmail
        case manualAccessToken
        case manualRefreshToken
    }

    let provider: ProviderID
    let context: AddAccountSheetContext
    @Bindable var viewModel: MainWindowViewModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedField: FieldFocus?

    @State private var accountLabel: String
    @State private var manualAccountLabel: String
    @State private var antigravityClientKey: AntigravityOAuthClientKey
    @State private var isOAuthDrawerExpanded: Bool
    @State private var oauthClientID: String = ""
    @State private var oauthClientSecret: String = ""
    @State private var oauthStatusMessage: String?
    @State private var oauthErrorMessage: String?
    @State private var isSavingOAuthConfig: Bool = false
    @State private var isImportingOAuthConfig: Bool = false

    @State private var showManualEntry: Bool = false
    @State private var manualEmail: String
    @State private var manualAccessToken: String = ""
    @State private var manualRefreshToken: String = ""

    @State private var isBrowserSigningIn: Bool = false
    @State private var isSyncingCLI: Bool = false
    @State private var isSavingManual: Bool = false
    @State private var lastOpenedAuthURL: URL?
    @State private var errorMessage: String?

    @State private var browserSignInTask: Task<Void, Never>?
    @State private var cliSyncTask: Task<Void, Never>?
    @State private var manualSaveTask: Task<Void, Never>?
    @State private var oauthTask: Task<Void, Never>?
    @State private var activeOpenPanel: NSOpenPanel?

    init(
        provider: ProviderID,
        context: AddAccountSheetContext,
        viewModel: MainWindowViewModel
    ) {
        self.provider = provider
        self.context = context
        self.viewModel = viewModel

        let initialLabel = context.prefillLabel ?? ""
        let initialClientKey = context.prefillClientKey ?? .enterprise
        _accountLabel = State(initialValue: initialLabel)
        _manualAccountLabel = State(initialValue: initialLabel)
        _antigravityClientKey = State(initialValue: initialClientKey)
        _isOAuthDrawerExpanded = State(initialValue: false)

        if case let .reauthorize(existingAccount) = context.mode {
            _manualEmail = State(initialValue: existingAccount.email ?? "")
        } else {
            _manualEmail = State(initialValue: "")
        }
    }

    private var reauthorizeAccount: AccountProfile? {
        if case let .reauthorize(existingAccount) = context.mode {
            return existingAccount
        }
        return nil
    }

    private var isReauthorizeMode: Bool {
        reauthorizeAccount != nil
    }

    private var existingAccountID: AccountID? {
        reauthorizeAccount?.id
    }

    private var isAnyBusy: Bool {
        isBrowserSigningIn || isSyncingCLI || isSavingManual
    }

    private var isOAuthWorking: Bool {
        isSavingOAuthConfig || isImportingOAuthConfig
    }

    private var hasConfiguredOAuthForSelectedChannel: Bool {
        provider != .antigravity
            || viewModel.configuredAntigravityOAuthChannels.contains(antigravityClientKey)
    }

    private var canUseBrowserSignInForSelectedChannel: Bool {
        provider != .antigravity
            || hasConfiguredOAuthForSelectedChannel
            || (antigravityClientKey == .enterprise && viewModel.isAntigravityCLILoginAvailable)
    }

    private var canSaveOAuthConfig: Bool {
        !oauthClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !oauthClientSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canSubmitManual: Bool {
        !manualAccountLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !manualAccessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !manualRefreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var reauthorizeTargetCaption: String? {
        guard let account = reauthorizeAccount else { return nil }
        if let email = account.email?.trimmingCharacters(in: .whitespacesAndNewlines),
           !email.isEmpty,
           email.caseInsensitiveCompare(account.label) != .orderedSame
        {
            return "\(account.label) · \(email)"
        }
        return account.email?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? account.email
            : account.label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            sheetHeader

            if let errorMessage {
                TurnaCalmBanner(severity: .critical, text: errorMessage)
            }

            if provider == .antigravity && !canUseBrowserSignInForSelectedChannel {
                if !viewModel.configuredAntigravityOAuthChannels.isEmpty {
                    antigravityChannelSelectorOnlyTray
                }

                antigravityCLIFirstSignInTray

                antigravityOptionalOAuthDisclosureTray
            } else if provider == .antigravity && canUseBrowserSignInForSelectedChannel && !hasConfiguredOAuthForSelectedChannel {
                if !viewModel.configuredAntigravityOAuthChannels.isEmpty {
                    antigravityChannelSelectorOnlyTray
                }

                primarySignInTray

                antigravityOptionalOAuthDisclosureTray
            } else {
                if provider == .antigravity {
                    antigravityChannelTray
                }

                primarySignInTray
            }

            manualTokenDisclosureTray

            sheetFooter
        }
        .padding(.horizontal, 22)
        .padding(.top, 20)
        .padding(.bottom, 18)
        .frame(width: 560)
        .background(SheetInitialFocusSuppressor())
        .onDisappear {
            cancelAllAsyncWork()
        }
    }

    // MARK: - Header (34x34 9pt-Radius Provider Crest Box + Keychain Direct Subtitle)

    private var sheetHeader: some View {
        HStack(alignment: .top, spacing: 12) {
            ModalProviderCrestBox(provider: provider)

            VStack(alignment: .leading, spacing: 3) {
                Text(
                    isReauthorizeMode
                        ? String(localized: "Re-authorize \(provider.displayName) Account")
                        : String(localized: "Add \(provider.displayName) Account")
                )
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(TurnaDesignPalette.inkPrimary)

                Text(
                    String(
                        localized: "Credentials stay in your local Keychain · Direct local connection"
                    )
                )
                .font(.system(size: 12))
                .foregroundStyle(TurnaDesignPalette.inkTertiary)
                .fixedSize(horizontal: false, vertical: true)

                if let targetCaption = reauthorizeTargetCaption {
                    Text(targetCaption)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(TurnaDesignPalette.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.top, 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            TurnaCircularIconButton(
                systemImage: "xmark",
                helpText: String(localized: "Close"),
                size: .standard,
                action: { cancelAndDismiss() }
            )
        }
        .padding(.bottom, 2)
    }

    // MARK: - Antigravity Channel Selection & CLI-First Welcoming Flow

    private var antigravityChannelSelectorOnlyTray: some View {
        let configured = viewModel.configuredAntigravityOAuthChannels

        return TurnaModalTray(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(String(localized: "Sign-In Channel"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TurnaDesignPalette.inkPrimary)

                AntigravityChannelCardsRow(
                    selectedChannel: antigravityClientKey,
                    configuredChannels: configured,
                    isDisabled: isAnyBusy || isOAuthWorking,
                    onSelect: { channel in
                        guard antigravityClientKey != channel else { return }
                        antigravityClientKey = channel
                        oauthErrorMessage = nil
                        oauthStatusMessage = nil
                    }
                )
            }
        }
    }

    private var antigravityCLIFirstSignInTray: some View {
        TurnaModalTray(padding: 15) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "Sync from Antigravity CLI"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TurnaDesignPalette.inkPrimary)

                    Text(
                        String(
                            localized: "Sign in with agy in Terminal, then click Sync Current CLI Login - no OAuth client setup required."
                        )
                    )
                    .font(.system(size: 12))
                    .foregroundStyle(TurnaDesignPalette.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 5) {
                    ModalFieldLabel(text: String(localized: "Account Label"))
                    TurnaPorcelainTextField(
                        placeholder: String(localized: "Optional label (for example, work or personal)"),
                        text: $accountLabel,
                        isFocused: focusedField == .browserLabel,
                        isDisabled: isAnyBusy
                    )
                    .focused($focusedField, equals: .browserLabel)
                }

                ModalPrimarySignInButton(
                    title: isSyncingCLI
                        ? String(localized: "Syncing…")
                        : String(localized: "Sync Current CLI Login"),
                    systemImage: "terminal",
                    isLoading: isSyncingCLI,
                    isDisabled: isAnyBusy || isOAuthWorking,
                    action: { syncCurrentCLI() }
                )
            }
        }
    }

    private var antigravityOptionalOAuthDisclosureTray: some View {
        let configured = viewModel.configuredAntigravityOAuthChannels

        return TurnaModalTray(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    toggleOAuthDrawer()
                } label: {
                    HStack(spacing: 8) {
                        Text(String(localized: "Configure Custom Browser OAuth Client (Optional)"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(TurnaDesignPalette.inkSecondary)

                        Spacer(minLength: 8)

                        TurnaRoundedWedgeShape()
                            .fill(TurnaDesignPalette.inkTertiary.opacity(0.8))
                            .frame(width: 7, height: 8)
                            .rotationEffect(.degrees(isOAuthDrawerExpanded ? 90 : 0))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isOAuthDrawerExpanded)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 15)
                    .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isAnyBusy)

                if isOAuthDrawerExpanded {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(
                            String(
                                localized: "Optional configuration for direct in-app browser sign-in. Credentials are stored encrypted in your macOS Keychain."
                            )
                        )
                        .font(.system(size: 11.5))
                        .foregroundStyle(TurnaDesignPalette.inkTertiary)
                        .fixedSize(horizontal: false, vertical: true)

                        if configured.isEmpty {
                            AntigravityChannelCardsRow(
                                selectedChannel: antigravityClientKey,
                                configuredChannels: configured,
                                isDisabled: isAnyBusy || isOAuthWorking,
                                onSelect: { channel in
                                    guard antigravityClientKey != channel else { return }
                                    antigravityClientKey = channel
                                    oauthErrorMessage = nil
                                    oauthStatusMessage = nil
                                }
                            )
                        }

                        inlineOAuthClientFormFields
                    }
                    .padding(.horizontal, 15)
                    .padding(.top, 2)
                    .padding(.bottom, 15)
                    .transition(.opacity)
                }
            }
        }
    }

    private var antigravityChannelTray: some View {
        let configured = viewModel.configuredAntigravityOAuthChannels

        return TurnaModalTray(padding: 14) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .center, spacing: 10) {
                    Text(String(localized: "Sign-In Channel"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TurnaDesignPalette.inkPrimary)

                    Spacer(minLength: 8)

                    ModalInlineDisclosureButton(
                        title: String(localized: "Edit"),
                        isExpanded: isOAuthDrawerExpanded,
                        isDisabled: isAnyBusy,
                        action: { toggleOAuthDrawer() }
                    )
                }

                AntigravityChannelCardsRow(
                    selectedChannel: antigravityClientKey,
                    configuredChannels: configured,
                    isDisabled: isAnyBusy || isOAuthWorking,
                    onSelect: { channel in
                        guard antigravityClientKey != channel else { return }
                        antigravityClientKey = channel
                        oauthErrorMessage = nil
                        oauthStatusMessage = nil
                    }
                )

                if isOAuthDrawerExpanded {
                    VStack(alignment: .leading, spacing: 10) {
                        Rectangle()
                            .fill(TurnaDesignPalette.trayHairline)
                            .frame(height: 1)

                        Text(
                            String(
                                localized: "Currently configured. Saving replaces this channel's stored client."
                            )
                        )
                        .font(.system(size: 11.5))
                        .foregroundStyle(TurnaDesignPalette.inkTertiary)
                        .fixedSize(horizontal: false, vertical: true)

                        inlineOAuthClientFormFields
                    }
                    .transition(.opacity)
                }
            }
        }
    }

    @ViewBuilder
    private var inlineOAuthClientFormFields: some View {
        if let oauthErrorMessage {
            TurnaCalmBanner(severity: .critical, text: oauthErrorMessage)
        } else if let oauthStatusMessage {
            TurnaCalmBanner(severity: .neutral, text: oauthStatusMessage)
        }

        VStack(alignment: .leading, spacing: 5) {
            ModalFieldLabel(text: String(localized: "Google OAuth Client ID"))
            TurnaPorcelainTextField(
                placeholder: "1234567890-abc.apps.googleusercontent.com",
                text: $oauthClientID,
                isFocused: focusedField == .oauthClientID,
                isDisabled: isOAuthWorking || isAnyBusy
            )
            .focused($focusedField, equals: .oauthClientID)
        }

        VStack(alignment: .leading, spacing: 5) {
            ModalFieldLabel(text: String(localized: "Google OAuth Client Secret"))
            TurnaPorcelainSecureField(
                placeholder: "••••••••••••",
                text: $oauthClientSecret,
                isFocused: focusedField == .oauthClientSecret,
                isDisabled: isOAuthWorking || isAnyBusy
            )
            .focused($focusedField, equals: .oauthClientSecret)
        }

        HStack(spacing: 8) {
            TurnaPillButton(
                isImportingOAuthConfig
                    ? String(localized: "Importing…")
                    : String(localized: "Import JSON File…"),
                size: .standard,
                prominence: .secondary,
                isDisabled: isOAuthWorking || isAnyBusy,
                action: { importInlineOAuthConfigFromFile() }
            )

            Spacer(minLength: 8)

            TurnaPillButton(
                isSavingOAuthConfig
                    ? String(localized: "Saving…")
                    : String(localized: "Save Client Config"),
                size: .standard,
                prominence: .primary,
                isDisabled: !canSaveOAuthConfig || isOAuthWorking || isAnyBusy,
                action: { saveInlineOAuthConfig() }
            )
        }
        .padding(.top, 2)
    }

    // MARK: - Primary Browser & CLI Sign-In Tray

    private var primarySignInTray: some View {
        TurnaModalTray(padding: 15) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    ModalFieldLabel(text: String(localized: "Browser Sign-In"))
                    TurnaPorcelainTextField(
                        placeholder: String(localized: "Optional label (for example, work or personal)"),
                        text: $accountLabel,
                        isFocused: focusedField == .browserLabel,
                        isDisabled: isAnyBusy
                    )
                    .focused($focusedField, equals: .browserLabel)
                }

                if provider == .antigravity && !hasConfiguredOAuthForSelectedChannel && canUseBrowserSignInForSelectedChannel {
                    Text(
                        String(
                            localized: "Signs in with an isolated Antigravity browser session without changing your active CLI login."
                        )
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(TurnaDesignPalette.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                if isBrowserSigningIn {
                    browserWaitingBanner
                } else {
                    HStack(spacing: 10) {
                        ModalPrimarySignInButton(
                            title: String(localized: "Sign in with Browser"),
                            systemImage: "safari",
                            isDisabled: isAnyBusy || isOAuthWorking || !canUseBrowserSignInForSelectedChannel,
                            action: { startBrowserSignIn() }
                        )

                        ModalSecondarySignInButton(
                            title: isSyncingCLI
                                ? String(localized: "Syncing…")
                                : String(localized: "Sync Current CLI Login"),
                            isLoading: isSyncingCLI,
                            isDisabled: isAnyBusy || isOAuthWorking,
                            action: { syncCurrentCLI() }
                        )
                    }
                }
            }
        }
    }

    private var browserWaitingBanner: some View {
        HStack(alignment: .center, spacing: 12) {
            ProgressView()
                .controlSize(.small)

            Text(String(localized: "Waiting for browser authorization…"))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(TurnaDesignPalette.inkPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                if let authURL = lastOpenedAuthURL {
                    TurnaPillButton(
                        String(localized: "Continue in Browser"),
                        size: .compact,
                        prominence: .secondary,
                        action: { NSWorkspace.shared.open(authURL) }
                    )
                }

                TurnaPillButton(
                    String(localized: "Cancel"),
                    size: .compact,
                    prominence: .secondary,
                    action: { cancelBrowserSignIn() }
                )
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(
                    TurnaDesignPalette.primaryActionFill.opacity(colorScheme == .dark ? 0.12 : 0.07)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    TurnaDesignPalette.primaryActionFill.opacity(colorScheme == .dark ? 0.28 : 0.20),
                    lineWidth: 1
                )
        )
    }

    // MARK: - Collapsible Manual Token Disclosure Tray (Independent manualAccountLabel)

    private var manualTokenDisclosureTray: some View {
        TurnaModalTray(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    if reduceMotion {
                        showManualEntry.toggle()
                    } else {
                        withAnimation(.easeOut(duration: 0.16)) {
                            showManualEntry.toggle()
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text(String(localized: "Manual Token Entry"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(TurnaDesignPalette.inkSecondary)

                        Spacer(minLength: 8)

                        TurnaRoundedWedgeShape()
                            .fill(TurnaDesignPalette.inkTertiary.opacity(0.8))
                            .frame(width: 7, height: 8)
                            .rotationEffect(.degrees(showManualEntry ? 90 : 0))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: showManualEntry)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 15)
                    .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showManualEntry {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 5) {
                                ModalFieldLabel(text: String(localized: "Account Name"))
                                TurnaPorcelainTextField(
                                    placeholder: String(localized: "Account label"),
                                    text: $manualAccountLabel,
                                    isFocused: focusedField == .manualLabel,
                                    isDisabled: isAnyBusy
                                )
                                .focused($focusedField, equals: .manualLabel)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            VStack(alignment: .leading, spacing: 5) {
                                ModalFieldLabel(text: String(localized: "Email (optional)"))
                                TurnaPorcelainTextField(
                                    placeholder: "name@domain.com",
                                    text: $manualEmail,
                                    isFocused: focusedField == .manualEmail,
                                    isDisabled: isAnyBusy
                                )
                                .focused($focusedField, equals: .manualEmail)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            ModalFieldLabel(text: String(localized: "Access Token"))
                            TurnaPorcelainSecureField(
                                placeholder: String(localized: "Access token"),
                                text: $manualAccessToken,
                                isFocused: focusedField == .manualAccessToken,
                                isDisabled: isAnyBusy
                            )
                            .focused($focusedField, equals: .manualAccessToken)
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            ModalFieldLabel(text: String(localized: "Refresh Token"))
                            TurnaPorcelainSecureField(
                                placeholder: String(localized: "Refresh token"),
                                text: $manualRefreshToken,
                                isFocused: focusedField == .manualRefreshToken,
                                isDisabled: isAnyBusy
                            )
                            .focused($focusedField, equals: .manualRefreshToken)
                        }

                        HStack {
                            Spacer(minLength: 8)
                            TurnaPillButton(
                                isSavingManual
                                    ? String(localized: "Saving…")
                                    : String(localized: "Save Manual Account"),
                                size: .standard,
                                prominence: .secondary,
                                isDisabled: isAnyBusy || isOAuthWorking || !canSubmitManual,
                                action: { saveManualAccount() }
                            )
                        }
                        .padding(.top, 2)
                    }
                    .padding(.horizontal, 15)
                    .padding(.top, 2)
                    .padding(.bottom, 15)
                }
            }
        }
    }

    // MARK: - Footer

    private var sheetFooter: some View {
        HStack {
            Spacer()
            TurnaPillButton(
                String(localized: "Cancel"),
                size: .standard,
                prominence: .secondary,
                action: { cancelAndDismiss() }
            )
        }
        .padding(.top, 2)
    }

    // MARK: - Actions & Cancellation

    private func toggleOAuthDrawer(forceExpand: Bool? = nil) {
        let nextValue = forceExpand ?? !isOAuthDrawerExpanded
        if reduceMotion {
            isOAuthDrawerExpanded = nextValue
        } else {
            withAnimation(.easeOut(duration: 0.16)) {
                isOAuthDrawerExpanded = nextValue
            }
        }
    }

    private func cancelBrowserSignIn() {
        browserSignInTask?.cancel()
        browserSignInTask = nil
        isBrowserSigningIn = false
        lastOpenedAuthURL = nil
    }

    private func cancelAllAsyncWork() {
        activeOpenPanel?.cancel(nil)
        activeOpenPanel = nil

        browserSignInTask?.cancel()
        browserSignInTask = nil

        cliSyncTask?.cancel()
        cliSyncTask = nil

        manualSaveTask?.cancel()
        manualSaveTask = nil

        oauthTask?.cancel()
        oauthTask = nil
    }

    private func cancelAndDismiss() {
        cancelAllAsyncWork()
        dismiss()
    }

    private func startBrowserSignIn() {
        guard !isAnyBusy, !isOAuthWorking, canUseBrowserSignInForSelectedChannel else { return }
        isBrowserSigningIn = true
        lastOpenedAuthURL = nil
        errorMessage = nil
        browserSignInTask?.cancel()
        browserSignInTask = Task { @MainActor in
            defer {
                isBrowserSigningIn = false
                lastOpenedAuthURL = nil
                browserSignInTask = nil
            }
            do {
                let resolvedClientKey: AntigravityOAuthClientKey? = provider == .antigravity
                    ? antigravityClientKey
                    : nil
                switch context.mode {
                case let .reauthorize(existingAccount):
                    let trimmedLabel = accountLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolvedLabel = trimmedLabel.isEmpty ? nil : trimmedLabel
                    _ = try await viewModel.reauthorizeAccountInteractively(
                        accountID: existingAccount.id,
                        preferredLabel: resolvedLabel,
                        antigravityClientKey: resolvedClientKey,
                        openURL: { authURL in
                            lastOpenedAuthURL = authURL
                            NSWorkspace.shared.open(authURL)
                        },
                        onObservedBrowserURL: { authURL in
                            lastOpenedAuthURL = authURL
                        }
                    )
                case .addNew:
                    _ = try await viewModel.startOAuthLogin(
                        provider: provider,
                        label: accountLabel,
                        antigravityClientKey: resolvedClientKey,
                        openURL: { authURL in
                            lastOpenedAuthURL = authURL
                            NSWorkspace.shared.open(authURL)
                        },
                        onObservedBrowserURL: { authURL in
                            lastOpenedAuthURL = authURL
                        }
                    )
                }
                guard !Task.isCancelled else { return }
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = TurnaRuntime.reauthorizationMismatchUserMessage(from: error)
                    ?? MainWindowViewModel.cleanUserError(error)
            }
        }
    }

    private func syncCurrentCLI() {
        guard !isAnyBusy, !isOAuthWorking else { return }
        isSyncingCLI = true
        errorMessage = nil
        cliSyncTask?.cancel()
        cliSyncTask = Task { @MainActor in
            defer {
                isSyncingCLI = false
                cliSyncTask = nil
            }
            do {
                _ = try await viewModel.syncLiveAccount(
                    provider: provider,
                    reauthorizing: reauthorizeAccount,
                    preferredLabel: accountLabel,
                    antigravityClientKey: provider == .antigravity ? antigravityClientKey : nil
                )
                guard !Task.isCancelled else { return }
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = TurnaRuntime.reauthorizationMismatchUserMessage(from: error)
                    ?? MainWindowViewModel.cleanUserError(error)
            }
        }
    }

    private func saveManualAccount() {
        guard !isAnyBusy, !isOAuthWorking else { return }
        let trimmedLabel = manualAccountLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let accessToken = manualAccessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let refreshToken = manualRefreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLabel.isEmpty, !accessToken.isEmpty, !refreshToken.isEmpty else { return }

        let credentials: AccountCredentials
        switch provider {
        case .claude:
            credentials = .claude(
                ClaudeOAuthCredentials(
                    accessToken: accessToken,
                    refreshToken: refreshToken
                )
            )
        case .codex:
            credentials = .codex(
                CodexAuthCredentials(
                    accessToken: accessToken,
                    refreshToken: refreshToken
                )
            )
        case .antigravity:
            credentials = .antigravity(
                AntigravityOAuthCredentials(
                    accessToken: accessToken,
                    refreshToken: refreshToken,
                    oauthClientKey: antigravityClientKey.rawValue
                )
            )
        }

        isSavingManual = true
        errorMessage = nil
        manualSaveTask?.cancel()
        manualSaveTask = Task { @MainActor in
            defer {
                isSavingManual = false
                manualSaveTask = nil
            }
            do {
                _ = try await viewModel.addManualAccount(
                    provider: provider,
                    existingAccountID: existingAccountID,
                    label: trimmedLabel,
                    email: manualEmail,
                    credentials: credentials,
                    antigravityClientKey: provider == .antigravity ? antigravityClientKey : nil
                )
                guard !Task.isCancelled else { return }
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = MainWindowViewModel.cleanUserError(error)
            }
        }
    }

    private func saveInlineOAuthConfig() {
        guard !isOAuthWorking, !isAnyBusy, canSaveOAuthConfig else { return }
        oauthErrorMessage = nil
        oauthStatusMessage = nil
        isSavingOAuthConfig = true

        let channel = antigravityClientKey
        let idValue = oauthClientID
        let secretValue = oauthClientSecret

        oauthTask?.cancel()
        oauthTask = Task { @MainActor in
            defer {
                isSavingOAuthConfig = false
                oauthTask = nil
            }
            do {
                try await viewModel.saveAntigravityOAuthClientConfig(
                    channel: channel,
                    clientID: idValue,
                    clientSecret: secretValue
                )
                guard !Task.isCancelled else { return }
                oauthClientID = ""
                oauthClientSecret = ""
                oauthStatusMessage = String(
                    localized: "Saved OAuth client configuration for \(TurnaMainWindowFormat.antigravityChannelLabel(channel))."
                )
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                oauthErrorMessage = MainWindowViewModel.cleanUserError(error)
            }
        }
    }

    private func importInlineOAuthConfigFromFile() {
        guard !isOAuthWorking, !isAnyBusy else { return }
        oauthErrorMessage = nil
        oauthStatusMessage = nil
        isImportingOAuthConfig = true

        oauthTask?.cancel()
        oauthTask = Task { @MainActor in
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.allowedContentTypes = [.json]
            panel.message = String(localized: "Select an antigravity-oauth-clients.json file to import.")
            activeOpenPanel?.cancel(nil)
            activeOpenPanel = panel

            defer {
                if activeOpenPanel === panel {
                    activeOpenPanel = nil
                }
                isImportingOAuthConfig = false
                oauthTask = nil
            }

            let response = await panel.begin()
            guard !Task.isCancelled, response == .OK, let url = panel.url else {
                return
            }

            do {
                let imported = try await viewModel.importAntigravityOAuthClientConfigFile(from: url)
                guard !Task.isCancelled else { return }
                if !imported.contains(antigravityClientKey), let firstImported = imported.first {
                    antigravityClientKey = firstImported
                }
                let channelNames = imported
                    .sorted { $0.rawValue < $1.rawValue }
                    .map { TurnaMainWindowFormat.antigravityChannelLabel($0) }
                    .joined(separator: ", ")
                oauthStatusMessage = String(
                    localized: "Imported OAuth client configuration for \(channelNames)."
                )
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                oauthErrorMessage = MainWindowViewModel.cleanUserError(error)
            }
        }
    }
}

// MARK: - Antigravity OAuth Client Configuration Sheet (Shared with Settings & Provider Banner)

struct AntigravityOAuthClientSetupSheet: View {
    private enum FieldFocus: Hashable {
        case clientID
        case clientSecret
    }

    let initialChannel: AntigravityOAuthClientKey
    @Bindable var viewModel: MainWindowViewModel

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedField: FieldFocus?

    @State private var selectedChannel: AntigravityOAuthClientKey
    @State private var clientID: String = ""
    @State private var clientSecret: String = ""
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var isSaving: Bool = false
    @State private var isImporting: Bool = false
    @State private var activeTask: Task<Void, Never>?
    @State private var activeOpenPanel: NSOpenPanel?

    init(initialChannel: AntigravityOAuthClientKey, viewModel: MainWindowViewModel) {
        self.initialChannel = initialChannel
        self.viewModel = viewModel
        _selectedChannel = State(initialValue: initialChannel)
    }

    private var isWorking: Bool {
        isSaving || isImporting
    }

    private var canSave: Bool {
        !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !clientSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let configured = viewModel.configuredAntigravityOAuthChannels
        let isConfigured = configured.contains(selectedChannel)

        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                ModalProviderCrestBox(provider: .antigravity)

                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "Antigravity Browser OAuth Client (Optional)"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(TurnaDesignPalette.inkPrimary)

                    Text(
                        String(
                            localized: "Optional configuration for direct in-app browser sign-in. Credentials are stored encrypted in your macOS Keychain."
                        )
                    )
                    .font(.system(size: 12))
                    .foregroundStyle(TurnaDesignPalette.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                TurnaCircularIconButton(
                    systemImage: "xmark",
                    helpText: String(localized: "Close"),
                    size: .standard,
                    action: { cancelAndDismiss() }
                )
            }
            .padding(.bottom, 2)

            if let errorMessage {
                TurnaCalmBanner(severity: .critical, text: errorMessage)
            } else if let statusMessage {
                TurnaCalmBanner(severity: .neutral, text: statusMessage)
            }

            TurnaModalTray(padding: 14) {
                VStack(alignment: .leading, spacing: 11) {
                    Text(String(localized: "Sign-In Channel"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TurnaDesignPalette.inkPrimary)

                    AntigravityChannelCardsRow(
                        selectedChannel: selectedChannel,
                        configuredChannels: configured,
                        isDisabled: isWorking,
                        onSelect: { channel in
                            guard selectedChannel != channel else { return }
                            selectedChannel = channel
                            errorMessage = nil
                            statusMessage = nil
                        }
                    )

                    Text(
                        isConfigured
                            ? String(localized: "Currently configured. Saving replaces this channel's stored client.")
                            : String(localized: "Not configured yet.")
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(TurnaDesignPalette.inkTertiary)
                }
            }

            TurnaModalTray(padding: 15) {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        ModalFieldLabel(text: String(localized: "Google OAuth Client ID"))
                        TurnaPorcelainTextField(
                            placeholder: "1234567890-abc.apps.googleusercontent.com",
                            text: $clientID,
                            isFocused: focusedField == .clientID,
                            isDisabled: isWorking
                        )
                        .focused($focusedField, equals: .clientID)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        ModalFieldLabel(text: String(localized: "Google OAuth Client Secret"))
                        TurnaPorcelainSecureField(
                            placeholder: "••••••••••••",
                            text: $clientSecret,
                            isFocused: focusedField == .clientSecret,
                            isDisabled: isWorking
                        )
                        .focused($focusedField, equals: .clientSecret)
                    }
                }
            }

            HStack(spacing: 10) {
                TurnaPillButton(
                    isImporting
                        ? String(localized: "Importing…")
                        : String(localized: "Import JSON File…"),
                    size: .standard,
                    prominence: .secondary,
                    isDisabled: isWorking,
                    action: { importFromFile() }
                )

                Spacer(minLength: 8)

                TurnaPillButton(
                    String(localized: "Done"),
                    size: .standard,
                    prominence: .secondary,
                    action: { cancelAndDismiss() }
                )

                TurnaPillButton(
                    isSaving
                        ? String(localized: "Saving…")
                        : String(localized: "Save Client Config"),
                    size: .standard,
                    prominence: .primary,
                    isDisabled: !canSave || isWorking,
                    action: { saveConfig() }
                )
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 22)
        .padding(.top, 20)
        .padding(.bottom, 18)
        .frame(width: 560)
        .background(SheetInitialFocusSuppressor())
        .onDisappear {
            cancelAsyncWork()
        }
    }

    private func cancelAsyncWork() {
        activeOpenPanel?.cancel(nil)
        activeOpenPanel = nil
        activeTask?.cancel()
        activeTask = nil
    }

    private func cancelAndDismiss() {
        cancelAsyncWork()
        dismiss()
    }

    private func saveConfig() {
        guard !isWorking, canSave else { return }
        errorMessage = nil
        statusMessage = nil
        isSaving = true

        let channel = selectedChannel
        let idValue = clientID
        let secretValue = clientSecret

        activeTask?.cancel()
        activeTask = Task { @MainActor in
            defer {
                isSaving = false
                activeTask = nil
            }
            do {
                try await viewModel.saveAntigravityOAuthClientConfig(
                    channel: channel,
                    clientID: idValue,
                    clientSecret: secretValue
                )
                guard !Task.isCancelled else { return }
                clientID = ""
                clientSecret = ""
                statusMessage = String(
                    localized: "Saved OAuth client configuration for \(TurnaMainWindowFormat.antigravityChannelLabel(channel))."
                )
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = MainWindowViewModel.cleanUserError(error)
            }
        }
    }

    private func importFromFile() {
        guard !isWorking else { return }
        errorMessage = nil
        statusMessage = nil
        isImporting = true

        activeTask?.cancel()
        activeTask = Task { @MainActor in
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.allowedContentTypes = [.json]
            panel.message = String(localized: "Select an antigravity-oauth-clients.json file to import.")
            activeOpenPanel?.cancel(nil)
            activeOpenPanel = panel

            defer {
                if activeOpenPanel === panel {
                    activeOpenPanel = nil
                }
                isImporting = false
                activeTask = nil
            }

            let response = await panel.begin()
            guard !Task.isCancelled, response == .OK, let url = panel.url else {
                return
            }

            do {
                let imported = try await viewModel.importAntigravityOAuthClientConfigFile(from: url)
                guard !Task.isCancelled else { return }
                if !imported.contains(selectedChannel), let firstImported = imported.first {
                    selectedChannel = firstImported
                }
                let channelNames = imported
                    .sorted { $0.rawValue < $1.rawValue }
                    .map { TurnaMainWindowFormat.antigravityChannelLabel($0) }
                    .joined(separator: ", ")
                statusMessage = String(
                    localized: "Imported OAuth client configuration for \(channelNames)."
                )
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = MainWindowViewModel.cleanUserError(error)
            }
        }
    }
}

// MARK: - Shared 560pt Porcelain v2.1 Sheet Building Blocks

/// 34×34pt (9pt radius) rounded porcelain provider crest box for 560pt modal headers.
private struct ModalProviderCrestBox: View {
    let provider: ProviderID

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let accent = TurnaDesignPalette.providerAccent(for: provider)
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(accent.opacity(colorScheme == .dark ? 0.16 : 0.11))
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(accent.opacity(colorScheme == .dark ? 0.36 : 0.26), lineWidth: 1)
            ProviderIconView(provider: provider, size: 18)
                .foregroundStyle(accent)
        }
        .frame(width: 34, height: 34)
        .accessibilityHidden(true)
    }
}

/// Clears macOS sheet auto-first-responder once on initial attach so opening the sheet never flashes a jarring blue focus ring.
private struct SheetInitialFocusSuppressor: NSViewRepresentable {
    final class Coordinator {
        var didClearInitialFocus = false
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        let coordinator = context.coordinator
        DispatchQueue.main.async { [weak view] in
            guard !coordinator.didClearInitialFocus,
                  let window = view?.window
            else {
                return
            }
            coordinator.didClearInitialFocus = true
            if window.firstResponder is NSTextView || window.firstResponder is NSTextField {
                window.makeFirstResponder(nil)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let coordinator = context.coordinator
        guard !coordinator.didClearInitialFocus, nsView.window != nil else {
            return
        }
        DispatchQueue.main.async { [weak nsView] in
            guard !coordinator.didClearInitialFocus,
                  let window = nsView?.window
            else {
                return
            }
            coordinator.didClearInitialFocus = true
            if window.firstResponder is NSTextView || window.firstResponder is NSTextField {
                window.makeFirstResponder(nil)
            }
        }
    }
}

/// Shadowless 14pt-radius pale-gray tray with subtle 1px border.
private struct TurnaModalTray<Content: View>: View {
    let padding: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(TurnaDesignPalette.trayFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(TurnaDesignPalette.trayHairline, lineWidth: 1)
            )
    }
}

private struct ModalFieldLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(TurnaDesignPalette.inkTertiary)
    }
}

private struct TurnaPorcelainSecureField: View {
    let placeholder: String
    @Binding var text: String
    let isFocused: Bool
    let isDisabled: Bool

    var body: some View {
        SecureField(placeholder, text: $text)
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

private struct ModalInlineDisclosureButton: View {
    let title: String
    let isExpanded: Bool
    let isDisabled: Bool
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
                    .fill(isHovered ? TurnaDesignPalette.inkPrimary : TurnaDesignPalette.inkTertiary.opacity(0.8))
                    .frame(width: 7, height: 8)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isExpanded)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(isHovered ? TurnaDesignPalette.inkPrimary : TurnaDesignPalette.inkSecondary)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? TurnaDesignPalette.rowHoverFill : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1.0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }
}

private struct AntigravityChannelCardsRow: View {
    let selectedChannel: AntigravityOAuthClientKey
    let configuredChannels: Set<AntigravityOAuthClientKey>
    let isDisabled: Bool
    let onSelect: (AntigravityOAuthClientKey) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AntigravityChannelOptionCard(
                title: String(localized: "Antigravity Standard"),
                descriptionText: String(localized: "Personal / standard workspace login"),
                isSelected: selectedChannel == .enterprise,
                isReady: configuredChannels.contains(.enterprise),
                isDisabled: isDisabled,
                action: { onSelect(.enterprise) }
            )

            AntigravityChannelOptionCard(
                title: String(localized: "Google Cloud (GCP)"),
                descriptionText: String(localized: "Isolated GCP project OAuth client"),
                isSelected: selectedChannel == .gcp,
                isReady: configuredChannels.contains(.gcp),
                isDisabled: isDisabled,
                action: { onSelect(.gcp) }
            )
        }
    }
}

private struct AntigravityChannelOptionCard: View {
    let title: String
    let descriptionText: String
    let isSelected: Bool
    let isReady: Bool
    let isDisabled: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let accent = TurnaDesignPalette.providerAccent(for: .antigravity)

        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 6) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(TurnaDesignPalette.inkPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    HStack(spacing: 4) {
                        Circle()
                            .fill(isReady ? TurnaDesignPalette.semanticOK : TurnaDesignPalette.inkQuaternary)
                            .frame(width: 5.5, height: 5.5)
                            .accessibilityHidden(true)

                        Text(
                            isReady
                                ? String(localized: "Configured")
                                : String(localized: "CLI ready")
                        )
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(
                            isReady ? TurnaDesignPalette.semanticOK : TurnaDesignPalette.inkTertiary
                        )
                        .lineLimit(1)
                    }
                    .fixedSize()
                }

                Text(descriptionText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(TurnaDesignPalette.inkTertiary)
                    .lineSpacing(1.5)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                    .strokeBorder(borderColor(accent: accent), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10.5, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.55 : 1.0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }

    private var backgroundColor: Color {
        if isSelected {
            return TurnaDesignPalette.cardActiveFill
        }
        if isHovered {
            return TurnaDesignPalette.cardStandbyHoverFill
        }
        return TurnaDesignPalette.inputFill.opacity(0.62)
    }

    private func borderColor(accent: Color) -> Color {
        if isSelected {
            return accent.opacity(colorScheme == .dark ? 0.50 : 0.42)
        }
        return TurnaDesignPalette.inputStroke
    }
}

private struct ModalPrimarySignInButton: View {
    let title: String
    let systemImage: String
    var isLoading: Bool = false
    let isDisabled: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 13, weight: .medium))
                }
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isHovered && !isDisabled
                            ? TurnaDesignPalette.primaryActionHoverFill
                            : TurnaDesignPalette.primaryActionFill
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1.0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }
}

private struct ModalSecondarySignInButton: View {
    let title: String
    let isLoading: Bool
    let isDisabled: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isHovered && !isDisabled ? TurnaDesignPalette.inkPrimary : TurnaDesignPalette.inkSecondary)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isHovered && !isDisabled
                            ? TurnaDesignPalette.subtlePillHoverFill
                            : TurnaDesignPalette.subtlePillFill
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(TurnaDesignPalette.subtlePillBorder, lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1.0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }
}
