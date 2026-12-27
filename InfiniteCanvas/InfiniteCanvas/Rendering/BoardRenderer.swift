import CoreGraphics
import Foundation
import UIKit

struct RenderOptions {
    var isDark: Bool = false
    /// World-space area being painted; elements completely outside it are skipped.
    var visibleRect: CGRect?
    /// Screen points (or pixels) per world unit. Ink is simplified when it is painted small.
    var detail: CGFloat = 8
    /// IDs of Study Tape masks currently peeled back while studying.
    var revealedStudyTapes: Set<UUID> = []
}

/// Draws board elements with Core Graphics. The same routines paint the live canvas, thumbnails,
/// PNG exports and PDF pages, so what you see on the board is exactly what gets exported.
enum BoardRenderer {
    // MARK: Scene drawing

    static func draw(elements: [BoardElement], in context: CGContext, options: RenderOptions) {
        var index = 0
        while index < elements.count {
            let element = elements[index]
            index += 1
            guard element.isHighlighterStroke else {
                if isVisible(element, options: options) {
                    draw(element: element, in: context, options: options)
                }
                continue
            }
            var passes = isVisible(element, options: options) ? [element] : []
            while index < elements.count, SceneChange.isSameMarker(elements[index], element) {
                if isVisible(elements[index], options: options) { passes.append(elements[index]) }
                index += 1
            }
            drawHighlighter(passes, in: context, options: options)
        }
    }

    static func paintedBounds(of element: BoardElement) -> CGRect {
        let margin: CGFloat
        switch element.kind {
        case .arrow, .line:
            margin = element.text.isEmpty ? (element.style.strokeWidth * 3 + 16) : max(element.style.strokeWidth * 3 + 16, 48)
        case .stickyNote, .table, .kpiCard, .chart, .studyTape:
            margin = 14
        case .frame:
            margin = 8
        default:
            margin = element.style.strokeWidth * 0.75 + 4
        }
        return CanvasGeometry.boundingBox(of: element).insetBy(dx: -margin, dy: -margin)
    }

    private static func clippedLayerArea(_ worldArea: CGRect, options: RenderOptions) -> CGRect? {
        let rect = options.visibleRect.map { worldArea.intersection($0) } ?? worldArea
        guard !rect.isNull, !rect.isEmpty,
              rect.minX.isFinite, rect.minY.isFinite,
              rect.width.isFinite, rect.height.isFinite else {
            return nil
        }
        return rect
    }

    private static func isVisible(_ element: BoardElement, options: RenderOptions) -> Bool {
        guard let visible = options.visibleRect else { return true }
        return paintedBounds(of: element).intersects(visible)
    }

    private static func applyTransform(of element: BoardElement, to context: CGContext) {
        context.translateBy(x: element.frame.midX, y: element.frame.midY)
        if element.rotation != 0 {
            context.rotate(by: element.rotation)
        }
        context.translateBy(x: -element.frame.width / 2, y: -element.frame.height / 2)
    }

    // MARK: Highlighter

    private static func drawHighlighter(_ passes: [BoardElement], in context: CGContext, options: RenderOptions) {
        guard !passes.isEmpty else { return }
        for cluster in highlighterClusters(passes) {
            drawHighlighterCluster(cluster.passes, area: cluster.area, in: context, options: options)
        }
    }

    private static func highlighterClusters(_ passes: [BoardElement]) -> [(passes: [BoardElement], area: CGRect)] {
        var clusters: [(passes: [BoardElement], area: CGRect)] = []
        for pass in passes {
            let bounds = paintedBounds(of: pass)
            if let index = clusters.firstIndex(where: { $0.area.intersects(bounds) }) {
                clusters[index].passes.append(pass)
                clusters[index].area = clusters[index].area.union(bounds)
            } else {
                clusters.append(([pass], bounds))
            }
        }
        var merged = true
        while merged && clusters.count > 1 {
            merged = false
            outer: for i in 0..<clusters.count {
                for j in (i + 1)..<clusters.count where clusters[i].area.intersects(clusters[j].area) {
                    clusters[i].passes.append(contentsOf: clusters[j].passes)
                    clusters[i].area = clusters[i].area.union(clusters[j].area)
                    clusters.remove(at: j)
                    merged = true
                    break outer
                }
            }
        }
        return clusters
    }

