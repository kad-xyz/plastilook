import Foundation
import ModelCore
import PlasticityAdapter
import StepFormat

/// Compiled into the app and both extensions, so that they agree on the formats.
enum AppFormats {
    static let registry = FormatRegistry([.step, .plasticity])

    /// Whether the user has switched off the format of this file. Does not open the file.
    static func isSwitchedOff(_ url: URL, _ defaults: UserDefaults = SharedSettings.defaults()) -> Bool {
        guard let format = registry.format(for: url) else { return false }
        return !FormatSetting.isEnabled(format, defaults)
    }

    /// nil if StepLook makes no thumbnail for this file. Does not open the file.
    static func thumbnailFormat(
        for url: URL, _ defaults: UserDefaults = SharedSettings.defaults()
    ) -> ModelFormat? {
        guard let format = registry.format(for: url), format.providesThumbnails,
              FormatSetting.isEnabled(format, defaults) else { return nil }
        return format
    }
}
