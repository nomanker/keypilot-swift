import AppKit
import CoreGraphics
import Foundation
import KeyPilotCore

/// Synthesizes rock-solid macOS mouse clicks, smooth Pick & Drop drag trajectories,
/// 60Hz inertial trackpad-like scroll bursts, text typing, and clipboard updates.
/// Uses `.privateState` + explicit empty modifier flags + `CGWarpMouseCursorPosition`
/// so Electron, WebKit, SwiftUI, AppKit, and Canvas apps never drop or mis-modify clicks.
final class ActionSynthesizer: @unchecked Sendable {
    /// Tag embedded in synthetic CGEvent userData so GlobalEventInterceptor ignores our own events.
    static let syntheticEventTag: Int64 = 0x4B50_494C // "KPIL"

    private let physics = SmoothScrollPhysics()
    private let workQueue = DispatchQueue(label: "dev.keypilot.synthesizer", qos: .userInteractive)

    func performClick(
        at point: ScreenPoint,
        kind: ClickActionKind = .leftClick,
        targetPid: Int32 = 0,
        preDelayMs: Int = 28,
        completion: (@Sendable () -> Void)? = nil
    ) {
        let pt = point.cgPoint
        workQueue.async {
            // Ensure overlay order-out has settled with WindowServer before clicking
            if preDelayMs > 0 {
                usleep(useconds_t(preDelayMs * 1000))
            }

            // Ensure target app is active so macOS doesn't eat the click just to activate the window
            if targetPid > 0,
               let app = NSRunningApplication(processIdentifier: targetPid),
               !app.isActive {
                app.activate(options: [])
                usleep(35_000)
            }

            // Use .privateState and clear flags = [] so residual keyboard modifiers never turn a click into Cmd+Click / Shift+Click!
            let source = CGEventSource(stateID: .privateState)

            // Physically warp pointer AND post mouseMoved so hover-sensitive controls (Electron/Chrome/SwiftUI) update hit-test
            CGWarpMouseCursorPosition(pt)
            CGAssociateMouseAndMouseCursorPosition(1)
            if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left) {
                move.flags = []
                move.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                move.post(tap: .cghidEventTap)
            }

            if kind == .hoverOnly {
                if let completion { DispatchQueue.main.async { completion() } }
                return
            }

            usleep(25_000) // 25ms hover & tracking-area settle

            switch kind {
            case .leftClick:
                self.postClickPair(source: source, point: pt, down: .leftMouseDown, up: .leftMouseUp, button: .left, clickCount: 1)
            case .rightClick:
                self.postClickPair(source: source, point: pt, down: .rightMouseDown, up: .rightMouseUp, button: .right, clickCount: 1)
            case .middleClick:
                self.postClickPair(source: source, point: pt, down: .otherMouseDown, up: .otherMouseUp, button: .center, clickCount: 1)
            case .doubleClick:
                self.postClickPair(source: source, point: pt, down: .leftMouseDown, up: .leftMouseUp, button: .left, clickCount: 1)
                usleep(45_000)
                self.postClickPair(source: source, point: pt, down: .leftMouseDown, up: .leftMouseUp, button: .left, clickCount: 2)
            case .hoverOnly:
                break
            }

            usleep(20_000)
            if let completion {
                DispatchQueue.main.async { completion() }
            }
        }
    }

    /// Executes a smooth Pick & Drop drag from source to destination across interpolated waypoints.
    func performDrag(trajectory: DragTrajectory, completion: (@Sendable () -> Void)? = nil) {
        workQueue.async {
            usleep(28_000)
            let source = CGEventSource(stateID: .privateState)
            let startPt = trajectory.source.cgPoint

            CGWarpMouseCursorPosition(startPt)
            if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: startPt, mouseButton: .left) {
                move.flags = []
                move.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                move.post(tap: .cghidEventTap)
            }
            usleep(25_000)

            if let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: startPt, mouseButton: .left) {
                down.flags = []
                down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                down.post(tap: .cghidEventTap)
            }
            usleep(40_000)

            for wp in trajectory.waypoints.dropFirst() {
                CGWarpMouseCursorPosition(wp.cgPoint)
                if let drag = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: wp.cgPoint, mouseButton: .left) {
                    drag.flags = []
                    drag.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    drag.post(tap: .cghidEventTap)
                }
                usleep(useconds_t(trajectory.stepDelayMs * 1000))
            }

            let endPt = trajectory.destination.cgPoint
            if let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: endPt, mouseButton: .left) {
                up.flags = []
                up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                up.post(tap: .cghidEventTap)
            }
            if let completion {
                DispatchQueue.main.async { completion() }
            }
        }
    }

    /// Smoothly drags from start to end to select text natively, then posts synthetic ⌘+C so the selection lands on the clipboard.
    func performDragSelectAndCopy(
        trajectory: DragTrajectory,
        targetPid: Int32 = 0,
        completion: (@Sendable () -> Void)? = nil
    ) {
        performDrag(trajectory: trajectory) {
            self.workQueue.async {
                if targetPid > 0, let app = NSRunningApplication(processIdentifier: targetPid), !app.isActive {
                    app.activate(options: [])
                }
                usleep(55_000)
                let source = CGEventSource(stateID: .privateState)
                // Virtual keyCode 8 = 'C' with Command modifier
                if let down = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: true) {
                    down.flags = .maskCommand
                    down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    down.post(tap: .cghidEventTap)
                }
                usleep(25_000)
                if let up = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: false) {
                    up.flags = .maskCommand
                    up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    up.post(tap: .cghidEventTap)
                }
                if let completion {
                    DispatchQueue.main.async { completion() }
                }
            }
        }
    }

    /// Performs a smooth trackpad-like inertial scroll centered at `targetPoint`.
    func performSmoothScroll(at targetPoint: ScreenPoint, dx: Double, dy: Double, speedMultiplier: Double = 1.0) {
        let frames = physics.momentumBurst(dx: dx, dy: dy, speedMultiplier: speedMultiplier)
        let pt = targetPoint.cgPoint

        workQueue.async {
            let source = CGEventSource(stateID: .privateState)
            CGWarpMouseCursorPosition(pt)
            if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left) {
                move.flags = []
                move.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                move.post(tap: .cghidEventTap)
            }
            usleep(8_000)

            for frame in frames {
                let py = Int32(frame.deltaY.rounded())
                let px = Int32(frame.deltaX.rounded())
                if px == 0 && py == 0 { continue }
                if let scroll = CGEvent(
                    scrollWheelEvent2Source: source,
                    units: .pixel,
                    wheelCount: 2,
                    wheel1: py,
                    wheel2: px,
                    wheel3: 0
                ) {
                    scroll.flags = []
                    scroll.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    scroll.post(tap: .cghidEventTap)
                }
                usleep(useconds_t(frame.delayMs * 1000))
            }
        }
    }

    func typeText(_ text: String) {
        workQueue.async {
            let source = CGEventSource(stateID: .privateState)
            let utf16 = Array(text.utf16)
            for unit in utf16 {
                var u = unit
                if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true) {
                    down.flags = []
                    down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &u)
                    down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    down.post(tap: .cghidEventTap)
                }
                if let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                    up.flags = []
                    up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &u)
                    up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    up.post(tap: .cghidEventTap)
                }
                usleep(8_000)
            }
        }
    }

    func copyToClipboard(_ text: String) {
        DispatchQueue.main.async {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
        }
    }

    private func postClickPair(
        source: CGEventSource?,
        point: CGPoint,
        down: CGEventType,
        up: CGEventType,
        button: CGMouseButton,
        clickCount: Int64
    ) {
        if let d = CGEvent(mouseEventSource: source, mouseType: down, mouseCursorPosition: point, mouseButton: button) {
            d.flags = []
            d.setIntegerValueField(.mouseEventClickState, value: clickCount)
            d.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            d.post(tap: .cghidEventTap)
        }
        usleep(35_000) // 35ms realistic human click dwell so Electron/Web/AppKit never drops it
        if let u = CGEvent(mouseEventSource: source, mouseType: up, mouseCursorPosition: point, mouseButton: button) {
            u.flags = []
            u.setIntegerValueField(.mouseEventClickState, value: clickCount)
            u.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            u.post(tap: .cghidEventTap)
        }
    }
}
