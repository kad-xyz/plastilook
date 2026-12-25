import simd

enum Triangulator {
    /// Even-odd fill of closed loops in a plane. Returns indices into the concatenated loops, three
    /// for each triangle, counter-clockwise.
    ///
    /// Loops with fewer than 3 points, zero area or NaN are ignored, but their points still count in
    /// the indices. Loops may touch each other and themselves. If they cross, the area is only
    /// approximate: there are no points at the crossings to use. Then islands smaller than about
    /// 1/16 000 of the whole may be lost too.
    ///
    /// Empty if there is too much work; `triangulateChecked` tells that from nothing to fill.
    static func triangulate(_ loops: [[SIMD2<Double>]]) -> [UInt32] {
        triangulateChecked(loops).indices
    }

    /// The same, and whether all is filled. If not, there are no indices at all: a part of a fill
    /// looks worse than none.
    static func triangulateChecked(
        _ loops: [[SIMD2<Double>]], maxWork: Int = Triangulator.maxWork
    ) -> (indices: [UInt32], isComplete: Bool) {
        guard loops.reduce(0, { $0 + $1.count }) <= maxPoints else { return ([], false) }
        guard let fine = Sweep.run(loops, precision: 0x1p-42, maxWork: maxWork) else { return ([], true) }
        if fine.isUnfinished { return ([], false) }
        if fine.disorder == 0 { return (fine.triangles, true) }
        // Mostly these loops only touch, but rounding or the flattening of curves has moved the
        // points over the line. Not visible if points this close are taken for the same.
        guard let coarse = Sweep.run(loops, precision: 0x1p-14, maxWork: maxWork - fine.work),
            !coarse.isUnfinished, coarse.disorder < fine.disorder
        else { return (fine.triangles, true) }
        return (coarse.triangles, true)
    }

    /// For hostile input, which must not take more than a second or two. The unit is the time to shift
    /// an edge in an array. Drawings stay far below: 10 000 points with all edges side by side need
    /// 100 million.
    static let maxWork = 6_000_000_000
    /// For hostile input too: the memory grows with the number of points. Together with
    /// `Sweep.maxNodes` it keeps the memory for a fill at about 256 MB.
    static let maxPoints = 1_000_000
}

/// Goes over the points from left to right and keeps the edges that cross the current vertical,
/// from the lowest up. Every second gap between them is inside. Each such gap has a front: the
/// border of what is already filled there.
///
/// Takes O(n log n) steps, and shifts up to n edges in an array for each point.
private struct Sweep {
    /// The numbers are those of `points`; the first one is to the left.
    private struct Edge {
        var from: Int
        var to: Int
    }

    /// A point is on an edge if it is not farther than this. Rounding to the grid moves each of them
    /// by up to 0.7.
    private static let reach = 2.0
    /// The work for an edge that meets the current point, compared to one that is only shifted: it is
    /// measured, sorted, and gets new nodes in the fronts.
    private static let edgeWork = 500
    /// Nodes are not used again. A drawing needs a few for each point, but many edges side by side
    /// can all get new ones at every point.
    private static let maxNodes = 3_000_000

    /// Different ones, from left to right, those on a vertical from the lowest up. Whole numbers:
    /// steps of the grid.
    private let points: [SIMD2<Double>]
    /// The other ends of the edges that go right from each point.
    private var rightEnds: [[Int]]
    /// How many of `edges` end at each point.
    private var endingCount: [Int]

    /// Always an even number.
    private var edges: [Edge] = []
    /// The front between edges `2 * i` and `2 * i + 1`.
    private var frontOfGap: [Front] = []
    private var fronts: Fronts
    /// How many edges were in the wrong place. Zero if no edges cross.
    private var disorder = 0
    /// So far.
    private var work = 0
    private let maxWork: Int
    private var isOverworked: Bool { work > maxWork || fronts.nodeCount > Self.maxNodes }

    struct Output {
        var triangles: [UInt32]
        var disorder: Int
        var work: Int
        var isUnfinished: Bool
    }

    /// `precision` is a step of the grid as a part of the size of the loops. nil if there is nothing
    /// to fill.
    static func run(_ loops: [[SIMD2<Double>]], precision: Double, maxWork: Int) -> Output? {
        guard var sweep = Sweep(loops, precision: precision, maxWork: maxWork) else { return nil }
        for point in sweep.points.indices {
            sweep.work += sweep.edges.count
            if sweep.isOverworked { break }
            sweep.pass(point)
        }
        return Output(
            triangles: sweep.fronts.triangles, disorder: sweep.disorder, work: sweep.work,
            isUnfinished: sweep.isOverworked)
    }

