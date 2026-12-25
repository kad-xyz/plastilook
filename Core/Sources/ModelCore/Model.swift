import Foundation

public struct Part: Sendable {
    public var name: String
    /// RGBA 0…1 in sRGB; nil when the file has no color for the part. In a drawing nil is
    /// the foreground color: dark on a light background, light on a dark one.
    public var color: SIMD4<Float>?
    /// The same for the lines of a drawing. Not used without `Model.drawing`: edges of a model
    /// get a color that stands out on the part.
    public var edgeColor: SIMD4<Float>?
    /// Millimeters, already in world coordinates.
    public var positions: [SIMD3<Float>]
    public var normals: [SIMD3<Float>]
    /// Triangles, three indices each. A part of a drawing may have none, only `edges`.
    public var indices: [UInt32]
    /// Polylines of face edges, or the lines of a drawing.
    public var edges: [[SIMD3<Float>]]
    /// Filled areas of a drawing. They are seen with less contrast to the background than lines and
    /// letters, so that light colors stay light and different ones different.
    public var isArea: Bool

    public init(
        name: String,
        color: SIMD4<Float>?,
        positions: [SIMD3<Float>],
        normals: [SIMD3<Float>],
        indices: [UInt32],
        edges: [[SIMD3<Float>]],
        edgeColor: SIMD4<Float>? = nil,
        isArea: Bool = false
    ) {
        self.name = name
        self.color = color
        self.positions = positions
        self.normals = normals
        self.indices = indices
        self.edges = edges
        self.edgeColor = edgeColor
        self.isArea = isArea
    }
}

/// What is known about a drawing, as opposed to a model of solid parts.
public struct DrawingInfo: Sendable, Equatable {
    public var objectCount: Int
    public var layerCount: Int
    /// Everything lies in planes parallel to XY: the drawing is looked at from above.
    public var isFlat: Bool

    public init(objectCount: Int, layerCount: Int, isFlat: Bool) {
        self.objectCount = objectCount
        self.layerCount = layerCount
        self.isFlat = isFlat
    }
}

/// Where to look at the model from at first, in world space.
public struct InitialView: Sendable, Equatable {
    /// From the camera to the model.
    public var direction: SIMD3<Float>
    public var up: SIMD3<Float>

    public init(direction: SIMD3<Float>, up: SIMD3<Float>) {
        self.direction = direction
        self.up = up
    }
}

/// Units for the dimensions shown to the user.
public enum LengthUnit: Sendable, CaseIterable {
    case millimeter, centimeter, meter, inch

    public var millimeters: Double {
        switch self {
        case .millimeter: 1
        case .centimeter: 10
        case .meter: 1000
        case .inch: 25.4
        }
    }
}

/// Why a model has no parts, only a picture.
public enum FallbackReason: Sendable {
    /// The file is fine, but there is nothing to draw in it.
    case empty
    /// There is too much to draw.
    case tooLarge
    /// Nothing that could be drawn is readable.
    case damaged

    /// What to report when there is no picture either.
    public var error: ModelError {
        switch self {
        case .empty: .empty
        case .tooLarge: .tooLarge
        case .damaged: .damaged
        }
    }
}

public struct Model: Sendable {
    public var parts: [Part]
    /// Millimeters.
    public var boundsMin: SIMD3<Double>
    public var boundsMax: SIMD3<Double>
    /// The unit the dimensions are shown in; the coordinates are in millimeters anyway.
    public var displayUnit: LengthUnit
    /// Number of leaf assembly occurrences. `parts.count` may be larger:
    /// a leaf whose bodies have different colors yields several parts.
    public var partCount: Int
    /// The mesh was coarsened to fit the triangle limit.
    public var isApproximate: Bool
    /// nil when the file has no camera.
    public var initialView: InitialView?
    /// The program that wrote the file, with its version.
    public var sourceLine: String?
    /// A picture of the model saved in the file, PNG or BMP.
    public var fallbackImage: Data?
    /// nil when there are parts.
    public var fallbackReason: FallbackReason?
    /// Parts of the file that could not be read and are missing from `parts`.
    public var unreadPartCount: Int
    /// nil when this is not a drawing.
    public var drawing: DrawingInfo?

    public var triangleCount: Int {
        parts.reduce(0) { $0 + $1.indices.count / 3 }
    }

    public init(
        parts: [Part],
        boundsMin: SIMD3<Double>,
        boundsMax: SIMD3<Double>,
        partCount: Int,
        isApproximate: Bool,
        displayUnit: LengthUnit = .millimeter,
        initialView: InitialView? = nil,
        sourceLine: String? = nil,
        fallbackImage: Data? = nil,
        fallbackReason: FallbackReason? = nil,
        unreadPartCount: Int = 0,
        drawing: DrawingInfo? = nil
    ) {
        self.parts = parts
        self.boundsMin = boundsMin
        self.boundsMax = boundsMax
        self.partCount = partCount
        self.isApproximate = isApproximate
        self.displayUnit = displayUnit
        self.initialView = initialView
        self.sourceLine = sourceLine
        self.fallbackImage = fallbackImage
        self.fallbackReason = fallbackReason
        self.unreadPartCount = unreadPartCount
        self.drawing = drawing
    }
}

public struct MeshOptions: Sendable {
    /// Fraction of the bounding box diagonal.
    public var relativeDeflection: Double
    /// Above this the mesh is made coarser; a model still far above it is refused.
    public var maxTriangles: Int
    public var maxFileBytes: Int64
    /// Details of a drawing smaller than this are simplified or left out.
    /// Fraction of the longer side of the bounds.
    ///
    /// Above zero it also means that a thumbnail is asked for: readers and the renderer of drawings then
    /// use the lower limits. A preview has zero here.
    public var detailFloor: Double
    /// Above this a model is refused. An extension that runs out of memory is killed without
    /// a message, and not every mesh can be made coarser.
    public var hardTriangleLimit: Int { maxTriangles * 3 }

    public init(relativeDeflection: Double, maxTriangles: Int, maxFileBytes: Int64, detailFloor: Double = 0) {
        self.relativeDeflection = relativeDeflection
        self.maxTriangles = maxTriangles
        self.maxFileBytes = maxFileBytes
        self.detailFloor = detailFloor
    }

    /// The heaviest file measured has 47 MB, the size limit is a guess above that.
    public static let preview = MeshOptions(
        relativeDeflection: 0.001, maxTriangles: 1_500_000, maxFileBytes: 200 * 1024 * 1024)
    /// For formats without limits of their own. The size limit suits STEP: it keeps a thumbnail
    /// under about two seconds, see "Tuned values" in README.
    public static let thumbnail = MeshOptions(
        relativeDeflection: 0.005, maxTriangles: 200_000, maxFileBytes: 6 * 1024 * 1024)
}

public enum ModelError: Error, Equatable {
    case wrongFormat, damaged, empty, tooLarge, cancelled
}
