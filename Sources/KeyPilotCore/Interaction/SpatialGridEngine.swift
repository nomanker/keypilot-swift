import Foundation

/// Recursive 3×3 physical-layout spatial grid (`Q W E / A S D / Z X C`) with `H J K L` pixel nudging.
/// Guarantees 100% reachability to any pixel in any application (games, canvas, remote desktops, empty space).
public struct SpatialGridState: Equatable, Sendable {
    /// Ordered 3×3 grid keys matching physical QWERTY spatial geometry.
    public static let gridKeys: [[String]] = [
        ["Q", "W", "E"],
        ["A", "S", "D"],
        ["Z", "X", "C"]
    ]

    public let rootBounds: ScreenRect
    public private(set) var history: [ScreenRect]
    public private(set) var cursorPoint: ScreenPoint
    public private(set) var depth: Int

    public var activeBounds: ScreenRect {
        history.last ?? rootBounds
    }

    public init(bounds: ScreenRect) {
        self.rootBounds = bounds
        self.history = [bounds]
        self.cursorPoint = bounds.center
        self.depth = 0
    }

    /// Subdivide active bounds into the 3×3 cell corresponding to `key` (Q/W/E/A/S/D/Z/X/C).
    @discardableResult
    public mutating func zoom(key: String) -> Bool {
        let upper = key.uppercased()
        for row in 0..<3 {
            for col in 0..<3 where Self.gridKeys[row][col] == upper {
                let current = activeBounds
                let cellW = max(6.0, current.width / 3.0)
                let cellH = max(6.0, current.height / 3.0)
                let nextRect = ScreenRect(
                    x: current.minX + Double(col) * cellW,
                    y: current.minY + Double(row) * cellH,
                    width: cellW,
                    height: cellH
                )
                history.append(nextRect)
                cursorPoint = nextRect.center
                depth += 1
                return true
            }
        }
        return false
    }

    /// Step back out one zoom level.
    @discardableResult
    public mutating func undoZoom() -> Bool {
        guard history.count > 1 else { return false }
        history.removeLast()
        cursorPoint = activeBounds.center
        depth = max(0, depth - 1)
        return true
    }

    /// Fine cursor nudge (`H` left, `J` down, `K` up, `L` right).
    public mutating func nudge(dx: Double, dy: Double) {
        let nextX = min(rootBounds.maxX, max(rootBounds.minX, cursorPoint.x + dx))
        let nextY = min(rootBounds.maxY, max(rootBounds.minY, cursorPoint.y + dy))
        cursorPoint = ScreenPoint(x: nextX, y: nextY)
    }

    /// Returns all 9 cells of the active rectangle with their key labels for overlay rendering.
    public func cellsForRendering() -> [(key: String, rect: ScreenRect)] {
        let current = activeBounds
        let cellW = current.width / 3.0
        let cellH = current.height / 3.0
        var cells: [(String, ScreenRect)] = []
        cells.reserveCapacity(9)
        for row in 0..<3 {
            for col in 0..<3 {
                let rect = ScreenRect(
                    x: current.minX + Double(col) * cellW,
                    y: current.minY + Double(row) * cellH,
                    width: cellW,
                    height: cellH
                )
                cells.append((Self.gridKeys[row][col], rect))
            }
        }
        return cells
    }
}
