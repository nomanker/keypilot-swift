import Foundation

/// A grouped OCR/AX selectable block for keyboard-only Text Copy Mode.
public struct SelectableTextBlock: Identifiable, Equatable, Sendable {
    public let id: String
    public let code: String
    public let text: String
    public let frame: ScreenRect
    public let lineCount: Int

    public init(id: String, code: String, text: String, frame: ScreenRect, lineCount: Int) {
        self.id = id
        self.code = code
        self.text = text
        self.frame = frame
        self.lineCount = lineCount
    }
}

/// Groups raw OCR line observations into readable blocks/paragraphs and assigns home-row codes
/// so users can copy any single block or start-to-end range without touching a mouse.
public final class TextBlockGrouping: Sendable {
    public init() {}

    public func buildBlocks(
        from ocrElements: [UIElement],
        alphabet: String = StableHintAllocator.defaultAlphabet,
        lineByLine: Bool = false
    ) -> [SelectableTextBlock] {
        let nonEmpty = ocrElements
            .filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { lhs, rhs in
                if abs(lhs.frame.minY - rhs.frame.minY) > 10 {
                    return lhs.frame.minY < rhs.frame.minY
                }
                return lhs.frame.minX < rhs.frame.minX
            }

        guard !nonEmpty.isEmpty else { return [] }

        var groups: [[UIElement]] = []
        if lineByLine {
            // Merge only horizontally touching fragments on the exact same Y line; keep each visual line separate!
            for elem in nonEmpty {
                if let idx = groups.lastIndex(where: { group in
                    guard let last = group.last else { return false }
                    let sameLine = abs(last.frame.center.y - elem.frame.center.y) <= max(8.0, last.frame.height * 0.6)
                    let gap = elem.frame.minX - last.frame.maxX
                    return sameLine && gap >= -10 && gap <= 28
                }) {
                    groups[idx].append(elem)
                } else {
                    groups.append([elem])
                }
            }
        } else {
            for elem in nonEmpty {
                if let idx = groups.lastIndex(where: { canMerge(elem, into: $0) }) {
                    groups[idx].append(elem)
                } else {
                    groups.append([elem])
                }
            }
        }

        let allocator = StableHintAllocator()
        let letters = Array(alphabet.uppercased()).map(String.init)
        let codes = allocator.generatePrefixFreeCodes(
            count: groups.count,
            alphabet: letters.isEmpty ? ["F", "D", "S", "A", "J", "K", "L"] : letters,
            lockedCodes: []
        )

        return zip(groups, codes).enumerated().map { idx, pair in
            let (lines, code) = pair
            let minX = lines.map(\.frame.minX).min() ?? 0
            let minY = lines.map(\.frame.minY).min() ?? 0
            let maxX = lines.map(\.frame.maxX).max() ?? 0
            let maxY = lines.map(\.frame.maxY).max() ?? 0
            let joined = lineByLine
                ? lines.map(\.title).joined(separator: " ")
                : lines.map(\.title).joined(separator: "\n")
            return SelectableTextBlock(
                id: "textblock-\(idx)",
                code: code,
                text: joined,
                frame: ScreenRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY),
                lineCount: lines.count
            )
        }
    }

    /// Joins blocks between `startCode` and `endCode` inclusive in reading order.
    public func extractRange(
        startCode: String,
        endCode: String,
        blocks: [SelectableTextBlock]
    ) -> String? {
        guard let i1 = blocks.firstIndex(where: { $0.code == startCode.uppercased() }),
              let i2 = blocks.firstIndex(where: { $0.code == endCode.uppercased() }) else {
            return nil
        }
        let lo = min(i1, i2)
        let hi = max(i1, i2)
        return blocks[lo...hi].map(\.text).joined(separator: "\n\n")
    }

    private func canMerge(_ candidate: UIElement, into group: [UIElement]) -> Bool {
        guard let last = group.last else { return false }
        let lineHeight = max(12.0, last.frame.height)
        let verticalGap = candidate.frame.minY - last.frame.maxY
        let leftDelta = abs(candidate.frame.minX - last.frame.minX)
        let horizontalOverlap = max(0, min(candidate.frame.maxX, last.frame.maxX) - max(candidate.frame.minX, last.frame.minX))

        return verticalGap >= -4
            && verticalGap <= lineHeight * 1.15
            && (leftDelta <= 48 || horizontalOverlap > 24)
            && group.count < 8
    }
}
