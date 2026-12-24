import Foundation

/// The checksum used by ZIP (IEEE 802.3, reflected).
enum Crc32 {
    private static let table: [UInt32] = (0..<256).map { byte in
        (0..<8).reduce(UInt32(byte)) { value, _ in
            value & 1 == 0 ? value >> 1 : (value >> 1) ^ 0xEDB8_8320
        }
    }

    static func checksum(_ data: Data) -> UInt32 {
        table.withUnsafeBufferPointer { table in
            data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> UInt32 in
                var value = UInt32.max
                for byte in bytes {
                    value = (value >> 8) ^ table[Int(UInt8(truncatingIfNeeded: value) ^ byte)]
                }
                return ~value
            }
        }
    }
}
