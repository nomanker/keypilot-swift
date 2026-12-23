import Foundation

/// Output of tri-channel perception fusion (Accessibility + OCR + Vision Icon Detection).
public struct FusedPerceptionSnapshot: Equatable, Sendable {
    public let context: AppContext
    /// Deduplicated clickable/interactive elements ready for hint allocation & search.
    public let interactiveElements: [UIElement]
    /// Scrollable regions discovered via AX (plus main window fallback).
    public let scrollableAreas: [UIElement]
    /// Sliders/progress bars discovered via AX or Vision.
    public let sliders: [UIElement]
    /// Full OCR text elements (including prose lines) kept intact for OCR Text-Block Copy & Search modes.
    public let ocrElements: [UIElement]
    /// Menu bar commands from active app.
    public let menuItems: [UIElement]
    /// Diagnostic telemetry (channel counts and latency).
    public let axCount: Int
    public let ocrCount: Int
    public let visionIconCount: Int
    public let fusionLatencyMs: Double
    public let capturedAt: Date

    public init(
        context: AppContext,
        interactiveElements: [UIElement],
        scrollableAreas: [UIElement],
        sliders: [UIElement],
        ocrElements: [UIElement],
        menuItems: [UIElement],
        axCount: Int,
        ocrCount: Int,
        visionIconCount: Int,
        fusionLatencyMs: Double,
        capturedAt: Date = Date()
    ) {
        self.context = context
        self.interactiveElements = interactiveElements
        self.scrollableAreas = scrollableAreas
        self.sliders = sliders
        self.ocrElements = ocrElements
        self.menuItems = menuItems
        self.axCount = axCount
        self.ocrCount = ocrCount
        self.visionIconCount = visionIconCount
        self.fusionLatencyMs = fusionLatencyMs
        self.capturedAt = capturedAt
    }
}

/// Fuses UI elements from Accessibility Tree (Channel A), Vision OCR (Channel B),
/// and Visual Icon/Edge Detector (Channel C) into a single clean, deduplicated UI map.
/// Includes smart horizontal OCR line repair (repairs split tabs & suppresses multi-chunk terminal prose)
/// and sidebar row merging (1 crisp badge per sidebar item instead of stacked duplicates).
public final class ElementFusionEngine: Sendable {
    public let iouThreshold: Double
    public let minElementSize: Double

    public init(iouThreshold: Double = 0.35, minElementSize: Double = 8.0) {
        self.iouThreshold = iouThreshold
        self.minElementSize = minElementSize
    }

