import DrawingModel
import DrawingRender
import DxfFormat
import Foundation
import ModelCore

public struct DxfReader: ModelReader {
    public init() {}

    /// A drawing that is damaged, too heavy to draw, or has nothing to draw, comes without parts and
    /// with the picture saved in the file; if there is no picture, an error is thrown.
    public func load(_ url: URL, options: MeshOptions, isCancelled: @Sendable () -> Bool) throws -> Model {
        try DxfLoader.load(url, options: options, isCancelled: isCancelled)
    }

    /// A thumbnail has half of the line vertices of a preview, so half of the memory is enough.
    static func limits(for options: MeshOptions) -> DxfLimits {
        var limits = DxfLimits()
        if options.detailFloor > 0 { limits.maxKeptBytes /= 2 }
        return limits
    }
}

extension ModelFormat {
    /// `contentTypes` repeats `QLSupportedContentTypes` in the Info.plist of the extensions.
    /// The system has no type for DXF, so programs declare their own.
    public static let dxf = ModelFormat(
        id: "dxf",
        displayName: "DXF (.dxf)",
        contentTypes: ["local.plastilook.dxf", "org.libreoffice.dxf-document", "com.shapr3d.dxf"],
        fileExtensions: ["dxf"],
        providesThumbnails: true,
        enabledByDefault: true,
        // The largest thumbnail has 1024 pixels: smaller details would not be seen, and curves are
        // off by half a pixel. The common value for models makes corners of circles visible.
        thumbnailOptions: MeshOptions(
            relativeDeflection: 0.0005,
            maxTriangles: MeshOptions.thumbnail.maxTriangles, maxFileBytes: 40 * 1024 * 1024,
            detailFloor: 1.0 / 1024),
        thumbnailTimeLimit: 5,
        reader: DxfReader())
}

private enum DxfLoader {
    /// Where the picture is looked for: its section is the last one. Far more than it needs, and a
    /// file of any size takes no more time or memory than this.
    private static let maxTailBytes = 16 * 1024 * 1024

    static func load(_ url: URL, options: MeshOptions, isCancelled: () -> Bool) throws -> Model {
        if isCancelled() { throw ModelError.cancelled }
        let (data, isTooLarge) = try read(url, maxBytes: options.maxFileBytes)
        // Only the end of the file is read.
        if isTooLarge { return try fallback(.tooLarge, savedPicture(in: data)) }

        let result: DxfReadResult
        do {
            result = try DxfParser.read(data, limits: DxfReader.limits(for: options), isCancelled: isCancelled)
        } catch {
            return try fallback(modelError(error), savedPicture(in: data))
        }
        do {
            return try DrawingRenderer.model(
                from: result.drawing, unreadInModelSpace: result.unreadInModelSpace,
                unreadInBlocks: result.unreadInBlocks, options: options, isCancelled: isCancelled)
        } catch {
            var error = modelError(error)
            // There may be something to draw, only not among what could be read.
            if error == .empty, result.isTruncated { error = .damaged }
            return try fallback(error, savedPicture(in: data))
        }
    }

    // MARK: - File

    private static func read(_ url: URL, maxBytes: Int64) throws -> (data: Data, isTooLarge: Bool) {
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let size = try file.seekToEnd()
            if size == 0 { throw ModelError.empty }
            let isTooLarge = size > UInt64(max(maxBytes, 0))
            // On a volume that may go away, `mappedIfSafe` would read all of a file of any size.
            let options: Data.ReadingOptions = isTooLarge ? .alwaysMapped : .mappedIfSafe
            return (try Data(contentsOf: url, options: options), isTooLarge)
        } catch {
            throw modelError(error)
        }
    }

    private static func modelError(_ error: any Error) -> ModelError {
        switch error {
        case let error as ModelError: error
        case DxfError.wrongFormat: .wrongFormat
        case DxfError.cancelled: .cancelled
        default: .damaged
        }
    }

    // MARK: - Saved picture

    /// Throws the error if there is no picture, or if none can help.
    private static func fallback(_ error: ModelError, _ picture: @autoclosure () -> Data?) throws -> Model {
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

    private static func savedPicture(in data: Data) -> Data? {
        guard data.count > maxTailBytes else { return DxfParser.thumbnail(in: data).flatMap(usablePicture) }
        // The end alone has to look like a DXF of the same kind.
        let signature = Data("AutoCAD Binary DXF\r\n\u{1A}\0".utf8)
        let start = data.starts(with: signature) ? signature : Data("0\n".utf8)
        return DxfParser.thumbnail(in: start + data.suffix(maxTailBytes)).flatMap(usablePicture)
    }

    /// DXF has a bitmap without the header of a BMP file.
    private static func usablePicture(_ stored: Data) -> Data? {
        guard let picture = bitmapFile(stored), SavedPicture.isUsable(picture) else { return nil }
        return picture
    }

    /// Puts the 14 bytes of the file header before the bitmap; nil if its own header makes no sense.
    private static func bitmapFile(_ bitmap: Data) -> Data? {
        let bytes = [UInt8](bitmap.prefix(40))
        guard bytes.count == 40 else { return nil }
        func integer(at offset: Int, bytes count: Int) -> Int {
            (0..<count).reduce(0) { $0 | Int(bytes[offset + $1]) << (8 * $1) }
        }
        let headerSize = integer(at: 0, bytes: 4)
        let bitCount = integer(at: 14, bytes: 2)
        let compression = integer(at: 16, bytes: 4)
        let colorCount = integer(at: 32, bytes: 4)
        guard headerSize >= 40 else { return nil }

        // Between the header and the pixels: the masks, which longer headers include, and the palette.
        let maskSize = headerSize == 40 ? (compression == 3 ? 12 : compression == 6 ? 16 : 0) : 0
        let paletteCount = colorCount == 0 && (1...8).contains(bitCount) ? 1 << bitCount : colorCount
        let pixelOffset = 14 + headerSize + maskSize + 4 * paletteCount
        let fileSize = 14 + bitmap.count
        guard pixelOffset < fileSize, let size = UInt32(exactly: fileSize) else { return nil }

        var file = Data("BM".utf8)
        for value in [size, 0, UInt32(pixelOffset)] {
            withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        return file + bitmap
    }
}
