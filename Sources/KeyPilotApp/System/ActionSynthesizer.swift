import AppKit
import CoreGraphics
import Foundation
import KeyPilotCore

/// Synthesizes real macOS mouse clicks, smooth Pick & Drop drag trajectories,
/// 60Hz inertial trackpad-like scroll bursts, text typing, and clipboard updates.
final class ActionSynthesizer: @unchecked Sendable {
    /// Tag embedded in synthetic CGEvent userData so GlobalEventInterceptor ignores our own events.
    static let syntheticEventTag: Int64 = 0x4B50_494C // "KPIL"

    private let physics = SmoothScrollPhysics()
    private let workQueue = DispatchQueue(label: "dev.keypilot.synthesizer", qos: .userInteractive)

    func performClick(at point: ScreenPoint, kind: ClickActionKind = .leftClick) {
        let pt = point.cgPoint
        workQueue.async {
            let source = CGEventSource(stateID: .hidSystemState)
            // Move pointer first so hover-sensitive controls (Electron/web dropdowns) register cleanly
            if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left) {
                move.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                move.post(tap: .cghidEventTap)
            }

            if kind == .hoverOnly {
                return
            }

            usleep(12_000) // 12ms hover settle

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
        }
    }

    /// Executes a smooth Pick & Drop drag from source to destination across interpolated waypoints.
    func performDrag(trajectory: DragTrajectory) {
        workQueue.async {
            let source = CGEventSource(stateID: .hidSystemState)
            let startPt = trajectory.source.cgPoint

            if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: startPt, mouseButton: .left) {
                move.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                move.post(tap: .cghidEventTap)
            }
            usleep(20_000)

            if let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: startPt, mouseButton: .left) {
                down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                down.post(tap: .cghidEventTap)
            }
            usleep(35_000)

            for wp in trajectory.waypoints.dropFirst() {
                if let drag = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: wp.cgPoint, mouseButton: .left) {
                    drag.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    drag.post(tap: .cghidEventTap)
                }
                usleep(useconds_t(trajectory.stepDelayMs * 1000))
            }

            let endPt = trajectory.destination.cgPoint
            if let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: endPt, mouseButton: .left) {
                up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                up.post(tap: .cghidEventTap)
            }
        }
    }

    /// Performs a smooth trackpad-like inertial scroll centered at `targetPoint`.
    func performSmoothScroll(at targetPoint: ScreenPoint, dx: Double, dy: Double, speedMultiplier: Double = 1.0) {
        let frames = physics.momentumBurst(dx: dx, dy: dy, speedMultiplier: speedMultiplier)
        let pt = targetPoint.cgPoint

        workQueue.async {
            let source = CGEventSource(stateID: .hidSystemState)
            if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left) {
                move.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                move.post(tap: .cghidEventTap)
            }
            usleep(6_000)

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
                    scroll.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    scroll.post(tap: .cghidEventTap)
                }
                usleep(useconds_t(frame.delayMs * 1000))
            }
        }
    }

    func typeText(_ text: String) {
        workQueue.async {
            let source = CGEventSource(stateID: .hidSystemState)
            let utf16 = Array(text.utf16)
            for unit in utf16 {
                var u = unit
                if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true) {
                    down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &u)
                    down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    down.post(tap: .cghidEventTap)
                }
                if let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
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
            d.setIntegerValueField(.mouseEventClickState, value: clickCount)
            d.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            d.post(tap: .cghidEventTap)
        }
        usleep(18_000)
        if let u = CGEvent(mouseEventSource: source, mouseType: up, mouseCursorPosition: point, mouseButton: button) {
            u.setIntegerValueField(.mouseEventClickState, value: clickCount)
            u.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            u.post(tap: .cghidEventTap)
        }
    }
}
