import AppKit
import Foundation
import KeyPilotCore

/// Manages the transparent, click-through, non-activating floating overlay panel spanning all displays.
@MainActor
final class OverlayWindowController {
    private var panel: NSPanel?
    private let canvasView = OverlayCanvasView()

    /// Pre-creates the transparent NSPanel at app startup so the very first activation has zero window-creation lag.
    func prewarm() {
        _ = ensurePanel()
    }

    func update(state: OverlayRenderState) {
        guard state.isVisible else {
            hide()
            return
        }

        let targetPanel = ensurePanel()
        let appKitFrame = ScreenCoordinateConverter.quartzToAppKit(state.overlayQuartzFrame)
        if targetPanel.frame != appKitFrame {
            targetPanel.setFrame(appKitFrame, display: false)
            canvasView.frame = NSRect(origin: .zero, size: appKitFrame.size)
        }

        canvasView.renderState = state
        canvasView.displayIfNeeded()
        if !targetPanel.isVisible {
            targetPanel.orderFrontRegardless()
        }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }

        let unionFrame = ScreenCoordinateConverter.quartzToAppKit(ScreenCoordinateConverter.unionDisplayQuartzFrame())
        let p = NSPanel(
            contentRect: unionFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .screenSaver
        p.sharingType = .readOnly
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.hidesOnDeactivate = false

        canvasView.frame = NSRect(origin: .zero, size: unionFrame.size)
        canvasView.autoresizingMask = [.width, .height]
        p.contentView = canvasView

        self.panel = p
        return p
    }
}
