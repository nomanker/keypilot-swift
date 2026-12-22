import CoreFoundation
import Foundation

/// A ranked search hit across on-screen UI elements, menu bar commands, or saved macros.
public struct SearchMatch: Identifiable, Equatable, Sendable {
    public enum Target: Equatable, Sendable {
        case hint(AssignedHint)
        case menuItem(UIElement)
        case macro(MacroWorkflow)
    }

    public let id: String
    public let title: String
    public let subtitle: String
    public let shortcutBadge: String?
    public let score: Double
    public let target: Target

    public init(
        id: String,
        title: String,
        subtitle: String,
        shortcutBadge: String?,
        score: Double,
        target: Target
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.shortcutBadge = shortcutBadge
        self.score = score
        self.target = target
    }
}

/// Fast fuzzy + Chinese Pinyin-initial search engine across visible UI elements, menus, and macros.
/// Example: typing "fs" matches "发送", typing "bc" matches "保存", typing "sv" matches "Save".
public final class HintSearchEngine: Sendable {
    public init() {}

    public func search(
        query rawQuery: String,
        hints: [AssignedHint],
        menuItems: [UIElement] = [],
        macros: [MacroWorkflow] = [],
        limit: Int = 12
    ) -> [SearchMatch] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else {
            // When query is empty, surface top muscle-memory hints + frequently used macros
            var defaults: [SearchMatch] = []
            for hint in hints.filter(\.isFromMuscleMemory).prefix(6) {
                defaults.append(
                    SearchMatch(
                        id: "hint:\(hint.id)",
                        title: hint.element.displayLabel,
                        subtitle: "肌肉记忆 · \(hint.element.channel.rawValue)",
                        shortcutBadge: hint.code,
                        score: 100.0 + Double(hint.priorHitCount),
                        target: .hint(hint)
                    )
                )
            }
            for macro in macros.sorted(by: { $0.useCount > $1.useCount }).prefix(4) {
                defaults.append(
                    SearchMatch(
                        id: "macro:\(macro.id)",
                        title: macro.name,
                        subtitle: "快捷宏 · \(macro.steps.count) 步",
                        shortcutBadge: "宏",
                        score: 80.0 + Double(macro.useCount),
                        target: .macro(macro)
                    )
                )
            }
            return Array(defaults.prefix(limit))
        }

        var results: [SearchMatch] = []

        // 1. Search visible on-screen hints (AX + OCR + Vision)
        for hint in hints {
            let label = hint.element.displayLabel
            let score = matchScore(query: query, candidate: label, hintCode: hint.code)
            if score > 0 {
                let memoryBonus = hint.isFromMuscleMemory ? 18.0 + min(20.0, Double(hint.priorHitCount) * 2.0) : 0.0
                results.append(
                    SearchMatch(
                        id: "hint:\(hint.id)",
                        title: label,
                        subtitle: "\(hint.element.role.rawValue) · \(hint.element.channel.rawValue)",
                        shortcutBadge: hint.code,
                        score: score + memoryBonus,
                        target: .hint(hint)
                    )
                )
            }
        }

        // 2. Search active app menu bar commands
        for menu in menuItems {
            let fullPath = menu.menuPath.isEmpty ? menu.displayLabel : menu.menuPath.joined(separator: " › ")
            let leaf = menu.menuPath.last ?? menu.displayLabel
            let leafScore = matchScore(query: query, candidate: leaf, hintCode: nil)
            let pathScore = matchScore(query: query, candidate: fullPath, hintCode: nil) * 0.85
            let best = max(leafScore, pathScore)
            if best > 0 {
                results.append(
                    SearchMatch(
                        id: "menu:\(menu.id)",
                        title: leaf,
                        subtitle: "菜单 · \(fullPath)",
                        shortcutBadge: "⌘",
                        score: best - 2.0,
                        target: .menuItem(menu)
                    )
                )
            }
        }

