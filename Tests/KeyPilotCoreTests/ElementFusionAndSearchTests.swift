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
}