    private init?(_ loops: [[SIMD2<Double>]], precision: Double, maxWork: Int) {
        var ranges: [Range<Int>] = []
        var corners: [SIMD2<Double>] = []
        var sources: [UInt32] = []
        var source = 0
        var low = SIMD2(repeating: Double.infinity), high = -low
        for loop in loops {
            defer { source += loop.count }
            guard loop.count > 2, loop.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { continue }
            ranges.append(corners.count..<corners.count + loop.count)
            corners += loop
            sources += (source..<source + loop.count).map { UInt32($0) }
            for corner in loop {
                low = simd_min(low, corner)
                high = simd_max(high, corner)
            }
        }
        guard !ranges.isEmpty else { return nil }
        let size = simd_reduce_max(high - low)
        // Far from zero the numbers of a file are less precise.
        let largest = simd_reduce_max(simd_max(simd_abs(low), simd_abs(high)))
        let step = max(size * precision, largest * 0x1p-49)
        guard size.isFinite, step > 0 else { return nil }

        let snapped = corners.map { (($0 - low) / step).rounded(.toNearestOrAwayFromZero) }
        let order = snapped.indices.sorted {
            let a = snapped[$0], b = snapped[$1]
            return a.x != b.x ? a.x < b.x : a.y < b.y
        }
        var points: [SIMD2<Double>] = []
        var pointSources: [UInt32] = []
        var pointOfCorner = [Int](repeating: 0, count: snapped.count)
        for corner in order {
            if points.last != snapped[corner] {
                points.append(snapped[corner])
                pointSources.append(sources[corner])
            }
            pointOfCorner[corner] = points.count - 1
        }

        rightEnds = Array(repeating: [], count: points.count)
        for range in ranges {
            var previous = pointOfCorner[range.upperBound - 1]
            for corner in range {
                let point = pointOfCorner[corner]
                if point != previous { rightEnds[min(point, previous)].append(max(point, previous)) }
                previous = point
            }
        }
        endingCount = Array(repeating: 0, count: points.count)
        fronts = Fronts(points: points, sources: pointSources)
        self.points = points
        self.maxWork = maxWork
    }

    // MARK: - Edges

    private mutating func pass(_ point: Int) {
        let here = edgesThrough(point)
        work += Self.edgeWork * (here.count + rightEnds[point].count)
        // Then `here` may lack some of the edges.
        if isOverworked { return }
        let ends = endsToRight(of: point, through: here)
        // An edge that both ends and goes on does not change which gaps are inside, so
        // `here.count` and `ends.count` are both even or both odd.
        guard !here.isEmpty || !ends.isEmpty else { return }

        let isInsideBelow = here.lowerBound % 2 == 1
        let gaps = here.lowerBound / 2..<(here.upperBound + 1) / 2
        var newFronts: [Front] = []

        if here.isEmpty, isInsideBelow {
            var (below, above) = fronts.split(frontOfGap[gaps.lowerBound])
            fronts.addAbove(point, to: &below)
            fronts.addBelow(point, to: &above)
            newFronts = [below] + startFronts(at: point, count: ends.count / 2 - 1) + [above]
        } else {
            var below: Front?, above: Front?
            for gap in gaps {
                var front = frontOfGap[gap]
                // The gap at the end of the range has only one of its edges in it.
                let isBelow = 2 * gap < here.lowerBound, isAbove = 2 * gap + 1 >= here.upperBound
                if !isAbove { fronts.addAbove(point, to: &front) }
                if !isBelow { fronts.addBelow(point, to: &front) }
                if isBelow { below = front } else if isAbove { above = front }
            }
            if ends.isEmpty, let low = below, let high = above {
                newFronts = [fronts.join(low, high)]
            } else {
                let count = (ends.count - (isInsideBelow ? 1 : 0)) / 2
                if let below { newFronts.append(below) }
                newFronts += startFronts(at: point, count: count)
                if let above { newFronts.append(above) }
            }
        }

        frontOfGap.replaceSubrange(gaps, with: newFronts)
        edges.replaceSubrange(here, with: ends.map { Edge(from: point, to: $0) })
        for end in ends { endingCount[end] += 1 }
    }

    private mutating func startFronts(at point: Int, count: Int) -> [Front] {
        (0..<max(count, 0)).map { _ in fronts.start(at: point) }
    }

    /// The place of the point in `edges`: those it is on. Contains all that end there.
    private mutating func edgesThrough(_ point: Int) -> Range<Int> {
        var low = 0, high = edges.count
        while low < high {
            let middle = (low + high) / 2
            if side(of: point, from: edges[middle].from, to: edges[middle].to) > 0 {
                low = middle + 1
            } else {
                high = middle
            }
        }
        while high < edges.count, side(of: point, from: edges[high].from, to: edges[high].to) == 0 { high += 1 }

        // If edges cross, some of those that end here may be elsewhere.
        var missing = endingCount[point] - edges[low..<high].count(where: { $0.to == point })
        guard missing > 0 else { return low..<high }
        disorder += missing
        // Looks through all edges once and shifts up to all of them for each one that is moved.
        work += edges.count
        var i = 0
        while missing > 0, i < low, !isOverworked {
            if edges[i].to == point {
                let edge = edges.remove(at: i)
                edges.insert(edge, at: low - 1)
                work += edges.count
                low -= 1
                missing -= 1
            } else {
                i += 1
            }
        }
        i = high
        while missing > 0, i < edges.count, !isOverworked {
            if edges[i].to == point {
                let edge = edges.remove(at: i)
                edges.insert(edge, at: high)
                work += edges.count
                high += 1
                missing -= 1
            }
            i += 1
        }
        return low..<high
    }

