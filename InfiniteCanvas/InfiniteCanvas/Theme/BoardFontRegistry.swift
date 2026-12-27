import CoreText
import Foundation
import UIKit

/// Approved custom typography styles for Handwriting-to-Text (`Replace`) and the `Correction Tool`.
enum BoardFontStyle: String, Codable, CaseIterable, Identifiable, Hashable {
    case arTitle = "ar-title"
    case arSubtitle = "ar-subtitle"
    case arNotes = "ar-notes"
    case enNotes = "en-notes"

    var id: String { rawValue }

    /// Style identifier shown in the specification table (`ar-title`, `ar-subtitle`, `ar-notes`, `en-notes`).
    var styleCode: String { rawValue }

    /// Human-readable font family label matching the product specification.
    var fontDisplayName: String {
        switch self {
        case .arTitle: return "Lemonde"
        case .arSubtitle: return "Playpen"
        case .arNotes: return "Jomhuria"
        case .enNotes: return "Amatic SC"
        }
    }

    /// Short subtitle describing the intended usage in Arabic & English.
    var subtitle: String {
        switch self {
        case .arTitle: return "عنوان عربي • Lemonada"
        case .arSubtitle: return "عنوان فرعي • Playpen Sans"
        case .arNotes: return "ملاحظات عربية • Jomhuria"
        case .enNotes: return "English Notes • Amatic SC"
        }
    }

    /// Exact OpenType PostScript name (Name ID 6) embedded in the bundled `.ttf` file.
    var postScriptName: String {
        switch self {
        case .arTitle: return "Lemonada-SemiBold"
        case .arSubtitle: return "PlaypenSansArabic-Regular"
        case .arNotes: return "Jomhuria-Regular"
        case .enNotes: return "AmaticSC-Bold"
        }
    }

    /// Bundled `.ttf` resource base filename (without extension).
    var resourceFileName: String {
        switch self {
        case .arTitle: return "Lemonada-SemiBold"
        case .arSubtitle: return "PlaypenSansArabic-Regular"
        case .arNotes: return "Jomhuria-Regular"
        case .enNotes: return "AmaticSC-Bold"
        }
    }

    /// Optical scale multiplier so fonts with compact x-heights (like Jomhuria or Amatic SC) read at
    /// comfortable visual parity when previewed at a nominal UI point size.
    var previewScaleMultiplier: CGFloat {
        switch self {
        case .arTitle: return 0.92
        case .arSubtitle: return 0.96
        case .arNotes: return 1.32
        case .enNotes: return 1.18
        }
    }

    /// Picks the best default approved font for `text` based on script coverage and writing direction.
    static func recommended(for text: String) -> BoardFontStyle {
        if containsArabicCharacters(text) || TextLayout.isRightToLeft(text) {
            return .arNotes
        }
        let candidate: BoardFontStyle = .enNotes
        if BoardFontRegistry.verifyGlyphSupport(for: text, style: candidate).isFullySupported {
            return candidate
        }
        return .arSubtitle
    }

    static func containsArabicCharacters(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF:
                return true
            default:
                continue
            }
        }
        return false
    }
}

struct FontGlyphSupportResult: Equatable {
    let style: BoardFontStyle
    let isFontLoaded: Bool
    let unsupportedCharacters: [Character]
    let suggestedAlternative: BoardFontStyle?

    var isFullySupported: Bool {
        isFontLoaded && unsupportedCharacters.isEmpty
    }

    var warningMessage: String? {
        if !isFontLoaded {
            return "تعذر تحميل الخط \(style.fontDisplayName) من حزمة التطبيق."
        }
        guard !unsupportedCharacters.isEmpty else { return nil }
        let sample = unsupportedCharacters.prefix(6).map(String.init).joined(separator: " ، ")
        let more = unsupportedCharacters.count > 6 ? " (+\(unsupportedCharacters.count - 6))" : ""
        return "خط \(style.fontDisplayName) (\(style.styleCode)) لا يدعم بعض الحروف مثل: \(sample)\(more). اختر خطًا متوافقًا لتجنب استبدال الحروف تلقائيًا."
    }
}

/// Registers bundled `.ttf` fonts via CoreText and verifies exact glyph support without silent fallback.
enum BoardFontRegistry {
    private final class BundleAnchor {}

