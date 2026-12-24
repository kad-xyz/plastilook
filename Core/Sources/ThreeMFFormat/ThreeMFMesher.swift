import Foundation
import ModelCore
import simd

/// Turns a mesh of the file into parts: 3MF has neither normals nor lines for the edges.
///
/// Works in world space, where a mirrored or stretched copy needs no special care.
struct ThreeMFMesher {
    /// Faces that meet at a smaller angle are parts of one curved surface and get common normals;
    /// at this angle or a larger one there is an edge. Curved surfaces are exported with steps of
    /// 5 to 20 degrees, while the flattest edges that matter, like chamfers, have 45. Half a degree
    /// less than 30, the angle of a cylinder with 12 sides: rounding must not tell them apart.
    private static let creaseAngle = 29.5 * Double.pi / 180
    private static let creaseCosine = cos(creaseAngle)

    /// What the rest of the model may still take.
    struct Limits {
        var parts: Int
        var vertices: Int
        /// At least one. An object with more colors than this gets only its own.
        /// Two points for every line; nil if no lines are wanted.
        var edgePoints: Int?
    }

    struct Output {
        /// One for each color.
        var parts: [Part]
        var low: SIMD3<Float>
        var high: SIMD3<Float>
        /// There are more edges than allowed, so the parts have none.
        var hasTooManyEdges: Bool
    }

    private struct Line {
        var from: UInt32
        var to: UInt32
        /// The line belongs to the part this triangle is in.
        var triangle: Int
    }

    /// Millimeters.
    private var positions: [SIMD3<Float>]
    /// Vertex indices, three for each good triangle.
    private var corners: [UInt32] = []
    private var colors: [ThreeMFColor?] = []
    /// An index into `colors` for each good triangle; empty if there is only one color.
    private var colorOfTriangle: [UInt32] = []
    private var low = SIMD3(repeating: Float.infinity)
    private var high = SIMD3(repeating: -Float.infinity)

    private var triangleCount: Int { corners.count / 3 }

    /// nil if there is no triangle to draw. Throws `tooLarge` if the limit of vertices is exceeded.
    static func mesh(
        _ occurrence: ThreeMFOccurrence, millimetersInUnit: Double, limits: Limits, isCancelled: () -> Bool
    ) throws -> Output? {
        let mesher = try ThreeMFMesher(
            occurrence, millimetersInUnit: millimetersInUnit, maxColors: limits.parts, isCancelled: isCancelled)
        guard mesher.triangleCount > 0 else { return nil }
        return try mesher.output(name: occurrence.name, limits: limits, isCancelled: isCancelled)
    }

    // MARK: - Good triangles

