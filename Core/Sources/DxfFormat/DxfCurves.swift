import DrawingModel

/// Lines, arcs, polylines, splines, and the frames of pictures.
struct DxfCurveDecoder: DxfEntityDecoder {
    func decode(_ record: DxfEntityRecord, _ encoding: DxfEncoding) -> [EntityGeometry]? {
        let origin = record.point(10) ?? .zero
        let geometry: [EntityGeometry]
        switch record.kind {
        case "LINE":
            geometry = [.line(origin, record.point(11) ?? .zero)]
        case "XLINE", "RAY":
            let direction = record.point(11) ?? .zero
            geometry = [.ray(origin: origin, direction: direction, isBothWays: record.kind == "XLINE")]
        case "POINT":
            geometry = [.point(origin)]
        case "CIRCLE":
            geometry = [.circle(center: origin, radius: record.real(40) ?? 0)]
        case "ARC":
            geometry = [.arc(
                center: origin, radius: record.real(40) ?? 0, start: record.angle(50), end: record.angle(51))]
        case "ELLIPSE":
            // Parameters, not angles in degrees.
            geometry = [.ellipse(
                center: origin, majorAxis: record.point(11) ?? .zero, ratio: record.real(40) ?? 1,
                start: record.real(41) ?? 0, end: record.real(42) ?? 2 * .pi)]
        case "LWPOLYLINE":
            geometry = lightPolyline(record)
        case "POLYLINE":
            geometry = polyline(record)
        case "SPLINE":
            geometry = spline(record)
        case "HELIX":
            geometry = helix(record, encoding)
        case "MLINE":
            geometry = multiline(record)
        case "IMAGE":
            geometry = [.imageFrame(imageFrame(record))]
        default:
            return nil
        }
        return record.hasInvalidValue ? record.unsupported : geometry
    }

    // MARK: Polylines

    private func lightPolyline(_ record: DxfEntityRecord) -> [EntityGeometry] {
        let vertices = record.flatVertices
        guard vertices.count <= record.limits.maxVerticesPerEntity else { return record.unsupported }
        return [.polyline(Polyline(
            vertices: vertices, isClosed: (record.integer(70) ?? 0) & 1 != 0,
            elevation: record.real(38) ?? 0, constantWidth: record.real(43) ?? 0))]
    }

    private func polyline(_ record: DxfEntityRecord) -> [EntityGeometry] {
        guard record.children.count <= record.limits.maxVerticesPerEntity else { return record.unsupported }
        let flags = record.integer(70) ?? 0
        if flags & (16 | 64) != 0 {
            let mesh: PolygonMesh? = flags & 64 != 0 ? record.polyfaceMesh : record.polygonMesh
            return mesh.map { [EntityGeometry.mesh($0)] } ?? record.unsupported
        }
        let isSpatial = flags & 8 != 0
        // The widths of the vertices that do not set their own.
        let startWidth = record.real(40) ?? 0, endWidth = record.real(41) ?? 0
        let vertices = record.drawnVertices.map { vertex -> PolylineVertex in
            let position = vertex.point(10) ?? .zero
            if isSpatial { return PolylineVertex(position: position) }
            return PolylineVertex(
                position: SIMD3(position.x, position.y, 0), bulge: vertex.real(42) ?? 0,
                startWidth: vertex.real(40) ?? startWidth, endWidth: vertex.real(41) ?? endWidth)
        }
        return [.polyline(Polyline(
            vertices: vertices, isClosed: flags & 1 != 0,
            elevation: isSpatial ? 0 : record.real(30) ?? 0, isSpatial: isSpatial))]
    }

    // MARK: Multilines

    private struct MultilineVertex {
        var position: SIMD3<Double>
        var miter = SIMD3<Double>.zero
        /// Distances of the elements along `miter`, nil if an element has none.
        var offsets: [Double?] = []
    }

    /// A polyline for each element, or one through the vertices if the elements are not known.
    private func multiline(_ record: DxfEntityRecord) -> [EntityGeometry] {
        let vertices = multilineVertices(record)
        let count = vertices.first?.offsets.count ?? 0
        guard vertices.count * max(1, count) <= record.limits.maxVerticesPerEntity else { return record.unsupported }
        let hasElements = count > 0
            && vertices.allSatisfy { $0.offsets.count == count && !$0.offsets.contains(nil) }
        let isClosed = (record.integer(71) ?? 0) & 2 != 0
        let plane = DxfPlane(normal: record.point(210))
        return (0..<(hasElements ? count : 1)).map { element in
            let points = vertices.map { vertex in
                vertex.position + vertex.miter * (hasElements ? vertex.offsets[element] ?? 0 : 0)
            }
            return .polyline(plane.polyline(points, isClosed: isClosed))
        }
    }

