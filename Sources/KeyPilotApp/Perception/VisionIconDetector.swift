import CoreGraphics
import CoreImage
import CoreML
import Foundation
import KeyPilotCore
import Vision

/// Channel C: On-device Visual Icon & Non-Text UI Control Detector.
/// Combines:
/// 1. Optional user-supplied CoreML UI model (`~/.config/keypilot/models/ui-detector.mlpackage`, e.g. OmniParser/YOLO-UI)
/// 2. Apple Vision `VNDetectRectanglesRequest` (buttons, checkboxes, inputs, sliders)
/// 3. Fast local edge-energy connected-component icon finder for standalone icons (×, ⚙, 🔍, avatars, play/pause)
///    with zero external model downloads required!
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

    func detect(frame: CapturedScreenFrame) -> [UIElement] {
        var detected: [UIElement] = []

        // 1. Optional CoreML OmniParser/YOLO UI detector if user installed one
        if let coreMLModel {
            detected.append(contentsOf: runCoreMLDetector(model: coreMLModel, frame: frame))
        }

        // 2. Built-in Vision rectangle UI detector (buttons, inputs, cards, sliders)
        detected.append(contentsOf: runVisionRectangleDetector(frame: frame))

        // 3. Built-in lightweight edge-contrast icon cluster detector (catches unlabeled 16..56pt icons)
        detected.append(contentsOf: runFastIconBlobDetector(frame: frame))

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
        req.maximumObservations = 48
        req.minimumConfidence = 0.55
        req.minimumAspectRatio = 0.08
        req.maximumAspectRatio = 1.0
        req.minimumSize = 0.015
        req.quadratureTolerance = 12.0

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
            // Keep UI-sized rectangular controls (buttons, inputs, sliders), skip whole panes
            guard rw >= 14, rh >= 12, rw <= 420, rh <= 90 else { return nil }
            let rect = ScreenRect(
                x: originX + Double(box.origin.x) * w,
                y: originY + Double(1.0 - box.origin.y - box.size.height) * h,
                width: rw,
                height: rh
            )
            let isLikelySlider = rw >= 90 && rh <= 20 && (rw / max(1, rh)) >= 5.5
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

    /// Ultra-fast (~6ms) downsampled gradient connected-component detector for standalone unlabeled toolbar/sidebar icons.
    private func runFastIconBlobDetector(frame: CapturedScreenFrame) -> [UIElement] {
        // Downscale to a compact grid (1 cell = ~4pt) so BFS connected-components finishes in milliseconds.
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

        // Build binary edge mask where local gradient exceeds threshold (captures icons against solid toolbars/bars)
        var edge = [Bool](repeating: false, count: gridW * gridH)
        let gradThreshold = 34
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

        // 4-connected BFS clustering on edge cells
        var visited = [Bool](repeating: false, count: gridW * gridH)
        let scaleX = frame.quartzFrame.width / Double(gridW)
        let scaleY = frame.quartzFrame.height / Double(gridH)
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
                    if pixelCount > 220 { break } // Too big to be a compact icon

                    // Connect within 1-cell neighborhood (including diagonals so dashed icons merge cleanly)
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

                guard pixelCount >= 4, pixelCount <= 180 else { continue }
                let bw = Double(maxX - minX + 1) * scaleX
                let bh = Double(maxY - minY + 1) * scaleY
                // Filter to typical icon proportions: 14pt..58pt square-ish controls
                guard bw >= 14, bh >= 14, bw <= 58, bh <= 58 else { continue }
                let aspect = bw / max(1.0, bh)
                guard aspect >= 0.45 && aspect <= 2.2 else { continue }

                let rect = ScreenRect(
                    x: frame.quartzFrame.minX + Double(minX) * scaleX,
                    y: frame.quartzFrame.minY + Double(minY) * scaleY,
                    width: bw,
                    height: bh
                )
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
                if icons.count >= 64 { return icons }
            }
        }
        return icons
    }
}
