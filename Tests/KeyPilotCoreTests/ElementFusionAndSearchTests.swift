import Testing
@testable import KeyPilotCore

@Suite("Tri-Channel Fusion, Pinyin Search & OCR Grouping")
struct ElementFusionAndSearchTests {
    private let ctx = AppContext(
        bundleId: "com.example.hybrid",
        appName: "HybridApp",
        windowFrame: ScreenRect(x: 0, y: 0, width: 1200, height: 800),
        screenFrame: ScreenRect(x: 0, y: 0, width: 1440, height: 900)
    )

    @Test("Tri-channel fusion enriches unlabeled AX with OCR and preserves non-AX icons")
    func triChannelFusion() {
        let fusion = ElementFusionEngine()

        let axBtn = UIElement(
            id: "ax-1",
            channel: .accessibility,
            role: .button,
            frame: ScreenRect(x: 100, y: 100, width: 90, height: 32),
            title: ""
        )
        let ocrInsideAX = UIElement(
            id: "ocr-1",
            channel: .ocr,
            role: .button,
            frame: ScreenRect(x: 112, y: 106, width: 64, height: 20),
            title: "提交"
        )
        let ocrOnlyCanvas = UIElement(
            id: "ocr-2",
            channel: .ocr,
            role: .button,
            frame: ScreenRect(x: 500, y: 400, width: 80, height: 26),
            title: "导出图片"
        )
        let overlappingIcon = UIElement(
            id: "icon-dup",
            channel: .visionIcon,
            role: .icon,
            frame: ScreenRect(x: 102, y: 101, width: 86, height: 30)
        )
        let standaloneIcon = UIElement(
            id: "icon-gear",
            channel: .visionIcon,
            role: .icon,
            frame: ScreenRect(x: 1140, y: 40, width: 24, height: 24)
        )

        let snapshot = fusion.fuse(
            context: ctx,
            axElements: [axBtn],
            ocrElements: [ocrInsideAX, ocrOnlyCanvas],
            visionIconElements: [overlappingIcon, standaloneIcon]
        )

        #expect(snapshot.interactiveElements.count == 3)
        let enriched = snapshot.interactiveElements.first(where: { $0.id == "ax-1" })
        #expect(enriched?.title == "提交")
        #expect(snapshot.interactiveElements.contains(where: { $0.id == "ocr-2" }))
        #expect(snapshot.interactiveElements.contains(where: { $0.id == "icon-gear" }))
        #expect(!snapshot.scrollableAreas.isEmpty)
    }

    @Test("Chinese Pinyin initials and English acronym search")
    func pinyinAndAcronymSearch() {
        let search = HintSearchEngine()
        let allocator = StableHintAllocator()
        let store = MuscleMemoryStore.inMemory()

        let elements = [
            UIElement(id: "e1", channel: .ocr, role: .button, frame: ScreenRect(x: 10, y: 10, width: 60, height: 24), title: "发送消息"),
            UIElement(id: "e2", channel: .accessibility, role: .button, frame: ScreenRect(x: 100, y: 10, width: 60, height: 24), title: "保存草稿"),
            UIElement(id: "e3", channel: .accessibility, role: .button, frame: ScreenRect(x: 200, y: 10, width: 100, height: 24), title: "Export PDF")
        ]
        let hints = allocator.allocate(elements: elements, context: ctx, memoryStore: store)

        #expect(search.search(query: "fs", hints: hints).first?.title == "发送消息")
        #expect(search.search(query: "bc", hints: hints).first?.title == "保存草稿")
        #expect(search.search(query: "ep", hints: hints).first?.title == "Export PDF")
    }

    @Test("OCR text block grouping and start-to-end range extraction")
    func ocrTextBlockGrouping() {
        let grouping = TextBlockGrouping()
        let lines = [
            UIElement(id: "l1", channel: .ocr, role: .textBlock, frame: ScreenRect(x: 50, y: 100, width: 300, height: 18), title: "第一段第一行"),
            UIElement(id: "l2", channel: .ocr, role: .textBlock, frame: ScreenRect(x: 52, y: 122, width: 280, height: 18), title: "第一段第二行"),
            UIElement(id: "l3", channel: .ocr, role: .textBlock, frame: ScreenRect(x: 50, y: 240, width: 260, height: 18), title: "第二段独立内容")
        ]

        let blocks = grouping.buildBlocks(from: lines)
        #expect(blocks.count == 2)
        #expect(blocks[0].text == "第一段第一行\n第一段第二行")
        #expect(blocks[1].text == "第二段独立内容")

        let range = grouping.extractRange(startCode: blocks[0].code, endCode: blocks[1].code, blocks: blocks)
        #expect(range == "第一段第一行\n第一段第二行\n\n第二段独立内容")
    }

