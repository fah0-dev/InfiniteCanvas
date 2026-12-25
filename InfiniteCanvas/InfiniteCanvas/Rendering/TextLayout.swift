import CoreGraphics
import Foundation
import UIKit

enum TextLayout {
    static let drawingOptions: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    static func font(size: CGFloat) -> UIFont {
        Theme.handFont(size: size)
    }

    static func attributes(for text: String, fontSize: CGFloat, color: UIColor) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        let rightToLeft = isRightToLeft(text)
        paragraph.baseWritingDirection = rightToLeft ? .rightToLeft : .leftToRight
        paragraph.alignment = rightToLeft ? .right : .left
        return [.font: font(size: fontSize), .foregroundColor: color, .paragraphStyle: paragraph]
    }

    /// True when most letters are Arabic.
    static func isRightToLeft(_ text: String) -> Bool {
        var arabic = 0
        var other = 0
        for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
            switch scalar.value {
            case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF: arabic += 1
            default: other += 1
            }
        }
        return arabic > other
    }

    /// Measures a text element at a given font size. Newlines are respected; there is no wrapping
    /// width, so the box grows with the text like a text label on a whiteboard.
    static func size(of text: String, fontSize: CGFloat) -> CGSize {
        let sample = text.isEmpty ? " " : text
        let attributed = NSAttributedString(string: sample, attributes: [.font: font(size: fontSize)])
        let measured = attributed.boundingRect(
            with: CGSize(width: 6000, height: 6000),
            options: drawingOptions,
            context: nil
        )
        return CGSize(
            width: max(ceil(measured.width) + 2, fontSize),
            height: max(ceil(measured.height), fontSize * 1.35)
        )
    }
}
