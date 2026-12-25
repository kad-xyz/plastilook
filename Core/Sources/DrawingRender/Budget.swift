import ModelCore
import simd

/// Sizes that depend on the whole drawing, in drawing units.
struct DrawingScale {
    /// The longer side of the bounds; 1 if there is none.
    let longSide: Double
    /// The largest distance from a curve to its segments.
    let tolerance: Double
    /// For a whole circle.
    let minSegments: Int
    /// At most this in a preview, as a part of the diagonal. A drawing is zoomed in to read it, and the
    /// tolerance for models leaves corners on large circles even before that. It costs little: only
    /// curves with a radius above a fiftieth of the diagonal get more segments than the least.
    static let previewDeflection = 0.0001
    /// For a preview that would have too many lines with the finer one.
    static let coarseDeflection = 0.001
    /// Dashes below this are not worth drawing, in a thumbnail letters neither.
    let detail: Double
    /// The second try of a preview that has too many lines: lines are solid too, and hatches with a pattern
    /// get only their boundary.
    let isCoarse: Bool

    /// Height is left out for a flat drawing: it is not seen from above.
    init(_ box: Box, isFlat: Bool, options: MeshOptions, isCoarse: Bool = false) {
        self.isCoarse = isCoarse
        var size = box.size
        if isFlat, max(size.x, size.y) > 0 { size.z = 0 }
        let largest = simd_reduce_max(size)
        longSide = largest > 0 ? largest : 1
        let deflection = options.detailFloor > 0
            ? options.relativeDeflection
            : isCoarse
                ? max(options.relativeDeflection, Self.coarseDeflection)
                : min(options.relativeDeflection, Self.previewDeflection)
        // Small circles must look round: a drawing is zoomed in to read it.
        minSegments = options.detailFloor > 0 || isCoarse ? 16 : 32
        tolerance = deflection * (largest > 0 ? simd_length(size) : 1)
        detail = max(options.detailFloor, 1.0 / 4000) * longSide
    }
}

/// Decides what is drawn in a simpler way when there is too much.
enum Budget {
    /// For one hatch.
    private static let maxPatternSegments = 20_000

    /// Which labels become lines so that the triangles of the others fit the limit: the smallest
    /// ones, of equal ones the first.
    static func labelsAsLines(heights: [Double], triangleCounts: [Int], limit: Int) -> [Bool] {
        var isLine = [Bool](repeating: false, count: heights.count)
        var total = triangleCounts.reduce(0, +)
        guard total > limit else { return isLine }
        let order = heights.indices.sorted { heights[$0] != heights[$1] ? heights[$0] < heights[$1] : $0 < $1 }
        for i in order where triangleCounts[i] > 0 {
            isLine[i] = true
            total -= triangleCounts[i]
            if total <= limit { break }
        }
        return isLine
    }

    /// How many segments the pattern of a hatch may have if it is drawn `useCount` times and there
    /// are already `used` line vertices. A part of the limit is left for the boundaries of hatches
    /// whose pattern does not fit.
    static func patternSegments(useCount: Int, used: Int, limit: Int) -> Int {
        let free = max(limit - limit / 8 - used, 0)
        return min(free / 2 / max(useCount, 1), maxPatternSegments)
    }

    /// The part of the line vertices that text made of triangles leaves for what is drawn after it and
    /// cannot give way: lines instead of the smallest text, and boundaries of hatches.
    static func lineVerticesAfterText(limit: Int) -> Int { limit / 8 }

    /// Dashes may take half of the line vertices, then lines are solid.
    static func dashVertices(limit: Int) -> Int { limit / 2 }
}

/// Coarser curves may help. `DrawingRenderer` makes it `ModelError.tooLarge`.
struct TooManyLineVertices: Error {}

/// How much may be drawn: lines and triangles each have a limit, and one for both together.
struct GeometryLimits {
    let maxLineVertices: Int
    let maxTriangles: Int
    /// `DrawingRenderLimits.maxShares`.
    let maxShares: Double

    func lineVertices(withTriangles count: Int) -> Int {
        Self.rest(of: maxLineVertices, shares: maxShares, used: count, of: maxTriangles)
    }

    func triangles(withLineVertices count: Int) -> Int {
        Self.rest(of: maxTriangles, shares: maxShares, used: count, of: maxLineVertices)
    }

    private static func rest(of limit: Int, shares: Double, used: Int, of other: Int) -> Int {
        let share = shares - Double(used) / Double(max(other, 1))
        return Int(Double(limit) * min(max(share, 0), 1))
    }
}

/// Counts what is made for the shapes of entities, before it takes memory. Each shape is drawn at
/// least once, so what is too large here would mostly be too large for the model. Only the edges up
/// thick walls count for more, as triangles too: short lines take much memory for their two points.
final class ShapeMeter {
    private var lineVerticesLeft: Int
    private var trianglesLeft: Int

    init(maxLineVertices: Int, maxTriangles: Int) {
        lineVerticesLeft = maxLineVertices
        trianglesLeft = maxTriangles
    }

    /// Throws `TooManyLineVertices`, or `ModelError.tooLarge` for triangles.
    func add(lineVertices: Int = 0, triangles: Int = 0) throws {
        lineVerticesLeft -= lineVertices
        trianglesLeft -= triangles
        guard trianglesLeft >= 0 else { throw ModelError.tooLarge }
        guard lineVerticesLeft >= 0 else { throw TooManyLineVertices() }
    }
}

/// The time spent on filling areas, in the whole drawing.
final class FillClock {
    /// Longer than the largest allowed fill takes.
    private static let longestFill = 1.5

    private let limit: Double
    private(set) var spent = 0.0

    init(limit: Double) { self.limit = limit }

    var isOver: Bool { spent >= limit }

    /// For one fill: less than usual when the time is almost over.
    var maxFillWork: Int {
        Int(Double(Triangulator.maxWork) * min(max(limit - spent, 0) / Self.longestFill, 1))
    }

    func measure<Result>(_ work: () -> Result) -> Result {
        let clock = ContinuousClock()
        let start = clock.now
        defer { spent += start.duration(to: clock.now) / .seconds(1) }
        return work()
    }
}
