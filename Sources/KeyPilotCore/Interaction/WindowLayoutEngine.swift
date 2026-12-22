import Foundation

/// Pure window tiling & multi-monitor geometry calculator.
public final class WindowLayoutEngine: Sendable {
    public let outerGap: Double

    public init(outerGap: Double = 6.0) {
        self.outerGap = outerGap
    }

    /// Compute target window frame inside `visibleScreen` for the requested snapping preset.
    public func targetFrame(
        for preset: WindowSnapPreset,
        currentWindow: ScreenRect,
        visibleScreen: ScreenRect,
        allScreens: [ScreenRect] = []
    ) -> ScreenRect {
        let g = outerGap
        let usable = ScreenRect(
            x: visibleScreen.minX + g,
            y: visibleScreen.minY + g,
            width: max(120, visibleScreen.width - g * 2),
            height: max(120, visibleScreen.height - g * 2)
        )
        let halfW = (usable.width - g) / 2.0
        let halfH = (usable.height - g) / 2.0
        let thirdW = (usable.width - g * 2) / 3.0

        switch preset {
        case .leftHalf:
            return ScreenRect(x: usable.minX, y: usable.minY, width: halfW, height: usable.height)
        case .rightHalf:
            return ScreenRect(x: usable.minX + halfW + g, y: usable.minY, width: halfW, height: usable.height)
        case .topHalf:
            return ScreenRect(x: usable.minX, y: usable.minY, width: usable.width, height: halfH)
        case .bottomHalf:
            return ScreenRect(x: usable.minX, y: usable.minY + halfH + g, width: usable.width, height: halfH)
        case .leftThird:
            return ScreenRect(x: usable.minX, y: usable.minY, width: thirdW, height: usable.height)
        case .centerThird:
            return ScreenRect(x: usable.minX + thirdW + g, y: usable.minY, width: thirdW, height: usable.height)
        case .rightThird:
            return ScreenRect(x: usable.minX + (thirdW + g) * 2, y: usable.minY, width: thirdW, height: usable.height)
        case .leftTwoThirds:
            return ScreenRect(x: usable.minX, y: usable.minY, width: thirdW * 2 + g, height: usable.height)
        case .rightTwoThirds:
            return ScreenRect(x: usable.minX + thirdW + g, y: usable.minY, width: thirdW * 2 + g, height: usable.height)
        case .topLeftQuarter:
            return ScreenRect(x: usable.minX, y: usable.minY, width: halfW, height: halfH)
        case .topRightQuarter:
            return ScreenRect(x: usable.minX + halfW + g, y: usable.minY, width: halfW, height: halfH)
        case .bottomLeftQuarter:
            return ScreenRect(x: usable.minX, y: usable.minY + halfH + g, width: halfW, height: halfH)
        case .bottomRightQuarter:
            return ScreenRect(x: usable.minX + halfW + g, y: usable.minY + halfH + g, width: halfW, height: halfH)
        case .maximize:
            return usable
        case .centerLarge:
            let w = usable.width * 0.78
            let h = usable.height * 0.82
            return ScreenRect(
                x: usable.minX + (usable.width - w) / 2.0,
                y: usable.minY + (usable.height - h) / 2.0,
                width: w,
                height: h
            )
        case .nextDisplay, .previousDisplay:
            guard allScreens.count > 1 else { return currentWindow }
            let currentIdx = allScreens.firstIndex(where: { $0.contains(currentWindow.center) }) ?? 0
            let delta = preset == .nextDisplay ? 1 : -1
            let nextIdx = (currentIdx + delta + allScreens.count) % allScreens.count
            let dst = allScreens[nextIdx]
            let src = allScreens[currentIdx]
            let relX = src.width > 0 ? (currentWindow.minX - src.minX) / src.width : 0.1
            let relY = src.height > 0 ? (currentWindow.minY - src.minY) / src.height : 0.1
            let relW = src.width > 0 ? min(1.0, currentWindow.width / src.width) : 0.7
            let relH = src.height > 0 ? min(1.0, currentWindow.height / src.height) : 0.8
            return ScreenRect(
                x: dst.minX + relX * dst.width,
                y: dst.minY + relY * dst.height,
                width: max(240, relW * dst.width),
                height: max(180, relH * dst.height)
            )
        }
    }
}
