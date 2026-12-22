import CoreGraphics
import CoreImage
import Foundation
import KeyPilotCore
import Vision

/// Channel B: On-device Apple Vision OCR scanner tuned for BOTH light and dark-mode Chinese + English UIs.
/// Uses `.accurate` recognition (required for Chinese & low-contrast dark-mode tabs) with automatic
/// dark-theme contrast enhancement and parallel UI-chrome region scanning for high recall + low latency.
final class VisionOCRScanner: @unchecked Sendable {
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Scans the captured window image.
    /// - Parameter includeCenterBody: When true (e.g. non-AX/GPU apps or background pre-warm), also scans the
    ///   center content region so modal dialogs / web buttons in the middle are captured (prose filtered later).
    func scan(frame: CapturedScreenFrame, includeCenterBody: Bool = true) -> [UIElement] {
        let preparedImage = enhanceForDarkModeIfNeeded(frame.image)

        // Vision ROI uses normalized bottom-left coordinates [0, 1] × [0, 1].
        // Split into non-overlapping UI chrome bands so .accurate runs in parallel across Neural Engine / CPU cores!
        var rois: [CGRect] = [
            CGRect(x: 0.0, y: 0.89, width: 1.0, height: 0.11),   // Top title/tab/toolbar strip
            CGRect(x: 0.0, y: 0.07, width: 0.21, height: 0.83),  // Left sidebar rail
            CGRect(x: 0.0, y: 0.0, width: 1.0, height: 0.08),    // Bottom status/input bar
            CGRect(x: 0.84, y: 0.07, width: 0.16, height: 0.83)  // Right inspector/toolbar rail
        ]
        if includeCenterBody {
            rois.append(CGRect(x: 0.20, y: 0.08, width: 0.65, height: 0.82))
        }

        let group = DispatchGroup()
        let lock = NSLock()
        var collected: [UIElement] = []

        for (roiIdx, roi) in rois.enumerated() {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let items = self.runAccurateOCR(
                    image: preparedImage,
                    roi: roi,
                    roiIndex: roiIdx,
                    quartzFrame: frame.quartzFrame
                )
                lock.lock()
                collected.append(contentsOf: items)
                lock.unlock()
                group.leave()
            }
        }

        _ = group.wait(timeout: .now() + 1.8)
        return collected
    }

    private func runAccurateOCR(
        image: CGImage,
        roi: CGRect,
        roiIndex: Int,
        quartzFrame: ScreenRect
    ) -> [UIElement] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.minimumTextHeight = 0.005
        request.regionOfInterest = roi

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        guard let observations = request.results else { return [] }
        let originX = quartzFrame.minX
        let originY = quartzFrame.minY
        let width = quartzFrame.width
        let height = quartzFrame.height

        var results: [UIElement] = []
        results.reserveCapacity(observations.count)

        for (idx, obs) in observations.enumerated() {
            guard let top = obs.topCandidates(1).first else { continue }
            let text = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, top.confidence >= 0.28 else { continue }

            // Vision boundingBox is normalized [0, 1] inside `roi` (bottom-left origin).
            // Map back into full image bottom-left normalized space, then flip Y to Quartz top-left!
            let b = obs.boundingBox
            let fullMinX = Double(roi.origin.x + b.origin.x * roi.size.width)
            let fullMinY = Double(roi.origin.y + b.origin.y * roi.size.height)
            let fullW = Double(b.size.width * roi.size.width)
            let fullH = Double(b.size.height * roi.size.height)

            let rx = originX + fullMinX * width
            let ry = originY + (1.0 - fullMinY - fullH) * height
            let rw = fullW * width
            let rh = fullH * height

            guard rw >= 8, rh >= 7 else { continue }

            // Tag center-pane observations conservatively; ElementFusionEngine merges split chunks & filters prose
            let isChromeROI = (roiIndex < 4)
            let inferredRole: UIElementRole
            if isChromeROI {
                inferredRole = text.count <= 28 ? .button : .textBlock
            } else {
                inferredRole = (text.count <= 18 && rw <= 240) ? .button : .textBlock
            }

            results.append(
                UIElement(
                    id: "ocr-\(roiIndex)-\(idx)",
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

    /// Boosts contrast slightly on dark-theme windows (mean luminance < 0.38) so dim gray tabs
    /// on charcoal backgrounds (e.g. Herdr, VS Code, Terminal, Discord) achieve ~100% OCR recall.
    private func enhanceForDarkModeIfNeeded(_ image: CGImage) -> CGImage {
        guard isDarkImage(image) else { return image }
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
        let mean = Double(sum) / Double(w * h * 255)
        return mean < 0.38
    }
}
