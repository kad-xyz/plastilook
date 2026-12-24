import Foundation
import ModelCore

public struct StepReader: ModelReader {
    public init() {}

    public func load(_ url: URL, options: MeshOptions, isCancelled: @Sendable () -> Bool) throws -> Model {
        try StepLoader.load(url, options: options, isCancelled: isCancelled)
    }
}

extension ModelFormat {
    /// `contentTypes` repeats `QLSupportedContentTypes` in the Info.plist of both extensions.
    public static let step = ModelFormat(
        id: "step",
        displayName: "STEP (.step, .stp)",
        contentTypes: ["com.shapr3d.step", "com.bambulab.step", "local.plastilook.step"],
        fileExtensions: ["step", "stp"],
        providesThumbnails: true,
        enabledByDefault: true,
        reader: StepReader())
}
