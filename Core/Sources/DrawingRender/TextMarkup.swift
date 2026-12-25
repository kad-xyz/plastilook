import DrawingModel
import Foundation

/// A piece of text that looks the same from its start to its end.
struct TextRun: Equatable {
    var string: String
    /// Height of a capital letter.
    var height: Double
    var widthFactor: Double = 1
    /// Slant of the letters from the vertical.
    var oblique: Double = 0
    /// Factor of the usual distance between letters.
    var tracking: Double = 1
    /// nil means that of the entity.
    var color: EntityColor?
    /// As written in the markup, maybe the name of a font file; nil means that of the text style.
    var fontFamily: String?
    var isBold = false
    var isItalic = false
    var isUnderlined = false
    var isOverlined = false
    var isStruckThrough = false
}

/// The markup inside the strings of texts, dimensions and tolerances.
enum TextMarkup {
    enum Alignment {
        case left, center, right
    }

    struct Paragraph {
        var runs: [TextRun]
        /// nil if the markup does not set one.
        var alignment: Alignment?
        /// The height in effect at the end: that of the line if there are no runs.
        var height: Double
    }

    /// Paragraphs of runs. Unknown codes are dropped, never printed. Stacked text (`\S`) becomes "a/b".
    static func parse(multiline string: String, baseHeight: Double) -> [[TextRun]] {
        paragraphs(string, baseHeight: baseHeight).map(\.runs)
    }

    /// The same with what belongs to whole paragraphs. The width factor and the slant are those of
    /// the text style, until the markup sets others.
    static func paragraphs(
        _ string: String, baseHeight: Double, widthFactor: Double = 1, oblique: Double = 0
    ) -> [Paragraph] {
        let run = TextRun(string: "", height: baseHeight, widthFactor: widthFactor, oblique: oblique)
        var parser = MarkupParser(string, run: run)
        return parser.parse()
    }

