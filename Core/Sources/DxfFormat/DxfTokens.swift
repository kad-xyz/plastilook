import Foundation

public enum DxfError: Error, Equatable {
    case wrongFormat, damaged, cancelled
}

/// Millions of them may be kept, so it is laid out to take 24 bytes.
struct DxfPair: Equatable {
    var value: DxfValue
    /// Codes take two bytes at most.
    private var shortCode: Int16

    init(code: Int, value: DxfValue) {
        self.value = value
        shortCode = Int16(truncatingIfNeeded: code)
    }

    var code: Int { Int(shortCode) }
}

enum DxfValue: Equatable {
    /// Bytes of `DxfTokens.data`, not decoded: see `DxfEncoding`.
    case text(Range<Int>)
    case integer(Int64)
    /// Always finite.
    case real(Double)
    case binary(Data)
    /// A number or a binary chunk that cannot be read.
    case invalid
}

/// Reads the pairs of a text or binary DXF one by one. The file is not trusted: nothing is read
/// outside of it, and a value takes no more memory than it has bytes in the file.
struct DxfTokens {
    /// The file; its indices start at zero.
    let data: Data
    let isBinary: Bool
    /// Only in a binary file: group codes take one byte, as in R12, not two.
    private let hasOneByteCodes: Bool
    private var position: Int

    /// Throws `DxfError.wrongFormat` if the data is neither a text nor a binary DXF.
    init(_ data: Data) throws {
        self.data = data.startIndex == 0 ? data : Data(data)
        let start = try self.data.withUnsafeBytes { try Self.findStart($0) }
        isBinary = start.isBinary
        hasOneByteCodes = start.hasOneByteCodes
        position = start.position
    }

    /// Nil at the end of the data; a pair cut in the middle counts as the end. Comments are skipped.
    ///
    /// Throws `DxfError.damaged` if there is no group code where one must be. The stream is over
    /// after that.
    mutating func next() throws -> DxfPair? {
        // A copy, because `data` is in use while the closure runs.
        var position = position
        defer { self.position = position }
        let isBinary = isBinary, hasOneByteCodes = hasOneByteCodes
        return try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> DxfPair? in
            while true {
                let pair = try isBinary
                    ? Self.readBinaryPair(bytes, at: &position, hasOneByteCodes: hasOneByteCodes)
                    : Self.readTextPair(bytes, at: &position)
                guard let pair else {
                    position = bytes.count
                    return nil
                }
                if pair.code != Dxf.commentCode { return pair }
            }
        }
    }
}

private enum Dxf {
    static let binarySignature = Array("AutoCAD Binary DXF\r\n\u{1A}\0".utf8)
    static let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]
    static let commentCode = 999
    static let maxCode = 1071
    /// In place of a one-byte group code: the code is in the two bytes that follow.
    static let longCodeMark: UInt8 = 255
    /// Far more than any real number has.
    static let maxNumberLength = 1024

    /// The powers of ten that `Double` holds exactly.
    static let powersOfTen: [Double] = [
        1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11,
        1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
    ]
}

/// The type of a value, which follows from its group code.
private enum ValueType {
    case text, boolean, int16, int32, int64, real, binary

    init(code: Int) {
        switch code {
        case 10...59, 110...149, 210...239, 460...469, 1010...1059: self = .real
        case 60...79, 170...179, 270...289, 370...389, 400...409, 1060...1070: self = .int16
        case 90...99, 420...429, 440...459, 1071: self = .int32
        case 160...169: self = .int64
        case 290...299: self = .boolean
        case 310...319, 1004: self = .binary
        default: self = .text
        }
    }
}

extension DxfTokens {
    private struct Start {
        var isBinary: Bool
        var hasOneByteCodes = false
        var position: Int
    }

    private static func findStart(_ bytes: UnsafeRawBufferPointer) throws -> Start {
        if bytes.starts(with: Dxf.binarySignature) {
            let first = Dxf.binarySignature.count
            // The first pair is (0, "SECTION"): a two-byte code gives two zeros, a one-byte code one.
            // Should a comment come first, its code 999 takes the mark if codes take one byte.
            let hasOneByteCodes = first + 1 < bytes.count
                && (bytes[first] == Dxf.longCodeMark || (bytes[first] == 0 && bytes[first + 1] != 0))
            return Start(isBinary: true, hasOneByteCodes: hasOneByteCodes, position: first)
        }
        var position = bytes.starts(with: Dxf.byteOrderMark) ? Dxf.byteOrderMark.count : 0
        while true {
            let start = position
            guard let line = readLine(bytes, at: &position) else { throw DxfError.wrongFormat }
            let field = trim(bytes, line)
            if field.isEmpty { continue }
            guard let code = parseInteger(bytes, field), (0...Int64(Dxf.maxCode)).contains(code) else {
                throw DxfError.wrongFormat
            }
            return Start(isBinary: false, position: start)
        }
    }
}

