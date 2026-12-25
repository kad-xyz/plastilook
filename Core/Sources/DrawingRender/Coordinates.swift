import DrawingModel
import Foundation
import simd

enum Coordinates {
    /// The axes of the coordinate system of an entity (OCS) as columns, by the "arbitrary axis
    /// algorithm" of the DXF reference.
    static func ocsToWcs(_ extrusion: SIMD3<Double>) -> simd_double3x3 {
        let z = axis(extrusion)
        let isNearZ = abs(z.x) < 1.0 / 64 && abs(z.y) < 1.0 / 64
        let x = simd_normalize(simd_cross(isNearZ ? SIMD3(0, 1, 0) : SIMD3(0, 0, 1), z))
        return simd_double3x3(x, simd_normalize(simd_cross(z, x)), z)
    }

    /// Takes the points of the block to where one copy of the insert is: in the space or the block
    /// the insert itself is in. `extrusion` is that of the entity of the insert.
    static func transform(
        of insert: Insert, block: Block, column: Int, row: Int, extrusion: SIMD3<Double> = SIMD3(0, 0, 1)
    ) -> simd_double4x4 {
        let cosine = cos(insert.rotation), sine = sin(insert.rotation)
        let rotation = simd_double3x3(SIMD3(cosine, sine, 0), SIMD3(-sine, cosine, 0), SIMD3(0, 0, 1))
        let linear = rotation * simd_double3x3(diagonal: insert.scale)
        let step = SIMD3(Double(column) * insert.columnSpacing, Double(row) * insert.rowSpacing, 0)
        let origin = insert.position + rotation * step - linear * block.basePoint

        let toWcs = ocsToWcs(extrusion)
        let (x, y, z) = (toWcs * linear).columns
        return simd_double4x4(SIMD4(x, 0), SIMD4(y, 0), SIMD4(z, 0), SIMD4(toWcs * origin, 1))
    }

    /// The direction of an extrusion; Z if it has none.
    static func axis(_ extrusion: SIMD3<Double>) -> SIMD3<Double> {
        let largest = simd_reduce_max(simd_abs(extrusion))
        guard extrusion.isFinite, largest > 0 else { return SIMD3(0, 0, 1) }
        // Scaled first: the squares of very small or large numbers do not fit `Double`.
        return simd_normalize(extrusion / largest)
    }
}

extension SIMD3<Double> {
    var isFinite: Bool { x.isFinite && y.isFinite && z.isFinite }
}
