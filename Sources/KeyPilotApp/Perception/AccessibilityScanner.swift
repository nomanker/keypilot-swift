import AppKit
import ApplicationServices
import Foundation
import KeyPilotCore

/// Channel A: High-speed Accessibility Tree scanner with Electron/Chromium AXManualAccessibility auto-enabler.
final class AccessibilityScanner: @unchecked Sendable {
    private let lock = NSLock()
    private var liveElementRefs: [String: AXUIElement] = [:]
    private var liveSliderRefs: [String: AXUIElement] = [:]

    private static let interactiveRoles: Set<String> = [
        kAXButtonRole,
        kAXPopUpButtonRole,
        kAXMenuButtonRole,
        kAXCheckBoxRole,
        kAXRadioButtonRole,
        kAXTextFieldRole,
        kAXTextAreaRole,
        kAXComboBoxRole,
        kAXSliderRole,
        kAXScrollAreaRole,
        kAXTabGroupRole,
        kAXOutlineRole,
        "AXLink",
        "AXTab",
        "AXDisclosureTriangle",
        "AXSegmentedControl",
        "AXIncrementor",
        "AXColorWell"
    ]

    /// Enable Chromium / Electron accessibility tree lazily so Electron apps expose native UI controls.
    func enableElectronAccessibilityIfNeeded(pid: Int32) {
        guard pid > 0 else { return }
        let appElem = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetAttributeValue(appElem, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(appElem, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    /// Scans the focused window of `context.pid` within a strict wall-clock budget.
    func scan(
        context: AppContext,
        autoEnableElectron: Bool = true,
        maxNodesVisited: Int = 1400,
        maxElements: Int = 260,
        budgetMs: Double = 45.0
    ) -> [UIElement] {
        guard context.pid > 0, AXIsProcessTrusted() else { return [] }

        if autoEnableElectron {
            enableElectronAccessibilityIfNeeded(pid: context.pid)
        }

        let appElem = AXUIElementCreateApplication(context.pid)
        var rootCandidates: [AXUIElement] = []

        var focusedWin: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElem, kAXFocusedWindowAttribute as CFString, &focusedWin) == .success,
           let w = focusedWin {
            rootCandidates.append(w as! AXUIElement)
        } else {
            var windowsRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &windowsRef) == .success,
               let wins = windowsRef as? [AXUIElement], let first = wins.first {
                rootCandidates.append(first)
            }
        }

        guard !rootCandidates.isEmpty else { return [] }

        let deadline = CFAbsoluteTimeGetCurrent() + budgetMs / 1000.0
        var visited = 0
        var results: [UIElement] = []
        var elemRefs: [String: AXUIElement] = [:]
        var sliderRefs: [String: AXUIElement] = [:]
        let clipBounds = context.windowFrame.isEmpty ? context.screenFrame : context.windowFrame

        // BFS traversal ensures top-level toolbars, tabs, and visible controls are captured before deep DOM subtrees
        var queue: [(element: AXUIElement, depth: Int)] = rootCandidates.map { ($0, 0) }
        var queueIdx = 0

        while queueIdx < queue.count {
            if visited >= maxNodesVisited || results.count >= maxElements || CFAbsoluteTimeGetCurrent() > deadline {
                break
            }
            let (node, depth) = queue[queueIdx]
            queueIdx += 1
            visited += 1

            let roleRaw = readString(node, kAXRoleAttribute) ?? ""
            let subrole = readString(node, kAXSubroleAttribute)
            let frame = readFrame(node)

            // Skip completely off-screen or scrolled-out branches outside active window
            if let frame, !frame.isEmpty, !clipBounds.isEmpty {
                let inter = frame.intersection(clipBounds)
                if inter.isEmpty && depth > 1 {
                    continue
                }
            }

            if let frame, !frame.isEmpty, shouldCollect(node: node, roleRaw: roleRaw, subrole: subrole, frame: frame, clipBounds: clipBounds) {
                let clippedFrame = clipBounds.isEmpty ? frame : frame.intersection(clipBounds)
                guard clippedFrame.width >= 8, clippedFrame.height >= 8 else {
                    if depth < 14, let children = readChildren(node) {
                        for child in children.prefix(80) { queue.append((child, depth + 1)) }
                    }
                    continue
                }
                let mappedRole = mapRole(roleRaw: roleRaw, subrole: subrole)
                let title = bestTitle(for: node)
                let axId = readString(node, kAXIdentifierAttribute)
                let help = readString(node, kAXHelpAttribute)
                let enabled = readBool(node, kAXEnabledAttribute) ?? true

                var sliderVal: Double?
                var sliderMin: Double?
                var sliderMax: Double?
                if mappedRole == .slider {
                    sliderVal = readDouble(node, kAXValueAttribute)
                    sliderMin = readDouble(node, kAXMinValueAttribute)
                    sliderMax = readDouble(node, kAXMaxValueAttribute)
                }

                let elemId = "ax-\(visited)-\(roleRaw)"
                let uiElem = UIElement(
                    id: elemId,
                    channel: .accessibility,
                    role: mappedRole,
                    frame: clippedFrame,
                    title: title,
                    axIdentifier: axId,
                    axRoleRaw: roleRaw,
                    axSubrole: subrole,
                    helpText: help,
                    isEnabled: enabled,
                    isScrollable: mappedRole == .scrollArea,
                    isSlider: mappedRole == .slider,
                    sliderValue: sliderVal,
                    sliderMin: sliderMin,
                    sliderMax: sliderMax
                )
                results.append(uiElem)
                elemRefs[elemId] = node
                if mappedRole == .slider {
                    sliderRefs[elemId] = node
                }
            }

            if depth < 14 {
                if let children = readChildren(node) {
                    for child in children.prefix(80) {
                        queue.append((child, depth + 1))
                    }
                }
            }
        }

        lock.lock()
        liveElementRefs = elemRefs
        liveSliderRefs = sliderRefs
        lock.unlock()

        return results
    }

    /// Attempts native AXPress on an accessibility control (reliable for window controls, checkboxes, popups, native buttons).
    @discardableResult
    func performAXPress(elementId: String) -> Bool {
        lock.lock()
        let ref = liveElementRefs[elementId]
        lock.unlock()
        guard let ref else { return false }
        var actionsRef: CFArray?
        guard AXUIElementCopyActionNames(ref, &actionsRef) == .success,
              let actions = actionsRef as? [String],
              actions.contains(kAXPressAction) else {
            return false
        }
        return AXUIElementPerformAction(ref, kAXPressAction as CFString) == .success
    }

    /// Requests keyboard focus on a scanned text field/area after clicking it.
    @discardableResult
    func focusElement(elementId: String) -> Bool {
        lock.lock()
        let ref = liveElementRefs[elementId]
        lock.unlock()
        guard let ref else { return false }
        return AXUIElementSetAttributeValue(ref, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
    }

    @discardableResult
    func setSliderNativeValue(elementId: String, value: Double) -> Bool {
        lock.lock()
        let ref = liveSliderRefs[elementId]
        lock.unlock()
        guard let ref else { return false }
        return AXUIElementSetAttributeValue(ref, kAXValueAttribute as CFString, NSNumber(value: value)) == .success
    }

    // MARK: - Helpers

    private func shouldCollect(
        node: AXUIElement,
        roleRaw: String,
        subrole: String?,
        frame: ScreenRect,
        clipBounds: ScreenRect
    ) -> Bool {
        // Require the element to be meaningfully visible inside the active window (skip scrolled-away items)
        if !clipBounds.isEmpty && roleRaw != kAXScrollAreaRole {
            let visibleRatio = frame.intersection(clipBounds).area / max(1.0, frame.area)
            if visibleRatio < 0.30 {
                return false
            }
        }

        if Self.interactiveRoles.contains(roleRaw) {
            if roleRaw == kAXTabGroupRole || roleRaw == kAXOutlineRole {
                return false
            }
            return true
        }
        if let subrole, subrole == "AXCloseButton" || subrole == "AXMinimizeButton" || subrole == "AXFullScreenButton" || subrole == "AXTabButton" {
            return true
        }
        // Only collect compact clickable rows/cells/groups/images that explicitly expose AXPress and are not huge layout wrappers
        if roleRaw == kAXGroupRole || roleRaw == kAXStaticTextRole || roleRaw == kAXImageRole || roleRaw == "AXRow" || roleRaw == "AXCell" {
            guard frame.width <= 460 && frame.height <= 96 else { return false }
            var actionsRef: CFArray?
            if AXUIElementCopyActionNames(node, &actionsRef) == .success,
               let actions = actionsRef as? [String],
               actions.contains(kAXPressAction) {
                return true
            }
        }
        return false
    }

    private func mapRole(roleRaw: String, subrole: String?) -> UIElementRole {
        if let subrole, subrole == "AXCloseButton" || subrole == "AXMinimizeButton" || subrole == "AXFullScreenButton" {
            return .windowControl
        }
        if subrole == "AXTabButton" || roleRaw == "AXTab" {
            return .tab
        }
        switch roleRaw {
        case kAXButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole, "AXDisclosureTriangle":
            return .button
        case "AXLink":
            return .link
        case kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole:
            return .textField
        case kAXCheckBoxRole:
            return .checkbox
        case kAXRadioButtonRole:
            return .radioButton
        case kAXSliderRole:
            return .slider
        case kAXScrollAreaRole:
            return .scrollArea
        case "AXRow", "AXCell":
            return .listItem
        case kAXImageRole:
            return .icon
        case kAXStaticTextRole:
            return .textBlock
        default:
            return .unknown
        }
    }

    private func bestTitle(for node: AXUIElement) -> String {
        for attr in [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXValueAttribute] {
            if let s = readString(node, attr)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                return String(s.prefix(80))
            }
        }
        return ""
    }

    private func readChildren(_ node: AXUIElement) -> [AXUIElement]? {
        // Prefer AXVisibleChildren when available (much faster on large lists/tables)
        var ref: CFTypeRef?
        if AXUIElementCopyAttributeValue(node, kAXVisibleChildrenAttribute as CFString, &ref) == .success,
           let visible = ref as? [AXUIElement], !visible.isEmpty {
            return visible
        }
        if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &ref) == .success,
           let all = ref as? [AXUIElement] {
            return all
        }
        return nil
    }

    private func readFrame(_ node: AXUIElement) -> ScreenRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(node, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let p = posRef, let s = sizeRef else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &pt),
              AXValueGetValue(s as! AXValue, .cgSize, &sz) else {
            return nil
        }
        guard sz.width > 1, sz.height > 1, pt.x.isFinite, pt.y.isFinite else { return nil }
        return ScreenRect(x: pt.x, y: pt.y, width: sz.width, height: sz.height)
    }

    private func readString(_ elem: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private func readBool(_ elem: AXUIElement, _ attr: String) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, attr as CFString, &ref) == .success else { return nil }
        return ref as? Bool
    }

    private func readDouble(_ elem: AXUIElement, _ attr: String) -> Double? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, attr as CFString, &ref) == .success else { return nil }
        if let n = ref as? NSNumber { return n.doubleValue }
        return nil
    }
}
