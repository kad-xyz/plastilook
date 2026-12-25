import DrawingModel
import Foundation
import simd

/// How finely curves are divided into straight segments.
struct Flattening {
    /// The largest distance from the curve to its segments, in drawing units. With zero every curve
    /// gets as many segments as allowed.
    var tolerance: Double
    /// For a full turn of an arc or an ellipse.
    var minSegments = 8
    /// For a curve: an arc, an ellipse, a bulge of a polyline or a span of a spline. Stronger than
    /// the other two.
    var maxSegments = 256
}

/// Curves as points joined by straight segments. Neighboring points always differ. The result is
/// empty if the input is not finite or makes no curve.
enum Curves {
    /// Limit for all bulges of a polyline or all spans of a spline together. Beyond it each still
    /// gets one segment.
    static let maxPoints = 100_000

    private static let fullTurn = 2 * Double.pi

    // MARK: - Arcs

    /// Counter-clockwise, never more than a full turn. Equal angles give nothing, but those a whole
    /// number of turns apart give a circle.
    static func arc(
        center: SIMD3<Double>, radius: Double, start: Double, end: Double, _ f: Flattening
    ) -> [SIMD3<Double>] {
        guard radius > 0 else { return [] }
        return arc(center, SIMD3(radius, 0, 0), SIMD3(0, radius, 0), start, end, f)
    }

    /// Counter-clockwise as seen from the end of `normal`. The angles are parameters of the ellipse
    /// and are treated like those of an arc.
    static func ellipse(
        center: SIMD3<Double>, majorAxis: SIMD3<Double>, ratio: Double, start: Double, end: Double,
        normal: SIMD3<Double> = SIMD3(0, 0, 1), _ f: Flattening
    ) -> [SIMD3<Double>] {
        let minorAxis = simd_cross(Coordinates.axis(normal), majorAxis) * ratio
        guard simd_length(minorAxis) > 0 else { return [] }
        return arc(center, majorAxis, minorAxis, start, end, f)
    }

    /// `x` and `y` go from the center to the points at 0 and 90 degrees.
    private static func arc(
        _ center: SIMD3<Double>, _ x: SIMD3<Double>, _ y: SIMD3<Double>, _ start: Double, _ end: Double,
        _ f: Flattening
    ) -> [SIMD3<Double>] {
        let radius = max(simd_length(x), simd_length(y))
        guard radius.isFinite, let sweep = Self.sweep(from: start, to: end) else { return [] }
        let first = start.truncatingRemainder(dividingBy: fullTurn)
        let count = segmentCount(radius: radius, sweep: sweep, f)
        var points = (0...count).map { i in
            let angle = first + sweep * Double(i) / Double(count)
            let cosine = cos(angle), sine = sin(angle)
            return center + x * cosine + y * sine
        }
        if sweep == fullTurn { points[count] = points[0] }
        return checked(points)
    }

    /// Above 0, up to a full turn; nil if there is none.
    private static func sweep(from start: Double, to end: Double) -> Double? {
        let difference = end - start
        guard difference.isFinite else { return nil }
        var sweep = difference.truncatingRemainder(dividingBy: fullTurn)
        if sweep < 0 { sweep += fullTurn }
        // A full turn rounded up in the file must not become a tiny arc.
        let rounding = 1e-8
        if abs(difference) > .pi, min(sweep, fullTurn - sweep) < rounding { return fullTurn }
        return sweep > 0 ? sweep : nil
    }

    private static func segmentCount(radius: Double, sweep: Double, _ f: Flattening) -> Int {
        // The middle of a chord is `radius * (1 - cos(step / 2))` away from the arc. Written with
        // the sine of a quarter of the step, which keeps its precision for small ones.
        let relative = f.tolerance > 0 ? min(f.tolerance / radius, 1) : 0
        let step = 4 * asin((relative / 2).squareRoot())
        let least = Double(f.minSegments) * sweep / fullTurn
        // Infinite if the step is zero.
        let count = max(sweep / step, least, 1).rounded(.up)
        return Int(min(count, Double(max(f.maxSegments, 1))))
    }

    // MARK: - Polylines

    /// Bulges become arcs; a closed polyline repeats its first point at the end. In the coordinate
    /// system of the polyline.
    static func polyline(_ p: Polyline, _ f: Flattening) -> [SIMD3<Double>] {
        guard isFinite(p) else { return [] }
        if p.isSpatial {
            let points = p.vertices.map(\.position)
            return checked(p.isClosed ? points + points.prefix(1) : points)
        }
        let f = limited(f, curves: p.vertices.count(where: { $0.bulge != 0 }))
        var points: [SIMD3<Double>] = []
        for (vertex, next) in segments(of: p) {
            let stations = Self.stations(from: vertex, to: next, width: 0, f)
            // The first one is the end of the previous segment.
            for station in points.isEmpty ? stations[...] : stations.dropFirst() {
                points.append(SIMD3(station.position, p.elevation))
            }
        }
        return checked(points)
    }

