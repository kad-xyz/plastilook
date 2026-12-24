import ModelCore
import StepFormat

/// Compiled into the app and both extensions, so that they agree on the formats.
enum AppFormats {
    static let registry = FormatRegistry([.step])
}
