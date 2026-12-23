import AppKit
import Combine
import Foundation
import KeyPilotCore

/// Immutable render snapshot pushed from `KeyPilotController` to `OverlayCanvasView`.
struct OverlayRenderState {
    var isVisible: Bool = false
    var isLatched: Bool = false
    var mode: KeyPilotMode = .idle
    var overlayQuartzFrame: ScreenRect = ScreenRect(x: 0, y: 0, width: 1440, height: 900)
    var appContext: AppContext?
    var hints: [AssignedHint] = []
    var typedPrefix: String = ""
    var searchQuery: String = ""
    var searchMatches: [SearchMatch] = []
    var selectedSearchIndex: Int = 0
    var gridState: SpatialGridState?
    var gridSelectStartPoint: ScreenPoint?
    var pickDropPhase: PickDropStateMachine.Phase = .idle
    var textBlocks: [SelectableTextBlock] = []
    var textCopyStartBlock: SelectableTextBlock?
    var textCopyLineByLine: Bool = false
    var isScanningFullText: Bool = false
    var activeScrollArea: UIElement?
    var scrollAreaIndex: Int = 0
    var scrollAreaCount: Int = 0
    var activeSlider: SliderControlState?
    var toastMessage: String?
    var highlightMuscleMemory: Bool = true
    var discoveryMode: HintDiscoveryMode = .organicGridOnly
    var hudStyle: HUDStyle = .compactAutoAvoid
    var showHelpOverlay: Bool = false
    var isFrozenForDebug: Bool = false
    var latencyMs: Double = 0
    var channelSummary: String = ""
    var isRecordingMacro: Bool = false
    var recordedStepCount: Int = 0
}

/// Central @MainActor coordinator tying global keyboard interception, quasimode lifecycle,
/// tri-channel perception, muscle-memory hint allocation, actions, and floating overlay UI together.
@MainActor
final class KeyPilotController: ObservableObject {
    @Published private(set) var currentMode: KeyPilotMode = .idle
    @Published private(set) var lastLatencyMs: Double = 0
    @Published private(set) var lastChannelSummary: String = "就绪"
    @Published private(set) var memoryBindingCount: Int = 0
    @Published private(set) var isRecordingMacro: Bool = false
    @Published private(set) var recordedStepCount: Int = 0
    @Published private(set) var tapInstalled: Bool = false
    @Published private(set) var isFrozenForDebug: Bool = false
    @Published private(set) var toastText: String?

    let settingsStore: SettingsStore
    let permissionManager: PermissionManager
    let memoryStore: MuscleMemoryStore
    let macroEngine: MacroEngine
    let perceptionCoordinator: PerceptionCoordinator

    private let interceptor = GlobalEventInterceptor()
    private let synthesizer = ActionSynthesizer()
    private let allocator = StableHintAllocator()
    private let searchEngine = HintSearchEngine()
    private let textGrouping = TextBlockGrouping()
    private let mouseHotspotLearner = PassiveMouseHotspotLearner(promotionThreshold: 2, clusterRadiusPt: 18.0)
    private let overlayController = OverlayWindowController()

    private var quasimode = QuasimodeStateMachine()
    private var holdTimer: Timer?
    private var toastTimer: Timer?

    private var activeSnapshot: FusedPerceptionSnapshot?
    private var allHints: [AssignedHint] = []
    private var filteredHints: [AssignedHint] = []
    private var typedPrefix: String = ""
    private var searchQuery: String = ""
    private var searchMatches: [SearchMatch] = []
    private var selectedSearchIndex: Int = 0
    private var gridState: SpatialGridState?
    private var gridDisplayIndex: Int = 0
    private var gridSelectStartPoint: ScreenPoint?
    private var pickDrop = PickDropStateMachine()
    private var textBlocks: [SelectableTextBlock] = []
    private var rawFullTextOCR: [UIElement] = []
    private var textCopyStartBlock: SelectableTextBlock?
    private var textCopyLineByLine: Bool = false
    private var isScanningFullText: Bool = false
    private var scrollAreaIndex: Int = 0
    private var sliderState: SliderControlState?
    private var showHelpOverlay: Bool = false

    init(
        settingsStore: SettingsStore,
        permissionManager: PermissionManager,
        memoryStore: MuscleMemoryStore = MuscleMemoryStore(),
        macroEngine: MacroEngine = MacroEngine(),
        perceptionCoordinator: PerceptionCoordinator = PerceptionCoordinator()
    ) {
        self.settingsStore = settingsStore
        self.permissionManager = permissionManager
        self.memoryStore = memoryStore
        self.macroEngine = macroEngine
        self.perceptionCoordinator = perceptionCoordinator
        self.memoryBindingCount = memoryStore.totalCount

        applySettings(settingsStore.settings)
        settingsStore.onChange = { [weak self] newSettings in
            self?.applySettings(newSettings)
        }

        wireInterceptor()
    }

    func start() {
        permissionManager.startMonitoring()
        overlayController.prewarm()
        tapInstalled = interceptor.start()
        if settingsStore.settings.enableBackgroundPrewarm {
            perceptionCoordinator.startBackgroundPrewarm()
        }
    }

    func retryInstallEventTap() {
        permissionManager.refresh()
        interceptor.stop()
        tapInstalled = interceptor.start()
    }

    func stop() {
        cancelHoldTimer()
        interceptor.stop()
        perceptionCoordinator.stopBackgroundPrewarm()
        permissionManager.stopMonitoring()
        overlayController.hide()
    }

    func refreshMemoryCount() {
        memoryBindingCount = memoryStore.totalCount
    }

    func toggleManualActivation() {
        handleTransition(quasimode.toggleShortcutPressed())
    }

    func toggleFreezeForScreenshot() {
        isFrozenForDebug.toggle()
        if isFrozenForDebug && !quasimode.isActive {
            handleTransition(quasimode.toggleShortcutPressed())
        } else {
            syncInterceptorSession()
            renderOverlay()
        }
        showToast(isFrozenForDebug ? "📌 画面已冻结（可自由截图，按 ` 或 Esc 解冻）" : "已取消冻结")
    }

    func startMacroRecording() {
        let ctx = perceptionCoordinator.windowManager.readFrontmostWindowContext()
        macroEngine.startRecording(appBundleId: ctx.bundleId)
        isRecordingMacro = true
        recordedStepCount = 0
        showToast("● 开始录制宏（在操控模式下完成操作后点停止录制）", duration: 2.4)
    }