    public func fuse(
        context: AppContext,
        axElements: [UIElement],
        ocrElements: [UIElement],
        visionIconElements: [UIElement],
        menuItems: [UIElement] = [],
        sidebarDividerX: Double? = nil
    ) -> FusedPerceptionSnapshot {
        let start = CFAbsoluteTimeGetCurrent()
        let screenBounds = context.screenFrame
        let winFrame = context.windowFrame.isEmpty ? screenBounds : context.windowFrame

        // 1. Separate specialized AX elements (scrollable containers & sliders).
        //    For non-AX split-pane apps (e.g. Herdr, Electron canvas, games), automatically create
        //    both Main Pane + Left Sidebar virtual scroll zones when a sidebar divider is detected!
        var scrollAreas = axElements.filter { $0.isScrollable || $0.role == .scrollArea }
        if scrollAreas.isEmpty && !context.windowFrame.isEmpty {
            if let divX = sidebarDividerX,
               divX > winFrame.minX + 70,
               divX < winFrame.maxX - 160 {
                let topInset = min(64.0, winFrame.height * 0.12)
                let contentY = winFrame.minY + topInset
                let contentH = max(80.0, winFrame.height - topInset)
                scrollAreas.append(
                    UIElement(
                        id: "virtual-scroll-main",
                        channel: .accessibility,
                        role: .scrollArea,
                        frame: ScreenRect(x: divX, y: contentY, width: winFrame.maxX - divX, height: contentH),
                        title: "主内容区",
                        isScrollable: true
                    )
                )
                scrollAreas.append(
                    UIElement(
                        id: "virtual-scroll-sidebar",
                        channel: .accessibility,
                        role: .scrollArea,
                        frame: ScreenRect(x: winFrame.minX, y: contentY, width: divX - winFrame.minX, height: contentH),
                        title: "左侧边栏",
                        isScrollable: true
                    )
                )
            } else {
                scrollAreas.append(
                    UIElement(
                        id: "fallback-window-scroll",
                        channel: .accessibility,
                        role: .scrollArea,
                        frame: context.windowFrame,
                        title: context.appName,
                        isScrollable: true
                    )
                )
            }
        }

        let sliders = (axElements + visionIconElements).filter { $0.isSlider || $0.role == .slider }

        // 2. Sanitize & repair OCR observations (merge touching fragments & sidebar rows before click filtering!)
        let cleanAX = axElements.compactMap { sanitize($0, bounds: screenBounds, allowLarge: false) }
            .filter { $0.role != .scrollArea && $0.isEnabled }
        let rawCleanOCR = ocrElements.compactMap { sanitize($0, bounds: screenBounds, allowLarge: false) }
        let repairedOCR = mergeAdjacentOCRFragments(rawCleanOCR, windowFrame: winFrame)

        // Filter out non-clickable prose/terminal log lines from click hints (kept in `ocrElements` for Text Copy mode!)
        let clickableOCR = repairedOCR.filter { isLikelyClickableOCR($0, allOCR: repairedOCR, windowFrame: winFrame) }
        let cleanIcons = visionIconElements.compactMap { sanitize($0, bounds: screenBounds, allowLarge: false) }

        // 3. Channel A (AX) is authoritative
        var accepted: [UIElement] = []
        accepted.reserveCapacity(cleanAX.count + clickableOCR.count + cleanIcons.count)

        for ax in cleanAX {
            if accepted.contains(where: { $0.frame.iou(with: ax.frame) > 0.80 && $0.role == ax.role }) {
                continue
            }
            accepted.append(ax)
        }

        // 4. Fuse Channel B (clickable OCR): enrich unlabeled AX buttons instead of duplicating
        for ocr in clickableOCR {
            if let overlapIdx = findOverlappingIndex(for: ocr, in: accepted) {
                let existing = accepted[overlapIdx]
                if existing.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !ocr.title.isEmpty {
                    accepted[overlapIdx] = UIElement(
                        id: existing.id,
                        channel: existing.channel,
                        role: existing.role,
                        frame: existing.frame,
                        title: ocr.title,
                        axIdentifier: existing.axIdentifier,
                        axRoleRaw: existing.axRoleRaw,
                        axSubrole: existing.axSubrole,
                        helpText: existing.helpText,
                        isEnabled: existing.isEnabled,
                        isScrollable: existing.isScrollable,
                        isSlider: existing.isSlider,
                        sliderValue: existing.sliderValue,
                        sliderMin: existing.sliderMin,
                        sliderMax: existing.sliderMax,
                        menuPath: existing.menuPath,
                        confidence: max(existing.confidence, ocr.confidence)
                    )
                }
                continue
            }
            accepted.append(ocr)
        }

        // 5. Fuse Channel C (Vision icons/rectangles): keep only targets not already covered by AX or ANY OCR text line
        for icon in cleanIcons {
            if findOverlappingIndex(for: icon, in: accepted) != nil {
                continue
            }
            // Don't drop a rectangle/icon badge onto a non-clickable prose paragraph line either
            let hitsProseLine = repairedOCR.contains { line in
                line.role == .textBlock && (icon.frame.iou(with: line.frame) > 0.15 || icon.frame.containmentRatio(inside: line.frame) > 0.5)
            }
            if hitsProseLine { continue }
            accepted.append(icon)
        }

        // 6. Final spatial proximity pass: ensure no two badges visually stack on top of each other (< 16pt center distance)
        let deduped = suppressTightCenterCollisions(accepted, minCenterDistance: 16.0)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0

        return FusedPerceptionSnapshot(
            context: context,
            interactiveElements: deduped,
            scrollableAreas: scrollAreas,
            sliders: sliders,
            ocrElements: repairedOCR,
            menuItems: menuItems,
            axCount: cleanAX.count,
            ocrCount: repairedOCR.count,
            visionIconCount: cleanIcons.count,
            fusionLatencyMs: elapsedMs
        )
    }

    // MARK: - Smart OCR Fragment Repair & Prose Filtering

