import Carbon
import CoreGraphics
import Foundation
import KeyPilotCore

/// Normalized keyboard event forwarded from the global CGEventTap to `KeyPilotController`.
struct InterceptedKeyEvent: Sendable {
    let keyCode: UInt16
    let characters: String
    let isShift: Bool
    let isOption: Bool
    let isControl: Bool
    let isCommand: Bool
    let isRepeat: Bool

    var isEscape: Bool { keyCode == 53 }
    var isReturn: Bool { keyCode == 36 || keyCode == 76 }
    var isBackspace: Bool { keyCode == 51 }
    var isTab: Bool { keyCode == 48 }
    var isSpace: Bool { keyCode == 49 }
    var isUpArrow: Bool { keyCode == 126 }
    var isDownArrow: Bool { keyCode == 125 }
    var isLeftArrow: Bool { keyCode == 123 }
    var isRightArrow: Bool { keyCode == 124 }
}

/// Low-latency global CGEventTap handling Right-Command / Right-Option Quasimode,
/// Option+Space latched toggle, and key swallowing while KeyPilot's overlay is active.
final class GlobalEventInterceptor: @unchecked Sendable {
    static let rightCommandKeyCode: UInt16 = 54
    static let rightOptionKeyCode: UInt16 = 61
    static let spaceKeyCode: UInt16 = 49

    private let lock = NSLock()
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var isInstalled = false
    private var triggerMode: TriggerMode = .rightCommandHoldAndOptionSpace
    private var activeSwallowEnabled = false
    private var armingTriggerModifier = false
    private var rightModCurrentlyDown = false

    // Callbacks invoked on MainActor
    var onTriggerModifierDown: (() -> Void)?
    var onTriggerModifierUp: (() -> Void)?
    var onOtherKeyDuringArming: (() -> Void)?
    var onToggleShortcut: (() -> Void)?
    var onActiveKeyDown: ((InterceptedKeyEvent) -> Void)?
    var onOutsideMouseDown: (() -> Void)?

    func configure(triggerMode: TriggerMode) {
        lock.lock()
        self.triggerMode = triggerMode
        lock.unlock()
    }

    func setSessionState(isActive: Bool, isArming: Bool) {
        lock.lock()
        self.activeSwallowEnabled = isActive
        self.armingTriggerModifier = isArming
        lock.unlock()
    }

