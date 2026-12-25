public struct Entity: Sendable {
    public var properties: EntityProperties
    public var geometry: EntityGeometry

    public init(properties: EntityProperties = EntityProperties(), geometry: EntityGeometry) {
        self.properties = properties
        self.geometry = geometry
    }
}

public enum EntityColor: Equatable, Sendable {
    case byLayer
    /// The color of the insert the entity is drawn through.
    case byBlock
    /// A color of the standard palette; 7 is the foreground color.
    case index(UInt8)
    case rgb(UInt8, UInt8, UInt8)
}

public struct EntityProperties: Sendable {
    /// Identifier of the entity in its file.
    public var handle: UInt64?
    public var layer: String
    public var color: EntityColor
    /// nil means the line type of the layer.
    public var lineType: String?
    public var lineTypeScale: Double
    public var isVisible: Bool
    /// Alpha from 0 to 1; nil means that of the layer.
    public var transparency: Double?
    /// Height of the walls raised along `extrusion`.
    public var thickness: Double
    /// Z axis of the coordinate system of the entity (OCS).
    public var extrusion: SIMD3<Double>

    public init(
        handle: UInt64? = nil,
        layer: String = "0",
        color: EntityColor = .byLayer,
        lineType: String? = nil,
        lineTypeScale: Double = 1,
        isVisible: Bool = true,
        transparency: Double? = nil,
        thickness: Double = 0,
        extrusion: SIMD3<Double> = SIMD3(0, 0, 1)
    ) {
        self.handle = handle
        self.layer = layer
        self.color = color
        self.lineType = lineType
        self.lineTypeScale = lineTypeScale
        self.isVisible = isVisible
        self.transparency = transparency
        self.thickness = thickness
        self.extrusion = extrusion
    }
}

/// Coordinates are either in the system of the space or block the entity is in (WCS), or in the
/// system of the entity itself (OCS), which follows from `EntityProperties.extrusion`.
public indirect enum EntityGeometry: Sendable {
    /// WCS.
    case line(SIMD3<Double>, SIMD3<Double>)
    /// WCS. Endless in one direction or in both.
    case ray(origin: SIMD3<Double>, direction: SIMD3<Double>, isBothWays: Bool)
    /// WCS.
    case point(SIMD3<Double>)
    /// OCS.
    case circle(center: SIMD3<Double>, radius: Double)
    /// OCS, counter-clockwise.
    case arc(center: SIMD3<Double>, radius: Double, start: Double, end: Double)
    /// WCS. `majorAxis` goes from the center to the end of the axis, `ratio` is minor to major,
    /// `start` and `end` are parameters of the ellipse.
    case ellipse(center: SIMD3<Double>, majorAxis: SIMD3<Double>, ratio: Double, start: Double, end: Double)
    case polyline(Polyline)
    case spline(Spline)
    /// OCS. A filled shape with 3 or 4 corners, in the order of the file: the last two of four
    /// are swapped compared to walking around the shape.
    case fill([SIMD3<Double>])
    /// WCS. A flat face with 3 or 4 corners. Bit `i` of `hiddenEdges` hides the edge that starts
    /// at corner `i`.
    case face([SIMD3<Double>], hiddenEdges: UInt8)
    case mesh(PolygonMesh)
    case hatch(Hatch)
    case text(Text)
    case multilineText(MultilineText)
    case insert(Insert)
    case leader(MultiLeader)
    case tolerance(Tolerance)
    /// WCS. Outline of a picture whose contents are not shown.
    case imageFrame([SIMD3<Double>])
    /// Something visible that is not read. It is counted.
    case unsupported(kind: String)
}

public struct Polyline: Sendable {
    public var vertices: [PolylineVertex]
    public var isClosed: Bool
    /// Height of a flat polyline above the XY plane of its coordinate system.
    public var elevation: Double
    /// Width of the segments whose vertices do not set one.
    public var constantWidth: Double
    /// A 3D polyline: WCS and no bulges. Otherwise it is flat and in OCS.
    public var isSpatial: Bool

    public init(
        vertices: [PolylineVertex],
        isClosed: Bool = false,
        elevation: Double = 0,
        constantWidth: Double = 0,
        isSpatial: Bool = false
    ) {
        self.vertices = vertices
        self.isClosed = isClosed
        self.elevation = elevation
        self.constantWidth = constantWidth
        self.isSpatial = isSpatial
    }
}

public struct PolylineVertex: Sendable {
    // One by one: a `SIMD3` has a gap after its numbers, and a drawing may have millions of vertices.
    @usableFromInline var x: Double
    @usableFromInline var y: Double
    @usableFromInline var z: Double
    /// Tangent of a quarter of the angle of the arc to the next vertex, positive if the arc goes
    /// counter-clockwise; zero for a straight segment.
    public var bulge: Double
    public var startWidth: Double
    public var endWidth: Double