    private init(
        _ occurrence: ThreeMFOccurrence, millimetersInUnit scale: Double, maxColors: Int, isCancelled: () -> Bool
    ) throws {
        let toWorld = simd_double4x4(diagonal: SIMD4<Double>(scale, scale, scale, 1)) * occurrence.toModel
        let mesh = occurrence.mesh
        positions = mesh.vertices.map { vertex in
            let p = toWorld * SIMD4<Double>(Double(vertex.x), Double(vertex.y), Double(vertex.z), 1)
            return SIMD3<Float>(Float(p.x), Float(p.y), Float(p.z))
        }
        let (x, y, z, _) = toWorld.columns
        let isMirrored = simd_double3x3(Self.xyz(x), Self.xyz(y), Self.xyz(z)).determinant < 0

        var hasTriangleColors = !mesh.triangleColors.isEmpty
        var indexOfColor: [ThreeMFColor?: UInt32] = [:]
        // Neighbors mostly have the same color, so the last one is worth remembering.
        var lastReference: ThreeMFColorReference?
        var lastColor: UInt32 = 0
        if !hasTriangleColors { colors = [occurrence.color(ThreeMFColorReference())] }

        let count = mesh.indices.count / 3
        corners.reserveCapacity(count * 3)
        for triangle in 0..<count {
            try Self.poll(triangle, isCancelled)
            let a = mesh.indices[3 * triangle]
            var b = mesh.indices[3 * triangle + 1], c = mesh.indices[3 * triangle + 2]
            // Otherwise the front side would face inwards.
            if isMirrored { swap(&b, &c) }
            guard max(a, b, c) < positions.count else { continue }
            // Zero for a triangle without an area, NaN or infinite if a coordinate is.
            let size = simd_length(cross(a, b, c))
            guard size > 0, size.isFinite else { continue }

            corners.append(a)
            corners.append(b)
            corners.append(c)
            for corner in [a, b, c] {
                low = simd_min(low, positions[Int(corner)])
                high = simd_max(high, positions[Int(corner)])
            }

            guard hasTriangleColors else { continue }
            let reference = mesh.triangleColors[triangle]
            if reference != lastReference {
                let color = occurrence.color(reference)
                if let index = indexOfColor[color] {
                    lastColor = index
                } else if colors.count == maxColors {
                    // Colors are worth less than the model.
                    hasTriangleColors = false
                    colors = [occurrence.color(ThreeMFColorReference())]
                    colorOfTriangle = []
                    continue
                } else {
                    lastColor = UInt32(colors.count)
                    indexOfColor[color] = lastColor
                    colors.append(color)
                }
                lastReference = reference
            }
            colorOfTriangle.append(lastColor)
        }
        if colors.count == 1 { colorOfTriangle = [] }
    }

    // MARK: - Smoothing

    /// Joins the corners of triangles that share a vertex and a normal. Returns the number of the
    /// group for each corner, and the edges to draw; nil instead of them if there are too many.
    private func smooth(
        maxEdgePoints: Int?, isCancelled: () -> Bool
    ) throws -> (groupOfCorner: [UInt32], groupCount: Int, lines: [Line]?) {
        // Corners start in groups of their own; a smooth edge joins those at both of its ends.
        // This way a vertex gets one normal for each run of smooth faces around it.
        var groups = Array(0..<UInt32(corners.count))
        var lines: [Line]? = maxEdgePoints == nil ? nil : []
        try forEachEdge(isCancelled: isCancelled) { from, to, first, second in
            if let second, isSmooth(first, second) {
                Self.join(corner(of: first, at: from), corner(of: second, at: from), &groups)
                Self.join(corner(of: first, at: to), corner(of: second, at: to), &groups)
            } else if let count = lines?.count, let maxEdgePoints {
                if 2 * (count + 1) > maxEdgePoints {
                    lines = nil
                } else {
                    lines?.append(Line(from: from, to: to, triangle: first))
                }
            }
        }

        for corner in groups.indices { groups[corner] = Self.root(UInt32(corner), &groups) }
        // The root of a group is its first corner, so it is numbered before the others need it.
        var count: UInt32 = 0
        for corner in groups.indices {
            if groups[corner] == UInt32(corner) {
                groups[corner] = count
                count += 1
            } else {
                groups[corner] = groups[Int(groups[corner])]
            }
        }
        return (groups, Int(count), lines)
    }

