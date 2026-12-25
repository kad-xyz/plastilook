import Foundation

/// Decodes the strings of one file.
struct DxfEncoding {
    /// Tried first; a string that is not valid UTF-8 is in the code page.
    private let triesUTF8: Bool
    private let codePage: String.Encoding
    /// The characters of single bytes in the code page, for strings that are not valid in it.
    private let characters: [Unicode.Scalar]

    /// The arguments are `$ACADVER` and `$DWGCODEPAGE` of the header. Files are in UTF-8 since
    /// AC1021, and in the code page before that. Without a code page a string is taken for UTF-8
    /// if it is valid, otherwise for Windows-1252, which also stands in for an unknown code page.
    init(formatVersion: String?, codePage: String?) {
        let version = formatVersion?.trimmingCharacters(in: .whitespaces).uppercased() ?? ""
        let isNew = version.hasPrefix("AC") && Int(version.dropFirst(2)).map { $0 >= 1021 } ?? false
        triesUTF8 = isNew || codePage == nil
        let encoding = codePage.flatMap(Self.encoding(named:)) ?? .windowsCP1252
        self.codePage = encoding
        characters = (UInt8.min...UInt8.max).map {
            String(bytes: [$0], encoding: encoding)?.unicodeScalars.first ?? "\u{FFFD}"
        }
    }

    /// Also replaces `\U+XXXX` and `\M+nXXXX` with the characters they stand for.
    func string(_ bytes: some Collection<UInt8>) -> String {
        Self.expandEscapes(decode(bytes))
    }

    private func decode(_ bytes: some Collection<UInt8>) -> String {
        if triesUTF8, let text = String(bytes: bytes, encoding: .utf8) { return text }
        if let text = String(bytes: bytes, encoding: codePage) { return text }
        var text = String.UnicodeScalarView()
        for byte in bytes { text.append(characters[Int(byte)]) }
        return String(text)
    }

    /// Code pages with names of their own. `JOHAB` is one more, but the system cannot decode it.
    private static let codePageNames: [String: UInt32] = ["big5": 950, "gb2312": 936, "ksc5601": 949]

    /// `ANSI_<n>`, `DOS<n>` and `codePageNames`, in any case.
    private static func encoding(named name: String) -> String.Encoding? {
        let name = name.trimmingCharacters(in: .whitespaces).lowercased()
        if let number = codePageNames[name] { return encoding(windowsCodePage: number) }
        guard let prefix = ["ansi_", "dos"].first(where: { name.hasPrefix($0) }),
              let number = UInt32(name.dropFirst(prefix.count)) else { return nil }
        return encoding(windowsCodePage: number)
    }

    private static func encoding(windowsCodePage number: UInt32) -> String.Encoding? {
        let encoding = CFStringConvertWindowsCodepageToEncoding(number)
        guard encoding != kCFStringEncodingInvalidId, CFStringIsEncodingAvailable(encoding) else { return nil }
        let result = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
        // Leaves out UTF-16 and the like, in which no DXF can be written.
        return String(bytes: [UInt8(ascii: "A")], encoding: result) == "A" ? result : nil
    }
}

// MARK: - Escapes

extension DxfEncoding {
    /// The code pages that the digit after `\M+` stands for, from 1 on.
    private static let multibyteEncodings: [String.Encoding?] =
        [932, 950, 949, 1361, 936].map { encoding(windowsCodePage: $0) }

    /// An escape that makes no sense stays as it is.
    ///
    /// Works on the decoded text, because a byte of a two-byte character may look like a backslash.
    private static func expandEscapes(_ text: String) -> String {
        let backslash = UInt8(ascii: "\\")
        guard text.utf8.contains(backslash) else { return text }
        // In UTF-16 the two halves of a character outside the BMP, an escape each, come together.
        let units = Array(text.utf16)
        var result: [UInt16] = []
        result.reserveCapacity(units.count)
        var position = 0
        while position < units.count {
            if units[position] == UInt16(backslash), let escape = readEscape(units, at: position) {
                result.append(contentsOf: escape.characters)
                position += escape.length
            } else {
                result.append(units[position])
                position += 1
            }
        }
        return String(decoding: result, as: UTF16.self)
    }

    private static func readEscape(_ units: [UInt16], at start: Int) -> (characters: [UInt16], length: Int)? {
        guard units.count - start >= 7, units[start + 2] == UInt16(UInt8(ascii: "+")) else { return nil }
        switch units[start + 1] {
        case UInt16(UInt8(ascii: "U")):
            return readHex(units, at: start + 3).map { ([$0], 7) }
        case UInt16(UInt8(ascii: "M")):
            let index = Int(units[start + 3]) - Int(UInt8(ascii: "1"))
            guard multibyteEncodings.indices.contains(index), let encoding = multibyteEncodings[index],
                  let code = readHex(units, at: start + 4) else { return nil }
            let low = UInt8(truncatingIfNeeded: code), high = UInt8(truncatingIfNeeded: code >> 8)
            guard let text = String(bytes: high == 0 ? [low] : [high, low], encoding: encoding) else { return nil }
            return (Array(text.utf16), 8)
        default:
            return nil
        }
    }

    /// Four hexadecimal digits.
    private static func readHex(_ units: [UInt16], at start: Int) -> UInt16? {
        guard units.count - start >= 4 else { return nil }
        var value: UInt16 = 0
        for unit in units[start..<(start + 4)] {
            guard let digit = UInt8(exactly: unit).flatMap(hexDigit) else { return nil }
            value = value << 4 | UInt16(digit)
        }
        return value
    }
}
