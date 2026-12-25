import simd

extension Shape.Ray {
    /// The part within the bounds enlarged twice; nil if there is none. In a flat drawing at the height
    /// of the rest: from above that looks the same.
    func clipped(to bounds: Box, isFlat: Bool) -> [SIMD3<Double>]? {
        var origin = self.origin, direction = self.direction
        if isFlat {
            origin.z = bounds.center.z
            direction.z = 0
        }
        let largest = simd_reduce_max(simd_abs(direction))
        guard origin.isFinite, direction.isFinite, largest > 0 else { return nil }
        direction /= largest

        var from = isBothWays ? -Double.infinity : 0, to = Double.infinity
        for axis in 0..<3 {
            // At least a little, or a ray along a flat side would be lost to rounding.
            let half = max(bounds.size[axis], simd_reduce_max(bounds.size) * 1e-6)
            let distance = bounds.center[axis] - origin[axis]
            if direction[axis] == 0 {
                guard abs(distance) <= half else { return nil }
            } else {
                let a = (distance - half) / direction[axis], b = (distance + half) / direction[axis]
                from = max(from, min(a, b))
                to = min(to, max(a, b))
            }
        }
        guard from < to, from.isFinite, to.isFinite else { return nil }
        return [origin + direction * from, origin + direction * to]
    }
}
