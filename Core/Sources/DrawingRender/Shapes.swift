import DrawingModel
import simd

/// What one entity looks like, in the coordinates of its block. The same for all copies: colors
/// and line types are found when it is drawn.
struct Shape {
    struct Ray {
        var origin: SIMD3<Double>
        var direction: SIMD3<Double>
        var isBothWays: Bool
    }

    var properties: EntityProperties
    var look: EntityLook
    /// Drawn with the line type of the entity.
    var lines: [[SIMD3<Double>]] = []
    /// Always solid.
    var solidLines: [[SIMD3<Double>]] = []
    var surface = SurfacePieces()
    var points: [SIMD3<Double>] = []
    var rays: [Ray] = []
    var labels: [Label] = []
    var pattern: PatternHatch?
    /// The surface is the fill of a hatch.
    var isHatch = false
    var isFlat: Bool

    var isEmpty: Bool {
        lines.isEmpty && solidLines.isEmpty && surface.isEmpty && points.isEmpty && rays.isEmpty
            && labels.isEmpty && pattern == nil
    }
}

/// A hatch whose lines are made last, when it is known how many still fit.
final class PatternHatch {
    let hatch: Hatch
    /// Takes the plane of the hatch to the coordinates of the block.
    let toBlock: simd_double3x3
    let flattening: Flattening
    private var keptBoundary: [[SIMD3<Double>]]?

    init(_ hatch: Hatch, toBlock: simd_double3x3, flattening: Flattening) {
        self.hatch = hatch
        self.toBlock = toBlock
        self.flattening = flattening
    }

    func point(_ p: SIMD2<Double>) -> SIMD3<Double> { toBlock * SIMD3(p, hatch.elevation) }

    /// Drawn instead of the pattern.
    func boundary() -> [[SIMD3<Double>]] {
        keptBoundary ?? HatchRender.looseBoundary(hatch, flattening).map { $0.map(point) }
    }

    /// The same, remembered for the next copy: a hatch may have a million edges, and no limit counts
    /// those without a length.
    func rememberedBoundary() -> [[SIMD3<Double>]] {
        let made = boundary()
        keptBoundary = made
        return made
    }
}

/// Makes the shapes of the entities of one block. Throws `ModelError.tooLarge` or
/// `TooManyLineVertices`.
struct ShapeBuilder {
    let styles: [String: TextStyle]
    let looks: LookTable
    let meshes: GlyphMeshes
    /// Lengths here are those of the block.
    let flattening: Flattening
    /// For tolerances and arrows that do not know their size.
    let defaultSize: Double
    let clock: FillClock
    let meter: ShapeMeter
    /// How often each shape is drawn, or less.
    var useCount = 1

    private func count(lineVertices: Int = 0, triangles: Int = 0) throws {
        try meter.add(lineVertices: lineVertices * useCount, triangles: triangles * useCount)
    }

    func shape(of entity: Entity) throws -> Shape {
        let properties = entity.properties
        let normal = Coordinates.axis(properties.extrusion)
        let toWcs = Coordinates.ocsToWcs(properties.extrusion)
        var shape = Shape(
            properties: properties, look: looks.look(of: properties), isFlat: EntityExtent.isFlat(entity))

        switch entity.geometry {
        case .line(let a, let b):
            if a != b { try addRaised([a, b], posts: [a, b], along: normal, to: &shape) }
        case .ray(let origin, let direction, let isBothWays):
            shape.rays = [Shape.Ray(origin: origin, direction: direction, isBothWays: isBothWays)]
        case .point(let point):
            try count(lineVertices: 4)
            shape.points = [point]
        case .circle(let center, let radius):
            let path = Curves.arc(center: center, radius: radius, start: 0, end: 2 * .pi, flattening)
            try addRaised(path.map { toWcs * $0 }, posts: [], along: normal, to: &shape)
        case .arc(let center, let radius, let start, let end):
            let path = Curves.arc(center: center, radius: radius, start: start, end: end, flattening)
                .map { toWcs * $0 }
            try addRaised(path, posts: [path.first, path.last].compactMap { $0 }, along: normal, to: &shape)
        case .ellipse(let center, let majorAxis, let ratio, let start, let end):
            try add(
                Curves.ellipse(
                    center: center, majorAxis: majorAxis, ratio: ratio, start: start, end: end, normal: normal,
                    flattening),
                to: &shape.lines)
        case .polyline(let polyline): try add(polyline, toWcs, to: &shape)
        case .spline(let spline): try add(Curves.spline(spline, flattening), to: &shape.lines)
        case .fill(let corners):
            // Around the shape.
            let loop = corners.count == 4 ? [corners[0], corners[1], corners[3], corners[2]] : corners
            try addArea(loop, toWcs, thickness: properties.thickness, to: &shape)
        case .face(let corners, let hiddenEdges): try addFace(corners, hiddenEdges: hiddenEdges, to: &shape)
        case .mesh(let mesh): try add(mesh, to: &shape)
        case .hatch(let hatch): try add(hatch, toWcs, to: &shape)
        case .text(let text):
            shape.labels = [Label(.line(text), plane: simd_double4x4(toWcs), styles: styles)]
        case .multilineText(let text): add(text, to: &shape)
        case .leader(let leader): try add(leader, to: &shape)
        case .tolerance(let tolerance):
            let height = tolerance.height > 0 ? tolerance.height : defaultSize
            let frame = ToleranceFrame(
                tolerance, height: height, properties: properties, styles: styles, meshes: meshes)
            for cell in frame.cells { try add(cell, to: &shape.solidLines) }
            shape.labels = frame.labels
        case .imageFrame(let corners): try add(corners + corners.prefix(1), to: &shape.solidLines)
        case .insert, .unsupported: break
        }
        return shape
    }

