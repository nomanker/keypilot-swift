import CoreGraphics
import Foundation

/// A persisted muscle-memory shortcut binding learned from real user keystrokes,
/// Spatial Grid clicks, or repeated physical mouse clicks.
public struct MuscleMemoryBinding: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var appBundleId: String
    public var appName: String
    /// Uppercase shortcut sequence (auto-promoted to ergonomic single keys like "F", "D", "S").
    public var code: String
    public var fingerprint: SemanticFingerprint
    public var displayLabel: String
    public var hitCount: Int
    /// True if the user explicitly pinned/customized this binding in the Inspector.
    public var isPinned: Bool
    /// True if learned as a Spatial Hotspot (from `;` Grid or repeated physical Mouse clicks) so
    /// KeyPilot actively injects it on screen even when Accessibility & OCR miss it!
    public var isSpatialHotspot: Bool
    /// Compact 12×12 local visual patch template around the hotspot used to verify the same icon/button
    /// is actually present on screen (prevents ghost badges on unrelated views/modals!).
    public var visualPatch: VisualPatchSignature?
    /// When true, skip 12×12 visual verification so dynamic-text slots (e.g. tab #2 or first chat row) always show by position.
    public var ignoreVisualCheck: Bool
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
        isSpatialHotspot: Bool = false,
        visualPatch: VisualPatchSignature? = nil,
        ignoreVisualCheck: Bool = false,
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
        self.isSpatialHotspot = isSpatialHotspot
        self.visualPatch = visualPatch
        self.ignoreVisualCheck = ignoreVisualCheck
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.appBundleId = try c.decode(String.self, forKey: .appBundleId)
        self.appName = try c.decode(String.self, forKey: .appName)
        self.code = try c.decode(String.self, forKey: .code).uppercased()
        self.fingerprint = try c.decode(SemanticFingerprint.self, forKey: .fingerprint)
        self.displayLabel = try c.decode(String.self, forKey: .displayLabel)
        self.hitCount = try c.decodeIfPresent(Int.self, forKey: .hitCount) ?? 1
        self.isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        self.isSpatialHotspot = try c.decodeIfPresent(Bool.self, forKey: .isSpatialHotspot) ?? false
        self.visualPatch = try c.decodeIfPresent(VisualPatchSignature.self, forKey: .visualPatch)
        self.ignoreVisualCheck = try c.decodeIfPresent(Bool.self, forKey: .ignoreVisualCheck) ?? false
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt) ?? Date()
    }

    /// Priority used when resolving collisions between two learned shortcuts visible simultaneously.
    public var priorityScore: Double {
        let pinBoost = isPinned ? 1_000_000.0 : 0.0
        let singleKeyBoost = code.count == 1 ? 10_000.0 : 0.0
        let hitScore = Double(hitCount) * 100.0
        let recencyDays = max(0, Date().timeIntervalSince(lastUsedAt) / 86_400.0)
        let recencyBonus = max(0, 50.0 - recencyDays)
        return pinBoost + singleKeyBoost + hitScore + recencyBonus
    }
}

/// Result returned when recording a user trigger so the UI can show a helpful learning toast.
public struct MuscleMemoryLearnResult: Equatable, Sendable {
    public let binding: MuscleMemoryBinding
    public let isNewlyLearned: Bool
    /// True if a 2-letter code (e.g. `NG`) was automatically upgraded into an ergonomic 1-key shortcut (e.g. `F`).
    public let promotedToSingleKey: Bool

    public init(binding: MuscleMemoryBinding, isNewlyLearned: Bool, promotedToSingleKey: Bool = false) {
        self.binding = binding
        self.isNewlyLearned = isNewlyLearned
        self.promotedToSingleKey = promotedToSingleKey
    }
}

