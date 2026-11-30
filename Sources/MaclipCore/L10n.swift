import Foundation

/// Localization helper that reads from the correct SPM resource bundle.
/// Required because String(localized:) defaults to Bundle.main,
/// but SPM resources live in Bundle.module. This is standard for SPM apps.
package enum L10n {
    /// Demo/screenshots pin the UI language explicitly — bundle localization
    /// negotiation ignores the argument domain, and the shots must match the
    /// zh-Hans design renders.
    package nonisolated(unsafe) static var forcedLanguage: String?

    package static func s(_ key: String) -> String {
        if let lang = forcedLanguage {
            // SwiftPM lowercases lproj directory names and path(forResource:)
            // is case-sensitive — try both spellings.
            for candidate in [lang, lang.lowercased()] {
                if let lproj = Bundle.module.path(forResource: candidate, ofType: "lproj"),
                   let strings = NSDictionary(contentsOfFile: lproj + "/Localizable.strings"),
                   let value = strings[key] as? String {
                    return value
                }
            }
        }
        // Direct table lookup — String(localized:) with a runtime key
        // returns the KEY when the value contains format specifiers, which
        // would leak raw keys for every formatted string. Callers apply
        // String(format:) themselves.
        return Bundle.module.localizedString(forKey: key, value: key, table: nil)
    }
}
