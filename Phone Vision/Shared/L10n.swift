import Foundation

extension String {
    /// This text looked up in the string catalog (Localizable.xcstrings) at run time.
    ///
    /// For text that is only known when the app runs (enum raw values, names in a table): string
    /// literals in `Text`, `Button`… and `String(localized:)` are found by the compiler; these are
    /// not, so their keys are added to the catalog by hand. Text with no entry is shown as it is.
    var loc: String { String(localized: String.LocalizationValue(self)) }
}

/// Languages the app is translated into, and the one chosen in Ajustes › General.
enum AppLanguage: String, CaseIterable, Identifiable {
    /// Follow the language of the Mac or the iPhone (macOS/iOS pick the first of the user's
    /// preferred languages that the app has).
    case system
    case es
    case en

    var id: String { rawValue }

    /// Each language is written in its own language, so it can be found whatever the app shows.
    var name: String {
        switch self {
        case .system: return String(localized: "Automático (idioma del sistema)")
        case .es: return "Español"
        case .en: return "English"
        }
    }

    /// The per-app language override macOS reads at launch (`AppleLanguages` in our domain).
    static var chosen: AppLanguage {
        get {
            guard let list = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] as? [String],
                  let first = list.first else { return .system }
            return first.hasPrefix("en") ? .en : first.hasPrefix("es") ? .es : .system
        }
        set {
            if newValue == .system {
                UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            } else {
                UserDefaults.standard.set([newValue.rawValue], forKey: "AppleLanguages")
            }
        }
    }

    /// The language the app is showing right now (from the bundle's resolved localization).
    static var current: AppLanguage {
        Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true ? .en : .es
    }
}
