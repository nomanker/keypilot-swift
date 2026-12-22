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
    /// Raw OCR elements kept intact for OCR Text-Block Copy mode.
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
        menuItems: [UIElement] = []
    ) -> FusedPerceptionSnapshot {
        let start = CFAbsoluteTimeGetCurrent()
        let screenBounds = context.screenFrame

        // 1. Separate specialized AX elements (scrollable containers & sliders)
        var scrollAreas = axElements.filter { $0.isScrollable || $0.role == .scrollArea }
        if scrollAreas.isEmpty && !context.windowFrame.isEmpty {
            // Always provide active window as fallback scroll target for non-AX apps (games, remote desktop, canvas)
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

        let sliders = (axElements + visionIconElements).filter { $0.isSlider || $0.role == .slider }

        // 2. Filter candidate interactive targets per channel (exclude long non-clickable OCR prose blocks from click hints; they stay in ocrElements for Text Copy mode)
        let cleanAX = axElements.compactMap { sanitize($0, bounds: screenBounds, allowLarge: false) }
            .filter { $0.role != .scrollArea && $0.isEnabled }
        let allCleanOCR = ocrElements.compactMap { sanitize($0, bounds: screenBounds, allowLarge: false) }
        let cleanOCR = allCleanOCR.filter { $0.role != .textBlock }
        let cleanIcons = visionIconElements.compactMap { sanitize($0, bounds: screenBounds, allowLarge: false) }

        // 3. Channel A (AX) is authoritative; enrich unlabeled AX buttons using enclosed OCR text
        var accepted: [UIElement] = []
        accepted.reserveCapacity(cleanAX.count + cleanOCR.count / 2 + cleanIcons.count / 2)

        for ax in cleanAX {
            // Suppress near-duplicate AX wrappers with identical bounds
            if accepted.contains(where: { $0.frame.iou(with: ax.frame) > 0.82 && $0.role == ax.role }) {
                continue
            }
            accepted.append(ax)
        }

        // 4. Fuse Channel B (OCR): if an OCR box sits inside an existing AX box, enrich its title instead of duplicating
        for ocr in cleanOCR {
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

        // 5. Fuse Channel C (Vision Icon candidates): only keep candidates not already covered by AX or OCR
        for icon in cleanIcons {
            if findOverlappingIndex(for: icon, in: accepted) != nil {
                continue
            }
            accepted.append(icon)
        }

        // 6. Final spatial proximity pass: prevent badges from stacking invisibly on top of each other (< 10pt center distance)
        let deduped = suppressTightCenterCollisions(accepted, minCenterDistance: 10.0)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0

        return FusedPerceptionSnapshot(
            context: context,
            interactiveElements: deduped,
            scrollableAreas: scrollAreas,
            sliders: sliders,
            ocrElements: allCleanOCR,
            menuItems: menuItems,
            axCount: cleanAX.count,
            ocrCount: allCleanOCR.count,
            visionIconCount: cleanIcons.count,
            fusionLatencyMs: elapsedMs
        )
    }

    private func sanitize(_ element: UIElement, bounds: ScreenRect, allowLarge: Bool) -> UIElement? {
        let clamped = bounds.isEmpty ? element.frame : element.frame.clamped(to: bounds)
        guard clamped.width >= minElementSize, clamped.height >= minElementSize else { return nil }
        if !allowLarge && !bounds.isEmpty {
            // Skip massive background canvases/panes that cover > 45% of screen area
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
            // If candidate is largely contained inside a reasonably compact accepted control, treat as same control
            let containment = candidate.frame.containmentRatio(inside: existing.frame)
            if containment >= 0.72 && existing.frame.width <= 360 && existing.frame.height <= 96 {
                return idx
            }
            // Or if an accepted small icon/label sits inside a larger vision box
            let reverseContainment = existing.frame.containmentRatio(inside: candidate.frame)
            if reverseContainment >= 0.75 && candidate.frame.width <= 240 && candidate.frame.height <= 80 {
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
                    && existing.frame.iou(with: item.frame) > 0.20
            }
            if !collides {
                result.append(item)
            }
        }
        return result
    }
}
