import Foundation

/// A persisted muscle-memory shortcut binding learned from real user keystrokes.
public struct MuscleMemoryBinding: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let appBundleId: String
    public var appName: String
    /// Uppercase shortcut sequence (e.g. "F" or "DK") that the user pressed for this element.
    public var code: String
    public var fingerprint: SemanticFingerprint
    public var displayLabel: String
    public var hitCount: Int
    /// True if the user explicitly pinned/customized this binding in the Inspector.
    public var isPinned: Bool
    public let createdAt: Date
    public var lastUsedAt: Date

    public init(
        id: String = UUID().uuidString,
        appBundleId: String,
        appName: String,
        code: String,
        fingerprint: SemanticFingerprint,
        displayLabel: String,
        hitCount: Int = 1,
        isPinned: Bool = false,
        createdAt: Date = Date(),
        lastUsedAt: Date = Date()
    ) {
        self.id = id
        self.appBundleId = appBundleId
        self.appName = appName
        self.code = code.uppercased()
        self.fingerprint = fingerprint
        self.displayLabel = displayLabel
        self.hitCount = hitCount
        self.isPinned = isPinned
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
    }

    /// Priority used when resolving collisions between two learned shortcuts visible simultaneously.
    public var priorityScore: Double {
        let pinBoost = isPinned ? 1_000_000.0 : 0.0
        let hitScore = Double(hitCount) * 100.0
        let recencyDays = max(0, Date().timeIntervalSince(lastUsedAt) / 86_400.0)
        let recencyBonus = max(0, 50.0 - recencyDays)
        return pinBoost + hitScore + recencyBonus
    }
}

/// Result returned when recording a user trigger so the UI can optionally show a subtle learning toast.
public struct MuscleMemoryLearnResult: Equatable, Sendable {
    public let binding: MuscleMemoryBinding
    public let isNewlyLearned: Bool

    public init(binding: MuscleMemoryBinding, isNewlyLearned: Bool) {
        self.binding = binding
        self.isNewlyLearned = isNewlyLearned
    }
}

/// Thread-safe persistent store of per-app muscle-memory shortcut bindings.
/// Core principle: once a user triggers an element with shortcut `C`, next time that element
/// appears in that app, it MUST get shortcut `C` again so fingers build true muscle memory.
public final class MuscleMemoryStore: @unchecked Sendable {
    public static let minimumMatchThreshold: Double = 0.72

    private let lock = NSLock()
    private let storageURL: URL?
    private var bindings: [MuscleMemoryBinding] = []

