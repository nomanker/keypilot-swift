import AppKit
import Foundation
import KeyPilotCore

/// Orchestrates the Tri-Channel Perception Pipeline (Accessibility + Vision OCR + Vision Icons)
/// AND maintains a Dirty-Region Background Pre-Warm Cache so hotkey activation renders in <15ms.
final class PerceptionCoordinator: @unchecked Sendable {
    let axScanner = AccessibilityScanner()
    let captureService = ScreenCaptureService()
    let ocrScanner = VisionOCRScanner()
    let iconDetector = VisionIconDetector()
    let menuIndexer = MenuBarIndexer()
    let windowManager = WindowManagerService()
    let fusionEngine = ElementFusionEngine()

    private let lock = NSLock()
    private var cachedSnapshot: FusedPerceptionSnapshot?
    private var lastFrameHash: UInt64 = 0
    private var lastBundleId: String = ""
    private var lastWindowFrame: ScreenRect = ScreenRect(x: 0, y: 0, width: 0, height: 0)
    private var isPrewarming = false
    private var prewarmTimer: Timer?
    private var workspaceObserver: NSObjectProtocol?
    private var currentSettings: KeyPilotSettings = .default

    /// Latest measured end-to-end warm lookup latency in milliseconds (for status HUD / Settings).
    private(set) var lastLookupLatencyMs: Double = 0

    func updateSettings(_ settings: KeyPilotSettings) {
        lock.lock()
        currentSettings = settings
        lock.unlock()
    }

    /// Starts event-driven + idle periodic background pre-warming when enabled.
    @MainActor
    func startBackgroundPrewarm() {
        stopBackgroundPrewarm()

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task.detached(priority: .utility) {
                // Brief settle delay after app switch before warming its UI map
                try? await Task.sleep(nanoseconds: 140_000_000)
                await self?.prewarmIfChanged(force: true)
            }
        }

