import DrawingModel

/// Shapes with corners: filled ones, faces and meshes.
struct DxfMeshDecoder: DxfEntityDecoder {
    func decode(_ record: DxfEntityRecord, _ encoding: DxfEncoding) -> [EntityGeometry]? {
        let geometry: [EntityGeometry]
        switch record.kind {
        case "SOLID", "TRACE":
            geometry = [.fill(corners(record))]
        case "3DFACE":
            let hiddenEdges = UInt8((record.integer(70) ?? 0) & 0b1111)
            geometry = [.face(corners(record), hiddenEdges: hiddenEdges)]
        case "MESH":
            geometry = mesh(record).map { [EntityGeometry.mesh($0)] } ?? record.unsupported
        default:
            return nil
        }
        return record.hasInvalidValue ? record.unsupported : geometry
    }

    /// Without a fourth corner it is the same as the third.
    private func corners(_ record: DxfEntityRecord) -> [SIMD3<Double>] {
        let third = record.point(12) ?? .zero
        return [record.point(10) ?? .zero, record.point(11) ?? .zero, third, record.point(13) ?? third]
    }

    /// The mesh as it is before smoothing. Nil if it is too large or its list of faces is broken.
    private func mesh(_ record: DxfEntityRecord) -> PolygonMesh? {
        let vertices = record.points(10)
        guard vertices.count <= record.limits.maxVerticesPerEntity, let faces = faces(record) else { return nil }
        return PolygonMesh(vertices: vertices, faces: faces)
    }

    /// The list has the number of corners of each face, followed by their indices. Nil if it is
    /// broken or too long.
    private func faces(_ record: DxfEntityRecord) -> [[Int]]? {
        guard let start = record.pairs.firstIndex(where: { $0.code == 93 }) else { return [] }
        var faces: [[Int]] = [], face: [Int] = []
        var cornersLeft = 0, triangleCount = 0
        for pair in record.pairs[(start + 1)...] {
            // The edges come next, with the same code for their items but after a size of their own.
            guard pair.code == 90, case .integer(let number) = pair.value else { break }
            if cornersLeft == 0 {
                guard number >= 0 else { return nil }
                cornersLeft = Int(number)
                face = []
                // The number may be anything, whatever comes after it.
                face.reserveCapacity(min(cornersLeft, 64))
            } else {
                face.append(Int(number))
                // Each corner after the second adds a triangle, so corners are limited too.
                if face.count > 2 {
                    triangleCount += 1
                    guard triangleCount <= record.limits.maxTrianglesPerMesh else { return nil }
                }
                cornersLeft -= 1
                if cornersLeft == 0, face.count >= 3 { faces.append(face) }
            }
        }
        return cornersLeft == 0 ? faces : nil
    }
}

// MARK: - Meshes written as polylines

extension DxfEntityRecord {
    /// A grid of vertices, row by row. Nil if there are fewer vertices than the grid needs.
    var polygonMesh: PolygonMesh? {
        let flags = integer(70) ?? 0
        // A smoothed mesh has a grid of another size.
        let isSmooth = flags & 4 != 0
        let rows = integer(isSmooth ? 73 : 71) ?? 0, columns = integer(isSmooth ? 74 : 72) ?? 0
        let vertices = drawnVertices.map { $0.point(10) ?? .zero }
        // The product of the two may not fit in an `Int`.
        guard rows > 0, columns > 0, columns <= vertices.count / rows else { return nil }
        let isClosedAcrossRows = flags & 1 != 0 && rows > 2
        let isClosedAcrossColumns = flags & 32 != 0 && columns > 2
        var faces: [[Int]] = []
        for row in 0..<(isClosedAcrossRows ? rows : rows - 1) {
            let start = row * columns, next = (row + 1) % rows * columns
            for column in 0..<(isClosedAcrossColumns ? columns : columns - 1) {
                let right = (column + 1) % columns
                faces.append([start + column, start + right, next + right, next + column])
            }
        }
        return PolygonMesh(vertices: vertices, faces: faces)
    }

    /// Vertices, and faces that list them by number from one.
    var polyfaceMesh: PolygonMesh {
        var mesh = PolygonMesh(vertices: [], faces: [])
        for child in children {
            let flags = child.integer(70) ?? 0
            guard flags & 128 != 0, flags & 64 == 0 else {
                mesh.vertices.append(child.point(10) ?? .zero)
                continue
            }
            // A negative number hides the edge that starts there, a zero stands for no corner.
            let face = (71...74).compactMap { child.integer($0) }.filter { $0 != 0 }.map { abs($0) - 1 }
            if face.count >= 3 { mesh.faces.append(face) }
        }
        return mesh
    }
}
