import Foundation

/// Precision keyboard controller for sliders, scrubbers, and video/audio progress bars.
public struct SliderControlState: Equatable, Sendable {
    public let element: UIElement
    /// Normalized progress in [0.0, 1.0].
    public private(set) var normalizedValue: Double

    public init(element: UIElement) {
        self.element = element
        if let v = element.sliderValue,
           let lo = element.sliderMin,
           let hi = element.sliderMax,
           hi > lo {
            self.normalizedValue = min(1.0, max(0.0, (v - lo) / (hi - lo)))
        } else {
            self.normalizedValue = 0.5
        }
    }

    public mutating func step(deltaPercent: Double) -> Double {
        normalizedValue = min(1.0, max(0.0, normalizedValue + deltaPercent / 100.0))
        return normalizedValue
    }

    /// Jump directly to 0%..90% via number keys 0..9 (or 100% via `=`/`$`).
    public mutating func jump(toNormalized value: Double) -> Double {
        normalizedValue = min(1.0, max(0.0, value))
        return normalizedValue
    }

    /// Screen coordinate corresponding to `normalizedValue` along the slider's primary axis.
    public var targetScreenPoint: ScreenPoint {
        let f = element.frame
        if f.width >= f.height {
            let x = f.minX + f.width * normalizedValue
            return ScreenPoint(x: x, y: f.center.y)
        } else {
            // Vertical slider: 0% at bottom, 100% at top
            let y = f.maxY - f.height * normalizedValue
            return ScreenPoint(x: f.center.x, y: y)
        }
    }

    /// Native AX value when min/max range is known.
    public var nativeAXValue: Double? {
        guard let lo = element.sliderMin, let hi = element.sliderMax, hi > lo else { return nil }
        return lo + (hi - lo) * normalizedValue
    }
}
