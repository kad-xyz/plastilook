/// Lines of the info badge. Numbers are formatted by hand so that the result
/// does not depend on the system locale.
public enum ModelInfo {
    public static func dimensions(_ m: Model, _ s: UIStrings = .english) -> String {
        let size = m.boundsMax - m.boundsMin
        let sides = [size.x, size.y, size.z].map { decimal($0, s) }
        return sides.joined(separator: " × ") + " " + s.unit
    }

    public static func parts(_ m: Model, _ s: UIStrings = .english) -> String {
        "\(s.partsLabel): \(grouped(m.partCount, s))"
    }

    public static func triangles(_ m: Model, _ s: UIStrings = .english) -> String {
        let mark = m.isApproximate ? "≈ " : ""
        return "\(s.trianglesLabel): \(mark)\(grouped(m.triangleCount, s))"
    }

    /// At most one decimal, a trailing ".0" is dropped.
    private static func decimal(_ value: Double, _ s: UIStrings) -> String {
        // Infinite or absurdly large bounds do not fit Int; print them as is instead of trapping.
        guard let tenths = Int(exactly: (value.magnitude * 10).rounded()) else { return "\(value)" }
        let whole = grouped(tenths / 10, s)
        return tenths % 10 == 0 ? whole : "\(whole).\(tenths % 10)"
    }

    /// `value` is a count or a size, never negative.
    private static func grouped(_ value: Int, _ s: UIStrings) -> String {
        let digits = Array(String(value))
        var result = ""
        for (i, digit) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { result += s.groupingSeparator }
            result.append(digit)
        }
        return result
    }
}