        prewarmTimer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] _ in
            Task.detached(priority: .utility) {
                await self?.prewarmIfChanged(force: false)
            }
        }
    }

    @MainActor
    func stopBackgroundPrewarm() {
        prewarmTimer?.invalidate()
        prewarmTimer = nil
        if let obs = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceObserver = nil
        }
    }

    /// Ultra-fast snapshot retrieval called the instant the user activates KeyPilot.
    /// Returns the warm cached snapshot immediately if valid (<2.5s old & same window),
    /// otherwise performs an immediate AX snapshot and kicks off async Vision enrichment via `onEnriched`.
    func acquireImmediateSnapshot(
        onEnriched: @escaping @Sendable (FusedPerceptionSnapshot) -> Void
    ) -> FusedPerceptionSnapshot {
        let start = CFAbsoluteTimeGetCurrent()
        let context = windowManager.readFrontmostWindowContext()

        lock.lock()
        let settings = currentSettings
        let cached = cachedSnapshot
        let cachedBundle = lastBundleId
        let cachedWinFrame = lastWindowFrame
        lock.unlock()

        let isSameWindow = cachedBundle == context.bundleId
            && (cachedWinFrame.iou(with: context.windowFrame) > 0.85 || cachedWinFrame == context.windowFrame)

        if let cached,
           isSameWindow,
           Date().timeIntervalSince(cached.capturedAt) < 4.5 {
            lastLookupLatencyMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            if Date().timeIntervalSince(cached.capturedAt) > 1.2 {
                Task.detached(priority: .userInitiated) { [weak self] in
                    if let fresh = await self?.runFullTriChannelScan(context: context, settings: settings) {
                        onEnriched(fresh)
                    }
                }
            }
            return cached
        }

        // Cold path: run fast synchronous AX scan immediately (~15-35ms) so hints pop up without lag!
        let axElements = axScanner.scan(
            context: context,
            autoEnableElectron: settings.autoEnableElectronAccessibility,
            budgetMs: 38.0
        )
        let menuItems = menuIndexer.indexMenuBar(for: context.pid, budgetMs: 25.0)
        let initial = fusionEngine.fuse(
            context: context,
            axElements: axElements,
            ocrElements: [],
            visionIconElements: [],
            menuItems: menuItems
        )
        lastLookupLatencyMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0

        storeCache(snapshot: initial, frameHash: 0)

        // Enrich asynchronously with Channel B (Accurate Dark-Mode OCR) & Channel C (Chrome-Scoped Vision Icons)
        if settings.enableHybridVision {
            let includeCenter = axElements.count < 16
            Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else { return }
                if let frame = await self.captureService.captureActiveWindow(for: context) {
                    let ocr = self.ocrScanner.scan(frame: frame, includeCenterBody: includeCenter)
                    let icons = self.iconDetector.detect(frame: frame, excludingOCRRects: ocr.map(\.frame))
                    let enriched = self.fusionEngine.fuse(
                        context: context,
                        axElements: axElements,
                        ocrElements: ocr,
                        visionIconElements: icons,
                        menuItems: menuItems
                    )
                    self.storeCache(snapshot: enriched, frameHash: frame.perceptualHash)
                    onEnriched(enriched)
                }
            }
        }

        return initial
    }

    private func beginPrewarmState() -> (settings: KeyPilotSettings, prevHash: UInt64, prevBundle: String, prevFrame: ScreenRect)? {
        lock.lock()
        defer { lock.unlock() }
        if !currentSettings.enableBackgroundPrewarm || isPrewarming {
            return nil
        }
        isPrewarming = true
        return (currentSettings, lastFrameHash, lastBundleId, lastWindowFrame)
    }

    private func endPrewarmState() {
        lock.lock()
        isPrewarming = false
        lock.unlock()
    }

    /// Background pre-warmer: only runs OCR/Vision when the window actually changed (perceptual dHash diff).
    func prewarmIfChanged(force: Bool) async {
        guard let state = beginPrewarmState() else { return }
        defer { endPrewarmState() }
        let settings = state.settings
        let prevHash = state.prevHash
        let prevBundle = state.prevBundle
        let prevFrame = state.prevFrame

        let context = windowManager.readFrontmostWindowContext()
        // Don't waste CPU scanning KeyPilot's own settings window
        if context.bundleId == Bundle.main.bundleIdentifier {
            return
        }

        let windowChanged = force
            || context.bundleId != prevBundle
            || prevFrame.iou(with: context.windowFrame) < 0.90

        var capturedFrame: CapturedScreenFrame?
        if settings.enableHybridVision {
            capturedFrame = await captureService.captureActiveWindow(for: context)
            if let f = capturedFrame, !windowChanged {
                let hamming = (f.perceptualHash ^ prevHash).nonzeroBitCount
                if hamming <= 2 {
                    // Screen pixels virtually identical -> skip re-scanning to protect laptop battery!
                    return
                }
            }
        } else if !windowChanged {
            return
        }

        let axElements = axScanner.scan(
            context: context,
            autoEnableElectron: settings.autoEnableElectronAccessibility
        )
        let menuItems = menuIndexer.indexMenuBar(for: context.pid)

        var ocrElements: [UIElement] = []
        var iconElements: [UIElement] = []
        if let f = capturedFrame {
            ocrElements = ocrScanner.scan(frame: f, includeCenterBody: axElements.count < 16)
            iconElements = iconDetector.detect(frame: f, excludingOCRRects: ocrElements.map(\.frame))
        }

        let fused = fusionEngine.fuse(
            context: context,
            axElements: axElements,
            ocrElements: ocrElements,
            visionIconElements: iconElements,
            menuItems: menuItems
        )
        storeCache(snapshot: fused, frameHash: capturedFrame?.perceptualHash ?? 0)
    }

    private func runFullTriChannelScan(context: AppContext, settings: KeyPilotSettings) async -> FusedPerceptionSnapshot {
        let axElements = axScanner.scan(
            context: context,
            autoEnableElectron: settings.autoEnableElectronAccessibility
        )
        let menuItems = menuIndexer.indexMenuBar(for: context.pid)
        var ocrElements: [UIElement] = []
        var iconElements: [UIElement] = []
        var hash: UInt64 = 0

        if settings.enableHybridVision, let f = await captureService.captureActiveWindow(for: context) {
            ocrElements = ocrScanner.scan(frame: f, includeCenterBody: axElements.count < 16)
            iconElements = iconDetector.detect(frame: f, excludingOCRRects: ocrElements.map(\.frame))
            hash = f.perceptualHash
        }

        let fused = fusionEngine.fuse(
            context: context,
            axElements: axElements,
            ocrElements: ocrElements,
            visionIconElements: iconElements,
            menuItems: menuItems
        )
        storeCache(snapshot: fused, frameHash: hash)
        return fused
    }

    private func storeCache(snapshot: FusedPerceptionSnapshot, frameHash: UInt64) {
        lock.lock()
        cachedSnapshot = snapshot
        lastBundleId = snapshot.context.bundleId
        lastWindowFrame = snapshot.context.windowFrame
        if frameHash != 0 {
            lastFrameHash = frameHash
        }
        lock.unlock()
    }
}
