import AppKit
import CoreGraphics
import Foundation
import KeyPilotCore

/// High-FPS transparent Quartz canvas rendering KeyPilot's badges, golden muscle-memory indicators,
/// Spotlight-style search HUD, 3×3 spatial grid, Pick & Drop tether, OCR blocks, and mode pill.
final class OverlayCanvasView: NSView {
    private let hudAdvisor = HUDLayoutAdvisor()

    var renderState = OverlayRenderState() {
        didSet {
            needsDisplay = true
        }
    }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let state = renderState
        guard state.isVisible else { return }

        switch state.mode {
        case .idle:
            break
        case .hint:
            drawHints(ctx: ctx, state: state)
            drawModeHUD(ctx: ctx, state: state)
        case .pickDrop:
            drawHints(ctx: ctx, state: state)
            drawPickDropVisual(ctx: ctx, state: state)
            drawModeHUD(ctx: ctx, state: state)
        case .search, .menuCommand:
            drawHints(ctx: ctx, state: state, dimmed: true)
            drawSearchPalette(ctx: ctx, state: state)
        case .grid:
            drawHints(ctx: ctx, state: state, dimmed: true)
            drawSpatialGrid(ctx: ctx, state: state)
            drawModeHUD(ctx: ctx, state: state)
        case .textCopy:
            drawTextBlocks(ctx: ctx, state: state)
            drawModeHUD(ctx: ctx, state: state)
        case .scroll:
            drawScrollTarget(ctx: ctx, state: state)
            drawModeHUD(ctx: ctx, state: state)
        case .slider:
            drawSliderHUD(ctx: ctx, state: state)
            drawModeHUD(ctx: ctx, state: state)
        case .windowManage:
            drawWindowCheatHUD(ctx: ctx, state: state)
        }

        if state.showHelpOverlay {
            drawHelpOverlay(ctx: ctx, state: state)
        }

