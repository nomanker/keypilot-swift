import AppKit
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

/// Low-latency global CGEventTap handling single-tap Right-Command / Right-Option toggles,
/// optional hold Quasimode, Option+Space toggle, and key swallowing while KeyPilot is active.
final class GlobalEventInterceptor: @unchecked Sendable {
    static let rightCommandKeyCode: UInt16 = 54
    static let rightOptionKeyCode: UInt16 = 61
    static let spaceKeyCode: UInt16 = 49

    // macOS IOKit hardware-exact device-dependent modifier masks
    private static let rightCommandDeviceMask: UInt64 = 0x0000_0010
    private static let rightOptionDeviceMask: UInt64 = 0x0000_0040

    private let lock = NSLock()
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var isInstalled = false
    private var triggerMode: TriggerMode = .rightCommandTapAndOptionSpace
    private var activeSwallowEnabled = false
    private var activeIsLatched = false
    private var armingTriggerModifier = false
    private var frozenForDebug = false
    private var screenshotGraceUntil: CFAbsoluteTime = 0
    private var rightModCurrentlyDown = false

    // Callbacks invoked on MainActor
    var onTriggerModifierDown: ((Int64) -> Void)?
    var onTriggerModifierUp: ((Int64) -> Void)?
    var onOtherKeyDuringArming: (() -> Void)?
    var onToggleShortcut: (() -> Void)?
    var onActiveKeyDown: ((InterceptedKeyEvent) -> Void)?
    var onOutsideMouseDown: (() -> Void)?
    /// Non-blocking passive observer of physical left mouse clicks while KeyPilot is idle (for hotspot auto-learning).
    var onPassiveMouseClick: ((ScreenPoint) -> Void)?

    func configure(triggerMode: TriggerMode) {
        lock.lock()
        self.triggerMode = triggerMode
        lock.unlock()
    }

    func setSessionState(isActive: Bool, isLatched: Bool, isArming: Bool, isFrozen: Bool) {
        lock.lock()
        self.activeSwallowEnabled = isActive
        self.activeIsLatched = isLatched
        self.armingTriggerModifier = isArming
        self.frozenForDebug = isFrozen
        if !isActive {
            self.screenshotGraceUntil = 0
        }
        lock.unlock()
    }

    func extendScreenshotGrace(seconds: Double = 15.0) {
        lock.lock()
        self.screenshotGraceUntil = max(self.screenshotGraceUntil, CFAbsoluteTimeGetCurrent() + seconds)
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
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue)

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
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let tap = eventTap
            lock.unlock()
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == ActionSynthesizer.syntheticEventTag {
            return Unmanaged.passUnretained(event)
        }

        lock.lock()
        let currentTriggerMode = triggerMode
        let isActive = activeSwallowEnabled
        let isLatched = activeIsLatched
        let isArming = armingTriggerModifier
        let isFrozen = frozenForDebug
        let graceUntil = screenshotGraceUntil
        let modDown = rightModCurrentlyDown
        lock.unlock()

        let now = CFAbsoluteTimeGetCurrent()

