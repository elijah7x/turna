import AppKit
import TurnaCore

@MainActor
enum MainMenu {
    @MainActor
    private final class ActionTarget: NSObject {
        let onOpenSettings: @MainActor (SettingsTab) -> Void
        let onToggleSettings: @MainActor () -> Void
        let onCheckForUpdates: @MainActor () -> Void
        let onNewAccount: @MainActor () -> Void
        let onRefreshQuota: @MainActor () -> Void
        let onSelectSection: @MainActor (MainWindowSection) -> Void

        init(
            onOpenSettings: @escaping @MainActor (SettingsTab) -> Void,
            onToggleSettings: @escaping @MainActor () -> Void,
            onCheckForUpdates: @escaping @MainActor () -> Void,
            onNewAccount: @escaping @MainActor () -> Void,
            onRefreshQuota: @escaping @MainActor () -> Void,
            onSelectSection: @escaping @MainActor (MainWindowSection) -> Void
        ) {
            self.onOpenSettings = onOpenSettings
            self.onToggleSettings = onToggleSettings
            self.onCheckForUpdates = onCheckForUpdates
            self.onNewAccount = onNewAccount
            self.onRefreshQuota = onRefreshQuota
            self.onSelectSection = onSelectSection
        }

        @objc func openAbout(_ sender: Any?) {
            onOpenSettings(.about)
        }

        @objc func checkForUpdates(_ sender: Any?) {
            onCheckForUpdates()
        }

        @objc func toggleSettings(_ sender: Any?) {
            onToggleSettings()
        }

        @objc func newAccount(_ sender: Any?) {
            onNewAccount()
        }

        @objc func refreshQuota(_ sender: Any?) {
            onRefreshQuota()
        }

        @objc func selectOverview(_ sender: Any?) {
            onSelectSection(.overview)
        }

        @objc func selectClaude(_ sender: Any?) {
            onSelectSection(.claude)
        }

        @objc func selectCodex(_ sender: Any?) {
            onSelectSection(.codex)
        }

        @objc func selectAntigravity(_ sender: Any?) {
            onSelectSection(.antigravity)
        }
    }

    private static var actionTarget: ActionTarget?

    static func install(
        onOpenSettings: @escaping @MainActor (SettingsTab) -> Void,
        onToggleSettings: @escaping @MainActor () -> Void,
        onCheckForUpdates: @escaping @MainActor () -> Void,
        onNewAccount: @escaping @MainActor () -> Void,
        onRefreshQuota: @escaping @MainActor () -> Void,
        onSelectSection: @escaping @MainActor (MainWindowSection) -> Void
    ) {
        let target = ActionTarget(
            onOpenSettings: onOpenSettings,
            onToggleSettings: onToggleSettings,
            onCheckForUpdates: onCheckForUpdates,
            onNewAccount: onNewAccount,
            onRefreshQuota: onRefreshQuota,
            onSelectSection: onSelectSection
        )
        actionTarget = target

        let mainMenu = NSMenu()

        // App Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Turna")

        let aboutItem = NSMenuItem(
            title: String(localized: "About Turna"),
            action: #selector(ActionTarget.openAbout(_:)),
            keyEquivalent: ""
        )
        aboutItem.target = target
        appMenu.addItem(aboutItem)

        let checkForUpdatesItem = NSMenuItem(
            title: String(localized: "Check for Updates…"),
            action: #selector(ActionTarget.checkForUpdates(_:)),
            keyEquivalent: ""
        )
        checkForUpdatesItem.target = target
        appMenu.addItem(checkForUpdatesItem)

        appMenu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: String(localized: "Settings…"),
            action: #selector(ActionTarget.toggleSettings(_:)),
            keyEquivalent: ","
        )
        settingsItem.target = target
        appMenu.addItem(settingsItem)

        appMenu.addItem(.separator())

        let servicesItem = NSMenuItem(
            title: String(localized: "Services"),
            action: nil,
            keyEquivalent: ""
        )
        let servicesMenu = NSMenu(title: String(localized: "Services"))
        servicesItem.submenu = servicesMenu
        appMenu.addItem(servicesItem)
        NSApp.servicesMenu = servicesMenu

