import DrawingModel
import Foundation
import simd

/// What to draw for a hatch, in its plane.
struct HatchGeometry {
    /// Without repeating the first point. There may be more than the hatch has: one of its loops can
    /// hold several closed chains of edges.
    var fillLoops: [[SIMD2<Double>]]
    /// Indices into the concatenated `fillLoops`; empty for a pattern.
    var triangles: [UInt32]
    /// The solid fill takes too much work, so there are no triangles.
    var fillWasDropped: Bool
    var patternSegments: [(SIMD2<Double>, SIMD2<Double>)]
    /// `fillLoops` as polylines: the last point is the first one repeated.
    var boundary: [[SIMD2<Double>]]
    /// The pattern has too many segments or takes too much work, so there are no segments.
    var patternWasDropped: Bool
}

enum HatchRender {
    /// Files have up to a dozen or two.
    private static let maxFamilies = 64
    /// For all families together: points of the boundary looked at.
    private static let maxPatternWork = 10_000_000

    static func geometry(
        _ hatch: Hatch, _ f: Flattening, maxPatternSegments: Int, maxFillWork: Int = Triangulator.maxWork
    ) -> HatchGeometry {
        let loops = outlines(of: hatch, f).filter { Set($0).count > 2 }
        var result = HatchGeometry(
            fillLoops: loops, triangles: [], fillWasDropped: false, patternSegments: [],
            boundary: loops.map { $0 + $0.prefix(1) }, patternWasDropped: false)
        guard !hatch.isSolid else {
            let fill = Triangulator.triangulateChecked(loops, maxWork: maxFillWork)
            result.triangles = fill.indices
            result.fillWasDropped = !fill.isComplete
            return result
        }
        // Each family looks at all points, even if it draws nothing.
        let pointCount = loops.reduce(0) { $0 + $1.count }
        guard hatch.pattern.count <= maxFamilies, pointCount * hatch.pattern.count <= maxPatternWork else {
            result.patternWasDropped = true
            return result
        }
        for family in hatch.pattern {
            let limit = maxPatternSegments - result.patternSegments.count
            guard let segments = Self.segments(of: family, in: loops, limit: limit) else {
                result.patternSegments = []
                result.patternWasDropped = true
                break
            }
            result.patternSegments += segments
        }
        return result
    }

    // MARK: - Boundary

    /// Edges this close are joined; as a part of the size of the loop.
    private static let maxGap = 1e-6
    /// For all loops of a hatch: sorting `n` edges counts as `n * n`. Hostile files may have a
    /// million. When there is no more, the edges are taken as listed.
    private static let maxSortingWork = 200_000_000

    /// Neighboring points differ, the last one and the first one too. Edges that are not finite are
    /// left out; straight segments close the gaps.
    ///
    /// Files often list the edges in no order, some of them backwards. Then those that meet are
    /// joined, and each closed chain is an outline of its own.
    private static func outlines(of hatch: Hatch, _ f: Flattening) -> [[SIMD2<Double>]] {
        let f = limited(f, for: hatch)
        var workLeft = maxSortingWork
        var chains: [HatchChain] = []
        for loop in hatch.loops {
            chains += Self.chains(of: loop.edges.compactMap { HatchChain(points(of: $0, f)) }, &workLeft)
        }
        return closedTogether(chains, &workLeft).map { chain in
            var points: [SIMD2<Double>] = []
            for point in chain.points where point != points.last { points.append(point) }
            while points.count > 1, points.first == points.last { points.removeLast() }
            return points
        }
    }

    /// All curves together must not make more points than can be filled.
    private static func limited(_ f: Flattening, for hatch: Hatch) -> Flattening {
        var curveCount = 0, straightPointCount = 0
        for edge in hatch.loops.lazy.flatMap(\.edges) {
            let curves = Self.curveCount(of: edge)
            curveCount += curves
            switch edge {
            case .polyline(let polyline): straightPointCount += polyline.vertices.count - curves
            case .line: straightPointCount += 2
            case .arc, .ellipse, .spline: break
            }
        }
        // A curve has one more point than segments.
        let perCurve = max(Triangulator.maxPoints - straightPointCount, 0) / max(curveCount, 1) - 1
        var f = f
        f.maxSegments = min(f.maxSegments, max(perCurve, 1))
        return f
    }

