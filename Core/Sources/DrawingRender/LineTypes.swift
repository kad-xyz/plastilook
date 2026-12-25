import DrawingModel
import simd

/// The dashes of a line type at a certain scale.
struct DashPattern {
    /// Files have up to a dozen or so.
    private static let maxCount = 64

    /// A dash if positive, a gap if negative. Dots have a length here.
    private let lengths: [Double]
    private let period: Double
    private let dashCount: Int

    /// nil if the line is to be drawn solid: the pattern has no dashes or gaps, or it is too small.
    ///
    /// `detail` is the smallest length worth drawing. The longest dash is compared with it, for a
    /// pattern of dots the longest gap; dots themselves become about that long.
    init?(_ pattern: [Double], scale: Double, detail: Double) {
        guard !pattern.isEmpty, pattern.count <= Self.maxCount, scale > 0 else { return nil }
        let scaled = pattern.map { $0 * scale }
        let period = scaled.reduce(0) { $0 + abs($1) }
        let longestDash = scaled.reduce(0) { max($0, $1) }, longestGap = -scaled.reduce(0) { min($0, $1) }
        let hasDots = scaled.contains(0)
        guard period.isFinite, longestGap > 0, longestDash > 0 || hasDots,
            (longestDash > 0 ? longestDash : longestGap) >= detail
        else { return nil }
        let dot = min(detail > 0 ? detail : period / 100, period / 4)
        lengths = scaled.map { $0 == 0 ? dot : $0 }
        self.period = lengths.reduce(0) { $0 + abs($1) }
        dashCount = lengths.count(where: { $0 > 0 })
    }

    /// The pattern starts at the first point and goes on around corners. nil if the line is to be
    /// drawn solid: it is not longer than the pattern, or there would be more than `limit` dashes.
    func dashes(along path: [SIMD3<Double>], limit: Int) -> [[SIMD3<Double>]]? {
        let total = zip(path, path.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
        // Written so that NaN is solid.
        guard total > period, (total / period).rounded(.up) * Double(dashCount) <= Double(limit) else {
            return nil
        }

        var dashes: [[SIMD3<Double>]] = []
        var element = 0
        var left = abs(lengths[0])
        /// The dash being drawn; empty in a gap.
        var dash = lengths[0] > 0 ? Array(path.prefix(1)) : []
        for (a, b) in zip(path, path.dropFirst()) {
            let length = simd_distance(a, b)
            guard length > 0 else { continue }
            var done = 0.0
            while length - done > left {
                done += left
                let point = a + (b - a) * (done / length)
                if !dash.isEmpty { dashes.append(dash + [point]) }
                element = (element + 1) % lengths.count
                left = abs(lengths[element])
                dash = lengths[element] > 0 ? [point] : []
            }
            left -= length - done
            if !dash.isEmpty { dash.append(b) }
        }
        if dash.count > 1 { dashes.append(dash) }
        return dashes
    }
}

enum LineTypes {
    /// For the lengths of a pattern.
    static func scale(of p: EntityProperties, header: DrawingHeader) -> Double {
        func usable(_ scale: Double) -> Double { scale > 0 && scale.isFinite ? scale : 1 }
        return usable(p.lineTypeScale) * usable(header.lineTypeScale)
    }
}
