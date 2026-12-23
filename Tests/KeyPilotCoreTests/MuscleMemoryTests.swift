import CoreGraphics
import Foundation
import Testing
@testable import KeyPilotCore

@Suite("MuscleMemory & StableHintAllocator")
struct MuscleMemoryTests {
    private let screen = ScreenRect(x: 0, y: 0, width: 1728, height: 1117)

    private func makeContext(
        bundleId: String = "com.tencent.xinWeChat",
        windowFrame: ScreenRect = ScreenRect(x: 100, y: 80, width: 1100, height: 760)
    ) -> AppContext {
        AppContext(
            bundleId: bundleId,
            appName: "WeChat",
            pid: 42,
            windowTitle: "WeChat",
            windowFrame: windowFrame,
            screenFrame: screen
        )
    }

    @Test("Learned shortcut stays pinned across new elements, reorder, and window movement")
    func learnedShortcutStaysPinned() throws {
        let store = MuscleMemoryStore.inMemory()
        let allocator = StableHintAllocator()
        let ctx = makeContext()

        let sendButton = UIElement(
            id: "send-1",
            channel: .accessibility,
            role: .button,
            frame: ScreenRect(x: 1110, y: 785, width: 70, height: 32),
            title: "发送"
        )
        let otherButton = UIElement(
            id: "attach-1",
            channel: .accessibility,
            role: .button,
            frame: ScreenRect(x: 420, y: 720, width: 28, height: 28),
            title: "附件"
        )

        let initialHints = allocator.allocate(elements: [otherButton, sendButton], context: ctx, memoryStore: store)
        let sendHint = try #require(initialHints.first(where: { $0.element.title == "发送" }))
        store.recordHintTrigger(
            element: sendHint.element,
            fingerprint: sendHint.fingerprint,
            code: "DK",
            context: ctx
        )

        // Second session: 45 new buttons appear in different order, window moved & resized
        let movedCtx = makeContext(windowFrame: ScreenRect(x: 240, y: 120, width: 1200, height: 800))
        var nextElements: [UIElement] = []
        for idx in 0..<45 {
            let col = Double(idx % 5)
            let row = Double(idx / 5)
            let rect = ScreenRect(x: 260.0 + col * 90.0, y: 160.0 + row * 44.0, width: 80.0, height: 30.0)
            nextElements.append(
                UIElement(
                    id: "msg-\(idx)",
                    channel: .accessibility,
                    role: .button,
                    frame: rect,
                    title: "项目 \(idx)"
                )
            )
        }
        let movedSend = UIElement(
            id: "send-2",
            channel: .accessibility,
            role: .button,
            frame: ScreenRect(x: 1350, y: 865, width: 70, height: 32),
            title: "发送"
        )
        nextElements.append(movedSend)

        let secondHints = allocator.allocate(elements: nextElements, context: movedCtx, memoryStore: store)
        let remembered = try #require(secondHints.first(where: { $0.element.title == "发送" }))

        #expect(remembered.code == "DK")
        #expect(remembered.isFromMuscleMemory)
        assertPrefixFree(secondHints)
    }

    @Test("Dynamic unread badge counters do not break muscle memory")
    func dynamicBadgeCounterSurvives() {
        let store = MuscleMemoryStore.inMemory()
        let allocator = StableHintAllocator()
        let ctx = makeContext(bundleId: "com.apple.mail")

        let inbox1 = UIElement(
            id: "inbox-a",
            channel: .accessibility,
            role: .listItem,
            frame: ScreenRect(x: 120, y: 150, width: 180, height: 28),
            title: "收件箱 (3)"
        )
        store.recordHintTrigger(
            element: inbox1,
            fingerprint: SemanticFingerprint.make(for: inbox1, in: ctx),
            code: "S",
            context: ctx
        )

        let inbox2 = UIElement(
            id: "inbox-b",
            channel: .accessibility,
            role: .listItem,
            frame: ScreenRect(x: 120, y: 154, width: 180, height: 28),
            title: "收件箱 [99+]"
        )
        let hints = allocator.allocate(elements: [inbox2], context: ctx, memoryStore: store)
        #expect(hints.first?.code == "S")
        #expect(hints.first?.isFromMuscleMemory == true)
    }