    /// `%%d`, `%%p`, `%%c`, `%%u`, `%%o`, `%%%` and `%%nnn` of single-line text. A line counts as
    /// underlined or overlined as a whole, even if only a part of it is.
    static func parse(singleLine string: String) -> (string: String, isUnderlined: Bool, isOverlined: Bool) {
        let scalars = Array(string.unicodeScalars)
        var result = String.UnicodeScalarView()
        var isUnderlined = false, isOverlined = false
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if let (code, length) = PercentCode.read(scalars, at: index) {
                switch code {
                case .symbol(let symbol): result.append(symbol)
                case .underline: isUnderlined = true
                case .overline: isOverlined = true
                case .cell, .unknown: break
                }
                index += length
            } else if scalar == "^", index + 1 < scalars.count, let meaning = caretMeaning(scalars[index + 1]) {
                result.append(contentsOf: meaning.unicodeScalars)
                index += 2
            } else {
                if scalar == "\t" {
                    result.append(" ")
                } else if scalar.value >= 32 {
                    result.append(scalar)
                }
                index += 1
            }
        }
        return (String(result), isUnderlined, isOverlined)
    }

    /// What a caret and this character stand for in a single line; nil if just for themselves.
    private static func caretMeaning(_ scalar: Unicode.Scalar) -> String? {
        switch scalar {
        case "I": " "
        case " ": "^"
        case "J", "M": ""
        default: nil
        }
    }

    /// The text of a tolerance frame: cells split at `%%v`, lines at `^J`, letters of the GDT font
    /// mapped to Unicode symbols. Empty cells at the end of a line and empty lines at the end are
    /// dropped, others are kept.
    static func toleranceCells(_ string: String) -> [[String]] {
        var parser = MarkupParser(string, run: TextRun(string: "", height: 1), keepsCells: true)
        var lines = parser.parse().map { paragraph in
            let line = paragraph.runs.map(\.string).joined()
            var cells = line.split(separator: MarkupParser.cellSeparator, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            while cells.last?.isEmpty == true { cells.removeLast() }
            return cells
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }
}

/// A code that starts with two percent signs.
private enum PercentCode {
    case symbol(Unicode.Scalar)
    case underline, overline
    /// The next cell of a tolerance frame.
    case cell
    /// To be left out.
    case unknown

    /// nil if there is no code at the index. The length includes the percent signs.
    static func read(_ scalars: [Unicode.Scalar], at index: Int) -> (PercentCode, length: Int)? {
        guard index + 2 < scalars.count, scalars[index] == "%", scalars[index + 1] == "%" else { return nil }
        switch scalars[index + 2] {
        case "d", "D": return (.symbol("°"), 3)
        case "p", "P": return (.symbol("±"), 3)
        case "c", "C": return (.symbol("Ø"), 3)
        case "%": return (.symbol("%"), 3)
        case "u", "U": return (.underline, 3)
        case "o", "O": return (.overline, 3)
        case "k", "K": return (.unknown, 3)
        case "v", "V": return (.cell, 3)
        case "0"..."9":
            let digits = scalars[(index + 2)...].prefix(3).prefix { ("0"..."9").contains($0) }
            let value = digits.reduce(0) { 10 * $0 + $1.value - 48 }
            guard value >= 32, let symbol = Unicode.Scalar(value) else { return (.unknown, 2 + digits.count) }
            return (.symbol(symbol), 2 + digits.count)
        case let other:
            // The letter stays: it may be a part of the text.
            return other.properties.isAlphabetic ? (.unknown, 2) : nil
        }
    }
}

/// Goes over the string once. Nothing in it is an error. Stops after as many letters and paragraphs as
/// `TextLayout` draws.
private struct MarkupParser {
    /// Stands between the cells of a tolerance frame. Cannot come from the string itself: other
    /// control characters are dropped.
    static let cellSeparator: Character = "\u{1F}"
    private static let tab = "    "
    /// More than AutoCAD allows. Braces inside these do not limit what is set in them.
    private static let maxDepth = 64

    private struct Format {
        /// Its string is not used.
        var run: TextRun
        /// Letters stand for the symbols of tolerances.
        var hasSymbols = false
        var alignment: TextMarkup.Alignment?
    }

    private let scalars: [Unicode.Scalar]
    private let keepsCells: Bool
    private var index = 0

    private var format: Format
    /// Those outside the open braces.
    private var outerFormats: [Format] = []
    /// Open braces beyond `maxDepth`.
    private var ignoredBraces = 0
    /// Letters and paragraphs that may still be added.
    private var remaining = TextLayout.maxLetters

    private var paragraphs: [TextMarkup.Paragraph] = []
    private var runs: [TextRun] = []
    private var alignment: TextMarkup.Alignment?
    /// The run being read, and its look.
    private var text = String.UnicodeScalarView()
    private var textRun: TextRun
    /// `format` may differ from `textRun`.
    private var isFormatChanged = false

    init(_ string: String, run: TextRun, keepsCells: Bool = false) {
        scalars = Array(string.unicodeScalars)
        self.keepsCells = keepsCells
        format = Format(run: run)
        textRun = run
    }

    mutating func parse() -> [TextMarkup.Paragraph] {
        while index < scalars.count, remaining > 0 {
            if let (code, length) = PercentCode.read(scalars, at: index) {
                index += length
                switch code {
                case .symbol(let symbol): append(symbol)
                case .cell where keepsCells: append("\u{1F}")
                case .cell, .underline, .overline, .unknown: break
                }
                continue
            }
            let scalar = scalars[index]
            index += 1
            switch scalar {
            case "\\": readCode()
            case "{":
                if outerFormats.count < Self.maxDepth { outerFormats.append(format) } else { ignoredBraces += 1 }
            case "}":
                if ignoredBraces > 0 {
                    ignoredBraces -= 1
                } else if let outer = outerFormats.popLast() {
                    format = outer
                    isFormatChanged = true
                }
            case "^": readCaret()
            case "\n": endParagraph()
            case "\t": append(Self.tab)
            default:
                if scalar.value >= 32 { append(format.hasSymbols ? Self.symbols[scalar] ?? scalar : scalar) }
            }
        }
        endParagraph()
        return paragraphs
    }

    // MARK: - Output

    private mutating func append(_ scalar: Unicode.Scalar) {
        guard remaining > 0 else { return }
        remaining -= 1
        if isFormatChanged {
            isFormatChanged = false
            if format.run != textRun {
                endRun()
                textRun = format.run
            }
        }
        text.append(scalar)
    }

    private mutating func append(_ string: String) {
        for scalar in string.unicodeScalars { append(scalar) }
    }

    private mutating func endRun() {
        guard !text.isEmpty else { return }
        var run = textRun
        run.string = String(text)
        runs.append(run)
        text = String.UnicodeScalarView()
    }

    private mutating func endParagraph() {
        remaining -= 1
        endRun()
        paragraphs.append(
            TextMarkup.Paragraph(runs: runs, alignment: alignment, height: format.run.height))
        runs = []
        alignment = format.alignment
    }

    // MARK: - Codes

    private mutating func readCaret() {
        guard index < scalars.count else { return append("^") }
        switch scalars[index] {
        case "I": append(Self.tab)
        case "J": endParagraph()
        case "M": break
        case " ": append("^")
        default: return append("^")
        }
        index += 1
    }

    /// After the backslash.
    private mutating func readCode() {
        guard index < scalars.count else { return }
        let code = scalars[index]
        index += 1
        switch code {
        case "\\", "{", "}": append(code)
        case "~": append("\u{A0}")
        case "P", "X", "N": endParagraph()
        case "\n": endParagraph()
        case "L": change { $0.isUnderlined = true }
        case "l": change { $0.isUnderlined = false }
        case "O": change { $0.isOverlined = true }
        case "o": change { $0.isOverlined = false }
        case "K": change { $0.isStruckThrough = true }
        case "k": change { $0.isStruckThrough = false }
        case "H": readSize(\.height)
        case "W": readSize(\.widthFactor)
        case "T": readSize(\.tracking)
        case "Q":
            if let degrees = readNumber() { change { $0.oblique = degrees * .pi / 180 } }
        case "C":
            guard let number = readNumber() else { break }
            if number == 0 {
                change { $0.color = .byBlock }
            } else if number == 256 {
                change { $0.color = .byLayer }
            } else if let index = UInt8(exactly: number) {
                change { $0.color = .index(index) }
            }
        case "c":
            // Unlike in the rest of the file, red is in the lowest byte.
            guard let number = readNumber(), let value = UInt32(exactly: number) else { break }
            let (red, green, blue) = (value & 0xFF, value >> 8 & 0xFF, value >> 16 & 0xFF)
            change { $0.color = .rgb(UInt8(red), UInt8(green), UInt8(blue)) }
        case "A":
            // One digit: where stacked text goes in its line. Does not matter here.
            if index < scalars.count, ("0"..."2").contains(scalars[index]) { index += 1 }
            if index < scalars.count, scalars[index] == ";" { index += 1 }
        case "S": readStacked()
        case "f", "F":
            if let argument = readArgument(allowsSpaces: true) { setFont(argument) }
        case "p":
            if let argument = readArgument() { setParagraph(argument) }
        default:
            _ = readArgument()
        }
    }

    private mutating func change(_ body: (inout TextRun) -> Void) {
        body(&format.run)
        isFormatChanged = true
    }

    /// The new value, or a factor for the old one if there is an "x" behind it.
    private mutating func readSize(_ property: WritableKeyPath<TextRun, Double>) {
        var isFactor = false
        guard let number = readNumber(isFactor: &isFactor), number > 0 else { return }
        change { $0[keyPath: property] = isFactor ? $0[keyPath: property] * number : number }
    }

    private mutating func readNumber() -> Double? {
        var isFactor = false
        return readNumber(isFactor: &isFactor)
    }

    /// With the semicolon behind it; some programs leave that out. If there is no number, drops the
    /// argument.
    private mutating func readNumber(isFactor: inout Bool) -> Double? {
        var end = index
        if end < scalars.count, scalars[end] == "-" || scalars[end] == "+" { end += 1 }
        while end < scalars.count, scalars[end] == "." || ("0"..."9").contains(scalars[end]) { end += 1 }
        guard let number = Double(string(index..<end)), number.isFinite else {
            _ = readArgument()
            return nil
        }
        index = end
        if index < scalars.count, scalars[index] == "x" || scalars[index] == "X" {
            isFactor = true
            index += 1
        }
        if index < scalars.count, scalars[index] == ";" { index += 1 }
        return number
    }

    /// Up to the semicolon, which is dropped. nil, with nothing read, if there is none before the
    /// next code or brace.
    private mutating func readArgument(allowsSpaces: Bool = false) -> String? {
        var end = index
        while end < scalars.count, scalars[end] != ";" {
            switch scalars[end] {
            case "\\", "{", "}", "\n": return nil
            case " " where !allowsSpaces: return nil
            default: end += 1
            }
        }
        guard end < scalars.count else { return nil }
        defer { index = end + 1 }
        return string(index..<end)
    }

    private func string(_ range: Range<Int>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars[range])
        return String(view)
    }

    /// For example `Arial|b1|i0|c204|p34` or `txt.shx`.
    private mutating func setFont(_ argument: String) {
        let parts = argument.split(separator: "|", omittingEmptySubsequences: false)
        let name = (parts.first ?? "").trimmingCharacters(in: .whitespaces)
        change { run in
            if !name.isEmpty { run.fontFamily = name }
            for part in parts.dropFirst() {
                switch part.lowercased() {
                case "b0": run.isBold = false
                case "b1": run.isBold = true
                case "i0": run.isItalic = false
                case "i1": run.isItalic = true
                default: break
                }
            }
        }
        if !name.isEmpty {
            let file = name.lowercased()
            format.hasSymbols = file.hasPrefix("gdt") || file.hasPrefix("amgdt")
        }
    }

    /// For example `xi-3,l4,qc,t4`. Only the alignment is used.
    private mutating func setParagraph(_ argument: String) {
        guard let mark = argument.firstIndex(of: "q") else { return }
        switch argument[argument.index(after: mark)...].first {
        case "l": format.alignment = .left
        case "c": format.alignment = .center
        case "r": format.alignment = .right
        default: format.alignment = nil
        }
        alignment = format.alignment
    }

    /// Two sides split by `^`, `/` or `#`, up to a semicolon.
    private mutating func readStacked() {
        var sides = [""]
        reading: while index < scalars.count {
            if let (code, length) = PercentCode.read(scalars, at: index) {
                index += length
                if case .symbol(let symbol) = code { sides[sides.count - 1].unicodeScalars.append(symbol) }
                continue
            }
            var scalar = scalars[index]
            switch scalar {
            case ";":
                index += 1
                break reading
            case "{", "}", "\n":
                break reading
            case "^", "/", "#":
                index += 1
                if sides.count == 1 {
                    sides.append("")
                    continue
                }
            case "\\":
                guard index + 1 < scalars.count else {
                    index += 1
                    break reading
                }
                scalar = scalars[index + 1]
                if scalar == "~" {
                    index += 2
                    scalar = "\u{A0}"
                    break
                }
                // Another code: the semicolon is missing.
                guard ["\\", "{", "}", ";", "^", "/", "#"].contains(scalar) else { break reading }
                index += 2
            default:
                index += 1
            }
            if scalar.value >= 32 { sides[sides.count - 1].unicodeScalars.append(scalar) }
        }
        let visible = sides.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let stacked = visible.joined(separator: "/")
        // "3" with a small "1/2" must not become "31/2".
        let last = text.last ?? runs.last?.string.unicodeScalars.last
        if let last, let first = stacked.unicodeScalars.first,
            last.properties.numericType != nil, first.properties.numericType != nil
        {
            append("\u{A0}")
        }
        append(stacked)
    }

    // MARK: - Symbols

    /// The letters of `gdt.shx`.
    private static let symbols: [Unicode.Scalar: Unicode.Scalar] = [
        "a": "\u{2220}",  // angularity
        "b": "\u{22A5}",  // perpendicularity
        "c": "\u{23E5}",  // flatness
        "d": "\u{2313}",  // profile of a surface
        "e": "\u{25CB}",  // circularity
        "f": "\u{2225}",  // parallelism
        "g": "\u{232D}",  // cylindricity
        "h": "\u{2197}",  // circular runout
        "i": "\u{232F}",  // symmetry
        "j": "\u{2316}",  // position
        "k": "\u{2312}",  // profile of a line
        "l": "\u{24C1}",  // least material condition
        "m": "\u{24C2}",  // maximum material condition
        "n": "\u{2300}",  // diameter
        "o": "\u{25A1}",  // square
        "p": "\u{24C5}",  // projected tolerance zone
        "r": "\u{25CE}",  // concentricity
        "s": "\u{24C8}",  // regardless of feature size
        "t": "\u{2330}",  // total runout
        "u": "\u{23E4}",  // straightness
        "v": "\u{2334}",  // counterbore
        "w": "\u{2335}",  // countersink
        "x": "\u{21A7}",  // depth
        "y": "\u{2332}",  // conical taper
        "z": "\u{2333}",  // slope
    ]
}