    /// At least as many as `Flattening.maxSegments` applies to.
    private static func curveCount(of edge: HatchEdge) -> Int {
        switch edge {
        case .polyline(let polyline): polyline.vertices.count(where: { $0.bulge != 0 })
        case .spline(let spline): max(spline.controlPoints.count, spline.fitPoints.count, 1)
        case .arc, .ellipse: 1
        case .line: 0
        }
    }

    /// The edges as listed, for a hatch there is no time to fill: they are not sorted or joined.
    static func looseBoundary(_ hatch: Hatch, _ f: Flattening) -> [[SIMD2<Double>]] {
        let f = limited(f, for: hatch)
        return hatch.loops.flatMap { loop in loop.edges.map { points(of: $0, f) } }.filter { $0.count > 1 }
    }

    /// Whether there was enough work left to sort so many edges. If not, nothing more is sorted.
    private static func canSort(_ count: Int, _ workLeft: inout Int) -> Bool {
        let (work, isTooMuch) = count.multipliedReportingOverflow(by: count)
        guard !isTooMuch, work <= workLeft else {
            workLeft = 0
            return false
        }
        workLeft -= work
        return true
    }

    private static func chains(of edges: [HatchChain], _ workLeft: inout Int) -> [HatchChain] {
        guard var whole = edges.first, edges.count > 1 else { return edges }
        let reach = Self.reach(of: edges)
        let isInOrder = zip(edges, edges.dropFirst()).allSatisfy { simd_distance($0.end, $1.start) <= reach }
        guard !isInOrder, canSort(edges.count, &workLeft) else {
            for edge in edges.dropFirst() { whole.append(edge) }
            return [whole]
        }
        let (closed, open) = HatchChain.join(edges, reach: reach)
        return closed + HatchChain.bridge(open.map(\.whole))
    }

    /// Large letters come as several open loops that make one outline: each ends where another one
    /// starts. Straight segments across each of them would leave out what is between those. Loops
    /// that do not make a closed outline together stay as they are.
    private static func closedTogether(_ chains: [HatchChain], _ workLeft: inout Int) -> [HatchChain] {
        let reach = Self.reach(of: chains)
        let open = chains.filter { !$0.isClosed(reach: reach) }
        guard open.count > 1, canSort(open.count, &workLeft) else { return chains }
        let joined = HatchChain.join(open, reach: reach)
        guard !joined.closed.isEmpty else { return chains }
        return chains.filter { $0.isClosed(reach: reach) } + joined.closed + joined.open.flatMap(\.parts)
    }

    /// How far from each other ends may be to be joined.
    private static func reach(of chains: [HatchChain]) -> Double {
        guard var all = chains.first?.bounds else { return 0 }
        for chain in chains { all.formUnion(chain.bounds) }
        return maxGap * all.diagonal
    }

    /// In the direction of the edge. The angles of a clockwise one are measured counter-clockwise
    /// too: it goes from `start` down to `end`.
    private static func points(of edge: HatchEdge, _ f: Flattening) -> [SIMD2<Double>] {
        let points: [SIMD3<Double>]
        switch edge {
        case .polyline(var polyline):
            polyline.isClosed = true
            points = Curves.polyline(polyline, f)
        case .line(let start, let end):
            points = [SIMD3(start, 0), SIMD3(end, 0)].filter(\.isFinite)
        case .arc(let center, let radius, let start, let end, let isCounterClockwise):
            let (from, to) = isCounterClockwise ? (start, end) : (end, start)
            let arc = Curves.arc(center: SIMD3(center, 0), radius: radius, start: from, end: to, f)
            points = isCounterClockwise ? arc : arc.reversed()
        case .ellipse(let center, let majorAxis, let ratio, let start, let end, let isCounterClockwise):
            let (from, to) = isCounterClockwise ? (start, end) : (end, start)
            let arc = Curves.ellipse(
                center: SIMD3(center, 0), majorAxis: SIMD3(majorAxis, 0), ratio: ratio, start: from, end: to, f)
            points = isCounterClockwise ? arc : arc.reversed()
        case .spline(let spline):
            points = Curves.spline(spline, f)
        }
        return points.map { SIMD2($0.x, $0.y) }
    }

    // MARK: - Pattern

    /// Where a line of a family meets the boundary.
    private struct Crossing {
        /// Number of the line, a whole one. Lines far from the base do not fit `Int`.
        var line: Double
        /// Along the line, from the base point of the family.
        var position: Double
    }