/// Thread-safe persistent store of per-app muscle-memory shortcut bindings & visual-verified spatial hotspots.
/// Key principles:
/// 1. Learned bindings auto-promote from awkward 2-letter codes (`NG`/`MT`) into permanent **single home-row keys** (`F, D, S, A, J, K, L...`)!
/// 2. Once promoted to a single key, that exact key stays locked to the element forever.
/// 3. Spatial hotspots learned from Grid (`;`) or repeated Mouse clicks verify their 12×12 local visual patch
///    before appearing, ensuring zero ghost badges on unrelated views/modals!
public final class MuscleMemoryStore: @unchecked Sendable {
    public static let minimumMatchThreshold: Double = 0.72
    /// Virtual bundle ID for global full-screen hotspots (Dock, menu bar, desktop, cross-app targets).
    public static let globalScreenBundleId = "__global_screen__"
    /// Top 18 ergonomic home-row & upper-row single keys reserved in hybrid mode (leaving remaining letters for 2-key expansion).
    public static let singleKeyPool: [String] = [
        "F", "D", "S", "A", "J", "K", "L", "G", "H",
        "E", "R", "I", "O", "U", "W", "T", "Y", "P"
    ]
    /// All 26 ergonomic single-letter keys (strictly preferred for spatial hotspots before any digits).
    public static let letterSingleKeyPool: [String] = [
        "F", "D", "S", "A", "J", "K", "L", "G", "H",
        "E", "R", "I", "O", "U", "W", "T", "Y", "P",
        "C", "V", "B", "N", "M", "Q", "X", "Z"
    ]
    /// Full 35 single-key pool used in Pure Single-Key Organic Grid mode (digits only overflow past 26 letters).
    public static let allSingleKeyPool: [String] = letterSingleKeyPool + [
        "1", "2", "3", "4", "5", "6", "7", "8", "9"
    ]

    private let lock = NSLock()
    private let storageURL: URL?
    private var bindings: [MuscleMemoryBinding] = []

