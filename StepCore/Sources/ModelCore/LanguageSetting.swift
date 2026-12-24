import Foundation

public enum UILanguage: String, CaseIterable, Sendable {
    case en, ru
}

/// The interface language. English until the user picks another one, whatever the system language is.
/// Kept in the defaults of the app group, because the sandboxed preview extension reads it too.
public enum LanguageSetting {
    public static let key = "language"

    public static var suiteName: String? { SharedSettings.suiteName }

    public static func defaults() -> UserDefaults { SharedSettings.defaults() }

    public static func current(_ defaults: UserDefaults = LanguageSetting.defaults()) -> UILanguage {
        defaults.string(forKey: key).flatMap(UILanguage.init(rawValue:)) ?? .en
    }

    public static func set(
        _ language: UILanguage, _ defaults: UserDefaults = LanguageSetting.defaults()
    ) {
        defaults.set(language.rawValue, forKey: key)
    }
}
