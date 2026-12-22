import CoreGraphics
import Foundation

/// Source channel that discovered a UI element.
public enum PerceptionChannel: String, Codable, Sendable, Hashable {
    case accessibility
    case ocr
    case visionIcon
    case menuBar
    case grid

    /// Higher priority wins during fusion when bounding boxes overlap.
    public var fusionPriority: Int {
        switch self {
        case .accessibility: return 100
        case .menuBar: return 90
        case .ocr: return 70
        case .visionIcon: return 50
        case .grid: return 10
        }
    }
}

/// Normalized interactive role across AX, OCR, and Vision channels.
public enum UIElementRole: String, Codable, Sendable, Hashable {
    case button
    case link
    case textField
    case tab
    case menuItem
    case checkbox
    case radioButton
    case slider
    case scrollArea
    case listItem
    case icon
    case textBlock
    case windowControl
    case unknown

    /// Interactive priority used when ranking candidates for short home-row shortcuts.
    public var interactionWeight: Double {
        switch self {
        case .button, .tab, .windowControl: return 1.0
        case .textField, .link, .menuItem: return 0.92
        case .checkbox, .radioButton, .slider: return 0.85
        case .icon, .listItem: return 0.78
        case .scrollArea: return 0.65
        case .textBlock: return 0.50
        case .unknown: return 0.40
        }
    }
}

/// Screen-space rectangle encoded as Codable value type (top-left origin, logical points).
public struct ScreenRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = max(0, width)
        self.height = max(0, height)
    }

    public init(_ rect: CGRect) {
        self.init(x: rect.origin.x, y: rect.origin.y, width: rect.size.width, height: rect.size.height)
    }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    public var center: ScreenPoint {
        ScreenPoint(x: x + width * 0.5, y: y + height * 0.5)
    }

    public var area: Double {
        width * height
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }

    public var isEmpty: Bool {
        width <= 0.5 || height <= 0.5
    }

    public func intersection(_ other: ScreenRect) -> ScreenRect {
        let ix1 = max(minX, other.minX)
        let iy1 = max(minY, other.minY)
        let ix2 = min(maxX, other.maxX)
        let iy2 = min(maxY, other.maxY)
        if ix2 <= ix1 || iy2 <= iy1 {
            return ScreenRect(x: 0, y: 0, width: 0, height: 0)
        }
        return ScreenRect(x: ix1, y: iy1, width: ix2 - ix1, height: iy2 - iy1)
    }

    public func iou(with other: ScreenRect) -> Double {
        let inter = intersection(other).area
        if inter <= 0 { return 0 }
        let union = area + other.area - inter
        guard union > 0 else { return 0 }
        return inter / union
    }

    public func contains(_ point: ScreenPoint) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }

    public func containmentRatio(inside container: ScreenRect) -> Double {
        guard area > 0 else { return 0 }
        return intersection(container).area / area
    }

    public func clamped(to bounds: ScreenRect) -> ScreenRect {
        intersection(bounds)
    }
}

public struct ScreenPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public init(_ point: CGPoint) {
        self.x = point.x
        self.y = point.y
    }

    public var cgPoint: CGPoint {
        CGPoint(x: x, y: y)
    }

    public func distance(to other: ScreenPoint) -> Double {
        hypot(x - other.x, y - other.y)
    }
}

/// Unified representation of an interactive target on screen discovered by any channel.
public struct UIElement: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let channel: PerceptionChannel
    public let role: UIElementRole
    public let frame: ScreenRect
    public let title: String
    public let axIdentifier: String?
    public let axRoleRaw: String?
    public let axSubrole: String?
    public let helpText: String?
    public let isEnabled: Bool
    public let isScrollable: Bool
    public let isSlider: Bool
    public let sliderValue: Double?
    public let sliderMin: Double?
    public let sliderMax: Double?
    public let menuPath: [String]
    public let confidence: Double

    public init(
        id: String = UUID().uuidString,
        channel: PerceptionChannel,
        role: UIElementRole,
        frame: ScreenRect,
        title: String = "",
        axIdentifier: String? = nil,
        axRoleRaw: String? = nil,
        axSubrole: String? = nil,
        helpText: String? = nil,
        isEnabled: Bool = true,
        isScrollable: Bool = false,
        isSlider: Bool = false,
        sliderValue: Double? = nil,
        sliderMin: Double? = nil,
        sliderMax: Double? = nil,
        menuPath: [String] = [],
        confidence: Double = 1.0
    ) {
        self.id = id
        self.channel = channel
        self.role = role
        self.frame = frame
        self.title = title
        self.axIdentifier = axIdentifier
        self.axRoleRaw = axRoleRaw
        self.axSubrole = axSubrole
        self.helpText = helpText
        self.isEnabled = isEnabled
        self.isScrollable = isScrollable
        self.isSlider = isSlider
        self.sliderValue = sliderValue
        self.sliderMin = sliderMin
        self.sliderMax = sliderMax
        self.menuPath = menuPath
        self.confidence = confidence
    }

    /// Best human-readable label for display, search, and muscle memory UI.
    public var displayLabel: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let help = helpText?.trimmingCharacters(in: .whitespacesAndNewlines), !help.isEmpty {
            return help
        }
        if !menuPath.isEmpty {
            return menuPath.joined(separator: " › ")
        }
        if let ident = axIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !ident.isEmpty {
            return ident
        }
        return role.rawValue
    }

    /// Optimal click coordinate in Quartz screen space.
    /// Wide list rows often have interactive text/icons on the left and empty padding in the middle.
    public var preferredClickPoint: ScreenPoint {
        if role == .listItem && frame.width > 200 {
            let x = frame.minX + min(frame.width * 0.35, 96.0)
            return ScreenPoint(x: x, y: frame.center.y)
        }
        return frame.center
    }
}

/// Hint badge allocated to a specific visible UI element.
public struct AssignedHint: Identifiable, Equatable, Sendable {
    public var id: String { "\(code):\(element.id)" }
    public let code: String
    public let element: UIElement
    public let fingerprint: SemanticFingerprint
    /// True if this exact code came from the user's persisted muscle memory.
    public let isFromMuscleMemory: Bool
    /// True if the user explicitly pinned this code in settings.
    public let isPinned: Bool
    /// Number of prior times the user triggered this element.
    public let priorHitCount: Int

    public init(
        code: String,
        element: UIElement,
        fingerprint: SemanticFingerprint,
        isFromMuscleMemory: Bool,
        isPinned: Bool,
        priorHitCount: Int
    ) {
        self.code = code
        self.element = element
        self.fingerprint = fingerprint
        self.isFromMuscleMemory = isFromMuscleMemory
        self.isPinned = isPinned
        self.priorHitCount = priorHitCount
    }
}
