import CoreGraphics
import Foundation
import UIKit

enum TextLayout {
    static let drawingOptions: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    static func font(size: CGFloat) -> UIFont {
        Theme.handFont(size: size)
    }

    static func attributes(fontSize: CGFloat, color: UIColor) -> [NSAttributedString.Key: Any] {
        [.font: font(size: fontSize), .foregroundColor: color]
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