    @Test("Unlabeled Vision icon retains shortcut across window resize via corner anchor")
    func unlabeledVisionIconSurvivesResize() {
        let store = MuscleMemoryStore.inMemory()
        let allocator = StableHintAllocator()

        let ctx1 = makeContext(bundleId: "com.figma.Desktop", windowFrame: ScreenRect(x: 50, y: 50, width: 1000, height: 700))
        let icon1 = UIElement(
            id: "icon-1",
            channel: .visionIcon,
            role: .icon,
            frame: ScreenRect(x: 1000, y: 74, width: 24, height: 24),
            title: ""
        )
        store.recordHintTrigger(
            element: icon1,
            fingerprint: SemanticFingerprint.make(for: icon1, in: ctx1),
            code: "J",
            context: ctx1
        )

        let ctx2 = makeContext(bundleId: "com.figma.Desktop", windowFrame: ScreenRect(x: 50, y: 50, width: 1300, height: 740))
        let icon2 = UIElement(
            id: "icon-2",
            channel: .visionIcon,
            role: .icon,
            frame: ScreenRect(x: 1300, y: 76, width: 24, height: 24),
            title: ""
        )

        let hints = allocator.allocate(elements: [icon2], context: ctx2, memoryStore: store)
        #expect(hints.first?.code == "J")
        #expect(hints.first?.isFromMuscleMemory == true)
    }

    @Test("Global prefix-free invariant holds with dense 110 hints + locked 1- and 2-key codes")
    func globalPrefixFreeInvariant() {
        let store = MuscleMemoryStore.inMemory()
        let allocator = StableHintAllocator()
        let ctx = makeContext()

        var elements: [UIElement] = []
        for i in 0..<110 {
            elements.append(
                UIElement(
                    id: "btn-\(i)",
                    channel: .accessibility,
                    role: .button,
                    frame: ScreenRect(
                        x: 120 + Double((i % 10) * 95),
                        y: 120 + Double((i / 10) * 45),
                        width: 80,
                        height: 28
                    ),
                    title: "Button \(i)",
                    axIdentifier: "id.button.\(i)"
                )
            )
        }

        let lockedPairs = [(0, "F"), (1, "DK"), (2, "SA"), (3, "JL"), (4, "G")]
        for (idx, code) in lockedPairs {
            let el = elements[idx]
            store.recordHintTrigger(
                element: el,
                fingerprint: SemanticFingerprint.make(for: el, in: ctx),
                code: code,
                context: ctx
            )
        }

        let allocated = allocator.allocate(elements: elements, context: ctx, memoryStore: store, maxHints: 110)
        #expect(allocated.count == 110)

        for (idx, code) in lockedPairs {
            let matched = allocated.first(where: { $0.element.id == "btn-\(idx)" })
            #expect(matched?.code == code)
            #expect(matched?.isFromMuscleMemory == true)
        }

        assertPrefixFree(allocated)
    }