    /// Calls `body` once for each edge with its ends and its first triangle. The second triangle is
    /// nil unless the edge has exactly two.
    ///
    /// The sides of all triangles are grouped by the lower of their two vertices, then sorted by
    /// the higher one. This takes 8 bytes for a side whatever the shape of the mesh is, several
    /// times less than a dictionary of the edges.
    private func forEachEdge(
        isCancelled: () -> Bool, _ body: (_ from: UInt32, _ to: UInt32, _ first: Int, _ second: Int?) -> Void
    ) throws {
        // Where the sides of each vertex start; one more for the end of the last.
        var starts = [UInt32](repeating: 0, count: positions.count + 1)
        for side in corners.indices { starts[Int(ends(ofSide: side).low) + 1] += 1 }
        for vertex in positions.indices { starts[vertex + 1] += starts[vertex] }

        // The higher vertex, then the number of the side: triangles stay in their order.
        var sides = [UInt64](repeating: 0, count: corners.count)
        var next = starts
        for side in corners.indices {
            try Self.poll(side, isCancelled)
            let (low, high) = ends(ofSide: side)
            sides[Int(next[Int(low)])] = UInt64(high) << 32 | UInt64(side)
            next[Int(low)] += 1
        }
        next = []

        try sides.withUnsafeMutableBufferPointer { sides in
            for vertex in positions.indices {
                try Self.poll(vertex, isCancelled)
                let range = Int(starts[vertex])..<Int(starts[vertex + 1])
                if range.count > 1 {
                    var sidesOfVertex = UnsafeMutableBufferPointer(rebasing: sides[range])
                    sidesOfVertex.sort()
                }
                var i = range.lowerBound
                while i < range.upperBound {
                    var end = i + 1
                    while end < range.upperBound, sides[end] >> 32 == sides[i] >> 32 { end += 1 }
                    let first = Int(sides[i] & 0xFFFF_FFFF) / 3
                    let second = end - i == 2 ? Int(sides[i + 1] & 0xFFFF_FFFF) / 3 : nil
                    body(UInt32(vertex), UInt32(sides[i] >> 32), first, second)
                    i = end
                }
            }
        }
    }

    /// The vertices of the side that starts at a corner.
    private func ends(ofSide side: Int) -> (low: UInt32, high: UInt32) {
        let a = corners[side], b = corners[side % 3 == 2 ? side - 2 : side + 1]
        return (min(a, b), max(a, b))
    }

    private func isSmooth(_ first: Int, _ second: Int) -> Bool {
        let a = cross(first), b = cross(second)
        return simd_dot(a, b) > Self.creaseCosine * simd_length(a) * simd_length(b)
    }

    /// The triangle must have the vertex.
    private func corner(of triangle: Int, at vertex: UInt32) -> UInt32 {
        let first = 3 * triangle
        let corner = corners[first] == vertex ? first : corners[first + 1] == vertex ? first + 1 : first + 2
        return UInt32(corner)
    }

    private static func root(_ corner: UInt32, _ groups: inout [UInt32]) -> UInt32 {
        var corner = corner
        while groups[Int(corner)] != corner {
            // Shortens the way for the next time.
            groups[Int(corner)] = groups[Int(groups[Int(corner)])]
            corner = groups[Int(corner)]
        }
        return corner
    }

    private static func join(_ a: UInt32, _ b: UInt32, _ groups: inout [UInt32]) {
        let first = root(a, &groups), second = root(b, &groups)
        groups[Int(max(first, second))] = min(first, second)
    }

    // MARK: - Parts

