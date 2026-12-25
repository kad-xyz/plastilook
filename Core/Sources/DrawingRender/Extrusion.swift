import simd

enum Extrusion {
    /// Side walls of a polyline lifted by `thickness` along `normal`: positions, normals, indices.
    /// Each segment gets its own four points, so its wall is shaded flat. A closed path repeats its
    /// first point at the end. Segments along `normal` have no wall.
    static func walls(
        _ path: [SIMD3<Double>], thickness: Double, normal: SIMD3<Double>
    ) -> (positions: [SIMD3<Double>], normals: [SIMD3<Double>], indices: [UInt32]) {
        var positions: [SIMD3<Double>] = [], normals: [SIMD3<Double>] = []
        var indices: [UInt32] = []
        guard thickness.isFinite, thickness != 0 else { return (positions, normals, indices) }
        let segmentCount = max(path.count - 1, 0)
        positions.reserveCapacity(4 * segmentCount)
        normals.reserveCapacity(4 * segmentCount)
        indices.reserveCapacity(6 * segmentCount)

        let up = Coordinates.axis(normal) * (thickness < 0 ? -1 : 1)
        let lift = up * abs(thickness)
        for (a, b) in zip(path, path.dropFirst()) {
            let across = simd_cross(b - a, up)
            let length = simd_length(across)
            guard length > 0, length.isFinite else { continue }
            let first = UInt32(positions.count)
            positions += [a, b, b + lift, a + lift]
            normals += repeatElement(across / length, count: 4)
            indices += [first, first + 1, first + 2, first, first + 2, first + 3]
        }
        return (positions, normals, indices)
    }
}
