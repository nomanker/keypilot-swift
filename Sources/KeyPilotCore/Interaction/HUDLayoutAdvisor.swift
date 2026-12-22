import Foundation

/// Chooses the cleanest non-occluding screen slot for KeyPilot's compact HUD pill and toast
/// so it never covers bottom input boxes, Dock icons, or active buttons/hints.
public final class HUDLayoutAdvisor: Sendable {
    public init() {}

    /// Picks the corner slot inside `screenBounds` (Quartz top-left coordinates) with minimum overlap
    /// against all visible `occupiedRects` (interactive elements / badges / text blocks).
    /// Deliberately avoids bottom-center (chat input boxes, docks, video bars) and screen center.
    public func bestNonOccludingRect(
        size: (width: Double, height: Double),
        in screenBounds: ScreenRect,
        avoiding occupiedRects: [ScreenRect],
        marginX: Double = 14.0,
        topMenuBarInset: Double = 36.0,
        bottomInset: Double = 14.0
    ) -> ScreenRect {
        let w = min(size.width, max(80.0, screenBounds.width - marginX * 2))
        let h = size.height

        // Priority order: Top-Right -> Top-Left -> Bottom-Right -> Bottom-Left
        let candidates: [ScreenRect] = [
            ScreenRect(x: screenBounds.maxX - w - marginX, y: screenBounds.minY + topMenuBarInset, width: w, height: h),
            ScreenRect(x: screenBounds.minX + marginX, y: screenBounds.minY + topMenuBarInset, width: w, height: h),
            ScreenRect(x: screenBounds.maxX - w - marginX, y: screenBounds.maxY - h - bottomInset, width: w, height: h),
            ScreenRect(x: screenBounds.minX + marginX, y: screenBounds.maxY - h - bottomInset, width: w, height: h)
        ]

        var bestRect = candidates[0]
        var bestScore = Double.greatestFiniteMagnitude

        for (priorityIdx, slot) in candidates.enumerated() {
            var overlapCount = 0
            var overlapArea = 0.0
            for rect in occupiedRects {
                let inter = slot.intersection(rect)
                if !inter.isEmpty {
                    overlapCount += 1
                    overlapArea += inter.area
                }
            }
            // Prefer 0 overlapping elements first; tie-break by smaller overlap area, then corner priority
            let score = Double(overlapCount) * 100_000.0 + overlapArea + Double(priorityIdx) * 0.1
            if score < bestScore {
                bestScore = score
                bestRect = slot
            }
            if overlapCount == 0 {
                return slot
            }
        }
        return bestRect
    }
}
