import Foundation

/// High-level lifecycle transitions produced by `QuasimodeStateMachine`.
public enum ActivationTransition: Equatable, Sendable {
    case none
    case startHoldTimer(delayMs: Int)
    case cancelHoldTimer
    case activate(isLatched: Bool, initialMode: KeyPilotMode)
    case deactivate
}

/// Manages single-tap toggle (Right Command / Right Option tap -> hands-free latched session),
/// optional hold-to-activate Quasimode, and Option+Space toggle without interfering with
/// standard macOS modifier chords (RightCmd+C, RightCmd+V, RightCmd+Click, etc.).
public struct QuasimodeStateMachine: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case idle
        /// Tap mode: modifier is currently down; if released quickly with no other key/click, toggles active state.
        case pendingTap(wasActive: Bool, downAtMs: Int64)
        /// Hold mode: modifier is down, waiting `holdDelayMs` to confirm user wants Quasimode rather than Cmd+X.
        case armingHold
        /// Hold mode active; releasing the modifier deactivates cleanly.
        case activeQuasimode
        /// Hands-free latched session (activated via single-tap Right Cmd or Option+Space);
        /// auto-closes after clicking, or press Right Cmd / Option+Space / Esc to dismiss.
        case activeLatched
        /// User pressed a regular key or clicked while modifier was held (e.g. RightCmd+C),
        /// so pass through to macOS until modifier release.
        case suppressedUntilRelease
    }

    public private(set) var state: State = .idle
    public var triggerMode: TriggerMode
    public var holdDelayMs: Int
    public var tapMaxDurationMs: Int

    public init(
        triggerMode: TriggerMode = .rightCommandTapAndOptionSpace,
        holdDelayMs: Int = 115,
        tapMaxDurationMs: Int = 380
    ) {
        self.triggerMode = triggerMode
        self.holdDelayMs = holdDelayMs
        self.tapMaxDurationMs = tapMaxDurationMs
    }

    public var isActive: Bool {
        switch state {
        case .activeQuasimode, .activeLatched:
            return true
        case .pendingTap(let wasActive, _):
            return wasActive
        case .idle, .armingHold, .suppressedUntilRelease:
            return false
        }
    }

    /// True while modifier is pressed from idle and a regular key should cancel activation and pass through.
    public var isArmingFromIdle: Bool {
        switch state {
        case .armingHold, .pendingTap(wasActive: false, _):
            return true
        default:
            return false
        }
    }

    /// Called when the configured trigger modifier (Right Command or Right Option) is pressed down alone.
    public mutating func triggerModifierDown(nowMs: Int64 = 0) -> ActivationTransition {
        guard triggerMode != .optionSpaceToggleOnly else { return .none }

        if triggerMode.isTapMode {
            switch state {
            case .idle:
                state = .pendingTap(wasActive: false, downAtMs: nowMs)
                return .none
            case .activeLatched:
                state = .pendingTap(wasActive: true, downAtMs: nowMs)
                return .none
            case .pendingTap, .armingHold, .activeQuasimode, .suppressedUntilRelease:
                return .none
            }
        }

        // Hold-to-activate Quasimode path
        switch state {
        case .idle:
            state = .armingHold
            return .startHoldTimer(delayMs: holdDelayMs)
        case .activeLatched, .armingHold, .activeQuasimode, .suppressedUntilRelease, .pendingTap:
            return .none
        }
    }

    /// Called when the configured trigger modifier is released.
    public mutating func triggerModifierUp(nowMs: Int64 = 0) -> ActivationTransition {
        switch state {
        case .pendingTap(let wasActive, let downAtMs):
            let elapsed = nowMs >= downAtMs ? (nowMs - downAtMs) : 0
            if elapsed <= Int64(tapMaxDurationMs) {
                if wasActive {
                    state = .idle
                    return .deactivate
                } else {
                    state = .activeLatched
                    return .activate(isLatched: true, initialMode: .hint)
                }
            } else {
                // Modifier was held too long without tapping -> ignore and restore prior state
                state = wasActive ? .activeLatched : .idle
                return .none
            }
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

    /// Called when the hold timer elapses while the modifier is still held down (hold mode only).
    public mutating func holdTimerFired() -> ActivationTransition {
        guard state == .armingHold else { return .none }
        state = .activeQuasimode
        return .activate(isLatched: false, initialMode: .hint)
    }

    /// Called when any non-modifier key or mouse click happens while the trigger modifier is held down.
    /// Ensures RightCmd+C / RightCmd+V / RightCmd+Click pass through natively and never misfire KeyPilot.
    public mutating func otherKeyPressedDuringArming() -> ActivationTransition {
        switch state {
        case .armingHold:
            state = .suppressedUntilRelease
            return .cancelHoldTimer
        case .pendingTap(let wasActive, _):
            state = wasActive ? .activeLatched : .suppressedUntilRelease
            return .none
        default:
            return .none
        }
    }

    /// Called when Option+Space is pressed.
    public mutating func toggleShortcutPressed() -> ActivationTransition {
        switch state {
        case .idle, .armingHold, .suppressedUntilRelease, .pendingTap(wasActive: false, _):
            state = .activeLatched
            return .activate(isLatched: true, initialMode: .hint)
        case .activeQuasimode:
            state = .activeLatched
            return .none
        case .activeLatched, .pendingTap(wasActive: true, _):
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
        case .pendingTap:
            state = .suppressedUntilRelease
            return .deactivate
        case .activeQuasimode:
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
