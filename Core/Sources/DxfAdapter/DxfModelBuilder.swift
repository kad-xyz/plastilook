import DrawingRender
import DxfFormat
import Foundation
import ModelCore

/// From the text of a DXF file to a model: for DXF itself, and for formats that are converted to it.
public enum DxfModelBuilder {
    /// `extraUnread` is what was lost before the DXF was written: records of any kind, not only entities.
    /// It is added to the entities in the model space that cannot be read. `version` is the code of the
    /// format, for a DXF that has another one than the file it was made from. `picture` is called only if
    /// the drawing cannot be drawn.
    ///
    /// The text is given up before the drawing is rendered, which takes much memory itself. It is freed
    /// then if the caller has no reference to it either.
    public static func model(
        fromDxf data: consuming Data, extraUnread: Int, version: String? = nil, options: MeshOptions,
        picture: @autoclosure () -> Data?, isCancelled: () -> Bool
    ) throws -> Model {
        var result: DxfReadResult
        do {
            result = try DxfParser.read(data, limits: DxfReader.limits(for: options), isCancelled: isCancelled)
        } catch {
            return try fallback(modelError(error), picture())
        }
        _ = consume data
        if let version { result.drawing.header.formatVersion = version }
        do {
            return try DrawingRenderer.model(
                from: result.drawing, unreadInModelSpace: result.unreadInModelSpace + extraUnread,
                unreadInBlocks: result.unreadInBlocks, options: options, isCancelled: isCancelled)
        } catch {
            var error = modelError(error)
            // There may be something to draw, only not among what could be read.
            if error == .empty, result.isTruncated { error = .damaged }
            return try fallback(error, picture())
        }
    }

    /// A model without parts, with the picture saved in the file. `picture` has to be usable as it is.
    /// Throws the error if there is no picture, or if none can help.
    public static func fallback(_ error: ModelError, _ picture: @autoclosure () -> Data?) throws -> Model {
        let reason: FallbackReason
        switch error {
        case .empty: reason = .empty
        case .tooLarge: reason = .tooLarge
        case .damaged: reason = .damaged
        case .wrongFormat, .cancelled: throw error
        }
        guard let picture = picture() else { throw error }
        return Model(
            parts: [], boundsMin: .zero, boundsMax: .zero, partCount: 0, isApproximate: false,
            fallbackImage: picture, fallbackReason: reason)
    }

    static func modelError(_ error: any Error) -> ModelError {
        switch error {
        case let error as ModelError: error
        case DxfError.wrongFormat: .wrongFormat
        case DxfError.cancelled: .cancelled
        default: .damaged
        }
    }
}
