import Foundation
import ImageIO
import ModelCore
import PlasticityFormat
import simd
import UniformTypeIdentifiers

public struct PlasticityReader: ModelReader {
    public init() {}

    /// The meshes in the file are ready, so `relativeDeflection` has no effect and the model is
    /// never approximate. A model that is too heavy to draw, or has nothing to draw, comes without
    /// parts and with the picture saved in the file; if there is no picture, an error is thrown.
    public func load(_ url: URL, options: MeshOptions, isCancelled: @Sendable () -> Bool) throws -> Model {
        try PlasticityLoader.load(url, options: options, isCancelled: isCancelled)
    }
}

extension ModelFormat {
    /// `contentTypes` repeats `QLSupportedContentTypes` in the Info.plist of the preview extension.
    /// Plasticity has a thumbnail extension of its own.
    public static let plasticity = ModelFormat(
        id: "plasticity",
        displayName: "Plasticity (.plasticity)",
        contentTypes: ["com.plasticity.document"],
        fileExtensions: ["plasticity"],
        providesThumbnails: false,
        enabledByDefault: true,
        reader: PlasticityReader())
}

private enum PlasticityLoader {
    /// The largest real file has 114 KB of JSON. The parsed tree takes several times its size.
    private static let maxJSONBytes = 16 * 1024 * 1024
    /// Every part becomes scene nodes of its own, however small it is. 8,000 cubes are shown in
    /// a second, 32,000 leave the view black for 20. The largest real file has 123 parts.
    private static let maxInstances = 10_000
    private static let millimetersInMeter: Float = 1000

    static func load(_ url: URL, options: MeshOptions, isCancelled: () -> Bool) throws -> Model {
        if isCancelled() { throw ModelError.cancelled }
        let document = try read(url, maxBytes: options.maxFileBytes, isCancelled: isCancelled)
        let instances = document.instances.filter { !document.meshes[$0.meshIndex].indices.isEmpty }

        var parts: [Part] = []
        var unread = document.skipped.reduce(0) { $0 + $1.missingParts }
        var low = SIMD3(repeating: Float.infinity), high = -low
        let isTooHeavy = isTooHeavy(instances, of: document.meshes, maxTriangles: options.hardTriangleLimit)
        if !isTooHeavy {
            // Each line is an array of its own, so edges take far more memory than triangles.
            // A model with too many is still drawn, without any.
            let edgeVertexCount = instances.reduce(0) { $0 + document.meshes[$1.meshIndex].edgeVertices.count }
            let hasEdges = edgeVertexCount <= options.maxTriangles
            // By mesh, and only for meshes that are drawn: one without triangles may hold millions of lines.
            var linesOfMesh: [Int: [[SIMD3<Float>]]] = [:]
            parts.reserveCapacity(instances.count)
            for instance in instances {
                if isCancelled() { throw ModelError.cancelled }
                let mesh = document.meshes[instance.meshIndex]
                let lines = linesOfMesh[instance.meshIndex] ?? (hasEdges ? polylines(mesh.edgeVertices) : [])
                linesOfMesh[instance.meshIndex] = lines
                guard let (part, partLow, partHigh) = part(instance, mesh, lines) else {
                    unread += 1
                    continue
                }
                parts.append(part)
                low = simd_min(low, partLow)
                high = simd_max(high, partHigh)
            }
        }

        let image = document.thumbnailPNG.flatMap { isPicture($0) ? $0 : nil }
        var fallbackReason: FallbackReason?
        if parts.isEmpty {
            let reason: FallbackReason = isTooHeavy ? .tooLarge : unread > 0 ? .damaged : .empty
            guard image != nil else { throw reason.error }
            fallbackReason = reason
            (low, high) = (.zero, .zero)
        }
        return Model(
            parts: parts,
            boundsMin: SIMD3<Double>(low),
            boundsMax: SIMD3<Double>(high),
            partCount: parts.count,
            isApproximate: false,
            displayUnit: displayUnit(document.lengthUnit),
            initialView: document.camera.flatMap(initialView),
            sourceLine: document.generator.flatMap(sourceLine),
            fallbackImage: image,
            fallbackReason: fallbackReason,
            unreadPartCount: unread)
    }

    // MARK: - File