    private func add(_ path: [SIMD3<Double>], to lines: inout [[SIMD3<Double>]]) throws {
        guard path.count > 1 else { return }
        try count(lineVertices: path.count)
        lines.append(path)
    }

    // MARK: - Thickness

    /// A line with the walls the thickness raises on it. `posts` are the points with an edge up the
    /// wall.
    private func addRaised(
        _ path: [SIMD3<Double>], posts: [SIMD3<Double>], along normal: SIMD3<Double>, to shape: inout Shape
    ) throws {
        guard path.count > 1 else { return }
        try add(path, to: &shape.lines)
        let thickness = shape.properties.thickness
        guard thickness != 0 else { return }
        // A line of two points takes about as much memory as a triangle.
        try count(lineVertices: path.count + 2 * posts.count, triangles: 2 * (path.count - 1) + posts.count)
        // In steps: walls take many times the memory of their path.
        let step = 1024
        for start in stride(from: 0, to: path.count - 1, by: step) {
            let part = Array(path[start...min(start + step, path.count - 1)])
            let walls = Extrusion.walls(part, thickness: thickness, normal: normal)
            add(walls, to: &shape.surface)
        }
        let lift = normal * thickness
        shape.lines.append(path.map { $0 + lift })
        shape.solidLines += posts.map { [$0, $0 + lift] }
    }

    private func add(
        _ walls: (positions: [SIMD3<Double>], normals: [SIMD3<Double>], indices: [UInt32]),
        to surface: inout SurfacePieces
    ) {
        surface.append(
            positions: walls.positions, normals: walls.normals.map { SIMD3<Float>($0) }, indices: walls.indices)
    }

    /// The inside of a loop in the coordinates of the entity (OCS), with walls and a lid if it is
    /// thick.
    private func addArea(
        _ loop: [SIMD3<Double>], _ toWcs: simd_double3x3, thickness: Double, to shape: inout Shape
    ) throws {
        let normal = toWcs.columns.2, corners = loop.map { toWcs * $0 }
        guard let indices = triangles(of: loop.map { SIMD2($0.x, $0.y) }) else {
            return try add(corners + corners.prefix(1), to: &shape.solidLines)
        }
        guard !indices.isEmpty else { return }
        try count(triangles: indices.count / 3)
        shape.surface.append(positions: corners, normal: normal, indices: indices)
        guard thickness != 0 else { return }
        try count(triangles: indices.count / 3 + 2 * corners.count)
        let lift = normal * thickness
        let walls = Extrusion.walls(corners + corners.prefix(1), thickness: thickness, normal: normal)
        add(walls, to: &shape.surface)
        shape.surface.append(positions: corners.map { $0 + lift }, normal: normal, indices: indices)
    }

    /// Empty if the loop has no area, nil if there is no time to fill it.
    private func triangles(of loop: [SIMD2<Double>]) -> [UInt32]? {
        guard !clock.isOver else { return nil }
        let fill = clock.measure { Triangulator.triangulateChecked([loop], maxWork: clock.maxFillWork) }
        return fill.isComplete ? fill.indices : nil
    }

    // MARK: - Polylines and meshes

    private func add(_ polyline: Polyline, _ toWcs: simd_double3x3, to shape: inout Shape) throws {
        let path = Curves.polyline(polyline, flattening)
        guard !polyline.isSpatial else { return try add(path, to: &shape.lines) }
        let isWide = polyline.constantWidth > 0
            || polyline.vertices.contains { $0.startWidth > 0 || $0.endWidth > 0 }
        guard isWide else {
            let isRaised = shape.properties.thickness != 0
            let posts = isRaised
                ? polyline.vertices.map { toWcs * SIMD3($0.position.x, $0.position.y, polyline.elevation) } : []
            return try addRaised(path.map { toWcs * $0 }, posts: posts, along: toWcs.columns.2, to: &shape)
        }
        try Curves.eachLoop(ofWide: polyline, flattening) { loop, _ in
            try addArea(loop, toWcs, thickness: shape.properties.thickness, to: &shape)
        }
        // From afar the width is less than a pixel. Some segments may have none at all.
        try add(path.map { toWcs * $0 }, to: &shape.solidLines)
    }

