import AppKit
import Foundation
import KeyPilotCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var settingsStore: SettingsStore!
    private var permissionManager: PermissionManager!
    private var controller: KeyPilotController!
    private var settingsWindow: SettingsWindowController!
    private var menuBar: MenuBarController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Run as a lightweight menu bar accessory app
        NSApp.setActivationPolicy(.accessory)

        settingsStore = SettingsStore()
        permissionManager = PermissionManager()
        controller = KeyPilotController(
            settingsStore: settingsStore,
            permissionManager: permissionManager
        )
        settingsWindow = SettingsWindowController(controller: controller)
        menuBar = MenuBarController(controller: controller, settingsWindow: settingsWindow)

        controller.start()

        // First launch or missing Accessibility permission: open permissions guide automatically
        if !permissionManager.accessibilityGranted {
            settingsWindow.show(tab: .general)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.stop()
    }
}