    private func multilineVertices(_ record: DxfEntityRecord) -> [MultilineVertex] {
        var vertices: [MultilineVertex] = []
        for pair in record.pairs {
            let last = vertices.count - 1
            switch (pair.code, pair.value) {
            case (11, .real(let x)): vertices.append(MultilineVertex(position: SIMD3(x, 0, 0)))
            case _ where last < 0: break
            case (21, .real(let y)): vertices[last].position.y = y
            case (31, .real(let z)): vertices[last].position.z = z
            case (13, .real(let x)): vertices[last].miter.x = x
            case (23, .real(let y)): vertices[last].miter.y = y
            case (33, .real(let z)): vertices[last].miter.z = z
            // Starts an element. Its first parameter is the offset, others are where it is broken.
            case (74, _): vertices[last].offsets.append(nil)
            case (41, .real(let offset)):
                let element = vertices[last].offsets.count - 1
                if element >= 0, vertices[last].offsets[element] == nil { vertices[last].offsets[element] = offset }
            default: break
            }
        }
        return vertices
    }

    // MARK: Splines

    private func spline(_ record: DxfEntityRecord) -> [EntityGeometry] {
        let spline = Spline(
            record, degreeCode: 71, weightCode: 41, isClosed: (record.integer(70) ?? 0) & 1 != 0)
        let count = max(spline.controlPoints.count, spline.fitPoints.count, spline.knots.count)
        return count <= record.limits.maxVerticesPerEntity ? [.spline(spline)] : record.unsupported
    }

    /// The curve is written as a spline, followed by what it was made from, in the same group codes.
    private func helix(_ record: DxfEntityRecord, _ encoding: DxfEncoding) -> [EntityGeometry] {
        var curve = record
        let end = record.pairs.firstIndex { $0.code == 100 && record.text($0.value, encoding) == "AcDbHelix" }
        if let end { curve.pairs = Array(record.pairs[..<end]) }
        return spline(curve)
    }

    // MARK: Pictures

    private func imageFrame(_ record: DxfEntityRecord) -> [SIMD3<Double>] {
        let origin = record.point(10) ?? .zero
        // The sides of a pixel.
        let u = record.point(11) ?? .zero, v = record.point(12) ?? .zero
        let width = record.real(13) ?? 0, height = record.real(23) ?? 0
        let clip = record.points(14)
        if record.integer(71) == 2, record.integer(280) != 0, clip.count >= 3,
           clip.count <= record.limits.maxVerticesPerEntity {
            // In pixels from the center of the top left one, down the picture.
            return clip.map { origin + u * ($0.x + 0.5) + v * (height - $0.y - 0.5) }
        }
        let right = u * width, up = v * height
        return [origin, origin + right, origin + right + up, origin + up]
    }
}

extension DxfEntityRecord {
    /// The vertices of a flat polyline whose vertices are not records of their own.
    var flatVertices: [PolylineVertex] {
        var vertices: [PolylineVertex] = []
        vertices.reserveCapacity(pairs.count(where: { $0.code == 10 }))
        for pair in pairs {
            guard case .real(let number) = pair.value else { continue }
            if pair.code == 10 {
                vertices.append(PolylineVertex(position: SIMD3(number, 0, 0)))
                continue
            }
            let last = vertices.count - 1
            guard last >= 0 else { continue }
            switch pair.code {
            case 20: vertices[last].position.y = number
            case 40: vertices[last].startWidth = number
            case 41: vertices[last].endWidth = number
            case 42: vertices[last].bulge = number
            default: break
            }
        }
        return vertices
    }

    /// The subentities of a `POLYLINE`, without the points that only control a smoothed one.
    var drawnVertices: [DxfEntityRecord] {
        guard (integer(70) ?? 0) & 4 != 0 else { return children }
        return children.filter { ($0.integer(70) ?? 0) & 16 == 0 }
    }
}

extension Spline {
    /// A `SPLINE`, or an edge of a hatch, which has other codes for some of the values.
    init(_ record: DxfEntityRecord, degreeCode: Int, weightCode: Int, isClosed: Bool) {
        let controlPoints = record.points(10)
        var weights = record.reals(weightCode)
        if weights.count != controlPoints.count || weights.allSatisfy({ $0 == weights.first }) { weights = [] }
        self.init(
            // No real curve has a degree near the upper bound.
            degree: min(max(1, record.integer(degreeCode) ?? 3), 100), knots: record.reals(40),
            controlPoints: controlPoints, weights: weights, fitPoints: record.points(11), isClosed: isClosed)
    }
}
