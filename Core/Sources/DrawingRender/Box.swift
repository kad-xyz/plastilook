import simd

/// Bounds along the axes. Empty until a point is added.
struct Box {
    var low = SIMD3<Double>(repeating: .infinity)
    var high = SIMD3<Double>(repeating: -.infinity)

    var isEmpty: Bool { low.x > high.x }
    var size: SIMD3<Double> { isEmpty ? .zero : high - low }
    var center: SIMD3<Double> { isEmpty ? .zero : (low + high) / 2 }

    mutating func add(_ point: SIMD3<Double>) {
        low = simd_min(low, point)
        high = simd_max(high, point)
    }

    mutating func add(_ other: Box) {
        low = simd_min(low, other.low)
        high = simd_max(high, other.high)
    }

    /// Bounds of the box itself after the transform, so they may be larger than those of its contents.
    func transformed(by matrix: simd_double4x4) -> Box {
        var result = Box()
        guard !isEmpty else { return result }
        for corner in 0..<8 {
            result.add(
                matrix.point(
                    SIMD3(
                        corner & 1 == 0 ? low.x : high.x, corner & 2 == 0 ? low.y : high.y,
                        corner & 4 == 0 ? low.z : high.z)))
        }
        return result
    }
}

extension simd_double4x4 {
    init(_ linear: simd_double3x3, origin: SIMD3<Double> = .zero) {
        let (x, y, z) = linear.columns
        self.init(SIMD4(x, 0), SIMD4(y, 0), SIMD4(z, 0), SIMD4(origin, 1))
    }

    func point(_ p: SIMD3<Double>) -> SIMD3<Double> {
        let moved = self * SIMD4(p, 1)
        return SIMD3(moved.x, moved.y, moved.z)
    }

    /// Without the shift.
    var linear: simd_double3x3 {
        func vector(_ column: SIMD4<Double>) -> SIMD3<Double> { SIMD3(column.x, column.y, column.z) }
        return simd_double3x3(vector(columns.0), vector(columns.1), vector(columns.2))
    }

    var isFinite: Bool {
        let (x, y, z) = linear.columns
        return x.isFinite && y.isFinite && z.isFinite && point(.zero).isFinite
    }
}

extension simd_double3x3 {
    /// How much the longest axis is stretched.
    var largestScale: Double {
        max(simd_length(columns.0), simd_length(columns.1), simd_length(columns.2))
    }

    /// Takes the normal of a surface to where the matrix takes the surface; the length becomes the
    /// factor of its area. Triangles that go counter-clockwise around the normal still do, even in a
    /// mirror. Works for matrices that flatten Z too.
    var forNormals: simd_double3x3 {
        let (x, y, z) = columns
        return simd_double3x3(simd_cross(y, z), simd_cross(z, x), simd_cross(x, y))
    }
}