    public static var defaultStorageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        return base.appendingPathComponent("KeyPilot", isDirectory: true)
            .appendingPathComponent("muscle-memory.json")
    }

    public init(storageURL: URL? = MuscleMemoryStore.defaultStorageURL, autoUpgradeLegacyMultiKey: Bool = true) {
        self.storageURL = storageURL
        loadFromDisk()
        if autoUpgradeLegacyMultiKey {
            migrateEphemeralPidBindingsIfNeeded()
            upgradeLegacyMultiKeyBindingsIfNeeded()
            reclaimLettersForSpatialHotspotsIfNeeded()
        }
    }

    public static func inMemory() -> MuscleMemoryStore {
        MuscleMemoryStore(storageURL: nil, autoUpgradeLegacyMultiKey: false)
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

    public func spatialHotspots(forApp bundleId: String) -> [MuscleMemoryBinding] {
        lock.lock()
        defer { lock.unlock() }
        return bindings
            .filter { $0.appBundleId == bundleId && $0.isSpatialHotspot }
            .sorted { $0.priorityScore > $1.priorityScore }
    }

    public var totalCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return bindings.count
    }

    public var legacyNonSpatialCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return bindings.reduce(0) { $0 + ($1.isSpatialHotspot ? 0 : 1) }
    }

    public func removeLegacyNonSpatialBindings() {
        lock.lock()
        let before = bindings.count
        bindings.removeAll { !$0.isSpatialHotspot }
        let changed = bindings.count != before
        let snapshot = bindings
        lock.unlock()
        if changed {
            saveToDisk(snapshot)
        }
    }

    public func bestMatch(for fingerprint: SemanticFingerprint) -> (binding: MuscleMemoryBinding, score: Double)? {
        lock.lock()
        defer { lock.unlock() }
        return bestMatchLocked(for: fingerprint)
    }

    private func bestMatchLocked(for fingerprint: SemanticFingerprint) -> (binding: MuscleMemoryBinding, score: Double)? {
        if let axId = fingerprint.stableAXIdentifier, axId.hasPrefix("keypilot.hotspot.") {
            let bindingId = String(axId.dropFirst("keypilot.hotspot.".count))
            if let direct = bindings.first(where: { $0.id == bindingId }) {
                return (direct, 1.0)
            }
        }
        var best: (MuscleMemoryBinding, Double)?
        for binding in bindings where binding.appBundleId == fingerprint.appBundleId {
            let score = binding.fingerprint.matchScore(against: fingerprint)
            guard score >= Self.minimumMatchThreshold else { continue }
            if let current = best {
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
    /// When `promoteToSingleKey` is true and `code` is 2+ letters (e.g. `NG`), automatically upgrades it
    /// to the next free single home-row key (`F`, `D`, `S`, ...) so future triggers are 1 keystroke!
    @discardableResult
    public func recordHintTrigger(
        element: UIElement,
        fingerprint: SemanticFingerprint,
        code: String,
        context: AppContext,
        promoteToSingleKey: Bool = false,
        visualPatch: VisualPatchSignature? = nil,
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
            if !element.displayLabel.isEmpty && !existing.isSpatialHotspot {
                existing.displayLabel = element.displayLabel
            }
            existing.fingerprint = existing.fingerprint.refreshed(with: fingerprint)
            if let visualPatch {
                existing.visualPatch = visualPatch
            }

            var didPromote = false
            if promoteToSingleKey && !existing.isPinned && existing.code.count > 1 {
                let otherAppCodes = Set(bindings.enumerated().filter { $0.offset != idx && $0.element.appBundleId == context.bundleId }.map(\.element.code))
                if let singleKey = pickFreeSingleKey(existing: otherAppCodes) {
                    existing.code = singleKey
                    didPromote = true
                }
            } else if !existing.isPinned && existing.hitCount <= 2 && existing.code.count > 1 && normalizedCode.count == 1 {
                existing.code = normalizedCode
                didPromote = true
            }

            bindings[idx] = existing
            result = MuscleMemoryLearnResult(binding: existing, isNewlyLearned: false, promotedToSingleKey: didPromote)
        } else {
            let existingAppCodes = Set(bindings.filter { $0.appBundleId == context.bundleId }.map(\.code))
            var chosenCode = normalizedCode
            var didPromote = false

            if promoteToSingleKey && chosenCode.count > 1 {
                if let singleKey = pickFreeSingleKey(existing: existingAppCodes) {
                    chosenCode = singleKey
                    didPromote = true
                }
            }

            let created = MuscleMemoryBinding(
                appBundleId: context.bundleId,
                appName: context.appName,
                code: chosenCode,
                fingerprint: fingerprint,
                displayLabel: element.displayLabel,
                hitCount: 1,
                isPinned: false,
                isSpatialHotspot: false,
                visualPatch: visualPatch,
                createdAt: now,
                lastUsedAt: now
            )
            bindings.append(created)
            result = MuscleMemoryLearnResult(binding: created, isNewlyLearned: true, promotedToSingleKey: didPromote)
        }
        let snapshot = bindings
        lock.unlock()

        saveToDisk(snapshot)
        return result
    }

    /// Saves a Spatial Hotspot learned from Full-Screen Grid or repeated physical Mouse clicks,
    /// attaching its 12×12 `visualPatch` template and assigning an ergonomic single-key shortcut.
    /// When `isGlobalScreen` is true (e.g. Dock, menu bar, desktop), the hotspot is anchored to `context.screenFrame`
    /// under `globalScreenBundleId` so it stays reachable across every application.
    @discardableResult
    public func recordSpatialHotspot(
        at point: ScreenPoint,
        context: AppContext,
        visualPatch: VisualPatchSignature?,
        label: String? = nil,
        isGlobalScreen: Bool = false,
        promoteToSingleKey: Bool = true,
        useFullSingleKeyPool: Bool = false,
        spatialHotspotsOnly: Bool = true,
        alphabet: String = StableHintAllocator.defaultAlphabet,
        now: Date = Date()
    ) -> MuscleMemoryLearnResult {
        let targetBundleId = isGlobalScreen ? Self.globalScreenBundleId : context.bundleId
        let targetAppName = isGlobalScreen ? "全屏热区" : context.appName
        let anchorContext = isGlobalScreen
            ? AppContext(
                bundleId: Self.globalScreenBundleId,
                appName: "全屏热区",
                pid: 0,
                windowTitle: "",
                windowFrame: context.screenFrame,
                screenFrame: context.screenFrame
            )
            : context

        let probe = UIElement(
            id: "spatial-probe",
            channel: .grid,
            role: .icon,
            frame: ScreenRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32),
            title: ""
        )
        let fp = SemanticFingerprint.make(for: probe, in: anchorContext)
        let cornerName: String
        switch fp.cornerAnchor {
        case .topLeft: cornerName = "左上"
        case .topRight: cornerName = "右上"
        case .bottomLeft: cornerName = "左下"
        case .bottomRight: cornerName = "右下"
        }
        let prefix = isGlobalScreen ? "全屏热区" : "空间热区"
        let defaultLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? label!
            : "\(prefix) (\(cornerName) \(Int(fp.cornerOffsetX.rounded())),\(Int(fp.cornerOffsetY.rounded())))"

        lock.lock()
        let result: MuscleMemoryLearnResult
        if let idx = findMatchingSpatialHotspotIndexLocked(for: fp, patch: visualPatch) {
            var existing = bindings[idx]
            existing.hitCount += 1
            existing.lastUsedAt = now
            existing.isSpatialHotspot = true
            existing.fingerprint = existing.fingerprint.refreshed(with: fp)
            if let visualPatch {
                existing.visualPatch = visualPatch
            }
            var didPromote = false
            if promoteToSingleKey && !existing.isPinned && existing.code.count > 1 {
                let otherCodes = occupiedCodesLocked(
                    forApp: targetBundleId,
                    includeGlobal: !isGlobalScreen,
                    spatialHotspotsOnly: spatialHotspotsOnly,
                    excludingIndex: idx
                )
                if let sk = pickFreeSingleKey(existing: otherCodes, useFullPool: useFullSingleKeyPool) {
                    existing.code = sk
                    didPromote = true
                }
            }
            bindings[idx] = existing
            result = MuscleMemoryLearnResult(binding: existing, isNewlyLearned: false, promotedToSingleKey: didPromote)
        } else {
            let existingCodes = occupiedCodesLocked(
                forApp: targetBundleId,
                includeGlobal: !isGlobalScreen,
                spatialHotspotsOnly: spatialHotspotsOnly,
                excludingIndex: nil
            )
            let chosenCode: String
            let didPromote: Bool
            if promoteToSingleKey, let sk = pickFreeSingleKey(existing: existingCodes, useFullPool: useFullSingleKeyPool) {
                chosenCode = sk
                didPromote = true
            } else if useFullSingleKeyPool, let sk = pickFreeSingleKey(existing: existingCodes, useFullPool: true) {
                chosenCode = sk
                didPromote = true
            } else {
                chosenCode = pickShortestConflictFreeCode(existing: existingCodes, alphabet: alphabet)
                didPromote = chosenCode.count == 1
            }

            let created = MuscleMemoryBinding(
                appBundleId: targetBundleId,
                appName: targetAppName,
                code: chosenCode,
                fingerprint: fp,
                displayLabel: defaultLabel,
                hitCount: 1,
                isPinned: false,
                isSpatialHotspot: true,
                visualPatch: visualPatch,
                createdAt: now,
                lastUsedAt: now
            )
            bindings.append(created)
            result = MuscleMemoryLearnResult(binding: created, isNewlyLearned: true, promotedToSingleKey: didPromote)
        }
        let snapshot = bindings
        lock.unlock()

        saveToDisk(snapshot)
        return result
    }

    /// Projects saved Spatial Hotspots for BOTH `context.bundleId` (window-anchored) AND `globalScreenBundleId`
    /// (screen-anchored, e.g. Dock/menu bar/desktop) onto the live display, running sub-millisecond 12×12 visual
    /// patch verification (NCC + ±10pt micro-shift tracking) unless `ignoreVisualCheck` is enabled.
    public func verifiedSpatialHotspotElements(
        for context: AppContext,
        liveImage: CGImage?,
        windowQuartzFrame: ScreenRect,
        existingElements: [UIElement]
    ) -> [UIElement] {
        var injected: [UIElement] = []

        // 1. Per-app window-anchored hotspots
        if !context.windowFrame.isEmpty {
            let appHotspots = spatialHotspots(forApp: context.bundleId)
            for binding in appHotspots {
                guard binding.fingerprint.windowClass == context.windowClassSignature else { continue }
                if let elem = verifyAndBuildHotspotElement(
                    binding: binding,
                    projectionFrame: context.windowFrame,
                    liveImage: liveImage,
                    imageQuartzFrame: windowQuartzFrame,
                    existingElements: existingElements + injected
                ) {
                    injected.append(elem)
                }
            }
        }

        // 2. Global full-screen-anchored hotspots (reachable from any app!)
        if !context.screenFrame.isEmpty && context.bundleId != Self.globalScreenBundleId {
            let globalHotspots = spatialHotspots(forApp: Self.globalScreenBundleId)
            for binding in globalHotspots {
                if let elem = verifyAndBuildHotspotElement(
                    binding: binding,
                    projectionFrame: context.screenFrame,
                    liveImage: liveImage,
                    imageQuartzFrame: windowQuartzFrame,
                    existingElements: existingElements + injected
                ) {
                    injected.append(elem)
                }
            }
        }

        return injected
    }

    private func verifyAndBuildHotspotElement(
        binding: MuscleMemoryBinding,
        projectionFrame: ScreenRect,
        liveImage: CGImage?,
        imageQuartzFrame: ScreenRect,
        existingElements: [UIElement]
    ) -> UIElement? {
        let expectedPt = binding.fingerprint.projectPoint(in: projectionFrame)

        let finalPt: ScreenPoint
        let confidence: Double
        if !binding.ignoreVisualCheck,
           let liveImage,
           let storedPatch = binding.visualPatch,
           storedPatch.hasVisualStructure,
           imageQuartzFrame.contains(expectedPt) {
            guard let match = storedPatch.verifyAndRefineLocation(
                in: liveImage,
                windowQuartzFrame: imageQuartzFrame,
                expectedPoint: expectedPt,
                maxShiftPt: 10.0,
                stepPt: 5.0,
                threshold: 0.56
            ) else {
                // Visual mismatch -> hide cleanly on unrelated views/modals!
                return nil
            }
            finalPt = match.matchedPoint
            confidence = match.score
        } else {
            finalPt = expectedPt
            confidence = binding.ignoreVisualCheck ? 0.90 : 0.85
        }

        let alreadyCovered = existingElements.contains { elem in
            elem.frame.center.distance(to: finalPt) <= 18.0
        }
        if alreadyCovered { return nil }

        let rect = ScreenRect(x: finalPt.x - 16.0, y: finalPt.y - 16.0, width: 32.0, height: 32.0)
        return UIElement(
            id: "hotspot-\(binding.id)",
            channel: .grid,
            role: .icon,
            frame: rect,
            title: binding.displayLabel,
            axIdentifier: "keypilot.hotspot.\(binding.id)",
            confidence: confidence
        )
    }

    /// Called when the user triggers an element via Search Mode.
    @discardableResult
    public func learnFromSearchSelection(
        element: UIElement,
        fingerprint: SemanticFingerprint,
        context: AppContext,
        displayedHintCode: String?,
        alphabet: String,
        promoteToSingleKey: Bool = true,
        now: Date = Date()
    ) -> MuscleMemoryLearnResult {
        lock.lock()
        if let idx = findMatchingIndexLocked(for: fingerprint) {
            var existing = bindings[idx]
            existing.hitCount += 1
            existing.lastUsedAt = now
            existing.fingerprint = existing.fingerprint.refreshed(with: fingerprint)
            var didPromote = false
            if promoteToSingleKey && !existing.isPinned && existing.code.count > 1 {
                let otherCodes = Set(bindings.enumerated().filter { $0.offset != idx && $0.element.appBundleId == context.bundleId }.map(\.element.code))
                if let sk = pickFreeSingleKey(existing: otherCodes) {
                    existing.code = sk
                    didPromote = true
                }
            }
            bindings[idx] = existing
            let snapshot = bindings
            lock.unlock()
            saveToDisk(snapshot)
            return MuscleMemoryLearnResult(binding: existing, isNewlyLearned: false, promotedToSingleKey: didPromote)
        }

        let existingAppCodes = Set(bindings.filter { $0.appBundleId == context.bundleId }.map(\.code))
        let chosenCode: String
        let didPromote: Bool

        if let displayed = displayedHintCode.map(sanitizeCode),
           displayed.count == 1,
           !hasPrefixConflict(candidate: displayed, existing: existingAppCodes) {
            chosenCode = displayed
            didPromote = false
        } else if promoteToSingleKey, let sk = pickFreeSingleKey(existing: existingAppCodes) {
            chosenCode = sk
            didPromote = true
        } else if let displayed = displayedHintCode.map(sanitizeCode),
                  !displayed.isEmpty,
                  !hasPrefixConflict(candidate: displayed, existing: existingAppCodes) {
            chosenCode = displayed
            didPromote = false
        } else {
            chosenCode = pickShortestConflictFreeCode(existing: existingAppCodes, alphabet: alphabet)
            didPromote = chosenCode.count == 1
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
        return MuscleMemoryLearnResult(binding: created, isNewlyLearned: true, promotedToSingleKey: didPromote)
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

    @discardableResult
    public func updateBindingLabel(id: String, newLabel: String) -> Bool {
        let trimmed = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        lock.lock()
        guard let idx = bindings.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return false
        }
        bindings[idx].displayLabel = trimmed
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

    public func toggleIgnoreVisualCheck(id: String) {
        lock.lock()
        guard let idx = bindings.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        bindings[idx].ignoreVisualCheck.toggle()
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

    /// Consolidates orphaned `pid.<digits>` bindings produced by older builds for unbundled apps
    /// into stable `app.<normalized-name>` identifiers, merging overlapping spatial hotspots cleanly.
    private func migrateEphemeralPidBindingsIfNeeded() {
        lock.lock()
        var ephemeralEntries: [MuscleMemoryBinding] = []
        var remaining: [MuscleMemoryBinding] = []
        remaining.reserveCapacity(bindings.count)

        for binding in bindings {
            if Self.isEphemeralPidBundleId(binding.appBundleId) {
                let targetId = AppContext.stableBundleIdentifier(
                    bundleIdentifier: nil,
                    executableName: nil,
                    localizedName: binding.appName,
                    pid: 0
                )
                if !targetId.hasPrefix("pid.") {
                    ephemeralEntries.append(binding)
                    continue
                }
            }
            remaining.append(binding)
        }

        guard !ephemeralEntries.isEmpty else {
            lock.unlock()
            return
        }

        bindings = remaining
        // Newest session keeps its learned letters first
        ephemeralEntries.sort { lhs, rhs in
            if lhs.lastUsedAt != rhs.lastUsedAt {
                return lhs.lastUsedAt > rhs.lastUsedAt
            }
            return lhs.priorityScore > rhs.priorityScore
        }

        for var entry in ephemeralEntries {
            let targetId = AppContext.stableBundleIdentifier(
                bundleIdentifier: nil,
                executableName: nil,
                localizedName: entry.appName,
                pid: 0
            )
            entry.appBundleId = targetId
            entry.fingerprint = entry.fingerprint.replacingAppBundleId(targetId)

            if entry.isSpatialHotspot,
               let matchIdx = findMatchingSpatialHotspotIndexLocked(for: entry.fingerprint, patch: entry.visualPatch) {
                bindings[matchIdx].hitCount += entry.hitCount
                bindings[matchIdx].lastUsedAt = max(bindings[matchIdx].lastUsedAt, entry.lastUsedAt)
                if bindings[matchIdx].visualPatch == nil, let patch = entry.visualPatch {
                    bindings[matchIdx].visualPatch = patch
                }
                continue
            }

            let usedCodes = occupiedCodesLocked(
                forApp: targetId,
                includeGlobal: true,
                spatialHotspotsOnly: entry.isSpatialHotspot,
                excludingIndex: nil
            )
            if usedCodes.contains(entry.code) || (!entry.isPinned && !Self.isSingleASCIILetter(entry.code)) {
                if let replacement = pickFreeSingleKey(existing: usedCodes, useFullPool: true) {
                    entry.code = replacement
                }
            }
            bindings.append(entry)
        }

        let snapshot = bindings
        lock.unlock()
        saveToDisk(snapshot)
    }

    /// Upgrades any legacy unpinned multi-letter bindings (e.g. `NO`, `NG`) in existing `muscle-memory.json`
    /// into ergonomic single keys from `allSingleKeyPool` so users immediately enjoy 1-key muscle memory.
    private func upgradeLegacyMultiKeyBindingsIfNeeded() {
        lock.lock()
        var changed = false
        let apps = Set(bindings.map(\.appBundleId)).sorted { lhs, rhs in
            if lhs == Self.globalScreenBundleId { return true }
            if rhs == Self.globalScreenBundleId { return false }
            return lhs < rhs
        }

        for appId in apps {
            let candidateIndices = bindings.indices
                .filter { bindings[$0].appBundleId == appId && !bindings[$0].isPinned && bindings[$0].code.count > 1 }
                .sorted { bindings[$0].priorityScore > bindings[$1].priorityScore }

            for idx in candidateIndices {
                let isSpatial = bindings[idx].isSpatialHotspot
                var usedCodes = Set(bindings.enumerated().compactMap { offset, b -> String? in
                    guard offset != idx else { return nil }
                    if isSpatial && !b.isSpatialHotspot { return nil }
                    let sameScope = (b.appBundleId == appId) || (appId != Self.globalScreenBundleId && b.appBundleId == Self.globalScreenBundleId)
                    guard sameScope else { return nil }
                    return (b.isPinned || b.code.count == 1) ? b.code : nil
                })
                if let singleKey = pickFreeSingleKey(existing: usedCodes, useFullPool: true) {
                    bindings[idx].code = singleKey
                    usedCodes.insert(singleKey)
                    changed = true
                }
            }
        }
        let snapshot = bindings
        lock.unlock()
        if changed {
            saveToDisk(snapshot)
        }
    }

    /// Reclaims ergonomic A–Z letters for unpinned spatial hotspots previously pushed onto digits (`1`–`9`)
    /// by invisible legacy non-spatial bindings. Preserves existing single-letter hotspots and pinned keys.
    private func reclaimLettersForSpatialHotspotsIfNeeded() {
        lock.lock()
        var changed = false
        let appsWithSpatial = Set(bindings.filter(\.isSpatialHotspot).map(\.appBundleId)).sorted { lhs, rhs in
            if lhs == Self.globalScreenBundleId { return true }
            if rhs == Self.globalScreenBundleId { return false }
            return lhs < rhs
        }

        for appId in appsWithSpatial {
            var usedSpatialCodes = Set(bindings.compactMap { b -> String? in
                guard b.isSpatialHotspot else { return nil }
                let sameScope = (b.appBundleId == appId) || (appId != Self.globalScreenBundleId && b.appBundleId == Self.globalScreenBundleId)
                guard sameScope else { return nil }
                return (b.isPinned || Self.isSingleASCIILetter(b.code)) ? b.code : nil
            })

            let candidateIndices = bindings.indices
                .filter { idx in
                    let b = bindings[idx]
                    return b.appBundleId == appId
                        && b.isSpatialHotspot
                        && !b.isPinned
                        && !Self.isSingleASCIILetter(b.code)
                }
                .sorted { bindings[$0].priorityScore > bindings[$1].priorityScore }

            for idx in candidateIndices {
                if let letter = Self.letterSingleKeyPool.first(where: { !hasPrefixConflict(candidate: $0, existing: usedSpatialCodes) }) {
                    bindings[idx].code = letter
                    usedSpatialCodes.insert(letter)
                    changed = true
                }
            }
        }

        let snapshot = bindings
        lock.unlock()
        if changed {
            saveToDisk(snapshot)
        }
    }

    private func occupiedCodesLocked(
        forApp bundleId: String,
        includeGlobal: Bool,
        spatialHotspotsOnly: Bool = false,
        excludingIndex: Int?
    ) -> Set<String> {
        Set(bindings.enumerated().compactMap { idx, b in
            if let excludingIndex, idx == excludingIndex { return nil }
            if spatialHotspotsOnly && !b.isSpatialHotspot { return nil }
            if b.appBundleId == bundleId || (includeGlobal && b.appBundleId == Self.globalScreenBundleId) {
                return b.code
            }
            return nil
        })
    }

    private static func isSingleASCIILetter(_ code: String) -> Bool {
        guard code.count == 1, let scalar = code.unicodeScalars.first else { return false }
        return scalar.value >= 65 && scalar.value <= 90
    }

    private static func isEphemeralPidBundleId(_ bundleId: String) -> Bool {
        guard bundleId.hasPrefix("pid.") else { return false }
        let suffix = bundleId.dropFirst(4)
        return !suffix.isEmpty && suffix.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }

    private func findMatchingIndexLocked(for fingerprint: SemanticFingerprint) -> Int? {
        // Direct exact match for injected spatial hotspot AXIdentifier
        if let axId = fingerprint.stableAXIdentifier, axId.hasPrefix("keypilot.hotspot.") {
            let bindingId = String(axId.dropFirst("keypilot.hotspot.".count))
            if let direct = bindings.firstIndex(where: { $0.id == bindingId }) {
                return direct
            }
        }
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

    private func findMatchingSpatialHotspotIndexLocked(
        for fp: SemanticFingerprint,
        patch: VisualPatchSignature?
    ) -> Int? {
        for (idx, binding) in bindings.enumerated()
        where binding.appBundleId == fp.appBundleId && binding.isSpatialHotspot {
            guard binding.fingerprint.windowClass == fp.windowClass,
                  binding.fingerprint.cornerAnchor == fp.cornerAnchor else { continue }
            let dist = hypot(
                binding.fingerprint.cornerOffsetX - fp.cornerOffsetX,
                binding.fingerprint.cornerOffsetY - fp.cornerOffsetY
            )
            if dist <= 20.0 {
                // If both have structured visual patches and look totally different, treat as separate modal target!
                if let p1 = binding.visualPatch, let p2 = patch, p1.hasVisualStructure && p2.hasVisualStructure {
                    if p1.similarity(to: p2) < 0.45 {
                        continue
                    }
                }
                return idx
            }
        }
        return nil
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

    private func pickFreeSingleKey(existing: Set<String>, useFullPool: Bool = false) -> String? {
        let pool = useFullPool ? Self.allSingleKeyPool : Self.singleKeyPool
        for key in pool {
            if !hasPrefixConflict(candidate: key, existing: existing) {
                return key
            }
        }
        return nil
    }

    private func pickShortestConflictFreeCode(existing: Set<String>, alphabet: String) -> String {
        if let sk = pickFreeSingleKey(existing: existing) {
            return sk
        }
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
            // Non-fatal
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
            // Non-fatal
        }
    }
}
