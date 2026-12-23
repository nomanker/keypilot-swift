import AppKit
import ApplicationServices
import Foundation
import KeyPilotCore

/// Native macOS window tiling, multi-monitor moving, and window/app cycling using Accessibility API.
final class WindowManagerService: @unchecked Sendable {
    private let layoutEngine = WindowLayoutEngine()

    /// Snaps the frontmost application's focused window to `preset`.
    @discardableResult
    func snapFrontmostWindow(to preset: WindowSnapPreset) -> Bool {
        guard let frontApp = NSWorkspace.shared.frontmostApplication else { return false }
        let appElement = AXUIElementCreateApplication(frontApp.processIdentifier)

        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
              let windowRef = focusedRef else {
            return false
        }
        let window = windowRef as! AXUIElement

        guard let currentRect = readWindowFrame(window) else { return false }
        let allVisible = ScreenCoordinateConverter.allVisibleDisplayQuartzFrames()
        guard !allVisible.isEmpty else { return false }
        let activeScreen = allVisible.first(where: { $0.contains(currentRect.center) }) ?? allVisible[0]

        let target = layoutEngine.targetFrame(
            for: preset,
            currentWindow: currentRect,
            visibleScreen: activeScreen,
            allScreens: allVisible
        )

        return writeWindowFrame(window, frame: target)
    }

    /// Raises the next window belonging to the frontmost application.
    @discardableResult
    func cycleWindowsOfFrontmostApp() -> Bool {
        guard let frontApp = NSWorkspace.shared.frontmostApplication else { return false }
        let appElement = AXUIElementCreateApplication(frontApp.processIdentifier)

        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement],
              windows.count > 1 else {
            return false
        }

        // Index 0 is usually the frontmost window; raise index 1 (or last) to cycle
        let nextWin = windows[1]
        AXUIElementPerformAction(nextWin, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(nextWin, kAXMainAttribute as CFString, kCFBooleanTrue)
        return true
    }

    /// Reads the frontmost application's focused window geometry in Quartz top-left coordinates.
    func readFrontmostWindowContext() -> AppContext {
        let unionScreen = ScreenCoordinateConverter.unionDisplayQuartzFrame()
        guard let frontApp = NSWorkspace.shared.frontmostApplication else {
            return AppContext(
                bundleId: "com.apple.unknown",
                appName: "Desktop",
                pid: 0,
                windowTitle: "",
                windowFrame: unionScreen,
                screenFrame: unionScreen
            )
        }

        let bundleId = AppContext.stableBundleIdentifier(
            bundleIdentifier: frontApp.bundleIdentifier,
            executableName: frontApp.executableURL?.lastPathComponent,
            localizedName: frontApp.localizedName,
            pid: frontApp.processIdentifier
        )
        let appName = frontApp.localizedName ?? bundleId
        let appElement = AXUIElementCreateApplication(frontApp.processIdentifier)

        var focusedRef: CFTypeRef?
        var winFrame = unionScreen
        var winTitle = ""

        if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
           let windowRef = focusedRef {
            let window = windowRef as! AXUIElement
            if let rect = readWindowFrame(window), !rect.isEmpty {
                winFrame = rect
            }
            var titleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success,
               let t = titleRef as? String {
                winTitle = t
            }
        }

        let allScreens = NSScreen.screens.map { ScreenCoordinateConverter.appKitToQuartz($0.frame) }
        let matchedScreen = allScreens.first(where: { $0.contains(winFrame.center) }) ?? allScreens.first ?? unionScreen

        return AppContext(
            bundleId: bundleId,
            appName: appName,
            pid: frontApp.processIdentifier,
            windowTitle: winTitle,
            windowFrame: winFrame,
            screenFrame: matchedScreen
        )
    }

    func readWindowFrame(_ window: AXUIElement) -> ScreenRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef,
              let sizeVal = sizeRef else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz) else {
            return nil
        }
        return ScreenRect(x: pt.x, y: pt.y, width: sz.width, height: sz.height)
    }

    @discardableResult
    private func writeWindowFrame(_ window: AXUIElement, frame: ScreenRect) -> Bool {
        var pt = CGPoint(x: frame.minX, y: frame.minY)
        var sz = CGSize(width: frame.width, height: frame.height)
        guard let posVal = AXValueCreate(.cgPoint, &pt),
              let sizeVal = AXValueCreate(.cgSize, &sz) else {
            return false
        }
        // Apply size -> position -> size sequence (macOS multi-monitor AX quirk workaround)
        _ = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeVal)
        let r1 = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
        let r2 = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeVal)
        return r1 == .success || r2 == .success
    }
}