    @Test("Collision between two learned shortcuts prefers pinned without erasing loser")
    func collisionPrefersPinnedWithoutErasingLoser() throws {
        let store = MuscleMemoryStore.inMemory()
        let allocator = StableHintAllocator()
        let ctx = makeContext()

        let a = UIElement(id: "a", channel: .accessibility, role: .button, frame: ScreenRect(x: 150, y: 150, width: 70, height: 30), title: "确认", axIdentifier: "ok.btn")
        let b = UIElement(id: "b", channel: .accessibility, role: .button, frame: ScreenRect(x: 260, y: 150, width: 70, height: 30), title: "取消", axIdentifier: "cancel.btn")

        let resA = store.recordHintTrigger(element: a, fingerprint: SemanticFingerprint.make(for: a, in: ctx), code: "F", context: ctx)
        let resB = store.recordHintTrigger(element: b, fingerprint: SemanticFingerprint.make(for: b, in: ctx), code: "F", context: ctx)
        store.togglePin(id: resB.binding.id)

        let allocated = allocator.allocate(elements: [a, b], context: ctx, memoryStore: store)
        let hintA = try #require(allocated.first(where: { $0.element.id == "a" }))
        let hintB = try #require(allocated.first(where: { $0.element.id == "b" }))

        #expect(hintB.code == "F")
        #expect(hintA.code != "F")
        #expect(store.bindings(forApp: ctx.bundleId).count == 2)
        #expect(resA.binding.code == "F")
        assertPrefixFree(allocated)
    }