        if let toast = state.toastMessage, !toast.isEmpty {
            drawToast(ctx: ctx, message: toast, state: state)
        }
    }

    // MARK: - Hint Badges (Golden Amber for Muscle Memory, Cyan-Slate for Fresh)

    private func drawHints(ctx: CGContext, state: OverlayRenderState, dimmed: Bool = false) {
        let overlayFrame = state.overlayQuartzFrame
        let alphaScale: CGFloat = dimmed ? 0.32 : 1.0
        let font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .bold)

        for hint in state.hints {
            let elemRect = ScreenCoordinateConverter.quartzRectToLocalView(
                hint.element.frame,
                inOverlayQuartzFrame: overlayFrame
            )
            let isMemory = hint.isFromMuscleMemory && state.highlightMuscleMemory
            let displayCode = isMemory && hint.isPinned ? "★\(hint.code)" : hint.code

            let textSize = (displayCode as NSString).size(withAttributes: [.font: font])
            let padX: CGFloat = 6.5
            let padY: CGFloat = 2.5
            let badgeW = max(22.0, textSize.width + padX * 2)
            let badgeH = max(19.0, textSize.height + padY * 2)

            // Anchor near top-left of element (clamped inside view bounds)
            var bx = elemRect.minX - 2
            var by = elemRect.maxY - badgeH + 2
            bx = max(4, min(bounds.width - badgeW - 4, bx))
            by = max(4, min(bounds.height - badgeH - 4, by))
            let badgeRect = CGRect(x: bx, y: by, width: badgeW, height: badgeH)

            // Subtle target highlight outline when narrowing prefix
            if !state.typedPrefix.isEmpty && !dimmed {
                ctx.saveGState()
                let outlineColor = isMemory
                    ? NSColor(calibratedRed: 0.96, green: 0.65, blue: 0.14, alpha: 0.55)
                    : NSColor(calibratedRed: 0.22, green: 0.74, blue: 0.97, alpha: 0.45)
                ctx.setStrokeColor(outlineColor.cgColor)
                ctx.setLineWidth(1.5)
                ctx.addPath(CGPath(roundedRect: elemRect, cornerWidth: 5, cornerHeight: 5, transform: nil))
                ctx.strokePath()
                ctx.restoreGState()
            }

            // Badge pill background + border
            let bgColor: NSColor
            let borderColor: NSColor
            let textColor: NSColor

            if isMemory {
                // Distinct golden-amber muscle-memory badge
                bgColor = NSColor(calibratedRed: 0.18, green: 0.13, blue: 0.04, alpha: 0.94 * alphaScale)
                borderColor = NSColor(calibratedRed: 0.98, green: 0.75, blue: 0.20, alpha: 0.95 * alphaScale)
                textColor = NSColor(calibratedRed: 1.0, green: 0.87, blue: 0.42, alpha: alphaScale)
            } else {
                bgColor = NSColor(calibratedRed: 0.07, green: 0.11, blue: 0.17, alpha: 0.92 * alphaScale)
                borderColor = NSColor(calibratedRed: 0.25, green: 0.75, blue: 0.98, alpha: 0.85 * alphaScale)
                textColor = NSColor(calibratedWhite: 0.97, alpha: alphaScale)
            }

            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -2),
                blur: isMemory ? 6 : 4,
                color: NSColor.black.withAlphaComponent(0.45 * alphaScale).cgColor
            )
            let path = CGPath(roundedRect: badgeRect, cornerWidth: 5.5, cornerHeight: 5.5, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(bgColor.cgColor)
            ctx.fillPath()
            ctx.restoreGState()

            ctx.saveGState()
            ctx.addPath(path)
            ctx.setStrokeColor(borderColor.cgColor)
            ctx.setLineWidth(isMemory ? 1.5 : 1.1)
            ctx.strokePath()
            ctx.restoreGState()

            // Draw code with typed prefix dimmed for instant feedback
            let attrStr = NSMutableAttributedString(
                string: displayCode,
                attributes: [.font: font, .foregroundColor: textColor]
            )
            if !state.typedPrefix.isEmpty {
                let prefixOffset = displayCode.hasPrefix("★") ? 1 : 0
                let len = min(state.typedPrefix.count, max(0, displayCode.count - prefixOffset))
                if len > 0 {
                    attrStr.addAttribute(
                        .foregroundColor,
                        value: NSColor.white.withAlphaComponent(0.35 * alphaScale),
                        range: NSRange(location: prefixOffset, length: len)
                    )
                }
            }

            let drawPoint = CGPoint(
                x: badgeRect.minX + (badgeRect.width - textSize.width) * 0.5,
                y: badgeRect.minY + (badgeRect.height - textSize.height) * 0.5
            )
            attrStr.draw(at: drawPoint)
        }
    }

    // MARK: - Spatial 3×3 Grid Overlay

    private func drawSpatialGrid(ctx: CGContext, state: OverlayRenderState) {
        guard let grid = state.gridState else { return }
        let overlayFrame = state.overlayQuartzFrame
        let activeLocal = ScreenCoordinateConverter.quartzRectToLocalView(grid.activeBounds, inOverlayQuartzFrame: overlayFrame)

        // Dim exterior subtly
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.18).cgColor)
        ctx.fill(bounds)
        ctx.clear(activeLocal)
        ctx.restoreGState()

        let cells = grid.cellsForRendering()
        let keyFont = NSFont.monospacedSystemFont(ofSize: max(12, min(28, activeLocal.height / 9.0)), weight: .bold)

        for (key, rect) in cells {
            let local = ScreenCoordinateConverter.quartzRectToLocalView(rect, inOverlayQuartzFrame: overlayFrame)
            ctx.saveGState()
            ctx.setFillColor(NSColor(calibratedRed: 0.06, green: 0.25, blue: 0.22, alpha: 0.20).cgColor)
            ctx.fill(local)
            ctx.setStrokeColor(NSColor(calibratedRed: 0.20, green: 0.85, blue: 0.65, alpha: 0.78).cgColor)
            ctx.setLineWidth(1.2)
            ctx.stroke(local)
            ctx.restoreGState()

            let attr: [NSAttributedString.Key: Any] = [
                .font: keyFont,
                .foregroundColor: NSColor(calibratedRed: 0.75, green: 1.0, blue: 0.88, alpha: 0.95)
            ]
            let sz = (key as NSString).size(withAttributes: attr)
            (key as NSString).draw(
                at: CGPoint(x: local.midX - sz.width * 0.5, y: local.midY - sz.height * 0.5),
                withAttributes: attr
            )
        }

        // Crisp target crosshair at grid.cursorPoint
        let pt = ScreenCoordinateConverter.quartzPointToLocalView(grid.cursorPoint, inOverlayQuartzFrame: overlayFrame)
        ctx.saveGState()
        ctx.setStrokeColor(NSColor(calibratedRed: 1.0, green: 0.82, blue: 0.25, alpha: 0.95).cgColor)
        ctx.setLineWidth(2.0)
        ctx.move(to: CGPoint(x: pt.x - 12, y: pt.y))
        ctx.addLine(to: CGPoint(x: pt.x + 12, y: pt.y))
        ctx.move(to: CGPoint(x: pt.x, y: pt.y - 12))
        ctx.addLine(to: CGPoint(x: pt.x, y: pt.y + 12))
        ctx.strokePath()
        ctx.restoreGState()

        // Glowing cyan anchor dot & dashed preview line when selecting text range (`V` -> move -> `V`)
        if let startQuartz = state.gridSelectStartPoint {
            let startLocal = ScreenCoordinateConverter.quartzPointToLocalView(startQuartz, inOverlayQuartzFrame: overlayFrame)
            ctx.saveGState()
            ctx.setStrokeColor(NSColor(calibratedRed: 0.22, green: 0.84, blue: 1.0, alpha: 0.78).cgColor)
            ctx.setLineWidth(1.6)
            ctx.setLineDash(phase: 0, lengths: [5, 4])
            ctx.move(to: startLocal)
            ctx.addLine(to: pt)
            ctx.strokePath()
            ctx.restoreGState()

            ctx.saveGState()
            let dot = CGRect(x: startLocal.x - 7, y: startLocal.y - 7, width: 14, height: 14)
            ctx.setFillColor(NSColor(calibratedRed: 0.20, green: 0.84, blue: 1.0, alpha: 0.92).cgColor)
            ctx.fillEllipse(in: dot)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.6)
            ctx.strokeEllipse(in: dot)
            ctx.restoreGState()
        }
    }

    // MARK: - Pick & Drop Visual Tether

    private func drawPickDropVisual(ctx: CGContext, state: OverlayRenderState) {
        guard case .awaitingDestination(let source, let label) = state.pickDropPhase else { return }
        let pt = ScreenCoordinateConverter.quartzPointToLocalView(source, inOverlayQuartzFrame: state.overlayQuartzFrame)

        ctx.saveGState()
        let ring = CGRect(x: pt.x - 14, y: pt.y - 14, width: 28, height: 28)
        ctx.setFillColor(NSColor(calibratedRed: 0.98, green: 0.72, blue: 0.18, alpha: 0.28).cgColor)
        ctx.fillEllipse(in: ring)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.98, green: 0.75, blue: 0.20, alpha: 0.95).cgColor)
        ctx.setLineWidth(2.4)
        ctx.strokeEllipse(in: ring)
        ctx.restoreGState()

        let tag = "已抓取起点: \(label.isEmpty ? "目标" : label) → 敲终点标号放下"
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let attr: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let sz = (tag as NSString).size(withAttributes: attr)
        let pill = CGRect(x: pt.x - sz.width * 0.5 - 10, y: pt.y + 20, width: sz.width + 20, height: sz.height + 10)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 8, cornerHeight: 8, transform: nil))
        ctx.setFillColor(NSColor(calibratedRed: 0.14, green: 0.10, blue: 0.03, alpha: 0.92).cgColor)
        ctx.fillPath()
        ctx.restoreGState()
        (tag as NSString).draw(at: CGPoint(x: pill.minX + 10, y: pill.minY + 5), withAttributes: attr)
    }

    // MARK: - OCR Text Blocks

    private func drawTextBlocks(ctx: CGContext, state: OverlayRenderState) {
        let overlayFrame = state.overlayQuartzFrame
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)

        for block in state.textBlocks {
            let local = ScreenCoordinateConverter.quartzRectToLocalView(block.frame, inOverlayQuartzFrame: overlayFrame)
            let isStart = (state.textCopyStartBlock?.id == block.id)

            ctx.saveGState()
            let fill = isStart
                ? NSColor(calibratedRed: 0.96, green: 0.65, blue: 0.14, alpha: 0.22)
                : NSColor(calibratedRed: 0.55, green: 0.36, blue: 0.96, alpha: 0.14)
            let stroke = isStart
                ? NSColor(calibratedRed: 0.98, green: 0.75, blue: 0.20, alpha: 0.95)
                : NSColor(calibratedRed: 0.68, green: 0.52, blue: 0.98, alpha: 0.85)
            ctx.setFillColor(fill.cgColor)
            ctx.fill(local)
            ctx.setStrokeColor(stroke.cgColor)
            ctx.setLineWidth(isStart ? 2.0 : 1.2)
            ctx.stroke(local)
            ctx.restoreGState()

            let sz = (block.code as NSString).size(withAttributes: [.font: font])
            let badge = CGRect(x: local.minX, y: local.maxY - sz.height - 6, width: max(22, sz.width + 10), height: sz.height + 6)
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: badge, cornerWidth: 5, cornerHeight: 5, transform: nil))
            ctx.setFillColor(NSColor(calibratedRed: 0.17, green: 0.09, blue: 0.32, alpha: 0.94).cgColor)
            ctx.fillPath()
            ctx.restoreGState()

            (block.code as NSString).draw(
                at: CGPoint(x: badge.minX + (badge.width - sz.width) * 0.5, y: badge.minY + 3),
                withAttributes: [.font: font, .foregroundColor: NSColor.white]
            )
        }
    }

    // MARK: - Scroll Area Highlight

    private func drawScrollTarget(ctx: CGContext, state: OverlayRenderState) {
        guard let area = state.activeScrollArea else { return }
        let local = ScreenCoordinateConverter.quartzRectToLocalView(area.frame, inOverlayQuartzFrame: state.overlayQuartzFrame)
        ctx.saveGState()
        let path = CGPath(roundedRect: local.insetBy(dx: 2, dy: 2), cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.20, green: 0.82, blue: 0.96, alpha: 0.90).cgColor)
        ctx.setLineWidth(3.0)
        ctx.strokePath()
        ctx.restoreGState()

        // Crisp compact label in top-right corner of the active scroll zone
        let name = area.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "滚动区" : area.title
        let label = "↕ \(name) (\(state.scrollAreaIndex + 1)/\(max(1, state.scrollAreaCount))) · ↑↓/JK · Space 翻页 · Tab 切区"
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
        let attr: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(calibratedRed: 0.82, green: 0.96, blue: 1.0, alpha: 1.0)
        ]
        let sz = (label as NSString).size(withAttributes: attr)
        let pillW = min(local.width - 16, sz.width + 18)
        let pillRect = CGRect(
            x: max(local.minX + 8, local.maxX - pillW - 10),
            y: max(local.minY + 8, local.maxY - 32),
            width: pillW,
            height: 22
        )
        ctx.saveGState()
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.addPath(pillPath)
        ctx.setFillColor(NSColor(calibratedRed: 0.04, green: 0.14, blue: 0.20, alpha: 0.88).cgColor)
        ctx.fillPath()
        ctx.addPath(pillPath)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.20, green: 0.82, blue: 0.96, alpha: 0.72).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()
        (label as NSString).draw(
            at: CGPoint(x: pillRect.minX + 9, y: pillRect.minY + (pillRect.height - sz.height) * 0.5),
            withAttributes: attr
        )
    }

    // MARK: - Slider Precision HUD

    private func drawSliderHUD(ctx: CGContext, state: OverlayRenderState) {
        guard let slider = state.activeSlider else { return }
        let local = ScreenCoordinateConverter.quartzRectToLocalView(slider.element.frame, inOverlayQuartzFrame: state.overlayQuartzFrame)
        let knob = ScreenCoordinateConverter.quartzPointToLocalView(slider.targetScreenPoint, inOverlayQuartzFrame: state.overlayQuartzFrame)

        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: local.insetBy(dx: -4, dy: -4), cornerWidth: 8, cornerHeight: 8, transform: nil))
        ctx.setStrokeColor(NSColor(calibratedRed: 0.98, green: 0.75, blue: 0.20, alpha: 0.95).cgColor)
        ctx.setLineWidth(2.4)
        ctx.strokePath()
        ctx.setFillColor(NSColor(calibratedRed: 0.98, green: 0.75, blue: 0.20, alpha: 0.95).cgColor)
        ctx.fillEllipse(in: CGRect(x: knob.x - 6, y: knob.y - 6, width: 12, height: 12))
        ctx.restoreGState()
    }

    // MARK: - Spotlight-Style Search & Menu Command Palette

    private func drawSearchPalette(ctx: CGContext, state: OverlayRenderState) {
        let anchorScreen = activeDisplayLocalBounds(state: state)
        let panelW: CGFloat = min(560, anchorScreen.width - 60)
        let rowH: CGFloat = 38
        let rows = min(8, state.searchMatches.count)
        let panelH: CGFloat = 62 + CGFloat(rows) * rowH + (rows == 0 ? 36 : 12)
        let panelRect = CGRect(
            x: anchorScreen.midX - panelW * 0.5,
            y: anchorScreen.maxY - 140 - panelH,
            width: panelW,
            height: panelH
        )

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 32, color: NSColor.black.withAlphaComponent(0.55).cgColor)
        let bgPath = CGPath(roundedRect: panelRect, cornerWidth: 14, cornerHeight: 14, transform: nil)
        ctx.addPath(bgPath)
        ctx.setFillColor(NSColor(calibratedRed: 0.08, green: 0.10, blue: 0.15, alpha: 0.96).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(bgPath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
        ctx.setLineWidth(1.2)
        ctx.strokePath()
        ctx.restoreGState()

        // Search prompt header
        let icon = state.mode == .menuCommand ? "⌘ 菜单/宏:" : "🔍 搜屏点击:"
        let queryText = state.searchQuery.isEmpty ? "输入中文、拼音首字母 (如 fs) 或英文…" : state.searchQuery
        let queryColor = state.searchQuery.isEmpty ? NSColor.white.withAlphaComponent(0.45) : NSColor.white
        let titleFont = NSFont.systemFont(ofSize: 16, weight: .semibold)
        let prefixAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .bold),
            .foregroundColor: NSColor(calibratedRed: 0.35, green: 0.80, blue: 1.0, alpha: 1.0)
        ]
        (icon as NSString).draw(at: CGPoint(x: panelRect.minX + 18, y: panelRect.maxY - 38), withAttributes: prefixAttr)
        (queryText as NSString).draw(
            at: CGPoint(x: panelRect.minX + 118, y: panelRect.maxY - 40),
            withAttributes: [.font: titleFont, .foregroundColor: queryColor]
        )

        // Divider
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.10).cgColor)
        ctx.move(to: CGPoint(x: panelRect.minX + 14, y: panelRect.maxY - 54))
        ctx.addLine(to: CGPoint(x: panelRect.maxX - 14, y: panelRect.maxY - 54))
        ctx.strokePath()
        ctx.restoreGState()

        if rows == 0 {
            let emptyMsg = "无直接匹配 · 按 Enter 可尝试本地模型路由，或 Esc 返回"
            (emptyMsg as NSString).draw(
                at: CGPoint(x: panelRect.minX + 18, y: panelRect.minY + 14),
                withAttributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: NSColor.white.withAlphaComponent(0.55)]
            )
            return
        }

        for (i, match) in state.searchMatches.prefix(rows).enumerated() {
            let rowY = panelRect.maxY - 58 - CGFloat(i + 1) * rowH
            let rowRect = CGRect(x: panelRect.minX + 10, y: rowY + 2, width: panelW - 20, height: rowH - 4)
            if i == state.selectedSearchIndex {
                ctx.saveGState()
                ctx.addPath(CGPath(roundedRect: rowRect, cornerWidth: 8, cornerHeight: 8, transform: nil))
                ctx.setFillColor(NSColor(calibratedRed: 0.16, green: 0.38, blue: 0.62, alpha: 0.55).cgColor)
                ctx.fillPath()
                ctx.restoreGState()
            }

            (match.title as NSString).draw(
                at: CGPoint(x: rowRect.minX + 12, y: rowRect.midY - 3),
                withAttributes: [.font: NSFont.systemFont(ofSize: 13.5, weight: .medium), .foregroundColor: NSColor.white]
            )
            (match.subtitle as NSString).draw(
                at: CGPoint(x: rowRect.minX + 12, y: rowRect.minY + 3),
                withAttributes: [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: NSColor.white.withAlphaComponent(0.52)]
            )

            if let badge = match.shortcutBadge {
                let bFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .bold)
                let bSize = (badge as NSString).size(withAttributes: [.font: bFont])
                let bRect = CGRect(x: rowRect.maxX - bSize.width - 24, y: rowRect.midY - 10, width: bSize.width + 14, height: 20)
                ctx.saveGState()
                ctx.addPath(CGPath(roundedRect: bRect, cornerWidth: 5, cornerHeight: 5, transform: nil))
                ctx.setFillColor(NSColor(calibratedRed: 0.98, green: 0.75, blue: 0.20, alpha: 0.20).cgColor)
                ctx.fillPath()
                ctx.restoreGState()
                (badge as NSString).draw(
                    at: CGPoint(x: bRect.minX + 7, y: bRect.minY + 3),
                    withAttributes: [.font: bFont, .foregroundColor: NSColor(calibratedRed: 1.0, green: 0.86, blue: 0.40, alpha: 1.0)]
                )
            }
        }
    }

    // MARK: - Window Tiling Quick HUD

    private func drawWindowCheatHUD(ctx: CGContext, state: OverlayRenderState) {
        let anchor = activeDisplayLocalBounds(state: state)
        let w: CGFloat = 460
        let h: CGFloat = 152
        let rect = CGRect(x: anchor.midX - w * 0.5, y: anchor.midY - h * 0.5, width: w, height: h)

        ctx.saveGState()
        let path = CGPath(roundedRect: rect, cornerWidth: 14, cornerHeight: 14, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.16, alpha: 0.95).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.30, green: 0.78, blue: 0.98, alpha: 0.6).cgColor)
        ctx.setLineWidth(1.4)
        ctx.strokePath()
        ctx.restoreGState()

        let lines = [
            "◧ 窗口平铺与多屏控制（按单键立即执行）",
            "H 左半屏   L 右半屏   K 上半屏   J 下半屏   M 铺满   C 居中",
            "1/2/3 三分屏   4/5 三分之二   U/I/N/O 四角   D/A 跨显示器",
            "Tab 切换同应用窗口   Esc 返回"
        ]
        for (idx, line) in lines.enumerated() {
            let font = idx == 0 ? NSFont.systemFont(ofSize: 14, weight: .bold) : NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
            let color = idx == 0 ? NSColor(calibratedRed: 0.45, green: 0.85, blue: 1.0, alpha: 1.0) : NSColor.white.withAlphaComponent(0.9)
            (line as NSString).draw(
                at: CGPoint(x: rect.minX + 20, y: rect.maxY - 34 - CGFloat(idx) * 29),
                withAttributes: [.font: font, .foregroundColor: color]
            )
        }
    }

    // MARK: - Smart Non-Occluding Status Pill & Optional On-Demand Help

    private func drawModeHUD(ctx: CGContext, state: OverlayRenderState) {
        guard state.hudStyle != .hidden else { return }

        let screenQuartz = activeDisplayQuartzBounds(state: state)
        let occupied = occupiedQuartzRects(state: state)

        if state.hudStyle == .compactAutoAvoid {
            var label = "⌘ \(state.mode.displayName)"
            if !state.typedPrefix.isEmpty {
                label += " · \(state.typedPrefix)"
            }
            if state.isFrozenForDebug {
                label += " · 📌冻结"
            }
            if state.isRecordingMacro {
                label += " · ●\(state.recordedStepCount)步"
            }
            switch state.mode {
            case .hint:
                if state.discoveryMode == .organicGridOnly {
                    label = "⌘ 单键(\(state.hints.count)) · Space全屏网格 · ?"
                } else {
                    label += " · ?"
                }
            case .grid:
                label = "⌘ 全屏网格 · QWE/ASD/ZXC · Space记住 · ⇧Space临时 · V划选"
            case .pickDrop:
                label += " · 选起终点"
            case .textCopy:
                if state.isScanningFullText {
                    label = "⌘ 复制 · 识别正文中…"
                } else {
                    label = "⌘ \(state.textCopyLineByLine ? "逐行复制" : "段落复制") · Tab切换 · ⇧区间"
                }
            case .scroll:
                label += " · JKHL · Space翻页 (\(state.scrollAreaIndex + 1)/\(max(1, state.scrollAreaCount)))"
            case .slider:
                let pct = Int(((state.activeSlider?.normalizedValue ?? 0) * 100).rounded())
                label += " · \(pct)%"
            default:
                label += " · ?"
            }

            let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
            let attr: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.white.withAlphaComponent(0.92)
            ]
            let textSize = (label as NSString).size(withAttributes: attr)
            let pillW = Double(textSize.width) + 20.0
            let pillH = 24.0

            let quartzRect = hudAdvisor.bestNonOccludingRect(
                size: (width: pillW, height: pillH),
                in: screenQuartz,
                avoiding: occupied
            )
            let pillRect = ScreenCoordinateConverter.quartzRectToLocalView(
                quartzRect,
                inOverlayQuartzFrame: state.overlayQuartzFrame
            )

            ctx.saveGState()
            let path = CGPath(roundedRect: pillRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.14, alpha: 0.78).cgColor)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
            ctx.setLineWidth(0.9)
            ctx.strokePath()
            ctx.restoreGState()

            (label as NSString).draw(
                at: CGPoint(
                    x: pillRect.minX + 10,
                    y: pillRect.minY + (pillRect.height - textSize.height) * 0.5
                ),
                withAttributes: attr
            )
            return
        }

        // `.detailed`: compact top-center banner right below menu bar (never covers bottom input boxes/Dock)
        let anchor = activeDisplayLocalBounds(state: state)
        let appTitle = state.appContext?.appName ?? "macOS"
        let recTag = state.isRecordingMacro ? "  ● 录制宏(\(state.recordedStepCount)步)" : ""

        let modeHint: String
        switch state.mode {
        case .hint:
            modeHint = state.discoveryMode == .organicGridOnly
                ? "金标=单键热区  Space/;全屏网格生长  ↑↓←→滚动  .复制  [窗口  \\菜单  ?帮助"
                : "金标=肌肉记忆  /搜屏  ;网格  ,抓放  .复制  [窗口  ]滚动  =滑块  \\菜单  ?帮助"
        case .grid:
            modeHint = "QWE/ASD/ZXC 缩放  HJKL 微调  V 划选复制  F 全屏联合  Tab 切屏  Space 记住  ⇧Space 临时"
        case .pickDrop:
            modeHint = "第一步敲起点标号 → 第二步敲终点标号自动拖拽"
        case .textCopy:
            modeHint = state.isScanningFullText
                ? "⏳ 正在识别全屏文字…"
                : "Tab 切换段落/逐行  敲标号复制  Shift+标号 选范围起点再选终点"
        case .scroll:
            modeHint = "↑↓←→/JKHL 平滑滚动  Space/⇧Space 半页翻屏  D/U 大幅翻页  Tab 切换滚动区 (\(state.scrollAreaIndex + 1)/\(max(1, state.scrollAreaCount)))"
        case .slider:
            let pct = Int(((state.activeSlider?.normalizedValue ?? 0) * 100).rounded())
            modeHint = "滑块 \(pct)% · H/L ±5% · Shift±1% · 0-9 直跳 · Tab 切滑块"
        default:
            modeHint = ""
        }

        let topLine = "KeyPilot · \(state.mode.displayName) · \(appTitle) · \(String(format: "%.0fms", state.latencyMs)) (\(state.channelSummary))\(recTag)"
        let topFont = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        let subFont = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        let w1 = (topLine as NSString).size(withAttributes: [.font: topFont]).width
        let w2 = (modeHint as NSString).size(withAttributes: [.font: subFont]).width
        let pillW = min(anchor.width - 40, max(w1, w2) + 28)
        let pillH: CGFloat = modeHint.isEmpty ? 30 : 44
        let pillRect = CGRect(x: anchor.midX - pillW * 0.5, y: anchor.maxY - 38 - pillH, width: pillW, height: pillH)

        ctx.saveGState()
        let path = CGPath(roundedRect: pillRect, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.14, alpha: 0.86).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()

        (topLine as NSString).draw(
            at: CGPoint(x: pillRect.minX + 14, y: pillRect.maxY - 19),
            withAttributes: [.font: topFont, .foregroundColor: NSColor.white]
        )
        if !modeHint.isEmpty {
            (modeHint as NSString).draw(
                at: CGPoint(x: pillRect.minX + 14, y: pillRect.minY + 7),
                withAttributes: [.font: subFont, .foregroundColor: NSColor(calibratedRed: 0.72, green: 0.86, blue: 0.98, alpha: 0.88)]
            )
        }
    }

    private func drawHelpOverlay(ctx: CGContext, state: OverlayRenderState) {
        let anchor = activeDisplayLocalBounds(state: state)
        let w: CGFloat = 460
        let h: CGFloat = 216
        let rect = CGRect(x: anchor.midX - w * 0.5, y: anchor.midY - h * 0.5, width: w, height: h)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 24, color: NSColor.black.withAlphaComponent(0.55).cgColor)
        let path = CGPath(roundedRect: rect, cornerWidth: 14, cornerHeight: 14, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(NSColor(calibratedRed: 0.07, green: 0.10, blue: 0.15, alpha: 0.95).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.98, green: 0.75, blue: 0.20, alpha: 0.55).cgColor)
        ctx.setLineWidth(1.3)
        ctx.strokePath()
        ctx.restoreGState()

        let lines = [
            "⌘ KeyPilot 快捷键速查（按 ? 或 Esc 关闭）",
            "Space / ;  全屏网格生长单键（QWE/ASD/ZXC · Space记住 · ⇧Space临时）",
            "单个按键   点击已生长热区（金标 · 窗口内按窗口锚定 · 窗口外全屏通用）",
            "网格内 V   定起点 → 移到终点再按 V 原生拖选并 ⌘C 复制",
            ". 复制     段落/逐行复制（Tab切换 · Shift+起点→终点复制区间）",
            "↑↓←→ / ]  平滑滚动（Space/⇧Space 翻页 · Tab 切主区/侧栏）",
            ", 抓放     先后敲起点/终点标号拖拽   |   = 滑块微调",
            "[ 窗口     H/L/K/J 半屏 · M 铺满 · D/A 跨屏   |   \\ 菜单与宏"
        ]
        for (idx, line) in lines.enumerated() {
            let font = idx == 0 ? NSFont.systemFont(ofSize: 13.5, weight: .bold) : NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
            let color = idx == 0 ? NSColor(calibratedRed: 1.0, green: 0.86, blue: 0.40, alpha: 1.0) : NSColor.white.withAlphaComponent(0.92)
            (line as NSString).draw(
                at: CGPoint(x: rect.minX + 18, y: rect.maxY - 30 - CGFloat(idx) * 24),
                withAttributes: [.font: font, .foregroundColor: color]
            )
        }
    }

    // MARK: - Learning & Confirmation Toast (Top-Corner Non-Occluding)

    private func drawToast(ctx: CGContext, message: String, state: OverlayRenderState) {
        let font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        let attr: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(calibratedRed: 1.0, green: 0.92, blue: 0.62, alpha: 1.0)
        ]
        let sz = (message as NSString).size(withAttributes: attr)
        let toastW = Double(sz.width) + 28.0
        let toastH = Double(sz.height) + 12.0

        let screenQuartz = activeDisplayQuartzBounds(state: state)
        let toastQuartz = hudAdvisor.bestNonOccludingRect(
            size: (width: toastW, height: toastH),
            in: screenQuartz,
            avoiding: occupiedQuartzRects(state: state),
            marginX: 16.0,
            topMenuBarInset: 42.0,
            bottomInset: 16.0
        )
        let rect = ScreenCoordinateConverter.quartzRectToLocalView(
            toastQuartz,
            inOverlayQuartzFrame: state.overlayQuartzFrame
        )

        ctx.saveGState()
        let path = CGPath(roundedRect: rect, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(NSColor(calibratedRed: 0.11, green: 0.09, blue: 0.04, alpha: 0.90).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.98, green: 0.75, blue: 0.20, alpha: 0.78).cgColor)
        ctx.setLineWidth(1.2)
        ctx.strokePath()
        ctx.restoreGState()

        (message as NSString).draw(
            at: CGPoint(x: rect.minX + 14, y: rect.minY + (rect.height - sz.height) * 0.5),
            withAttributes: attr
        )
    }

    private func activeDisplayQuartzBounds(state: OverlayRenderState) -> ScreenRect {
        if let screen = state.appContext?.screenFrame, !screen.isEmpty {
            return screen
        }
        return state.overlayQuartzFrame
    }

    private func occupiedQuartzRects(state: OverlayRenderState) -> [ScreenRect] {
        var rects = state.hints.map(\.element.frame)
        rects.append(contentsOf: state.textBlocks.map(\.frame))
        return rects
    }

    private func activeDisplayLocalBounds(state: OverlayRenderState) -> CGRect {
        if let screen = state.appContext?.screenFrame, !screen.isEmpty {
            return ScreenCoordinateConverter.quartzRectToLocalView(screen, inOverlayQuartzFrame: state.overlayQuartzFrame)
        }
        return bounds
    }
}
