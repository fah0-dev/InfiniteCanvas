import SwiftUI
import UIKit

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

enum Theme {
    // MARK: Canvas paper (resolved explicitly because Core Graphics drawing is not dynamic)

    static let canvasLight = UIColor(hex: 0xFDFDFB)
    static let canvasDark = UIColor(hex: 0x141416)
    static let gridDotLight = UIColor(hex: 0xD9D6CD)
    static let gridDotDark = UIColor(hex: 0x2D2D33)
    static let selectionLight = UIColor(hex: 0x5B57D1)
    static let selectionDark = UIColor(hex: 0x8B87FF)

    // MARK: Chrome tokens

    static let appBackground = dynamic(0xF4F3EF, 0x0F0F11)
    static let panel = dynamic(0xFFFFFF, 0x1E1E23)
    static let panelBorder = dynamic(0xE6E3DB, 0x33333B)
    static let textPrimary = dynamic(0x1D1D21, 0xF4F4F6)
    static let textSecondary = dynamic(0x75737E, 0x9C9BA7)
    static let accent = dynamic(0x5B57D1, 0x8B87FF)
    static let accentSoft = dynamic(0xEDECFB, 0x2A2844)
    static let danger = dynamic(0xD64545, 0xFF6F6F)
    static let controlFill = dynamic(0xF3F2EE, 0x2A2A30)
    static let scrim = dynamic(0x1D1D21, 0x000000)

    static func dynamic(_ light: UInt32, _ dark: UInt32) -> UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light)
        }
    }

    // MARK: Type

    static func uiFont(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    static func handFont(size: CGFloat) -> UIFont {
        for name in ["Noteworthy-Bold", "MarkerFelt-Wide", "BradleyHandITCTT-Bold"] {
            if let font = UIFont(name: name, size: size) { return font }
        }
        let base = UIFont.systemFont(ofSize: size, weight: .medium)
        if let descriptor = base.fontDescriptor.withDesign(.rounded) {
            return UIFont(descriptor: descriptor, size: size)
        }
        return base
    }

    // MARK: Core Graphics helpers

    static func canvasColor(isDark: Bool) -> UIColor { isDark ? canvasDark : canvasLight }
    static func gridDotColor(isDark: Bool) -> UIColor { isDark ? gridDotDark : gridDotLight }
    static func selectionColor(isDark: Bool) -> UIColor { isDark ? selectionDark : selectionLight }
}

extension Color {
    static let appBackground = Color(uiColor: Theme.appBackground)
    static let panel = Color(uiColor: Theme.panel)
    static let panelBorder = Color(uiColor: Theme.panelBorder)
    static let textPrimary = Color(uiColor: Theme.textPrimary)
    static let textSecondary = Color(uiColor: Theme.textSecondary)
    static let accentSoft = Color(uiColor: Theme.accentSoft)
    static let danger = Color(uiColor: Theme.danger)
    static let controlFill = Color(uiColor: Theme.controlFill)
    static let scrim = Color(uiColor: Theme.scrim)
}