    @discardableResult
    func start() -> Bool {
        lock.lock()
        if isInstalled {
            lock.unlock()
            return true
        }
        lock.unlock()

        let mask: CGEventMask =
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { proxy, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let interceptor = Unmanaged<GlobalEventInterceptor>.fromOpaque(refcon).takeUnretainedValue()
                return interceptor.handleEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: selfPtr
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        lock.lock()
        self.eventTap = tap
        self.runLoopSource = source
        self.isInstalled = true
        lock.unlock()
        return true
    }

    func stop() {
        lock.lock()
        let tap = eventTap
        let source = runLoopSource
        eventTap = nil
        runLoopSource = nil
        isInstalled = false
        lock.unlock()

        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    private func handleEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        // Re-enable automatically if macOS temporarily disabled the tap
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let tap = eventTap
            lock.unlock()
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // Ignore synthetic events posted by KeyPilot itself
        if event.getIntegerValueField(.eventSourceUserData) == ActionSynthesizer.syntheticEventTag {
            return Unmanaged.passUnretained(event)
        }

        lock.lock()
        let currentTriggerMode = triggerMode
        let isActive = activeSwallowEnabled
        let isArming = armingTriggerModifier
        lock.unlock()

        switch type {
        case .flagsChanged:
            handleFlagsChanged(event: event, mode: currentTriggerMode)
            return Unmanaged.passUnretained(event)

        case .leftMouseDown:
            if isActive {
                DispatchQueue.main.async { [weak self] in
                    self?.onOutsideMouseDown?()
                }
            }
            return Unmanaged.passUnretained(event)

        case .keyDown:
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let flags = event.flags

            // Global Option+Space toggle (works in all trigger modes)
            let isOptionOnly = flags.contains(.maskAlternate)
                && !flags.contains(.maskCommand)
                && !flags.contains(.maskControl)
            if keyCode == Self.spaceKeyCode && isOptionOnly {
                DispatchQueue.main.async { [weak self] in
                    self?.onToggleShortcut?()
                }
                return nil // Swallow Option+Space
            }

            // If user pressed a key before hold timer elapsed (e.g. RightCmd+C), cancel arming and pass through!
            if isArming && !isActive {
                DispatchQueue.main.async { [weak self] in
                    self?.onOtherKeyDuringArming?()
                }
                return Unmanaged.passUnretained(event)
            }

            // While KeyPilot overlay is active, swallow all keyDown events and route to controller
            if isActive {
                let intercepted = buildKeyEvent(from: event, keyCode: keyCode)
                DispatchQueue.main.async { [weak self] in
                    self?.onActiveKeyDown?(intercepted)
                }
                return nil
            }

            return Unmanaged.passUnretained(event)

        case .keyUp:
            if isActive {
                return nil // Prevent stray keyUp reaching background apps
            }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func handleFlagsChanged(event: CGEvent, mode: TriggerMode) {
        guard mode != .optionSpaceToggleOnly else { return }
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags

        let watchedKeyCode: UInt16
        let watchedFlag: CGEventFlags
        switch mode {
        case .rightCommandHoldAndOptionSpace:
            watchedKeyCode = Self.rightCommandKeyCode
            watchedFlag = .maskCommand
        case .rightOptionHoldAndOptionSpace:
            watchedKeyCode = Self.rightOptionKeyCode
            watchedFlag = .maskAlternate
        case .optionSpaceToggleOnly:
            return
        }

        guard keyCode == watchedKeyCode else { return }

        let nowDown = flags.contains(watchedFlag)
        lock.lock()
        let wasDown = rightModCurrentlyDown
        rightModCurrentlyDown = nowDown
        lock.unlock()

        if nowDown && !wasDown {
            // Ensure no conflicting modifiers (Shift/Ctrl) are held on initial trigger press
            let clean = !flags.contains(.maskControl)
            if clean {
                DispatchQueue.main.async { [weak self] in
                    self?.onTriggerModifierDown?()
                }
            }
        } else if !nowDown && wasDown {
            DispatchQueue.main.async { [weak self] in
                self?.onTriggerModifierUp?()
            }
        }
    }

    private func buildKeyEvent(from event: CGEvent, keyCode: UInt16) -> InterceptedKeyEvent {
        // Extract pure unshifted/unmodified ASCII letter via virtual keyCode map first,
        // because while Right Command is held, CGEvent's unicode string may still work or be command-modified.
        let chars = keyCodeToCharacter(keyCode: keyCode, shift: event.flags.contains(.maskShift))
            ?? extractUnicodeString(from: event)
        return InterceptedKeyEvent(
            keyCode: keyCode,
            characters: chars,
            isShift: event.flags.contains(.maskShift),
            isOption: event.flags.contains(.maskAlternate),
            isControl: event.flags.contains(.maskControl),
            isCommand: event.flags.contains(.maskCommand),
            isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        )
    }

    private func extractUnicodeString(from event: CGEvent) -> String {
        var length = 0
        var chars = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &length, unicodeString: &chars)
        guard length > 0 else { return "" }
        return String(utf16CodeUnits: chars, count: length)
    }

    /// Reliable US QWERTY keyCode-to-character table that works cleanly even while Right Command is held down.
    private func keyCodeToCharacter(keyCode: UInt16, shift: Bool) -> String? {
        let baseMap: [UInt16: (String, String)] = [
            0: ("a", "A"), 1: ("s", "S"), 2: ("d", "D"), 3: ("f", "F"),
            4: ("h", "H"), 5: ("g", "G"), 6: ("z", "Z"), 7: ("x", "X"),
            8: ("c", "C"), 9: ("v", "V"), 11: ("b", "B"), 12: ("q", "Q"),
            13: ("w", "W"), 14: ("e", "E"), 15: ("r", "R"), 16: ("y", "Y"),
            17: ("t", "T"), 18: ("1", "!"), 19: ("2", "@"), 20: ("3", "#"),
            21: ("4", "$"), 22: ("6", "^"), 23: ("5", "%"), 24: ("=", "+"),
            25: ("9", "("), 26: ("7", "&"), 27: ("-", "_"), 28: ("8", "*"),
            29: ("0", ")"), 30: ("]", "}"), 31: ("o", "O"), 32: ("u", "U"),
            33: ("[", "{"), 34: ("i", "I"), 35: ("p", "P"), 37: ("l", "L"),
            38: ("j", "J"), 39: ("'", "\""), 40: ("k", "K"), 41: (";", ":"),
            42: ("\\", "|"), 43: (",", "<"), 44: ("/", "?"), 45: ("n", "N"),
            46: ("m", "M"), 47: (".", ">"), 49: (" ", " "), 50: ("`", "~")
        ]
        guard let pair = baseMap[keyCode] else { return nil }
        return shift ? pair.1 : pair.0
    }
}