    private static let registrationOnce: Void = {
        var candidateBundles: [Bundle] = [Bundle.main, Bundle(for: BundleAnchor.self)]
        for bundle in Bundle.allBundles where !candidateBundles.contains(bundle) {
            candidateBundles.append(bundle)
        }

        for style in BoardFontStyle.allCases {
            var foundURL: URL?
            for bundle in candidateBundles {
                if let url = bundle.url(forResource: style.resourceFileName, withExtension: "ttf") {
                    foundURL = url
                    break
                }
                if let url = bundle.url(forResource: style.resourceFileName, withExtension: "ttf", subdirectory: "Fonts") {
                    foundURL = url
                    break
                }
            }
            if let url = foundURL {
                _ = CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }()

    /// Ensures all 4 approved `.ttf` fonts are registered in-process with CoreText.
    static func registerBundledFonts() {
        _ = registrationOnce
    }

    /// Returns the exact `UIFont` for `style` at `size`, falling back to `Theme.handFont` only if missing.
    static func uiFont(for style: BoardFontStyle?, size: CGFloat) -> UIFont {
        registerBundledFonts()
        let safeSize = max(size, 1)
        guard let style else {
            return Theme.handFont(size: safeSize)
        }
        if let custom = UIFont(name: style.postScriptName, size: safeSize) {
            return custom
        }
        return Theme.handFont(size: safeSize)
    }

    /// Checks whether the bundled font file itself contains glyphs for every visible character in `text`,
    /// preventing CoreText/UIKit from silently substituting another system font without the user's knowledge.
    static func verifyGlyphSupport(for text: String, style: BoardFontStyle) -> FontGlyphSupportResult {
        registerBundledFonts()
        guard let uiFont = UIFont(name: style.postScriptName, size: 28) else {
            let fallback: BoardFontStyle? = style == .enNotes ? .arNotes : nil
            return FontGlyphSupportResult(
                style: style,
                isFontLoaded: false,
                unsupportedCharacters: [],
                suggestedAlternative: fallback
            )
        }
        let ctFont = uiFont as CTFont
        let actualPSName = CTFontCopyPostScriptName(ctFont) as String
        guard actualPSName == style.postScriptName else {
            return FontGlyphSupportResult(
                style: style,
                isFontLoaded: false,
                unsupportedCharacters: [],
                suggestedAlternative: .arNotes
            )
        }

        var unsupported: [Character] = []
        var seen = Set<Character>()

        for character in text {
            if shouldIgnoreForGlyphCheck(character) { continue }
            var utf16 = Array(String(character).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
            let mapped = CTFontGetGlyphsForCharacters(ctFont, &utf16, &glyphs, utf16.count)
            if !mapped || glyphs.contains(0) {
                if seen.insert(character).inserted {
                    unsupported.append(character)
                }
            }
        }

        var suggestion: BoardFontStyle?
        if !unsupported.isEmpty {
            for candidate in [BoardFontStyle.arNotes, .arSubtitle, .arTitle, .enNotes] where candidate != style {
                if isTextSupported(text, by: candidate) {
                    suggestion = candidate
                    break
                }
            }
        }

        return FontGlyphSupportResult(
            style: style,
            isFontLoaded: true,
            unsupportedCharacters: unsupported,
            suggestedAlternative: suggestion
        )
    }

    private static func isTextSupported(_ text: String, by style: BoardFontStyle) -> Bool {
        guard let uiFont = UIFont(name: style.postScriptName, size: 28) else { return false }
        let ctFont = uiFont as CTFont
        guard (CTFontCopyPostScriptName(ctFont) as String) == style.postScriptName else { return false }
        for character in text where !shouldIgnoreForGlyphCheck(character) {
            var utf16 = Array(String(character).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
            if !CTFontGetGlyphsForCharacters(ctFont, &utf16, &glyphs, utf16.count) || glyphs.contains(0) {
                return false
            }
        }
        return true
    }

    private static func shouldIgnoreForGlyphCheck(_ character: Character) -> Bool {
        if character.isWhitespace || character.isNewline { return true }
        for scalar in character.unicodeScalars {
            switch scalar.value {
            case 0x0000...0x001F, 0x007F...0x009F,
                 0x061C, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2069, 0xFEFF:
                continue
            default:
                return false
            }
        }
        return true
    }
}
