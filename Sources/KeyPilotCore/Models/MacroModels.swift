import Foundation

/// A single deterministic step in a recorded KeyPilot macro workflow.
public enum MacroStep: Codable, Equatable, Hashable, Sendable {
    case clickElement(fingerprint: SemanticFingerprint, fallbackLabel: String, action: ClickActionKind)
    case clickMenu(path: [String])
    case typeText(String)
    case pressKey(keyCode: UInt16, modifiers: [String])
    case waitMs(Int)
    case pickDrop(source: SemanticFingerprint, destination: SemanticFingerprint)
    case windowLayout(WindowSnapPreset)
}

/// A saved cross-step workflow that compresses multiple clicks into a single invocation.
public struct MacroWorkflow: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var triggerPhrase: String
    public var appBundleId: String? // nil = global
    public var steps: [MacroStep]
    public var useCount: Int
    public var createdAt: Date
    public var lastRunAt: Date?

    public init(
        id: String = UUID().uuidString,
        name: String,
        triggerPhrase: String,
        appBundleId: String? = nil,
        steps: [MacroStep],
        useCount: Int = 0,
        createdAt: Date = Date(),
        lastRunAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.triggerPhrase = triggerPhrase
        self.appBundleId = appBundleId
        self.steps = steps
        self.useCount = useCount
        self.createdAt = createdAt
        self.lastRunAt = lastRunAt
    }
}

/// Built-in window snapping & layout actions.
public enum WindowSnapPreset: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case leftHalf
    case rightHalf
    case topHalf
    case bottomHalf
    case leftThird
    case centerThird
    case rightThird
    case leftTwoThirds
    case rightTwoThirds
    case topLeftQuarter
    case topRightQuarter
    case bottomLeftQuarter
    case bottomRightQuarter
    case maximize
    case centerLarge
    case nextDisplay
    case previousDisplay

    public var displayTitle: String {
        switch self {
        case .leftHalf: return "左半屏"
        case .rightHalf: return "右半屏"
        case .topHalf: return "上半屏"
        case .bottomHalf: return "下半屏"
        case .leftThird: return "左三分之一"
        case .centerThird: return "中三分之一"
        case .rightThird: return "右三分之一"
        case .leftTwoThirds: return "左三分之二"
        case .rightTwoThirds: return "右三分之二"
        case .topLeftQuarter: return "左上四分之一"
        case .topRightQuarter: return "右上四分之一"
        case .bottomLeftQuarter: return "左下四分之一"
        case .bottomRightQuarter: return "右下四分之一"
        case .maximize: return "全屏铺满"
        case .centerLarge: return "居中大窗"
        case .nextDisplay: return "移至下一个显示器"
        case .previousDisplay: return "移至上一个显示器"
        }
    }

    public var defaultKeyHint: String {
        switch self {
        case .leftHalf: return "H"
        case .rightHalf: return "L"
        case .topHalf: return "K"
        case .bottomHalf: return "J"
        case .maximize: return "M"
        case .centerLarge: return "C"
        case .leftThird: return "1"
        case .centerThird: return "2"
        case .rightThird: return "3"
        case .leftTwoThirds: return "4"
        case .rightTwoThirds: return "5"
        case .topLeftQuarter: return "U"
        case .topRightQuarter: return "I"
        case .bottomLeftQuarter: return "N"
        case .bottomRightQuarter: return "O"
        case .nextDisplay: return "D"
        case .previousDisplay: return "A"
        }
    }
}
