import Foundation
import ModelCore

/// Looks through an XML document before it is parsed, for what the parser of the system cannot
/// be stopped at:
///
/// - It compares every attribute of a tag with all the others before it reports the tag, which
///   takes minutes for a million of them.
/// - It searches all the namespaces in force for every tag.
/// - It does not report every DOCTYPE, see `ThreeMFXMLReader`.
///
/// Both 3MF and this check know only UTF-8 and UTF-16. The parser also recognizes UTF-32, EBCDIC
/// and others, by the first four bytes, and the bytes would mean something else to it. So only
/// beginnings are let through that it takes for the same encoding as this check.
enum ThreeMFXMLCheck {
    static let maxAttributes = 1000
    /// In the whole document. Real ones have about ten.
    static let maxNamespaces = 1000
    /// In characters. Real ones have about 40.
    private static let maxDeclarationLength = 1000
    /// How many characters are looked at between two checks for cancellation.
    private static let blockLength = 1 << 20

    /// Throws `damaged` or `cancelled`. What passes may still be broken in other ways.
    static func run(_ data: Data, isCancelled: () -> Bool) throws {
        try data.withUnsafeBytes { bytes in
            switch (bytes.first, bytes.dropFirst().first) {
            case (0xFF, 0xFE): try checkUTF16(bytes, from: 2, isBigEndian: false, isCancelled: isCancelled)
            case (0xFE, 0xFF): try checkUTF16(bytes, from: 2, isBigEndian: true, isCancelled: isCancelled)
            // Without a byte order mark only "<?" is taken for UTF-16.
            case (0x3C, 0) where bytes.starts(with: [0x3C, 0, 0x3F, 0]):
                try checkUTF16(bytes, from: 0, isBigEndian: false, isCancelled: isCancelled)
            case (0, 0x3C) where bytes.starts(with: [0, 0x3C, 0, 0x3F]):
                try checkUTF16(bytes, from: 0, isBigEndian: true, isCancelled: isCancelled)
            default:
                let mark = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
                let units = UTF8Units(bytes: UnsafeRawBufferPointer(rebasing: bytes[mark...]))
                // A zero after it would be some wider encoding.
                guard units.count >= 2, units[0] == Unit.less || Unit.isSpace(units[0]), units[1] != 0 else {
                    throw ModelError.damaged
                }
                try checkEncoding(units, allowed: ["utf-8", "utf8", "us-ascii"])
                try scan(units, isCancelled: isCancelled)
            }
        }
    }

    private static func checkUTF16(
        _ bytes: UnsafeRawBufferPointer, from start: Int, isBigEndian: Bool, isCancelled: () -> Bool
    ) throws {
        let units = UTF16Units(bytes: UnsafeRawBufferPointer(rebasing: bytes[start...]), isBigEndian: isBigEndian)
        // The parser would switch to any other encoding in the middle of the document.
        try checkEncoding(units, allowed: ["utf-16"])
        try scan(units, isCancelled: isCancelled)
    }

