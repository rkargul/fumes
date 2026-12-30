import AppKit
import FumesCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBarController: MenuBarController?
    private var usageManager: UsageManager?
    private var globalShortcut: GlobalShortcut?
    private let notificationManager = NotificationManager()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu bar only. No Dock icon, no window on launch.
        NSApp.setActivationPolicy(.accessory)

        // Must run before anything reads preferences or the cache: the rename
        // from AI Usage Bar changed the bundle identifier, and with it the
        // UserDefaults domain and the Application Support directory.
        LegacyMigration.run()

        notificationManager.onActivate = { [weak self] in
            self?.menuBarController?.showPopover()
        }
        notificationManager.install()

        let manager = UsageManager(registry: .live())
        // Not awaited: the first alert asks for permission, and until the user has
        // answered that, the refresh it came from would not finish.
        manager.notificationSink = { [weak self] alerts in
            Task { await self?.notificationManager.deliver(alerts) }
        }
        manager.notificationAuthorizationHandler = { [weak self] in
            await self?.notificationManager.requestAuthorizationIfNeeded(enabled: true)
        }
        // The stored flag is only our record of intent. The system is the
        // authority, and registration can fail or be revoked in System Settings,
        // so reconcile before any UI reads it.
        manager.preferences.launchAtLogin = LaunchAtLogin.isEnabled
        usageManager = manager

        // Registered when the preference is on, and kept in step with it by the
        // controller as Settings changes. The popover is toggled through the
        // controller so the hotkey and a click on the item behave identically.
        let shortcut = GlobalShortcut { [weak self] in
            self?.menuBarController?.togglePopover()
        }
        globalShortcut = shortcut

        let controller = MenuBarController(manager: manager, shortcut: shortcut)
        menuBarController = controller
        controller.install()

        Task {
            // No permission prompt at launch. The system prompt appears in
            // context: when notifications are first enabled in Settings, or when
            // the first alert is about to be delivered.
            await manager.start()

            if !manager.preferences.hasCompletedFirstRun {
                controller.showOnboarding()
            }
        }

        observeSystemWake()
        Log.app.info("\(AppInfo.name, privacy: .public) launched")
    }

    func openSettings() {
        menuBarController?.openSettings()
    }

    func applicationWillTerminate(_ notification: Notification) {
        usageManager?.stop()
    }

    /// Usage windows keep moving while the Mac sleeps, so whatever is on screen
    /// at wake is out of date by definition.
    private func observeSystemWake() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                Log.app.info("System woke, refreshing")
                await self?.usageManager?.refreshAll(trigger: .systemWake)
            }
        }
    }
}
