import DrawingModel
import simd

/// A NURBS curve that is safe to evaluate.
struct Nurbs {
    /// Files have 3, rarely up to 11. The work for a point grows with the square of the degree.
    private static let maxDegree = 25

    private let degree: Int
    private let knots: [Double]
    /// Multiplied by the weights, with the weight as the last component.
    private let controlPoints: [SIMD4<Double>]
    /// The curve goes from the knot with each of these numbers to the next one. Not empty.
    let spans: [Int]

    /// nil if the numbers do not make a curve.
    init?(_ spline: Spline) {
        let count = spline.controlPoints.count, degree = spline.degree
        guard degree >= 1, degree <= Self.maxDegree, degree < count,
            spline.knots.count == count + degree + 1,
            spline.knots.allSatisfy(\.isFinite),
            zip(spline.knots, spline.knots.dropFirst()).allSatisfy({ $0 <= $1 }),
            spline.controlPoints.allSatisfy(\.isFinite),
            spline.weights.isEmpty || spline.weights.count == count,
            spline.weights.allSatisfy({ $0 > 0 && $0.isFinite })
        else { return nil }

        self.degree = degree
        knots = spline.knots
        controlPoints = spline.controlPoints.enumerated().map { i, point in
            let weight = spline.weights.isEmpty ? 1 : spline.weights[i]
            return SIMD4(point * weight, weight)
        }
        spans = (degree..<count).filter { spline.knots[$0] < spline.knots[$0 + 1] }
        if spans.isEmpty { return nil }
    }

    /// The point at `t` from 0 to 1 of a span from `spans`, by the algorithm of de Boor.
    func point(span: Int, at t: Double) -> SIMD3<Double> {
        let low = knots[span], high = knots[span + 1]
        // The last one exactly, whatever the rounding is.
        let u = t == 1 ? high : low + (high - low) * t
        var d = Array(controlPoints[span - degree...span])
        for level in 1...degree {
            for j in stride(from: degree, through: level, by: -1) {
                // The span lies between these two knots, so they differ.
                let from = knots[span - degree + j], to = knots[span + 1 + j - level]
                let part = (u - from) / (to - from)
                d[j] = d[j - 1] * (1 - part) + d[j] * part
            }
        }
        let point = d[degree]
        return SIMD3(point.x, point.y, point.z) / point.w
    }
}

/// A smooth curve through points: cubic between each two, with common tangents where they meet.
struct FitCurve {
    /// If the curve is closed, the first one is repeated at the end.
    private let points: [SIMD3<Double>]
    /// Derivatives by the length of the chords.
    private let tangents: [SIMD3<Double>]
    private let lengths: [Double]

    var spanCount: Int { lengths.count }

    /// Neighboring points must differ. If the curve is closed, the last one is not the first one
    /// repeated. nil if there are less than three points.
    init?(through points: [SIMD3<Double>], isClosed: Bool) {
        guard points.count > 2 else { return nil }
        let points = isClosed ? points + [points[0]] : points
        let last = points.count - 1
        let lengths = (0..<last).map { simd_distance(points[$0], points[$0 + 1]) }
        let slopes = (0..<last).map { (points[$0 + 1] - points[$0]) / lengths[$0] }

        /// The tangent of the parabola through three points, at the middle one.
        func tangent(between before: Int, and after: Int) -> SIMD3<Double> {
            let weighted = slopes[before] * lengths[after] + slopes[after] * lengths[before]
            return weighted / (lengths[before] + lengths[after])
        }
        var tangents = [SIMD3<Double>](repeating: .zero, count: points.count)
        for i in 1..<last { tangents[i] = tangent(between: i - 1, and: i) }
        if isClosed {
            tangents[0] = tangent(between: last - 1, and: 0)
            tangents[last] = tangents[0]
        } else {
            // No curvature at the ends.
            tangents[0] = slopes[0] * 1.5 - tangents[1] * 0.5
            tangents[last] = slopes[last - 1] * 1.5 - tangents[last - 1] * 0.5
        }
        self.points = points
        self.tangents = tangents
        self.lengths = lengths
    }

    /// The point at `t` from 0 to 1 of a span.
    func point(span: Int, at t: Double) -> SIMD3<Double> {
        let square = t * t, cube = t * t * t
        let end = 3 * square - 2 * cube
        let position = points[span] * (1 - end) + points[span + 1] * end
        let leaving = cube - 2 * square + t, arriving = cube - square
        let bend = tangents[span] * leaving + tangents[span + 1] * arriving
        return position + bend * lengths[span]
    }
}
