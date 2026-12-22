import Foundation

/// Smoothly interpolated mouse drag trajectory from source to destination.
public struct DragTrajectory: Equatable, Sendable {
    public let source: ScreenPoint
    public let destination: ScreenPoint
    public let waypoints: [ScreenPoint]
    public let stepDelayMs: Int

    public init(source: ScreenPoint, destination: ScreenPoint, waypoints: [ScreenPoint], stepDelayMs: Int) {
        self.source = source
        self.destination = destination
        self.waypoints = waypoints
        self.stepDelayMs = stepDelayMs
    }
}

/// Two-step Pick & Drop state machine replacing awkward hold-and-drag gestures with 2 clean selections.
public struct PickDropStateMachine: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case awaitingSource
        case awaitingDestination(source: ScreenPoint, label: String)
    }

    public private(set) var phase: Phase = .idle

    public init() {}

    public mutating func begin() {
        phase = .awaitingSource
    }

    public mutating func cancel() {
        phase = .idle
    }

    /// Supply a selected point (from a hint badge or spatial grid).
    /// First call picks the source; second call returns the complete smooth `DragTrajectory` and resets.
    public mutating func selectPoint(_ point: ScreenPoint, label: String = "") -> DragTrajectory? {
        switch phase {
        case .idle, .awaitingSource:
            phase = .awaitingDestination(source: point, label: label)
            return nil
        case .awaitingDestination(let source, _):
            phase = .idle
            return Self.buildTrajectory(from: source, to: point)
        }
    }

    /// Generates smooth ease-in-out waypoints so Finder, Electron, browsers, and WeChat reliably register drags.
    public static func buildTrajectory(
        from source: ScreenPoint,
        to destination: ScreenPoint,
        steps: Int = 18,
        totalDurationMs: Int = 180
    ) -> DragTrajectory {
        let clampedSteps = max(4, steps)
        var points: [ScreenPoint] = []
        points.reserveCapacity(clampedSteps + 1)

        for i in 0...clampedSteps {
            let t = Double(i) / Double(clampedSteps)
            // Cubic ease-in-out
            let eased = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
            let x = source.x + (destination.x - source.x) * eased
            let y = source.y + (destination.y - source.y) * eased
            points.append(ScreenPoint(x: x, y: y))
        }

        let delay = max(4, totalDurationMs / clampedSteps)
        return DragTrajectory(
            source: source,
            destination: destination,
            waypoints: points,
            stepDelayMs: delay
        )
    }
}
