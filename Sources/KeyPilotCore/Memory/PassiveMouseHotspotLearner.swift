import Foundation

/// Tracks physical mouse clicks inside an app (purely in memory, never blocking clicks) and detects
/// repeated clicks at the same window-relative coordinate so KeyPilot can automatically learn
/// non-Accessibility / non-OCR blind spots as single-key Spatial Hotspots!
public final class PassiveMouseHotspotLearner: @unchecked Sendable {
    private struct CandidateCluster {
        var appBundleId: String
        var windowClass: String
        var cornerAnchor: WindowCornerAnchor
        var cornerOffsetX: Double
        var cornerOffsetY: Double
        var normalizedX: Double
        var normalizedY: Double
        var clickCount: Int
        var lastClickAt: Date
        var patch: VisualPatchSignature?
    }

    public struct PromotedHotspot: Equatable, Sendable {
        public let appContext: AppContext
        public let clickPoint: ScreenPoint
        public let fingerprint: SemanticFingerprint
        public let patch: VisualPatchSignature?
        public let clickCount: Int
    }

    private let lock = NSLock()
    private var clusters: [CandidateCluster] = []
    public let promotionThreshold: Int
    public let clusterRadiusPt: Double

    public init(promotionThreshold: Int = 2, clusterRadiusPt: Double = 18.0) {
        self.promotionThreshold = max(2, promotionThreshold)
        self.clusterRadiusPt = clusterRadiusPt
    }

    /// Records a real mouse click at `point` inside `context`.
    /// Returns a `PromotedHotspot` the moment the user has clicked this same relative spot `>= promotionThreshold` times
    /// (provided the local patch has real visual structure — never triggers on blank empty background clicks!).
    public func observeClick(
        at point: ScreenPoint,
        in context: AppContext,
        patch: VisualPatchSignature?,
        now: Date = Date()
    ) -> PromotedHotspot? {
        guard !context.windowFrame.isEmpty, context.windowFrame.contains(point) else { return nil }
        // Guard: if we have a visual patch and it's blank empty whitespace, ignore so focusing a window never creates a fake hotspot!
        if let patch, !patch.hasVisualStructure {
            return nil
        }

        let probeElement = UIElement(
            id: "mouse-probe",
            channel: .grid,
            role: .icon,
            frame: ScreenRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32),
            title: ""
        )
        let fp = SemanticFingerprint.make(for: probeElement, in: context)

        lock.lock()
        defer { lock.unlock() }

        // Expire stale single-click candidates older than 15 minutes
        clusters.removeAll { now.timeIntervalSince($0.lastClickAt) > 900.0 }

        if let idx = clusters.firstIndex(where: { c in
            c.appBundleId == context.bundleId
                && c.windowClass == context.windowClassSignature
                && c.cornerAnchor == fp.cornerAnchor
                && hypot(c.cornerOffsetX - fp.cornerOffsetX, c.cornerOffsetY - fp.cornerOffsetY) <= clusterRadiusPt
        }) {
            // Optional visual similarity sanity check if both clicks captured patches
            if let existingPatch = clusters[idx].patch, let newPatch = patch {
                if existingPatch.similarity(to: newPatch) < 0.45 {
                    // Different visual target at same coordinate (e.g. switched view) -> reset cluster cleanly
                    clusters[idx].clickCount = 1
                    clusters[idx].patch = newPatch
                    clusters[idx].lastClickAt = now
                    return nil
                }
            }

            clusters[idx].clickCount += 1
            clusters[idx].lastClickAt = now
            clusters[idx].cornerOffsetX = clusters[idx].cornerOffsetX * 0.5 + fp.cornerOffsetX * 0.5
            clusters[idx].cornerOffsetY = clusters[idx].cornerOffsetY * 0.5 + fp.cornerOffsetY * 0.5
            if let patch { clusters[idx].patch = patch }

            if clusters[idx].clickCount >= promotionThreshold {
                let promoted = clusters.remove(at: idx)
                return PromotedHotspot(
                    appContext: context,
                    clickPoint: point,
                    fingerprint: fp,
                    patch: promoted.patch,
                    clickCount: promoted.clickCount
                )
            }
            return nil
        }

        clusters.append(
            CandidateCluster(
                appBundleId: context.bundleId,
                windowClass: context.windowClassSignature,
                cornerAnchor: fp.cornerAnchor,
                cornerOffsetX: fp.cornerOffsetX,
                cornerOffsetY: fp.cornerOffsetY,
                normalizedX: fp.normalizedX,
                normalizedY: fp.normalizedY,
                clickCount: 1,
                lastClickAt: now,
                patch: patch
            )
        )
        if clusters.count > 120 {
            clusters.removeFirst(clusters.count - 120)
        }
        return nil
    }
}
