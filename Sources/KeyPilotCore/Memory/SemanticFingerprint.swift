import Foundation

/// Corner of the active window closest to a UI element, used to anchor layout identity
/// stably even when a window is moved or resized.
public enum WindowCornerAnchor: String, Codable, Equatable, Hashable, Sendable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
}

/// Multi-tier identity fingerprint of a UI element used by the Muscle Memory engine.
/// Designed to survive window moves, moderate resizes, badge counter changes (e.g. "Inbox (3)" -> "Inbox (4)"),
/// and non-Accessibility visual elements (WeChat, Figma, games, remote desktops).
public struct SemanticFingerprint: Codable, Equatable, Hashable, Sendable {
    public let appBundleId: String
    public let windowClass: String
    public let role: UIElementRole
    public let stableAXIdentifier: String?
    public let normalizedTitle: String
    public let menuPathKey: String?
    /// Center position normalized to [0, 1] relative to the active window frame.
    public let normalizedX: Double
    public let normalizedY: Double
    /// Nearest corner of the active window and offset in logical points from that corner.
    public let cornerAnchor: WindowCornerAnchor
    public let cornerOffsetX: Double
    public let cornerOffsetY: Double
    /// Approximate aspect ratio (width / height) for unlabeled icon discrimination.
    public let aspectRatio: Double
    /// Coarse spatial bucket for fast index pre-filtering.
    public let primaryKey: String

    public init(
        appBundleId: String,
        windowClass: String,
        role: UIElementRole,
        stableAXIdentifier: String?,
        normalizedTitle: String,
        menuPathKey: String?,
        normalizedX: Double,
        normalizedY: Double,
        cornerAnchor: WindowCornerAnchor,
        cornerOffsetX: Double,
        cornerOffsetY: Double,
        aspectRatio: Double,
        primaryKey: String
    ) {
        self.appBundleId = appBundleId
        self.windowClass = windowClass
        self.role = role
        self.stableAXIdentifier = stableAXIdentifier
        self.normalizedTitle = normalizedTitle
        self.menuPathKey = menuPathKey
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
        self.cornerAnchor = cornerAnchor
        self.cornerOffsetX = cornerOffsetX
        self.cornerOffsetY = cornerOffsetY
        self.aspectRatio = aspectRatio
        self.primaryKey = primaryKey
    }

    /// Build a resilient fingerprint for any discovered UI element in the given AppContext.
    public static func make(for element: UIElement, in context: AppContext) -> SemanticFingerprint {
        let refFrame = context.windowFrame.isEmpty ? context.screenFrame : context.windowFrame
        let center = element.frame.center

        let normX: Double
        let normY: Double
        if refFrame.width > 1 && refFrame.height > 1 {
            normX = min(1.5, max(-0.5, (center.x - refFrame.minX) / refFrame.width))
            normY = min(1.5, max(-0.5, (center.y - refFrame.minY) / refFrame.height))
        } else {
            normX = 0.5
            normY = 0.5
        }

        let distLeft = center.x - refFrame.minX
        let distRight = refFrame.maxX - center.x
        let distTop = center.y - refFrame.minY
        let distBottom = refFrame.maxY - center.y

        let isLeft = distLeft <= distRight
        let isTop = distTop <= distBottom
        let corner: WindowCornerAnchor
        let offsetX: Double
        let offsetY: Double
        switch (isLeft, isTop) {
        case (true, true):
            corner = .topLeft
            offsetX = distLeft
            offsetY = distTop
        case (false, true):
            corner = .topRight
            offsetX = distRight
            offsetY = distTop
        case (true, false):
            corner = .bottomLeft
            offsetX = distLeft
            offsetY = distBottom
        case (false, false):
            corner = .bottomRight
            offsetX = distRight
            offsetY = distBottom
        }

        let stableAxId = sanitizeAXIdentifier(element.axIdentifier)
        let normTitle = normalizeLabel(element.title.isEmpty ? (element.helpText ?? "") : element.title)
        let menuKey = element.menuPath.isEmpty ? nil : element.menuPath.map(normalizeLabel).joined(separator: ">")
        let ratio = element.frame.height > 1 ? min(20.0, element.frame.width / element.frame.height) : 1.0

        let primaryKey: String
        if let menuKey {
            primaryKey = "\(context.bundleId)|menu|\(menuKey)"
        } else if let stableAxId {
            primaryKey = "\(context.bundleId)|axid|\(element.role.rawValue)|\(stableAxId)"
        } else if !normTitle.isEmpty {
            let bx = Int((normX * 4).rounded())
            let by = Int((normY * 4).rounded())
            primaryKey = "\(context.bundleId)|lbl|\(element.role.rawValue)|\(normTitle)|\(bx),\(by)"
        } else {
            let ox = Int((offsetX / 24.0).rounded())
            let oy = Int((offsetY / 24.0).rounded())
            primaryKey = "\(context.bundleId)|pos|\(context.windowClassSignature)|\(element.role.rawValue)|\(corner.rawValue)|\(ox),\(oy)"
        }

        return SemanticFingerprint(
            appBundleId: context.bundleId,
            windowClass: context.windowClassSignature,
            role: element.role,
            stableAXIdentifier: stableAxId,
            normalizedTitle: normTitle,
            menuPathKey: menuKey,
            normalizedX: normX,
            normalizedY: normY,
            cornerAnchor: corner,
            cornerOffsetX: offsetX,
            cornerOffsetY: offsetY,
            aspectRatio: ratio,
            primaryKey: primaryKey
        )
    }

