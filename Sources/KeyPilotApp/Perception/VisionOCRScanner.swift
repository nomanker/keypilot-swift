import CoreGraphics
import CoreImage
import Foundation
import KeyPilotCore
import Vision

/// Channel B: High-speed on-device Apple Vision OCR scanner tuned for BOTH light and dark-mode Chinese + English UIs.
/// Uses zero-copy `CGImage.cropping(to:)` on UI chrome strips (Top Tab/Toolbar, Left Sidebar, Bottom Bar)
/// with dark-mode contrast boosting and progressive streaming so UI tabs & sidebars never wait for slow terminal/document bodies.
final class VisionOCRScanner: @unchecked Sendable {
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Fast UI-chrome scan (Top bar, Left sidebar, Bottom bar) with optional progressive callback after Top bar finishes.
    /// Avoids scanning dense center terminal/prose bodies during Hint Mode so latency drops dramatically.
    func scanChrome(
        frame: CapturedScreenFrame,
        onPartialTopBar: (@Sendable ([UIElement]) -> Void)? = nil
    ) -> [UIElement] {
        let isDark = isDarkImage(frame.image)
        let imgW = frame.image.width
        let imgH = frame.image.height
        guard imgW >= 32, imgH >= 32 else { return [] }

        // Crop rectangles in CGImage top-left pixel coordinates
        let topH = max(24, Int((Double(imgH) * 0.085).rounded()))
        let leftW = max(40, Int((Double(imgW) * 0.21).rounded()))
        let botH = max(24, Int((Double(imgH) * 0.075).rounded()))
        let leftY = max(0, Int((Double(imgH) * 0.07).rounded()))
        let leftH = max(24, imgH - leftY - botH + 12)

        let topRect = CGRect(x: 0, y: 0, width: imgW, height: min(imgH, topH))
        let leftRect = CGRect(x: 0, y: leftY, width: min(imgW, leftW), height: min(imgH - leftY, leftH))
        let botRect = CGRect(x: 0, y: max(0, imgH - botH), width: imgW, height: min(imgH, botH))

        // 1. Scan Top bar FIRST (fast: ~150-220ms) and optionally stream immediately!
        let topItems = scanCroppedStrip(
            fullImage: frame.image,
            pixelCrop: topRect,
            quartzFrame: frame.quartzFrame,
            stripIndex: 0,
            boostDark: isDark
        )
        if let onPartialTopBar, !topItems.isEmpty {
            onPartialTopBar(topItems)
        }

        // 2. Scan Left sidebar + Bottom bar (runs on ANE cleanly right after top bar)
        let leftItems = scanCroppedStrip(
            fullImage: frame.image,
            pixelCrop: leftRect,
            quartzFrame: frame.quartzFrame,
            stripIndex: 1,
            boostDark: isDark
        )
        let botItems = scanCroppedStrip(
            fullImage: frame.image,
            pixelCrop: botRect,
            quartzFrame: frame.quartzFrame,
            stripIndex: 2,
            boostDark: isDark
        )

        return topItems + leftItems + botItems
    }

    /// Full-window accurate scan used ONLY on demand (e.g. OCR Text-Block Copy `.` mode or non-AX center dialogs).
    func scanFullWindow(frame: CapturedScreenFrame) -> [UIElement] {
        let isDark = isDarkImage(frame.image)
        let fullRect = CGRect(x: 0, y: 0, width: frame.image.width, height: frame.image.height)
        return scanCroppedStrip(
            fullImage: frame.image,
            pixelCrop: fullRect,
            quartzFrame: frame.quartzFrame,
            stripIndex: 9,
            boostDark: isDark,
            minTextHeight: 0.008
        )
    }

    private func scanCroppedStrip(
        fullImage: CGImage,
        pixelCrop: CGRect,
        quartzFrame: ScreenRect,
        stripIndex: Int,
        boostDark: Bool,
        minTextHeight: Float? = nil
    ) -> [UIElement] {
        guard let rawCrop = fullImage.cropping(to: pixelCrop) else { return [] }
        let inputImage = boostDark ? boostDarkContrast(rawCrop) : rawCrop

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        // Adjust minimumTextHeight relative to the cropped strip height so small 11pt labels stay crisp
        let computedMinH = minTextHeight ?? Float(max(0.012, min(0.14, 10.0 / max(40.0, pixelCrop.height))))
        request.minimumTextHeight = computedMinH

        let handler = VNImageRequestHandler(cgImage: inputImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        guard let observations = request.results else { return [] }
        let fullW = Double(fullImage.width)
        let fullH = Double(fullImage.height)
        guard fullW > 0, fullH > 0 else { return [] }

        // Map cropped strip coordinates back into Quartz window top-left coordinates
        let stripQuartzX = quartzFrame.minX + (Double(pixelCrop.origin.x) / fullW) * quartzFrame.width
        let stripQuartzY = quartzFrame.minY + (Double(pixelCrop.origin.y) / fullH) * quartzFrame.height
        let stripQuartzW = (Double(pixelCrop.size.width) / fullW) * quartzFrame.width
        let stripQuartzH = (Double(pixelCrop.size.height) / fullH) * quartzFrame.height

        var results: [UIElement] = []
        results.reserveCapacity(observations.count)

        for (idx, obs) in observations.enumerated() {
            guard let top = obs.topCandidates(1).first else { continue }
            let text = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, top.confidence >= 0.28 else { continue }

            // Vision boundingBox is normalized [0, 1] bottom-left inside the cropped strip
            let b = obs.boundingBox
            let rx = stripQuartzX + Double(b.origin.x) * stripQuartzW
            let ry = stripQuartzY + Double(1.0 - b.origin.y - b.size.height) * stripQuartzH
            let rw = Double(b.size.width) * stripQuartzW
            let rh = Double(b.size.height) * stripQuartzH

            guard rw >= 8, rh >= 7 else { continue }

            let isFullBodyScan = (stripIndex == 9)
            let inferredRole: UIElementRole = (!isFullBodyScan && text.count <= 28) ? .button : .textBlock

            results.append(
                UIElement(
                    id: "ocr-\(stripIndex)-\(idx)",
                    channel: .ocr,
                    role: inferredRole,
                    frame: ScreenRect(x: rx, y: ry, width: rw, height: rh),
                    title: text,
                    confidence: Double(top.confidence)
                )
            )
        }
        return results
    }

    private func boostDarkContrast(_ image: CGImage) -> CGImage {
        let ci = CIImage(cgImage: image).applyingFilter("CIColorControls", parameters: [
            kCIInputContrastKey: 1.42,
            kCIInputBrightnessKey: 0.06
        ])
        return ciContext.createCGImage(ci, from: ci.extent) ?? image
    }

    private func isDarkImage(_ image: CGImage) -> Bool {
        let w = 16
        let h = 16
        var pixels = [UInt8](repeating: 0, count: w * h)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return false
        }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let sum = pixels.reduce(0) { $0 + Int($1) }
        return Double(sum) / Double(w * h * 255) < 0.38
    }
}