    /// The XML declaration may be missing, and it need not name the encoding.
    private static func checkEncoding<Units: XMLUnits>(_ units: Units, allowed: [String]) throws {
        // Other instructions may begin with the same letters.
        guard units.has("<?xml", at: 0), units.count > 5, Unit.isSpace(units[5]) else { return }
        var text = ""
        for i in 0..<min(units.count, maxDeclarationLength) {
            guard let character = UnicodeScalar(units[i]), character.isASCII else { throw ModelError.damaged }
            text.unicodeScalars.append(character)
            if text.hasSuffix("?>") { break }
        }
        let declaration = #/
            <\?xml \s+ version \s*=\s* (?: "[^"]*" | '[^']*' )
            (?: \s+ encoding \s*=\s* ["'] (?<encoding> [A-Za-z0-9._\-]+ ) ["'] )?
            (?: \s+ standalone \s*=\s* (?: "[^"]*" | '[^']*' ) )? \s* \?>
            /#
        guard let match = text.wholeMatch(of: declaration) else { throw ModelError.damaged }
        if let encoding = match.encoding, !allowed.contains(encoding.lowercased()) { throw ModelError.damaged }
    }

    private enum State {
        case text, tag, quote
        case comment, cdata, instruction
    }

    private static func scan<Units: XMLUnits>(_ units: Units, isCancelled: () -> Bool) throws {
        var state = State.text
        /// Where the content of a comment and the like starts: its end cannot overlap its beginning.
        var contentStart = 0
        var quote: UInt16 = 0
        var attributes = 0
        var namespaces = 0
        var i = 0
        while i < units.count {
            if isCancelled() { throw ModelError.cancelled }
            let end = min(i + blockLength, units.count)
            while i < end {
                let unit = units[i]
                switch state {
                case .text:
                    guard unit == Unit.less else { break }
                    if units.has("<!--", at: i) {
                        state = .comment
                        contentStart = i + 4
                    } else if units.has("<![CDATA[", at: i) {
                        state = .cdata
                        contentStart = i + 9
                    } else if units.has("<!", at: i) {
                        // The document type, or a part of it.
                        throw ModelError.damaged
                    } else if units.has("<?", at: i) {
                        state = .instruction
                        contentStart = i + 2
                    } else {
                        state = .tag
                        attributes = 0
                    }
                case .tag:
                    switch unit {
                    case Unit.equals:
                        attributes += 1
                        if attributes > maxAttributes { throw ModelError.damaged }
                    case Unit.quote, Unit.apostrophe:
                        state = .quote
                        quote = unit
                    case Unit.greater:
                        state = .text
                    case Unit.less:
                        throw ModelError.damaged
                    case Unit.x where Unit.isSpace(units[i - 1]) && units.has("xmlns", at: i):
                        namespaces += 1
                        if namespaces > maxNamespaces { throw ModelError.damaged }
                    default:
                        break
                    }
                case .quote:
                    if unit == quote {
                        state = .tag
                    } else if unit == Unit.less {
                        // Not allowed in a value.
                        throw ModelError.damaged
                    }
                case .comment:
                    if unit == Unit.greater, i - 2 >= contentStart, units.has("--", at: i - 2) { state = .text }
                case .cdata:
                    if unit == Unit.greater, i - 2 >= contentStart, units.has("]]", at: i - 2) { state = .text }
                case .instruction:
                    if unit == Unit.greater, i - 1 >= contentStart, units.has("?", at: i - 1) { state = .text }
                }
                i += 1
            }
        }
    }

    private enum Unit {
        static let less = UInt16(UInt8(ascii: "<"))
        static let greater = UInt16(UInt8(ascii: ">"))
        static let equals = UInt16(UInt8(ascii: "="))
        static let quote = UInt16(UInt8(ascii: "\""))
        static let apostrophe = UInt16(UInt8(ascii: "'"))
        static let x = UInt16(UInt8(ascii: "x"))

        static func isSpace(_ unit: UInt16) -> Bool {
            unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D
        }
    }
}

/// The code units of a text.
private protocol XMLUnits {
    var count: Int { get }
    subscript(_ index: Int) -> UInt16 { get }
}

extension XMLUnits {
    /// `text` must be ASCII. False if the document ends before.
    @inline(__always)
    func has(_ text: StaticString, at start: Int) -> Bool {
        guard start + text.utf8CodeUnitCount <= count else { return false }
        for i in 0..<text.utf8CodeUnitCount where self[start + i] != UInt16(text.utf8Start[i]) { return false }
        return true
    }
}

private struct UTF8Units: XMLUnits {
    let bytes: UnsafeRawBufferPointer
    var count: Int { bytes.count }
    subscript(_ index: Int) -> UInt16 { UInt16(bytes[index]) }
}

private struct UTF16Units: XMLUnits {
    let bytes: UnsafeRawBufferPointer
    let isBigEndian: Bool
    /// An odd byte at the end is left out, the parser refuses it.
    var count: Int { bytes.count / 2 }
    subscript(_ index: Int) -> UInt16 {
        let unit = bytes.loadUnaligned(fromByteOffset: 2 * index, as: UInt16.self)
        return isBigEndian ? UInt16(bigEndian: unit) : UInt16(littleEndian: unit)
    }
}
