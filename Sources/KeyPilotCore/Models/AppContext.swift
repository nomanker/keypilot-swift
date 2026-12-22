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
        case .hint: return "标号点击"
        case .search: return "文字搜屏"
        case .grid: return "像素网格"
        case .pickDrop: return "两步抓放"
        case .textCopy: return "选字复制"
        case .scroll: return "平滑滚动"
        case .slider: return "进度微调"
        case .windowManage: return "窗口平铺"
        case .menuCommand: return "菜单与宏"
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
    case rightCommandHoldAndOptionSpace  // Recommended default
    case rightOptionHoldAndOptionSpace
    case optionSpaceToggleOnly

    public var displayTitle: String {
        switch self {
        case .rightCommandHoldAndOptionSpace:
            return "右 ⌘ 按住即用（准模式）+ ⌥Space 切换"
        case .rightOptionHoldAndOptionSpace:
            return "右 ⌥ 按住即用（准模式）+ ⌥Space 切换"
        case .optionSpaceToggleOnly:
            return "仅 ⌥Space 呼出 / Esc 退出"
        }
    }
}

/// Complete user-configurable settings persisted to disk.
public struct KeyPilotSettings: Codable, Equatable, Sendable {
    public var triggerMode: TriggerMode
    /// Delay in ms before a held Right-Command becomes Quasimode (taps shorter than this pass through normally).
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
    /// Maximum hints drawn at once to avoid visual clutter (muscle-memory bindings always kept).
    public var maxVisibleHints: Int
    /// Smooth scroll step speed multiplier.
    public var scrollSpeed: Double
    /// Optional local OpenAI-compatible LLM endpoint for natural-language macro routing (e.g. Ollama).
    public var localLLMEndpoint: String
    public var localLLMModel: String
    public var enableLocalLLMRouter: Bool

    public init(
        triggerMode: TriggerMode = .rightCommandHoldAndOptionSpace,
        holdActivationDelayMs: Int = 115,
        hintAlphabet: String = "FDSAJKLGHWEIOURTCVBNM",
        enableHybridVision: Bool = true,
        enableBackgroundPrewarm: Bool = true,
        autoEnableElectronAccessibility: Bool = true,
        teachShortcutsFromSearch: Bool = true,
        highlightMuscleMemoryBadges: Bool = true,
        maxVisibleHints: Int = 96,
        scrollSpeed: Double = 1.0,
        localLLMEndpoint: String = "http://127.0.0.1:11434/v1/chat/completions",
        localLLMModel: String = "qwen2.5:3b",
        enableLocalLLMRouter: Bool = false
    ) {
        self.triggerMode = triggerMode
        self.holdActivationDelayMs = holdActivationDelayMs
        self.hintAlphabet = hintAlphabet
        self.enableHybridVision = enableHybridVision
        self.enableBackgroundPrewarm = enableBackgroundPrewarm
        self.autoEnableElectronAccessibility = autoEnableElectronAccessibility
        self.teachShortcutsFromSearch = teachShortcutsFromSearch
        self.highlightMuscleMemoryBadges = highlightMuscleMemoryBadges
        self.maxVisibleHints = maxVisibleHints
        self.scrollSpeed = scrollSpeed
        self.localLLMEndpoint = localLLMEndpoint
        self.localLLMModel = localLLMModel
        self.enableLocalLLMRouter = enableLocalLLMRouter
    }

    public static let `default` = KeyPilotSettings()
}