    /// The parts of the lines inside the loops. Empty if the family makes no lines, nil if there are
    /// more parts than `limit`; that is known before they are made.
    private static func segments(
        of family: HatchPatternLine, in loops: [[SIMD2<Double>]], limit: Int
    ) -> [(SIMD2<Double>, SIMD2<Double>)]? {
        let along = SIMD2(cos(family.angle), sin(family.angle)), across = SIMD2(-along.y, along.x)
        let spacing = simd_dot(family.offset, across), shift = simd_dot(family.offset, along)
        guard spacing.isFinite, shift.isFinite, family.base.x.isFinite, family.base.y.isFinite,
            // Less is a rounded zero: the lines lie on each other.
            abs(spacing) > 1e-12 * abs(shift)
        else { return [] }

        // `line` is a whole number on the lines of the family.
        let placed = loops.map { loop in
            loop.map { point in
                let fromBase = point - family.base
                return Crossing(line: simd_dot(fromBase, across) / spacing, position: simd_dot(fromBase, along))
            }
        }
        var crossingCount = 0.0
        forEachEdge(of: placed) { a, b in
            crossingCount += abs(a.line.rounded(.up) - b.line.rounded(.up))
        }
        // Each two crossings make a segment. Written so that NaN is too many.
        guard crossingCount <= 2 * Double(max(limit, 0)) else { return nil }

        var crossings: [Crossing] = []
        crossings.reserveCapacity(Int(crossingCount))
        forEachEdge(of: placed) { a, b in
            // Of the two ends only the lower one counts: a line through a corner must not count twice.
            let first = min(a.line, b.line).rounded(.up), last = max(a.line, b.line).rounded(.up)
            for i in 0..<Int(last - first) {
                let line = first + Double(i)
                let part = min(max((line - a.line) / (b.line - a.line), 0), 1)
                crossings.append(Crossing(line: line, position: a.position + (b.position - a.position) * part))
            }
        }
        crossings.sort { $0.line != $1.line ? $0.line < $1.line : $0.position < $1.position }

        let pairs = stride(from: 0, to: crossings.count - 1, by: 2)
        let inside = pairs.compactMap { i -> (line: Double, start: Double, end: Double)? in
            let start = crossings[i], end = crossings[i + 1].position
            guard end > start.position, (end - start.position).isFinite else { return nil }
            return (start.line, start.position, end)
        }
        func point(_ line: Double, _ position: Double) -> SIMD2<Double> {
            family.base + along * position + across * (line * spacing)
        }
        guard let dashes = Dashes(family.dashes) else {
            return inside.map { (point($0.line, $0.start), point($0.line, $0.end)) }
        }

        let total = inside.reduce(0.0) { $0 + ($1.end - $1.start) }
        guard total / dashes.period * Double(dashes.drawn.count) <= Double(limit) else { return nil }
        var segments: [(SIMD2<Double>, SIMD2<Double>)] = []
        for (line, start, end) in inside {
            for dash in dashes.cut(from: start - line * shift, length: end - start) {
                segments.append((point(line, start + dash.lowerBound), point(line, start + dash.upperBound)))
            }
            if segments.count > limit { return nil }
        }
        return segments
    }

    private static func forEachEdge(of loops: [[Crossing]], _ body: (Crossing, Crossing) -> Void) {
        for loop in loops {
            guard var previous = loop.last else { continue }
            for next in loop {
                body(previous, next)
                previous = next
            }
        }
    }
}

/// Edges of a hatch joined at their ends, as points.
private struct HatchChain {
    private(set) var points: [SIMD2<Double>]
    private(set) var start: SIMD2<Double>
    private(set) var end: SIMD2<Double>
    private(set) var bounds: Bounds

    struct Bounds {
        var low: SIMD2<Double>
        var high: SIMD2<Double>

        var diagonal: Double { simd_distance(low, high) }

        mutating func formUnion(_ other: Bounds) {
            low = simd_min(low, other.low)
            high = simd_max(high, other.high)
        }
    }

    /// nil if there are less than two points.
    init?(_ points: [SIMD2<Double>]) {
        guard points.count > 1, let start = points.first, let end = points.last else { return nil }
        self.points = points
        self.start = start
        self.end = end
        bounds = Bounds(low: start, high: start)
        for point in points { bounds.formUnion(Bounds(low: point, high: point)) }
    }

    mutating func append(_ next: HatchChain) {
        points += next.points
        end = next.end
        bounds.formUnion(next.bounds)
    }

    private mutating func reverse() {
        points.reverse()
        swap(&start, &end)
    }

    /// A chain not larger than `reach` is just short.
    func isClosed(reach: Double) -> Bool {
        simd_distance(start, end) <= reach && bounds.diagonal > reach
    }