    @discardableResult
    func stopMacroRecording(name: String, triggerPhrase: String) -> MacroWorkflow? {
        let wf = macroEngine.finishRecording(name: name, triggerPhrase: triggerPhrase)
        isRecordingMacro = false
        recordedStepCount = 0
        if let wf {
            showToast("✓ 已保存宏「\(wf.name)」(\(wf.steps.count) 步)")
        }
        return wf
    }

    func cancelMacroRecording() {
        macroEngine.cancelRecording()
        isRecordingMacro = false
        recordedStepCount = 0
        showToast("已取消宏录制")
    }

    func executeMacro(_ workflow: MacroWorkflow) {
        macroEngine.markExecuted(id: workflow.id)
        let pid = activeSnapshot?.context.pid ?? perceptionCoordinator.windowManager.readFrontmostWindowContext().pid
        let snapshot = activeSnapshot

        Task { @MainActor in
            for step in workflow.steps {
                switch step {
                case .clickElement(let fp, _, let action):
                    if let elem = findLiveElement(matching: fp, in: snapshot) {
                        synthesizer.performClick(at: elem.frame.center, kind: action)
                    }
                case .clickMenu(let path):
                    _ = perceptionCoordinator.menuIndexer.triggerMenuPath(path, pid: pid)
                case .typeText(let text):
                    synthesizer.typeText(text)
                case .waitMs(let ms):
                    try? await Task.sleep(nanoseconds: UInt64(max(10, ms)) * 1_000_000)
                case .pickDrop(let srcFp, let dstFp):
                    if let s = findLiveElement(matching: srcFp, in: snapshot),
                       let d = findLiveElement(matching: dstFp, in: snapshot) {
                        synthesizer.performDrag(trajectory: PickDropStateMachine.buildTrajectory(from: s.frame.center, to: d.frame.center))
                    }
                case .windowLayout(let preset):
                    _ = perceptionCoordinator.windowManager.snapFrontmostWindow(to: preset)
                case .pressKey:
                    break
                }
                try? await Task.sleep(nanoseconds: 90_000_000)
            }
            showToast("⚡ 已执行宏「\(workflow.name)」")
        }
    }

    // MARK: - Setup & Wiring

    private func applySettings(_ settings: KeyPilotSettings) {
        quasimode.triggerMode = settings.triggerMode
        quasimode.holdDelayMs = settings.holdActivationDelayMs
        quasimode.tapMaxDurationMs = settings.tapMaxDurationMs
        interceptor.configure(triggerMode: settings.triggerMode)
        perceptionCoordinator.updateSettings(settings)
        if settings.enableBackgroundPrewarm {
            perceptionCoordinator.startBackgroundPrewarm()
        } else {
            perceptionCoordinator.stopBackgroundPrewarm()
        }
        if quasimode.isActive {
            renderOverlay()
        }
    }

