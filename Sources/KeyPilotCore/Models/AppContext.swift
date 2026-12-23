import Foundation

/// Active frontmost application & window geometry used for normalized fingerprints and caching.
public struct AppContext: Codable, Equatable, Hashable, Sendable {
    public let bundleId: String
    public let appName: String
    public let pid: Int32
    public let windowTitle: String
    public let windowFrame: ScreenRect
    public let screenFrame: ScreenRect
    public let capturedAt: Date

    public init(
        bundleId: String,
        appName: String,
        pid: Int32 = 0,
        windowTitle: String = "",
        windowFrame: ScreenRect,
        screenFrame: ScreenRect,
        capturedAt: Date = Date()
    ) {
        self.bundleId = bundleId
        self.appName = appName
        self.pid = pid
        self.windowTitle = windowTitle
        self.windowFrame = windowFrame
        self.screenFrame = screenFrame
        self.capturedAt = capturedAt
    }

    /// Window size bucket that stays stable across small resizes while distinguishing dialogs from main windows.
    public var windowClassSignature: String {
        let ratio = screenFrame.area > 0 ? windowFrame.area / screenFrame.area : 1.0
        if ratio < 0.12 { return "popover" }
        if ratio < 0.35 { return "dialog" }
        return "main"
    }

    /// Produces a stable app identifier for both bundled `.app` packages and unbundled executables
    /// (falling back to `pid.<pid>` only when neither bundle ID, executable name, nor localized name exists).
    public static func stableBundleIdentifier(
        bundleIdentifier: String?,
        executableName: String?,
        localizedName: String?,
        pid: Int32
    ) -> String {
        if let bundle = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
           !bundle.isEmpty {
            return bundle
        }

        let candidates = [executableName, localizedName]
        for raw in candidates {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else { continue }
            var normalized = trimmed.lowercased()
                .replacingOccurrences(of: " ", with: "-")
                .replacingOccurrences(of: "/", with: "-")
            while normalized.contains("--") {
                normalized = normalized.replacingOccurrences(of: "--", with: "-")
            }
            normalized = normalized.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            if !normalized.isEmpty {
                return "app.\(normalized)"
            }
        }

        return "pid.\(pid)"
    }
}

/// Operating modes of KeyPilot.
public enum KeyPilotMode: String, Codable, Equatable, Sendable {
    case idle
    case hint          // Default unified layer: hints + instant search fallback
    case search        // Explicit text/command search mode (AX + OCR + Menu)
    case grid          // 100% pixel-coverage recursive grid + hjkl fine nudge
    case pickDrop      // Two-step Pick & Drop drag mode
    case textCopy      // OCR/AX block & range copy mode
    case scroll        // Smooth inertial scroll mode with container cycling
    case slider        // Precision slider stepping / 0-9 jump mode
    case windowManage  // Tiling/snapping/monitor/window switcher mode
    case menuCommand   // Active app menu bar + recorded macro command palette

    public var displayName: String {
        switch self {
        case .idle: return "待机"
        case .hint: return "标号"
        case .search: return "搜屏"
        case .grid: return "网格"
        case .pickDrop: return "抓放"
        case .textCopy: return "复制"
        case .scroll: return "滚动"
        case .slider: return "滑块"
        case .windowManage: return "窗口"
        case .menuCommand: return "菜单"
        }
    }
}

/// Mouse click action modifier when triggering an element.
public enum ClickActionKind: String, Codable, Equatable, Sendable {
    case leftClick
    case rightClick
    case doubleClick
    case middleClick
    case hoverOnly
}

/// How KeyPilot is activated from anywhere in macOS.
public enum TriggerMode: String, Codable, CaseIterable, Equatable, Sendable {
    case rightCommandTapAndOptionSpace   // Default: single-tap Right Command toggles ON/OFF (no holding!)
    case rightOptionTapAndOptionSpace    // Single-tap Right Option toggles ON/OFF
    case optionSpaceToggleOnly           // Only Option+Space toggles ON/OFF
    case rightCommandHoldAndOptionSpace  // Quasimode: hold Right Command, release to exit
    case rightOptionHoldAndOptionSpace   // Quasimode: hold Right Option, release to exit

    public var isTapMode: Bool {
        self == .rightCommandTapAndOptionSpace || self == .rightOptionTapAndOptionSpace
    }

    public var isHoldMode: Bool {
        self == .rightCommandHoldAndOptionSpace || self == .rightOptionHoldAndOptionSpace
    }

    public var usesRightCommand: Bool {
        self == .rightCommandTapAndOptionSpace || self == .rightCommandHoldAndOptionSpace
    }

    public var usesRightOption: Bool {
        self == .rightOptionTapAndOptionSpace || self == .rightOptionHoldAndOptionSpace
    }

