import Foundation
import ModelCore
import simd

public struct ThreeMFReader: ModelReader {
    public init() {}

    /// The meshes in the file are ready, so `relativeDeflection` has no effect and the model is
    /// never approximate. A model that is damaged, too heavy to draw, or has nothing to draw, comes
    /// without parts and with the picture saved in the file; if there is no picture, an error is
    /// thrown.
    public func load(_ url: URL, options: MeshOptions, isCancelled: @Sendable () -> Bool) throws -> Model {
        try ThreeMFLoader.load(url, options: options, isCancelled: isCancelled)
    }
}

extension ModelFormat {
    /// `contentTypes` repeats `QLSupportedContentTypes` in the Info.plist of the extensions.
    /// The system has no type for 3MF, so programs declare their own.
    public static let threeMF = ModelFormat(
        id: "3mf",
        displayName: "3MF (.3mf)",
        contentTypes: ["local.plastilook.3mf", "com.bambulab.3mf", "com.shapr3d.3d-manufacturing.3mf"],
        fileExtensions: ["3mf"],
        providesThumbnails: true,
        enabledByDefault: true,
        reader: ThreeMFReader())
}

private enum ThreeMFLoader {
    private static let relationshipsPath = "_rels/.rels"
    private static let defaultModelPath = "3D/3dmodel.model"
    /// The standard one first, then the one of Bambu Studio.
    private static let picturePaths = ["Metadata/thumbnail.png", "Metadata/plate_1.png"]
    /// Far more than a picture of a model needs.
    private static let maxPictureBytes = 32 * 1024 * 1024

    static func load(_ url: URL, options: MeshOptions, isCancelled: () -> Bool) throws -> Model {
        if isCancelled() { throw ModelError.cancelled }
        let data = try read(url, maxBytes: options.maxFileBytes)
        var archive: ZipArchive
        do { archive = try ZipArchive(data: data) } catch { throw modelError(error) }
        let rootPath = try rootModelPath(in: &archive, isCancelled: isCancelled)

        var model = Model(parts: [], boundsMin: .zero, boundsMax: .zero, partCount: 0, isApproximate: false)
        do {
            try fill(&model, from: &archive, rootPath: rootPath, options: options, isCancelled: isCancelled)
            return model
        } catch {
            let error = modelError(error)
            guard let reason = fallbackReason(error), let picture = savedPicture(in: data) else { throw error }
            model.parts = []
            model.partCount = 0
            model.fallbackImage = picture
            model.fallbackReason = reason
            return model
        }
    }

    // MARK: - File