    /// Repairs horizontally split OCR words on the same row:
    /// - Globally merges fragments that are practically touching (`gap <= 14pt`, e.g. split Chinese tab `"应用快速" + "切换"`,
    ///   or a terminal sentence broken into 4 adjacent chunks!).
    /// - Inside narrow left/right sidebars (`<= 240pt` from window edge), merges same-row fragments up to `gap <= 52pt`
    ///   so `"termbridge"` + `"· 收藏夹"` becomes ONE crisp clickable sidebar item!
    public func mergeAdjacentOCRFragments(_ elements: [UIElement], windowFrame: ScreenRect) -> [UIElement] {
        guard elements.count > 1 else { return elements }

        // Deduplicate near-identical OCR hits from overlapping ROI edges first
        var unique: [UIElement] = []
        for el in elements.sorted(by: { $0.confidence > $1.confidence }) {
            if unique.contains(where: { $0.frame.iou(with: el.frame) > 0.45 }) {
                continue
            }
            unique.append(el)
        }

        // Group into horizontal bands (same Y row within 9pt) sorted top-to-bottom, left-to-right
        let sorted = unique.sorted { lhs, rhs in
            if abs(lhs.frame.center.y - rhs.frame.center.y) > 9.0 {
                return lhs.frame.center.y < rhs.frame.center.y
            }
            return lhs.frame.minX < rhs.frame.minX
        }

        var merged: [UIElement] = []
        for item in sorted {
            if let lastIdx = merged.lastIndex(where: { prev in
                let sameRow = abs(prev.frame.center.y - item.frame.center.y) <= max(8.5, min(prev.frame.height, item.frame.height) * 0.65)
                guard sameRow else { return false }

                let gap = item.frame.minX - prev.frame.maxX
                guard gap >= -12.0 else { return false }

                let combinedWidth = max(prev.frame.maxX, item.frame.maxX) - min(prev.frame.minX, item.frame.minX)
                let inTopTabBar = !windowFrame.isEmpty && (item.frame.center.y - windowFrame.minY) <= 64.0
                let inLeftSidebar = !windowFrame.isEmpty
                    && !inTopTabBar
                    && prev.frame.minX < windowFrame.minX + 235.0
                    && item.frame.maxX < windowFrame.minX + 260.0
                let inRightSidebar = !windowFrame.isEmpty
                    && !inTopTabBar
                    && prev.frame.minX > windowFrame.maxX - 245.0

                if inLeftSidebar || inRightSidebar {
                    // Merge sidebar row items (e.g. "termbridge" + "skydive" / "收藏夹") into ONE crisp row badge
                    return gap <= 72.0 && combinedWidth <= 255.0
                }
                if inTopTabBar {
                    // Only merge fragments of the SAME tab title (gap <= 10pt), keep distinct tabs (>= 18pt apart) separate!
                    return gap <= 10.0 && combinedWidth <= 220.0
                }
                // Main content body: merge touching words/phrases on the same line so prose sentences coalesce cleanly
                return gap <= 16.0
            }) {
                let prev = merged[lastIdx]
                let minX = min(prev.frame.minX, item.frame.minX)
                let minY = min(prev.frame.minY, item.frame.minY)
                let maxX = max(prev.frame.maxX, item.frame.maxX)
                let maxY = max(prev.frame.maxY, item.frame.maxY)
                let combinedFrame = ScreenRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                let separator = (item.frame.minX - prev.frame.maxX) > 4.0 ? " " : ""
                let combinedTitle = "\(prev.title)\(separator)\(item.title)".trimmingCharacters(in: .whitespaces)
                let newRole: UIElementRole = (combinedTitle.count > 26 || combinedFrame.width > 300) ? .textBlock : prev.role

                merged[lastIdx] = UIElement(
                    id: prev.id,
                    channel: .ocr,
                    role: newRole,
                    frame: combinedFrame,
                    title: combinedTitle,
                    confidence: max(prev.confidence, item.confidence)
                )
            } else {
                merged.append(item)
            }
        }
        return merged
    }

    /// Distinguishes clickable UI labels (tabs, sidebar rows, toolbar/footer controls, compact buttons)
    /// from non-clickable prose/terminal output lines in the middle of the window.
    private func isLikelyClickableOCR(_ element: UIElement, allOCR: [UIElement], windowFrame: ScreenRect) -> Bool {
        let title = element.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }

