import CoreGraphics
import CoreImage
import CoreML
import Foundation
import KeyPilotCore
import Vision

/// Channel C: On-device Visual Icon & Non-Text UI Control Detector.
/// Combines:
/// 1. Optional user-supplied CoreML UI model (`~/.config/keypilot/models/ui-detector.mlpackage`)
/// 2. Apple Vision `VNDetectRectanglesRequest` (crisp bordered buttons, inputs, cards, sliders)
/// 3. Chrome-band-scoped icon detector (top toolbar, edge icon rails, bottom bar) that strictly
///    excludes OCR text lines so it NEVER spams false badges over terminal/document prose!
final class VisionIconDetector: @unchecked Sendable {
    private let coreMLModel: VNCoreMLModel?

    static var defaultCustomModelURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/keypilot/models/ui-detector.mlpackage")
    }

    init(customModelURL: URL = VisionIconDetector.defaultCustomModelURL) {
        if FileManager.default.fileExists(atPath: customModelURL.path),
           let compiled = try? MLModel.compileModel(at: customModelURL),
           let mlModel = try? MLModel(contentsOf: compiled),
           let vnModel = try? VNCoreMLModel(for: mlModel) {
            self.coreMLModel = vnModel
        } else {
            self.coreMLModel = nil
        }
    }

    func detect(frame: CapturedScreenFrame, excludingOCRRects: [ScreenRect] = []) -> [UIElement] {
        var detected: [UIElement] = []

        // 1. Optional CoreML OmniParser/YOLO UI detector if installed
        if let coreMLModel {
            detected.append(contentsOf: runCoreMLDetector(model: coreMLModel, frame: frame))
        }

        // 2. Built-in Vision rectangle UI detector (bordered buttons, inputs, pills, sliders)
        detected.append(contentsOf: runVisionRectangleDetector(frame: frame))

        // 3. Chrome-scoped icon blob detector (ONLY top toolbar/tab bar, narrow edge rails, bottom bar)
        //    strictly skipping any cluster embedded in or right next to an OCR text line!
        detected.append(contentsOf: runChromeIconDetector(frame: frame, excludingOCRRects: excludingOCRRects))

        return detected
    }

    private func runCoreMLDetector(model: VNCoreMLModel, frame: CapturedScreenFrame) -> [UIElement] {
        let req = VNCoreMLRequest(model: model)
        req.imageCropAndScaleOption = .scaleFill
        let handler = VNImageRequestHandler(cgImage: frame.image, options: [:])
        guard (try? handler.perform([req])) != nil,
              let objects = req.results as? [VNRecognizedObjectObservation] else {
            return []
        }

        let originX = frame.quartzFrame.minX
        let originY = frame.quartzFrame.minY
        let w = frame.quartzFrame.width
        let h = frame.quartzFrame.height

        return objects.enumerated().compactMap { idx, obs in
            guard obs.confidence >= 0.35 else { return nil }
            let box = obs.boundingBox
            let rect = ScreenRect(
                x: originX + Double(box.origin.x) * w,
                y: originY + Double(1.0 - box.origin.y - box.size.height) * h,
                width: Double(box.size.width) * w,
                height: Double(box.size.height) * h
            )
            let label = obs.labels.first?.identifier ?? ""
            let role: UIElementRole = label.lowercased().contains("slider") ? .slider : .icon
            return UIElement(
                id: "coreml-\(idx)",
                channel: .visionIcon,
                role: role,
                frame: rect,
                title: "",
                isSlider: role == .slider,
                confidence: Double(obs.confidence)
            )
        }
    }

    private func runVisionRectangleDetector(frame: CapturedScreenFrame) -> [UIElement] {
        let req = VNDetectRectanglesRequest()
        req.maximumObservations = 36
        req.minimumConfidence = 0.62
        req.minimumAspectRatio = 0.08
        req.maximumAspectRatio = 1.0
        req.minimumSize = 0.015
        req.quadratureTolerance = 10.0

        let handler = VNImageRequestHandler(cgImage: frame.image, options: [:])
        guard (try? handler.perform([req])) != nil,
              let rects = req.results else {
            return []
        }

        let originX = frame.quartzFrame.minX
        let originY = frame.quartzFrame.minY
        let w = frame.quartzFrame.width
        let h = frame.quartzFrame.height

        return rects.enumerated().compactMap { idx, obs in
            let box = obs.boundingBox
            let rw = Double(box.size.width) * w
            let rh = Double(box.size.height) * h
            // Keep realistic button/tab/input/slider rectangles, ignore huge panels & tiny artifacts
            guard rw >= 18, rh >= 14, rw <= 340, rh <= 64 else { return nil }
            let rect = ScreenRect(
                x: originX + Double(box.origin.x) * w,
                y: originY + Double(1.0 - box.origin.y - box.size.height) * h,
                width: rw,
                height: rh
            )
            let isLikelySlider = rw >= 90 && rh <= 18 && (rw / max(1, rh)) >= 6.0
            return UIElement(
                id: "vrect-\(idx)",
                channel: .visionIcon,
                role: isLikelySlider ? .slider : .button,
                frame: rect,
                title: "",
                isSlider: isLikelySlider,
                confidence: Double(obs.confidence)
            )
        }
    }

    /// Detects isolated standalone icons ONLY inside UI chrome strips (top bar, narrow left/right rails, bottom bar)
    /// and strictly rejects anything overlapping or adjacent on the same line as an OCR text label.
    private func runChromeIconDetector(frame: CapturedScreenFrame, excludingOCRRects: [ScreenRect]) -> [UIElement] {
        let gridW = max(32, min(320, Int(frame.quartzFrame.width / 4.0)))
        let gridH = max(32, min(200, Int(frame.quartzFrame.height / 4.0)))
        guard gridW >= 16, gridH >= 16 else { return [] }

        var gray = [UInt8](repeating: 0, count: gridW * gridH)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &gray,
            width: gridW,
            height: gridH,
            bitsPerComponent: 8,
            bytesPerRow: gridW,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return []
        }
        ctx.interpolationQuality = .medium
        ctx.draw(frame.image, in: CGRect(x: 0, y: 0, width: gridW, height: gridH))

        var edge = [Bool](repeating: false, count: gridW * gridH)
        let gradThreshold = 40
        for y in 1..<(gridH - 1) {
            let row = y * gridW
            for x in 1..<(gridW - 1) {
                let c = Int(gray[row + x])
                let gx = abs(Int(gray[row + x + 1]) - c) + abs(c - Int(gray[row + x - 1]))
                let gy = abs(Int(gray[row + gridW + x]) - c) + abs(c - Int(gray[row - gridW + x]))
                if gx + gy >= gradThreshold {
                    edge[row + x] = true
                }
            }
        }

        let wf = frame.quartzFrame
        let scaleX = wf.width / Double(gridW)
        let scaleY = wf.height / Double(gridH)
        var visited = [Bool](repeating: false, count: gridW * gridH)
        var icons: [UIElement] = []
        var stack: [(Int, Int)] = []
        stack.reserveCapacity(128)

        for y in 1..<(gridH - 1) {
            for x in 1..<(gridW - 1) {
                let startIdx = y * gridW + x
                if !edge[startIdx] || visited[startIdx] { continue }

                var minX = x, maxX = x, minY = y, maxY = y
                var pixelCount = 0
                stack.removeAll(keepingCapacity: true)
                stack.append((x, y))
                visited[startIdx] = true

                while let (cx, cy) = stack.popLast() {
                    pixelCount += 1
                    if cx < minX { minX = cx }
                    if cx > maxX { maxX = cx }
                    if cy < minY { minY = cy }
                    if cy > maxY { maxY = cy }
                    if pixelCount > 160 { break }

                    for ny in max(1, cy - 1)...min(gridH - 2, cy + 1) {
                        let nRow = ny * gridW
                        for nx in max(1, cx - 1)...min(gridW - 2, cx + 1) {
                            let nIdx = nRow + nx
                            if edge[nIdx] && !visited[nIdx] {
                                visited[nIdx] = true
                                stack.append((nx, ny))
                            }
                        }
                    }
                }

                guard pixelCount >= 5, pixelCount <= 120 else { continue }
                let bw = Double(maxX - minX + 1) * scaleX
                let bh = Double(maxY - minY + 1) * scaleY
                guard bw >= 14, bh >= 14, bw <= 44, bh <= 44 else { continue }
                let aspect = bw / max(1.0, bh)
                guard aspect >= 0.55 && aspect <= 1.8 else { continue }

                let rect = ScreenRect(
                    x: wf.minX + Double(minX) * scaleX,
                    y: wf.minY + Double(minY) * scaleY,
                    width: bw,
                    height: bh
                )

                // ONLY keep icon blobs inside UI chrome strips (top 72pt, bottom 48pt, or narrow 56pt left/right edge rails)
                let inTopChrome = (rect.center.y - wf.minY) <= 72.0
                let inBottomChrome = (wf.maxY - rect.center.y) <= 48.0
                let inEdgeIconRail = (rect.center.x - wf.minX) <= 56.0 || (wf.maxX - rect.center.x) <= 56.0
                guard inTopChrome || inBottomChrome || inEdgeIconRail else { continue }

                // Reject any blob embedded in or directly beside an OCR text label (e.g. sidebar status dots `●` next to text)
                let nearText = excludingOCRRects.contains { textRect in
                    let sameRow = abs(textRect.center.y - rect.center.y) <= max(12.0, textRect.height * 0.85)
                    let horizNear = rect.maxX >= textRect.minX - 24.0 && rect.minX <= textRect.maxX + 16.0
                    return (sameRow && horizNear) || rect.iou(with: textRect) > 0.10
                }
                if nearText { continue }

                icons.append(
                    UIElement(
                        id: "vicon-\(icons.count)",
                        channel: .visionIcon,
                        role: .icon,
                        frame: rect,
                        title: "",
                        confidence: 0.65
                    )
                )
                if icons.count >= 28 { return icons }
            }
        }
        return icons
    }
}