        switch type {
        case .flagsChanged:
            handleFlagsChanged(event: event, mode: currentTriggerMode)
            return Unmanaged.passUnretained(event)

        case .leftMouseDown, .rightMouseDown:
            if modDown && !isActive {
                // RightCmd+Click should open links normally and cancel tap trigger
                DispatchQueue.main.async { [weak self] in
                    self?.onOtherKeyDuringArming?()
                }
            } else if !isActive && type == .leftMouseDown {
                // Observe physical mouse clicks passively without blocking or delaying the OS click!
                let pt = ScreenPoint(event.location)
                DispatchQueue.main.async { [weak self] in
                    self?.onPassiveMouseClick?(pt)
                }
            } else if isActive {
                let loc = event.location
                // Clicking top menu bar (e.g. screenshot/debug app icon) keeps overlay alive and arms grace window
                if loc.y <= 40.0 {
                    extendScreenshotGrace(seconds: 15.0)
                    return Unmanaged.passUnretained(event)
                }
                // Keep overlay visible while frozen or during screenshot capture drag!
                if isFrozen || now < graceUntil || isScreenshotToolActive() {
                    return Unmanaged.passUnretained(event)
                }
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
                return nil
            }

            // If user pressed a regular key while Right Command / Option is held from idle (e.g. RightCmd+C),
            // cancel arming/tap immediately and pass through cleanly!
            if (isArming || modDown) && !isActive {
                DispatchQueue.main.async { [weak self] in
                    self?.onOtherKeyDuringArming?()
                }
                return Unmanaged.passUnretained(event)
            }

            // While KeyPilot overlay is active, pass through macOS & 3rd-party screenshot chords
            // (Cmd+Shift+3/4/5, Ctrl+Cmd+A WeChat, Cmd+Shift+A QQ/Snipaste, F1, etc.)
            // and keep the overlay visible while dragging the screenshot!
            if isActive {
                if isScreenshotOrSystemPassthroughChord(keyCode: keyCode, flags: flags, isLatched: isLatched) {
                    if modDown {
                        DispatchQueue.main.async { [weak self] in
                            self?.onOtherKeyDuringArming?()
                        }
                    }
                    extendScreenshotGrace(seconds: 15.0)
                    return Unmanaged.passUnretained(event)
                }

                // If user is holding Right Command while already active and hits a key, cancel pending tap toggle-off
                if modDown {
                    DispatchQueue.main.async { [weak self] in
                        self?.onOtherKeyDuringArming?()
                    }
                }
                let intercepted = buildKeyEvent(from: event, keyCode: keyCode)
                DispatchQueue.main.async { [weak self] in
                    self?.onActiveKeyDown?(intercepted)
                }
                return nil
            }

            return Unmanaged.passUnretained(event)

        case .keyUp:
            if isActive {
                let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                if isScreenshotOrSystemPassthroughChord(keyCode: keyCode, flags: event.flags, isLatched: isLatched) || now < graceUntil {
                    return Unmanaged.passUnretained(event)
                }
                return nil
            }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func isScreenshotOrSystemPassthroughChord(keyCode: UInt16, flags: CGEventFlags, isLatched: Bool) -> Bool {
        let hasCmd = flags.contains(.maskCommand)
        let hasShift = flags.contains(.maskShift)
        let hasCtrl = flags.contains(.maskControl)
        let hasOpt = flags.contains(.maskAlternate)

        // Common screenshot function keys: F1 (122), F2 (120), F3 (99), F4 (118) (Snipaste, iShot, etc.)
        if keyCode == 122 || keyCode == 120 {
            return true
        }
        // macOS native screenshot (Cmd+Shift+3/4/5/6) & WeChat/QQ/CleanShot (Ctrl+Cmd+A, Cmd+Shift+A, Opt+Cmd+A)
        if hasCmd && (hasShift || hasCtrl || hasOpt) {
            return true
        }
        // In hands-free latched/tap mode, Command is never used for typing hints -> pass all Cmd+key system chords through
        if isLatched && hasCmd {
            return true
        }
        // Ctrl+Alt+A (common third-party screenshot chord)
        if hasCtrl && hasOpt {
            return true
        }
        return false
    }

    private func isScreenshotToolActive() -> Bool {
        // Check common screenshot UI bundle IDs without blocking
        if let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier?.lowercased() {
            let screenshotApps = ["screencapture", "snipaste", "cleanshot", "shottr", "ishot", "xsnip", "pixpin"]
            if screenshotApps.contains(where: { front.contains($0) }) {
                return true
            }
        }
        return false
    }

    private func handleFlagsChanged(event: CGEvent, mode: TriggerMode) {
        guard mode != .optionSpaceToggleOnly else { return }
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags

        let watchedKeyCode: UInt16
        let watchedFlag: CGEventFlags
        let deviceMask: UInt64
        if mode.usesRightCommand {
            watchedKeyCode = Self.rightCommandKeyCode
            watchedFlag = .maskCommand
            deviceMask = Self.rightCommandDeviceMask
        } else if mode.usesRightOption {
            watchedKeyCode = Self.rightOptionKeyCode
            watchedFlag = .maskAlternate
            deviceMask = Self.rightOptionDeviceMask
        } else {
            return
        }

        // If another modifier (Shift/Ctrl/LeftCmd) is pressed while RightCmd is down, treat as chord not tap
        if keyCode != watchedKeyCode {
            lock.lock()
            let wasModDown = rightModCurrentlyDown
            lock.unlock()
            if wasModDown {
                DispatchQueue.main.async { [weak self] in
                    self?.onOtherKeyDuringArming?()
                }
            }
            return
        }

        let hasDeviceBit = (flags.rawValue & deviceMask) != 0
        let nowDown = hasDeviceBit || (flags.contains(watchedFlag) && (flags.rawValue & 0xFFFF) == 0)

        lock.lock()
        let wasDown = rightModCurrentlyDown
        rightModCurrentlyDown = nowDown
        lock.unlock()

        let nowMs = Int64(CFAbsoluteTimeGetCurrent() * 1000.0)
        if nowDown && !wasDown {
            let clean = !flags.contains(.maskControl) && !flags.contains(.maskShift)
            if clean {
                DispatchQueue.main.async { [weak self] in
                    self?.onTriggerModifierDown?(nowMs)
                }
            }
        } else if !nowDown && wasDown {
            DispatchQueue.main.async { [weak self] in
                self?.onTriggerModifierUp?(nowMs)
            }
        }
    }

    private func buildKeyEvent(from event: CGEvent, keyCode: UInt16) -> InterceptedKeyEvent {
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
