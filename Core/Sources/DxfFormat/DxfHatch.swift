import DrawingModel
import Foundation

struct DxfHatchDecoder: DxfEntityDecoder {
    func decode(_ record: DxfEntityRecord, _ encoding: DxfEncoding) -> [EntityGeometry]? {
        let isMPolygon = record.kind == "MPOLYGON"
        guard isMPolygon || record.kind == "HATCH" else { return nil }
        guard !record.hasInvalidValue, let loops = loops(record) else { return record.unsupported }
        // In an `MPOLYGON` 70 is a version.
        let isFilled = isMPolygon ? (record.integer(71) ?? 0) != 0 : (record.integer(70) ?? 1) != 0
        let isSolid = isFilled || isGradient(record)
        return [.hatch(Hatch(
            loops: loops, elevation: record.real(30) ?? 0, isSolid: isSolid,
            pattern: isSolid ? [] : pattern(record), isMPolygon: isMPolygon))]
    }

    // MARK: Gradient

    /// The first color of a gradient.
    func colorOverride(_ record: DxfEntityRecord) -> EntityColor? {
        guard isGradient(record), let start = record.pairs.firstIndex(where: { $0.code == 450 }) else { return nil }
        var color: EntityColor?
        var colorCount = 0
        for pair in record.pairs[start...] {
            switch (pair.code, pair.value) {
            // Starts a color, which is written as an index, as RGB, or both.
            case (463, _):
                colorCount += 1
                if colorCount > 1 { return color }
            case (63, .integer(let index)): color = color ?? EntityColor(dxfIndex: index)
            case (421, .integer(let rgb)): return EntityColor(dxfTrueColor: rgb) ?? color
            default: break
            }
        }
        return color
    }

    private func isGradient(_ record: DxfEntityRecord) -> Bool {
        record.integer(450) == 1
    }

    // MARK: Pattern

    /// The lines are written with the angle and the scale of the hatch applied. Empty if there are
    /// more of them, or of dashes in one, than any real pattern has.
    private func pattern(_ record: DxfEntityRecord) -> [HatchPatternLine] {
        let maxLines = 64, maxDashes = 64
        var lines: [HatchPatternLine] = []
        for pair in record.pairs {
            guard case .real(let number) = pair.value else { continue }
            if pair.code == 53 {
                guard lines.count < maxLines else { return [] }
                lines.append(HatchPatternLine(angle: number / 180 * .pi, offset: .zero))
                continue
            }
            let last = lines.count - 1
            guard last >= 0 else { continue }
            switch pair.code {
            case 43: lines[last].base.x = number
            case 44: lines[last].base.y = number
            case 45: lines[last].offset.x = number
            case 46: lines[last].offset.y = number
            case 49:
                guard lines[last].dashes.count < maxDashes else { return [] }
                lines[last].dashes.append(number)
            default: break
            }
        }
        return lines
    }

    // MARK: Boundary

    private struct BoundaryPath {
        /// 1 is external, 2 a polyline, 16 outermost.
        var flags: Int
        var pairs: [DxfPair] = []
    }

    /// Nil if the boundary is too large or has an edge of an unknown type.
    private func loops(_ record: DxfEntityRecord) -> [HatchLoop]? {
        let paths = boundaryPaths(record)
        let total = paths.reduce(0) { $0 + size(of: $1) }
        guard max(total, paths.count) <= record.limits.maxVerticesPerEntity else { return nil }
        var loops: [HatchLoop] = []
        for path in drawnPaths(paths, style: record.integer(75) ?? 0) {
            guard let edges = edges(path, of: record) else { return nil }
            if !edges.isEmpty { loops.append(HatchLoop(edges: edges, isOuter: path.flags & 1 != 0)) }
        }
        return loops
    }

    /// The number of vertices, or of edges with the points and knots of the splines among them.
    private func size(of path: BoundaryPath) -> Int {
        if path.flags & 2 != 0 { return path.pairs.count(where: { $0.code == 10 }) }
        var size = 0, isSpline = false
        for pair in path.pairs {
            switch pair.code {
            case 72:
                size += 1
                isSpline = pair.value == .integer(4)
            case 10, 11, 40:
                if isSpline { size += 1 }
            default: break
            }
        }
        return size
    }

    /// The group codes of the boundary mean other things before and after it.
    private func boundaryPaths(_ record: DxfEntityRecord) -> [BoundaryPath] {
        var paths: [BoundaryPath] = []
        var isInBoundary = false
        boundary: for pair in record.pairs {
            guard isInBoundary else {
                // The number of paths.
                isInBoundary = pair.code == 91
                continue
            }
            switch (pair.code, pair.value) {
            // The style, the type and the size of the pattern, the seed points, the gradient.
            case (75, _), (76, _), (78, _), (98, _), (450, _): break boundary
            case (92, .integer(let flags)): paths.append(BoundaryPath(flags: Int(flags)))
            default:
                if !paths.isEmpty { paths[paths.count - 1].pairs.append(pair) }
            }
        }
        return paths
    }