    public var displayTitle: String {
        switch self {
        case .rightCommandTapAndOptionSpace:
            return "单按右 ⌘ 呼出/退出（免按住，推荐）+ ⌥Space"
        case .rightOptionTapAndOptionSpace:
            return "单按右 ⌥ 呼出/退出（免按住）+ ⌥Space"
        case .optionSpaceToggleOnly:
            return "仅 ⌥Space 呼出 / Esc 退出"
        case .rightCommandHoldAndOptionSpace:
            return "按住右 ⌘ 准模式（松手退出）+ ⌥Space"
        case .rightOptionHoldAndOptionSpace:
            return "按住右 ⌥ 准模式（松手退出）+ ⌥Space"
        }
    }
}

/// Controls the floating status HUD style to avoid blocking UI content.
public enum HUDStyle: String, Codable, CaseIterable, Equatable, Sendable {
    case compactAutoAvoid   // Tiny translucent corner pill that automatically avoids visible controls
    case hidden             // Zero HUD box on screen (only badges + menu bar status)
    case detailed           // Top floating banner showing mode key reminders

    public var displayTitle: String {
        switch self {
        case .compactAutoAvoid:
            return "极简角落小胶囊（自动避让按钮，不遮挡，推荐）"
        case .hidden:
            return "完全隐藏提示框（仅显示标号，彻底零遮挡）"
        case .detailed:
            return "顶部详细提示条（显示模式快捷键说明）"
        }
    }
}

/// How KeyPilot discovers clickable targets on screen.
public enum HintDiscoveryMode: String, Codable, CaseIterable, Equatable, Sendable {
    /// Pure single-key organic growth: only shortcuts deliberately created via Full-Screen Grid appear on screen.
    case organicGridOnly
    /// Classic hybrid auto-scan: Accessibility + Vision OCR + Vision icons + learned hotspots.
    case hybridAutoScan

    public var displayTitle: String {
        switch self {
        case .organicGridOnly:
            return "纯单键 · 全屏网格生长（零杂乱，推荐）"
        case .hybridAutoScan:
            return "自动扫描混合模式（无障碍 + OCR + 热区）"
        }
    }
}

