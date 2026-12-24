import Foundation

/// Which formats PlastiLook previews and draws thumbnails for. The extensions ask on every request
/// and decline the files of a format that is off.
public enum FormatSetting {
    private static func key(_ format: ModelFormat) -> String { "format.\(format.id).enabled" }

    /// The default of the format until the user touches its switch.
    public static func isEnabled(
        _ format: ModelFormat, _ defaults: UserDefaults = SharedSettings.defaults()
    ) -> Bool {
        defaults.object(forKey: key(format)) as? Bool ?? format.enabledByDefault
    }

    public static func set(
        _ format: ModelFormat, enabled: Bool, _ defaults: UserDefaults = SharedSettings.defaults()
    ) {
        defaults.set(enabled, forKey: key(format))
    }
}