    @Test("Search selection learns shortcut and persists round-trip to JSON on disk")
    func searchSelectionPersistsToDisk() {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("keypilot-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let store1 = MuscleMemoryStore(storageURL: tempURL)
        let ctx = makeContext()
        let elem = UIElement(id: "save", channel: .ocr, role: .button, frame: ScreenRect(x: 200, y: 200, width: 60, height: 28), title: "保存")
        let fp = SemanticFingerprint.make(for: elem, in: ctx)

        let learned = store1.learnFromSearchSelection(
            element: elem,
            fingerprint: fp,
            context: ctx,
            displayedHintCode: "S",
            alphabet: StableHintAllocator.defaultAlphabet
        )
        #expect(learned.isNewlyLearned)
        #expect(learned.binding.code == "S")

        let store2 = MuscleMemoryStore(storageURL: tempURL)
        let allocator = StableHintAllocator()
        let hints = allocator.allocate(elements: [elem], context: ctx, memoryStore: store2)
        #expect(hints.first?.code == "S")
        #expect(hints.first?.isFromMuscleMemory == true)
    }

    @Test("Two-letter triggers auto-promote to ergonomic single keys while existing single keys stay unchanged")
    func singleKeyAutoPromotionPreservesExistingSingleKeys() {
        let store = MuscleMemoryStore.inMemory()
        let ctx = makeContext()

        // 1. Trigger an element that originally had a 1-key code "K" -> MUST stay "K"!
        let tabA = UIElement(id: "tA", channel: .ocr, role: .button, frame: ScreenRect(x: 300, y: 40, width: 60, height: 22), title: "电脑")
        let resA = store.recordHintTrigger(
            element: tabA,
            fingerprint: SemanticFingerprint.make(for: tabA, in: ctx),
            code: "K",
            context: ctx,
            promoteToSingleKey: true
        )
        #expect(resA.binding.code == "K")
        #expect(!resA.promotedToSingleKey)

        // 2. Trigger an element that originally had a 2-key code "NG" -> MUST promote to single key "F"!
        let tabB = UIElement(id: "tB", channel: .ocr, role: .button, frame: ScreenRect(x: 420, y: 40, width: 90, height: 22), title: "treesheet")
        let resB = store.recordHintTrigger(
            element: tabB,
            fingerprint: SemanticFingerprint.make(for: tabB, in: ctx),
            code: "NG",
            context: ctx,
            promoteToSingleKey: true
        )
        #expect(resB.binding.code == "F")
        #expect(resB.promotedToSingleKey)

        // 3. Trigger another 2-key element "MT" -> promotes to next free single key "D" (not colliding with K or F)!
        let tabC = UIElement(id: "tC", channel: .ocr, role: .button, frame: ScreenRect(x: 560, y: 40, width: 90, height: 22), title: "skydive")
        let resC = store.recordHintTrigger(
            element: tabC,
            fingerprint: SemanticFingerprint.make(for: tabC, in: ctx),
            code: "MT",
            context: ctx,
            promoteToSingleKey: true
        )
        #expect(resC.binding.code == "D")
        #expect(resC.promotedToSingleKey)
    }

    @Test("VisualPatchSignature verifies matching icons across brightness shifts & rejects different views")
    func visualPatchVerificationAndSpatialHotspotInjection() throws {
        // Synthesize a 200x200 dark window image with a crisp bright '+' icon at (160, 40)
        func makeSyntheticWindow(drawPlusAt: CGPoint?, brightnessOffset: UInt8 = 0) -> CGImage {
            let w = 200, h = 200
            var pixels = [UInt8](repeating: 20 &+ brightnessOffset, count: w * h)
            if let pt = drawPlusAt {
                let cx = Int(pt.x), cy = Int(pt.y)
                for dx in -8...8 {
                    for dy in -1...1 {
                        let x = cx + dx, y = cy + dy
                        if x >= 0, x < w, y >= 0, y < h { pixels[y * w + x] = UInt8(min(255, 210 + Int(brightnessOffset))) }
                    }
                }
                for dy in -8...8 {
                    for dx in -1...1 {
                        let x = cx + dx, y = cy + dy
                        if x >= 0, x < w, y >= 0, y < h { pixels[y * w + x] = UInt8(min(255, 210 + Int(brightnessOffset))) }
                    }
                }
            }
            let cs = CGColorSpaceCreateDeviceGray()
            let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            return ctx.makeImage()!
        }

        let winRect = ScreenRect(x: 100, y: 100, width: 200, height: 200)
        let appCtx = makeContext(bundleId: "com.herdr.test", windowFrame: winRect)
        let plusScreenPt = ScreenPoint(x: 260, y: 140) // local (160, 40)

        let imgWithPlus = makeSyntheticWindow(drawPlusAt: CGPoint(x: 160, y: 40))
        let storedPatch = try #require(VisualPatchSignature.extract(from: imgWithPlus, windowQuartzFrame: winRect, at: plusScreenPt))
        #expect(storedPatch.hasVisualStructure)

        let store = MuscleMemoryStore.inMemory()
        let learned = store.recordSpatialHotspot(at: plusScreenPt, context: appCtx, visualPatch: storedPatch, label: "新建标签 +")
        #expect(learned.binding.code == "F")
        #expect(learned.binding.isSpatialHotspot)

        // 1. Live view WITH '+' slightly brighter and shifted +5pt right -> VERIFIED and auto-tracked!
        let imgShifted = makeSyntheticWindow(drawPlusAt: CGPoint(x: 165, y: 40), brightnessOffset: 15)
        let injectedMatch = store.verifiedSpatialHotspotElements(for: appCtx, liveImage: imgShifted, windowQuartzFrame: winRect, existingElements: [])
        #expect(injectedMatch.count == 1)
        #expect(abs(injectedMatch[0].frame.center.x - 265.0) <= 2.0)

        // 2. Live view switched to a DIFFERENT modal/blank page WITHOUT '+' -> HIDDEN (zero ghost badge)!
        let imgDifferentPage = makeSyntheticWindow(drawPlusAt: nil)
        let injectedHidden = store.verifiedSpatialHotspotElements(for: appCtx, liveImage: imgDifferentPage, windowQuartzFrame: winRect, existingElements: [])
        #expect(injectedHidden.isEmpty)
    }

    @Test("PassiveMouseHotspotLearner ignores blank background and promotes repeated icon clicks")
    func passiveMouseHotspotLearnerGuardsBlankClicks() {
        let learner = PassiveMouseHotspotLearner(promotionThreshold: 2, clusterRadiusPt: 18.0)
        let ctx = makeContext()
        let pt = ScreenPoint(x: 1050, y: 120)

        // Blank uniform background -> NEVER promoted even after 3 clicks
        let blankPatch = VisualPatchSignature.fromLuminanceSamples([UInt8](repeating: 24, count: 144))!
        #expect(!blankPatch.hasVisualStructure)
        #expect(learner.observeClick(at: pt, in: ctx, patch: blankPatch) == nil)
        #expect(learner.observeClick(at: pt, in: ctx, patch: blankPatch) == nil)
        #expect(learner.observeClick(at: pt, in: ctx, patch: blankPatch) == nil)

        // Real icon patch -> 1st click records cluster, 2nd click within 18pt promotes!
        var iconSamples = [UInt8](repeating: 20, count: 144)
        for i in 0..<12 {
            iconSamples[6 * 12 + i] = 220
            iconSamples[i * 12 + 6] = 220
        }
        let iconPatch = VisualPatchSignature.fromLuminanceSamples(iconSamples)!
        #expect(iconPatch.hasVisualStructure)
        #expect(learner.observeClick(at: pt, in: ctx, patch: iconPatch) == nil)
        let promoted = learner.observeClick(at: ScreenPoint(x: 1054, y: 122), in: ctx, patch: iconPatch)
        #expect(promoted != nil)
        #expect(promoted?.clickCount == 2)
    }

    @Test("Full 35 single-key pool allocates strictly 1-char codes without global/app collisions")
    func fullSingleKeyPoolAndGlobalHotspotCollisionFree() {
        let store = MuscleMemoryStore.inMemory()
        let appCtx = makeContext(bundleId: "com.herdr.app", windowFrame: ScreenRect(x: 100, y: 60, width: 1200, height: 800))

        // Add 3 global screen hotspots (e.g. Dock/menu bar outside app window)
        var usedGlobal = Set<String>()
        for i in 0..<3 {
            let pt = ScreenPoint(x: 400 + Double(i * 80), y: 1100)
            let res = store.recordSpatialHotspot(
                at: pt,
                context: appCtx,
                visualPatch: nil,
                isGlobalScreen: true,
                promoteToSingleKey: true,
                useFullSingleKeyPool: true
            )
            #expect(res.binding.code.count == 1)
            #expect(res.binding.appBundleId == MuscleMemoryStore.globalScreenBundleId)
            #expect(!usedGlobal.contains(res.binding.code))
            usedGlobal.insert(res.binding.code)
        }

        // Add 26 app-window hotspots -> ALL must be strictly 1-char codes and NOT collide with global codes!
        var usedApp = Set<String>()
        for i in 0..<26 {
            let col = Double(i % 6)
            let row = Double(i / 6)
            let pt = ScreenPoint(x: 150 + col * 140, y: 120 + row * 120)
            let res = store.recordSpatialHotspot(
                at: pt,
                context: appCtx,
                visualPatch: nil,
                isGlobalScreen: false,
                promoteToSingleKey: true,
                useFullSingleKeyPool: true
            )
            #expect(res.binding.code.count == 1, "Expected 1-char key, got '\(res.binding.code)'")
            #expect(!usedGlobal.contains(res.binding.code), "App hotspot collided with global hotspot code '\(res.binding.code)'")
            #expect(!usedApp.contains(res.binding.code), "Duplicate app hotspot code '\(res.binding.code)'")
            usedApp.insert(res.binding.code)
        }

        // Verify cross-app injection of global hotspots into a completely different app
        let otherCtx = makeContext(bundleId: "com.apple.Safari", windowFrame: ScreenRect(x: 200, y: 80, width: 1000, height: 700))
        let injectedGlobal = store.verifiedSpatialHotspotElements(
            for: otherCtx,
            liveImage: nil,
            windowQuartzFrame: otherCtx.screenFrame,
            existingElements: []
        )
        #expect(injectedGlobal.count == 3)

        // Verify singleKeyOnly allocator returns ONLY matched learned bindings
        let allocator = StableHintAllocator()
        let unseen = UIElement(id: "unseen", channel: .accessibility, role: .button, frame: ScreenRect(x: 900, y: 500, width: 60, height: 30), title: "Random")
        let allocated = allocator.allocate(
            elements: injectedGlobal + [unseen],
            context: otherCtx,
            memoryStore: store,
            singleKeyOnly: true
        )
        #expect(allocated.count == 3)
        #expect(allocated.allSatisfy { $0.code.count == 1 && $0.isFromMuscleMemory })
        assertPrefixFree(allocated)
    }

    @Test("ignoreVisualCheck keeps hotspot visible when live image changes completely")
    func ignoreVisualCheckOverridesMismatch() throws {
        func makeGrayImage(drawBox: Bool) -> CGImage {
            let w = 200, h = 200
            var pixels = [UInt8](repeating: 25, count: w * h)
            if drawBox {
                // Draw a 24x24 icon centered inside the 40x40 patch at (160, 40) so patch has crisp edges (high stdDev)
                for y in 28..<52 {
                    for x in 148..<172 {
                        pixels[y * w + x] = 220
                    }
                }
            }
            let cs = CGColorSpaceCreateDeviceGray()
            let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            return ctx.makeImage()!
        }

        let winRect = ScreenRect(x: 0, y: 0, width: 200, height: 200)
        let appCtx = makeContext(bundleId: "com.dynamic.tabs", windowFrame: winRect)
        let pt = ScreenPoint(x: 160, y: 40)

        let patch = try #require(VisualPatchSignature.extract(from: makeGrayImage(drawBox: true), windowQuartzFrame: winRect, at: pt))
        let store = MuscleMemoryStore.inMemory()
        let res = store.recordSpatialHotspot(at: pt, context: appCtx, visualPatch: patch, label: "标签槽位 1")

        let changedImage = makeGrayImage(drawBox: false)
        // Default ignoreVisualCheck == false -> hidden on mismatch
        #expect(store.verifiedSpatialHotspotElements(for: appCtx, liveImage: changedImage, windowQuartzFrame: winRect, existingElements: []).isEmpty)

        // Toggle ignoreVisualCheck == true -> stays visible strictly by position!
        store.toggleIgnoreVisualCheck(id: res.binding.id)
        let visible = store.verifiedSpatialHotspotElements(for: appCtx, liveImage: changedImage, windowQuartzFrame: winRect, existingElements: [])
        #expect(visible.count == 1)
    }

    @Test("Legacy non-spatial bindings never steal the 26 letters from spatial hotspots")
    func legacyNonSpatialBindingsDoNotStealLetters() {
        let store = MuscleMemoryStore.inMemory()
        let ctx = makeContext(bundleId: "com.googlecode.iterm2", windowFrame: ScreenRect(x: 0, y: 0, width: 1200, height: 800))

        for (idx, letter) in MuscleMemoryStore.letterSingleKeyPool.enumerated() {
            let elem = UIElement(
                id: "legacy-\(idx)",
                channel: .ocr,
                role: .button,
                frame: ScreenRect(x: Double(idx * 30), y: 20, width: 24, height: 24),
                title: "Legacy \(letter)"
            )
            store.recordHintTrigger(
                element: elem,
                fingerprint: SemanticFingerprint.make(for: elem, in: ctx),
                code: letter,
                context: ctx
            )
        }
        #expect(store.legacyNonSpatialCount == 26)

        var spatialCodes: [String] = []
        for idx in 0..<7 {
            let pt = ScreenPoint(x: 100.0 + Double(idx * 90), y: 200.0)
            let res = store.recordSpatialHotspot(
                at: pt,
                context: ctx,
                visualPatch: nil,
                promoteToSingleKey: true,
                useFullSingleKeyPool: true,
                spatialHotspotsOnly: true
            )
            spatialCodes.append(res.binding.code)
        }
        #expect(spatialCodes == ["F", "D", "S", "A", "J", "K", "L"])
    }

    @Test("Startup migration reclaims letters for digit-coded spatial hotspots while preserving existing letters and pinned keys")
    func startupMigrationReclaimsLettersForDigitHotspots() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("keypilot-reclaim-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let ctx = makeContext(bundleId: "com.googlecode.iterm2", windowFrame: ScreenRect(x: 0, y: 0, width: 1200, height: 800))
        let now = Date()
        var seeded: [MuscleMemoryBinding] = []

        // 26 legacy non-spatial entries occupying every letter A-Z
        for (idx, letter) in MuscleMemoryStore.letterSingleKeyPool.enumerated() {
            let elem = UIElement(id: "leg-\(idx)", channel: .ocr, role: .button, frame: ScreenRect(x: Double(idx * 25), y: 10, width: 20, height: 20), title: "L\(letter)")
            seeded.append(
                MuscleMemoryBinding(
                    appBundleId: ctx.bundleId,
                    appName: "iTerm2",
                    code: letter,
                    fingerprint: SemanticFingerprint.make(for: elem, in: ctx),
                    displayLabel: "Legacy \(letter)",
                    hitCount: 1,
                    isPinned: false,
                    isSpatialHotspot: false,
                    createdAt: now,
                    lastUsedAt: now
                )
            )
        }

        let spatialSpecs: [(String, String, Int, Bool)] = [
            ("sp-x", "X", 3, false),
            ("sp-z", "Z", 12, false),
            ("sp-1", "1", 12, false),
            ("sp-2", "2", 8, false),
            ("sp-3", "3", 5, false),
            ("sp-4", "4", 3, false),
            ("sp-5", "5", 2, false),
            ("sp-pin", "9", 1, true)
        ]
        for (idx, spec) in spatialSpecs.enumerated() {
            let elem = UIElement(id: spec.0, channel: .grid, role: .icon, frame: ScreenRect(x: 80 + Double(idx * 90), y: 300, width: 32, height: 32), title: spec.0)
            seeded.append(
                MuscleMemoryBinding(
                    id: spec.0,
                    appBundleId: ctx.bundleId,
                    appName: "iTerm2",
                    code: spec.1,
                    fingerprint: SemanticFingerprint.make(for: elem, in: ctx),
                    displayLabel: spec.0,
                    hitCount: spec.2,
                    isPinned: spec.3,
                    isSpatialHotspot: true,
                    createdAt: now,
                    lastUsedAt: now
                )
            )
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(seeded).write(to: tempURL, options: .atomic)

        // Reload with migrations enabled
        let store = MuscleMemoryStore(storageURL: tempURL, autoUpgradeLegacyMultiKey: true)
        let byId = Dictionary(uniqueKeysWithValues: store.spatialHotspots(forApp: ctx.bundleId).map { ($0.id, $0.code) })
        #expect(byId["sp-x"] == "X")
        #expect(byId["sp-z"] == "Z")
        #expect(byId["sp-1"] == "F")
        #expect(byId["sp-2"] == "D")
        #expect(byId["sp-3"] == "S")
        #expect(byId["sp-4"] == "A")
        #expect(byId["sp-5"] == "J")
        #expect(byId["sp-pin"] == "9")

        // Verify persisted JSON on disk reflects migration
        let reloaded = MuscleMemoryStore(storageURL: tempURL, autoUpgradeLegacyMultiKey: false)
        let persistedById = Dictionary(uniqueKeysWithValues: reloaded.spatialHotspots(forApp: ctx.bundleId).map { ($0.id, $0.code) })
        #expect(persistedById == byId)

        // Verify legacy cleanup removes only non-spatial records
        reloaded.removeLegacyNonSpatialBindings()
        #expect(reloaded.legacyNonSpatialCount == 0)
        #expect(reloaded.spatialHotspots(forApp: ctx.bundleId).count == spatialSpecs.count)
    }

    @Test("Stable bundle ID and ephemeral pid.* migration consolidate unbundled app restarts")
    func stableBundleIdAndPidMigrationConsolidateRestarts() throws {
        #expect(
            AppContext.stableBundleIdentifier(
                bundleIdentifier: nil,
                executableName: "qemu-system-aarch64",
                localizedName: "qemu-system-aarch64",
                pid: 14783
            ) == "app.qemu-system-aarch64"
        )
        #expect(
            AppContext.stableBundleIdentifier(
                bundleIdentifier: "com.apple.Terminal",
                executableName: "Terminal",
                localizedName: "终端",
                pid: 12
            ) == "com.apple.Terminal"
        )

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("keypilot-pid-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let now = Date()
        let older = now.addingTimeInterval(-3600)
        let winFrame = ScreenRect(x: 100, y: 100, width: 500, height: 400)
        let oldCtx = AppContext(bundleId: "pid.2218", appName: "qemu-system-aarch64", pid: 2218, windowFrame: winFrame, screenFrame: screen)
        let newCtx = AppContext(bundleId: "pid.14783", appName: "qemu-system-aarch64", pid: 14783, windowFrame: winFrame, screenFrame: screen)

        func makeSpatial(id: String, ctx: AppContext, code: String, x: Double, y: Double, hits: Int, date: Date) -> MuscleMemoryBinding {
            let elem = UIElement(id: id, channel: .grid, role: .icon, frame: ScreenRect(x: x - 16, y: y - 16, width: 32, height: 32), title: id)
            return MuscleMemoryBinding(
                id: id,
                appBundleId: ctx.bundleId,
                appName: ctx.appName,
                code: code,
                fingerprint: SemanticFingerprint.make(for: elem, in: ctx),
                displayLabel: id,
                hitCount: hits,
                isPinned: false,
                isSpatialHotspot: true,
                createdAt: date,
                lastUsedAt: date
            )
        }

        let seeded: [MuscleMemoryBinding] = [
            // Newer session keeps F, D, S
            makeSpatial(id: "new-f", ctx: newCtx, code: "F", x: 140, y: 140, hits: 2, date: now),
            makeSpatial(id: "new-d", ctx: newCtx, code: "D", x: 260, y: 140, hits: 1, date: now),
            makeSpatial(id: "new-s", ctx: newCtx, code: "S", x: 380, y: 140, hits: 1, date: now),
            // Older session: overlaps new-f (144, 142 -> dist < 20pt), plus 2 distinct hotspots colliding on D, S
            makeSpatial(id: "old-overlap", ctx: oldCtx, code: "F", x: 144, y: 142, hits: 3, date: older),
            makeSpatial(id: "old-d", ctx: oldCtx, code: "D", x: 140, y: 360, hits: 1, date: older),
            makeSpatial(id: "old-s", ctx: oldCtx, code: "S", x: 380, y: 360, hits: 1, date: older)
        ]

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(seeded).write(to: tempURL, options: .atomic)

        let store = MuscleMemoryStore(storageURL: tempURL, autoUpgradeLegacyMultiKey: true)
        let all = store.allBindings()
        #expect(all.filter { $0.appBundleId.hasPrefix("pid.") }.isEmpty)
        #expect(all.count == 5)
        #expect(all.allSatisfy { $0.appBundleId == "app.qemu-system-aarch64" })
        #expect(all.allSatisfy { $0.fingerprint.appBundleId == "app.qemu-system-aarch64" })
        #expect(all.allSatisfy { $0.fingerprint.primaryKey.hasPrefix("app.qemu-system-aarch64|") })

        let mergedF = try #require(all.first(where: { $0.id == "new-f" }))
        #expect(mergedF.code == "F")
        #expect(mergedF.hitCount == 5)

        let byId = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0.code) })
        #expect(byId["new-d"] == "D")
        #expect(byId["new-s"] == "S")

        let codes = all.map(\.code)
        #expect(Set(codes).count == 5)
        #expect(codes.allSatisfy { MuscleMemoryStore.letterSingleKeyPool.contains($0) })
    }

    private func assertPrefixFree(_ hints: [AssignedHint]) {
        let codes = hints.map(\.code)
        #expect(Set(codes).count == codes.count)
        for i in 0..<codes.count {
            for j in 0..<codes.count where i != j {
                #expect(!codes[j].hasPrefix(codes[i]), "Prefix violation: '\(codes[i])' is a prefix of '\(codes[j])'")
            }
        }
    }
}
