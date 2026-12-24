import Foundation
import ModelCore
import OCCTSwift
import simd

/// The CAD kernel behind `StepLoader`. OpenCascade is used in this file only.
protocol StepBackend {
    /// Reads the file, polling `isCancelled` while doing so.
    /// Throws `ModelError.cancelled`, `.damaged` or `.empty`.
    func open(_ url: URL, isCancelled: @Sendable () -> Bool) throws -> any StepDocument
}

/// A file that has been read. It can be meshed again without reading it again.
protocol StepDocument {
    /// Number of leaf assembly occurrences.
    var partCount: Int { get }
    /// Bounding box diagonal in millimeters, good enough to choose a deflection.
    var diagonal: Double { get }
    /// Replaces the mesh and returns the number of triangles over all occurrences.
    /// `angle` is the largest turn between neighboring triangles of a curved face, in radians.
    func mesh(deflection: Double, angle: Double, isCancelled: () -> Bool) throws -> Int
    /// The current mesh in world coordinates.
    func parts(isCancelled: () -> Bool) throws -> [Part]
}

struct OCCTBackend: StepBackend {
    func open(_ url: URL, isCancelled: @Sendable () -> Bool) throws -> any StepDocument {
        // The kernel wants a class; it lives no longer than this call.
        try withoutActuallyEscaping(isCancelled) { isCancelled in
            let document: Document
            do {
                document = try Document.load(from: url, progress: CancelCheck(isCancelled))
            } catch ImportError.cancelled {
                throw ModelError.cancelled
            } catch DocumentError.exchangeFailed(_, .done) {
                // Parsed without errors, but there was nothing to transfer.
                throw ModelError.empty
            } catch {
                throw ModelError.damaged
            }
            return OCCTDocument(document, fileName: url.deletingPathExtension().lastPathComponent)
        }
    }
}

private final class CancelCheck: ImportProgress {
    private let isCancelled: @Sendable () -> Bool

    init(_ isCancelled: @escaping @Sendable () -> Bool) { self.isCancelled = isCancelled }

    func progress(fraction: Double, step: String) {}
    func shouldCancel() -> Bool { isCancelled() }
}

private final class OCCTDocument: StepDocument {
    /// Bodies of one color inside a leaf definition.
    private final class Group {
        let color: SIMD4<Float>?
        let shape: Shape
        var mesh: Mesh?

        init(color: SIMD4<Float>?, shape: Shape) {
            self.color = color
            self.shape = shape
        }
    }

    private struct Leaf {
        var name: String
        /// For bodies without a color of their own.
        var color: SIMD4<Float>?
        var transform: simd_double4x4
        var definition: Int64
    }

    private struct Geometry {
        var positions: [SIMD3<Float>]
        var normals: [SIMD3<Float>]
        var indices: [UInt32]
        var edges: [[SIMD3<Double>]]
    }

    /// Nodes refer to the document without retaining it.
    private let document: Document
    private var leaves: [Leaf] = []
    /// By label; each definition is meshed once, however many times it occurs.
    private var definitions: [Int64: [Group]] = [:]
    private var deflection = 0.0
    let diagonal: Double

    var partCount: Int { leaves.count }

    init(_ document: Document, fileName: String) {
        self.document = document
        var leaves: [Leaf] = []
        var definitions: [Int64: [Group]] = [:]

        func visit(_ node: AssemblyNode, _ parent: simd_double4x4, _ inherited: SIMD4<Float>?) {
            let definition = node.referredNode ?? node
            let transform = parent * simd_double4x4(node.transform)
            let color = node.color.map(Self.sRGB) ?? inherited
            if definition.isAssembly {
                for child in definition.children { visit(child, transform, color) }
                return
            }
            let id = definition.labelId
            if definitions[id] == nil {
                definitions[id] = definition.shapeWithoutTransform.map { Self.groups(of: $0, in: document) } ?? []
            }
            // The name of the occurrence is no substitute: it is often just a number.
            leaves.append(Leaf(name: definition.name ?? "", color: color, transform: transform, definition: id))
        }
        for root in document.rootNodes { visit(root, matrix_identity_double4x4, nil) }

        let unnamed = leaves.indices.filter { leaves[$0].name.isEmpty }
        for (n, i) in unnamed.enumerated() {
            leaves[i].name = unnamed.count == 1 ? fileName : "\(fileName) #\(n + 1)"
        }

        // Boxes of B-spline surfaces may be larger than the surfaces: fine for a deflection,
        // not for the dimensions shown to the user.
        let boxes = definitions.mapValues { $0.compactMap(\.shape.bounds) }
        var low = SIMD3(repeating: Double.infinity), high = -low
        for leaf in leaves {
            for box in boxes[leaf.definition] ?? [] {
                for corner in 0..<8 {
                    let point = leaf.transform.apply(to: SIMD3(
                        corner & 1 == 0 ? box.min.x : box.max.x,
                        corner & 2 == 0 ? box.min.y : box.max.y,
                        corner & 4 == 0 ? box.min.z : box.max.z))
                    low = simd_min(low, point)
                    high = simd_max(high, point)
                }
            }
        }
        diagonal = low.x <= high.x ? simd_distance(low, high) : 0
        self.leaves = leaves
        self.definitions = definitions
    }

