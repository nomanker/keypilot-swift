import Foundation

/// High-level lifecycle transitions produced by `QuasimodeStateMachine`.
public enum ActivationTransition: Equatable, Sendable {
    case none
    case startHoldTimer(delayMs: Int)
    case cancelHoldTimer
    case activate(isLatched: Bool, initialMode: KeyPilotMode)
    case deactivate
}

/// Manages the Right-Command Quasimode (hold-to-activate, release-to-exit) AND Option+Space toggle mode
/// cleanly without breaking normal macOS Command shortcuts (like quick Cmd+C / Cmd+V / Cmd+Tab).
public struct QuasimodeStateMachine: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case idle
        /// Trigger modifier is down, waiting `holdActivationDelayMs` to confirm user wants Quasimode rather than Cmd+X.
        case armingHold
        /// Quasimode is live; releasing the modifier deactivates cleanly.
        case activeQuasimode
        /// Latched via Option+Space (or promoted from Quasimode); stays live until Esc or Option+Space.
        case activeLatched
        /// User pressed a regular key before hold timer elapsed (e.g. RightCmd+C), so let OS handle shortcut until release.
        case suppressedUntilRelease
    }

    public private(set) var state: State = .idle
    public var triggerMode: TriggerMode
    public var holdDelayMs: Int

    public init(
        triggerMode: TriggerMode = .rightCommandHoldAndOptionSpace,
        holdDelayMs: Int = 115
    ) {
        self.triggerMode = triggerMode
        self.holdDelayMs = holdDelayMs
    }

    public var isActive: Bool {
        state == .activeQuasimode || state == .activeLatched
    }

    /// Called when the configured Quasimode modifier (Right Command or Right Option) is pressed down alone.
    public mutating func triggerModifierDown() -> ActivationTransition {
        guard triggerMode != .optionSpaceToggleOnly else { return .none }
        switch state {
        case .idle:
            state = .armingHold
            return .startHoldTimer(delayMs: holdDelayMs)
        case .activeLatched:
            return .none
        case .armingHold, .activeQuasimode, .suppressedUntilRelease:
            return .none
        }
    }

    /// Called when the configured Quasimode modifier is released.
    public mutating func triggerModifierUp() -> ActivationTransition {
        switch state {
        case .armingHold:
            state = .idle
            return .cancelHoldTimer
        case .activeQuasimode:
            state = .idle
            return .deactivate
        case .suppressedUntilRelease:
            state = .idle
            return .none
        case .idle, .activeLatched:
            return .none
        }
    }

    /// Called when the hold timer elapses while the modifier is still held down.
    public mutating func holdTimerFired() -> ActivationTransition {
        guard state == .armingHold else { return .none }
        state = .activeQuasimode
        return .activate(isLatched: false, initialMode: .hint)
    }

    /// Called when any non-modifier key is pressed while the modifier is still in `.armingHold`.
    /// Cancels Quasimode so standard shortcuts like RightCmd+C pass through normally!
    public mutating func otherKeyPressedDuringArming() -> ActivationTransition {
        guard state == .armingHold else { return .none }
        state = .suppressedUntilRelease
        return .cancelHoldTimer
    }

    /// Called when Option+Space is pressed.
    public mutating func toggleShortcutPressed() -> ActivationTransition {
        switch state {
        case .idle, .armingHold, .suppressedUntilRelease:
            state = .activeLatched
            return .activate(isLatched: true, initialMode: .hint)
        case .activeQuasimode:
            // Promote current hold session into latched session so user can release modifier!
            state = .activeLatched
            return .none
        case .activeLatched:
            state = .idle
            return .deactivate
        }
    }

    /// Called when Escape is pressed or an action finishes and requests dismissal.
    public mutating func forceDismiss() -> ActivationTransition {
        switch state {
        case .idle:
            return .none
        case .armingHold:
            state = .suppressedUntilRelease
            return .cancelHoldTimer
        case .activeQuasimode:
            // Keep suppressed until user lets go of modifier so it doesn't immediately re-trigger.
            state = .suppressedUntilRelease
            return .deactivate
        case .activeLatched:
            state = .idle
            return .deactivate
        case .suppressedUntilRelease:
            return .none
        }
    }
}
