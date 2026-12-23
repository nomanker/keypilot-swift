import Foundation
import Testing
@testable import KeyPilotCore

@Suite("Interaction Engines (Quasimode, Grid, PickDrop, Scroll, Slider, Window, Macro)")
struct InteractionEnginesTests {
    @Test("Single-tap Right Command toggles without holding and passes through Cmd+C")
    func singleTapToggleLifecycle() {
        var sm = QuasimodeStateMachine(triggerMode: .rightCommandTapAndOptionSpace, tapMaxDurationMs: 380)

        // Tap Right Cmd (down at 1000ms, up at 1120ms) -> activates latched (hands free!)
        #expect(sm.triggerModifierDown(nowMs: 1000) == .none)
        #expect(sm.isArmingFromIdle)
        #expect(sm.triggerModifierUp(nowMs: 1120) == .activate(isLatched: true, initialMode: .hint))
        #expect(sm.state == .activeLatched)
        #expect(sm.isActive)

        // Tap Right Cmd again while active -> deactivates
        #expect(sm.triggerModifierDown(nowMs: 2000) == .none)
        #expect(sm.isActive)
        #expect(sm.triggerModifierUp(nowMs: 2090) == .deactivate)
        #expect(sm.state == .idle)

        // Chord Right Cmd + C -> other key cancels tap, release does NOT activate
        #expect(sm.triggerModifierDown(nowMs: 3000) == .none)
        #expect(sm.otherKeyPressedDuringArming() == .none)
        #expect(sm.state == .suppressedUntilRelease)
        #expect(sm.triggerModifierUp(nowMs: 3150) == .none)
        #expect(sm.state == .idle)

        // Too-long hold (>380ms) without other key -> ignored cleanly
        #expect(sm.triggerModifierDown(nowMs: 4000) == .none)
        #expect(sm.triggerModifierUp(nowMs: 4600) == .none)
        #expect(sm.state == .idle)
    }

    @Test("Quasimode hold activation and quick Cmd+C passthrough")
    func quasimodeLifecycle() {
        var sm = QuasimodeStateMachine(triggerMode: .rightCommandHoldAndOptionSpace, holdDelayMs: 115)

        // Hold Right-Cmd -> timer fires -> active -> release -> deactivate
        #expect(sm.triggerModifierDown(nowMs: 100) == .startHoldTimer(delayMs: 115))
        #expect(sm.state == .armingHold)
        #expect(sm.holdTimerFired() == .activate(isLatched: false, initialMode: .hint))
        #expect(sm.isActive)
        #expect(sm.triggerModifierUp(nowMs: 400) == .deactivate)
        #expect(!sm.isActive)

        // Quick Right-Cmd+C before timer fires -> cancel arming and pass through
        #expect(sm.triggerModifierDown(nowMs: 500) == .startHoldTimer(delayMs: 115))
        #expect(sm.otherKeyPressedDuringArming() == .cancelHoldTimer)
        #expect(sm.state == .suppressedUntilRelease)
        #expect(sm.holdTimerFired() == .none)
        #expect(sm.triggerModifierUp(nowMs: 580) == .none)
        #expect(sm.state == .idle)

        // Option+Space latches and toggles off
        #expect(sm.toggleShortcutPressed() == .activate(isLatched: true, initialMode: .hint))
        #expect(sm.state == .activeLatched)
        #expect(sm.toggleShortcutPressed() == .deactivate)
        #expect(sm.state == .idle)
    }

    @Test("HUDLayoutAdvisor automatically avoids occupied corner controls")
    func hudAntiOcclusionPlacement() {
        let advisor = HUDLayoutAdvisor()
        let screen = ScreenRect(x: 0, y: 0, width: 1440, height: 900)
        // Put UI buttons in top-right and top-left corners
        let occupied = [
            ScreenRect(x: 1320, y: 40, width: 100, height: 28),
            ScreenRect(x: 20, y: 40, width: 140, height: 28)
        ]

        let rect = advisor.bestNonOccludingRect(size: (width: 160, height: 24), in: screen, avoiding: occupied)
        for occ in occupied {
            #expect(rect.intersection(occ).isEmpty, "HUD must not overlap occupied controls")
        }
        // Should land at bottom-right corner (not bottom-center!)
        #expect(rect.minX > 1200)
        #expect(rect.minY > 800)
    }

    @Test("v0.1.0 settings migrate default hold mode to tap mode and v3 organic single-key mode")
    func settingsMigrationFromV1() throws {
        let legacyJSON = #"{"triggerMode":"rightCommandHoldAndOptionSpace","holdActivationDelayMs":115}"#
        let decoded = try JSONDecoder().decode(KeyPilotSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.schemaVersion == KeyPilotSettings.currentSchemaVersion)
        #expect(decoded.triggerMode == .rightCommandTapAndOptionSpace)
        #expect(decoded.hudStyle == .compactAutoAvoid)
        #expect(decoded.discoveryMode == .organicGridOnly)
        #expect(decoded.autoLearnRepeatedMouseClicks == false)
    }

    @Test("v2 settings migrate cleanly to v3 organicGridOnly with passive mouse learning off")
    func settingsMigrationFromV2() throws {
        let v2JSON = #"{"schemaVersion":2,"triggerMode":"rightCommandTapAndOptionSpace","autoLearnRepeatedMouseClicks":true}"#
        let decoded = try JSONDecoder().decode(KeyPilotSettings.self, from: Data(v2JSON.utf8))
        #expect(decoded.schemaVersion == 3)
        #expect(decoded.discoveryMode == .organicGridOnly)
        #expect(decoded.autoLearnRepeatedMouseClicks == false)
    }

