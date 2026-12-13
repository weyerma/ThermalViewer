import Foundation

/// Minimal localisation: German if the preferred system language (or the per-app
/// language setting) is German, English otherwise.
enum Lang {
    static let isGerman: Bool = {
        let first = Locale.preferredLanguages.first ?? "en"
        return first.lowercased().hasPrefix("de")
    }()
}

@inline(__always)
func tr(_ en: String, _ de: String) -> String { Lang.isGerman ? de : en }