    /// Edges that do not make a closed chain.
    struct Open {
        var whole: HatchChain
        /// As they were before.
        var parts: [HatchChain]
    }

    /// Joins edges whose ends are not farther than `reach` from each other.
    static func join(_ edges: [HatchChain], reach: Double) -> (closed: [HatchChain], open: [Open]) {
        var closed = edges.filter { $0.isClosed(reach: reach) }
        var open: [Open] = []
        var rest = edges.filter { !$0.isClosed(reach: reach) }
        while !rest.isEmpty {
            var chain = rest.removeFirst()
            var parts = [chain]
            var next = 0
            var isReversed = false
            while !chain.isClosed(reach: reach) {
                if let nearest = Self.nearest(to: chain.end, in: rest, from: next), nearest.distance <= reach {
                    parts.append(rest[nearest.index])
                    chain.take(nearest, from: &rest)
                    next = nearest.index
                } else if !isReversed {
                    // Nothing more at this end, so it goes on from the other one.
                    chain.reverse()
                    isReversed = true
                } else {
                    break
                }
            }
            if chain.isClosed(reach: reach) {
                closed.append(chain)
            } else {
                open.append(Open(whole: chain, parts: parts))
            }
        }
        return (closed, open)
    }

    /// Joins chains with gaps between them. A chain goes on to the nearest one, unless its own start
    /// is nearer: then a straight segment closes it.
    static func bridge(_ chains: [HatchChain]) -> [HatchChain] {
        var result: [HatchChain] = []
        var rest = chains
        while !rest.isEmpty {
            var chain = rest.removeFirst()
            while let nearest = Self.nearest(to: chain.end, in: rest, from: 0) {
                // A single straight segment has nothing to close.
                if chain.points.count > 2, simd_distance(chain.end, chain.start) < nearest.distance { break }
                chain.take(nearest, from: &rest)
            }
            result.append(chain)
        }
        return result
    }

    private struct Neighbor {
        var index: Int
        /// The end of the chain is nearer than its start.
        var isBackwards: Bool
        var distance: Double
    }

    private mutating func take(_ neighbor: Neighbor, from chains: inout [HatchChain]) {
        var next = chains.remove(at: neighbor.index)
        if neighbor.isBackwards { next.reverse() }
        append(next)
    }

    /// Of equally near ones the first, counted from `first` on and around.
    private static func nearest(
        to point: SIMD2<Double>, in chains: [HatchChain], from first: Int
    ) -> Neighbor? {
        var best: Neighbor?
        for i in chains.indices {
            let index = (first + i) % chains.count
            let toStart = simd_distance(point, chains[index].start), toEnd = simd_distance(point, chains[index].end)
            let distance = min(toStart, toEnd)
            if distance < best?.distance ?? .infinity {
                best = Neighbor(index: index, isBackwards: toEnd < toStart, distance: distance)
                if distance == 0 { break }
            }
        }
        return best
    }
}

/// The dashes of a line, repeated without end.
private struct Dashes {
    /// Files have up to 6.
    private static let maxCount = 64
    /// A dot has to have a length to be seen; as a part of the period.
    private static let dotLength = 0.01

    let period: Double
    /// Within the first period.
    let drawn: [ClosedRange<Double>]

    /// nil for a continuous line.
    init?(_ pattern: [Double]) {
        let period = pattern.reduce(0) { $0 + abs($1) }
        guard pattern.count <= Self.maxCount, period > 0, period.isFinite else { return nil }
        var drawn: [ClosedRange<Double>] = []
        var position = 0.0
        for length in pattern {
            if length >= 0 { drawn.append(position...position + (length > 0 ? length : period * Self.dotLength)) }
            position += abs(length)
        }
        self.period = period
        self.drawn = drawn
    }

    /// The dashes on a piece of a line, measured from its start. `from` is the place of the start on
    /// the endless line.
    func cut(from: Double, length: Double) -> [ClosedRange<Double>] {
        guard !drawn.isEmpty, from.isFinite else { return [] }
        let phase = from.truncatingRemainder(dividingBy: period)
        var origin = phase < 0 ? -phase - period : -phase
        var result: [ClosedRange<Double>] = []
        while origin < length {
            for dash in drawn {
                let start = max(origin + dash.lowerBound, 0), end = min(origin + dash.upperBound, length)
                // Rounding must not leave a bit of a dash at the ends.
                if end - start > 1e-9 * period { result.append(start...end) }
            }
            origin += period
        }
        return result
    }
}