    private func wireInterceptor() {
        interceptor.onTriggerModifierDown = { [weak self] nowMs in
            Task { @MainActor in
                guard let self else { return }
                if !self.quasimode.isActive {
                    self.perceptionCoordinator.hintUpcomingActivation()
                }
                self.handleTransition(self.quasimode.triggerModifierDown(nowMs: nowMs))
            }
        }
        interceptor.onTriggerModifierUp = { [weak self] nowMs in
            Task { @MainActor in
                guard let self else { return }
                self.handleTransition(self.quasimode.triggerModifierUp(nowMs: nowMs))
            }
        }
        interceptor.onOtherKeyDuringArming = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.handleTransition(self.quasimode.otherKeyPressedDuringArming())
            }
        }
        interceptor.onToggleShortcut = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.handleTransition(self.quasimode.toggleShortcutPressed())
            }
        }
        interceptor.onOutsideMouseDown = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.handleTransition(self.quasimode.forceDismiss())
            }
        }
        interceptor.onActiveKeyDown = { [weak self] keyEvent in
            Task { @MainActor in
                self?.handleActiveKey(keyEvent)
            }
        }
        interceptor.onPassiveMouseClick = { [weak self] point in
            Task { @MainActor in
                self?.handlePassiveMouseClick(at: point)
            }
        }
    }

    /// Passively observes repeated real mouse clicks on non-AX/non-OCR areas and promotes them
    /// (with 12×12 local visual patch verification!) into single-key Spatial Hotspots.
    private func handlePassiveMouseClick(at point: ScreenPoint) {
        guard settingsStore.settings.autoLearnRepeatedMouseClicks else { return }
        guard !quasimode.isActive else { return }

        let context = perceptionCoordinator.windowManager.readFrontmostWindowContext()
        guard context.bundleId != Bundle.main.bundleIdentifier,
              !context.windowFrame.isEmpty,
              context.windowFrame.contains(point) else {
            return
        }

        // Ignore clicks on menu bar or areas already covered by a recognized AX control
        if point.y <= 32.0 { return }
        let existing = perceptionCoordinator.cachedInteractiveElements(for: context)
        let hitsKnownAX = existing.contains { elem in
            elem.channel == .accessibility && elem.frame.contains(point)
        }
        if hitsKnownAX { return }

        let promoteSingle = settingsStore.settings.promoteMuscleMemoryToSingleKey
        let alphabet = settingsStore.settings.hintAlphabet

        Task { @MainActor [weak self] in
            guard let self else { return }
            // Sample local 12×12 visual patch around the clicked icon/button (non-blocking)
            let patch = await self.perceptionCoordinator.extractVisualPatch(
                at: point,
                context: context,
                preferFreshCapture: false
            )
            if let promoted = self.mouseHotspotLearner.observeClick(at: point, in: context, patch: patch) {
                let learned = self.memoryStore.recordSpatialHotspot(
                    at: promoted.clickPoint,
                    context: promoted.appContext,
                    visualPatch: promoted.patch,
                    promoteToSingleKey: promoteSingle,
                    useFullSingleKeyPool: self.settingsStore.settings.discoveryMode == .organicGridOnly,
                    spatialHotspotsOnly: self.settingsStore.settings.discoveryMode == .organicGridOnly,
                    alphabet: alphabet
                )
                self.memoryBindingCount = self.memoryStore.totalCount
                if learned.isNewlyLearned {
                    self.showToast("★ 自动记住高频点击热区 → 下次按 [\(learned.binding.code)] 直达", duration: 2.0)
                }
            }
        }
    }

    private func handleTransition(_ transition: ActivationTransition) {
        switch transition {
        case .none:
            syncInterceptorSession()
        case .startHoldTimer(let delayMs):
            syncInterceptorSession()
            cancelHoldTimer()
            holdTimer = Timer.scheduledTimer(withTimeInterval: Double(delayMs) / 1000.0, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.handleTransition(self.quasimode.holdTimerFired())
                }
            }
        case .cancelHoldTimer:
            cancelHoldTimer()
            syncInterceptorSession()
        case .activate(_, let initialMode):
            cancelHoldTimer()
            activateSession(initialMode: initialMode)
            syncInterceptorSession()
        case .deactivate:
            cancelHoldTimer()
            deactivateSession()
            syncInterceptorSession()
        }
    }

    private func syncInterceptorSession() {
        interceptor.setSessionState(
            isActive: quasimode.isActive,
            isLatched: quasimode.state == .activeLatched,
            isArming: quasimode.isArmingFromIdle,
            isFrozen: isFrozenForDebug
        )
    }

    private func cancelHoldTimer() {
        holdTimer?.invalidate()
        holdTimer = nil
    }

    // MARK: - Session Activation & Enrichment

    private func activateSession(initialMode: KeyPilotMode) {
        if !permissionManager.accessibilityGranted {
            showToast("⚠️ 请先在「系统设置 → 辅助功能」中允许 KeyPilot")
        }

        resetPerSessionState()
        currentMode = initialMode

        if settingsStore.settings.discoveryMode == .organicGridOnly {
            let snapshot = perceptionCoordinator.acquireOrganicSnapshot()
            lastLatencyMs = perceptionCoordinator.lastLookupLatencyMs
            applySnapshot(snapshot)

            // If no single-key shortcuts are visible on this screen yet, open directly into the Full-Screen Grid!
            if currentMode == .hint && allHints.isEmpty {
                enterGridMode()
            } else {
                renderOverlay()
            }

            // Refresh full-display image silently so newly saved hotspots have fresh 12×12 visual patches
            if settingsStore.settings.enableHybridVision {
                Task.detached(priority: .utility) { [weak self] in
                    await self?.perceptionCoordinator.prewarmIfChanged(force: true)
                }
            }
            return
        }

        let snapshot = perceptionCoordinator.acquireImmediateSnapshot { [weak self] enriched in
            Task { @MainActor in
                guard let self, self.quasimode.isActive else { return }
                // Avoid shifting badges mid-typing; merge smoothly when prefix is empty
                if enriched.context.bundleId == self.activeSnapshot?.context.bundleId && self.typedPrefix.isEmpty {
                    self.applySnapshot(enriched)
                    self.renderOverlay()
                }
            }
        }

        lastLatencyMs = perceptionCoordinator.lastLookupLatencyMs
        applySnapshot(snapshot)
        renderOverlay()
    }

    private func deactivateSession() {
        currentMode = .idle
        resetPerSessionState()
        if toastText == nil {
            overlayController.hide()
        } else {
            // Keep minimal toast visible briefly while clearing hints
            renderOverlay(toastOnly: true)
        }
    }

    private func resetPerSessionState() {
        typedPrefix = ""
        searchQuery = ""
        searchMatches = []
        selectedSearchIndex = 0
        gridState = nil
        gridSelectStartPoint = nil
        pickDrop.cancel()
        textBlocks = []
        rawFullTextOCR = []
        textCopyStartBlock = nil
        textCopyLineByLine = false
        isScanningFullText = false
        scrollAreaIndex = 0
        sliderState = nil
        showHelpOverlay = false
        isFrozenForDebug = false
    }

    private func applySnapshot(_ snapshot: FusedPerceptionSnapshot) {
        activeSnapshot = snapshot

        let isOrganic = (settingsStore.settings.discoveryMode == .organicGridOnly)
        let liveDisplay = perceptionCoordinator.latestDisplayFrame(for: snapshot.context)
        let existingForDedup = isOrganic ? [] : snapshot.interactiveElements
        let verifiedHotspots = memoryStore.verifiedSpatialHotspotElements(
            for: snapshot.context,
            liveImage: liveDisplay?.image,
            windowQuartzFrame: liveDisplay?.quartzFrame ?? snapshot.context.screenFrame,
            existingElements: existingForDedup
        )

        let combinedElements = isOrganic ? verifiedHotspots : (verifiedHotspots + snapshot.interactiveElements)
        lastChannelSummary = isOrganic
            ? "单键热区 \(verifiedHotspots.count)"
            : "AX \(snapshot.axCount) · OCR \(snapshot.ocrCount) · 热区 \(verifiedHotspots.count)"

        let allocated = allocator.allocate(
            elements: combinedElements,
            context: snapshot.context,
            memoryStore: memoryStore,
            alphabet: settingsStore.settings.hintAlphabet,
            maxHints: settingsStore.settings.maxVisibleHints,
            singleKeyOnly: isOrganic
        )
        allHints = allocated
        recomputeFilteredHints()

        if currentMode == .search || currentMode == .menuCommand {
            updateSearchMatches()
        } else if currentMode == .textCopy {
            let source = !rawFullTextOCR.isEmpty
                ? rawFullTextOCR
                : (snapshot.ocrElements.isEmpty ? snapshot.interactiveElements : snapshot.ocrElements)
            textBlocks = textGrouping.buildBlocks(
                from: source,
                alphabet: settingsStore.settings.hintAlphabet,
                lineByLine: textCopyLineByLine
            )
        }
    }

    // MARK: - Keyboard Dispatch While Active

    private func handleActiveKey(_ event: InterceptedKeyEvent) {
        if event.characters == "`" && currentMode != .search && currentMode != .menuCommand {
            isFrozenForDebug.toggle()
            syncInterceptorSession()
            renderOverlay()
            showToast(isFrozenForDebug ? "📌 画面已冻结（截图不消失，按 ` 或 Esc 退出）" : "已取消冻结")
            return
        }

        if event.characters == "?" && currentMode != .search && currentMode != .menuCommand {
            showHelpOverlay.toggle()
            renderOverlay()
            return
        }

        if event.isEscape {
            if showHelpOverlay {
                showHelpOverlay = false
                renderOverlay()
                return
            }
            // If user typed something or zoomed grid, step back first; otherwise dismiss
            if currentMode == .grid, gridState?.undoZoom() == true {
                renderOverlay()
                return
            }
            if !typedPrefix.isEmpty {
                typedPrefix = ""
                recomputeFilteredHints()
                renderOverlay()
                return
            }
            if currentMode != .hint {
                currentMode = .hint
                resetPerSessionState()
                recomputeFilteredHints()
                renderOverlay()
                return
            }
            handleTransition(quasimode.forceDismiss())
            return
        }

        switch currentMode {
        case .idle:
            break
        case .hint:
            handleHintModeKey(event)
        case .search, .menuCommand:
            handleSearchModeKey(event)
        case .grid:
            handleGridModeKey(event)
        case .pickDrop:
            handlePickDropModeKey(event)
        case .textCopy:
            handleTextCopyModeKey(event)
        case .scroll:
            handleScrollModeKey(event)
        case .slider:
            handleSliderModeKey(event)
        case .windowManage:
            handleWindowModeKey(event)
        }
    }

    // MARK: - Hint Mode (Unified Entry + Muscle Memory + Auto Search Fallback)

    private func handleHintModeKey(_ event: InterceptedKeyEvent) {
        // Quick mode switches (single unmistakable punctuation keys)
        if typedPrefix.isEmpty {
            switch event.characters {
            case "/":
                enterSearchMode(initialQuery: "", menuFocus: false)
                return
            case "\\":
                enterSearchMode(initialQuery: "", menuFocus: true)
                return
            case ";":
                enterGridMode()
                return
            case ",":
                enterPickDropMode()
                return
            case ".":
                enterTextCopyMode()
                return
            case "]":
                enterScrollMode()
                return
            case "[":
                enterWindowMode()
                return
            case "=":
                enterSliderMode()
                return
            default:
                break
            }
            if event.isSpace {
                enterGridMode()
                return
            }
            if event.isDownArrow || event.isUpArrow || event.isLeftArrow || event.isRightArrow {
                enterScrollMode()
                handleScrollModeKey(event)
                return
            }
        }

        if event.isBackspace {
            if !typedPrefix.isEmpty {
                typedPrefix.removeLast()
                recomputeFilteredHints()
                renderOverlay()
            }
            return
        }

        if event.isReturn && !filteredHints.isEmpty {
            let kind = clickActionFromModifiers(event)
            triggerHint(filteredHints[0], actionKind: kind)
            return
        }

        let ch = event.characters.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ch.count == 1, ch.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) else {
            return
        }

        let candidatePrefix = typedPrefix + ch.uppercased()
        let status = allocator.evaluate(typed: candidatePrefix, hints: allHints)
        switch status {
        case .exact(let hint):
            let kind = clickActionFromModifiers(event)
            triggerHint(hint, actionKind: kind)
        case .prefixMatches(let matches):
            typedPrefix = candidatePrefix
            filteredHints = matches
            renderOverlay()
        case .noMatch:
            if settingsStore.settings.discoveryMode == .organicGridOnly {
                showToast("未绑定 [\(candidatePrefix)] · 按 Space / ; 打开全屏网格创建单键")
            } else {
                // Seamless automatic fallback into Screen Text Search with everything the user typed!
                enterSearchMode(initialQuery: (typedPrefix + ch).lowercased(), menuFocus: false)
            }
        }
    }

    private func triggerHint(_ hint: AssignedHint, actionKind: ClickActionKind) {
        guard let context = activeSnapshot?.context else { return }

        // ★ CORE MUSCLE MEMORY PERSISTENCE + SINGLE-KEY AUTO-PROMOTION ★
        // If triggered with a 2-letter code (e.g. NG), auto-upgrade to an ergonomic single key (F, D, S...);
        // if already triggered with a single key (e.g. K), keep that exact single key unchanged!
        let liveFrame = perceptionCoordinator.latestCapturedFrame(for: context)
        let clickPoint = hint.element.preferredClickPoint
        let capturedPatch = liveFrame.flatMap {
            VisualPatchSignature.extract(from: $0.image, windowQuartzFrame: $0.quartzFrame, at: clickPoint)
        }

        let learn = memoryStore.recordHintTrigger(
            element: hint.element,
            fingerprint: hint.fingerprint,
            code: hint.code,
            context: context,
            promoteToSingleKey: settingsStore.settings.promoteMuscleMemoryToSingleKey,
            visualPatch: capturedPatch
        )
        memoryBindingCount = memoryStore.totalCount

        if isRecordingMacro {
            macroEngine.record(
                step: .clickElement(
                    fingerprint: hint.fingerprint,
                    fallbackLabel: hint.element.displayLabel,
                    action: actionKind
                )
            )
            recordedStepCount = macroEngine.recordedStepCount
        }

        // 1. Clear any existing toast and fully hide overlay FIRST so WindowServer hit-tests directly onto the target app
        toastTimer?.invalidate()
        toastText = nil
        handleTransition(quasimode.forceDismiss())
        overlayController.hide()

        let label = String(hint.element.displayLabel.prefix(16))
        let toastMsg: String?
        if learn.promotedToSingleKey {
            toastMsg = "★ 已升级为单键「\(label)」→ 下次直接按 [\(learn.binding.code)]"
        } else if learn.isNewlyLearned {
            toastMsg = "★ 已记住「\(label)」→ 快捷键 [\(learn.binding.code)]"
        } else {
            toastMsg = nil
        }

        // 2. For native window controls (close/minimize/fullscreen), AXPress is instant & infallible;
        //    for everything else, warp cursor + clean privateState CGEvent click + AX focus assist for text fields!
        if actionKind == .leftClick,
           hint.element.channel == .accessibility,
           hint.element.role == .windowControl,
           perceptionCoordinator.axScanner.performAXPress(elementId: hint.element.id) {
            if let toastMsg {
                showToast(toastMsg)
            }
            return
        }

        synthesizer.performClick(at: clickPoint, kind: actionKind, targetPid: context.pid, preDelayMs: 28) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if hint.element.channel == .accessibility && hint.element.role == .textField {
                    _ = self.perceptionCoordinator.axScanner.focusElement(elementId: hint.element.id)
                }
                // 3. Only display learning toast AFTER the click has completely landed!
                if let toastMsg {
                    self.showToast(toastMsg)
                }
            }
        }
    }

    // MARK: - Search & Menu/Macro Command Palette Mode

    private func enterSearchMode(initialQuery: String, menuFocus: Bool) {
        currentMode = menuFocus ? .menuCommand : .search
        searchQuery = initialQuery
        selectedSearchIndex = 0
        typedPrefix = ""
        updateSearchMatches()
        renderOverlay()

        // Lazily populate menu bar commands if cache was cold so `\` and `/` always include deep menus
        if let snap = activeSnapshot, snap.menuItems.isEmpty {
            perceptionCoordinator.loadMenusAsync(for: snap.context.pid) { [weak self] menus in
                Task { @MainActor in
                    guard let self, !menus.isEmpty, let cur = self.activeSnapshot, cur.context.pid == snap.context.pid else { return }
                    self.activeSnapshot = FusedPerceptionSnapshot(
                        context: cur.context,
                        interactiveElements: cur.interactiveElements,
                        scrollableAreas: cur.scrollableAreas,
                        sliders: cur.sliders,
                        ocrElements: cur.ocrElements,
                        menuItems: menus,
                        axCount: cur.axCount,
                        ocrCount: cur.ocrCount,
                        visionIconCount: cur.visionIconCount,
                        fusionLatencyMs: cur.fusionLatencyMs,
                        capturedAt: cur.capturedAt
                    )
                    if self.currentMode == .search || self.currentMode == .menuCommand {
                        self.updateSearchMatches()
                        self.renderOverlay()
                    }
                }
            }
        }
    }

    private func handleSearchModeKey(_ event: InterceptedKeyEvent) {
        if event.isBackspace {
            if !searchQuery.isEmpty {
                searchQuery.removeLast()
                selectedSearchIndex = 0
                updateSearchMatches()
                renderOverlay()
            } else {
                currentMode = .hint
                renderOverlay()
            }
            return
        }
        if event.isDownArrow || (event.isTab && !event.isShift) {
            if !searchMatches.isEmpty {
                selectedSearchIndex = (selectedSearchIndex + 1) % searchMatches.count
                renderOverlay()
            }
            return
        }
        if event.isUpArrow || (event.isTab && event.isShift) {
            if !searchMatches.isEmpty {
                selectedSearchIndex = (selectedSearchIndex - 1 + searchMatches.count) % searchMatches.count
                renderOverlay()
            }
            return
        }
        if event.isReturn {
            if !searchMatches.isEmpty, selectedSearchIndex < searchMatches.count {
                executeSearchMatch(searchMatches[selectedSearchIndex], actionKind: clickActionFromModifiers(event))
            } else if settingsStore.settings.enableLocalLLMRouter && !searchQuery.isEmpty {
                triggerLocalLLMRoute(instruction: searchQuery)
            }
            return
        }

        if !event.characters.isEmpty {
            searchQuery.append(event.characters)
            selectedSearchIndex = 0
            updateSearchMatches()
            renderOverlay()
        }
    }

    private func updateSearchMatches() {
        let menus = activeSnapshot?.menuItems ?? []
        let bundleId = activeSnapshot?.context.bundleId ?? ""
        let macros = macroEngine.workflows(forApp: bundleId)
        let hintsToSearch = currentMode == .menuCommand ? [] : allHints
        searchMatches = searchEngine.search(
            query: searchQuery,
            hints: hintsToSearch,
            menuItems: menus,
            macros: macros,
            limit: 10
        )
        if selectedSearchIndex >= searchMatches.count {
            selectedSearchIndex = 0
        }
    }

    private func executeSearchMatch(_ match: SearchMatch, actionKind: ClickActionKind) {
        guard let context = activeSnapshot?.context else { return }

        switch match.target {
        case .hint(let hint):
            // ★ SEARCH-TO-MUSCLE-MEMORY LOOP ★
            // Clicking via search reserves a clean permanent home-row shortcut for this element
            // and subtly teaches the user so next time they can hit it directly!
            let learned = memoryStore.learnFromSearchSelection(
                element: hint.element,
                fingerprint: hint.fingerprint,
                context: context,
                displayedHintCode: hint.code,
                alphabet: settingsStore.settings.hintAlphabet,
                promoteToSingleKey: settingsStore.settings.promoteMuscleMemoryToSingleKey
            )
            memoryBindingCount = memoryStore.totalCount

            if isRecordingMacro {
                macroEngine.record(
                    step: .clickElement(
                        fingerprint: hint.fingerprint,
                        fallbackLabel: hint.element.displayLabel,
                        action: actionKind
                    )
                )
                recordedStepCount = macroEngine.recordedStepCount
            }

            handleTransition(quasimode.forceDismiss())
            overlayController.hide()
            let shouldTeach = settingsStore.settings.teachShortcutsFromSearch
            let label = String(hint.element.displayLabel.prefix(16))
            let learnedCode = learned.binding.code

            synthesizer.performClick(at: hint.element.preferredClickPoint, kind: actionKind, targetPid: context.pid, preDelayMs: 28) { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    if hint.element.channel == .accessibility && hint.element.role == .textField {
                        _ = self.perceptionCoordinator.axScanner.focusElement(elementId: hint.element.id)
                    }
                    if shouldTeach {
                        self.showToast("★ 下次按 [\(learnedCode)] 直达「\(label)」", duration: 2.0)
                    }
                }
            }

        case .menuItem(let menu):
            if isRecordingMacro {
                macroEngine.record(step: .clickMenu(path: menu.menuPath))
                recordedStepCount = macroEngine.recordedStepCount
            }
            handleTransition(quasimode.forceDismiss())
            let ok = perceptionCoordinator.menuIndexer.triggerMenuItem(elementId: menu.id)
            if ok {
                showToast("⌘ 已执行菜单「\(menu.displayLabel)」")
            }

        case .macro(let workflow):
            handleTransition(quasimode.forceDismiss())
            executeMacro(workflow)
        }
    }

    private func triggerLocalLLMRoute(instruction: String) {
        let hints = allHints
        let menus = activeSnapshot?.menuItems ?? []
        let endpoint = settingsStore.settings.localLLMEndpoint
        let model = settingsStore.settings.localLLMModel
        showToast("🤖 本地模型路由中…", duration: 2.5)

        Task { @MainActor in
            guard let plan = await macroEngine.routeWithLocalLLM(
                instruction: instruction,
                hints: hints,
                menuItems: menus,
                endpoint: endpoint,
                model: model
            ) else {
                showToast("本地模型未返回匹配动作")
                return
            }
            handleTransition(quasimode.forceDismiss())
            switch plan {
            case .clickHint(let h):
                synthesizer.performClick(at: h.element.frame.center, kind: .leftClick)
            case .clickMenu(let m):
                _ = perceptionCoordinator.menuIndexer.triggerMenuItem(elementId: m.id)
            case .multiStepHints(let list):
                for h in list {
                    synthesizer.performClick(at: h.element.frame.center, kind: .leftClick)
                    try? await Task.sleep(nanoseconds: 160_000_000)
                }
            case .runMacro(let wf):
                executeMacro(wf)
            }
        }
    }

    // MARK: - Full-Screen Spatial Grid Mode (100% Display Coverage)

    private func enterGridMode() {
        currentMode = .grid
        gridSelectStartPoint = nil
        let allScreens = NSScreen.screens.map { ScreenCoordinateConverter.appKitToQuartz($0.frame) }
        let activeScreen = activeSnapshot?.context.screenFrame
        let bounds: ScreenRect
        if let s = activeScreen, !s.isEmpty {
            bounds = s
            gridDisplayIndex = allScreens.firstIndex(where: { $0.iou(with: s) > 0.5 }) ?? 0
        } else {
            bounds = allScreens.first ?? ScreenCoordinateConverter.unionDisplayQuartzFrame()
            gridDisplayIndex = 0
        }
        gridState = SpatialGridState(bounds: bounds)
        renderOverlay()
    }

    private func handleGridModeKey(_ event: InterceptedKeyEvent) {
        guard var grid = gridState else { return }

        if event.isBackspace {
            _ = grid.undoZoom()
            gridState = grid
            renderOverlay()
            return
        }

        if event.isTab {
            let allScreens = NSScreen.screens.map { ScreenCoordinateConverter.appKitToQuartz($0.frame) }
            if allScreens.count > 1 {
                gridDisplayIndex = (gridDisplayIndex + 1) % allScreens.count
                gridState = SpatialGridState(bounds: allScreens[gridDisplayIndex])
                renderOverlay()
            }
            return
        }

        let upper = event.characters.uppercased()

        // Two-point native drag-select & copy (`V` -> move -> `V`)
        if upper == "V" {
            if let startPt = gridSelectStartPoint {
                let endPt = grid.cursorPoint
                gridSelectStartPoint = nil
                let context = activeSnapshot?.context ?? perceptionCoordinator.windowManager.readFrontmostWindowContext()
                toastTimer?.invalidate()
                toastText = nil
                handleTransition(quasimode.forceDismiss())
                overlayController.hide()
                let traj = PickDropStateMachine.buildTrajectory(from: startPt, to: endPt)
                synthesizer.performDragSelectAndCopy(trajectory: traj, targetPid: context.pid) { [weak self] in
                    Task { @MainActor in
                        self?.showToast("📋 已划选并复制 (⌘C)", duration: 1.8)
                    }
                }
            } else {
                gridSelectStartPoint = grid.cursorPoint
                renderOverlay()
                showToast("已定选区起点 · 移到终点再按 V 拖选并复制", duration: 2.0)
            }
            return
        }

        if event.isSpace || event.isReturn {
            let point = grid.cursorPoint
            let action: ClickActionKind = event.isOption ? .doubleClick : (event.isControl ? .rightClick : .leftClick)
            let shouldLearnHotspot = settingsStore.settings.autoLearnGridHotspots && !event.isShift
            let context = activeSnapshot?.context ?? perceptionCoordinator.windowManager.readFrontmostWindowContext()
            let isInsideActiveWindow = !context.windowFrame.isEmpty && context.windowFrame.contains(point)
            let liveDisplay = perceptionCoordinator.latestDisplayFrame(for: context)
            let immediatePatch = liveDisplay.flatMap {
                VisualPatchSignature.extract(from: $0.image, windowQuartzFrame: $0.quartzFrame, at: point)
            }

            toastTimer?.invalidate()
            toastText = nil
            handleTransition(quasimode.forceDismiss())
            overlayController.hide()

            var learnedHotspotCode: String?
            if shouldLearnHotspot {
                let learned = memoryStore.recordSpatialHotspot(
                    at: point,
                    context: context,
                    visualPatch: immediatePatch,
                    isGlobalScreen: !isInsideActiveWindow,
                    promoteToSingleKey: true,
                    useFullSingleKeyPool: settingsStore.settings.discoveryMode == .organicGridOnly,
                    spatialHotspotsOnly: settingsStore.settings.discoveryMode == .organicGridOnly,
                    alphabet: settingsStore.settings.hintAlphabet
                )
                memoryBindingCount = memoryStore.totalCount
                learnedHotspotCode = learned.binding.code
            }

            synthesizer.performClick(
                at: point,
                kind: action,
                targetPid: isInsideActiveWindow ? context.pid : 0,
                preDelayMs: 28
            ) { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    if let code = learnedHotspotCode {
                        let scopeTag = isInsideActiveWindow ? "窗口" : "全屏"
                        let patchTag = immediatePatch != nil ? "·图像校验" : ""
                        self.showToast("★ 已记住\(scopeTag)单键热区\(patchTag) → 下次直接按 [\(code)]", duration: 2.2)
                    }
                }
            }
            return
        }

        if grid.zoom(key: upper) {
            gridState = grid
            renderOverlay()
            return
        }

        // Fine pixel nudge with H J K L or arrows (Shift = 4pt ultra-precision)
        let step: Double = event.isShift ? 4.0 : 16.0
        if upper == "H" || event.isLeftArrow {
            grid.nudge(dx: -step, dy: 0)
        } else if upper == "L" || event.isRightArrow {
            grid.nudge(dx: step, dy: 0)
        } else if upper == "K" || event.isUpArrow {
            grid.nudge(dx: 0, dy: -step)
        } else if upper == "J" || event.isDownArrow {
            grid.nudge(dx: 0, dy: step)
        } else if upper == "F" {
            // Switch grid to ALL monitors union
            grid = SpatialGridState(bounds: ScreenCoordinateConverter.unionDisplayQuartzFrame())
        }
        gridState = grid
        renderOverlay()
    }

    // MARK: - Two-Step Pick & Drop Mode

    private func enterPickDropMode() {
        currentMode = .pickDrop
        typedPrefix = ""
        pickDrop.begin()
        recomputeFilteredHints()
        renderOverlay()
    }

    private func handlePickDropModeKey(_ event: InterceptedKeyEvent) {
        if event.isBackspace && !typedPrefix.isEmpty {
            typedPrefix.removeLast()
            recomputeFilteredHints()
            renderOverlay()
            return
        }
        let ch = event.characters.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ch.count == 1, ch.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) else { return }

        let next = typedPrefix + ch.uppercased()
        switch allocator.evaluate(typed: next, hints: allHints) {
        case .exact(let hint):
            typedPrefix = ""
            if let trajectory = pickDrop.selectPoint(hint.element.frame.center, label: hint.element.displayLabel) {
                handleTransition(quasimode.forceDismiss())
                synthesizer.performDrag(trajectory: trajectory)
                showToast("⇄ 已完成两步抓放拖拽")
            } else {
                recomputeFilteredHints()
                renderOverlay()
            }
        case .prefixMatches(let matches):
            typedPrefix = next
            filteredHints = matches
            renderOverlay()
        case .noMatch:
            typedPrefix = ""
            recomputeFilteredHints()
            renderOverlay()
        }
    }

    // MARK: - OCR Text Block Copy Mode

    private func enterTextCopyMode() {
        currentMode = .textCopy
        typedPrefix = ""
        textCopyStartBlock = nil
        textCopyLineByLine = false
        rawFullTextOCR = []
        let source = (activeSnapshot?.ocrElements.isEmpty == false)
            ? activeSnapshot!.ocrElements
            : (activeSnapshot?.interactiveElements ?? [])
        textBlocks = textGrouping.buildBlocks(
            from: source,
            alphabet: settingsStore.settings.hintAlphabet,
            lineByLine: textCopyLineByLine
        )
        isScanningFullText = true
        renderOverlay()

        if let ctx = activeSnapshot?.context {
            perceptionCoordinator.scanFullTextBlocksAsync(for: ctx) { [weak self] fullOCR in
                Task { @MainActor in
                    guard let self else { return }
                    self.isScanningFullText = false
                    guard self.currentMode == .textCopy else { return }
                    if !fullOCR.isEmpty {
                        self.rawFullTextOCR = fullOCR
                        self.textBlocks = self.textGrouping.buildBlocks(
                            from: fullOCR,
                            alphabet: self.settingsStore.settings.hintAlphabet,
                            lineByLine: self.textCopyLineByLine
                        )
                    }
                    self.renderOverlay()
                }
            }
        } else {
            isScanningFullText = false
            renderOverlay()
        }
    }

    private func handleTextCopyModeKey(_ event: InterceptedKeyEvent) {
        if event.isTab {
            textCopyLineByLine.toggle()
            typedPrefix = ""
            textCopyStartBlock = nil
            let source = !rawFullTextOCR.isEmpty
                ? rawFullTextOCR
                : (activeSnapshot?.ocrElements.isEmpty == false ? activeSnapshot!.ocrElements : (activeSnapshot?.interactiveElements ?? []))
            textBlocks = textGrouping.buildBlocks(
                from: source,
                alphabet: settingsStore.settings.hintAlphabet,
                lineByLine: textCopyLineByLine
            )
            renderOverlay()
            return
        }
        if event.isBackspace && !typedPrefix.isEmpty {
            typedPrefix.removeLast()
            renderOverlay()
            return
        }
        let ch = event.characters.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ch.count == 1, ch.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) else { return }

        let candidate = typedPrefix + ch.uppercased()
        if let exact = textBlocks.first(where: { $0.code == candidate }) {
            typedPrefix = ""
            if event.isShift && textCopyStartBlock == nil {
                // Shift+code locks start block for multi-block range copy!
                textCopyStartBlock = exact
                renderOverlay()
                return
            }
            let copiedText: String
            if let start = textCopyStartBlock,
               let rangeText = textGrouping.extractRange(startCode: start.code, endCode: exact.code, blocks: textBlocks) {
                copiedText = rangeText
            } else {
                copiedText = exact.text
            }
            synthesizer.copyToClipboard(copiedText)
            handleTransition(quasimode.forceDismiss())
            showToast("📋 已复制 \(copiedText.count) 字到剪贴板")
            return
        }

        if textBlocks.contains(where: { $0.code.hasPrefix(candidate) }) {
            typedPrefix = candidate
            renderOverlay()
        } else {
            typedPrefix = ""
            renderOverlay()
        }
    }

    // MARK: - Smooth Inertial Scroll Mode

    private func enterScrollMode() {
        currentMode = .scroll
        scrollAreaIndex = 0
        renderOverlay()
    }

    private func handleScrollModeKey(_ event: InterceptedKeyEvent) {
        let areas = activeSnapshot?.scrollableAreas ?? []
        guard !areas.isEmpty else { return }

        if event.isTab {
            scrollAreaIndex = (scrollAreaIndex + 1) % areas.count
            renderOverlay()
            return
        }

        let target = areas[scrollAreaIndex % areas.count]
        let speed = settingsStore.settings.scrollSpeed
        let upper = event.characters.uppercased()

        let step: Double = event.isShift ? 560.0 : 240.0
        if event.isSpace {
            let delta = event.isShift ? 520.0 : -520.0
            synthesizer.performSmoothScroll(at: target.frame.center, dx: 0, dy: delta, speedMultiplier: speed)
        } else if upper == "J" || event.isDownArrow {
            synthesizer.performSmoothScroll(at: target.frame.center, dx: 0, dy: -step, speedMultiplier: speed)
        } else if upper == "K" || event.isUpArrow {
            synthesizer.performSmoothScroll(at: target.frame.center, dx: 0, dy: step, speedMultiplier: speed)
        } else if upper == "H" || event.isLeftArrow {
            synthesizer.performSmoothScroll(at: target.frame.center, dx: step * 0.8, dy: 0, speedMultiplier: speed)
        } else if upper == "L" || event.isRightArrow {
            synthesizer.performSmoothScroll(at: target.frame.center, dx: -step * 0.8, dy: 0, speedMultiplier: speed)
        } else if upper == "D" {
            synthesizer.performSmoothScroll(at: target.frame.center, dx: 0, dy: -820.0, speedMultiplier: speed)
        } else if upper == "U" {
            synthesizer.performSmoothScroll(at: target.frame.center, dx: 0, dy: 820.0, speedMultiplier: speed)
        }
    }

    // MARK: - Slider Precision Mode

    private func enterSliderMode() {
        let sliders = activeSnapshot?.sliders ?? []
        guard let first = sliders.first else {
            showToast("当前窗口未检测到滑块/进度条，可用 ; 网格定位")
            return
        }
        currentMode = .slider
        sliderState = SliderControlState(element: first)
        renderOverlay()
    }

    private func handleSliderModeKey(_ event: InterceptedKeyEvent) {
        guard var slider = sliderState else { return }
        let upper = event.characters.uppercased()
        var changed = false

        if event.isTab, let sliders = activeSnapshot?.sliders, sliders.count > 1 {
            if let curIdx = sliders.firstIndex(where: { $0.id == slider.element.id }) {
                let next = sliders[(curIdx + 1) % sliders.count]
                sliderState = SliderControlState(element: next)
                renderOverlay()
            }
            return
        }

        let delta = event.isShift ? 1.0 : 5.0
        if upper == "H" || event.isLeftArrow {
            _ = slider.step(deltaPercent: -delta)
            changed = true
        } else if upper == "L" || event.isRightArrow {
            _ = slider.step(deltaPercent: delta)
            changed = true
        } else if let digit = Int(upper), (0...9).contains(digit) {
            _ = slider.jump(toNormalized: Double(digit) / 10.0)
            changed = true
        } else if upper == "0" {
            _ = slider.jump(toNormalized: 0.0)
            changed = true
        }

        if changed {
            sliderState = slider
            if let nativeVal = slider.nativeAXValue,
               perceptionCoordinator.axScanner.setSliderNativeValue(elementId: slider.element.id, value: nativeVal) {
                // Applied natively via AX
            } else {
                synthesizer.performClick(at: slider.targetScreenPoint, kind: .leftClick)
            }
            renderOverlay()
        }
    }

    // MARK: - Window Tiling & Multi-Monitor Mode

    private func enterWindowMode() {
        currentMode = .windowManage
        renderOverlay()
    }

    private func handleWindowModeKey(_ event: InterceptedKeyEvent) {
        if event.isTab {
            _ = perceptionCoordinator.windowManager.cycleWindowsOfFrontmostApp()
            showToast("⧉ 已切换应用窗口")
            return
        }

        let key = event.characters.uppercased()
        if let preset = WindowSnapPreset.allCases.first(where: { $0.defaultKeyHint == key }) {
            let ok = perceptionCoordinator.windowManager.snapFrontmostWindow(to: preset)
            if isRecordingMacro {
                macroEngine.record(step: .windowLayout(preset))
                recordedStepCount = macroEngine.recordedStepCount
            }
            if ok {
                showToast("◧ 窗口已调整：\(preset.displayTitle)")
            }
            handleTransition(quasimode.forceDismiss())
        }
    }

    // MARK: - Helpers

    private func clickActionFromModifiers(_ event: InterceptedKeyEvent) -> ClickActionKind {
        if event.isShift { return .rightClick }
        if event.isOption { return .doubleClick }
        if event.isControl { return .hoverOnly }
        return .leftClick
    }

    private func recomputeFilteredHints() {
        if typedPrefix.isEmpty {
            filteredHints = allHints
        } else {
            filteredHints = allHints.filter { $0.code.hasPrefix(typedPrefix) }
        }
    }

    private func findLiveElement(matching fp: SemanticFingerprint, in snapshot: FusedPerceptionSnapshot?) -> UIElement? {
        guard let snapshot else { return nil }
        var best: (UIElement, Double)?
        for elem in snapshot.interactiveElements {
            let liveFp = SemanticFingerprint.make(for: elem, in: snapshot.context)
            let score = fp.matchScore(against: liveFp)
            if score >= MuscleMemoryStore.minimumMatchThreshold {
                if best == nil || score > best!.1 {
                    best = (elem, score)
                }
            }
        }
        return best?.0
    }

    private func showToast(_ message: String, duration: TimeInterval = 1.65) {
        toastText = message
        toastTimer?.invalidate()
        renderOverlay(toastOnly: !quasimode.isActive)
        toastTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.toastText = nil
                if !self.quasimode.isActive {
                    self.overlayController.hide()
                } else {
                    self.renderOverlay()
                }
            }
        }
    }

    private func renderOverlay(toastOnly: Bool = false) {
        let unionFrame = ScreenCoordinateConverter.unionDisplayQuartzFrame()
        let areas = activeSnapshot?.scrollableAreas ?? []
        let activeScroll = areas.isEmpty ? nil : areas[scrollAreaIndex % areas.count]

        let state = OverlayRenderState(
            isVisible: quasimode.isActive || toastText != nil,
            isLatched: quasimode.state == .activeLatched,
            mode: toastOnly ? .idle : currentMode,
            overlayQuartzFrame: unionFrame,
            appContext: activeSnapshot?.context,
            hints: toastOnly ? [] : filteredHints,
            typedPrefix: typedPrefix,
            searchQuery: searchQuery,
            searchMatches: searchMatches,
            selectedSearchIndex: selectedSearchIndex,
            gridState: toastOnly ? nil : gridState,
            gridSelectStartPoint: toastOnly ? nil : gridSelectStartPoint,
            pickDropPhase: pickDrop.phase,
            textBlocks: toastOnly ? [] : textBlocks,
            textCopyStartBlock: textCopyStartBlock,
            textCopyLineByLine: textCopyLineByLine,
            isScanningFullText: isScanningFullText,
            activeScrollArea: toastOnly ? nil : activeScroll,
            scrollAreaIndex: scrollAreaIndex,
            scrollAreaCount: areas.count,
            activeSlider: toastOnly ? nil : sliderState,
            toastMessage: toastText,
            highlightMuscleMemory: settingsStore.settings.highlightMuscleMemoryBadges,
            discoveryMode: settingsStore.settings.discoveryMode,
            hudStyle: settingsStore.settings.hudStyle,
            showHelpOverlay: showHelpOverlay,
            isFrozenForDebug: isFrozenForDebug,
            latencyMs: lastLatencyMs,
            channelSummary: lastChannelSummary,
            isRecordingMacro: isRecordingMacro,
            recordedStepCount: recordedStepCount
        )
        overlayController.update(state: state)
    }
}
