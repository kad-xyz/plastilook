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
        /// Only for `isZip64`: the real values are in the extra field there.
        var size64: UInt64?
        var compressedSize64: UInt64?
        var headerOffset64: UInt64?
        /// Only for `isZip64`: the whole extra field of the central directory.
        var directoryExtra: Data?
        /// Replaces the whole entry of the central directory, name included.
        var directoryEntry: Data?
    }

    /// The number of entries in the end record, instead of the real one.
    var entryCount: UInt16?
    var comment = Data()
    /// The way lib3mf writes every file: marks instead of the sizes and offsets of all entries and
    /// of the offset of the directory, and the values in the records of Zip64. The number of
    /// entries and the size of the directory are in the classic end record too.
    var isZip64 = false
    /// Only for `isZip64`: marks for the number of entries and the size of the directory as well.
    var isEndAllMarked = false
    /// What the records of Zip64 say instead of the truth. The first two are only looked at with
    /// `isEndAllMarked`.
    var entryCount64: UInt64?
    var directorySize64: UInt64?
    var directoryOffset64: UInt64?
    var recordOffset64: UInt64?
    var volumes: UInt32 = 1

    private struct Entry {
        var name: String
        var data: Data
        var method: Method
        var overrides: Overrides
    }

    private var entries: [Entry] = []

    init(entryCount: UInt16? = nil, comment: Data = Data(), isZip64: Bool = false, isEndAllMarked: Bool = false) {
        self.entryCount = entryCount
        self.comment = comment
        self.isZip64 = isZip64
        self.isEndAllMarked = isEndAllMarked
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
            let headerOffset = overrides.headerOffset ?? (isZip64 ? .max : UInt32(archive.count))
            // Size, compressed size, and for the central directory the offset.
            var sizes = Data()
            sizes.append(littleEndian: overrides.size64 ?? UInt64(entry.data.count))
            sizes.append(littleEndian: overrides.compressedSize64 ?? UInt64(content.count))
            var offset = Data()
            offset.append(littleEndian: overrides.headerOffset64 ?? UInt64(archive.count))
            let localExtra = overrides.localExtra + (isZip64 ? Self.zip64Extra(sizes) : Data())
            let directoryExtra = isZip64 ? overrides.directoryExtra ?? Self.zip64Extra(sizes + offset) : Data()

            // The fields that both headers have, in the same order.
            var common = Data()
            common.append(littleEndian: overrides.flags ?? 0x0800)  // the name is UTF-8
            common.append(littleEndian: overrides.method ?? entry.method.rawValue)
            common.append(littleEndian: UInt32(0))  // time and date
            common.append(littleEndian: overrides.crc ?? Crc32.checksum(entry.data))
            common.append(littleEndian: overrides.compressedSize ?? (isZip64 ? .max : UInt32(content.count)))
            common.append(littleEndian: overrides.size ?? (isZip64 ? .max : UInt32(entry.data.count)))
            common.append(littleEndian: UInt16(name.count))

            archive.append(littleEndian: UInt32(0x0403_4B50))
            archive.append(littleEndian: UInt16(20))  // version needed
            archive.append(common)
            archive.append(littleEndian: UInt16(localExtra.count))
            archive.append(contentsOf: name)
            archive.append(localExtra)
            archive.append(content)

            if let replacement = overrides.directoryEntry {
                directory.append(replacement)
                continue
            }
            directory.append(littleEndian: UInt32(0x0201_4B50))
            directory.append(littleEndian: UInt16(20))  // version made by
            directory.append(littleEndian: UInt16(20))  // version needed
            directory.append(common)
            directory.append(littleEndian: UInt16(directoryExtra.count))
            directory.append(Data(count: 10))  // comment, disk, attributes
            directory.append(littleEndian: headerOffset)
            directory.append(contentsOf: name)
            directory.append(directoryExtra)
        }

        let directoryOffset = isZip64 ? .max : UInt32(archive.count)
        let count = entryCount ?? (isEndAllMarked ? .max : UInt16(entries.count))
        let zip64End = isZip64 ? zip64End(directoryOffset: archive.count, directorySize: directory.count) : Data()
        archive.append(directory)
        archive.append(zip64End)
        archive.append(littleEndian: UInt32(0x0605_4B50))
        archive.append(littleEndian: UInt32(0))  // disks
        archive.append(littleEndian: count)
        archive.append(littleEndian: count)
        archive.append(littleEndian: isEndAllMarked ? .max : UInt32(directory.count))
        archive.append(littleEndian: directoryOffset)
        archive.append(littleEndian: UInt16(comment.count))
        archive.append(comment)
        return archive
    }

    /// The extra field 0x0001.
    private static func zip64Extra(_ values: Data) -> Data {
        var field = Data()
        field.append(littleEndian: UInt16(1))
        field.append(littleEndian: UInt16(values.count))
        return field + values
    }

    /// The end record of Zip64 and its locator.
    private func zip64End(directoryOffset: Int, directorySize: Int) -> Data {
        var end = Data()
        end.append(littleEndian: UInt32(0x0606_4B50))
        end.append(littleEndian: UInt64(44))  // what follows
        end.append(littleEndian: UInt16(45))  // version made by
        end.append(littleEndian: UInt16(45))  // version needed
        end.append(littleEndian: UInt64(0))  // disks
        for _ in 0..<2 { end.append(littleEndian: entryCount64 ?? UInt64(entries.count)) }
        end.append(littleEndian: directorySize64 ?? UInt64(directorySize))
        end.append(littleEndian: directoryOffset64 ?? UInt64(directoryOffset))

        end.append(littleEndian: UInt32(0x0706_4B50))
        end.append(littleEndian: UInt32(0))  // disk
        end.append(littleEndian: recordOffset64 ?? UInt64(directoryOffset + directorySize))
        end.append(littleEndian: volumes)
        return end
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
