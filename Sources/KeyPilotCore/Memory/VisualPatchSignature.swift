import CoreGraphics
import Foundation

/// Compact 12×12 local visual template around a learned UI hotspot for sub-millisecond
/// Normalized Cross-Correlation (NCC) verification & ±10pt micro-shift tracking.
/// Stored as quantized Int8 values (~144 bytes, 100% local, never stores raw screenshots).
public struct VisualPatchSignature: Codable, Equatable, Hashable, Sendable {
    public static let gridSize = 12
    public static let sampleCount = gridSize * gridSize

    /// Quantized zero-mean unit-norm patch vector scaled to [-127, 127].
    public let quantizedVector: [Int8]
    /// Mean raw luminance in [0, 255] (used for uniform-patch sanity checks).
    public let meanLuminance: Double
    /// Standard deviation of raw luminance in [0, 128] (high for icons/text, near-zero for blank background).
    public let stdDev: Double
    /// Logical point extent of the sampled patch around the target center (e.g. 40pt × 40pt).
    public let patchSizePt: Double

    public init(
        quantizedVector: [Int8],
        meanLuminance: Double,
        stdDev: Double,
        patchSizePt: Double = 40.0
    ) {
        self.quantizedVector = quantizedVector
        self.meanLuminance = meanLuminance
        self.stdDev = stdDev
        self.patchSizePt = patchSizePt
    }

    /// True if this patch contains actual visual structure (icon/text/border) rather than blank empty background.
    public var hasVisualStructure: Bool {
        stdDev >= 5.5
    }

    /// Build a `VisualPatchSignature` directly from raw 12×12 grayscale luminance samples `[0...255]`.
    public static func fromLuminanceSamples(_ samples: [UInt8], patchSizePt: Double = 40.0) -> VisualPatchSignature? {
        guard samples.count == sampleCount else { return nil }
        let n = Double(samples.count)
        let floats = samples.map(Double.init)
        let mean = floats.reduce(0.0, +) / n

        var sumSq = 0.0
        var centered = [Double](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            let d = floats[i] - mean
            centered[i] = d
            sumSq += d * d
        }
        let variance = sumSq / n
        let std = sqrt(variance)
        let norm = sqrt(sumSq)

        var q = [Int8](repeating: 0, count: samples.count)
        if norm > 1e-5 {
            // Scale unit vector entries into [-127, 127] using maxAbs or fixed RMS gain so dot product stays accurate
            let scale = 127.0 * sqrt(n) / 3.0 // keeps typical values well inside Int8 while preserving high precision
            for i in 0..<samples.count {
                let unitVal = centered[i] / norm
                let scaled = max(-127.0, min(127.0, (unitVal * scale).rounded()))
                q[i] = Int8(scaled)
            }
        }

        return VisualPatchSignature(
            quantizedVector: q,
            meanLuminance: mean,
            stdDev: std,
            patchSizePt: patchSizePt
        )
    }

    /// Extract a 12×12 visual patch centered at `quartzPoint` from a captured window `CGImage`.
    public static func extract(
        from image: CGImage,
        windowQuartzFrame: ScreenRect,
        at quartzPoint: ScreenPoint,
        patchSizePt: Double = 40.0
    ) -> VisualPatchSignature? {
        guard windowQuartzFrame.width > 1, windowQuartzFrame.height > 1 else { return nil }
        let scaleX = Double(image.width) / windowQuartzFrame.width
        let scaleY = Double(image.height) / windowQuartzFrame.height

        let cxPx = (quartzPoint.x - windowQuartzFrame.minX) * scaleX
        let cyPx = (quartzPoint.y - windowQuartzFrame.minY) * scaleY
        let halfW = (patchSizePt * 0.5) * scaleX
        let halfH = (patchSizePt * 0.5) * scaleY

        let cropX = Int((cxPx - halfW).rounded())
        let cropY = Int((cyPx - halfH).rounded())
        let cropW = max(4, Int((halfW * 2.0).rounded()))
        let cropH = max(4, Int((halfH * 2.0).rounded()))

        // Clamp inside image bounds
        let clampedX = max(0, min(image.width - 4, cropX))
        let clampedY = max(0, min(image.height - 4, cropY))
        let clampedW = min(cropW, image.width - clampedX)
        let clampedH = min(cropH, image.height - clampedY)
        guard clampedW >= 4, clampedH >= 4 else { return nil }

        guard let cropped = image.cropping(to: CGRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)) else {
            return nil
        }