    /// The area of a flat polyline with width, in its coordinate system, as several loops that do
    /// not repeat their first corner. The even-odd rule fills each of them without holes; only the
    /// chords of an arc with a radius below half of the width cross themselves, at its center.
    ///
    /// First comes a loop of four corners for each segment, or three where the width is zero at one
    /// end; a bulge gives one for each of its chords. Then a loop for each corner of the polyline
    /// that fills the gap on its outer side: up to the mitre, or a triangle if that is too long.
    /// Loops overlap only at corners with a segment too short to be cut on the inner side.
    static func outline(ofWide p: Polyline, _ f: Flattening) -> [[SIMD3<Double>]] {
        var quads: [[SIMD3<Double>]] = [], fillings: [[SIMD3<Double>]] = []
        eachLoop(ofWide: p, f) { loop, isFilling in
            if isFilling { fillings.append(loop) } else { quads.append(loop) }
        }
        return quads + fillings
    }

    /// The loops of `outline` one by one, in the order they are found: with all of them at once a
    /// long polyline takes far more memory than what is drawn of it. `body` also learns whether the
    /// loop fills the gap at a corner.
    static func eachLoop(
        ofWide p: Polyline, _ f: Flattening, _ body: ([SIMD3<Double>], _ isFilling: Bool) throws -> Void
    ) rethrows {
        guard !p.isSpatial, isFinite(p) else { return }
        let f = limited(f, curves: p.vertices.count(where: { $0.bulge != 0 }))

        func pass(_ corners: [SIMD2<Double>], isFilling: Bool) throws {
            var loop = checked(corners.map { SIMD3($0, p.elevation) })
            if loop.count > 3, loop.first == loop.last { loop.removeLast() }
            if loop.count > 2 { try body(loop, isFilling) }
        }
        func pass(_ piece: WidePiece?) throws {
            for quad in piece?.quads ?? [] { try pass(quad.corners, isFilling: false) }
        }
        /// The corner between two pieces. It is found from the uncut ones, so that the order of the
        /// corners does not matter.
        func join(_ piece: CutPiece, _ next: CutPiece) throws -> Joint? {
            guard let a = piece.whole, let b = next.whole, let joint = joint(of: a, with: b) else { return nil }
            try pass(joint.filling, isFilling: true)
            return joint
        }

        /// The first piece of a closed polyline waits for the last one.
        var first: CutPiece?
        var last: CutPiece?
        for (vertex, next) in segments(of: p) {
            guard var current = widePiece(from: vertex, to: next, constantWidth: p.constantWidth, f)
            else { continue }
            if var before = last {
                if let joint = try join(before, current) {
                    before.cutEnd(at: joint)
                    current.cutStart(at: joint)
                }
                if p.isClosed, first == nil { first = before } else { try pass(before.cut) }
            }
            last = current
        }
        guard var last else { return }
        if p.isClosed {
            // A single piece is its own neighbor.
            if let joint = try join(last, first ?? last) {
                last.cutEnd(at: joint)
                if first == nil { last.cutStart(at: joint) } else { first?.cutStart(at: joint) }
            }
            try pass(first?.cut)
        }
        try pass(last.cut)
    }

    /// nil if the segment has no length: its neighbors meet each other. There are no joints with one
    /// that has no width.
    private static func widePiece(
        from vertex: PolylineVertex, to next: PolylineVertex, constantWidth: Double, _ f: Flattening
    ) -> CutPiece? {
        let hasOwnWidth = vertex.startWidth != 0 || vertex.endWidth != 0
        let startWidth = max(hasOwnWidth ? vertex.startWidth : constantWidth, 0)
        let endWidth = max(hasOwnWidth ? vertex.endWidth : constantWidth, 0)
        let width = max(startWidth, endWidth)
        let stations = Self.stations(from: vertex, to: next, width: width, f)
        guard let first = stations.first, let last = stations.last else { return nil }
        guard width > 0 else { return CutPiece(whole: nil, cut: nil) }
        let sides = stations.enumerated().map { i, station in
            let part = Double(i) / Double(stations.count - 1)
            let toSide = station.left * ((startWidth * (1 - part) + endWidth * part) / 2)
            return (right: station.position - toSide, left: station.position + toSide)
        }
        let quads = zip(sides, sides.dropFirst()).map { a, b in
            Quad(startRight: a.right, endRight: b.right, endLeft: b.left, startLeft: a.left)
        }
        let piece = WidePiece(
            quads: quads, start: first, end: last, startHalfWidth: startWidth / 2, endHalfWidth: endWidth / 2)
        return CutPiece(whole: piece, cut: piece)
    }