// MARK: - Text

extension DxfTokens {
    private static func readTextPair(_ bytes: UnsafeRawBufferPointer, at position: inout Int) throws -> DxfPair? {
        guard let codeLine = readLine(bytes, at: &position) else { return nil }
        guard let code = parseInteger(bytes, trim(bytes, codeLine)).flatMap({ Int16(exactly: $0) }) else {
            // Empty lines and a Ctrl-Z may follow the last pair.
            let isEnd = bytes[codeLine.lowerBound...].allSatisfy { $0 <= UInt8(ascii: " ") }
            position = bytes.count
            if isEnd { return nil }
            throw DxfError.damaged
        }
        guard let line = readLine(bytes, at: &position) else { return nil }
        return DxfPair(code: Int(code), value: parse(bytes, line, code: Int(code)))
    }

    /// The line without its end, which is CR LF, LF or CR. Nil at the end of the data.
    private static func readLine(_ bytes: UnsafeRawBufferPointer, at position: inout Int) -> Range<Int>? {
        let lf = UInt8(ascii: "\n"), cr = UInt8(ascii: "\r")
        let start = position
        guard start < bytes.count else { return nil }
        var end = start
        while end < bytes.count, bytes[end] != lf, bytes[end] != cr { end += 1 }
        position = end
        if position < bytes.count {
            position += 1
            if bytes[end] == cr, position < bytes.count, bytes[position] == lf { position += 1 }
        }
        return start..<end
    }

    private static func parse(_ bytes: UnsafeRawBufferPointer, _ line: Range<Int>, code: Int) -> DxfValue {
        switch ValueType(code: code) {
        case .text:
            // These hold the text of a drawing, long ones in chunks: a space at the end of a chunk
            // is one between words.
            return .text(code == 1 || code == 3 ? line : trim(bytes, line))
        case .boolean, .int16, .int32, .int64:
            return parseInteger(bytes, trim(bytes, line)).map(DxfValue.integer) ?? .invalid
        case .real:
            return parseReal(bytes, trim(bytes, line)).map(DxfValue.real) ?? .invalid
        case .binary:
            return parseHex(bytes, trim(bytes, line)).map(DxfValue.binary) ?? .invalid
        }
    }

    /// Without the spaces and tabs around.
    private static func trim(_ bytes: UnsafeRawBufferPointer, _ range: Range<Int>) -> Range<Int> {
        let space = UInt8(ascii: " "), tab = UInt8(ascii: "\t")
        var start = range.lowerBound, end = range.upperBound
        while start < end, bytes[start] == space || bytes[start] == tab { start += 1 }
        while start < end, bytes[end - 1] == space || bytes[end - 1] == tab { end -= 1 }
        return start..<end
    }

    private static func decimalDigit(_ byte: UInt8) -> UInt8? {
        let value = byte &- UInt8(ascii: "0")
        return value < 10 ? value : nil
    }

    /// Steps over a sign, if there is one. True if it is a minus.
    private static func skipSign(_ bytes: UnsafeRawBufferPointer, at position: inout Int, end: Int) -> Bool {
        guard position < end else { return false }
        let isNegative = bytes[position] == UInt8(ascii: "-")
        if isNegative || bytes[position] == UInt8(ascii: "+") { position += 1 }
        return isNegative
    }

    private static func parseInteger(_ bytes: UnsafeRawBufferPointer, _ field: Range<Int>) -> Int64? {
        var position = field.lowerBound
        let isNegative = skipSign(bytes, at: &position, end: field.upperBound)
        guard position < field.upperBound else { return nil }
        var value: Int64 = 0
        while position < field.upperBound {
            guard let digit = decimalDigit(bytes[position]) else { return nil }
            let (product, overflow) = value.multipliedReportingOverflow(by: 10)
            let (sum, carry) = product.addingReportingOverflow(Int64(digit))
            if overflow || carry { return nil }
            value = sum
            position += 1
        }
        return isNegative ? -value : value
    }