    @inlinable public var position: SIMD3<Double> {
        get { SIMD3(x, y, z) }
        set { (x, y, z) = (newValue.x, newValue.y, newValue.z) }
    }

    public init(
        position: SIMD3<Double>,
        bulge: Double = 0,
        startWidth: Double = 0,
        endWidth: Double = 0
    ) {
        (x, y, z) = (position.x, position.y, position.z)
        self.bulge = bulge
        self.startWidth = startWidth
        self.endWidth = endWidth
    }
}

/// A NURBS curve, or a smooth curve through `fitPoints` if there are no control points. WCS.
public struct Spline: Sendable {
    public var degree: Int
    public var knots: [Double]
    public var controlPoints: [SIMD3<Double>]
    /// One per control point, or empty if all are equal.
    public var weights: [Double]
    public var fitPoints: [SIMD3<Double>]
    public var isClosed: Bool

    public init(
        degree: Int = 3,
        knots: [Double] = [],
        controlPoints: [SIMD3<Double>] = [],
        weights: [Double] = [],
        fitPoints: [SIMD3<Double>] = [],
        isClosed: Bool = false
    ) {
        self.degree = degree
        self.knots = knots
        self.controlPoints = controlPoints
        self.weights = weights
        self.fitPoints = fitPoints
        self.isClosed = isClosed
    }
}

/// WCS.
public struct PolygonMesh: Sendable {
    public var vertices: [SIMD3<Double>]
    /// Indices into `vertices`, going around each face. They are not checked to be in range.
    public var faces: [[Int]]

    public init(vertices: [SIMD3<Double>], faces: [[Int]]) {
        self.vertices = vertices
        self.faces = faces
    }
}

/// A filled or patterned area, in OCS. The loops follow the even-odd rule.
public struct Hatch: Sendable {
    public var loops: [HatchLoop]
    public var elevation: Double
    public var isSolid: Bool
    /// Families of parallel lines; empty for a solid fill.
    public var pattern: [HatchPatternLine]
    public var isMPolygon: Bool

    public init(
        loops: [HatchLoop],
        elevation: Double = 0,
        isSolid: Bool = true,
        pattern: [HatchPatternLine] = [],
        isMPolygon: Bool = false
    ) {
        self.loops = loops
        self.elevation = elevation
        self.isSolid = isSolid
        self.pattern = pattern
        self.isMPolygon = isMPolygon
    }
}

public struct HatchLoop: Sendable {
    public var edges: [HatchEdge]
    public var isOuter: Bool

    public init(edges: [HatchEdge], isOuter: Bool = false) {
        self.edges = edges
        self.isOuter = isOuter
    }
}

/// A part of the boundary, in the plane of the hatch.
///
/// An arc or an ellipse runs from `start` to `end`, which are angles from +X or, as in
/// `EntityGeometry.ellipse`, parameters of the ellipse, both measured counter-clockwise; they
/// increase along the edge if `isCounterClockwise` is true and decrease if it is false.
public enum HatchEdge: Sendable {
    /// The whole loop.
    case polyline(Polyline)
    case line(SIMD2<Double>, SIMD2<Double>)
    case arc(center: SIMD2<Double>, radius: Double, start: Double, end: Double, isCounterClockwise: Bool)
    case ellipse(
        center: SIMD2<Double>, majorAxis: SIMD2<Double>, ratio: Double, start: Double, end: Double,
        isCounterClockwise: Bool
    )
    /// In the plane of the hatch too: Z is zero.
    case spline(Spline)
}

/// A family of parallel lines, in the plane of the hatch.
public struct HatchPatternLine: Sendable {
    public var angle: Double
    /// A point on the first line, where its dashes start.
    public var base: SIMD2<Double>
    /// From each line to the next one.
    public var offset: SIMD2<Double>
    /// Same meaning as `LineType.pattern`.
    public var dashes: [Double]

    public init(
        angle: Double,
        base: SIMD2<Double> = .zero,
        offset: SIMD2<Double>,
        dashes: [Double] = []
    ) {
        self.angle = angle
        self.base = base
        self.offset = offset
        self.dashes = dashes
    }
}

/// A single line of text, in OCS.
public struct Text: Sendable {
    /// As in the file, with its `%%` codes.
    public var string: String
    public var position: SIMD3<Double>
    /// The point `horizontal` and `vertical` refer to, or the second end for `.aligned` and `.fit`.
    public var alignmentPoint: SIMD3<Double>?
    /// Height of a capital letter.
    public var height: Double
    public var rotation: Double
    public var widthFactor: Double
    public var oblique: Double
    public var style: String
    public var horizontal: TextHorizontal
    public var vertical: TextVertical
    public var isBackward: Bool
    public var isUpsideDown: Bool

