import CoreGraphics
import Foundation
import KeyPilotCore
import ScreenCaptureKit

/// Captured frame alongside its Quartz screen rect and a fast 64-bit perceptual digest for dirty-frame detection.
struct CapturedScreenFrame: Sendable {
    let image: CGImage
    let quartzFrame: ScreenRect
    let perceptualHash: UInt64
}

/// Modern ScreenCaptureKit display-region capture service for Channel B (OCR) & Channel C (Vision Icons).
/// Captures the active display cropped via `sourceRect` to the focused window (excluding KeyPilot's own overlay),
/// guaranteeing pixel-exact 1:1 Quartz coordinates with ZERO window drop-shadow offset AND capturing popovers/menus!
final class ScreenCaptureService: @unchecked Sendable {
    func captureActiveWindow(for context: AppContext) async -> CapturedScreenFrame? {
        guard CGPreflightScreenCaptureAccess() else { return nil }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let ownPid = ProcessInfo.processInfo.processIdentifier
            let ownWindows = content.windows.filter { $0.owningApplication?.processID == ownPid }

            // Find the display containing the active window
            let targetDisplay = content.displays.first(where: {
                ScreenRect($0.frame).contains(context.windowFrame.center)
            }) ?? content.displays.first

            guard let display = targetDisplay else { return nil }
            let displayRect = ScreenRect(display.frame)

            // Crop cleanly to the active window clamped inside the display bounds (no shadow margin distortion!)
            let clampedWindow: ScreenRect
            if !context.windowFrame.isEmpty {
                let inter = context.windowFrame.intersection(displayRect)
                clampedWindow = (inter.width >= 80 && inter.height >= 60) ? inter : displayRect
            } else {
                clampedWindow = displayRect
            }

            let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
            let config = SCStreamConfiguration()
            // sourceRect is relative to the display's top-left origin in logical points
            let localSourceRect = CGRect(
                x: clampedWindow.minX - displayRect.minX,
                y: clampedWindow.minY - displayRect.minY,
                width: clampedWindow.width,
                height: clampedWindow.height
            )
            config.sourceRect = localSourceRect
            config.scalesToFit = true
            config.showsCursor = false
            config.capturesAudio = false
            config.ignoreShadowsDisplay = true

            // Preserve exact aspect ratio (uniform scale <= 1.0 if window exceeds 1920px wide)
            let maxDim = 1920.0
            let scale = min(1.0, maxDim / max(1.0, max(clampedWindow.width, clampedWindow.height)))
            config.width = max(64, Int((clampedWindow.width * scale).rounded()))
            config.height = max(64, Int((clampedWindow.height * scale).rounded()))

            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let hash = computePerceptualHash(image)
            return CapturedScreenFrame(image: image, quartzFrame: clampedWindow, perceptualHash: hash)
        } catch {
            return nil
        }
    }

    /// Captures the ENTIRE active display (excluding KeyPilot's own overlay windows) so the Full-Screen Grid
    /// can extract and verify 12×12 local visual patches anywhere — inside windows, Dock, menu bar, or desktop.
    func captureFullDisplay(for context: AppContext) async -> CapturedScreenFrame? {
        guard CGPreflightScreenCaptureAccess() else { return nil }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let ownPid = ProcessInfo.processInfo.processIdentifier
            let ownWindows = content.windows.filter { $0.owningApplication?.processID == ownPid }

            let targetDisplay = content.displays.first(where: {
                ScreenRect($0.frame).contains(context.windowFrame.center)
            }) ?? content.displays.first(where: {
                ScreenRect($0.frame).iou(with: context.screenFrame) > 0.3
            }) ?? content.displays.first

            guard let display = targetDisplay else { return nil }
            let displayRect = ScreenRect(display.frame)

            let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
            let config = SCStreamConfiguration()
            config.sourceRect = CGRect(origin: .zero, size: display.frame.size)
            config.scalesToFit = true
            config.showsCursor = false
            config.capturesAudio = false
            config.ignoreShadowsDisplay = true

            let maxDim = 1920.0
            let scale = min(1.0, maxDim / max(1.0, max(displayRect.width, displayRect.height)))
            config.width = max(64, Int((displayRect.width * scale).rounded()))
            config.height = max(64, Int((displayRect.height * scale).rounded()))

            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let hash = computePerceptualHash(image)
            return CapturedScreenFrame(image: image, quartzFrame: displayRect, perceptualHash: hash)
        } catch {
            return nil
        }
    }

    /// Computes a fast 8×8 average-luminance dHash so the background pre-warmer skips unchanged frames.
    private func computePerceptualHash(_ image: CGImage) -> UInt64 {
        let w = 9
        let h = 8
        var pixels = [UInt8](repeating: 0, count: w * h)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return 0
        }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        var hash: UInt64 = 0
        var bit: UInt64 = 1
        for row in 0..<h {
            for col in 0..<8 {
                let left = pixels[row * w + col]
                let right = pixels[row * w + col + 1]
                if left > right {
                    hash |= bit
                }
                bit <<= 1
            }
        }
        return hash
    }
}