    @Test("Tab bar keeps distinct tabs separate while merging sidebar rows and suppressing terminal prose")
    func tabBarSidebarAndProseFiltering() {
        let fusion = ElementFusionEngine()
        let ocr: [UIElement] = [
            // Distinct top tabs (y = 45, separated by >= 30pt)
            UIElement(id: "t1", channel: .ocr, role: .button, frame: ScreenRect(x: 240, y: 40, width: 42, height: 18), title: "电脑"),
            UIElement(id: "t2", channel: .ocr, role: .button, frame: ScreenRect(x: 320, y: 40, width: 42, height: 18), title: "监工"),
            UIElement(id: "t3", channel: .ocr, role: .button, frame: ScreenRect(x: 410, y: 40, width: 150, height: 18), title: "Blender渲染架构讨论"),
            // Split Chinese tab title touching (gap = 4pt) -> should merge into 1 tab!
            UIElement(id: "t4a", channel: .ocr, role: .button, frame: ScreenRect(x: 920, y: 40, width: 60, height: 18), title: "应用快速"),
            UIElement(id: "t4b", channel: .ocr, role: .button, frame: ScreenRect(x: 984, y: 40, width: 32, height: 18), title: "切换"),
            // Left sidebar row split into 2 fragments (gap = 20pt) -> should merge into ONE row badge!
            UIElement(id: "s1a", channel: .ocr, role: .button, frame: ScreenRect(x: 20, y: 520, width: 80, height: 16), title: "termbridge"),
            UIElement(id: "s1b", channel: .ocr, role: .button, frame: ScreenRect(x: 120, y: 520, width: 52, height: 16), title: "收藏夹"),
            // Dense terminal prose in middle body -> should be suppressed from click hints!
            UIElement(id: "p1", channel: .ocr, role: .textBlock, frame: ScreenRect(x: 300, y: 300, width: 560, height: 18), title: "1. OCR 与视觉图标存在约 30~60pt 的窗口阴影坐标偏移（最大元凶）"),
            UIElement(id: "p2", channel: .ocr, role: .textBlock, frame: ScreenRect(x: 300, y: 326, width: 520, height: 18), title: "原来 ScreenCaptureKit 截图时把窗口四周透明阴影一并算进图幅"),
            UIElement(id: "p3", channel: .ocr, role: .button, frame: ScreenRect(x: 300, y: 352, width: 60, height: 18), title: "36403")
        ]

        let snapshot = fusion.fuse(context: ctx, axElements: [], ocrElements: ocr, visionIconElements: [])
        let titles = snapshot.interactiveElements.map(\.title)

        #expect(titles.contains("电脑"))
        #expect(titles.contains("监工"))
        #expect(titles.contains("Blender渲染架构讨论"))
        #expect(titles.contains("应用快速切换"))
        // Sidebar row merged into 1 single item
        let sidebarHits = snapshot.interactiveElements.filter { $0.frame.center.x < 220 && abs($0.frame.center.y - 528) < 12 }
        #expect(sidebarHits.count == 1)
        #expect(sidebarHits.first?.title.contains("收藏夹") == true)
        // Terminal prose & stray inline log token suppressed from click hints
        #expect(!titles.contains("36403"))
    }

    @Test("Line-by-line OCR grouping keeps distinct visual lines separate")
    func lineByLineOCRGrouping() {
        let grouping = TextBlockGrouping()
        let stacked = [
            UIElement(id: "s1", channel: .ocr, role: .textBlock, frame: ScreenRect(x: 50, y: 100, width: 200, height: 18), title: "first line"),
            UIElement(id: "s2", channel: .ocr, role: .textBlock, frame: ScreenRect(x: 50, y: 122, width: 220, height: 18), title: "second line")
        ]
        #expect(grouping.buildBlocks(from: stacked, lineByLine: false).count == 1)
        #expect(grouping.buildBlocks(from: stacked, lineByLine: true).count == 2)

        let splitLine = [
            UIElement(id: "l1a", channel: .ocr, role: .textBlock, frame: ScreenRect(x: 50, y: 100, width: 100, height: 18), title: "git status"),
            UIElement(id: "l1b", channel: .ocr, role: .textBlock, frame: ScreenRect(x: 158, y: 100, width: 60, height: 18), title: "--short"),
            UIElement(id: "l2", channel: .ocr, role: .textBlock, frame: ScreenRect(x: 50, y: 122, width: 220, height: 18), title: "second line command")
        ]
        let lineBlocks = grouping.buildBlocks(from: splitLine, lineByLine: true)
        #expect(lineBlocks.count == 2)
        #expect(lineBlocks[0].text == "git status --short")
        #expect(lineBlocks[1].text == "second line command")
    }

    @Test("ElementFusionEngine splits non-AX windows with sidebar divider into main and sidebar scroll zones")
    func virtualSplitScrollAreas() {
        let fusion = ElementFusionEngine()
        let snapshot = fusion.fuse(
            context: ctx,
            axElements: [],
            ocrElements: [],
            visionIconElements: [],
            sidebarDividerX: 220.0
        )
        #expect(snapshot.scrollableAreas.count == 2)
        #expect(snapshot.scrollableAreas[0].title == "主内容区")
        #expect(snapshot.scrollableAreas[0].frame.minX == 220.0)
        #expect(snapshot.scrollableAreas[1].title == "左侧边栏")
        #expect(snapshot.scrollableAreas[1].frame.maxX == 220.0)
    }
}
