public struct Part: Sendable {
    public var name: String
    /// RGBA 0…1 in sRGB; nil when the file has no color for the part.
    public var color: SIMD4<Float>?
    /// Millimeters, already in world coordinates.
    public var positions: [SIMD3<Float>]
    public var normals: [SIMD3<Float>]
    /// Triangles, three indices each.
    public var indices: [UInt32]
    /// Polylines of face edges.
    public var edges: [[SIMD3<Float>]]

    public init(
        name: String,
        color: SIMD4<Float>?,
        positions: [SIMD3<Float>],
        normals: [SIMD3<Float>],
        indices: [UInt32],
        edges: [[SIMD3<Float>]]
    ) {
        self.name = name
        self.color = color
        self.positions = positions
        self.normals = normals
        self.indices = indices
        self.edges = edges
    }
}

public struct Model: Sendable {
    public var parts: [Part]
    /// Millimeters.
    public var boundsMin: SIMD3<Double>
    public var boundsMax: SIMD3<Double>
    /// Number of leaf assembly occurrences. `parts.count` may be larger:
    /// a leaf whose bodies have different colors yields several parts.
    public var partCount: Int
    /// The mesh was coarsened to fit the triangle limit.
    public var isApproximate: Bool

    public var triangleCount: Int {
        parts.reduce(0) { $0 + $1.indices.count / 3 }
    }

    public init(
        parts: [Part],
        boundsMin: SIMD3<Double>,
        boundsMax: SIMD3<Double>,
        partCount: Int,
        isApproximate: Bool
    ) {
        self.parts = parts
        self.boundsMin = boundsMin
        self.boundsMax = boundsMax
        self.partCount = partCount
        self.isApproximate = isApproximate
    }
}

public struct MeshOptions: Sendable {
    /// Fraction of the bounding box diagonal.
    public var relativeDeflection: Double
    /// Above this the mesh is made coarser; a model still far above it is refused.
    public var maxTriangles: Int
    public var maxFileBytes: Int64

    public init(relativeDeflection: Double, maxTriangles: Int, maxFileBytes: Int64) {
        self.relativeDeflection = relativeDeflection
        self.maxTriangles = maxTriangles
        self.maxFileBytes = maxFileBytes
    }

    /// The heaviest file measured has 47 MB, the size limit is a guess above that.
    public static let preview = MeshOptions(
        relativeDeflection: 0.001, maxTriangles: 1_500_000, maxFileBytes: 200 * 1024 * 1024)
    /// The size limit keeps a thumbnail under about two seconds, see "Tuned values" in README.
    public static let thumbnail = MeshOptions(
        relativeDeflection: 0.005, maxTriangles: 200_000, maxFileBytes: 6 * 1024 * 1024)
}

public enum StepError: Error, Equatable {
    case notStep, damaged, empty, tooLarge, cancelled
}
