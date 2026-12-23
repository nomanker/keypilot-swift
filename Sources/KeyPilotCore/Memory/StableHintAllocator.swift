import Foundation

/// Outcome of evaluating a partial typed key sequence against the active hint table.
public enum HintMatchStatus: Equatable, Sendable {
    case exact(AssignedHint)
    case prefixMatches([AssignedHint])
    case noMatch
}

/// Allocates ergonomic, globally prefix-free hint codes while strictly preserving
/// every element's learned muscle-memory shortcut from `MuscleMemoryStore`.
public final class StableHintAllocator: Sendable {
    public static let defaultAlphabet = "FDSAJKLGHWEIOURTCVBNM"

    public init() {}

    /// Assigns deterministic, prefix-free hint codes to `elements` in `context`.
    ///
    /// Guarantees:
    /// 1. Elements with a stored binding in `memoryStore` receive their exact remembered shortcut
    ///    (highest priority wins on collision without erasing the other binding).
    /// 2. No assigned code in the returned array is a prefix of any other assigned code.
    /// 3. Unseen elements are ranked deterministically by interaction importance & spatial position
    ///    and receive the shortest remaining home-row-first prefix-free codes.
    public func allocate(
        elements: [UIElement],
        context: AppContext,
        memoryStore: MuscleMemoryStore,
        alphabet rawAlphabet: String = StableHintAllocator.defaultAlphabet,
        maxHints: Int = 96,
        singleKeyOnly: Bool = false
    ) -> [AssignedHint] {
        guard !elements.isEmpty else { return [] }

        let letters = sanitizedAlphabet(rawAlphabet)
        let fingerprinted: [(element: UIElement, fingerprint: SemanticFingerprint)] = elements.map {
            ($0, SemanticFingerprint.make(for: $0, in: context))
        }

        // Phase 1: Match elements against persisted Muscle Memory for this app.
        struct MemoryCandidate {
            let index: Int
            let binding: MuscleMemoryBinding
            let matchScore: Double
        }

        var matchedCandidates: [MemoryCandidate] = []
        for (idx, item) in fingerprinted.enumerated() {
            if let match = memoryStore.bestMatch(for: item.fingerprint) {
                matchedCandidates.append(
                    MemoryCandidate(index: idx, binding: match.binding, matchScore: match.score)
                )
            }
        }

        // Sort learned bindings by: pinned > hitCount > recency > matchScore
        matchedCandidates.sort { lhs, rhs in
            if lhs.binding.isPinned != rhs.binding.isPinned {
                return lhs.binding.isPinned && !rhs.binding.isPinned
            }
            if lhs.binding.hitCount != rhs.binding.hitCount {
                return lhs.binding.hitCount > rhs.binding.hitCount
            }
            if abs(lhs.matchScore - rhs.matchScore) > 0.05 {
                return lhs.matchScore > rhs.matchScore
            }
            return lhs.binding.lastUsedAt > rhs.binding.lastUsedAt
        }

        var lockedResults: [AssignedHint] = []
        var lockedIndices = Set<Int>()
        var lockedCodes = Set<String>()
        var usedBindingIds = Set<String>()

        for candidate in matchedCandidates {
            if lockedIndices.contains(candidate.index) { continue }
            // Prevent one stored binding from claiming two distinct visible buttons in the same frame
            if usedBindingIds.contains(candidate.binding.id) { continue }

            let desiredCode = candidate.binding.code.uppercased()
            guard !desiredCode.isEmpty else { continue }
            guard !conflictsWithLocked(desiredCode, lockedCodes: lockedCodes) else {
                // Collision with a higher-priority learned shortcut visible right now.
                // Do NOT erase the stored binding; let Phase 2 assign a temporary conflict-free fallback.
                continue
            }

            let item = fingerprinted[candidate.index]
            lockedIndices.insert(candidate.index)
            lockedCodes.insert(desiredCode)
            usedBindingIds.insert(candidate.binding.id)
            lockedResults.append(
                AssignedHint(
                    code: desiredCode,
                    element: item.element,
                    fingerprint: item.fingerprint,
                    isFromMuscleMemory: true,
                    isPinned: candidate.binding.isPinned,
                    priorHitCount: candidate.binding.hitCount
                )
            )
        }

        // In pure single-key organic growth mode, only emit matched muscle-memory bindings (skip unseen elements)
        if singleKeyOnly {
            return lockedResults
        }

        // Phase 2: Select & deterministically sort remaining unseen elements up to maxHints.
        let remainingBudget = max(0, maxHints - lockedResults.count)
        let unseenItems = fingerprinted.enumerated()
            .filter { !lockedIndices.contains($0.offset) }
            .map(\.element)
            .sorted { lhs, rhs in
                let w1 = elementSalienceScore(lhs.element, windowFrame: context.windowFrame)
                let w2 = elementSalienceScore(rhs.element, windowFrame: context.windowFrame)
                if abs(w1 - w2) > 0.05 {
                    return w1 > w2
                }
                // Deterministic top-to-bottom (row bands of 24pt), then left-to-right
                let row1 = Int((lhs.element.frame.minY / 24.0).rounded())
                let row2 = Int((rhs.element.frame.minY / 24.0).rounded())
                if row1 != row2 { return row1 < row2 }
                return lhs.element.frame.minX < rhs.element.frame.minX
            }

        let cappedUnseen = Array(unseenItems.prefix(remainingBudget))

        // Phase 3: Generate exact number of shortest prefix-free codes avoiding all lockedCodes.
        let freshCodes = generatePrefixFreeCodes(
            count: cappedUnseen.count,
            alphabet: letters,
            lockedCodes: lockedCodes
        )

        var unseenResults: [AssignedHint] = []
        unseenResults.reserveCapacity(cappedUnseen.count)
        for (item, code) in zip(cappedUnseen, freshCodes) {
            unseenResults.append(
                AssignedHint(
                    code: code,
                    element: item.element,
                    fingerprint: item.fingerprint,
                    isFromMuscleMemory: false,
                    isPinned: false,
                    priorHitCount: 0
                )
            )
        }

        return lockedResults + unseenResults
    }

