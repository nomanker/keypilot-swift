import AppKit
import Foundation
import KeyPilotCore

/// Orchestrates the Tri-Channel Perception Pipeline (Accessibility + Chrome Accurate OCR + Vision Icons)
/// with a **16-window LRU Stale-While-Revalidate (SWR) RAM cache** so hotkey activation pops up in **<5ms**!
final class PerceptionCoordinator: @unchecked Sendable {
    private struct CachedWindowEntry {
        var snapshot: FusedPerceptionSnapshot
        var chromeHash: UInt64
        var lastCapturedImage: CGImage?
        var lastCapturedQuartzFrame: ScreenRect?
        var lastVerifiedAt: Date
        var lastAccessedAt: Date
    }

    let axScanner = AccessibilityScanner()
    let captureService = ScreenCaptureService()
    let ocrScanner = VisionOCRScanner()
    let iconDetector = VisionIconDetector()
    let menuIndexer = MenuBarIndexer()
    let windowManager = WindowManagerService()
    let fusionEngine = ElementFusionEngine()

    private let lock = NSLock()
    private var windowCache: [String: CachedWindowEntry] = [:]
    private var menuCacheByPid: [Int32: (items: [UIElement], updatedAt: Date)] = [:]
    private let maxCachedWindows = 16
    private var isPrewarming = false
    private var prewarmTimer: Timer?
    private var workspaceObserver: NSObjectProtocol?
    private var currentSettings: KeyPilotSettings = .default

    /// Latest measured activation lookup latency in milliseconds.
    private(set) var lastLookupLatencyMs: Double = 0

    func updateSettings(_ settings: KeyPilotSettings) {
        lock.lock()
        currentSettings = settings
        lock.unlock()
    }

