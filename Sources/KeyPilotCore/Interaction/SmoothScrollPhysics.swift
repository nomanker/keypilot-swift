import Foundation

/// A single frame delta for 60Hz inertial scroll synthesis.
public struct ScrollFrameImpulse: Equatable, Sendable {
    public let deltaX: Double
    public let deltaY: Double
    public let delayMs: Int

    public init(deltaX: Double, deltaY: Double, delayMs: Int) {
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.delayMs = delayMs
    }
}

/// Generates trackpad-like smooth momentum scroll frames instead of jarring single-step jumps.
public final class SmoothScrollPhysics: Sendable {
    public init() {}

    /// Generates a decaying sequence of pixel scroll deltas totaling approximately `totalPixels`.
    /// Positive `dy` scrolls up (content moves down), negative `dy` scrolls down (natural scroll delta).
    public func momentumBurst(
        dx: Double,
        dy: Double,
        speedMultiplier: Double = 1.0,
        frameCount: Int = 14,
        frameIntervalMs: Int = 12
    ) -> [ScrollFrameImpulse] {
        let count = max(1, frameCount)
        let decay = 0.80
        var weights: [Double] = []
        weights.reserveCapacity(count)

        var w = 1.0
        var sum = 0.0
        for _ in 0..<count {
            weights.append(w)
            sum += w
            w *= decay
        }

        let targetX = dx * speedMultiplier
        let targetY = dy * speedMultiplier

        return weights.map { weight in
            let ratio = sum > 0 ? weight / sum : 0
            return ScrollFrameImpulse(
                deltaX: targetX * ratio,
                deltaY: targetY * ratio,
                delayMs: frameIntervalMs
            )
        }
    }
}