    /// A segment of a polyline with width, or a chord of its arc.
    private struct Quad {
        var startRight, endRight, endLeft, startLeft: SIMD2<Double>

        var corners: [SIMD2<Double>] { [startRight, endRight, endLeft, startLeft] }
    }

    /// A whole segment of a polyline with width. It has at least one quad.
    private struct WidePiece {
        var quads: [Quad]
        var start, end: Station
        var startHalfWidth, endHalfWidth: Double

        mutating func cutStart(to point: SIMD2<Double>, isLeft: Bool) {
            if isLeft { quads[0].startLeft = point } else { quads[0].startRight = point }
        }

        mutating func cutEnd(to point: SIMD2<Double>, isLeft: Bool) {
            let last = quads.count - 1
            if isLeft { quads[last].endLeft = point } else { quads[last].endRight = point }
        }
    }

    /// A segment before and after its ends are cut at the inner side of the corners. Both are nil if
    /// it has no width.
    private struct CutPiece {
        var whole: WidePiece?
        var cut: WidePiece?

        mutating func cutStart(at joint: Joint) {
            if let inner = joint.inner { cut?.cutStart(to: inner, isLeft: joint.isLeftTurn) }
        }

        mutating func cutEnd(at joint: Joint) {
            if let inner = joint.inner { cut?.cutEnd(to: inner, isLeft: joint.isLeftTurn) }
        }
    }

    private struct Joint {
        var isLeftTurn: Bool
        /// Where the inner edges meet; nil if they are too short to be cut there.
        var inner: SIMD2<Double>?
        var filling: [SIMD2<Double>]
    }

    /// nil if there is no gap to fill.
    private static func joint(of piece: WidePiece, with next: WidePiece) -> Joint? {
        guard let last = piece.quads.last, let first = next.quads.first,
            piece.endHalfWidth > 0, next.startHalfWidth > 0
        else { return nil }
        // The sine of the turn. Smooth joints come rounded from the file; their gaps are not seen.
        let turn = cross(piece.end.left, next.start.left)
        guard abs(turn) > 1e-4 else { return nil }

        let right = (last.startRight, last.endRight, first.startRight, first.endRight)
        let left = (last.startLeft, last.endLeft, first.startLeft, first.endLeft)
        let isLeftTurn = turn > 0
        let (outer, inner) = isLeftTurn ? (right, left) : (left, right)

        // Half of an edge is left for the joint at its other end.
        var innerPoint: SIMD2<Double>?
        if let (before, after) = meeting(of: inner), (-0.5...0).contains(before), (0...0.5).contains(after) {
            innerPoint = inner.1 + (inner.1 - inner.0) * before
        }
        let vertex = piece.end.position
        var filling = [innerPoint ?? vertex, outer.1]
        // Edges of different widths may also meet behind the corner: there is no mitre then.
        if let (before, after) = meeting(of: outer), before >= 0, after <= 0 {
            let mitre = outer.1 + (outer.1 - outer.0) * before
            let longest = 4 * max(piece.endHalfWidth, next.startHalfWidth)
            if simd_distance(mitre, vertex) <= longest { filling.append(mitre) }
        }
        filling.append(outer.2)
        return Joint(isLeftTurn: isLeftTurn, inner: innerPoint, filling: filling)
    }

    /// Where the lines through two edges meet: how far past the end of the first one and past
    /// the start of the second one, in lengths of the edge. nil if they are parallel.
    private static func meeting(
        of edges: (SIMD2<Double>, SIMD2<Double>, SIMD2<Double>, SIMD2<Double>)
    ) -> (before: Double, after: Double)? {
        let first = edges.1 - edges.0, second = edges.3 - edges.2, gap = edges.2 - edges.1
        let area = cross(first, second)
        guard area != 0, area.isFinite else { return nil }
        return (cross(gap, second) / area, cross(gap, first) / area)
    }

