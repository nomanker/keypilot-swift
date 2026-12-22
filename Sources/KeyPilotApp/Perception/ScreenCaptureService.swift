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

/// Modern ScreenCaptureKit window/display capture service for Channel B (OCR) & Channel C (Vision Icons).
/// Gracefully returns `nil` if Screen Recording permission is not granted yet.
final class ScreenCaptureService: @unchecked Sendable {
    func captureActiveWindow(for context: AppContext) async -> CapturedScreenFrame? {
        guard CGPreflightScreenCaptureAccess() else { return nil }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)

            // Prefer exact matching window of the frontmost app
            let targetWindow = content.windows.first { win in
                win.owningApplication?.processID == context.pid
                    && win.isOnScreen
                    && win.frame.width >= 80
                    && win.frame.height >= 60
                    && (context.windowFrame.isEmpty || ScreenRect(win.frame).iou(with: context.windowFrame) > 0.35)
            } ?? content.windows.first { win in
                win.owningApplication?.processID == context.pid
                    && win.isOnScreen
                    && win.frame.width >= 120
                    && win.frame.height >= 80
            }

            let filter: SCContentFilter
            let captureRect: ScreenRect
            if let win = targetWindow {
                filter = SCContentFilter(desktopIndependentWindow: win)
                captureRect = ScreenRect(win.frame)
            } else if let display = content.displays.first(where: { ScreenRect($0.frame).contains(context.windowFrame.center) }) ?? content.displays.first {
                // Exclude KeyPilot's own overlay windows from capture
                let ownPid = ProcessInfo.processInfo.processIdentifier
                let ownWindows = content.windows.filter { $0.owningApplication?.processID == ownPid }
                filter = SCContentFilter(display: display, excludingWindows: ownWindows)
                captureRect = ScreenRect(display.frame)
            } else {
                return nil
            }

            let config = SCStreamConfiguration()
            // Cap capture to 1x logical points (sufficient for crisp OCR & icons while 4x faster than 2x Retina)
            config.width = max(64, min(2560, Int(captureRect.width)))
            config.height = max(64, min(1600, Int(captureRect.height)))
            config.showsCursor = false
            config.capturesAudio = false

            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let hash = computePerceptualHash(image)
            return CapturedScreenFrame(image: image, quartzFrame: captureRect, perceptualHash: hash)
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