/// Complete user-configurable settings persisted to disk.
public struct KeyPilotSettings: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 3

    public var schemaVersion: Int
    public var discoveryMode: HintDiscoveryMode
    public var triggerMode: TriggerMode
    /// Floating status HUD appearance & anti-occlusion policy.
    public var hudStyle: HUDStyle
    /// Max press duration (ms) for a single-tap modifier to toggle KeyPilot (longer presses ignored).
    public var tapMaxDurationMs: Int
    /// Delay in ms before a held modifier activates Quasimode (when hold mode is selected).
    public var holdActivationDelayMs: Int
    /// Home-row-first alphabet used to construct hint codes.
    public var hintAlphabet: String
    /// Enable ScreenCaptureKit + Apple Vision OCR + Icon detection hybrid channels.
    public var enableHybridVision: Bool
    /// Enable dirty-region background pre-warming so hotkey press opens in <15ms.
    public var enableBackgroundPrewarm: Bool
    /// Auto-enable AXManualAccessibility on Electron/Chromium apps.
    public var autoEnableElectronAccessibility: Bool
    /// Show subtle toast when Search mode learns & assigns a new muscle-memory shortcut.
    public var teachShortcutsFromSearch: Bool
    /// Keep learned shortcuts visually highlighted with golden badge accent.
    public var highlightMuscleMemoryBadges: Bool
    /// Automatically promote learned 2-letter shortcuts (e.g. NG) into ergonomic single-key shortcuts (F, D, S...).
    public var promoteMuscleMemoryToSingleKey: Bool
    /// Automatically save Spatial Grid (`;`) click positions (with local visual patch verification) as permanent hotspots.
    public var autoLearnGridHotspots: Bool
    /// Passively observe repeated physical mouse clicks (>=2x at same relative icon) to auto-learn non-AX blind spots.
    public var autoLearnRepeatedMouseClicks: Bool
    /// Maximum hints drawn at once to avoid visual clutter (muscle-memory bindings always kept).
    public var maxVisibleHints: Int
    /// Smooth scroll step speed multiplier.
    public var scrollSpeed: Double
    /// Optional local OpenAI-compatible LLM endpoint for natural-language macro routing (e.g. Ollama).
    public var localLLMEndpoint: String
    public var localLLMModel: String
    public var enableLocalLLMRouter: Bool

    public init(
        schemaVersion: Int = KeyPilotSettings.currentSchemaVersion,
        discoveryMode: HintDiscoveryMode = .organicGridOnly,
        triggerMode: TriggerMode = .rightCommandTapAndOptionSpace,
        hudStyle: HUDStyle = .compactAutoAvoid,
        tapMaxDurationMs: Int = 380,
        holdActivationDelayMs: Int = 115,
        hintAlphabet: String = "FDSAJKLGHWERIOUTYPCVBNMQZ",
        enableHybridVision: Bool = true,
        enableBackgroundPrewarm: Bool = true,
        autoEnableElectronAccessibility: Bool = true,
        teachShortcutsFromSearch: Bool = true,
        highlightMuscleMemoryBadges: Bool = true,
        promoteMuscleMemoryToSingleKey: Bool = true,
        autoLearnGridHotspots: Bool = true,
        autoLearnRepeatedMouseClicks: Bool = false,
        maxVisibleHints: Int = 96,
        scrollSpeed: Double = 1.0,
        localLLMEndpoint: String = "http://127.0.0.1:11434/v1/chat/completions",
        localLLMModel: String = "qwen2.5:3b",
        enableLocalLLMRouter: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.discoveryMode = discoveryMode
        self.triggerMode = triggerMode
        self.hudStyle = hudStyle
        self.tapMaxDurationMs = tapMaxDurationMs
        self.holdActivationDelayMs = holdActivationDelayMs
        self.hintAlphabet = hintAlphabet
        self.enableHybridVision = enableHybridVision
        self.enableBackgroundPrewarm = enableBackgroundPrewarm
        self.autoEnableElectronAccessibility = autoEnableElectronAccessibility
        self.teachShortcutsFromSearch = teachShortcutsFromSearch
        self.highlightMuscleMemoryBadges = highlightMuscleMemoryBadges
        self.promoteMuscleMemoryToSingleKey = promoteMuscleMemoryToSingleKey
        self.autoLearnGridHotspots = autoLearnGridHotspots
        self.autoLearnRepeatedMouseClicks = autoLearnRepeatedMouseClicks
        self.maxVisibleHints = maxVisibleHints
        self.scrollSpeed = scrollSpeed
        self.localLLMEndpoint = localLLMEndpoint
        self.localLLMModel = localLLMModel
        self.enableLocalLLMRouter = enableLocalLLMRouter
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        var decodedTrigger = try c.decodeIfPresent(TriggerMode.self, forKey: .triggerMode) ?? .rightCommandTapAndOptionSpace
        // Seamlessly migrate v0.1.0 default (hold-to-activate) to tap-to-toggle
        if decodedVersion < 2 && decodedTrigger == .rightCommandHoldAndOptionSpace {
            decodedTrigger = .rightCommandTapAndOptionSpace
        }
        // Migrate v1/v2 defaults to v3 pure single-key organic grid growth
        let decodedDiscovery: HintDiscoveryMode
        let decodedMouseLearn: Bool
        if decodedVersion < 3 {
            decodedDiscovery = .organicGridOnly
            decodedMouseLearn = false
        } else {
            decodedDiscovery = try c.decodeIfPresent(HintDiscoveryMode.self, forKey: .discoveryMode) ?? .organicGridOnly
            decodedMouseLearn = try c.decodeIfPresent(Bool.self, forKey: .autoLearnRepeatedMouseClicks) ?? false
        }
        self.schemaVersion = Self.currentSchemaVersion
        self.discoveryMode = decodedDiscovery
        self.triggerMode = decodedTrigger
        self.hudStyle = try c.decodeIfPresent(HUDStyle.self, forKey: .hudStyle) ?? .compactAutoAvoid
        self.tapMaxDurationMs = try c.decodeIfPresent(Int.self, forKey: .tapMaxDurationMs) ?? 380
        self.holdActivationDelayMs = try c.decodeIfPresent(Int.self, forKey: .holdActivationDelayMs) ?? 115
        self.hintAlphabet = try c.decodeIfPresent(String.self, forKey: .hintAlphabet) ?? "FDSAJKLGHWERIOUTYPCVBNMQZ"
        self.enableHybridVision = try c.decodeIfPresent(Bool.self, forKey: .enableHybridVision) ?? true
        self.enableBackgroundPrewarm = try c.decodeIfPresent(Bool.self, forKey: .enableBackgroundPrewarm) ?? true
        self.autoEnableElectronAccessibility = try c.decodeIfPresent(Bool.self, forKey: .autoEnableElectronAccessibility) ?? true
        self.teachShortcutsFromSearch = try c.decodeIfPresent(Bool.self, forKey: .teachShortcutsFromSearch) ?? true
        self.highlightMuscleMemoryBadges = try c.decodeIfPresent(Bool.self, forKey: .highlightMuscleMemoryBadges) ?? true
        self.promoteMuscleMemoryToSingleKey = try c.decodeIfPresent(Bool.self, forKey: .promoteMuscleMemoryToSingleKey) ?? true
        self.autoLearnGridHotspots = try c.decodeIfPresent(Bool.self, forKey: .autoLearnGridHotspots) ?? true
        self.autoLearnRepeatedMouseClicks = decodedMouseLearn
        self.maxVisibleHints = try c.decodeIfPresent(Int.self, forKey: .maxVisibleHints) ?? 96
        self.scrollSpeed = try c.decodeIfPresent(Double.self, forKey: .scrollSpeed) ?? 1.0
        self.localLLMEndpoint = try c.decodeIfPresent(String.self, forKey: .localLLMEndpoint) ?? "http://127.0.0.1:11434/v1/chat/completions"
        self.localLLMModel = try c.decodeIfPresent(String.self, forKey: .localLLMModel) ?? "qwen2.5:3b"
        self.enableLocalLLMRouter = try c.decodeIfPresent(Bool.self, forKey: .enableLocalLLMRouter) ?? false
    }

    public static let `default` = KeyPilotSettings()
}