    /// Computes similarity score in [0.0, 1.0] between a stored fingerprint and a live UI element's fingerprint.
    /// Returns >= 0.72 for a reliable muscle-memory match.
    public func matchScore(against live: SemanticFingerprint) -> Double {
        guard appBundleId == live.appBundleId else { return 0.0 }

        // Tier 1a: Exact Menu Path match
        if let m1 = menuPathKey, let m2 = live.menuPathKey, m1 == m2 {
            return 1.0
        }

        // Tier 1b: Exact stable AXIdentifier match (survives arbitrary resizes/text updates)
        if let id1 = stableAXIdentifier, let id2 = live.stableAXIdentifier, id1 == id2 {
            let roleBonus = (role == live.role) ? 0.04 : 0.0
            let spatialDist = hypot(normalizedX - live.normalizedX, normalizedY - live.normalizedY)
            // Guard against duplicated AXIdentifier across list rows by factoring loose spatial proximity
            let spatialFactor = max(0.75, 1.0 - spatialDist * 0.35)
            return min(1.0, (0.95 + roleBonus) * spatialFactor)
        }

        let normDist = hypot(normalizedX - live.normalizedX, normalizedY - live.normalizedY)
        let sameCorner = (cornerAnchor == live.cornerAnchor)
        let cornerDist = sameCorner ? hypot(cornerOffsetX - live.cornerOffsetX, cornerOffsetY - live.cornerOffsetY) : 9999.0

        // Tier 2: Semantic label match (AX title or OCR text) + flexible position
        if !normalizedTitle.isEmpty && normalizedTitle == live.normalizedTitle {
            let roleCompatible = isRoleCompatible(role, live.role)
            guard roleCompatible else { return 0.0 }

            if sameCorner && cornerDist <= 28.0 {
                return 0.96
            }
            if normDist <= 0.08 {
                return 0.93
            }
            if sameCorner && cornerDist <= 120.0 {
                return 0.86
            }
            if normDist <= 0.22 {
                return 0.80
            }
            // Same label in same app, even if window layout shifted dramatically (e.g. sidebar opened)
            if normalizedTitle.count >= 2 && normDist <= 0.45 {
                return 0.74
            }
            return 0.0
        }

        // Tier 3: Unlabeled icon / visual / Canvas / remote desktop spatial-corner match
        if normalizedTitle.isEmpty || live.normalizedTitle.isEmpty {
            guard isRoleCompatible(role, live.role) else { return 0.0 }
            guard windowClass == live.windowClass else { return 0.0 }

            let aspectDiff = abs(aspectRatio - live.aspectRatio) / max(0.5, max(aspectRatio, live.aspectRatio))
            guard aspectDiff <= 0.45 else { return 0.0 }

            // Toolbar/edge-anchored icon (distance from nearest window corner stays nearly constant on resize!)
            if sameCorner && cornerDist <= 22.0 {
                return 0.88 - (cornerDist / 22.0) * 0.10
            }
            // Proportionally positioned visual element (e.g. center play button or game HUD)
            if normDist <= 0.035 {
                return 0.82 - (normDist / 0.035) * 0.08
            }
        }

        return 0.0
    }

    /// Projects this fingerprint's corner-anchored coordinate back into a live `windowFrame`.
    /// Survives window moving and resizing across displays cleanly.
    public func projectPoint(in windowFrame: ScreenRect) -> ScreenPoint {
        guard !windowFrame.isEmpty else { return ScreenPoint(x: 0, y: 0) }
        let rawX: Double
        let rawY: Double
        switch cornerAnchor {
        case .topLeft:
            rawX = windowFrame.minX + cornerOffsetX
            rawY = windowFrame.minY + cornerOffsetY
        case .topRight:
            rawX = windowFrame.maxX - cornerOffsetX
            rawY = windowFrame.minY + cornerOffsetY
        case .bottomLeft:
            rawX = windowFrame.minX + cornerOffsetX
            rawY = windowFrame.maxY - cornerOffsetY
        case .bottomRight:
            rawX = windowFrame.maxX - cornerOffsetX
            rawY = windowFrame.maxY - cornerOffsetY
        }
        let clampedX = min(windowFrame.maxX - 4.0, max(windowFrame.minX + 4.0, rawX))
        let clampedY = min(windowFrame.maxY - 4.0, max(windowFrame.minY + 4.0, rawY))
        return ScreenPoint(x: clampedX, y: clampedY)
    }

