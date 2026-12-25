import SwiftUI
import UIKit

struct RGBAColor: Codable, Hashable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    var uiColor: UIColor {
        UIColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    /// In dark mode the paper turns dark, so stored vector colors are lifted while keeping their hue:
    /// dark ink becomes light, and pale fills stay visible against the dark paper.
    func adapted(forDarkMode isDark: Bool) -> RGBAColor {
        guard isDark else { return self }
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var variableAlpha: CGFloat = 0
        uiColor.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &variableAlpha)
        let lifted = UIColor(
            hue: hue,
            saturation: min(saturation, 0.9),
            brightness: max(1 - brightness, 0.78),
            alpha: 1
        )
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        lifted.getRed(&r, green: &g, blue: &b, alpha: nil)
        return RGBAColor(red: Double(r), green: Double(g), blue: Double(b), alpha: alpha)
    }
}

enum Palette {
    static let ink    = RGBAColor(hex: 0x1E1E1E)
    static let red    = RGBAColor(hex: 0xE03131)
    static let green  = RGBAColor(hex: 0x2F9E44)
    static let blue   = RGBAColor(hex: 0x1971C2)
    static let orange = RGBAColor(hex: 0xE8590C)
    static let violet = RGBAColor(hex: 0x6741D9)

    static let strokeColors: [RGBAColor] = [ink, red, green, blue, orange, violet]

    static let highlightYellow = RGBAColor(hex: 0xFFD43B)
    static let highlightPink   = RGBAColor(hex: 0xFF8FAB)
    static let highlightGreen  = RGBAColor(hex: 0x8CE99A)
    static let highlightBlue   = RGBAColor(hex: 0x74C0FC)
    static let highlightColors: [RGBAColor] = [highlightYellow, highlightPink, highlightGreen, highlightBlue]

    static let fillNeutral = RGBAColor(hex: 0xE9ECEF)
    static let fillRed     = RGBAColor(hex: 0xFFC9C9)
    static let fillGreen   = RGBAColor(hex: 0xB2F2BB)
    static let fillBlue    = RGBAColor(hex: 0xA5D8FF)
    static let fillYellow  = RGBAColor(hex: 0xFFEC99)
    static let fillViolet  = RGBAColor(hex: 0xD0BFFF)

    /// `nil` means transparent fill.
    static let fillColors: [RGBAColor?] = [nil, fillNeutral, fillRed, fillGreen, fillBlue, fillYellow, fillViolet]

    static let shapeStrokeWidths: [CGFloat] = [2, 4, 8]
    static let penWidths: [CGFloat] = [2, 4, 7]
    static let highlighterWidths: [CGFloat] = [12, 18, 28]
    static let fontSizes: [CGFloat] = [16, 20, 28, 36, 48, 64]
}
