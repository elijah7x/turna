import AppKit
import AppUpdateKit
import Foundation
import TurnaCore

@main
@MainActor
struct TurnaMain {
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var runtime: TurnaRuntime?
    private var menuBarController: MenuBarController?
    private var mainWindowCoordinator: MainWindowCoordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)

        let runtime = TurnaRuntime()
        let menuBarController = MenuBarController(runtime: runtime)
        let mainWindowCoordinator = MainWindowCoordinator(runtime: runtime)

        runtime.onRequestOpenMainWindow = { [weak mainWindowCoordinator] section in
            mainWindowCoordinator?.openWindow(selecting: section)
        }
        runtime.onRequestOpenMainWindowAction = { [weak mainWindowCoordinator] section, pendingAction in
            mainWindowCoordinator?.showWindow(selecting: section, pendingAction: pendingAction)
        }
        runtime.onRequestOpenSettings = { [weak mainWindowCoordinator] tab in
            mainWindowCoordinator?.openSettings(selecting: tab)
        }
        runtime.onInitialHydrationCompleted = { [weak mainWindowCoordinator] snapshot in
            guard snapshot.accounts.isEmpty,
                  !snapshot.hasDismissedImportWizard,
                  !CommandLine.arguments.contains("--background")
            else {
                return
            }
            mainWindowCoordinator?.openWindow(selecting: .overview)
        }

        MainMenu.install(
            onOpenSettings: { [weak runtime] tab in
                runtime?.requestOpenSettings(tab)
            },
            onToggleSettings: { [weak mainWindowCoordinator] in
                mainWindowCoordinator?.toggleSettings(defaultTab: .general)
            },
            onCheckForUpdates: { [weak runtime] in
                runtime?.requestOpenSettings(.about)
                Task {
                    await TurnaUpdates.checkForUpdatesNow()
                }
            },
            onNewAccount: { [weak mainWindowCoordinator] in
                mainWindowCoordinator?.handleMenuNewAccount()
            },
            onRefreshQuota: { [weak mainWindowCoordinator, weak runtime] in
                if mainWindowCoordinator?.isWindowLoaded == true {
                    mainWindowCoordinator?.handleMenuRefresh()
                } else {
                    runtime?.refreshAll()
                }
            },
            onSelectSection: { [weak mainWindowCoordinator] section in
                mainWindowCoordinator?.handleMenuSelectSection(section)
            }
        )

        self.runtime = runtime
        self.menuBarController = menuBarController
        self.mainWindowCoordinator = mainWindowCoordinator

        menuBarController.install()
        runtime.start()

        TurnaUpdates.start(
            canInstallSilently: { [weak menuBarController, weak mainWindowCoordinator, weak runtime] in
                !(menuBarController?.isPanelVisible ?? false)
                    && !(mainWindowCoordinator?.isWindowLoaded ?? false)
                    && (runtime?.snapshot.switchingStates.isEmpty ?? true)
            },
            logger: runtime.diagnosticLogger
        )
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        mainWindowCoordinator?.openWindow(selecting: nil)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        TurnaUpdates.handleWillTerminate()

        MainMenu.teardown()
        runtime?.onInitialHydrationCompleted = nil
        runtime?.onRequestOpenMainWindow = nil
        runtime?.onRequestOpenMainWindowAction = nil
        runtime?.onRequestOpenSettings = nil
        mainWindowCoordinator?.closeWindowIfOpen()
        menuBarController?.teardown()
        runtime?.shutdownForTermination()

        mainWindowCoordinator = nil
        menuBarController = nil
        runtime = nil
    }
}