    private func output(name: String, limits: Limits, isCancelled: () -> Bool) throws -> Output {
        let (groupOfCorner, groupCount, lines) = try smooth(
            maxEdgePoints: limits.edgePoints, isCancelled: isCancelled)
        // Sharp edges multiply the vertices, up to three for every triangle.
        guard groupCount <= limits.vertices else { throw ModelError.tooLarge }
        let normals = try normals(groupOfCorner, groupCount, isCancelled: isCancelled)

        var trianglesOfColor = [[UInt32]](repeating: [], count: colorOfTriangle.isEmpty ? 0 : colors.count)
        for (triangle, color) in colorOfTriangle.enumerated() {
            trianglesOfColor[Int(color)].append(UInt32(triangle))
        }
        var linesOfColor = [[[SIMD3<Float>]]](repeating: [], count: colors.count)
        for line in lines ?? [] {
            let color = colorOfTriangle.isEmpty ? 0 : Int(colorOfTriangle[line.triangle])
            linesOfColor[color].append([positions[Int(line.from)], positions[Int(line.to)]])
        }

        var parts: [Part] = []
        parts.reserveCapacity(colors.count)
        // The vertex of the current part for each group.
        var vertexOfGroup = [UInt32](repeating: .max, count: groupCount)
        var vertexCount = 0
        for (color, value) in colors.enumerated() {
            if isCancelled() { throw ModelError.cancelled }
            var part = Part(
                name: name, color: value?.rgba, positions: [], normals: [], indices: [], edges: linesOfColor[color])
            func add(_ triangle: Int) {
                for corner in 3 * triangle..<3 * triangle + 3 {
                    let group = Int(groupOfCorner[corner])
                    if vertexOfGroup[group] == .max {
                        vertexOfGroup[group] = UInt32(part.positions.count)
                        part.positions.append(positions[Int(corners[corner])])
                        part.normals.append(normals[group])
                    }
                    part.indices.append(vertexOfGroup[group])
                }
            }
            if colorOfTriangle.isEmpty {
                part.positions.reserveCapacity(groupCount)
                part.normals.reserveCapacity(groupCount)
                part.indices.reserveCapacity(corners.count)
                for triangle in 0..<triangleCount { add(triangle) }
            } else {
                for triangle in trianglesOfColor[color] { add(Int(triangle)) }
                // Clears only what was used: there may be thousands of colors.
                for triangle in trianglesOfColor[color] {
                    for corner in 3 * Int(triangle)..<3 * Int(triangle) + 3 {
                        vertexOfGroup[Int(groupOfCorner[corner])] = .max
                    }
                }
            }
            vertexCount += part.positions.count
            // Parts of different colors have their own copies of common vertices.
            guard vertexCount <= limits.vertices else { throw ModelError.tooLarge }
            parts.append(part)
        }
        return Output(
            parts: parts, low: low, high: high, hasTooManyEdges: limits.edgePoints != nil && lines == nil)
    }

    /// The mean of the faces of each group, larger faces count more.
    private func normals(
        _ groupOfCorner: [UInt32], _ groupCount: Int, isCancelled: () -> Bool
    ) throws -> [SIMD3<Float>] {
        // Relative to the size of the mesh, areas fit `Float` in any units.
        let size = simd_reduce_max(SIMD3<Double>(high) - SIMD3<Double>(low))
        var result = [SIMD3<Float>](repeating: .zero, count: groupCount)
        for triangle in 0..<triangleCount {
            try Self.poll(triangle, isCancelled)
            let normal = SIMD3<Float>(cross(triangle) / size / size)
            for corner in 3 * triangle..<3 * triangle + 3 { result[Int(groupOfCorner[corner])] += normal }
        }
        for group in result.indices { result[group] = Self.unit(result[group]) }
        return result
    }

    // MARK: - Vectors

    /// Twice the area long. In `Double`: the products of coordinates may not fit `Float`.
    private func cross(_ a: UInt32, _ b: UInt32, _ c: UInt32) -> SIMD3<Double> {
        let origin = SIMD3<Double>(positions[Int(a)])
        return simd_cross(
            SIMD3<Double>(positions[Int(b)]) - origin, SIMD3<Double>(positions[Int(c)]) - origin)
    }

    private func cross(_ triangle: Int) -> SIMD3<Double> {
        cross(corners[3 * triangle], corners[3 * triangle + 1], corners[3 * triangle + 2])
    }

    private static func xyz(_ v: SIMD4<Double>) -> SIMD3<Double> { SIMD3(v.x, v.y, v.z) }

    /// Zero if the vector has no direction.
    private static func unit(_ v: SIMD3<Float>) -> SIMD3<Float> {
        // Scaled first: the squares of small numbers do not fit `Float`.
        let largest = simd_reduce_max(simd_abs(v))
        guard largest > 0, largest.isFinite else { return .zero }
        return simd_normalize(v / largest)
    }

    private static func poll(_ i: Int, _ isCancelled: () -> Bool) throws {
        if i & 0xFFFF == 0, isCancelled() { throw ModelError.cancelled }
    }
}