    /// Without the paths that the style leaves out: 1 fills only the outer area, 2 ignores islands.
    /// If the paths do not tell what they are, all of them stay.
    private func drawnPaths(_ paths: [BoundaryPath], style: Int) -> [BoundaryPath] {
        let flags: Int
        switch style {
        case 1: flags = 1 | 16
        case 2: flags = 1
        default: return paths
        }
        let outer = paths.filter { $0.flags & flags != 0 }
        return outer.isEmpty ? paths : outer
    }

    private func edges(_ path: BoundaryPath, of record: DxfEntityRecord) -> [HatchEdge]? {
        var part = DxfEntityRecord(kind: record.kind, pairs: path.pairs, data: record.data, limits: record.limits)
        if path.flags & 2 != 0 {
            let vertices = part.flatVertices
            let isClosed = part.integer(73) != 0
            return vertices.isEmpty ? [] : [.polyline(Polyline(vertices: vertices, isClosed: isClosed))]
        }
        // The type of an edge comes first in it.
        let starts = path.pairs.indices.filter { path.pairs[$0].code == 72 }
        var edges: [HatchEdge] = []
        edges.reserveCapacity(starts.count)
        for (i, start) in starts.enumerated() {
            let end = i + 1 < starts.count ? starts[i + 1] : path.pairs.count
            part.pairs = Array(path.pairs[start..<end])
            guard let edge = edge(part) else { return nil }
            edges.append(edge)
        }
        return edges
    }

    private func edge(_ record: DxfEntityRecord) -> HatchEdge? {
        let origin = planePoint(record, 10)
        let isCounterClockwise = record.integer(73) != 0
        switch record.integer(72) {
        case 1:
            return .line(origin, planePoint(record, 11))
        case 2:
            let (start, sweep) = angles(record, isCounterClockwise: isCounterClockwise)
            return .arc(
                center: origin, radius: record.real(40) ?? 0, start: start, end: start + sweep,
                isCounterClockwise: isCounterClockwise)
        case 3:
            let ratio = record.real(40) ?? 1
            let (angle, sweep) = angles(record, isCounterClockwise: isCounterClockwise)
            let start = ellipseParameter(angle, ratio: ratio)
            // A full turn is one from any point, without the rounding of the conversion.
            let end = abs(sweep) == 2 * .pi ? start + sweep : ellipseParameter(angle + sweep, ratio: ratio)
            return .ellipse(
                center: origin, majorAxis: planePoint(record, 11), ratio: ratio, start: start, end: end,
                isCounterClockwise: isCounterClockwise)
        case 4:
            return .spline(Spline(
                record, degreeCode: 94, weightCode: 42, isClosed: (record.integer(74) ?? 0) != 0))
        default:
            return nil
        }
    }

    private func planePoint(_ record: DxfEntityRecord, _ code: Int) -> SIMD2<Double> {
        let point = record.point(code) ?? .zero
        return SIMD2(point.x, point.y)
    }

    /// Where an arc starts and how far it goes: up to a full turn, which it also is if both ends are
    /// the same. Negative if it goes clockwise.
    private func angles(
        _ record: DxfEntityRecord, isCounterClockwise: Bool
    ) -> (start: Double, sweep: Double) {
        // In degrees, in which whole turns are exact.
        let start = (record.real(50) ?? 0).truncatingRemainder(dividingBy: 360)
        let end = (record.real(51) ?? 0).truncatingRemainder(dividingBy: 360)
        var sweep = (end - start).truncatingRemainder(dividingBy: 360)
        if sweep < 0 { sweep += 360 }
        // The ends of a full circle may differ by a rounding error.
        if sweep < 1e-9 { sweep = 360 }
        // The angles of a clockwise edge are measured clockwise in the file.
        let sign: Double = isCounterClockwise ? 1 : -1
        return (sign * start / 180 * .pi, sign * sweep / 180 * .pi)
    }

    /// The parameter of the point seen from the center at `angle` from the major axis, in the same
    /// turn as the angle. Unlike an `ELLIPSE`, an edge has angles.
    private func ellipseParameter(_ angle: Double, ratio: Double) -> Double {
        guard ratio > 0 else { return angle }
        let parameter = atan2(sin(angle) / ratio, cos(angle))
        return parameter + ((angle - parameter) / (2 * .pi)).rounded() * 2 * .pi
    }
}