    /// Evaluates a typed key prefix against active hints.
    public func evaluate(typed: String, hints: [AssignedHint]) -> HintMatchStatus {
        let query = typed.uppercased()
        guard !query.isEmpty else {
            return .prefixMatches(hints)
        }
        if let exact = hints.first(where: { $0.code == query }) {
            return .exact(exact)
        }
        let matching = hints.filter { $0.code.hasPrefix(query) }
        if matching.isEmpty {
            return .noMatch
        }
        return .prefixMatches(matching)
    }

    /// Generates `count` ergonomic, mutually prefix-free codes that also do not conflict
    /// (neither equal, prefix, nor extension) with any code in `lockedCodes`.
    public func generatePrefixFreeCodes(
        count: Int,
        alphabet: [String],
        lockedCodes: Set<String>
    ) -> [String] {
        guard count > 0 else { return [] }

        // Collect all strict prefixes of locked codes (these cannot be used as terminal codes,
        // only as internal trie branches whose free children remain available).
        var strictPrefixesOfLocked = Set<String>()
        for locked in lockedCodes {
            var prefix = ""
            for ch in locked.dropLast() {
                prefix.append(ch)
                strictPrefixesOfLocked.insert(prefix)
            }
        }

        // Initialize leaf pool by traversing from empty root through any strictPrefixesOfLocked.
        var availableLeaves: [String] = []
        var branchQueue: [String] = [""]
        var visitedBranches = Set<String>([""])

        while !branchQueue.isEmpty {
            let current = branchQueue.removeFirst()
            for letter in alphabet {
                let next = current + letter
                if lockedCodes.contains(next) {
                    continue
                }
                if strictPrefixesOfLocked.contains(next) {
                    if !visitedBranches.contains(next) {
                        visitedBranches.insert(next)
                        branchQueue.append(next)
                    }
                } else {
                    availableLeaves.append(next)
                }
            }
        }

        // If every single letter in alphabet was locked as a 1-key shortcut, seed fallback digits.
        if availableLeaves.isEmpty {
            let fallbackDigits = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
            for d in fallbackDigits where !conflictsWithLocked(d, lockedCodes: lockedCodes) {
                availableLeaves.append(d)
            }
        }

        // Maintain leaves sorted by (length ASC, original alphabet ergonomic rank ASC).
        let rankMap = Dictionary(uniqueKeysWithValues: alphabet.enumerated().map { ($1, $0) })
        func compareErgonomics(_ a: String, _ b: String) -> Bool {
            if a.count != b.count { return a.count < b.count }
            for (ca, cb) in zip(a, b) {
                let ra = rankMap[String(ca)] ?? 99
                let rb = rankMap[String(cb)] ?? 99
                if ra != rb { return ra < rb }
            }
            return a < b
        }

        availableLeaves.sort(by: compareErgonomics)

        // Expand the least-ergonomic shortest leaf until we have >= count leaves.
        // This preserves the most comfortable home-row 1-key codes (F, D, S, A, J, K, L...)
        // as 1-key shortcuts for top-ranked targets!
        var expansionGuard = 0
        while availableLeaves.count < count && !availableLeaves.isEmpty && expansionGuard < 2000 {
            expansionGuard += 1
            let minLen = availableLeaves.first!.count
            // Pick the LAST leaf among those with length == minLen so top home-row single keys stay intact.
            guard let expandIdx = availableLeaves.lastIndex(where: { $0.count == minLen }) else {
                break
            }
            let prefixToExpand = availableLeaves.remove(at: expandIdx)
            var children: [String] = []
            children.reserveCapacity(alphabet.count)
            for letter in alphabet {
                let child = prefixToExpand + letter
                if !conflictsWithLocked(child, lockedCodes: lockedCodes) {
                    children.append(child)
                }
            }
            availableLeaves.append(contentsOf: children)
            availableLeaves.sort(by: compareErgonomics)
        }

        return Array(availableLeaves.prefix(count))
    }

    // MARK: - Private helpers

    private func conflictsWithLocked(_ candidate: String, lockedCodes: Set<String>) -> Bool {
        for locked in lockedCodes {
            if candidate == locked || candidate.hasPrefix(locked) || locked.hasPrefix(candidate) {
                return true
            }
        }
        return false
    }

    private func sanitizedAlphabet(_ raw: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for scalar in raw.uppercased().unicodeScalars {
            if CharacterSet.uppercaseLetters.contains(scalar) {
                let s = String(scalar)
                if seen.insert(s).inserted {
                    result.append(s)
                }
            }
        }
        return result.count >= 4 ? result : Array(Self.defaultAlphabet).map(String.init)
    }

    private func elementSalienceScore(_ element: UIElement, windowFrame: ScreenRect) -> Double {
        var score = element.role.interactionWeight
        // Elements inside the active window rank above background screen/menubar elements
        if !windowFrame.isEmpty && element.frame.containmentRatio(inside: windowFrame) > 0.5 {
            score += 0.25
        }
        // Labeled controls rank slightly ahead of unlabeled inferred icons
        if !element.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            score += 0.12
        }
        // Prefer accessibility-verified controls slightly ahead of pure visual guesses
        if element.channel == .accessibility {
            score += 0.08
        }
        return score
    }
}
