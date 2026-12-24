import Foundation
import UniformTypeIdentifiers

/// Reads files of one format.
public protocol ModelReader: Sendable {
    /// Blocks until the model is ready; do not call on the main thread.
    /// `isCancelled` may be polled from several threads; once it returns true,
    /// `ModelError.cancelled` is thrown.
    func load(_ url: URL, options: MeshOptions, isCancelled: @Sendable () -> Bool) throws -> Model
}

public struct ModelFormat: Sendable, Identifiable {
    public var id: String
    /// Shown to the user, with the file extensions.
    public var displayName: String
    /// The display name without the extensions in brackets.
    public var shortName: String {
        displayName.components(separatedBy: " (")[0]
    }
    /// Uniform type identifiers.
    public var contentTypes: [String]
    /// Lowercase, without the dot.
    public var fileExtensions: [String]
    public var providesThumbnails: Bool
    /// The limits depend on how fast the format is read.
    public var thumbnailOptions: MeshOptions
    public var enabledByDefault: Bool
    public var reader: any ModelReader

    public init(
        id: String,
        displayName: String,
        contentTypes: [String],
        fileExtensions: [String],
        providesThumbnails: Bool,
        enabledByDefault: Bool,
        thumbnailOptions: MeshOptions = .thumbnail,
        reader: any ModelReader
    ) {
        self.id = id
        self.displayName = displayName
        self.contentTypes = contentTypes
        self.fileExtensions = fileExtensions
        self.providesThumbnails = providesThumbnails
        self.thumbnailOptions = thumbnailOptions
        self.enabledByDefault = enabledByDefault
        self.reader = reader
    }
}

/// The order of the formats is their priority: if two of them claim a type or an extension, the
/// first one gets the file.
public struct FormatRegistry: Sendable {
    public let formats: [ModelFormat]

    public init(_ formats: [ModelFormat]) {
        self.formats = formats
    }

    /// Looks for the content type first, then for the extension of the file name: another app may
    /// have given the extension a type of its own. Types are compared as identifiers: a type that
    /// only conforms to a listed one does not match.
    public func format(for url: URL, contentType: String?) -> ModelFormat? {
        if let contentType, let format = formats.first(where: { $0.contentTypes.contains(contentType) }) {
            return format
        }
        let fileExtension = url.pathExtension.lowercased()
        return formats.first { $0.fileExtensions.contains(fileExtension) }
    }

    /// Takes the content type from the file system.
    public func format(for url: URL) -> ModelFormat? {
        let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
        return format(for: url, contentType: type?.identifier)
    }
}