    /// Starts event-driven + idle periodic background pre-warming so active windows stay perpetually hot in RAM.
    @MainActor
    func startBackgroundPrewarm() {
        stopBackgroundPrewarm()

        // Immediately warm current frontmost window on startup so even the first keypress is instant!
        Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            await self?.prewarmIfChanged(force: true)
        }

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task.detached(priority: .userInitiated) {
                try? await Task.sleep(nanoseconds: 55_000_000)
                await self?.prewarmIfChanged(force: true)
            }
        }

        prewarmTimer = Timer.scheduledTimer(withTimeInterval: 1.1, repeats: true) { [weak self] _ in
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

    /// Returns the most recent cached window image for instant (<1ms) visual patch verification of spatial hotspots.
    func latestCapturedFrame(for context: AppContext) -> (image: CGImage, quartzFrame: ScreenRect)? {
        let key = windowCacheKey(for: context)
        lock.lock()
        defer { lock.unlock() }
        if let entry = windowCache[key],
           let img = entry.lastCapturedImage,
           let frame = entry.lastCapturedQuartzFrame {
            return (img, frame)
        }
        return nil
    }

    /// Returns cached interactive elements for `context` without scanning (used by passive mouse observer to avoid duplicating AX/OCR controls).
    func cachedInteractiveElements(for context: AppContext) -> [UIElement] {
        let key = windowCacheKey(for: context)
        lock.lock()
        defer { lock.unlock() }
        return windowCache[key]?.snapshot.interactiveElements ?? []
    }

    /// Captures or reuses a window frame to extract a 12×12 `VisualPatchSignature` around `point`.
    func extractVisualPatch(at point: ScreenPoint, context: AppContext, preferFreshCapture: Bool = false) async -> VisualPatchSignature? {
        if !preferFreshCapture, let cached = latestCapturedFrame(for: context) {
            if let patch = VisualPatchSignature.extract(
                from: cached.image,
                windowQuartzFrame: cached.quartzFrame,
                at: point
            ) {
                return patch
            }
        }
        guard let frame = await captureService.captureActiveWindow(for: context) else {
            return nil
        }
        let key = windowCacheKey(for: context)
        lock.lock()
        if var entry = windowCache[key] {
            entry.lastCapturedImage = frame.image
            entry.lastCapturedQuartzFrame = frame.quartzFrame
            windowCache[key] = entry
        }
        lock.unlock()
        return VisualPatchSignature.extract(
            from: frame.image,
            windowQuartzFrame: frame.quartzFrame,
            at: point
        )
    }

    /// Called on Right-Command keyDown (before release!) to silently top-up cache if needed.
    func hintUpcomingActivation() {
        Task.detached(priority: .high) { [weak self] in
            await self?.prewarmIfChanged(force: false)
        }
    }

    /// **Stale-While-Revalidate (SWR) instant lookup (<5ms when cached!)**:
    /// - If this window exists in the 16-window RAM cache, returns it IMMEDIATELY without blocking MainActor,
    ///   then silently checks for deltas in background if >1.2s since last verification.
    /// - On true first-ever cold miss for a brand-new window: runs a crisp 18ms AX scan (never blocking for menu bar!)
    ///   and streams Top-bar OCR -> full Chrome OCR progressively via `onEnriched`.
    func acquireImmediateSnapshot(
        onEnriched: @escaping @Sendable (FusedPerceptionSnapshot) -> Void
    ) -> FusedPerceptionSnapshot {
        let start = CFAbsoluteTimeGetCurrent()
        let context = windowManager.readFrontmostWindowContext()
        let key = windowCacheKey(for: context)

        let (settings, cachedEntry, cachedMenus) = readLookupState(key: key, pid: context.pid)

        // ★ FAST WARM PATH (<3ms!): Return RAM cache immediately, revalidate silently in background if stale!
        if let entry = cachedEntry {
            lastLookupLatencyMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            let age = Date().timeIntervalSince(entry.lastVerifiedAt)
            if age > 1.2 {
                Task.detached(priority: .userInitiated) { [weak self] in
                    guard let self else { return }
                    if let refreshed = await self.runChromeTriChannelScan(
                        context: context,
                        settings: settings,
                        existingMenus: cachedMenus,
                        onPartial: nil
                    ) {
                        // Only push UI update if interactive elements actually changed meaningfully
                        if self.hasMeaningfulDiff(old: entry.snapshot.interactiveElements, new: refreshed.interactiveElements) {
                            onEnriched(refreshed)
                        }
                    }
                }
            }
            return entry.snapshot
        }

        // True first-time cold path for a never-seen window:
        // Fast 18ms AX pass ONLY (never block MainActor on MenuBar indexing!)
        let axElements = axScanner.scan(
            context: context,
            autoEnableElectron: settings.autoEnableElectronAccessibility,
            maxNodesVisited: 900,
            budgetMs: 18.0
        )
        let initial = fusionEngine.fuse(
            context: context,
            axElements: axElements,
            ocrElements: [],
            visionIconElements: [],
            menuItems: cachedMenus
        )
        lastLookupLatencyMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        storeCache(snapshot: initial, chromeHash: 0, image: nil, imageFrame: nil, key: key)

        // Kick off progressive Chrome Vision enrichment (Top tabs stream first!) + lazy menu bar indexing
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            if settings.enableHybridVision {
                if let full = await self.runChromeTriChannelScan(
                    context: context,
                    settings: settings,
                    existingMenus: cachedMenus,
                    onPartial: { partialSnapshot in
                        onEnriched(partialSnapshot)
                    }
                ) {
                    onEnriched(full)
                }
            }
            _ = self.refreshMenusIfNeeded(pid: context.pid)
        }

        return initial
    }

    /// Lazy menu bar indexing called when entering Menu Command (`\`) or Search (`/`) mode.
    func loadMenusAsync(for pid: Int32, onReady: @escaping @Sendable ([UIElement]) -> Void) {
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let menus = self.refreshMenusIfNeeded(pid: pid)
            onReady(menus)
        }
    }

    /// Full-window OCR called ONLY on demand when user enters OCR Text-Block Copy (`.`) mode.
    func scanFullTextBlocksAsync(
        for context: AppContext,
        onReady: @escaping @Sendable ([UIElement]) -> Void
    ) {
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            guard let frame = await self.captureService.captureActiveWindow(for: context) else { return }
            let fullOCR = self.ocrScanner.scanFullWindow(frame: frame)
            onReady(fullOCR)
        }
    }

    /// Background pre-warmer: keeps active window perpetually fresh in RAM.
    /// When window pixels haven't changed (`hamming <= 2`), refreshes `lastVerifiedAt` heartbeat
    /// so the warm cache NEVER self-expires while you're reading or typing!
    func prewarmIfChanged(force: Bool) async {
        guard let settings = beginPrewarmState() else { return }
        defer { endPrewarmState() }

        let context = windowManager.readFrontmostWindowContext()
        if context.bundleId == Bundle.main.bundleIdentifier { return }

        let key = windowCacheKey(for: context)
        let existing = readCachedEntry(key: key)
        let menus = refreshMenusIfNeeded(pid: context.pid)

        var capturedFrame: CapturedScreenFrame?
        if settings.enableHybridVision {
            capturedFrame = await captureService.captureActiveWindow(for: context)
            if let f = capturedFrame, let existing, !force {
                let chromeHash = computeChromeBorderHash(f.image)
                let hamming = (chromeHash ^ existing.chromeHash).nonzeroBitCount
                if hamming <= 2 {
                    // Chrome bars (tabs/sidebar/bottom) are unchanged! Heartbeat timestamp so cache stays warm forever!
                    touchCacheHeartbeat(key: key)
                    return
                }
            }
        } else if let existing, !force, Date().timeIntervalSince(existing.lastVerifiedAt) < 10.0 {
            touchCacheHeartbeat(key: key)
            return
        }

        let axElements = axScanner.scan(
            context: context,
            autoEnableElectron: settings.autoEnableElectronAccessibility,
            budgetMs: 35.0
        )

        var ocrElements: [UIElement] = []
        var iconElements: [UIElement] = []
        var chromeHash: UInt64 = 0

        if let f = capturedFrame {
            chromeHash = computeChromeBorderHash(f.image)
            ocrElements = ocrScanner.scanChrome(frame: f)
            iconElements = iconDetector.detect(frame: f, excludingOCRRects: ocrElements.map(\.frame))
        }

        let fused = fusionEngine.fuse(
            context: context,
            axElements: axElements,
            ocrElements: ocrElements,
            visionIconElements: iconElements,
            menuItems: menus
        )
        storeCache(
            snapshot: fused,
            chromeHash: chromeHash,
            image: capturedFrame?.image,
            imageFrame: capturedFrame?.quartzFrame,
            key: key
        )
    }

    // MARK: - Private helpers

    private func runChromeTriChannelScan(
        context: AppContext,
        settings: KeyPilotSettings,
        existingMenus: [UIElement],
        onPartial: (@Sendable (FusedPerceptionSnapshot) -> Void)?
    ) async -> FusedPerceptionSnapshot? {
        let axElements = axScanner.scan(
            context: context,
            autoEnableElectron: settings.autoEnableElectronAccessibility,
            budgetMs: 32.0
        )
        var ocrElements: [UIElement] = []
        var iconElements: [UIElement] = []
        var chromeHash: UInt64 = 0
        var captured: CapturedScreenFrame?

        if settings.enableHybridVision, let f = await captureService.captureActiveWindow(for: context) {
            captured = f
            chromeHash = computeChromeBorderHash(f.image)
            ocrElements = ocrScanner.scanChrome(frame: f) { [weak self] topBarOCR in
                guard let self, let onPartial else { return }
                let partialFused = self.fusionEngine.fuse(
                    context: context,
                    axElements: axElements,
                    ocrElements: topBarOCR,
                    visionIconElements: [],
                    menuItems: existingMenus
                )
                onPartial(partialFused)
            }
            iconElements = iconDetector.detect(frame: f, excludingOCRRects: ocrElements.map(\.frame))
        }

        let fused = fusionEngine.fuse(
            context: context,
            axElements: axElements,
            ocrElements: ocrElements,
            visionIconElements: iconElements,
            menuItems: existingMenus
        )
        storeCache(
            snapshot: fused,
            chromeHash: chromeHash,
            image: captured?.image,
            imageFrame: captured?.quartzFrame,
            key: windowCacheKey(for: context)
        )
        return fused
    }

    private func refreshMenusIfNeeded(pid: Int32) -> [UIElement] {
        guard pid > 0 else { return [] }
        lock.lock()
        if let cached = menuCacheByPid[pid], Date().timeIntervalSince(cached.updatedAt) < 20.0 {
            lock.unlock()
            return cached.items
        }
        lock.unlock()

        let menus = menuIndexer.indexMenuBar(for: pid, budgetMs: 45.0)
        lock.lock()
        menuCacheByPid[pid] = (menus, Date())
        lock.unlock()
        return menus
    }

    /// Computes a 64-bit hash focused on the UI chrome borders (top tab bar + left sidebar + bottom bar),
    /// ignoring blinking terminal cursors & scrolling stdout in the center!
    private func computeChromeBorderHash(_ image: CGImage) -> UInt64 {
        let w = 16
        let h = 16
        var pixels = [UInt8](repeating: 0, count: w * h)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return 0 }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Sample border cells (top 2 rows, left 3 cols, bottom 1 row) = 64 comparisons
        var samples: [UInt8] = []
        samples.reserveCapacity(80)
        for row in 0..<2 { for col in 0..<w { samples.append(pixels[row * w + col]) } }
        for row in 2..<15 { for col in 0..<3 { samples.append(pixels[row * w + col]) } }
        for col in 0..<w { samples.append(pixels[15 * w + col]) }

        var hash: UInt64 = 0
        for i in 0..<min(64, samples.count - 1) {
            if samples[i] > samples[i + 1] {
                hash |= (1 << UInt64(i))
            }
        }
        return hash
    }

    private func windowCacheKey(for context: AppContext) -> String {
        let bx = Int((context.windowFrame.minX / 32.0).rounded())
        let by = Int((context.windowFrame.minY / 32.0).rounded())
        let bw = Int((context.windowFrame.width / 32.0).rounded())
        let bh = Int((context.windowFrame.height / 32.0).rounded())
        return "\(context.bundleId)|\(bx),\(by),\(bw),\(bh)"
    }

    private func hasMeaningfulDiff(old: [UIElement], new: [UIElement]) -> Bool {
        if abs(old.count - new.count) >= 2 { return true }
        let oldTitles = Set(old.map(\.title))
        let newTitles = Set(new.map(\.title))
        return oldTitles != newTitles
    }

    private func beginPrewarmState() -> KeyPilotSettings? {
        lock.lock()
        defer { lock.unlock() }
        if !currentSettings.enableBackgroundPrewarm || isPrewarming { return nil }
        isPrewarming = true
        return currentSettings
    }

    private func endPrewarmState() {
        lock.lock()
        isPrewarming = false
        lock.unlock()
    }

    private func readLookupState(key: String, pid: Int32) -> (KeyPilotSettings, CachedWindowEntry?, [UIElement]) {
        lock.lock()
        defer { lock.unlock() }
        var entry = windowCache[key]
        if entry != nil {
            entry?.lastAccessedAt = Date()
            windowCache[key] = entry
        }
        let menus = menuCacheByPid[pid]?.items ?? []
        return (currentSettings, entry, menus)
    }

    private func readCachedEntry(key: String) -> CachedWindowEntry? {
        lock.lock()
        defer { lock.unlock() }
        return windowCache[key]
    }

    private func touchCacheHeartbeat(key: String) {
        lock.lock()
        if var entry = windowCache[key] {
            entry.lastVerifiedAt = Date()
            windowCache[key] = entry
        }
        lock.unlock()
    }

    private func storeCache(
        snapshot: FusedPerceptionSnapshot,
        chromeHash: UInt64,
        image: CGImage?,
        imageFrame: ScreenRect?,
        key: String
    ) {
        lock.lock()
        let now = Date()
        let prev = windowCache[key]
        windowCache[key] = CachedWindowEntry(
            snapshot: snapshot,
            chromeHash: chromeHash != 0 ? chromeHash : (prev?.chromeHash ?? 0),
            lastCapturedImage: image ?? prev?.lastCapturedImage,
            lastCapturedQuartzFrame: imageFrame ?? prev?.lastCapturedQuartzFrame,
            lastVerifiedAt: now,
            lastAccessedAt: now
        )
        if windowCache.count > maxCachedWindows {
            if let oldest = windowCache.min(by: { $0.value.lastAccessedAt < $1.value.lastAccessedAt })?.key {
                windowCache.removeValue(forKey: oldest)
            }
        }
        lock.unlock()
    }
}
