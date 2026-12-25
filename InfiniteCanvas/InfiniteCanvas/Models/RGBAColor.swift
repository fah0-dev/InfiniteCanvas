import SwiftUI
import UIKit

struct RGBAColor: Codable, Hashable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double
    /// `true` for colors the user mixed with the RGB sliders: they are shown exactly as picked and
    /// never lifted for dark paper. Optional so boards saved before this existed still decode.
    var exact: Bool?

    init(red: Double, green: Double, blue: Double, alpha: Double = 1, exact: Bool? = nil) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
        self.exact = exact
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

    /// Channels snapped to whole 0–255 steps, so equal-looking colors compare equal.
    var rounded: RGBAColor {
        func snap(_ value: Double) -> Double { (min(max(value, 0), 1) * 255).rounded() / 255 }
        return RGBAColor(red: snap(red), green: snap(green), blue: snap(blue), alpha: alpha, exact: exact)
    }

    var hexString: String {
        let color = rounded
        return String(format: "#%02X%02X%02X", Int((color.red * 255).rounded()), Int((color.green * 255).rounded()), Int((color.blue * 255).rounded()))
    }

    /// In dark mode the paper turns dark, so stored vector colors are lifted while keeping their hue:
    /// dark ink becomes light, and pale fills stay visible against the dark paper.
    func adapted(forDarkMode isDark: Bool) -> RGBAColor {
        guard isDark, exact != true else { return self }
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

    static let penWidthRange: ClosedRange<CGFloat> = 1...40
    static let highlighterWidthRange: ClosedRange<CGFloat> = 6...80
    static let fontSizes: [CGFloat] = [16, 20, 28, 36, 48, 64]
}