    /// Nil if the field is not a decimal number or is too large.
    private static func parseReal(_ bytes: UnsafeRawBufferPointer, _ field: Range<Int>) -> Double? {
        guard field.count <= Dxf.maxNumberLength else { return nil }
        let end = field.upperBound
        var position = field.lowerBound
        let isNegative = skipSign(bytes, at: &position, end: end)

        var mantissa: Int64 = 0, power = 0
        var hasDigits = false, hasPoint = false, isExact = true
        while position < end {
            if let digit = decimalDigit(bytes[position]) {
                hasDigits = true
                // One more digit still fits in the 53 bits of `Double`.
                if mantissa < 900_000_000_000_000 {
                    mantissa = mantissa * 10 + Int64(digit)
                    if hasPoint { power -= 1 }
                } else {
                    isExact = false
                }
            } else if bytes[position] == UInt8(ascii: "."), !hasPoint {
                hasPoint = true
            } else {
                break
            }
            position += 1
        }
        guard hasDigits else { return nil }

        if position < end {
            guard bytes[position] == UInt8(ascii: "e") || bytes[position] == UInt8(ascii: "E") else { return nil }
            position += 1
            let isPowerNegative = skipSign(bytes, at: &position, end: end)
            guard position < end else { return nil }
            var exponent = 0
            while position < end {
                guard let digit = decimalDigit(bytes[position]) else { return nil }
                // Far past the range of `Double`, the exact value does not matter.
                if exponent < 100_000 { exponent = exponent * 10 + Int(digit) }
                position += 1
            }
            power += isPowerNegative ? -exponent : exponent
        }

        // One operation on two exact numbers is rounded correctly. This is most of the numbers.
        if isExact, abs(power) < Dxf.powersOfTen.count {
            let scale = Dxf.powersOfTen[abs(power)]
            let value = power < 0 ? Double(mantissa) / scale : Double(mantissa) * scale
            return isNegative ? -value : value
        }
        // Rare enough for a string of its own. A number out of range gives infinity or nil.
        guard let value = Double(String(decoding: bytes[field], as: UTF8.self)), value.isFinite else { return nil }
        return value
    }

    private static func parseHex(_ bytes: UnsafeRawBufferPointer, _ field: Range<Int>) -> Data? {
        guard field.count.isMultiple(of: 2) else { return nil }
        var result = Data(capacity: field.count / 2)
        for i in stride(from: field.lowerBound, to: field.upperBound, by: 2) {
            guard let high = hexDigit(bytes[i]), let low = hexDigit(bytes[i + 1]) else { return nil }
            result.append(high << 4 | low)
        }
        return result
    }
}

/// The value of an ASCII hexadecimal digit.
func hexDigit(_ byte: UInt8) -> UInt8? {
    switch byte {
    case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
    case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
    case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
    default: nil
    }
}

// MARK: - Binary

extension DxfTokens {
    /// Nil if the pair is not completely inside the data.
    private static func readBinaryPair(
        _ bytes: UnsafeRawBufferPointer, at position: inout Int, hasOneByteCodes: Bool
    ) -> DxfPair? {
        let code: Int
        if hasOneByteCodes {
            guard let short = readInteger(UInt8.self, bytes, at: &position) else { return nil }
            if short == Dxf.longCodeMark {
                guard let long = readInteger(Int16.self, bytes, at: &position) else { return nil }
                code = Int(long)
            } else {
                code = Int(short)
            }
        } else {
            guard let long = readInteger(Int16.self, bytes, at: &position) else { return nil }
            code = Int(long)
        }
        return readBinaryValue(bytes, at: &position, code: code).map { DxfPair(code: code, value: $0) }
    }

    private static func readBinaryValue(
        _ bytes: UnsafeRawBufferPointer, at position: inout Int, code: Int
    ) -> DxfValue? {
        switch ValueType(code: code) {
        case .text:
            let start = position
            var end = start
            while end < bytes.count, bytes[end] != 0 { end += 1 }
            guard end < bytes.count else { return nil }
            position = end + 1
            return .text(start..<end)
        case .boolean:
            return readInteger(UInt8.self, bytes, at: &position).map { .integer(Int64($0)) }
        case .int16:
            return readInteger(Int16.self, bytes, at: &position).map { .integer(Int64($0)) }
        case .int32:
            return readInteger(Int32.self, bytes, at: &position).map { .integer(Int64($0)) }
        case .int64:
            return readInteger(Int64.self, bytes, at: &position).map { .integer($0) }
        case .real:
            guard let bits = readInteger(UInt64.self, bytes, at: &position) else { return nil }
            let value = Double(bitPattern: bits)
            return value.isFinite ? .real(value) : .invalid
        case .binary:
            guard let length = readInteger(UInt8.self, bytes, at: &position),
                  Int(length) <= bytes.count - position else { return nil }
            let start = position
            position += Int(length)
            return .binary(Data(bytes[start..<position]))
        }
    }

    /// A little-endian number. Nil if it is not completely inside the data.
    private static func readInteger<T: FixedWidthInteger & BitwiseCopyable>(
        _ type: T.Type, _ bytes: UnsafeRawBufferPointer, at position: inout Int
    ) -> T? {
        let size = MemoryLayout<T>.size
        guard position <= bytes.count, bytes.count - position >= size else { return nil }
        defer { position += size }
        return T(littleEndian: bytes.loadUnaligned(fromByteOffset: position, as: T.self))
    }
}
