import Foundation

public enum UILanguage: String, CaseIterable, Sendable {
    case en, ru
}

/// The interface language. English until the user picks another one, whatever the system language is.
/// Kept in the defaults of the app group, because the sandboxed preview extension reads it too.
public enum LanguageSetting {
    public static let key = "language"
    /// Info.plist key with the app group name. The name starts with the team ID, which only
    /// the build settings know.
    public static let appGroupInfoKey = "StepLookAppGroup"

    /// nil when the main bundle does not name the group, as in unit tests.
    public static var suiteName: String? {
        groupName(fromInfoValue: Bundle.main.object(forInfoDictionaryKey: appGroupInfoKey))
    }

    /// nil also when the build setting was left unexpanded or the team ID is empty.
    static func groupName(fromInfoValue value: Any?) -> String? {
        guard let name = value as? String,
              !name.isEmpty, !name.hasPrefix("."), !name.contains("$(")
        else { return nil }
        return name
    }

    public static func defaults() -> UserDefaults {
        suiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    public static func current(_ defaults: UserDefaults = LanguageSetting.defaults()) -> UILanguage {
        defaults.string(forKey: key).flatMap(UILanguage.init(rawValue:)) ?? .en
    }

    public static func set(
        _ language: UILanguage, _ defaults: UserDefaults = LanguageSetting.defaults()
    ) {
        defaults.set(language.rawValue, forKey: key)
    }
}
