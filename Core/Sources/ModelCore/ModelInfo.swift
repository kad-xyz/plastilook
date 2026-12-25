import Foundation

/// Lines of the info badge. Numbers are formatted by hand so that the result
/// does not depend on the system locale.
public enum ModelInfo {
    /// All lines, from top to bottom.
    public static func lines(_ m: Model, _ s: UIStrings = .english) -> [String] {
        var lines = [dimensions(m, s)]
        if let drawing = m.drawing {
            lines.append("\(s.objectsLabel): \(grouped(drawing.objectCount, s))")
            lines.append("\(s.layersLabel): \(grouped(drawing.layerCount, s))")
        } else {
            lines += [parts(m, s), triangles(m, s)]
        }
        if m.unreadPartCount > 0 {
            let text = m.drawing == nil ? s.unreadParts : s.unreadObjects
            lines.append(text.replacingOccurrences(of: "%d", with: grouped(m.unreadPartCount, s)))
        }
        if let source = m.sourceLine { lines.append(source) }
        return lines
    }

    /// Three sides, or two for a flat drawing.
    public static func dimensions(_ m: Model, _ s: UIStrings = .english) -> String {
        let size = (m.boundsMax - m.boundsMin) / m.displayUnit.millimeters
        // About a tenth of a millimeter in any unit, a millimeter for meters.
        let (places, unit) = switch m.displayUnit {
        case .millimeter: (1, s.unit)
        case .centimeter: (2, s.centimeters)
        case .meter: (3, s.meters)
        case .inch: (2, s.inches)
        }
        let sides = m.drawing?.isFlat == true ? [size.x, size.y] : [size.x, size.y, size.z]
        return sides.map { decimal($0, places: places, s) }.joined(separator: " × ") + " " + unit
    }

    public static func parts(_ m: Model, _ s: UIStrings = .english) -> String {
        "\(s.partsLabel): \(grouped(m.partCount, s))"
    }

    public static func triangles(_ m: Model, _ s: UIStrings = .english) -> String {
        let mark = m.isApproximate ? "≈ " : ""
        return "\(s.trianglesLabel): \(mark)\(grouped(m.triangleCount, s))"
    }

    /// At most `places` decimals, trailing zeros are dropped.
    private static func decimal(_ value: Double, places: Int, _ s: UIStrings) -> String {
        let scale = (0..<places).reduce(1) { result, _ in result * 10 }
        // Infinite or absurdly large bounds do not fit Int; print them as is instead of trapping.
        guard let steps = Int(exactly: (value.magnitude * Double(scale)).rounded()) else { return "\(value)" }
        let whole = grouped(steps / scale, s)
        guard steps % scale > 0 else { return whole }
        // The leading 1 keeps the zeros after the point.
        var digits = String(scale + steps % scale).dropFirst()
        while digits.last == "0" { digits.removeLast() }
        return "\(whole).\(digits)"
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
