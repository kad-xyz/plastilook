import ModelCore
import simd

/// Triangles with a normal for each position.
struct Surface {
    var positions: [SIMD3<Double>] = []
    /// `Float` is enough for a direction.
    var normals: [SIMD3<Float>] = []
    var indices: [UInt32] = []

    mutating func append(positions: [SIMD3<Double>], normals: [SIMD3<Float>], indices: [UInt32]) {
        let first = UInt32(self.positions.count)
        self.positions += positions
        self.normals += normals
        self.indices += indices.lazy.map { $0 + first }
    }

    mutating func append(positions: [SIMD3<Double>], normal: SIMD3<Double>, indices: [UInt32]) {
        append(
            positions: positions, normals: Array(repeating: SIMD3<Float>(normal), count: positions.count),
            indices: indices)
    }
}

/// The surface of one entity in pieces that can be let go one by one: a single entity may have as
/// many triangles as the whole model may.
struct SurfacePieces {
    private static let maxPositions = 1 << 15

    private(set) var pieces: [Surface] = []

    var isEmpty: Bool { pieces.isEmpty }

    /// The triangles of one call stay in one piece.
    mutating func append(positions: [SIMD3<Double>], normals: [SIMD3<Float>], indices: [UInt32]) {
        guard !indices.isEmpty else { return }
        guard positions.count <= indices.count else {
            // An outline that almost has no area. Only triangles are counted, so the points must not
            // be many more.
            return append(
                positions: indices.map { positions[Int($0)] }, normals: indices.map { normals[Int($0)] },
                indices: Array(0..<UInt32(indices.count)))
        }
        if let last = pieces.last, last.positions.count + positions.count <= Self.maxPositions {
            pieces[pieces.count - 1].append(positions: positions, normals: normals, indices: indices)
        } else {
            pieces.append(Surface(positions: positions, normals: normals, indices: indices))
        }
    }

    mutating func append(positions: [SIMD3<Double>], normal: SIMD3<Double>, indices: [UInt32]) {
        append(
            positions: positions, normals: Array(repeating: SIMD3<Float>(normal), count: positions.count),
            indices: indices)
    }

    /// Takes out the first piece.
    mutating func popFirst() -> Surface? { pieces.isEmpty ? nil : pieces.removeFirst() }
}

/// Collects what is drawn into one part for each kind and color.
struct PartBuilder {
    /// In the order of painting.
    enum Kind: Int {
        case hatch, pattern, fill, line, text

        var name: String {
            switch self {
            case .hatch: "hatches"
            case .pattern: "patterns"
            case .fill: "fills"
            case .line: "lines"
            case .text: "text"
            }
        }

        var isLine: Bool { self == .pattern || self == .line }
    }

    private struct Key: Hashable {
        var kind: Kind
        /// nil is the foreground color.
        var color: SIMD4<Float>?
    }

    /// Every part is a node of the scene. With more of them similar colors are joined.
    private static let maxParts = 512

    /// Bounds of everything added, in drawing units.
    private(set) var box = Box()
    private(set) var lineVertexCount = 0
    private(set) var triangleCount = 0

    private let center: SIMD3<Double>
    private let unit: Double
    private let limits: GeometryLimits
    private var indexOfKey: [Key: Int] = [:]
    private var parts: [(kind: Kind, part: Part)] = []

    /// `center` becomes the origin of the model, `unit` is the length of a drawing unit in
    /// millimeters.
    init(center: SIMD3<Double>, unit: Double, limits: GeometryLimits) {
        self.center = center
        self.unit = unit
        self.limits = limits
    }

    /// Of lines, with the triangles there are.
    var maxLineVertices: Int { limits.lineVertices(withTriangles: triangleCount) }

    /// Negative if there are too many already for so many more line vertices.
    func trianglesLeft(withMoreLineVertices count: Int) -> Int {
        limits.triangles(withLineVertices: lineVertexCount + count) - triangleCount
    }

    var isEmpty: Bool { lineVertexCount == 0 && triangleCount == 0 }

    /// Bounds in the coordinates of the model.
    func bounds(of box: Box) -> (low: SIMD3<Double>, high: SIMD3<Double>) {
        ((box.low - center) * unit, (box.high - center) * unit)
    }

    /// By kind, within a kind in the order they came. Text is last: patterns and other lines would cut
    /// its letters.
    func finished() -> [Part] {
        [Kind.hatch, .pattern, .fill, .line, .text].flatMap { kind in parts.filter { $0.kind == kind }.map(\.part) }
    }

    /// Throws `ModelError.tooLarge`, or `TooManyLineVertices` if there would be room without lines.
    mutating func add(
        _ surface: Surface, as kind: Kind, color: SIMD4<Float>?, matrix: simd_double4x4
    ) throws {
        guard !surface.indices.isEmpty else { return }
        triangleCount += surface.indices.count / 3
        guard triangleCount <= limits.maxTriangles else { throw ModelError.tooLarge }
        guard lineVertexCount <= maxLineVertices else { throw TooManyLineVertices() }

        let index = partIndex(of: kind, color)
        let first = UInt32(parts[index].part.positions.count)
        let positions = place(surface.positions, matrix)
        let forNormals = matrix.linear.forNormals
        let normals = surface.normals.map { SIMD3<Float>(Coordinates.axis(forNormals * SIMD3<Double>($0))) }
        parts[index].part.positions += positions
        parts[index].part.normals += normals
        parts[index].part.indices += surface.indices.lazy.map { $0 + first }
    }

    /// Throws `TooManyLineVertices`.
    mutating func addLine(
        _ path: [SIMD3<Double>], as kind: Kind = .line, color: SIMD4<Float>?,
        matrix: simd_double4x4 = matrix_identity_double4x4
    ) throws {
        guard path.count > 1 else { return }
        lineVertexCount += path.count
        guard lineVertexCount <= maxLineVertices else { throw TooManyLineVertices() }
        let index = partIndex(of: kind, color)
        let points = place(path, matrix)
        parts[index].part.edges.append(points)
    }

    /// The center is taken away before the precision of `Double` is lost.
    private mutating func place(_ points: [SIMD3<Double>], _ matrix: simd_double4x4) -> [SIMD3<Float>] {
        var box = self.box
        let placed = points.map { point in
            let moved = matrix.point(point)
            box.add(moved)
            return SIMD3<Float>((moved - center) * unit)
        }
        self.box = box
        return placed
    }

    private mutating func partIndex(of kind: Kind, _ color: SIMD4<Float>?) -> Int {
        var key = Key(kind: kind, color: color)
        if let index = indexOfKey[key] { return index }
        if parts.count >= Self.maxParts, let color {
            var rounded = (color * 3).rounded(.toNearestOrAwayFromZero) / 3
            // Up, or what is hardly opaque would vanish.
            rounded.w = (color.w * 4).rounded(.up) / 4
            key.color = rounded
            if let index = indexOfKey[key] { return index }
        }
        let isLine = kind.isLine
        let part = Part(
            name: kind.name, color: isLine ? nil : key.color, positions: [], normals: [], indices: [], edges: [],
            edgeColor: isLine ? key.color : nil, isArea: kind == .hatch)
        indexOfKey[key] = parts.count
        parts.append((kind, part))
        return parts.count - 1
    }
}