    private static func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        a.x * b.y - a.y * b.x
    }

    /// A point of a segment of a polyline, with the unit vector to the left of the way.
    private struct Station {
        var position: SIMD2<Double>
        var left: SIMD2<Double>
    }

    /// At least two, or none if the ends are the same point.
    private static func stations(
        from vertex: PolylineVertex, to next: PolylineVertex, width: Double, _ f: Flattening
    ) -> [Station] {
        let start = SIMD2(vertex.position.x, vertex.position.y)
        let end = SIMD2(next.position.x, next.position.y)
        let length = simd_distance(start, end)
        guard length > 0 else { return [] }
        let along = (end - start) / length
        let left = SIMD2(-along.y, along.x)
        guard vertex.bulge != 0 else {
            return [Station(position: start, left: left), Station(position: end, left: left)]
        }

        // Without the center, which is very far if the arc is almost straight. The chord to a point
        // of the arc is turned from the whole chord by half of the angle that is left to the end.
        let sweep = 4 * atan(vertex.bulge)
        let sine = sin(sweep / 2)
        let radius = length / 2 / abs(sine)
        let count = segmentCount(radius: radius + width / 2, sweep: abs(sweep), f)
        var stations = (0...count).map { i in
            let angle = sweep * Double(i) / Double(count)
            let chord = length * (sin(angle / 2) / sine)
            return Station(
                position: start + rotate(along, by: (angle - sweep) / 2) * chord,
                left: rotate(left, by: angle - sweep / 2))
        }
        stations[count].position = end
        return stations
    }

    private static func segments(of p: Polyline) -> some Sequence<(PolylineVertex, PolylineVertex)> {
        let vertices = p.vertices, count = vertices.count
        return (0..<(count < 2 ? 0 : p.isClosed ? count : count - 1)).lazy.map {
            (vertices[$0], vertices[($0 + 1) % count])
        }
    }

    private static func isFinite(_ p: Polyline) -> Bool {
        p.elevation.isFinite && p.constantWidth.isFinite
            && p.vertices.allSatisfy {
                $0.position.isFinite && $0.bulge.isFinite && $0.startWidth.isFinite && $0.endWidth.isFinite
            }
    }

    private static func rotate(_ v: SIMD2<Double>, by angle: Double) -> SIMD2<Double> {
        let cosine = cos(angle), sine = sin(angle)
        return SIMD2(v.x * cosine - v.y * sine, v.x * sine + v.y * cosine)
    }

    // MARK: - Splines

    /// The curve of the control points, or one through the fit points if there are none.
    static func spline(_ s: Spline, _ f: Flattening) -> [SIMD3<Double>] {
        guard s.controlPoints.isEmpty else {
            guard let curve = Nurbs(s) else { return [] }
            return flatten(spans: curve.spans.count, isStraight: s.degree == 1, f) { span, t in
                curve.point(span: curve.spans[span], at: t)
            }
        }
        var points = checked(s.fitPoints)
        if s.isClosed, points.count > 2, points.first == points.last { points.removeLast() }
        guard let curve = FitCurve(through: points, isClosed: s.isClosed) else { return points }
        return flatten(spans: curve.spanCount, isStraight: false, f, curve.point(span:at:))
    }

    /// `point` takes the number of a span and a parameter from 0 to 1. Each span starts where the
    /// one before ends.
    private static func flatten(
        spans: Int, isStraight: Bool, _ f: Flattening, _ point: (Int, Double) -> SIMD3<Double>
    ) -> [SIMD3<Double>] {
        let limit = max(limited(f, curves: spans).maxSegments, 1)
        let tolerance = f.tolerance > 0 ? f.tolerance : 0
        // With less the middles below could miss a bend: an S has its middle on the chord.
        let coarsest = isStraight ? 1 : min(4, limit)
        var result = [point(0, 0)]
        for span in 0..<spans {
            var points = (0...coarsest).map { point(span, Double($0) / Double(coarsest)) }
            while !isStraight, 2 * (points.count - 1) <= limit {
                let count = points.count - 1
                let middles = (0..<count).map { point(span, (Double($0) + 0.5) / Double(count)) }
                let isFine = middles.indices.allSatisfy {
                    distance(from: middles[$0], to: points[$0], points[$0 + 1]) <= tolerance
                }
                if isFine { break }
                var finer = [points[0]]
                finer.reserveCapacity(2 * count + 1)
                for i in middles.indices {
                    finer.append(middles[i])
                    finer.append(points[i + 1])
                }
                points = finer
            }
            result += points.dropFirst()
        }
        return checked(result)
    }

    /// The distance to the segment between two points.
    private static func distance(
        from point: SIMD3<Double>, to a: SIMD3<Double>, _ b: SIMD3<Double>
    ) -> Double {
        let along = b - a, square = simd_length_squared(along)
        let part = square > 0 ? min(max(simd_dot(point - a, along) / square, 0), 1) : 0
        return simd_distance(point, a + along * part)
    }

    // MARK: - Common

    /// Shares `maxPoints` between the curves of one entity.
    private static func limited(_ f: Flattening, curves: Int) -> Flattening {
        var f = f
        f.maxSegments = min(f.maxSegments, max(maxPoints / max(curves, 1), 1))
        return f
    }

    /// Without points that repeat the one before; empty if there is a point that is not finite or
    /// less than two are left.
    private static func checked(_ points: [SIMD3<Double>]) -> [SIMD3<Double>] {
        var result: [SIMD3<Double>] = []
        result.reserveCapacity(points.count)
        for point in points {
            guard point.isFinite else { return [] }
            if point != result.last { result.append(point) }
        }
        return result.count > 1 ? result : []
    }
}