    private static func drawHighlighterCluster(
        _ passes: [BoardElement],
        area: CGRect,
        in context: CGContext,
        options: RenderOptions
    ) {
        guard let first = passes.first,
              let layerArea = clippedLayerArea(area, options: options) else { return }
        let color = resolved(first.style.stroke, isDark: options.isDark).cgColor

        context.saveGState()
        context.setBlendMode(options.isDark ? .screen : .multiply)
        context.setAlpha(CGFloat(first.style.opacity) * (options.isDark ? 0.35 : 0.55))
        context.beginTransparencyLayer(in: layerArea, auxiliaryInfo: nil)
        for pass in passes {
            context.saveGState()
            applyTransform(of: pass, to: context)
            let width = pass.style.strokeWidth
            if pass.points.count == 1 {
                let point = pass.points[0]
                context.setFillColor(color)
                context.fillEllipse(in: CGRect(x: point.x - width / 2, y: point.y - width / 2, width: width, height: width))
            } else if pass.points.count > 1 {
                context.setStrokeColor(color)
                context.setLineWidth(width)
                context.setLineCap(.butt)
                context.setLineJoin(.round)
                for part in StrokePathCache.shared.ink(for: pass, detail: options.detail).parts {
                    context.addPath(part.path)
                    context.strokePath()
                }
            }
            context.restoreGState()
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }

    // MARK: Element dispatch

    static func draw(element: BoardElement, in context: CGContext, options: RenderOptions) {
        if element.isHighlighterStroke {
            drawHighlighter([element], in: context, options: options)
            return
        }
        context.saveGState()
        context.setAlpha(CGFloat(element.style.opacity))
        let layerArea = element.style.opacity < 1 ? clippedLayerArea(paintedBounds(of: element), options: options) : nil
        if element.style.opacity < 1, layerArea == nil {
            context.restoreGState()
            return
        }
        if let layerArea {
            context.beginTransparencyLayer(in: layerArea, auxiliaryInfo: nil)
        }
        applyTransform(of: element, to: context)

        switch element.kind {
        case .stroke:
            drawStroke(element, in: context, options: options)
        case .rectangle, .ellipse, .triangle, .diamond:
            drawShape(element, in: context, options: options)
        case .line, .arrow:
            drawLine(element, in: context, options: options)
        case .text:
            drawText(element, in: context, options: options)
        case .image:
            drawImage(element, in: context)
        case .stickyNote:
            drawStickyNote(element, in: context, options: options)
        case .frame:
            drawFrame(element, in: context, options: options)
        case .table:
            drawTable(element, in: context, options: options)
        case .kpiCard:
            drawKPICard(element, in: context, options: options)
        case .chart:
            drawChart(element, in: context, options: options)
        case .studyTape:
            drawStudyTape(element, in: context, options: options)
        }

        if layerArea != nil {
            context.endTransparencyLayer()
        }
        context.restoreGState()
    }

    private static func resolved(_ color: RGBAColor, isDark: Bool) -> UIColor {
        color.adapted(forDarkMode: isDark).uiColor
    }

    // MARK: Basic primitives

    private static func drawStroke(_ element: BoardElement, in context: CGContext, options: RenderOptions) {
        let points = element.points
        guard !points.isEmpty else { return }
        let color = resolved(element.style.stroke, isDark: options.isDark)

        if points.count == 1 {
            let radius = max(element.style.strokeWidth * points[0].pressure / 2, 0.5)
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: CGRect(
                x: points[0].x - radius,
                y: points[0].y - radius,
                width: radius * 2,
                height: radius * 2
            ))
            return
        }

        context.setStrokeColor(color.cgColor)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for part in StrokePathCache.shared.ink(for: element, detail: options.detail).parts {
            context.setLineWidth(max(element.style.strokeWidth * part.width, 0.4))
            context.addPath(part.path)
            context.strokePath()
        }
    }

    private static func shapePath(for element: BoardElement) -> CGPath {
        let rect = CGRect(origin: .zero, size: element.frame.size)
        switch element.kind {
        case .rectangle:
            return CGPath(rect: rect, transform: nil)
        case .ellipse:
            return CGPath(ellipseIn: rect, transform: nil)
        case .triangle:
            let path = CGMutablePath()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
            return path
        case .diamond:
            let path = CGMutablePath()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            path.closeSubpath()
            return path
        default:
            return CGPath(rect: rect, transform: nil)
        }
    }