    private func addFace(_ corners: [SIMD3<Double>], hiddenEdges: UInt8, to shape: inout Shape) throws {
        try add(polygon: corners, to: &shape.surface)
        for i in corners.indices where i < 8 && hiddenEdges & (1 << UInt8(i)) == 0 {
            let next = corners[(i + 1) % corners.count]
            // A triangle repeats a corner.
            if corners[i] != next { try add([corners[i], next], to: &shape.solidLines) }
        }
    }

    /// The edges of a mesh with more would cover its surface, and take more memory than all the rest.
    private static let maxFacesWithEdges = 100_000

    private func add(_ mesh: PolygonMesh, to shape: inout Shape) throws {
        let hasEdges = mesh.faces.count <= Self.maxFacesWithEdges
        /// Neighboring faces share their edges.
        var edges: Set<SIMD2<Int>> = []
        let indices = mesh.vertices.indices
        for face in mesh.faces where face.allSatisfy({ indices.contains($0) }) {
            try add(polygon: face.map { mesh.vertices[$0] }, to: &shape.surface)
            guard hasEdges else { continue }
            for (a, b) in zip(face, face.dropFirst() + face.prefix(1))
            where mesh.vertices[a] != mesh.vertices[b] && edges.insert(SIMD2(min(a, b), max(a, b))).inserted {
                try add([mesh.vertices[a], mesh.vertices[b]], to: &shape.solidLines)
            }
        }
    }

    /// Lit as a flat one, even if it is not quite.
    private func add(polygon corners: [SIMD3<Double>], to surface: inout SurfacePieces) throws {
        guard let origin = corners.first, corners.count > 2 else { return }
        var normal = SIMD3<Double>.zero
        for (a, b) in zip(corners.dropFirst(), corners.dropFirst(2)) {
            normal += simd_cross(a - origin, b - origin)
        }
        guard normal != .zero, normal.isFinite else { return }
        let indices: [UInt32]
        if corners.count > 4 {
            let toPlane = Coordinates.ocsToWcs(normal).transpose
            let loop = corners.map { corner in
                let point = toPlane * (corner - origin)
                return SIMD2(point.x, point.y)
            }
            // The edges are drawn anyway.
            indices = triangles(of: loop) ?? []
        } else {
            indices = corners.count == 4 && corners[3] != corners[2] ? [0, 1, 2, 0, 2, 3] : [0, 1, 2]
        }
        try count(triangles: indices.count / 3)
        surface.append(positions: corners, normal: Coordinates.axis(normal), indices: indices)
    }

    // MARK: - Hatches

    private func add(_ hatch: Hatch, _ toWcs: simd_double3x3, to shape: inout Shape) throws {
        let pattern = PatternHatch(hatch, toBlock: toWcs, flattening: flattening)
        let isPatterned = !hatch.isSolid && !hatch.pattern.isEmpty
        if isPatterned {
            shape.pattern = pattern
            guard hatch.isMPolygon else { return }
        }
        guard !clock.isOver else {
            for line in HatchRender.looseBoundary(hatch, flattening) {
                try add(line.map(pattern.point), to: &shape.solidLines)
            }
            return
        }
        // Without its pattern: that is made later.
        var plain = hatch
        plain.pattern = []
        let geometry = clock.measure {
            HatchRender.geometry(plain, flattening, maxPatternSegments: 0, maxFillWork: clock.maxFillWork)
        }
        if !geometry.triangles.isEmpty {
            shape.isHatch = true
            try count(triangles: geometry.triangles.count / 3)
            shape.surface.append(
                positions: geometry.fillLoops.joined().map(pattern.point), normal: toWcs.columns.2,
                indices: geometry.triangles)
        }
        // At least the boundary if there is nothing to fill with.
        if hatch.isMPolygon || geometry.triangles.isEmpty {
            for line in geometry.boundary { try add(line.map(pattern.point), to: &shape.solidLines) }
        }
    }

    // MARK: - Text and leaders

    private func add(_ text: MultilineText, to shape: inout Shape) {
        let content = Label.Content.lines(text, normal: shape.properties.extrusion)
        shape.labels.append(Label(content, plane: matrix_identity_double4x4, styles: styles))
    }

    private func add(_ leader: MultiLeader, to shape: inout Shape) throws {
        let normal = Coordinates.axis(shape.properties.extrusion)
        let size = leader.arrowSize > 0 ? leader.arrowSize : defaultSize
        for line in leader.lines {
            guard let tip = line.first, let next = line.first(where: { $0 != tip }) else { continue }
            try add(line, to: &shape.solidLines)
            let along = simd_normalize(next - tip), across = simd_cross(normal, along)
            guard leader.hasArrow, simd_length(across) > 1e-9 else { continue }
            // Three times as long as wide.
            let base = tip + along * size, side = simd_normalize(across) * (size / 6)
            try count(triangles: 1)
            shape.surface.append(positions: [tip, base - side, base + side], normal: normal, indices: [0, 1, 2])
        }
        if let text = leader.text { add(text, to: &shape) }
    }
}
