import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation
import KeyPilotCore

/// Converts reliably between AppKit bottom-left coordinates (NSScreen) and Quartz/AX top-left coordinates.
public enum ScreenCoordinateConverter {
    /// Primary display height in logical points (Quartz origin is top-left of screen 0).
    public static var primaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 900
    }

    /// Convert an AppKit bottom-left rect (e.g. `screen.visibleFrame`) into Quartz/AX top-left `ScreenRect`.
    public static func appKitToQuartz(_ rect: CGRect) -> ScreenRect {
        let primaryH = primaryScreenHeight
        let qy = primaryH - rect.origin.y - rect.size.height
        return ScreenRect(x: rect.origin.x, y: qy, width: rect.size.width, height: rect.size.height)
    }

    /// Convert a Quartz/AX top-left `ScreenRect` into AppKit bottom-left `NSRect` (for positioning NSWindow).
    public static func quartzToAppKit(_ rect: ScreenRect) -> NSRect {
        let primaryH = primaryScreenHeight
        let ay = primaryH - CGFloat(rect.y) - CGFloat(rect.height)
        return NSRect(x: rect.x, y: ay, width: rect.width, height: rect.height)
    }

    /// Convert a Quartz top-left point into an AppKit bottom-left point inside a window covering `windowQuartzFrame`.
    public static func quartzPointToLocalView(
        _ point: ScreenPoint,
        inOverlayQuartzFrame frame: ScreenRect
    ) -> CGPoint {
        CGPoint(
            x: point.x - frame.minX,
            y: frame.height - (point.y - frame.minY)
        )
    }

    /// Convert a Quartz top-left rect into an AppKit bottom-left rect inside a window covering `windowQuartzFrame`.
    public static func quartzRectToLocalView(
        _ rect: ScreenRect,
        inOverlayQuartzFrame frame: ScreenRect
    ) -> CGRect {
        CGRect(
            x: rect.minX - frame.minX,
            y: frame.height - (rect.maxY - frame.minY),
            width: rect.width,
            height: rect.height
        )
    }

    /// Combined bounding box of all connected displays in Quartz top-left coordinates.
    public static func unionDisplayQuartzFrame() -> ScreenRect {
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            return ScreenRect(x: 0, y: 0, width: 1440, height: 900)
        }
        let quartzRects = screens.map { appKitToQuartz($0.frame) }
        let minX = quartzRects.map(\.minX).min() ?? 0
        let minY = quartzRects.map(\.minY).min() ?? 0
        let maxX = quartzRects.map(\.maxX).max() ?? 1440
        let maxY = quartzRects.map(\.maxY).max() ?? 900
        return ScreenRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Visible Quartz frames (excluding menu bar / Dock) of all displays for window snapping.
    public static func allVisibleDisplayQuartzFrames() -> [ScreenRect] {
        NSScreen.screens.map { appKitToQuartz($0.visibleFrame) }
    }
}

/// Live permission status and deep-link helpers for macOS TCC Accessibility & Screen Recording.
@MainActor
final class PermissionManager: ObservableObject {
    @Published private(set) var accessibilityGranted: Bool = false
    @Published private(set) var screenRecordingGranted: Bool = false
    @Published private(set) var isSecureInputEnabled: Bool = false

    private var pollTimer: Timer?

    init() {
        refresh()
    }

    func startMonitoring() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    func stopMonitoring() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func refresh() {
        accessibilityGranted = AXIsProcessTrusted()
        screenRecordingGranted = CGPreflightScreenCaptureAccess()
        isSecureInputEnabled = IsSecureEventInputEnabled()
    }

    func promptAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        refresh()
    }

    func promptScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
        refresh()
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
