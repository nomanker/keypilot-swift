import CoreGraphics
import Foundation
import KeyPilotCore
import Vision

/// Channel B: On-device Apple Vision OCR scanner (zh-Hans + en-US).
/// Makes text labels clickable & searchable in ANY app (Electron, WeChat, games, remote desktops, images).
final class VisionOCRScanner: @unchecked Sendable {
    func scan(frame: CapturedScreenFrame, fastMode: Bool = true) -> [UIElement] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = fastMode ? .fast : .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.minimumTextHeight = 0.010

        let handler = VNImageRequestHandler(cgImage: frame.image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        guard let observations = request.results else { return [] }
        let originX = frame.quartzFrame.minX
        let originY = frame.quartzFrame.minY
        let width = frame.quartzFrame.width
        let height = frame.quartzFrame.height

        var results: [UIElement] = []
        results.reserveCapacity(observations.count)

        for (idx, obs) in observations.enumerated() {
            guard let top = obs.topCandidates(1).first else { continue }
            let text = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, top.confidence >= 0.35 else { continue }

            // Vision boundingBox uses normalized [0, 1] bottom-left origin; flip Y to Quartz top-left!
            let box = obs.boundingBox
            let rx = originX + Double(box.origin.x) * width
            let ry = originY + Double(1.0 - box.origin.y - box.size.height) * height
            let rw = Double(box.size.width) * width
            let rh = Double(box.size.height) * height

            guard rw >= 8, rh >= 8 else { continue }

            // Short text strings are likely buttons/tabs/links; long lines are text blocks
            let inferredRole: UIElementRole = text.count <= 24 ? .button : .textBlock
            results.append(
                UIElement(
                    id: "ocr-\(idx)",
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
}