    /// The right ends of the edges that start at the point, from the lowest up. The edges in
    /// `range` that go on are cut in two there. Where edges lie on each other, each two vanish.
    private mutating func endsToRight(of point: Int, through range: Range<Int>) -> [Int] {
        var ends = rightEnds[point]
        rightEnds[point] = []
        for edge in edges[range] where edge.to != point {
            endingCount[edge.to] -= 1
            ends.append(edge.to)
        }
        ends.sort { Self.turn(points[point], points[$0], points[$1]) > 0 }

        var result: [Int] = []
        for end in ends {
            guard let last = result.last else {
                result.append(end)
                continue
            }
            let near = min(last, end), far = max(last, end)
            if near == far {
                result.removeLast()
            } else if side(of: near, from: point, to: far) == 0 {
                result.removeLast()
                rightEnds[near].append(far)
            } else {
                result.append(end)
            }
        }
        return result
    }

    /// 1 if the point is above the edge, -1 if it is below, 0 if it is on it.
    private func side(of point: Int, from: Int, to: Int) -> Int {
        let turn = Self.turn(points[from], points[to], points[point])
        let limit = Self.reach * simd_distance(points[from], points[to])
        return turn > limit ? 1 : turn < -limit ? -1 : 0
    }

    /// Twice the area of the triangle, positive if it goes counter-clockwise.
    fileprivate static func turn(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Double {
        (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
    }
}

/// A line of nodes from the lower edge of a gap up to the upper one. What is to the left of it is
/// filled. `latest` is the rightmost node: from there both parts of the line go left and bend so
/// that no triangle fits between neighbors.
private struct Front {
    var low: Int
    var high: Int
    var latest: Int
}

/// Fills the gaps: a new point is joined with all nodes of the front it sees.
private struct Fronts {
    /// There may be millions, so the numbers are small ones.
    private struct Node {
        let point: Int32
        /// Negative if there is none.
        private var belowOrNone: Int32 = -1
        private var aboveOrNone: Int32 = -1

        init(point: Int) { self.point = Int32(point) }

        var below: Int? {
            get { belowOrNone < 0 ? nil : Int(belowOrNone) }
            set { belowOrNone = newValue.map { Int32($0) } ?? -1 }
        }
        var above: Int? {
            get { aboveOrNone < 0 ? nil : Int(aboveOrNone) }
            set { aboveOrNone = newValue.map { Int32($0) } ?? -1 }
        }
    }

    private let points: [SIMD2<Double>]
    /// The indices to give out for `points`.
    private let sources: [UInt32]
    private var nodes: [Node] = []
    private(set) var triangles: [UInt32] = []

    var nodeCount: Int { nodes.count }

    init(points: [SIMD2<Double>], sources: [UInt32]) {
        self.points = points
        self.sources = sources
    }

    mutating func start(at point: Int) -> Front {
        let node = add(point)
        return Front(low: node, high: node, latest: node)
    }

    /// The point is on the upper edge of the gap.
    mutating func addAbove(_ point: Int, to front: inout Front) {
        var last = front.high
        while let below = nodes[last].below, fill(self.point(of: below), self.point(of: last), point) {
            last = below
        }
        let node = add(point)
        nodes[last].above = node
        nodes[node].below = last
        front.high = node
        front.latest = node
    }

    /// The point is on the lower edge of the gap.
    mutating func addBelow(_ point: Int, to front: inout Front) {
        var first = front.low
        while let above = nodes[first].above, fill(point, self.point(of: first), self.point(of: above)) {
            first = above
        }
        let node = add(point)
        nodes[first].below = node
        nodes[node].above = first
        front.low = node
        front.latest = node
    }

    /// Cuts the front at its latest node, which becomes a part of both.
    mutating func split(_ front: Front) -> (below: Front, above: Front) {
        let cut = front.latest
        let copy = add(self.point(of: cut))
        let above = nodes[cut].above
        nodes[copy].above = above
        if let above { nodes[above].below = copy }
        nodes[cut].above = nil
        return (
            Front(low: front.low, high: cut, latest: cut),
            Front(low: copy, high: above == nil ? copy : front.high, latest: copy)
        )
    }

    /// The highest node of the lower front and the lowest of the upper one are the same point.
    mutating func join(_ below: Front, _ above: Front) -> Front {
        guard let next = nodes[above.low].above else { return below }
        nodes[below.high].above = next
        nodes[next].below = below.high
        return Front(low: below.low, high: above.high, latest: below.high)
    }

    private func point(of node: Int) -> Int { Int(nodes[node].point) }

    private mutating func add(_ point: Int) -> Int {
        nodes.append(Node(point: point))
        return nodes.count - 1
    }

    /// Adds the triangle of three points along a front, from the lowest up, if it is to the right of
    /// the front.
    private mutating func fill(_ low: Int, _ middle: Int, _ high: Int) -> Bool {
        guard Sweep.turn(points[low], points[middle], points[high]) < 0 else { return false }
        triangles += [sources[low], sources[high], sources[middle]]
        return true
    }
}