    /// Blend stored spatial coordinates gently toward the latest live coordinates so gradual UI drift stays tracked.
    public func refreshed(with live: SemanticFingerprint) -> SemanticFingerprint {
        let alpha = 0.35
        return SemanticFingerprint(
            appBundleId: appBundleId,
            windowClass: live.windowClass,
            role: live.role,
            stableAXIdentifier: stableAXIdentifier ?? live.stableAXIdentifier,
            normalizedTitle: !live.normalizedTitle.isEmpty ? live.normalizedTitle : normalizedTitle,
            menuPathKey: menuPathKey ?? live.menuPathKey,
            normalizedX: normalizedX * (1 - alpha) + live.normalizedX * alpha,
            normalizedY: normalizedY * (1 - alpha) + live.normalizedY * alpha,
            cornerAnchor: live.cornerAnchor,
            cornerOffsetX: cornerAnchor == live.cornerAnchor ? cornerOffsetX * (1 - alpha) + live.cornerOffsetX * alpha : live.cornerOffsetX,
            cornerOffsetY: cornerAnchor == live.cornerAnchor ? cornerOffsetY * (1 - alpha) + live.cornerOffsetY * alpha : live.cornerOffsetY,
            aspectRatio: aspectRatio * (1 - alpha) + live.aspectRatio * alpha,
            primaryKey: primaryKey
        )
    }

    /// Returns a copy bound to `newBundleId`, rewriting the leading `primaryKey` prefix when present.
    public func replacingAppBundleId(_ newBundleId: String) -> SemanticFingerprint {
        let oldPrefix = "\(appBundleId)|"
        let updatedPrimaryKey: String
        if primaryKey.hasPrefix(oldPrefix) {
            updatedPrimaryKey = "\(newBundleId)|" + primaryKey.dropFirst(oldPrefix.count)
        } else {
            updatedPrimaryKey = primaryKey
        }
        return SemanticFingerprint(
            appBundleId: newBundleId,
            windowClass: windowClass,
            role: role,
            stableAXIdentifier: stableAXIdentifier,
            normalizedTitle: normalizedTitle,
            menuPathKey: menuPathKey,
            normalizedX: normalizedX,
            normalizedY: normalizedY,
            cornerAnchor: cornerAnchor,
            cornerOffsetX: cornerOffsetX,
            cornerOffsetY: cornerOffsetY,
            aspectRatio: aspectRatio,
            primaryKey: updatedPrimaryKey
        )
    }

    private func isRoleCompatible(_ a: UIElementRole, _ b: UIElementRole) -> Bool {
        if a == b { return true }
        let clickableSet: Set<UIElementRole> = [.button, .icon, .link, .tab, .textBlock, .unknown]
        if clickableSet.contains(a) && clickableSet.contains(b) {
            return true
        }
        return false
    }

    /// Filter out volatile/auto-generated AXIdentifiers (UUIDs, pure numbers, memory addresses).
    public static func sanitizeAXIdentifier(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.count <= 120 else { return nil }
        // Ignore UUID-like strings
        if trimmed.range(of: #"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-"#, options: .regularExpression) != nil {
            return nil
        }
        // Ignore pure numeric IDs (often transient DOM indices)
        if trimmed.range(of: #"^\d+$"#, options: .regularExpression) != nil {
            return nil
        }
        // Ignore raw pointer addresses like 0x7f8a...
        if trimmed.hasPrefix("0x") {
            return nil
        }
        return trimmed
    }

    /// Normalizes dynamic UI labels so badge counters/timestamps don't break muscle memory.
    /// Examples:
    /// - "Messages (12)" -> "messages"
    /// - "收件箱 [99+]" -> "收件箱"
    /// - "Document.swift *" -> "document.swift"
    /// - "Chat 14:25" -> "chat"
    public static func normalizeLabel(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.isEmpty { return "" }

        // Remove parenthesized/bracketed numeric badge counts like "(3)", "(99+)", "[12]"
        let patterns = [
            #"\s*[\(\[（【]\s*\d+\+?\s*[\)\]）】]"#,
            #"\s+\d{1,2}:\d{2}(:\d{2})?(\s*(am|pm))?$"#,
            #"[\s•·*★☆]+$"#,
            #"\s+"#
        ]
        for (idx, pattern) in patterns.enumerated() {
            let replacement = idx == patterns.count - 1 ? " " : ""
            s = s.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count > 48 {
            s = String(s.prefix(48))
        }
        return s
    }
}
