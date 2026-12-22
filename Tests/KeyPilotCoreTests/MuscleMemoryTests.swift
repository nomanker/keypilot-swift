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
