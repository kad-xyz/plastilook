import DwgAdapter
import DxfAdapter
import Foundation
import ModelCore
import PlasticityAdapter
import StepFormat
import ThreeMFFormat

/// Compiled into the app and both extensions, so that they agree on the formats.
enum AppFormats {
    static let registry = FormatRegistry([.plasticity, .step, .threeMF, .dxf, .dwg])

    /// Whether the user has switched off the format of this file. Does not open the file.
    static func isSwitchedOff(_ url: URL, _ defaults: UserDefaults = SharedSettings.defaults()) -> Bool {
        guard let format = registry.format(for: url) else { return false }
        return !FormatSetting.isEnabled(format, defaults)
    }

    /// Whether this process holds memory that is freed only when it ends.
    static var holdsLostMemory: Bool { DwgReader.lostBytes > 0 }

    /// nil if PlastiLook makes no thumbnail for this file. Does not open the file.
    static func thumbnailFormat(
        for url: URL, _ defaults: UserDefaults = SharedSettings.defaults()
    ) -> ModelFormat? {
        guard let format = registry.format(for: url), format.providesThumbnails,
              FormatSetting.isEnabled(format, defaults) else { return nil }
        return format
    }
}