    private static func drawShape(_ element: BoardElement, in context: CGContext, options: RenderOptions) {
        let path = shapePath(for: element)
        if let fill = element.style.fill {
            context.setFillColor(resolved(fill, isDark: options.isDark).cgColor)
            context.addPath(path)
            context.fillPath()
        }
        context.setStrokeColor(resolved(element.style.stroke, isDark: options.isDark).cgColor)
        context.setLineWidth(element.style.strokeWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.addPath(path)
        context.strokePath()
    }

    private static func drawLine(_ element: BoardElement, in context: CGContext, options: RenderOptions) {
        guard element.points.count >= 2 else { return }
        let start = element.points[0].point
        let end = element.points[1].point
        let strokeColor = resolved(element.style.stroke, isDark: options.isDark)
        context.setStrokeColor(strokeColor.cgColor)
        context.setLineWidth(element.style.strokeWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.beginPath()
        context.move(to: start)
        context.addLine(to: end)
        context.strokePath()

        if element.kind == .arrow {
            let length = hypot(end.x - start.x, end.y - start.y)
            if length > 1 {
                let angle = atan2(end.y - start.y, end.x - start.x)
                let headLength = min(length * 0.4, 12 + element.style.strokeWidth * 2.5)
                let spread: CGFloat = 0.48
                context.beginPath()
                for offset in [-spread, spread] {
                    let wing = CGPoint(
                        x: end.x - headLength * cos(angle + offset),
                        y: end.y - headLength * sin(angle + offset)
                    )
                    context.move(to: end)
                    context.addLine(to: wing)
                }
                context.strokePath()
            }
        }

        let label = element.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { return }
        let mid = CGPoint(x: (start.x + end.x) * 0.5, y: (start.y + end.y) * 0.5)
        let attrs = TextLayout.attributes(for: label, fontSize: 15, color: strokeColor, useUIFont: true, weight: .semibold, alignmentOverride: .center)
        let attributed = NSAttributedString(string: label, attributes: attrs)
        let measured = attributed.boundingRect(with: CGSize(width: 240, height: 60), options: TextLayout.drawingOptions, context: nil)
        let pillW = max(ceil(measured.width) + 18, 36)
        let pillH = max(ceil(measured.height) + 8, 24)
        let pillRect = CGRect(x: mid.x - pillW * 0.5, y: mid.y - pillH * 0.5, width: pillW, height: pillH)
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillH * 0.5, cornerHeight: pillH * 0.5, transform: nil)
        context.setFillColor(Theme.canvasColor(isDark: options.isDark).cgColor)
        context.addPath(pillPath)
        context.fillPath()
        context.setStrokeColor(strokeColor.withAlphaComponent(0.45).cgColor)
        context.setLineWidth(1.2)
        context.addPath(pillPath)
        context.strokePath()

        UIGraphicsPushContext(context)
        attributed.draw(in: CGRect(x: pillRect.minX + 9, y: pillRect.minY + 4, width: pillW - 18, height: pillH - 8))
        UIGraphicsPopContext()
    }

    private static func drawText(_ element: BoardElement, in context: CGContext, options: RenderOptions) {
        guard !element.text.isEmpty else { return }
        let color = resolved(element.style.stroke, isDark: options.isDark)
        let attributes = TextLayout.attributes(
            for: element.text,
            fontSize: element.style.fontSize,
            color: color,
            fontStyle: element.style.fontStyle
        )
        let string = NSAttributedString(string: element.text, attributes: attributes)
        UIGraphicsPushContext(context)
        string.draw(
            with: CGRect(origin: .zero, size: element.frame.size),
            options: TextLayout.drawingOptions,
            context: nil
        )
        UIGraphicsPopContext()
    }

    private static func drawImage(_ element: BoardElement, in context: CGContext) {
        let box = CGRect(origin: .zero, size: element.frame.size)
        guard let imageID = element.imageID, let image = ImageStore.shared.image(for: imageID) else {
            context.setStrokeColor(UIColor.systemGray.cgColor)
            context.setLineWidth(2)
            context.setLineDash(phase: 0, lengths: [6, 6])
            context.stroke(box)
            return
        }
        UIGraphicsPushContext(context)
        image.draw(in: box)
        UIGraphicsPopContext()
    }

    // MARK: Phase 2 — Sticky Notes & Section Frames

    private static func cardBackground(_ fill: RGBAColor?, isDark: Bool) -> UIColor {
        let base = fill ?? Palette.fillYellow
        if !isDark { return base.uiColor }
        // In dark mode tint the dark card surface gently with the sticky note's hue so light ink reads crisply.
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0
        base.uiColor.getHue(&h, saturation: &s, brightness: &b, alpha: nil)
        return UIColor(hue: h, saturation: min(s * 0.85, 0.55), brightness: 0.24, alpha: 1)
    }

    private static func drawStickyNote(_ element: BoardElement, in context: CGContext, options: RenderOptions) {
        let rect = CGRect(origin: .zero, size: element.frame.size)
        let radius: CGFloat = 16
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let bg = cardBackground(element.style.fill, isDark: options.isDark)

        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: 4),
            blur: 10,
            color: UIColor.black.withAlphaComponent(options.isDark ? 0.35 : 0.10).cgColor
        )
        context.setFillColor(bg.cgColor)
        context.addPath(path)
        context.fillPath()
        context.restoreGState()

        let borderColor = options.isDark ? UIColor.white.withAlphaComponent(0.14) : UIColor.black.withAlphaComponent(0.10)
        context.setStrokeColor(borderColor.cgColor)
        context.setLineWidth(1.2)
        context.addPath(path)
        context.strokePath()