    func mesh(deflection: Double, angle: Double, isCancelled: () -> Bool) throws -> Int {
        self.deflection = deflection
        var parameters = MeshParameters.default
        parameters.deflection = deflection
        parameters.angle = angle
        // Otherwise the kernel keeps the finer mesh of the previous call.
        parameters.allowQualityDecrease = true
        var counts: [Int64: Int] = [:]
        for (id, groups) in definitions {
            for group in groups {
                if isCancelled() { throw ModelError.cancelled }
                group.mesh = group.shape.mesh(parameters: parameters)
                counts[id, default: 0] += group.mesh?.triangleCount ?? 0
            }
        }
        return leaves.reduce(0) { $0 + (counts[$1.definition] ?? 0) }
    }

    func parts(isCancelled: () -> Bool) throws -> [Part] {
        var geometry: [Int64: [(color: SIMD4<Float>?, Geometry)]] = [:]
        var result: [Part] = []
        for leaf in leaves {
            if isCancelled() { throw ModelError.cancelled }
            if geometry[leaf.definition] == nil {
                geometry[leaf.definition] = (definitions[leaf.definition] ?? []).compactMap { group in
                    guard let mesh = group.mesh, mesh.triangleCount > 0 else { return nil }
                    return (group.color, Geometry(
                        positions: mesh.vertices,
                        normals: mesh.normals,
                        indices: mesh.indices,
                        // The default limit of 1000 points would cut long threads short.
                        edges: group.shape.allEdgePolylines(deflection: deflection, maxPointsPerEdge: 20_000)))
                }
            }
            let first = result.count
            for (color, local) in geometry[leaf.definition] ?? [] {
                let color = color ?? leaf.color
                let part = Self.part(leaf.name, color, local, leaf.transform)
                // Uncolored bodies may get the color some other bodies of the leaf already have.
                if let same = result[first...].firstIndex(where: { $0.color == color }) {
                    Self.append(part, to: &result[same])
                } else {
                    result.append(part)
                }
            }
        }
        return result
    }

    /// Solids and, for surface models, shells and faces outside of solids; loose curves are dropped.
    private static func bodies(of shape: Shape) -> [Shape] {
        switch shape.shapeType {
        case .compound, .compSolid:
            (0..<shape.nbChildren).compactMap(shape.child).flatMap(bodies)
        case .solid, .shell, .face:
            [shape]
        default:
            []
        }
    }

    /// Bodies grouped by their own color, in the order of the file.
    private static func groups(of shape: Shape, in document: Document) -> [Group] {
        var colors: [SIMD4<Float>?] = []
        var grouped: [SIMD4<Float>?: [Shape]] = [:]
        for body in bodies(of: shape) {
            let color = document.shapeColor(body).map(sRGB)
            if grouped[color] == nil { colors.append(color) }
            grouped[color, default: []].append(body)
        }
        return colors.compactMap { color in
            let bodies = grouped[color]!
            let shape = bodies.count == 1 ? bodies[0] : Shape.compound(bodies)
            return shape.map { Group(color: color, shape: $0) }
        }
    }

    /// OpenCascade keeps colors in linear RGB.
    private static func sRGB(_ color: OCCTSwift.Color) -> SIMD4<Float> {
        func encode(_ v: Double) -> Float {
            Float(v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055)
        }
        return SIMD4(encode(color.red), encode(color.green), encode(color.blue), Float(color.alpha))
    }
    private static func part(
        _ name: String, _ color: SIMD4<Float>?, _ local: Geometry, _ transform: simd_double4x4
    ) -> Part {
        var indices = local.indices
        if transform.determinant < 0 {
            // A mirroring transform turns the triangles inside out.
            for t in stride(from: 0, to: indices.count, by: 3) { indices.swapAt(t + 1, t + 2) }
        }
        return Part(
            name: name,
            color: color,
            positions: local.positions.map { SIMD3<Float>(transform.apply(to: SIMD3<Double>($0))) },
            normals: local.normals.map {
                let normal = transform * SIMD4(SIMD3<Double>($0), 0)
                return SIMD3<Float>(simd_normalize(SIMD3(normal.x, normal.y, normal.z)))
            },
            indices: indices,
            edges: local.edges.map { $0.map { SIMD3<Float>(transform.apply(to: $0)) } })
    }

    private static func append(_ other: Part, to part: inout Part) {
        let offset = UInt32(part.positions.count)
        part.positions += other.positions
        part.normals += other.normals
        part.indices += other.indices.map { $0 + offset }
        part.edges += other.edges
    }
}

extension simd_double4x4 {
    fileprivate init(_ m: Matrix4x4F) {
        self.init(
            SIMD4<Double>(m.column0), SIMD4<Double>(m.column1),
            SIMD4<Double>(m.column2), SIMD4<Double>(m.column3))
    }

    fileprivate func apply(to point: SIMD3<Double>) -> SIMD3<Double> {
        let p = self * SIMD4(point, 1)
        return SIMD3(p.x, p.y, p.z)
    }
}
