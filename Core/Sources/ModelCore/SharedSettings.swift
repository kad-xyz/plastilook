import Foundation
import os

/// The defaults of the app group: written by the app, read by its sandboxed extensions too.
public enum SharedSettings {
    /// Info.plist key with the app group name. The name starts with the team ID, which only
    /// the build settings know.
    public static let appGroupInfoKey = "PlastiLookAppGroup"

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

    /// The standard defaults if there is no group: every setting then has its default value.
    public static func defaults() -> UserDefaults {
        if let suite = suiteName.flatMap({ UserDefaults(suiteName: $0) }) { return suite }
        _ = reportMissingGroup
        return .standard
    }

    /// Runs once in a process. Silent outside the app and its extensions, where no group is expected.
    private static let reportMissingGroup: Void = {
        guard let bundle = Bundle.main.bundleIdentifier, bundle.hasPrefix("local.plastilook.app") else { return }
        Logger(subsystem: bundle, category: "settings")
            .error("The app group is unavailable, the settings of the app have no effect here")
    }()
}