        guard !element.text.isEmpty else { return }
        let inkColor = options.isDark ? UIColor(hex: 0xF4F4F6) : element.style.stroke.uiColor
        let attrs = TextLayout.attributes(
            for: element.text,
            fontSize: element.style.fontSize,
            color: inkColor,
            fontStyle: element.style.fontStyle
        )
        let inset = rect.insetBy(dx: 16, dy: 14)
        guard inset.width > 4, inset.height > 4 else { return }
        UIGraphicsPushContext(context)
        NSAttributedString(string: element.text, attributes: attrs)
            .draw(with: inset, options: TextLayout.drawingOptions, context: nil)
        UIGraphicsPopContext()
    }

    private static func drawFrame(_ element: BoardElement, in context: CGContext, options: RenderOptions) {
        let rect = CGRect(origin: .zero, size: element.frame.size)
        let accent = resolved(element.style.stroke, isDark: options.isDark)
        let path = CGPath(roundedRect: rect, cornerWidth: 18, cornerHeight: 18, transform: nil)

        context.setFillColor(accent.withAlphaComponent(options.isDark ? 0.04 : 0.025).cgColor)
        context.addPath(path)
        context.fillPath()

        context.saveGState()
        context.setStrokeColor(accent.withAlphaComponent(0.55).cgColor)
        context.setLineWidth(max(element.style.strokeWidth, 1.5))
        context.setLineDash(phase: 0, lengths: [10, 6])
        context.addPath(path)
        context.strokePath()
        context.restoreGState()

        let title = element.text.isEmpty ? "Section" : element.text
        let attrs = TextLayout.attributes(for: title, fontSize: 15, color: accent, useUIFont: true, weight: .bold)
        let attributed = NSAttributedString(string: title, attributes: attrs)
        let measured = attributed.boundingRect(with: CGSize(width: max(rect.width - 24, 120), height: 30), options: TextLayout.drawingOptions, context: nil)
        let tabW = min(max(ceil(measured.width) + 22, 90), max(rect.width, 90))
        let tabH: CGFloat = 28
        let tabRect = CGRect(x: 0, y: -tabH - 4, width: tabW, height: tabH)
        let tabPath = CGPath(roundedRect: tabRect, cornerWidth: 9, cornerHeight: 9, transform: nil)
        context.setFillColor(accent.withAlphaComponent(options.isDark ? 0.22 : 0.13).cgColor)
        context.addPath(tabPath)
        context.fillPath()

        UIGraphicsPushContext(context)
        attributed.draw(in: CGRect(x: tabRect.minX + 11, y: tabRect.minY + 5, width: tabW - 22, height: tabH - 8))
        UIGraphicsPopContext()
    }

    // MARK: Phase 3 — Financial Tables, KPI Cards & Vector Charts

    private static func drawTable(_ element: BoardElement, in context: CGContext, options: RenderOptions) {
        let data = element.tableData ?? TableData.defaultFinancial()
        let rect = CGRect(origin: .zero, size: element.frame.size)
        let radius: CGFloat = 14
        let cardPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        let surfaceFill = options.isDark ? UIColor(hex: 0x1E1E24) : UIColor.white
        let border = options.isDark ? UIColor(hex: 0x383842) : UIColor(hex: 0xDFDDD4)
        let headerFill = options.isDark ? UIColor(hex: 0x2A2844) : UIColor(hex: 0xEDECFB)
        let stripeFill = options.isDark ? UIColor(hex: 0x24242B) : UIColor(hex: 0xF8F7F3)
        let summaryFill = options.isDark ? UIColor(hex: 0x213229) : UIColor(hex: 0xEBFBEE)
        let primaryText = options.isDark ? UIColor(hex: 0xF4F4F6) : UIColor(hex: 0x1D1D21)
        let secondaryText = options.isDark ? UIColor(hex: 0xA5A4B2) : UIColor(hex: 0x65636E)

        context.saveGState()
        context.addPath(cardPath)
        context.clip()

        context.setFillColor(surfaceFill.cgColor)
        context.fill(rect)

        let cols = max(data.headers.count, 1)
        let summaryRow = data.summaryValues()
        let hasTitle = !data.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let titleH: CGFloat = hasTitle ? 36 : 0
        let totalTableRows = 1 + max(data.rows.count, 1) + (summaryRow.isEmpty ? 0 : 1)
        let rowH = max((rect.height - titleH) / CGFloat(totalTableRows), 24)
        let colW = rect.width / CGFloat(cols)

        if hasTitle {
            let titleRect = CGRect(x: 0, y: 0, width: rect.width, height: titleH)
            context.setFillColor(headerFill.cgColor)
            context.fill(titleRect)
            let attrs = TextLayout.attributes(for: data.title, fontSize: 15, color: primaryText, useUIFont: true, weight: .bold)
            UIGraphicsPushContext(context)
            NSAttributedString(string: data.title, attributes: attrs)
                .draw(in: titleRect.insetBy(dx: 14, dy: 8))
            UIGraphicsPopContext()
        }

        // Column headers
        let headerY = titleH
        context.setFillColor((options.isDark ? UIColor(hex: 0x282830) : UIColor(hex: 0xF1F0EB)).cgColor)
        context.fill(CGRect(x: 0, y: headerY, width: rect.width, height: rowH))
        for col in 0..<cols {
            let text = col < data.headers.count ? data.headers[col] : ""
            let cellRect = CGRect(x: CGFloat(col) * colW, y: headerY, width: colW, height: rowH)
            let align: NSTextAlignment = col == 0 ? (TextLayout.isRightToLeft(text) ? .right : .left) : .right
            let attrs = TextLayout.attributes(for: text, fontSize: 14, color: secondaryText, useUIFont: true, weight: .bold, alignmentOverride: align)
            UIGraphicsPushContext(context)
            NSAttributedString(string: text, attributes: attrs)
                .draw(in: cellRect.insetBy(dx: 12, dy: max((rowH - 18) * 0.5, 4)))
            UIGraphicsPopContext()
        }

        // Body rows
        for (rowIndex, row) in data.rows.enumerated() {
            let y = headerY + CGFloat(rowIndex + 1) * rowH
            let rowRect = CGRect(x: 0, y: y, width: rect.width, height: rowH)
            if rowIndex % 2 == 1 {
                context.setFillColor(stripeFill.cgColor)
                context.fill(rowRect)
            }
            for col in 0..<cols {
                let raw = col < row.count ? row[col] : ""
                let shown = TableData.displayText(for: raw)
                let isNegative = (TableData.numericValue(of: raw) ?? 0) < 0 && col > 0
                let color = isNegative ? (options.isDark ? UIColor(hex: 0xFF8787) : UIColor(hex: 0xC92A2A)) : primaryText
                let align: NSTextAlignment = col == 0 ? (TextLayout.isRightToLeft(shown) ? .right : .left) : .right
                let attrs = TextLayout.attributes(for: shown, fontSize: 15, color: color, useUIFont: true, weight: col == 0 ? .medium : .semibold, alignmentOverride: align)
                let cellRect = CGRect(x: CGFloat(col) * colW, y: y, width: colW, height: rowH)
                UIGraphicsPushContext(context)
                NSAttributedString(string: shown, attributes: attrs)
                    .draw(in: cellRect.insetBy(dx: 12, dy: max((rowH - 19) * 0.5, 4)))
                UIGraphicsPopContext()
            }
        }

        // Summary footer
        if !summaryRow.isEmpty {
            let y = headerY + CGFloat(data.rows.count + 1) * rowH
            let footerRect = CGRect(x: 0, y: y, width: rect.width, height: max(rect.height - y, rowH))
            context.setFillColor(summaryFill.cgColor)
            context.fill(footerRect)
            for col in 0..<min(cols, summaryRow.count) {
                let text = summaryRow[col]
                let align: NSTextAlignment = col == 0 ? .left : .right
                let attrs = TextLayout.attributes(for: text, fontSize: 15, color: primaryText, useUIFont: true, weight: .bold, alignmentOverride: align)
                let cellRect = CGRect(x: CGFloat(col) * colW, y: y, width: colW, height: rowH)
                UIGraphicsPushContext(context)
                NSAttributedString(string: text, attributes: attrs)
                    .draw(in: cellRect.insetBy(dx: 12, dy: max((rowH - 19) * 0.5, 4)))
                UIGraphicsPopContext()
            }
        }

        // Grid lines
        context.setStrokeColor(border.cgColor)
        context.setLineWidth(1)
        for col in 1..<cols {
            let x = CGFloat(col) * colW
            context.move(to: CGPoint(x: x, y: headerY))
            context.addLine(to: CGPoint(x: x, y: rect.height))
        }
        for r in 0...totalTableRows {
            let y = headerY + CGFloat(r) * rowH
            context.move(to: CGPoint(x: 0, y: y))
            context.addLine(to: CGPoint(x: rect.width, y: y))
        }
        context.strokePath()
        context.restoreGState()

        context.setStrokeColor(border.cgColor)
        context.setLineWidth(1.4)
        context.addPath(cardPath)
        context.strokePath()
    }

    private static func drawKPICard(_ element: BoardElement, in context: CGContext, options: RenderOptions) {
        let kpi = element.kpiData ?? KPIData.defaultMetric()
        let rect = CGRect(origin: .zero, size: element.frame.size)
        let path = CGPath(roundedRect: rect, cornerWidth: 18, cornerHeight: 18, transform: nil)
        let bg = cardBackground(element.style.fill ?? Palette.fillNeutral, isDark: options.isDark)
        let border = options.isDark ? UIColor.white.withAlphaComponent(0.14) : UIColor.black.withAlphaComponent(0.09)
        let primary = options.isDark ? UIColor(hex: 0xF4F4F6) : UIColor(hex: 0x1D1D21)
        let secondary = options.isDark ? UIColor(hex: 0xB0AFC0) : UIColor(hex: 0x5C5A66)

        context.setFillColor(bg.cgColor)
        context.addPath(path)
        context.fillPath()
        context.setStrokeColor(border.cgColor)
        context.setLineWidth(1.3)
        context.addPath(path)
        context.strokePath()

        UIGraphicsPushContext(context)
        let titleAttrs = TextLayout.attributes(for: kpi.title, fontSize: 14, color: secondary, useUIFont: true, weight: .semibold)
        NSAttributedString(string: kpi.title, attributes: titleAttrs)
            .draw(in: CGRect(x: 16, y: 14, width: max(rect.width - 32, 20), height: 22))

        let valFontSize = min(max(rect.height * 0.28, 22), 40)
        let valAttrs = TextLayout.attributes(for: kpi.value, fontSize: valFontSize, color: primary, useUIFont: true, weight: .bold)
        NSAttributedString(string: kpi.value, attributes: valAttrs)
            .draw(in: CGRect(x: 16, y: 38, width: max(rect.width - 32, 20), height: valFontSize + 10))

        if !kpi.delta.isEmpty {
            let deltaColor = kpi.isPositive
                ? (options.isDark ? UIColor(hex: 0x69DB7C) : UIColor(hex: 0x2B8A3E))
                : (options.isDark ? UIColor(hex: 0xFF8787) : UIColor(hex: 0xC92A2A))
            let deltaAttrs = TextLayout.attributes(for: kpi.delta, fontSize: 13, color: deltaColor, useUIFont: true, weight: .bold)
            NSAttributedString(string: kpi.delta, attributes: deltaAttrs)
                .draw(in: CGRect(x: 16, y: max(rect.height - 30, 68), width: max(rect.width - 32, 20), height: 20))
        }
        UIGraphicsPopContext()
    }

    private static func drawChart(_ element: BoardElement, in context: CGContext, options: RenderOptions) {
        let chart = element.chartData ?? ChartData(kind: .bar, title: "Chart", labels: ["A", "B", "C"], values: [40, 75, 55])
        let rect = CGRect(origin: .zero, size: element.frame.size)
        let path = CGPath(roundedRect: rect, cornerWidth: 16, cornerHeight: 16, transform: nil)
        let bg = options.isDark ? UIColor(hex: 0x1E1E24) : UIColor.white
        let border = options.isDark ? UIColor(hex: 0x383842) : UIColor(hex: 0xDFDDD4)
        let primary = options.isDark ? UIColor(hex: 0xF4F4F6) : UIColor(hex: 0x1D1D21)
        let secondary = options.isDark ? UIColor(hex: 0xA09FAE) : UIColor(hex: 0x6E6C78)
        let palette: [RGBAColor] = [Palette.blue, Palette.green, Palette.orange, Palette.violet, Palette.red]

        context.setFillColor(bg.cgColor)
        context.addPath(path)
        context.fillPath()
        context.setStrokeColor(border.cgColor)
        context.setLineWidth(1.3)
        context.addPath(path)
        context.strokePath()

        UIGraphicsPushContext(context)
        let titleAttrs = TextLayout.attributes(for: chart.title, fontSize: 15, color: primary, useUIFont: true, weight: .bold)
        NSAttributedString(string: chart.title, attributes: titleAttrs)
            .draw(in: CGRect(x: 16, y: 12, width: max(rect.width - 32, 20), height: 22))
        UIGraphicsPopContext()

        let count = min(chart.labels.count, chart.values.count)
        guard count > 0 else { return }
        let plot = CGRect(x: 18, y: 42, width: max(rect.width - 36, 40), height: max(rect.height - 56, 40))

        if chart.kind == .bar {
            let maxVal = max(chart.values.prefix(count).map { abs($0) }.max() ?? 1, 1)
            let slotW = plot.width / CGFloat(count)
            let barW = min(max(slotW * 0.56, 12), 68)
            let barAreaH = max(plot.height - 26, 20)

            for index in 0..<count {
                let val = abs(chart.values[index])
                let h = max((CGFloat(val / maxVal) * (barAreaH - 18)), 4)
                let x = plot.minX + CGFloat(index) * slotW + (slotW - barW) * 0.5
                let y = plot.minY + barAreaH - h
                let barRect = CGRect(x: x, y: y, width: barW, height: h)
                let barColor = resolved(palette[index % palette.count], isDark: options.isDark)
                let barPath = CGPath(roundedRect: barRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
                context.setFillColor(barColor.cgColor)
                context.addPath(barPath)
                context.fillPath()

                UIGraphicsPushContext(context)
                let vText = MathEvaluator.format(val)
                let vAttrs = TextLayout.attributes(for: vText, fontSize: 11, color: secondary, useUIFont: true, weight: .bold, alignmentOverride: .center)
                NSAttributedString(string: vText, attributes: vAttrs)
                    .draw(in: CGRect(x: plot.minX + CGFloat(index) * slotW, y: max(y - 16, plot.minY), width: slotW, height: 15))

                let label = chart.labels[index]
                let lAttrs = TextLayout.attributes(for: label, fontSize: 12, color: primary, useUIFont: true, weight: .medium, alignmentOverride: .center)
                NSAttributedString(string: label, attributes: lAttrs)
                    .draw(in: CGRect(x: plot.minX + CGFloat(index) * slotW + 2, y: plot.minY + barAreaH + 4, width: max(slotW - 4, 10), height: 20))
                UIGraphicsPopContext()
            }
        } else {
            let total = max(chart.values.prefix(count).map { abs($0) }.reduce(0, +), 0.0001)
            let diameter = min(plot.height - 8, plot.width * 0.46)
            let radius = max(diameter * 0.5, 16)
            let center = CGPoint(x: plot.minX + radius + 6, y: plot.midY)
            let ringWidth = max(radius * 0.38, 10)
            var startAngle: CGFloat = -.pi / 2

            for index in 0..<count {
                let share = CGFloat(abs(chart.values[index]) / total)
                let sweep = share * 2 * .pi
                let color = resolved(palette[index % palette.count], isDark: options.isDark)
                context.saveGState()
                context.setStrokeColor(color.cgColor)
                context.setLineWidth(ringWidth)
                context.addArc(center: center, radius: radius - ringWidth * 0.5, startAngle: startAngle, endAngle: startAngle + sweep, clockwise: false)
                context.strokePath()
                context.restoreGState()
                startAngle += sweep

                // Legend entry
                let legendX = center.x + radius + 20
                let legendY = plot.minY + CGFloat(index) * 26 + 6
                if legendX + 40 < rect.width, legendY + 18 < rect.height {
                    context.setFillColor(color.cgColor)
                    context.fillEllipse(in: CGRect(x: legendX, y: legendY + 3, width: 10, height: 10))
                    let pct = Int((share * 100).rounded())
                    let itemText = "\(chart.labels[index]) (\(pct)%)"
                    let attrs = TextLayout.attributes(for: itemText, fontSize: 12, color: primary, useUIFont: true, weight: .medium)
                    UIGraphicsPushContext(context)
                    NSAttributedString(string: itemText, attributes: attrs)
                        .draw(in: CGRect(x: legendX + 16, y: legendY, width: max(rect.width - legendX - 24, 20), height: 20))
                    UIGraphicsPopContext()
                }
            }
        }
    }

    // MARK: Phase 4 — Study Tape (Active Recall)

    private static func drawStudyTape(_ element: BoardElement, in context: CGContext, options: RenderOptions) {
        let rect = CGRect(origin: .zero, size: element.frame.size)
        let radius = min(rect.height * 0.3, 12)
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let isRevealed = options.revealedStudyTapes.contains(element.id)
        let tapeFill = (element.style.fill ?? Palette.highlightYellow).uiColor
        let border = resolved(element.style.stroke, isDark: options.isDark)

        if isRevealed {
            context.saveGState()
            context.setFillColor(tapeFill.withAlphaComponent(0.10).cgColor)
            context.addPath(path)
            context.fillPath()
            context.setStrokeColor(border.withAlphaComponent(0.55).cgColor)
            context.setLineWidth(1.5)
            context.setLineDash(phase: 0, lengths: [6, 5])
            context.addPath(path)
            context.strokePath()
            context.restoreGState()
            return
        }

        // Opaque masking tape hiding the answer underneath.
        let maskColor = options.isDark ? UIColor(hex: 0x3A3320) : UIColor(hex: 0xFFE066)
        context.saveGState()
        context.setFillColor(maskColor.cgColor)
        context.addPath(path)
        context.fillPath()

        context.addPath(path)
        context.clip()
        context.setStrokeColor((options.isDark ? UIColor.white : UIColor.black).withAlphaComponent(0.07).cgColor)
        context.setLineWidth(2)
        var stripeX = -rect.height
        while stripeX < rect.width + rect.height {
            context.move(to: CGPoint(x: stripeX, y: rect.height))
            context.addLine(to: CGPoint(x: stripeX + rect.height, y: 0))
            stripeX += 16
        }
        context.strokePath()
        context.restoreGState()

        context.setStrokeColor(border.withAlphaComponent(0.75).cgColor)
        context.setLineWidth(1.5)
        context.addPath(path)
        context.strokePath()

        let hint = element.text.isEmpty ? "Tap to reveal" : element.text
        let hintColor = options.isDark ? UIColor(hex: 0xFFE066) : UIColor(hex: 0x5C4800)
        let attrs = TextLayout.attributes(for: hint, fontSize: min(max(rect.height * 0.34, 12), 16), color: hintColor, useUIFont: true, weight: .bold, alignmentOverride: .center)
        UIGraphicsPushContext(context)
        NSAttributedString(string: hint, attributes: attrs)
            .draw(in: rect.insetBy(dx: 10, dy: max((rect.height - 20) * 0.5, 2)))
        UIGraphicsPopContext()
    }

    // MARK: Paper background patterns

    static func drawPaperPattern(
        _ style: PaperStyle,
        in context: CGContext,
        screenRect: CGRect,
        camera: Camera,
        isDark: Bool
    ) {
        guard style != .blank, camera.zoom.isFinite, camera.zoom > 0 else { return }
        switch style {
        case .blank:
            return
        case .dots:
            var spacing = CanvasGeometry.gridSpacing
            while spacing * camera.zoom < 18, spacing < 1_000_000 { spacing *= 2 }
            let step = spacing * camera.zoom
            guard step.isFinite, step >= 4 else { return }
            let radius: CGFloat = 1.15
            let offsetX = -camera.origin.x * camera.zoom
            let offsetY = -camera.origin.y * camera.zoom
            let startX = offsetX + ((screenRect.minX - radius - offsetX) / step).rounded(.down) * step
            let startY = offsetY + ((screenRect.minY - radius - offsetY) / step).rounded(.down) * step
            guard startX.isFinite, startY.isFinite else { return }
            let path = CGMutablePath()
            for x in stride(from: startX, through: screenRect.maxX + radius, by: step) {
                for y in stride(from: startY, through: screenRect.maxY + radius, by: step) {
                    path.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                }
            }
            context.setFillColor(Theme.gridDotColor(isDark: isDark).cgColor)
            context.addPath(path)
            context.fillPath()

        case .ruled, .cornell:
            var lineGap: CGFloat = 36
            while lineGap * camera.zoom < 18, lineGap < 1_000_000 { lineGap *= 2 }
            let step = lineGap * camera.zoom
            guard step.isFinite, step >= 4 else { return }
            let offsetY = -camera.origin.y * camera.zoom
            let startY = offsetY + ((screenRect.minY - offsetY) / step).rounded(.down) * step
            guard startY.isFinite else { return }
            context.saveGState()
            context.setStrokeColor(Theme.gridDotColor(isDark: isDark).withAlphaComponent(isDark ? 0.55 : 0.7).cgColor)
            context.setLineWidth(1)
            for y in stride(from: startY, through: screenRect.maxY, by: step) {
                context.move(to: CGPoint(x: screenRect.minX, y: y))
                context.addLine(to: CGPoint(x: screenRect.maxX, y: y))
            }
            context.strokePath()

            if style == .cornell {
                // Vertical Cornell cue column line at world `x = -220`.
                let marginScreenX = (-220 - camera.origin.x) * camera.zoom
                if marginScreenX >= screenRect.minX - 2, marginScreenX <= screenRect.maxX + 2 {
                    context.setStrokeColor(Palette.red.adapted(forDarkMode: isDark).uiColor.withAlphaComponent(0.45).cgColor)
                    context.setLineWidth(1.5)
                    context.move(to: CGPoint(x: marginScreenX, y: screenRect.minY))
                    context.addLine(to: CGPoint(x: marginScreenX, y: screenRect.maxY))
                    context.strokePath()
                }
            }
            context.restoreGState()

        case .squared:
            var spacing = CanvasGeometry.gridSpacing
            while spacing * camera.zoom < 16, spacing < 1_000_000 { spacing *= 2 }
            let step = spacing * camera.zoom
            guard step.isFinite, step >= 4 else { return }
            let offsetX = -camera.origin.x * camera.zoom
            let offsetY = -camera.origin.y * camera.zoom
            let startX = offsetX + ((screenRect.minX - offsetX) / step).rounded(.down) * step
            let startY = offsetY + ((screenRect.minY - offsetY) / step).rounded(.down) * step
            guard startX.isFinite, startY.isFinite else { return }

            context.saveGState()
            context.setStrokeColor(Theme.gridDotColor(isDark: isDark).withAlphaComponent(isDark ? 0.45 : 0.6).cgColor)
            context.setLineWidth(0.8)
            for x in stride(from: startX, through: screenRect.maxX, by: step) {
                context.move(to: CGPoint(x: x, y: screenRect.minY))
                context.addLine(to: CGPoint(x: x, y: screenRect.maxY))
            }
            for y in stride(from: startY, through: screenRect.maxY, by: step) {
                context.move(to: CGPoint(x: screenRect.minX, y: y))
                context.addLine(to: CGPoint(x: screenRect.maxX, y: y))
            }
            context.strokePath()
            context.restoreGState()
        }
    }

    // MARK: Export

    static func contentBounds(for elements: [BoardElement], padding: CGFloat = 48) -> CGRect {
        let base = CanvasGeometry.boundingBox(of: elements) ?? CGRect(x: 0, y: 0, width: 800, height: 600)
        return base.insetBy(dx: -padding, dy: -padding)
    }

    static func renderImage(elements: [BoardElement], scale: CGFloat = 2, isDark: Bool) -> UIImage {
        let area = contentBounds(for: elements)
        let longestSide = max(area.width, area.height, 1)
        let maxPixel: CGFloat = 8192
        let effectiveScale = max(min(scale, maxPixel / longestSide), 0.05)

        let format = UIGraphicsImageRendererFormat()
        format.scale = effectiveScale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: area.size, format: format)
        return renderer.image { rendererContext in
            let context = rendererContext.cgContext
            Theme.canvasColor(isDark: isDark).setFill()
            context.fill(CGRect(origin: .zero, size: area.size))
            context.saveGState()
            context.translateBy(x: -area.minX, y: -area.minY)
            draw(elements: elements, in: context, options: RenderOptions(isDark: isDark, detail: effectiveScale))
            context.restoreGState()
        }
    }

    static func pdfData(elements: [BoardElement], isDark: Bool) -> Data {
        let area = contentBounds(for: elements)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextCreator as String: "Infinite Canvas",
            kCGPDFContextTitle as String: "Infinite Canvas Board",
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: area.size), format: format)
        return renderer.pdfData { pdfContext in
            pdfContext.beginPage()
            let context = pdfContext.cgContext
            Theme.canvasColor(isDark: isDark).setFill()
            context.fill(CGRect(origin: .zero, size: area.size))
            context.saveGState()
            context.translateBy(x: -area.minX, y: -area.minY)
            draw(elements: elements, in: context, options: RenderOptions(isDark: isDark))
            context.restoreGState()
        }
    }

    /// Exports each `.frame` section on the board as its own vector PDF page in reading order.
    static func framesPDFData(elements: [BoardElement], isDark: Bool) -> Data {
        let frames = elements
            .filter { $0.kind == .frame }
            .sorted { (round($0.frame.minY / 80), $0.frame.minX) < (round($1.frame.minY / 80), $1.frame.minX) }
        guard !frames.isEmpty else { return pdfData(elements: elements, isDark: isDark) }

        let contentOnly = elements.filter { $0.kind != .frame }
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextCreator as String: "Infinite Canvas",
            kCGPDFContextTitle as String: "Infinite Canvas Frames",
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: frames[0].frame.size), format: format)
        return renderer.pdfData { pdfContext in
            for section in frames {
                let pageArea = section.frame.insetBy(dx: -20, dy: -20)
                pdfContext.beginPage(withBounds: CGRect(origin: .zero, size: pageArea.size), pageInfo: [:])
                let context = pdfContext.cgContext
                Theme.canvasColor(isDark: isDark).setFill()
                context.fill(CGRect(origin: .zero, size: pageArea.size))
                context.saveGState()
                context.translateBy(x: -pageArea.minX, y: -pageArea.minY)
                draw(
                    elements: contentOnly,
                    in: context,
                    options: RenderOptions(isDark: isDark, visibleRect: pageArea, detail: 4)
                )
                context.restoreGState()
            }
        }
    }

    static func thumbnail(elements: [BoardElement], size: CGSize = CGSize(width: 640, height: 480), isDark: Bool) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { rendererContext in
            let context = rendererContext.cgContext
            Theme.canvasColor(isDark: isDark).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            guard let content = CanvasGeometry.boundingBox(of: elements) else { return }
            let padding: CGFloat = 36
            let available = CGSize(width: size.width - padding * 2, height: size.height - padding * 2)
            let fit = min(available.width / max(content.width, 1), available.height / max(content.height, 1))
            let zoom = min(fit, 2)
            context.saveGState()
            context.translateBy(
                x: padding + (available.width - content.width * zoom) / 2,
                y: padding + (available.height - content.height * zoom) / 2
            )
            context.scaleBy(x: zoom, y: zoom)
            context.translateBy(x: -content.minX, y: -content.minY)
            draw(elements: elements, in: context, options: RenderOptions(isDark: isDark, detail: zoom))
            context.restoreGState()
        }
    }
}