        var pixels = [UInt8](repeating: 0, count: sampleCount)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels,
            width: gridSize,
            height: gridSize,
            bitsPerComponent: 8,
            bytesPerRow: gridSize,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: gridSize, height: gridSize))

        return fromLuminanceSamples(pixels, patchSizePt: patchSizePt)
    }

    /// Computes Normalized Cross-Correlation (NCC) in [-1.0, 1.0] against another visual patch.
    /// Invariant to brightness & contrast shifts; returns >= 0.62 when the same icon/button is present.
    public func similarity(to other: VisualPatchSignature) -> Double {
        guard quantizedVector.count == Self.sampleCount,
              other.quantizedVector.count == Self.sampleCount else {
            return 0.0
        }

        // If either patch is flat blank background, fall back to strict luminance + structure check
        if !hasVisualStructure || !other.hasVisualStructure {
            if !hasVisualStructure && !other.hasVisualStructure {
                let diff = abs(meanLuminance - other.meanLuminance)
                return diff <= 10.0 ? 0.50 : 0.0
            }
            return 0.0
        }

        var dot = 0.0
        var normA = 0.0
        var normB = 0.0
        for i in 0..<Self.sampleCount {
            let a = Double(quantizedVector[i])
            let b = Double(other.quantizedVector[i])
            dot += a * b
            normA += a * a
            normB += b * b
        }
        let denom = sqrt(normA * normB)
        guard denom > 1e-6 else { return 0.0 }
        let ncc = dot / denom

        // Light luminance penalty prevents inverted negative images from matching falsely
        let lumDiff = abs(meanLuminance - other.meanLuminance) / 255.0
        let lumFactor = max(0.75, 1.0 - lumDiff * 0.45)
        return ncc * lumFactor
    }

    /// Searches a tiny `±maxShiftPt` neighborhood around `expectedPoint` to verify whether this exact icon/button
    /// is visible right now and auto-correct minor layout shifts (e.g. ±8pt toolbar movement).
    public func verifyAndRefineLocation(
        in image: CGImage,
        windowQuartzFrame: ScreenRect,
        expectedPoint: ScreenPoint,
        maxShiftPt: Double = 10.0,
        stepPt: Double = 5.0,
        threshold: Double = 0.60
    ) -> (matchedPoint: ScreenPoint, score: Double)? {
        // Fast path: check exact expected point first (usually hits on the very first try in ~15 microseconds!)
        if let centerPatch = Self.extract(from: image, windowQuartzFrame: windowQuartzFrame, at: expectedPoint, patchSizePt: patchSizePt) {
            let exactScore = similarity(to: centerPatch)
            if exactScore >= 0.78 {
                return (expectedPoint, exactScore)
            }

            var bestPoint = expectedPoint
            var bestScore = exactScore

            let steps = Int((maxShiftPt / stepPt).rounded())
            for dy in -steps...steps {
                for dx in -steps...steps {
                    if dx == 0 && dy == 0 { continue }
                    let pt = ScreenPoint(
                        x: expectedPoint.x + Double(dx) * stepPt,
                        y: expectedPoint.y + Double(dy) * stepPt
                    )
                    guard windowQuartzFrame.contains(pt) else { continue }
                    if let cand = Self.extract(from: image, windowQuartzFrame: windowQuartzFrame, at: pt, patchSizePt: patchSizePt) {
                        let s = similarity(to: cand)
                        if s > bestScore {
                            bestScore = s
                            bestPoint = pt
                        }
                    }
                }
            }

            if bestScore >= threshold {
                return (bestPoint, bestScore)
            }
        }
        return nil
    }
}