        appMenu.addItem(.separator())

        appMenu.addItem(
            withTitle: String(localized: "Hide Turna"),
            action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h"
        )

        let hideOthersItem = NSMenuItem(
            title: String(localized: "Hide Others"),
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthersItem.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthersItem)

        appMenu.addItem(
            withTitle: String(localized: "Show All"),
            action: #selector(NSApplication.unhideAllApplications(_:)),
            keyEquivalent: ""
        )

        appMenu.addItem(.separator())

        appMenu.addItem(
            withTitle: String(localized: "Quit Turna"),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )

        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // File Menu
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: String(localized: "File"))

        let newAccountItem = NSMenuItem(
            title: String(localized: "New Account…"),
            action: #selector(ActionTarget.newAccount(_:)),
            keyEquivalent: "n"
        )
        newAccountItem.target = target
        fileMenu.addItem(newAccountItem)

        fileMenu.addItem(.separator())

        let refreshQuotaItem = NSMenuItem(
            title: String(localized: "Refresh Quota"),
            action: #selector(ActionTarget.refreshQuota(_:)),
            keyEquivalent: "r"
        )
        refreshQuotaItem.target = target
        fileMenu.addItem(refreshQuotaItem)

        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // Edit Menu
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: String(localized: "Edit"))
        editMenu.addItem(
            withTitle: String(localized: "Undo"),
            action: Selector(("undo:")),
            keyEquivalent: "z"
        )
        let redoItem = NSMenuItem(
            title: String(localized: "Redo"),
            action: Selector(("redo:")),
            keyEquivalent: "z"
        )
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(
            withTitle: String(localized: "Cut"),
            action: #selector(NSText.cut(_:)),
            keyEquivalent: "x"
        )
        editMenu.addItem(
            withTitle: String(localized: "Copy"),
            action: #selector(NSText.copy(_:)),
            keyEquivalent: "c"
        )
        editMenu.addItem(
            withTitle: String(localized: "Paste"),
            action: #selector(NSText.paste(_:)),
            keyEquivalent: "v"
        )
        editMenu.addItem(
            withTitle: String(localized: "Select All"),
            action: #selector(NSText.selectAll(_:)),
            keyEquivalent: "a"
        )
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // View Menu
        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: String(localized: "View"))

        let overviewItem = NSMenuItem(
            title: String(localized: "Overview"),
            action: #selector(ActionTarget.selectOverview(_:)),
            keyEquivalent: "1"
        )
        overviewItem.target = target
        viewMenu.addItem(overviewItem)

        let claudeItem = NSMenuItem(
            title: ProviderID.claude.displayName,
            action: #selector(ActionTarget.selectClaude(_:)),
            keyEquivalent: "2"
        )
        claudeItem.target = target
        viewMenu.addItem(claudeItem)

        let codexItem = NSMenuItem(
            title: ProviderID.codex.displayName,
            action: #selector(ActionTarget.selectCodex(_:)),
            keyEquivalent: "3"
        )
        codexItem.target = target
        viewMenu.addItem(codexItem)

        let antigravityItem = NSMenuItem(
            title: ProviderID.antigravity.displayName,
            action: #selector(ActionTarget.selectAntigravity(_:)),
            keyEquivalent: "4"
        )
        antigravityItem.target = target
        viewMenu.addItem(antigravityItem)

        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        // Window Menu
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: String(localized: "Window"))
        windowMenu.addItem(
            withTitle: String(localized: "Minimize"),
            action: #selector(NSWindow.performMiniaturize(_:)),
            keyEquivalent: "m"
        )
        windowMenu.addItem(
            withTitle: String(localized: "Zoom"),
            action: #selector(NSWindow.performZoom(_:)),
            keyEquivalent: ""
        )
        windowMenu.addItem(.separator())
        windowMenu.addItem(
            withTitle: String(localized: "Close Window"),
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = mainMenu
    }

    static func teardown() {
        actionTarget = nil
    }
}