        // Drop single stray punctuation/bullet noise
        if title.count == 1 && !title.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0.value >= 0x4E00 }) {
            return false
        }

        let inTopBar = !windowFrame.isEmpty && (element.frame.center.y - windowFrame.minY) <= 64.0
        let inBottomBar = !windowFrame.isEmpty && (windowFrame.maxY - element.frame.center.y) <= 56.0
        let inLeftSidebar = !windowFrame.isEmpty && !inTopBar && (element.frame.center.x - windowFrame.minX) <= 235.0
        let inRightSidebar = !windowFrame.isEmpty && !inTopBar && (windowFrame.maxX - element.frame.center.x) <= 235.0

        // Top tab bar, sidebars, and bottom bars are prime clickable chrome!
        if inTopBar || inLeftSidebar || inRightSidebar || inBottomBar {
            // Skip window title text on the very top 28pt titlebar row (not clickable)
            if inTopBar && (element.frame.center.y - windowFrame.minY) <= 28.0 && element.frame.width > 180 {
                return false
            }
            return title.count <= 32 && element.frame.width <= 280
        }

        // Inside the center workspace: reject long sentences & dense multi-line terminal/article prose paragraphs!
        guard element.role != .textBlock else { return false }
        guard title.count <= 20, element.frame.width <= 220 else { return false }

        // If this short text sits directly inside a dense vertical stack of long prose lines (terminal stdout / article),
        // treat it as non-clickable body text rather than a standalone button!
        let nearbyProseLines = allOCR.filter { other in
            guard other.id != element.id else { return false }
            let verticalDist = abs(other.frame.center.y - element.frame.center.y)
            let isProse = other.frame.width > 280 || other.title.count > 26
            let horizontalOverlap = max(0, min(other.frame.maxX, element.frame.maxX) - max(other.frame.minX, element.frame.minX)) > 0
                || abs(other.frame.minX - element.frame.minX) < 120
            return isProse && verticalDist <= 64.0 && horizontalOverlap
        }
        return nearbyProseLines.count < 2
    }

    private func sanitize(_ element: UIElement, bounds: ScreenRect, allowLarge: Bool) -> UIElement? {
        let clamped = bounds.isEmpty ? element.frame : element.frame.clamped(to: bounds)
        guard clamped.width >= minElementSize, clamped.height >= minElementSize else { return nil }
        if !allowLarge && !bounds.isEmpty {
            if clamped.area > bounds.area * 0.45 && element.role != .textField {
                return nil
            }
        }
        guard clamped != element.frame else { return element }
        return UIElement(
            id: element.id,
            channel: element.channel,
            role: element.role,
            frame: clamped,
            title: element.title,
            axIdentifier: element.axIdentifier,
            axRoleRaw: element.axRoleRaw,
            axSubrole: element.axSubrole,
            helpText: element.helpText,
            isEnabled: element.isEnabled,
            isScrollable: element.isScrollable,
            isSlider: element.isSlider,
            sliderValue: element.sliderValue,
            sliderMin: element.sliderMin,
            sliderMax: element.sliderMax,
            menuPath: element.menuPath,
            confidence: element.confidence
        )
    }

    private func findOverlappingIndex(for candidate: UIElement, in accepted: [UIElement]) -> Int? {
        for (idx, existing) in accepted.enumerated() {
            if candidate.frame.iou(with: existing.frame) >= iouThreshold {
                return idx
            }
            let containment = candidate.frame.containmentRatio(inside: existing.frame)
            if containment >= 0.70 && existing.frame.width <= 340 && existing.frame.height <= 96 {
                return idx
            }
            let reverseContainment = existing.frame.containmentRatio(inside: candidate.frame)
            if reverseContainment >= 0.72 && candidate.frame.width <= 240 && candidate.frame.height <= 80 {
                return idx
            }
        }
        return nil
    }

    private func suppressTightCenterCollisions(_ items: [UIElement], minCenterDistance: Double) -> [UIElement] {
        let sorted = items.sorted { lhs, rhs in
            if lhs.channel.fusionPriority != rhs.channel.fusionPriority {
                return lhs.channel.fusionPriority > rhs.channel.fusionPriority
            }
            return lhs.role.interactionWeight > rhs.role.interactionWeight
        }

        var result: [UIElement] = []
        result.reserveCapacity(sorted.count)
        for item in sorted {
            let center = item.frame.center
            let collides = result.contains { existing in
                existing.frame.center.distance(to: center) < minCenterDistance
            }
            if !collides {
                result.append(item)
            }
        }
        return result
    }
}
