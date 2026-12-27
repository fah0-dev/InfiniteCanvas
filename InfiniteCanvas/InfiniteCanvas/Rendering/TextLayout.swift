import CoreGraphics
import Foundation
import UIKit

enum TextLayout {
    static let drawingOptions: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    static func font(size: CGFloat, fontStyle: BoardFontStyle? = nil) -> UIFont {
        BoardFontRegistry.uiFont(for: fontStyle, size: size)
    }

    static func uiFont(size: CGFloat, weight: UIFont.Weight = .medium) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        if let descriptor = base.fontDescriptor.withDesign(.rounded) {
            return UIFont(descriptor: descriptor, size: size)
        }
        return base
    }

    static func attributes(
        for text: String,
        fontSize: CGFloat,
        color: UIColor,
        fontStyle: BoardFontStyle? = nil,
        useUIFont: Bool = false,
        weight: UIFont.Weight = .medium,
        alignmentOverride: NSTextAlignment? = nil
    ) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        let rightToLeft = isRightToLeft(text)
        paragraph.baseWritingDirection = rightToLeft ? .rightToLeft : .leftToRight
        paragraph.alignment = alignmentOverride ?? (rightToLeft ? .right : .left)
        paragraph.lineBreakMode = .byWordWrapping
        let chosenFont = useUIFont ? uiFont(size: fontSize, weight: weight) : font(size: fontSize, fontStyle: fontStyle)
        return [.font: chosenFont, .foregroundColor: color, .paragraphStyle: paragraph]
    }

    /// True when most alphabetic letters belong to Arabic Unicode blocks (or when Arabic letters exist and no Latin letters outnumber them).
    static func isRightToLeft(_ text: String) -> Bool {
        var arabic = 0
        var other = 0
        for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
            switch scalar.value {
            case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF:
                arabic += 1
            default:
                other += 1
            }
        }
        if arabic > 0 && arabic == other {
            return true
        }
        return arabic > other
    }

    /// Measures a freeform text element at a given font size and custom font style.
    static func size(of text: String, fontSize: CGFloat, fontStyle: BoardFontStyle? = nil) -> CGSize {
        let sample = text.isEmpty ? " " : text
        let chosenFont = font(size: fontSize, fontStyle: fontStyle)
        let attributed = NSAttributedString(string: sample, attributes: [.font: chosenFont])
        let measured = attributed.boundingRect(
            with: CGSize(width: 6000, height: 6000),
            options: drawingOptions,
            context: nil
        )
        return CGSize(
            width: max(ceil(measured.width) + 4, fontSize),
            height: max(ceil(measured.height) + 2, ceil(chosenFont.lineHeight))
        )
    }

    /// Computes a font size that best matches the visual footprint (`targetBox`) of original handwritten strokes.
    static func fittedFontSize(
        for text: String,
        targetBox: CGRect,
        fontStyle: BoardFontStyle?,
        fallbackSize: CGFloat = 28
    ) -> CGFloat {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, targetBox.width > 4, targetBox.height > 4 else {
            return fallbackSize
        }

        let probeSize: CGFloat = 40
        let probe = size(of: trimmed, fontSize: probeSize, fontStyle: fontStyle)
        guard probe.width > 1, probe.height > 1 else { return fallbackSize }

        let lineCount = CGFloat(max(trimmed.split(whereSeparator: \.isNewline).count, 1))
        let widthFit = probeSize * (targetBox.width / probe.width)
        let heightFit = probeSize * ((targetBox.height * (lineCount > 1 ? 0.96 : 0.88)) / probe.height)

        // Blend width-matching and height-matching so replacement text occupies nearly the same space
        // without overflowing horizontally or shrinking unreadably when handwriting has tall ascenders.
        let blended: CGFloat
        if trimmed.count <= 3 {
            blended = heightFit
        } else {
            blended = min(widthFit * 1.08, max(min(widthFit, heightFit), (widthFit * 0.62 + heightFit * 0.38)))
        }
        return min(max(round(blended), 14), 240)
    }

    /// Locates which word(s) of a `.text` or `.stickyNote` element fall inside a local-space lasso polygon.
    /// Returns `nil` if no words fall inside, or `(subrange, extractedText, wordWorldBoxInLocal, isFullElement)`.
    static func circledTextSpan(
        in element: BoardElement,
        localPolygon: [CGPoint]
    ) -> (range: NSRange, substring: String, localBox: CGRect, isFullText: Bool)? {
        let full = element.text
        guard !full.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              localPolygon.count >= 3 else {
            return nil
        }

        let insetOffset: CGPoint = element.kind == .stickyNote ? CGPoint(x: 16, y: 14) : .zero
        let containerWidth = element.kind == .stickyNote
            ? max(element.frame.width - 32, 40)
            : max(element.frame.width + 12, 60)
        let containerHeight = max(element.frame.height + 40, 80)

        let attrs = attributes(
            for: full,
            fontSize: element.style.fontSize,
            color: .black,
            fontStyle: element.style.fontStyle
        )
        let storage = NSTextStorage(string: full, attributes: attrs)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: containerWidth, height: containerHeight))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)

        let nsString = full as NSString
        let fullRange = NSRange(location: 0, length: nsString.length)

        var wordRanges: [(range: NSRange, rect: CGRect)] = []
        nsString.enumerateSubstrings(in: fullRange, options: [.byWords]) { _, subRange, _, _ in
            let glyphRange = layoutManager.glyphRange(forCharacterRange: subRange, actualCharacterRange: nil)
            var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: container)
            rect = rect.offsetBy(dx: insetOffset.x, dy: insetOffset.y)
            wordRanges.append((subRange, rect))
        }

        let polyBox = CanvasGeometry.pointsBoundingBox(localPolygon)

        if wordRanges.count <= 1 {
            let elementLocalBox = CGRect(origin: .zero, size: element.frame.size)
            let center = CGPoint(x: elementLocalBox.midX, y: elementLocalBox.midY)
            if CanvasGeometry.isPointInPolygon(center, polygon: localPolygon)
                || polyBox.intersection(elementLocalBox).width > elementLocalBox.width * 0.42 {
                return (fullRange, full, elementLocalBox, true)
            }
            return nil
        }

        var hitIndices: [Int] = []
        for (idx, item) in wordRanges.enumerated() {
            let mid = CGPoint(x: item.rect.midX, y: item.rect.midY)
            let sampleLeft = CGPoint(x: item.rect.minX + item.rect.width * 0.25, y: item.rect.midY)
            let sampleRight = CGPoint(x: item.rect.minX + item.rect.width * 0.75, y: item.rect.midY)
            var insideVotes = 0
            if CanvasGeometry.isPointInPolygon(mid, polygon: localPolygon) { insideVotes += 2 }
            if CanvasGeometry.isPointInPolygon(sampleLeft, polygon: localPolygon) { insideVotes += 1 }
            if CanvasGeometry.isPointInPolygon(sampleRight, polygon: localPolygon) { insideVotes += 1 }
            if insideVotes >= 2 {
                hitIndices.append(idx)
            }
        }

        guard let firstIdx = hitIndices.first, let lastIdx = hitIndices.last else {
            return nil
        }
        if firstIdx == 0 && lastIdx == wordRanges.count - 1 {
            return (fullRange, full, CGRect(origin: .zero, size: element.frame.size), true)
        }

        let startLoc = wordRanges[firstIdx].range.location
        let endLoc = wordRanges[lastIdx].range.location + wordRanges[lastIdx].range.length
        let spanRange = NSRange(location: startLoc, length: endLoc - startLoc)
        var unionRect = wordRanges[firstIdx].rect
        for i in firstIdx...lastIdx {
            unionRect = unionRect.union(wordRanges[i].rect)
        }
        return (spanRange, nsString.substring(with: spanRange), unionRect, false)
    }
}
