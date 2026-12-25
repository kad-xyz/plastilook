import DwgFormat
import DxfAdapter
import Foundation
import ModelCore

/// Turns the drawing into DXF and draws that.
public struct DwgReader: ModelReader {
    /// `DwgConverter.dxf`, or something else in tests.
    typealias Convert = @Sendable (
        _ data: Data, _ limits: DwgLimits, _ failsafe: Bool, _ isCancelled: () -> Bool, _ willStart: () -> Void
    ) throws -> DwgConversion

    /// Any larger file is refused, whatever the options allow: the memory a drawing takes grows with it.
    static let maxFileBytes: Int64 = 12 * 1024 * 1024

    var convert: Convert = {
        try DwgConverter.dxf(from: $0, limits: $1, failsafe: $2, isCancelled: $3, willStart: $4)
    }

    /// What conversions that ran out of memory or time hold until the process ends. Other drawings have less.
    public static var lostBytes: Int { DwgConverter.abandonedBytes }

    public init() {}

    /// A drawing that is damaged, protected with a password, of an unknown version, too heavy to draw, or
    /// has nothing to draw, comes without parts and with the picture saved in the file; if there is no
    /// picture, an error is thrown.
    ///
    /// Waits while another drawing is converted. A conversion that has begun does not stop when the load is
    /// cancelled, but ends within the time of its limits.
    public func load(_ url: URL, options: MeshOptions, isCancelled: @Sendable () -> Bool) throws -> Model {
        if isCancelled() { throw ModelError.cancelled }
        let maxBytes = min(options.maxFileBytes, Self.maxFileBytes)
        let (data, isTooLarge) = try Self.read(url, maxBytes: maxBytes)
        // Only the picture is read.
        if isTooLarge { return try DxfModelBuilder.fallback(.tooLarge, Self.savedPicture(in: data)) }

        var conversion: DwgConversion
        do {
            conversion = try convert(data, options: options, isCancelled: isCancelled)
        } catch {
            return try DxfModelBuilder.fallback(error, Self.savedPicture(in: data))
        }
        // There was something to draw.
        if conversion.entities == 0, conversion.skippedRecords > 0 {
            return try DxfModelBuilder.fallback(.damaged, Self.savedPicture(in: data))
        }
        // The builder frees the text as soon as it is read, if this is the only reference.
        let text = conversion.dxf
        conversion.dxf = Data()
        var model = try DxfModelBuilder.model(
            fromDxf: consume text, extraUnread: conversion.skippedRecords, version: Self.version(of: data),
            options: options, picture: Self.savedPicture(in: data), isCancelled: isCancelled)
        if let line = model.sourceLine, line.hasPrefix("DXF ") {
            model.sourceLine = "DWG " + line.dropFirst(4)
        }
        return model
    }

    /// The DXF may have a later one: R12 is written as R13.
    static func version(of data: Data) -> String {
        let version = String(decoding: data.prefix(6), as: UTF8.self)
        return version == "AD1009" ? "AC1009" : version
    }

    static func limits(for options: MeshOptions) -> DwgLimits {
        options.detailFloor > 0 ? .thumbnail : .preview
    }

    /// What can be read of a damaged drawing, if it cannot be read whole.
    private func convert(
        _ data: Data, options: MeshOptions, isCancelled: () -> Bool
    ) throws(ModelError) -> DwgConversion {
        do {
            var limits = Self.limits(for: options)
            for failsafe in [false, true] {
                if isCancelled() { throw ModelError.cancelled }
                // The wait for other drawings does not count.
                var start = ContinuousClock.now
                let result = Result { try convert(data, limits, failsafe, isCancelled, { start = .now }) }
                // Before the error: nobody waits for the picture any more.
                if isCancelled() { throw ModelError.cancelled }
                if !failsafe, case .failure(DwgError.damaged) = result {
                    // Both share the time. The second takes about as long as the first: without so much
                    // time left it would only be abandoned.
                    let used = Int((ContinuousClock.now - start) / .milliseconds(1))
                    limits.maxMilliseconds -= used
                    if limits.maxMilliseconds >= used { continue }
                }
                return try result.get()
            }
            throw ModelError.damaged
        } catch let error as ModelError {
            throw error
        } catch DwgError.wrongFormat {
            throw .wrongFormat
        } catch DwgError.tooLarge {
            throw .tooLarge
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw .damaged
        }
    }

    // MARK: - File

    /// The whole file in memory. A mapped one could be cut by another program while it is converted,
    /// which would end this process. If it is too large it is mapped, for a look at the picture.
    private static func read(_ url: URL, maxBytes: Int64) throws -> (data: Data, isTooLarge: Bool) {
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let size = try file.seekToEnd()
            if size == 0 { throw ModelError.empty }
            try file.seek(toOffset: 0)
            guard DwgConverter.isDwg(try file.read(upToCount: 6) ?? Data()) else { throw ModelError.wrongFormat }
            let limit = Int(max(maxBytes, 0))
            if size <= UInt64(limit) {
                try file.seek(toOffset: 0)
                // One more shows that the file has grown.
                let data = try file.read(upToCount: limit + 1) ?? Data()
                if data.count <= limit { return (data, false) }
            }
            return (try Data(contentsOf: url, options: .alwaysMapped), true)
        } catch let error as ModelError {
            throw error
        } catch {
            throw ModelError.damaged
        }
    }

    /// The converter returns a whole file, BMP or PNG, of 16 MB at most.
    private static func savedPicture(in data: Data) -> Data? {
        DwgConverter.preview(in: data).flatMap { SavedPicture.isUsable($0) ? $0 : nil }
    }
}

extension ModelFormat {
    /// `contentTypes` repeats `QLSupportedContentTypes` in the Info.plist of the extensions.
    /// The system has no type for DWG, so programs declare their own:
    /// AutoCAD, Open CAD Studio and CADCraft.
    public static let dwg = ModelFormat(
        id: "dwg",
        displayName: "DWG (.dwg)",
        contentTypes: [
            "local.plastilook.dwg", "com.autodesk.autocad.dwg", "com.autodesk.dwg",
            "ai.storyteller.cadcraft.dwg",
        ],
        fileExtensions: ["dwg"],
        providesThumbnails: true,
        enabledByDefault: true,
        // The same as for DXF, except for the size of the file: a DWG is several times smaller.
        thumbnailOptions: MeshOptions(
            relativeDeflection: 0.0005,
            maxTriangles: MeshOptions.thumbnail.maxTriangles, maxFileBytes: 4 * 1024 * 1024,
            detailFloor: 1.0 / 1024),
        thumbnailTimeLimit: 5,
        reader: DwgReader())
}
