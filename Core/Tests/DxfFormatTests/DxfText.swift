import Foundation

/// A text DXF with the given pairs, in UTF-8.
func dxf(_ pairs: [(Int, String)], lineEnding: String = "\r\n") -> Data {
    var text = ""
    for (code, value) in pairs {
        text += "\(code)" + lineEnding + value + lineEnding
    }
    return Data(text.utf8)
}

/// A value of a binary DXF. The case decides how it is written, whatever the group code asks for.
enum DxfTestValue {
    case text(String)
    case bool(Bool)
    case int16(Int16)
    case int32(Int32)
    case int64(Int64)
    case real(Double)
    /// At most 255 bytes.
    case chunk(Data)
}

/// A binary DXF with two-byte group codes, as written since AC1012.
func binaryDxf(_ pairs: [(Int, DxfTestValue)]) -> Data {
    binaryDxf(pairs, oneByteCodes: false)
}

/// With `oneByteCodes` the group codes are those of R12: one byte, or 255 and two bytes.
func binaryDxf(_ pairs: [(Int, DxfTestValue)], oneByteCodes: Bool) -> Data {
    var data = Data("AutoCAD Binary DXF\r\n\u{1A}\0".utf8)
    func append(_ value: some FixedWidthInteger) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    for (code, value) in pairs {
        if oneByteCodes, code < 255 {
            append(UInt8(code))
        } else {
            if oneByteCodes { append(UInt8(255)) }
            append(Int16(code))
        }
        switch value {
        case .text(let text):
            data.append(contentsOf: Array(text.utf8))
            append(UInt8(0))
        case .bool(let flag): append(UInt8(flag ? 1 : 0))
        case .int16(let number): append(number)
        case .int32(let number): append(number)
        case .int64(let number): append(number)
        case .real(let number): append(number.bitPattern)
        case .chunk(let chunk):
            append(UInt8(chunk.count))
            data.append(chunk)
        }
    }
    return data
}