    public init(
        string: String,
        position: SIMD3<Double>,
        alignmentPoint: SIMD3<Double>? = nil,
        height: Double,
        rotation: Double = 0,
        widthFactor: Double = 1,
        oblique: Double = 0,
        style: String = "Standard",
        horizontal: TextHorizontal = .left,
        vertical: TextVertical = .baseline,
        isBackward: Bool = false,
        isUpsideDown: Bool = false
    ) {
        self.string = string
        self.position = position
        self.alignmentPoint = alignmentPoint
        self.height = height
        self.rotation = rotation
        self.widthFactor = widthFactor
        self.oblique = oblique
        self.style = style
        self.horizontal = horizontal
        self.vertical = vertical
        self.isBackward = isBackward
        self.isUpsideDown = isUpsideDown
    }
}

public enum TextHorizontal: Sendable {
    case left, center, right
    /// Between two points, with the height changed to match.
    case aligned
    /// Centered both ways on the alignment point.
    case middle
    /// Between two points, with only the width changed.
    case fit
}

public enum TextVertical: Sendable {
    case baseline, bottom, middle, top
}

/// Text of several lines, in WCS.
public struct MultilineText: Sendable {
    /// As in the file, with its markup.
    public var string: String
    public var position: SIMD3<Double>
    /// Height of a capital letter.
    public var height: Double
    /// Lines are wrapped at this width; zero means no wrapping.
    public var width: Double
    /// The way the lines run.
    public var direction: SIMD3<Double>
    /// The corner of the text at `position`: 1 to 3 are the top left, center and right, 4 to 6 the
    /// middle ones, 7 to 9 the bottom ones.
    public var attachment: Int
    /// Factor of the usual distance between lines.
    public var lineSpacing: Double
    public var style: String

    public init(
        string: String,
        position: SIMD3<Double>,
        height: Double,
        width: Double = 0,
        direction: SIMD3<Double> = SIMD3(1, 0, 0),
        attachment: Int = 1,
        lineSpacing: Double = 1,
        style: String = "Standard"
    ) {
        self.string = string
        self.position = position
        self.height = height
        self.width = width
        self.direction = direction
        self.attachment = attachment
        self.lineSpacing = lineSpacing
        self.style = style
    }
}

/// A copy of a block, or a grid of copies. `position` is in OCS.
public struct Insert: Sendable {
    /// Name of the block as written in the file; look it up by `Drawing.key(_:)`.
    public var block: String
    public var position: SIMD3<Double>
    public var scale: SIMD3<Double>
    public var rotation: Double
    public var columns: Int
    public var rows: Int
    public var columnSpacing: Double
    public var rowSpacing: Double
    /// Texts that belong to this copy. They are already in place: the insert does not move them.
    public var attributes: [Entity]

    public init(
        block: String,
        position: SIMD3<Double> = .zero,
        scale: SIMD3<Double> = SIMD3(1, 1, 1),
        rotation: Double = 0,
        columns: Int = 1,
        rows: Int = 1,
        columnSpacing: Double = 0,
        rowSpacing: Double = 0,
        attributes: [Entity] = []
    ) {
        self.block = block
        self.position = position
        self.scale = scale
        self.rotation = rotation
        self.columns = columns
        self.rows = rows
        self.columnSpacing = columnSpacing
        self.rowSpacing = rowSpacing
        self.attributes = attributes
    }
}

/// Lines from a note to what it describes, with the note itself. WCS.
public struct MultiLeader: Sendable {
    /// Each line starts at the arrow.
    public var lines: [[SIMD3<Double>]]
    public var arrowSize: Double
    public var hasArrow: Bool
    public var text: MultilineText?
    public var block: Insert?

    public init(
        lines: [[SIMD3<Double>]],
        arrowSize: Double = 0,
        hasArrow: Bool = true,
        text: MultilineText? = nil,
        block: Insert? = nil
    ) {
        self.lines = lines
        self.arrowSize = arrowSize
        self.hasArrow = hasArrow
        self.text = text
        self.block = block
    }
}

/// A frame with geometric tolerances, in WCS.
public struct Tolerance: Sendable {
    /// As in the file, with its markup.
    public var string: String
    public var position: SIMD3<Double>
    /// The way the frame runs.
    public var direction: SIMD3<Double>
    /// Height of a capital letter.
    public var height: Double
    public var style: String

    public init(
        string: String,
        position: SIMD3<Double>,
        direction: SIMD3<Double> = SIMD3(1, 0, 0),
        height: Double,
        style: String = "Standard"
    ) {
        self.string = string
        self.position = position
        self.direction = direction
        self.height = height
        self.style = style
    }
}