    @Test("Spatial 3x3 grid recursive zoom, nudge, and undo")
    func spatialGridRecursiveZoom() {
        var grid = SpatialGridState(bounds: ScreenRect(x: 0, y: 0, width: 900, height: 900))
        let z1 = grid.zoom(key: "Q")
        #expect(z1)
        #expect(grid.activeBounds == ScreenRect(x: 0, y: 0, width: 300, height: 300))
        let z2 = grid.zoom(key: "C")
        #expect(z2)
        #expect(grid.activeBounds == ScreenRect(x: 200, y: 200, width: 100, height: 100))
        #expect(grid.cursorPoint == ScreenPoint(x: 250, y: 250))

        grid.nudge(dx: 10, dy: -5)
        #expect(grid.cursorPoint == ScreenPoint(x: 260, y: 245))

        let undone = grid.undoZoom()
        #expect(undone)
        #expect(grid.activeBounds == ScreenRect(x: 0, y: 0, width: 300, height: 300))
    }

    @Test("Pick & Drop generates smooth trajectory")
    func pickDropTrajectory() throws {
        var pd = PickDropStateMachine()
        pd.begin()
        let firstStep = pd.selectPoint(ScreenPoint(x: 100, y: 100), label: "file.pdf")
        #expect(firstStep == nil)
        let secondStep = pd.selectPoint(ScreenPoint(x: 500, y: 300), label: "WeChat")
        let traj = try #require(secondStep)
        #expect(traj.waypoints.first == ScreenPoint(x: 100, y: 100))
        #expect(traj.waypoints.last == ScreenPoint(x: 500, y: 300))
        #expect(traj.waypoints.count > 10)
        #expect(pd.phase == .idle)
    }

    @Test("Smooth scroll physics conserves total pixel impulse with exponential decay")
    func smoothScrollPhysics() {
        let physics = SmoothScrollPhysics()
        let frames = physics.momentumBurst(dx: 0, dy: -240, speedMultiplier: 1.0, frameCount: 12)
        #expect(frames.count == 12)
        let totalY = frames.reduce(0.0) { $0 + $1.deltaY }
        #expect(abs(totalY - (-240.0)) < 0.01)
        #expect(abs(frames.first!.deltaY) > abs(frames.last!.deltaY))
    }

    @Test("Slider control steps, clamps, and jumps accurately")
    func sliderControl() {
        let elem = UIElement(
            id: "vol",
            channel: .accessibility,
            role: .slider,
            frame: ScreenRect(x: 100, y: 50, width: 200, height: 16),
            isSlider: true,
            sliderValue: 50,
            sliderMin: 0,
            sliderMax: 100
        )
        var slider = SliderControlState(element: elem)
        #expect(abs(slider.normalizedValue - 0.5) < 0.001)
        _ = slider.step(deltaPercent: 15)
        #expect(abs((slider.nativeAXValue ?? 0) - 65.0) < 0.01)
        _ = slider.jump(toNormalized: 0.8)
        #expect(abs(slider.targetScreenPoint.x - 260.0) < 0.01)
    }

    @Test("Window layout snapping and cross-display movement")
    func windowLayoutSnapping() {
        let engine = WindowLayoutEngine(outerGap: 10)
        let screen1 = ScreenRect(x: 0, y: 25, width: 1440, height: 875)
        let screen2 = ScreenRect(x: 1440, y: 0, width: 2560, height: 1440)
        let win = ScreenRect(x: 100, y: 100, width: 800, height: 600)

        let left = engine.targetFrame(for: .leftHalf, currentWindow: win, visibleScreen: screen1)
        #expect(left.minX == 10)
        #expect(abs(left.width - (1420 - 10) / 2.0) < 0.01)

        let moved = engine.targetFrame(
            for: .nextDisplay,
            currentWindow: win,
            visibleScreen: screen1,
            allScreens: [screen1, screen2]
        )
        #expect(screen2.contains(moved.center))
    }

    @Test("Macro recording and local LLM JSON decision parsing")
    func macroAndLLMDecisionParsing() {
        let engine = MacroEngine.inMemory()
        engine.startRecording(appBundleId: "com.apple.Preview")
        engine.record(step: .clickMenu(path: ["File", "Export as PDF..."]))
        engine.record(step: .waitMs(200))
        let wf = engine.finishRecording(name: "导出 PDF", triggerPhrase: "pdf")
        #expect(wf?.steps.count == 2)
        #expect(engine.workflows(forApp: "com.apple.Preview").count == 1)

        let ctx = AppContext(
            bundleId: "com.apple.Preview",
            appName: "Preview",
            windowFrame: ScreenRect(x: 0, y: 0, width: 800, height: 600),
            screenFrame: ScreenRect(x: 0, y: 0, width: 1440, height: 900)
        )
        let el = UIElement(id: "e", channel: .accessibility, role: .button, frame: ScreenRect(x: 20, y: 20, width: 50, height: 24), title: "Export")
        let hint = AssignedHint(code: "F", element: el, fingerprint: SemanticFingerprint.make(for: el, in: ctx), isFromMuscleMemory: false, isPinned: false, priorHitCount: 0)

        let plan = engine.parseLLMDecision(#"{"type":"hints","codes":["F"]}"#, hints: [hint], menuItems: [])
        #expect(plan == .clickHint(hint))
    }
}