    private static func read(_ url: URL, maxBytes: Int64) throws -> Data {
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let size = try file.seekToEnd()
            if size == 0 { throw ModelError.empty }
            if size > UInt64(max(maxBytes, 0)) { throw ModelError.tooLarge }
            return try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw modelError(error)
        }
    }

    private static func modelError(_ error: any Error) -> ModelError {
        switch error {
        case let error as ModelError: error
        case ZipError.notZip: .wrongFormat
        case ZipError.limitExceeded: .tooLarge
        default: .damaged
        }
    }

    /// An archive without a model is not a 3MF file.
    private static func rootModelPath(in archive: inout ZipArchive, isCancelled: () -> Bool) throws -> String {
        if let path = try declaredModelPath(in: &archive, isCancelled: isCancelled), archive.contains(path) {
            return path
        }
        guard archive.contains(defaultModelPath) else { throw ModelError.wrongFormat }
        return defaultModelPath
    }

    /// nil if the relationships cannot be read or have no model: it may still be in its usual place.
    private static func declaredModelPath(
        in archive: inout ZipArchive, isCancelled: () -> Bool
    ) throws -> String? {
        do {
            let data = try archive.read(relationshipsPath)
            let path = try ThreeMFRelationshipsParser.modelPath(in: data, isCancelled: isCancelled)
            return path.flatMap(ThreeMFPath.normalized)
        } catch ModelError.cancelled {
            throw ModelError.cancelled
        } catch {
            return nil
        }
    }

    /// The parsed text is let go at once, it may take half a gigabyte.
    private static func readPart(
        _ path: String, from archive: inout ZipArchive, budget: inout ThreeMFBudget, isCancelled: () -> Bool
    ) throws -> ThreeMFModelPart {
        if isCancelled() { throw ModelError.cancelled }
        return try autoreleasepool {
            try ThreeMFModelParser.parse(archive.read(path), budget: &budget, isCancelled: isCancelled)
        }
    }

    // MARK: - Fallback

    /// nil for errors that no picture can help with.
    private static func fallbackReason(_ error: ModelError) -> FallbackReason? {
        switch error {
        case .empty: .empty
        case .tooLarge: .tooLarge
        case .damaged: .damaged
        case .wrongFormat, .cancelled: nil
        }
    }

    /// Opens the archive again: the model may have used up the limits of the first one.
    private static func savedPicture(in data: Data) -> Data? {
        var limits = ZipLimits()
        limits.maxEntryBytes = maxPictureBytes
        guard var archive = try? ZipArchive(data: data, limits: limits) else { return nil }
        for path in picturePaths {
            if let picture = try? archive.read(path), SavedPicture.isUsable(picture) {
                // A stored entry is a slice that would keep the whole file.
                return Data(picture)
            }
        }
        return nil
    }

    // MARK: - Model

    /// What is known about the model stays in it even if an error is thrown.
    private static func fill(
        _ model: inout Model, from archive: inout ZipArchive, rootPath: String, options: MeshOptions,
        isCancelled: () -> Bool
    ) throws {
        var budget = ThreeMFBudget(maxTriangles: options.hardTriangleLimit)
        let root = try readPart(rootPath, from: &archive, budget: &budget, isCancelled: isCancelled)
        model.sourceLine = root.application.flatMap(sourceLine)

        var assembler = ThreeMFAssembler(maxTriangles: options.hardTriangleLimit)
        defer { model.unreadPartCount += assembler.unreadCount }
        try assembler.addBuild(of: root, at: rootPath, isCancelled: isCancelled) { path in
            do {
                return try readPart(path, from: &archive, budget: &budget, isCancelled: isCancelled)
            } catch {
                // One bad part does not spoil the others, unlike a limit or a cancellation.
                let error = modelError(error)
                if error == .damaged { return nil }
                throw error
            }
        }

        var low = SIMD3(repeating: Float.infinity), high = -low
        var vertexCount = 0, edgePointCount = 0
        // Each line is an array of its own, so edges take far more memory than triangles.
        // A model with too many is still drawn, without any.
        var hasEdges = true
        for occurrence in assembler.occurrences {
            if isCancelled() { throw ModelError.cancelled }
            let limits = ThreeMFMesher.Limits(
                parts: ThreeMFAssembler.maxParts - model.parts.count,
                vertices: options.hardTriangleLimit - vertexCount,
                edgePoints: hasEdges ? options.maxTriangles - edgePointCount : nil)
            guard limits.parts > 0 else { throw ModelError.tooLarge }
            // The unit of the root counts for the whole file.
            guard let mesh = try ThreeMFMesher.mesh(
                occurrence, millimetersInUnit: root.millimetersInUnit, limits: limits, isCancelled: isCancelled)
            else {
                model.unreadPartCount += 1
                continue
            }
            if mesh.hasTooManyEdges {
                hasEdges = false
                for i in model.parts.indices { model.parts[i].edges = [] }
            }
            for part in mesh.parts {
                vertexCount += part.positions.count
                edgePointCount += 2 * part.edges.count
            }
            model.parts += mesh.parts
            model.partCount += 1
            low = simd_min(low, mesh.low)
            high = simd_max(high, mesh.high)
        }
        guard !model.parts.isEmpty else {
            throw model.unreadPartCount + assembler.unreadCount > 0 ? ModelError.damaged : ModelError.empty
        }
        model.boundsMin = SIMD3<Double>(low)
        model.boundsMax = SIMD3<Double>(high)
    }

    /// The file may hold a text of any length here, the badge has room for one short line.
    private static func sourceLine(_ application: String) -> String? {
        let line = application.split(whereSeparator: \.isNewline).first ?? ""
        let text = line.trimmingCharacters(in: .whitespaces).prefix(80)
        return text.isEmpty ? nil : String(text)
    }
}
