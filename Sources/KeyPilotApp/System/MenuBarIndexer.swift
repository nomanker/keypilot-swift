import ApplicationServices
import Foundation
import KeyPilotCore

/// Extracts the active application's full native macOS menu bar tree and executes deep menu items directly via AXPress.
final class MenuBarIndexer: @unchecked Sendable {
    private let lock = NSLock()
    private var liveMenuRefs: [String: AXUIElement] = [:]

    func indexMenuBar(for pid: Int32, maxItems: Int = 220, budgetMs: Double = 60.0) -> [UIElement] {
        guard pid > 0 else { return [] }
        let deadline = CFAbsoluteTimeGetCurrent() + budgetMs / 1000.0
        let appElem = AXUIElementCreateApplication(pid)

        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElem, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBar = menuBarRef else {
            return []
        }

        var items: [UIElement] = []
        var refMap: [String: AXUIElement] = [:]

        let topBar = menuBar as! AXUIElement
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(topBar, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let topMenus = childrenRef as? [AXUIElement] else {
            return []
        }

        // Skip Apple logo menu (index 0) to keep results focused on app commands
        for topItem in topMenus.dropFirst() {
            if CFAbsoluteTimeGetCurrent() > deadline || items.count >= maxItems { break }
            let topTitle = readString(topItem, kAXTitleAttribute) ?? ""
            guard !topTitle.isEmpty else { continue }
            walkMenuItem(
                topItem,
                path: [topTitle],
                depth: 0,
                deadline: deadline,
                maxItems: maxItems,
                results: &items,
                refMap: &refMap
            )
        }

        lock.lock()
        liveMenuRefs = refMap
        lock.unlock()
        return items
    }

    @discardableResult
    func triggerMenuItem(elementId: String) -> Bool {
        lock.lock()
        let ref = liveMenuRefs[elementId]
        lock.unlock()
        guard let ref else { return false }
        return AXUIElementPerformAction(ref, kAXPressAction as CFString) == .success
    }

    @discardableResult
    func triggerMenuPath(_ path: [String], pid: Int32) -> Bool {
        let items = indexMenuBar(for: pid)
        guard let match = items.first(where: { $0.menuPath == path }) else { return false }
        return triggerMenuItem(elementId: match.id)
    }

    private func walkMenuItem(
        _ item: AXUIElement,
        path: [String],
        depth: Int,
        deadline: CFAbsoluteTime,
        maxItems: Int,
        results: inout [UIElement],
        refMap: inout [String: AXUIElement]
    ) {
        guard depth <= 4, CFAbsoluteTimeGetCurrent() < deadline, results.count < maxItems else { return }

        var childrenRef: CFTypeRef?
        let hasChildren = AXUIElementCopyAttributeValue(item, kAXChildrenAttribute as CFString, &childrenRef) == .success
        let children = (childrenRef as? [AXUIElement]) ?? []

        if hasChildren && !children.isEmpty {
            // An AXMenuBarItem / AXMenuItem usually owns a single AXMenu child whose children are the menu entries
            for child in children {
                let role = readString(child, kAXRoleAttribute) ?? ""
                if role == kAXMenuRole {
                    var subRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(child, kAXChildrenAttribute as CFString, &subRef) == .success,
                       let subItems = subRef as? [AXUIElement] {
                        for sub in subItems {
                            if CFAbsoluteTimeGetCurrent() > deadline || results.count >= maxItems { break }
                            let title = readString(sub, kAXTitleAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            guard !title.isEmpty else { continue }
                            let enabled = readBool(sub, kAXEnabledAttribute) ?? true
                            guard enabled else { continue }
                            walkMenuItem(
                                sub,
                                path: path + [title],
                                depth: depth + 1,
                                deadline: deadline,
                                maxItems: maxItems,
                                results: &results,
                                refMap: &refMap
                            )
                        }
                    }
                }
            }
        } else if path.count >= 2 {
            // Leaf executable menu command
            let id = "menu:\(path.joined(separator: ">"))"
            let element = UIElement(
                id: id,
                channel: .menuBar,
                role: .menuItem,
                frame: ScreenRect(x: 0, y: 0, width: 1, height: 1),
                title: path.last ?? "",
                menuPath: path
            )
            results.append(element)
            refMap[id] = item
        }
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
}