    private static func read(_ url: URL, maxBytes: Int64, isCancelled: () -> Bool) throws -> PlasticityDocument {
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let size = try file.seekToEnd()
            if size == 0 { throw ModelError.empty }
            if size > UInt64(max(maxBytes, 0)) { throw ModelError.tooLarge }

            let limits = PlasticityLimits(maxFileBytes: maxBytes, maxJSONBytes: maxJSONBytes)
            return try PlasticityFile.read(url, limits: limits, isCancelled: isCancelled)
        } catch let error as ModelError {
            throw error
        } catch let error as PlasticityError {
            switch error {
            case .notPlasticity, .unsupportedContainerVersion: throw ModelError.wrongFormat
            case .truncated, .corrupt: throw ModelError.damaged
            case .limitExceeded: throw ModelError.tooLarge
            case .cancelled: throw ModelError.cancelled
            }
        } catch {
            throw ModelError.damaged
        }
    }

    /// The reader counts each mesh once, but every instance gets its own copy here.
    private static func isTooHeavy(
        _ instances: [PlasticityInstance], of meshes: [PlasticityMesh], maxTriangles: Int
    ) -> Bool {
        guard instances.count <= maxInstances else { return true }
        // Vertices take most of the memory, and a mesh may have three for every triangle.
        // So they have the same limit; real files have about as many vertices as triangles.
        // Cannot overflow: the reader limits every mesh to millions.
        var triangles = 0, vertices = 0
        for instance in instances {
            let mesh = meshes[instance.meshIndex]
            triangles += mesh.indices.count / 3
            vertices += mesh.positions.count
        }
        return triangles > maxTriangles || vertices > maxTriangles
    }

    // MARK: - Geometry

    /// In world space; nil if a coordinate is out of range.
    private static func part(
        _ instance: PlasticityInstance, _ mesh: PlasticityMesh, _ polylines: [[SIMD3<Float>]]
    ) -> (part: Part, low: SIMD3<Float>, high: SIMD3<Float>)? {
        let (x, y, z, w) = instance.transform.columns
        let toWorld = simd_float3x3(xyz(x), xyz(y), xyz(z))
        let shift = xyz(w)
        func place(_ point: SIMD3<Float>) -> SIMD3<Float> { (toWorld * point + shift) * millimetersInMeter }

        let positions = mesh.positions.map(place)
        var low = SIMD3(repeating: Float.infinity), high = -low
        // `simd_min` ignores a NaN, the sum does not.
        var sum = SIMD3<Float>.zero
        for point in positions {
            low = simd_min(low, point)
            high = simd_max(high, point)
            sum += point - point
        }
        guard sum == .zero else { return nil }

        // Normals turn with the inverse transpose. This is the same matrix times the determinant,
        // so it exists for a flattened part too.
        let isMirrored = toWorld.determinant < 0
        let sign: Float = isMirrored ? -1 : 1
        let normalsToWorld = simd_float3x3(
            simd_cross(toWorld.columns.1, toWorld.columns.2) * sign,
            simd_cross(toWorld.columns.2, toWorld.columns.0) * sign,
            simd_cross(toWorld.columns.0, toWorld.columns.1) * sign)

        var indices = mesh.indices
        if isMirrored {
            // Otherwise the front sides of the triangles would face inwards.
            for i in stride(from: 0, to: indices.count - 2, by: 3) { indices.swapAt(i + 1, i + 2) }
        }
        let part = Part(
            name: instance.name,
            color: instance.baseColor.map(sRGB),
            positions: positions,
            normals: mesh.normals.map { unit(normalsToWorld * $0) ?? .zero },
            indices: indices,
            edges: polylines.map { $0.map(place) }.filter { line in
                line.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }
            })
        return (part, low, high)
    }

    /// Joins the segments that continue each other: far fewer arrays than one per segment.
    private static func polylines(_ segments: [SIMD3<Float>]) -> [[SIMD3<Float>]] {
        var result: [[SIMD3<Float>]] = []
        var line: [SIMD3<Float>] = []
        for i in stride(from: 0, to: segments.count - 1, by: 2) {
            if line.last != segments[i] {
                if !line.isEmpty { result.append(line) }
                line = [segments[i]]
            }
            line.append(segments[i + 1])
        }
        if !line.isEmpty { result.append(line) }
        return result
    }

    private static func xyz(_ v: SIMD4<Float>) -> SIMD3<Float> { SIMD3(v.x, v.y, v.z) }

    /// nil if the vector has no direction.
    private static func unit(_ v: SIMD3<Float>) -> SIMD3<Float>? {
        // Scaled first: the squares of small and large numbers do not fit `Float`.
        let largest = simd_reduce_max(simd_abs(v))
        guard largest > 0, largest.isFinite else { return nil }
        return simd_normalize(v / largest)
    }

    // MARK: - Color, camera, texts

    /// The file has linear light. The alpha is dropped: transparent materials are drawn opaque.
    private static func sRGB(_ linear: SIMD4<Float>) -> SIMD4<Float> {
        func encode(_ value: Float) -> Float {
            let v = min(max(value, 0), 1)
            return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
        }
        return SIMD4(encode(linear.x), encode(linear.y), encode(linear.z), 1)
    }

    /// The camera looks along its -Z axis, +Y is up.
    private static func initialView(_ camera: PlasticityCamera) -> InitialView? {
        let q = camera.rotation.vector
        let largest = simd_reduce_max(simd_abs(q))
        guard largest > 0, largest.isFinite else { return nil }
        let rotation = simd_quatf(vector: simd_normalize(q / largest))
        return InitialView(direction: rotation.act([0, 0, -1]), up: rotation.act([0, 1, 0]))
    }

    private static func displayUnit(_ name: String?) -> LengthUnit {
        switch name {
        case "centimeter": .centimeter
        case "meter": .meter
        case "inch": .inch
        default: .millimeter
        }
    }

    /// The file may hold a text of any length here, the badge has room for one short line.
    private static func sourceLine(_ generator: String) -> String? {
        let line = generator.prefix(200).split(whereSeparator: \.isNewline).first ?? ""
        let text = line.trimmingCharacters(in: .whitespaces).prefix(60)
        return text.isEmpty ? nil : String(text)
    }

    /// Reads the headers only. Plasticity saves one picture of 512 x 512 pixels.
    private static func isPicture(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return false }
        return (1...4096).contains(width) && (1...4096).contains(height)
    }
}