        // 3. Search recorded multi-step macros
        for macro in macros {
            let s1 = matchScore(query: query, candidate: macro.name, hintCode: nil)
            let s2 = matchScore(query: query, candidate: macro.triggerPhrase, hintCode: nil)
            let best = max(s1, s2)
            if best > 0 {
                results.append(
                    SearchMatch(
                        id: "macro:\(macro.id)",
                        title: macro.name,
                        subtitle: "工作流宏 · \(macro.steps.count) 步",
                        shortcutBadge: "宏",
                        score: best + 5.0 + min(15.0, Double(macro.useCount)),
                        target: .macro(macro)
                    )
                )
            }
        }

        results.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.01 {
                return lhs.score > rhs.score
            }
            return lhs.title.count < rhs.title.count
        }
        return Array(results.prefix(limit))
    }

    /// Computes fuzzy + Chinese Pinyin match score. Returns 0 when unmatched.
    public func matchScore(query: String, candidate: String, hintCode: String?) -> Double {
        let lowerCandidate = candidate.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lowerCandidate.isEmpty else { return 0 }

        // Direct substring / prefix checks
        if lowerCandidate == query { return 100.0 }
        if lowerCandidate.hasPrefix(query) { return 92.0 - min(10.0, Double(lowerCandidate.count - query.count) * 0.3) }
        if lowerCandidate.contains(query) { return 80.0 }

        // Word-initial acronym match for English (e.g. "ep" -> "Export PDF")
        let words = lowerCandidate.split { !$0.isLetter && !$0.isNumber }
        if words.count > 1 {
            let acronym = String(words.compactMap(\.first))
            if acronym.hasPrefix(query) { return 85.0 }
            if acronym.contains(query) { return 72.0 }
        }

        // Native Chinese Pinyin full + initial matching (e.g. "fs" -> "发送", "fasong" -> "发送")
        if containsCJK(lowerCandidate) {
            let (fullPinyin, initials) = pinyinForms(for: lowerCandidate)
            if !initials.isEmpty {
                if initials == query { return 94.0 }
                if initials.hasPrefix(query) { return 88.0 }
                if initials.contains(query) { return 75.0 }
            }
            if !fullPinyin.isEmpty {
                if fullPinyin == query { return 91.0 }
                if fullPinyin.hasPrefix(query) { return 84.0 }
                if fullPinyin.contains(query) { return 70.0 }
            }
        }

        // Subsequence fuzzy match (e.g. "sv" -> "Save")
        if let fuzzy = subsequenceScore(query: query, target: lowerCandidate) {
            return fuzzy
        }

        if let hintCode, hintCode.lowercased() == query {
            return 60.0
        }

        return 0
    }

    /// Converts Chinese text into (concatenatedFullPinyin, pinyinInitials) using CoreFoundation.
    public func pinyinForms(for text: String) -> (full: String, initials: String) {
        let mutable = NSMutableString(string: text) as CFMutableString
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        let latin = (mutable as String).lowercased()

        let syllables = latin.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let full = syllables.joined()
        let initials = String(syllables.compactMap(\.first))
        return (full, initials)
    }

    private func containsCJK(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            if (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3400...0x4DBF).contains(scalar.value)
                || (0xF900...0xFAFF).contains(scalar.value) {
                return true
            }
        }
        return false
    }

    private func subsequenceScore(query: String, target: String) -> Double? {
        guard query.count >= 2 else { return nil }
        var qIdx = query.startIndex
        var consecutive = 0
        var maxConsecutive = 0
        var lastMatched = false

        for ch in target {
            if qIdx < query.endIndex && ch == query[qIdx] {
                qIdx = query.index(after: qIdx)
                consecutive = lastMatched ? consecutive + 1 : 1
                maxConsecutive = max(maxConsecutive, consecutive)
                lastMatched = true
                if qIdx == query.endIndex { break }
            } else {
                lastMatched = false
            }
        }
        guard qIdx == query.endIndex else { return nil }
        let density = Double(query.count) / Double(max(1, target.count))
        return 45.0 + density * 20.0 + Double(maxConsecutive) * 2.0
    }
}
