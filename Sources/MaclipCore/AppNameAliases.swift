import Foundation

/// Only short application names use ICU aliases. This is not a record search
/// backend: content matching and alternate pronunciations belong to fzfp.
package enum AppNameAliases {
    package static func full(_ name: String) -> String {
        let latin = name.applyingTransform(.mandarinToLatin, reverse: false) ?? name
        return latin.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { !$0.isWhitespace }
    }
    package static func initials(_ name: String) -> String {
        name.filter { !$0.isWhitespace }.map { full(String($0)).prefix(1) }.joined()
    }
}
