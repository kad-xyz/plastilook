import Compression
import Foundation
@testable import ThreeMFFormat

/// Builds ZIP archives in memory, correct ones and, with `Overrides`, broken ones:
///
///     let archive = ZipWriter()
///         .add(name: "3D/3dmodel.model", data: xml)
///         .add(name: "Metadata/thumbnail.png", data: png, method: .stored)
///         .build()
struct ZipWriter {
    enum Method: UInt16 {
        case stored = 0
        case deflated = 8
    }

    /// What the headers of an entry say instead of the truth.
    struct Overrides {
        /// Bytes of the name, for names that are not UTF-8.
        var name: [UInt8]?
        var flags: UInt16?
        var method: UInt16?
        var crc: UInt32?
        var compressedSize: UInt32?
        var size: UInt32?
        /// Where the central directory says the local header is.
        var headerOffset: UInt32?
        /// The extra field of the local header only: the central directory has none.
        var localExtra = Data()
        /// Replaces the whole entry of the central directory, name included.
        var directoryEntry: Data?
    }

    /// The number of entries in the end record, instead of the real one.
    var entryCount: UInt16?
    var comment = Data()

    private struct Entry {
        var name: String
        var data: Data
        var method: Method
        var overrides: Overrides
    }

    private var entries: [Entry] = []

    init(entryCount: UInt16? = nil, comment: Data = Data()) {
        self.entryCount = entryCount
        self.comment = comment
    }

    /// Returns a writer with one more entry.
    func add(
        name: String, data: Data, method: Method = .deflated, overrides: Overrides = Overrides()
    ) -> ZipWriter {
        var result = self
        result.entries.append(Entry(name: name, data: data, method: method, overrides: overrides))
        return result
    }

    func build() -> Data {
        var archive = Data()
        var directory = Data()
        for entry in entries {
            let overrides = entry.overrides
            let name = overrides.name ?? Array(entry.name.utf8)
            let content = entry.method == .stored ? entry.data : Self.deflate(entry.data)
            let headerOffset = overrides.headerOffset ?? UInt32(archive.count)

            // The fields that both headers have, in the same order.
            var common = Data()
            common.append(littleEndian: overrides.flags ?? 0x0800)  // the name is UTF-8
            common.append(littleEndian: overrides.method ?? entry.method.rawValue)
            common.append(littleEndian: UInt32(0))  // time and date
            common.append(littleEndian: overrides.crc ?? Crc32.checksum(entry.data))
            common.append(littleEndian: overrides.compressedSize ?? UInt32(content.count))
            common.append(littleEndian: overrides.size ?? UInt32(entry.data.count))
            common.append(littleEndian: UInt16(name.count))

            archive.append(littleEndian: UInt32(0x0403_4B50))
            archive.append(littleEndian: UInt16(20))  // version needed
            archive.append(common)
            archive.append(littleEndian: UInt16(overrides.localExtra.count))
            archive.append(contentsOf: name)
            archive.append(overrides.localExtra)
            archive.append(content)

            if let replacement = overrides.directoryEntry {
                directory.append(replacement)
                continue
            }
            directory.append(littleEndian: UInt32(0x0201_4B50))
            directory.append(littleEndian: UInt16(20))  // version made by
            directory.append(littleEndian: UInt16(20))  // version needed
            directory.append(common)
            directory.append(Data(count: 12))  // extra, comment, disk, attributes
            directory.append(littleEndian: headerOffset)
            directory.append(contentsOf: name)
        }

        let directoryOffset = UInt32(archive.count)
        let count = entryCount ?? UInt16(entries.count)
        archive.append(directory)
        archive.append(littleEndian: UInt32(0x0605_4B50))
        archive.append(littleEndian: UInt32(0))  // disks
        archive.append(littleEndian: count)
        archive.append(littleEndian: count)
        archive.append(littleEndian: UInt32(directory.count))
        archive.append(littleEndian: directoryOffset)
        archive.append(littleEndian: UInt16(comment.count))
        archive.append(comment)
        return archive
    }

    private static func deflate(_ data: Data) -> Data {
        // An empty stream: one final block with nothing but its end.
        if data.isEmpty { return Data([0x03, 0x00]) }
        // Data that does not compress grows a little.
        let capacity = data.count + data.count / 100 + 1024
        var output = Data(count: capacity)
        let count = output.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
                guard let to = target.bindMemory(to: UInt8.self).baseAddress,
                      let from = source.bindMemory(to: UInt8.self).baseAddress
                else { return 0 }
                return compression_encode_buffer(to, capacity, from, source.count, nil, COMPRESSION_ZLIB)
            }
        }
        precondition(count > 0, "cannot deflate")
        return Data(output.prefix(count))
    }
}

private extension Data {
    mutating func append<T: FixedWidthInteger>(littleEndian value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