    /// Default persistent location: `~/Library/Application Support/KeyPilot/muscle-memory.json`.
    public static var defaultStorageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        return base.appendingPathComponent("KeyPilot", isDirectory: true)
            .appendingPathComponent("muscle-memory.json")
    }

    public init(storageURL: URL? = MuscleMemoryStore.defaultStorageURL) {
        self.storageURL = storageURL
        loadFromDisk()
    }

    /// In-memory store initializer (useful for unit tests and previews).
    public static func inMemory() -> MuscleMemoryStore {
        MuscleMemoryStore(storageURL: nil)
    }

    public func allBindings() -> [MuscleMemoryBinding] {
        lock.lock()
        defer { lock.unlock() }
        return bindings.sorted { lhs, rhs in
            if lhs.appBundleId != rhs.appBundleId {
                return lhs.appName.localizedCaseInsensitiveCompare(rhs.appName) == .orderedAscending
            }
            return lhs.priorityScore > rhs.priorityScore
        }
    }

    public func bindings(forApp bundleId: String) -> [MuscleMemoryBinding] {
        lock.lock()
        defer { lock.unlock() }
        return bindings
            .filter { $0.appBundleId == bundleId }
            .sorted { $0.priorityScore > $1.priorityScore }
    }

    public var totalCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return bindings.count
    }

    /// Find the highest-scoring persisted binding matching a live element fingerprint.
    public func bestMatch(for fingerprint: SemanticFingerprint) -> (binding: MuscleMemoryBinding, score: Double)? {
        lock.lock()
        defer { lock.unlock() }
        return bestMatchLocked(for: fingerprint)
    }

    private func bestMatchLocked(for fingerprint: SemanticFingerprint) -> (binding: MuscleMemoryBinding, score: Double)? {
        var best: (MuscleMemoryBinding, Double)?
        for binding in bindings where binding.appBundleId == fingerprint.appBundleId {
            let score = binding.fingerprint.matchScore(against: fingerprint)
            guard score >= Self.minimumMatchThreshold else { continue }
            if let current = best {
                // Prefer significantly higher match score; tie-break by priority (pinned/hitCount)
                if score > current.1 + 0.05 || (abs(score - current.1) <= 0.05 && binding.priorityScore > current.0.priorityScore) {
                    best = (binding, score)
                }
            } else {
                best = (binding, score)
            }
        }
        return best
    }

    /// Record that the user triggered `element` by pressing `code`.
    /// Locks `code` to this element's semantic fingerprint so future sessions preserve it.
    @discardableResult
    public func recordHintTrigger(
        element: UIElement,
        fingerprint: SemanticFingerprint,
        code: String,
        context: AppContext,
        now: Date = Date()
    ) -> MuscleMemoryLearnResult {
        let normalizedCode = sanitizeCode(code)
        guard !normalizedCode.isEmpty else {
            let fallback = MuscleMemoryBinding(
                appBundleId: context.bundleId,
                appName: context.appName,
                code: "F",
                fingerprint: fingerprint,
                displayLabel: element.displayLabel
            )
            return MuscleMemoryLearnResult(binding: fallback, isNewlyLearned: false)
        }

        lock.lock()
        let result: MuscleMemoryLearnResult
        if let idx = findMatchingIndexLocked(for: fingerprint) {
            var existing = bindings[idx]
            existing.hitCount += 1
            existing.lastUsedAt = now
            existing.appName = context.appName
            if !element.displayLabel.isEmpty {
                existing.displayLabel = element.displayLabel
            }
            existing.fingerprint = existing.fingerprint.refreshed(with: fingerprint)
            // Keep existing pinned code; if unpinned and user triggered via a different temporary code,
            // only keep the original learned code unless hitCount == 1 and they explicitly used the new one.
            if !existing.isPinned && existing.hitCount <= 2 {
                existing.code = normalizedCode
            }
            bindings[idx] = existing
            result = MuscleMemoryLearnResult(binding: existing, isNewlyLearned: false)
        } else {
            let created = MuscleMemoryBinding(
                appBundleId: context.bundleId,
                appName: context.appName,
                code: normalizedCode,
                fingerprint: fingerprint,
                displayLabel: element.displayLabel,
                hitCount: 1,
                isPinned: false,
                createdAt: now,
                lastUsedAt: now
            )
            bindings.append(created)
            result = MuscleMemoryLearnResult(binding: created, isNewlyLearned: true)
        }
        let snapshot = bindings
        lock.unlock()

        saveToDisk(snapshot)
        return result
    }

    /// Called when the user triggers an element via Search Mode (instead of typing a hint code).
    /// If this element wasn't memorized yet, reserves a clean home-row shortcut for it so next time
    /// the user can press that shortcut directly without searching!
    @discardableResult
    public func learnFromSearchSelection(
        element: UIElement,
        fingerprint: SemanticFingerprint,
        context: AppContext,
        displayedHintCode: String?,
        alphabet: String,
        now: Date = Date()
    ) -> MuscleMemoryLearnResult {
        lock.lock()
        if let idx = findMatchingIndexLocked(for: fingerprint) {
            var existing = bindings[idx]
            existing.hitCount += 1
            existing.lastUsedAt = now
            existing.fingerprint = existing.fingerprint.refreshed(with: fingerprint)
            bindings[idx] = existing
            let snapshot = bindings
            lock.unlock()
            saveToDisk(snapshot)
            return MuscleMemoryLearnResult(binding: existing, isNewlyLearned: false)
        }

        // Choose either its currently displayed hint code (if conflict-free in app memory)
        // or the shortest conflict-free home-row code for this app.
        let existingAppCodes = Set(bindings.filter { $0.appBundleId == context.bundleId }.map(\.code))
        let chosenCode: String
        if let displayed = displayedHintCode.map(sanitizeCode),
           !displayed.isEmpty,
           !hasPrefixConflict(candidate: displayed, existing: existingAppCodes) {
            chosenCode = displayed
        } else {
            chosenCode = pickShortestConflictFreeCode(existing: existingAppCodes, alphabet: alphabet)
        }

        let created = MuscleMemoryBinding(
            appBundleId: context.bundleId,
            appName: context.appName,
            code: chosenCode,
            fingerprint: fingerprint,
            displayLabel: element.displayLabel,
            hitCount: 1,
            isPinned: false,
            createdAt: now,
            lastUsedAt: now
        )
        bindings.append(created)
        let snapshot = bindings
        lock.unlock()

        saveToDisk(snapshot)
        return MuscleMemoryLearnResult(binding: created, isNewlyLearned: true)
    }

    /// Explicitly pin or customize a shortcut code for a stored binding from the Inspector UI.
    @discardableResult
    public func updateBindingCode(id: String, newCode: String, pin: Bool = true) -> Bool {
        let cleaned = sanitizeCode(newCode)
        guard !cleaned.isEmpty, cleaned.count <= 3 else { return false }

        lock.lock()
        guard let idx = bindings.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return false
        }
        bindings[idx].code = cleaned
        bindings[idx].isPinned = pin
        let snapshot = bindings
        lock.unlock()

        saveToDisk(snapshot)
        return true
    }

    public func togglePin(id: String) {
        lock.lock()
        guard let idx = bindings.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        bindings[idx].isPinned.toggle()
        let snapshot = bindings
        lock.unlock()
        saveToDisk(snapshot)
    }

    public func removeBinding(id: String) {
        lock.lock()
        bindings.removeAll { $0.id == id }
        let snapshot = bindings
        lock.unlock()
        saveToDisk(snapshot)
    }

    public func clearBindings(forApp bundleId: String) {
        lock.lock()
        bindings.removeAll { $0.appBundleId == bundleId }
        let snapshot = bindings
        lock.unlock()
        saveToDisk(snapshot)
    }

    public func clearAll() {
        lock.lock()
        bindings.removeAll()
        let snapshot = bindings
        lock.unlock()
        saveToDisk(snapshot)
    }

    // MARK: - Private helpers

    private func findMatchingIndexLocked(for fingerprint: SemanticFingerprint) -> Int? {
        var bestIdx: Int?
        var bestScore: Double = 0
        for (idx, binding) in bindings.enumerated() where binding.appBundleId == fingerprint.appBundleId {
            let score = binding.fingerprint.matchScore(against: fingerprint)
            if score >= Self.minimumMatchThreshold && score > bestScore {
                bestScore = score
                bestIdx = idx
            }
        }
        return bestIdx
    }

    private func sanitizeCode(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics
        return String(raw.uppercased().unicodeScalars.filter { allowed.contains($0) })
    }

    private func hasPrefixConflict(candidate: String, existing: Set<String>) -> Bool {
        for code in existing {
            if code == candidate || code.hasPrefix(candidate) || candidate.hasPrefix(code) {
                return true
            }
        }
        return false
    }

    private func pickShortestConflictFreeCode(existing: Set<String>, alphabet: String) -> String {
        let letters = Array(alphabet.uppercased()).map(String.init)
        let pool = letters.isEmpty ? ["F", "D", "S", "A", "J", "K", "L"] : letters

        for c in pool {
            if !hasPrefixConflict(candidate: c, existing: existing) {
                return c
            }
        }
        for c1 in pool {
            if existing.contains(c1) { continue }
            for c2 in pool {
                let candidate = c1 + c2
                if !hasPrefixConflict(candidate: candidate, existing: existing) {
                    return candidate
                }
            }
        }
        for c1 in pool {
            for c2 in pool {
                for c3 in pool {
                    let candidate = c1 + c2 + c3
                    if !hasPrefixConflict(candidate: candidate, existing: existing) {
                        return candidate
                    }
                }
            }
        }
        return "ZZ"
    }

    private func loadFromDisk() {
        guard let url = storageURL else { return }
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode([MuscleMemoryBinding].self, from: data)
            lock.lock()
            bindings = decoded
            lock.unlock()
        } catch {
            // Keep empty in-memory store if file is corrupted; do not crash app startup.
        }
    }

    private func saveToDisk(_ snapshot: [MuscleMemoryBinding]) {
        guard let url = storageURL else { return }
        do {
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(snapshot)
            try data.write(to: url, options: .atomic)
        } catch {
            // Non-fatal persistence failure.
        }
    }
}
