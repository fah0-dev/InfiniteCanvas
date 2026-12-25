import Foundation

/// The two directions the translator supports.
enum TranslationDirection: String, CaseIterable, Identifiable {
    case arabicToEnglish
    case englishToArabic

    var id: String { rawValue }

    var title: String {
        self == .arabicToEnglish ? "عربي → English" : "English → عربي"
    }

    var source: Locale.Language {
        Locale.Language(identifier: self == .arabicToEnglish ? "ar-AE" : "en-US")
    }

    var target: Locale.Language {
        Locale.Language(identifier: self == .arabicToEnglish ? "en-US" : "ar-AE")
    }

    /// Mostly Arabic text goes to English, everything else to Arabic.
    static func detect(_ text: String) -> TranslationDirection {
        TextLayout.isRightToLeft(text) ? .arabicToEnglish : .englishToArabic
    }
}
