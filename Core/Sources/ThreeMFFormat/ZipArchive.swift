import Compression
import Foundation

struct ZipLimits: Sendable {
    var maxEntries = 10_000
    /// Uncompressed, one entry.
    var maxEntryBytes = 512 * 1024 * 1024
    /// Uncompressed, all entries read so far.
    var maxTotalBytes = 1024 * 1024 * 1024
}

enum ZipError: Error, Equatable {
    case notZip
    case corrupt(String)
    case limitExceeded(String)
    case unsupported(String)
    case missing(String)
}

/// Reads entries of a ZIP archive held in (memory-mapped) data. The archive is not trusted:
/// every offset and size in it is checked before use.
///
/// An entry this reader cannot unpack is an error only when it is read, so that an odd entry
/// nobody asks for does not hide the rest.
struct ZipArchive: Sendable {
    /// In the order of the central directory: without a leading "/", with "/" for "\", otherwise
    /// as stored. Folders and entries with unsafe or very long names are left out.
    private(set) var entryNames: [String] = []

    private struct Entry {
        var flags: Int
        var method: Int
        var crc: UInt32
        var compressedSize: Int
        var size: Int
        var headerOffset: Int
        /// The values that should be in the extra field are not there.
        var isBroken = false
    }

    private let data: Data
    private let limits: ZipLimits
    private var entries: [String: Entry] = [:]
    private var totalBytes = 0

    init(data: Data, limits: ZipLimits = .init()) throws {
        self.data = data
        self.limits = limits
        let (names, entries) = try data.withUnsafeBytes { try Self.readDirectory($0, limits: limits) }
        entryNames = names
        self.entries = entries
    }

    /// Ignores case and a leading "/".
    func contains(_ name: String) -> Bool {
        find(name) != nil
    }

    /// Ignores case and a leading "/". The result may be a slice of the archive, so its indices
    /// do not have to start at zero.
    ///
    /// The entry counts towards `maxTotalBytes` even if it turns out to be corrupt, and every
    /// time it is read.
    mutating func read(_ name: String) throws -> Data {
        guard let entry = find(name) else { throw ZipError.missing(name) }
        if entry.isBroken { throw ZipError.corrupt("bad zip64 field") }
        if entry.flags & Zip.encryptedFlag != 0 { throw ZipError.unsupported("encryption") }
        guard entry.method == Zip.stored || entry.method == Zip.deflated else {
            throw ZipError.unsupported("compression method \(entry.method)")
        }
        guard entry.size <= limits.maxEntryBytes else { throw ZipError.limitExceeded("entry size") }
        guard entry.size <= limits.maxTotalBytes - totalBytes else { throw ZipError.limitExceeded("total size") }

        let content = try compressedContent(of: entry)
        totalBytes += entry.size
        let result: Data
        if entry.method == Zip.stored {
            guard entry.size == entry.compressedSize else { throw ZipError.corrupt("sizes of a stored entry differ") }
            result = content
        } else {
            // A guard against small archives that ask for gigabytes.
            guard entry.size <= Zip.maxDeflateRatio * (entry.compressedSize + 1) else {
                throw ZipError.corrupt("size too large for the compressed data")
            }
            result = try Self.inflate(content, size: entry.size)
        }
        guard Crc32.checksum(result) == entry.crc else { throw ZipError.corrupt("checksum mismatch") }
        return result
    }

    private func find(_ name: String) -> Entry? {
        Self.normalized(name).flatMap { entries[$0.lowercased()] }
    }

    /// The sizes come from the central directory: the local header may leave them out.
    private func compressedContent(of entry: Entry) throws -> Data {
        let start = try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Int in
            // The values may be as large as `Int` allows: no sums before they are compared.
            guard entry.headerOffset <= bytes.count,
                  let signature = bytes.uint32(at: entry.headerOffset),
                  let nameLength = bytes.uint16(at: entry.headerOffset + 26),
                  let extraLength = bytes.uint16(at: entry.headerOffset + 28)
            else { throw ZipError.corrupt("entry outside the file") }
            guard signature == Zip.localHeaderSignature else { throw ZipError.corrupt("bad local header") }
            return entry.headerOffset + Zip.localHeaderSize + nameLength + extraLength
        }
        guard start <= data.count, entry.compressedSize <= data.count - start else {
            throw ZipError.corrupt("entry outside the file")
        }
        let first = data.startIndex + start
        return data[first..<(first + entry.compressedSize)]
    }
}

private enum Zip {
    static let localHeaderSignature = 0x0403_4B50
    static let directoryEntrySignature = 0x0201_4B50
    static let endSignature = 0x0605_4B50
    static let zip64EndSignature = 0x0606_4B50
    static let zip64LocatorSignature = 0x0706_4B50

    static let localHeaderSize = 30
    static let directoryEntrySize = 46
    static let endSize = 22
    static let zip64EndSize = 56
    static let zip64LocatorSize = 20
    static let maxCommentSize = 0xFFFF

    /// In place of a value that is in a record of Zip64.
    static let zip64Mark = 0xFFFF_FFFF
    static let zip64CountMark = 0xFFFF
    static let zip64Field = 1
    static let encryptedFlag = 1
    static let stored = 0
    static let deflated = 8

    /// A match of 258 bytes takes at least two bits.
    static let maxDeflateRatio = 1032
    /// Far more than any real name has; the format allows 65,535 bytes.
    static let maxNameLength = 4096
}

// MARK: - Central directory

extension ZipArchive {
    private struct End {
        /// Where the directory must have ended.
        var position: Int
        var count: Int
        var directorySize: Int
        var directoryOffset: Int
    }

    private static func readEnd(_ bytes: UnsafeRawBufferPointer) throws -> End {
        guard let end = findEnd(bytes),
              let disk = bytes.uint16(at: end + 4),
              let directoryDisk = bytes.uint16(at: end + 6),
              let countOnDisk = bytes.uint16(at: end + 8),
              let count = bytes.uint16(at: end + 10),
              let directorySize = bytes.uint32(at: end + 12),
              let directoryOffset = bytes.uint32(at: end + 16)
        else { throw ZipError.notZip }

        let classic = End(
            position: end, count: count, directorySize: directorySize, directoryOffset: directoryOffset)
        let locator = end - Zip.zip64LocatorSize
        if count == Zip.zip64CountMark || directorySize == Zip.zip64Mark || directoryOffset == Zip.zip64Mark,
           bytes.uint32(at: locator) == Zip.zip64LocatorSignature {
            return try readZip64End(bytes, locator: locator, classic: classic)
        }
        guard disk == 0, directoryDisk == 0, countOnDisk == count else {
            throw ZipError.unsupported("multiple volumes")
        }
        return classic
    }

    /// Takes only the values that have a mark in the `classic` record.
    private static func readZip64End(
        _ bytes: UnsafeRawBufferPointer, locator: Int, classic: End
    ) throws -> End {
        guard let volumes = bytes.uint32(at: locator + 16), volumes <= 1 else {
            throw ZipError.unsupported("multiple volumes")
        }
        guard let end = bytes.uint64(at: locator + 8), end <= locator, locator - end >= Zip.zip64EndSize,
              bytes.uint32(at: end) == Zip.zip64EndSignature,
              let disk = bytes.uint32(at: end + 16),
              let directoryDisk = bytes.uint32(at: end + 20),
              let countOnDisk = bytes.uint64(at: end + 24),
              let count = bytes.uint64(at: end + 32),
              let directorySize = bytes.uint64(at: end + 40),
              let directoryOffset = bytes.uint64(at: end + 48)
        else { throw ZipError.corrupt("bad zip64 end record") }
        guard disk == 0, directoryDisk == 0, countOnDisk == count else {
            throw ZipError.unsupported("multiple volumes")
        }
        return End(
            position: end,
            count: classic.count == Zip.zip64CountMark ? count : classic.count,
            directorySize: classic.directorySize == Zip.zip64Mark ? directorySize : classic.directorySize,
            directoryOffset: classic.directoryOffset == Zip.zip64Mark ? directoryOffset : classic.directoryOffset)
    }

    private static func readDirectory(
        _ bytes: UnsafeRawBufferPointer, limits: ZipLimits
    ) throws -> (names: [String], entries: [String: Entry]) {
        let end = try readEnd(bytes)
        guard end.directoryOffset <= end.position, end.directorySize <= end.position - end.directoryOffset else {
            throw ZipError.corrupt("central directory outside the file")
        }
        let count = end.count
        guard count <= limits.maxEntries else { throw ZipError.limitExceeded("number of entries") }

        let directory = UnsafeRawBufferPointer(
            rebasing: bytes[end.directoryOffset..<(end.directoryOffset + end.directorySize)])
        var names: [String] = []
        var entries: [String: Entry] = [:]
        names.reserveCapacity(count)
        entries.reserveCapacity(count)
        var position = 0
        for _ in 0..<count {
            let (rawName, entry, next) = try readDirectoryEntry(directory, at: position)
            position = next
            guard rawName.count <= Zip.maxNameLength,
                  let name = normalized(decode(rawName)), name.utf8.last != UInt8(ascii: "/") else { continue }
            let key = name.lowercased()
            // The first of entries with the same name wins.
            guard entries[key] == nil else { continue }
            entries[key] = entry
            names.append(name)
        }
        if directory.uint32(at: position) == Zip.directoryEntrySignature {
            throw ZipError.corrupt("more entries than declared")
        }
        return (names, entries)
    }

    /// The offset of the end-of-central-directory record. An archive comment may follow the record.
    private static func findEnd(_ bytes: UnsafeRawBufferPointer) -> Int? {
        let last = bytes.count - Zip.endSize
        guard last >= 0 else { return nil }
        for offset in stride(from: last, through: max(0, last - Zip.maxCommentSize), by: -1)
        where bytes.uint32(at: offset) == Zip.endSignature {
            // The signature may also occur inside the comment.
            if let commentLength = bytes.uint16(at: offset + 20), commentLength <= last - offset { return offset }
        }
        return nil
    }

    private static func readDirectoryEntry(
        _ directory: UnsafeRawBufferPointer, at position: Int
    ) throws -> (name: UnsafeRawBufferPointer, entry: Entry, next: Int) {
        guard position <= directory.count, directory.count - position >= Zip.directoryEntrySize,
              directory.uint32(at: position) == Zip.directoryEntrySignature,
              let flags = directory.uint16(at: position + 8),
              let method = directory.uint16(at: position + 10),
              let crc = directory.uint32(at: position + 16),
              let compressedSize = directory.uint32(at: position + 20),
              let size = directory.uint32(at: position + 24),
              let nameLength = directory.uint16(at: position + 28),
              let extraLength = directory.uint16(at: position + 30),
              let commentLength = directory.uint16(at: position + 32),
              let headerOffset = directory.uint32(at: position + 42)
        else { throw ZipError.corrupt("bad central directory entry") }

        let nameStart = position + Zip.directoryEntrySize
        guard nameLength + extraLength + commentLength <= directory.count - nameStart else {
            throw ZipError.corrupt("truncated central directory")
        }
        var entry = Entry(
            flags: flags, method: method, crc: UInt32(truncatingIfNeeded: crc),
            compressedSize: compressedSize, size: size, headerOffset: headerOffset)
        let extraStart = nameStart + nameLength
        entry.isBroken = !readZip64Field(
            UnsafeRawBufferPointer(rebasing: directory[extraStart..<(extraStart + extraLength)]), into: &entry)
        return (
            UnsafeRawBufferPointer(rebasing: directory[nameStart..<(nameStart + nameLength)]),
            entry,
            nameStart + nameLength + extraLength + commentLength
        )
    }

    /// Replaces the values of `entry` that have a mark. False if one of them is not in `extra`.
    private static func readZip64Field(_ extra: UnsafeRawBufferPointer, into entry: inout Entry) -> Bool {
        // The order is that of the values in the field; those without a mark are left out there.
        let marked = [\Entry.size, \.compressedSize, \.headerOffset].filter { entry[keyPath: $0] == Zip.zip64Mark }
        // Some writers fill the extra field with anything, so it is not looked at without need.
        if marked.isEmpty { return true }

        var position = 0
        while let id = extra.uint16(at: position), let length = extra.uint16(at: position + 2) {
            let content = position + 4
            guard length <= extra.count - content else { return false }
            if id == Zip.zip64Field {
                guard marked.count * 8 <= length else { return false }
                for (i, value) in marked.enumerated() {
                    guard let number = extra.uint64(at: content + 8 * i) else { return false }
                    entry[keyPath: value] = number
                }
                return true
            }
            position = content + length
        }
        return false
    }

    /// Many writers store UTF-8 without setting the flag for it, so the flag is not looked at.
    private static func decode(_ name: UnsafeRawBufferPointer) -> String {
        // Any bytes are valid Latin-1.
        String(bytes: name, encoding: .utf8) ?? String(bytes: name, encoding: .isoLatin1) ?? ""
    }

    /// Nil if the name is empty, has a ".." component or a NUL, or is still absolute without its
    /// leading "/".
    ///
    /// Works on bytes: a combining mark after "/" makes one `Character` with it, which would hide
    /// the separator from a search in the string.
    private static func normalized(_ name: String) -> String? {
        let slash = UInt8(ascii: "/"), backslash = UInt8(ascii: "\\"), dot = UInt8(ascii: ".")
        var bytes = name.utf8.map { $0 == backslash ? slash : $0 }
        if bytes.first == slash { bytes.removeFirst() }
        guard let first = bytes.first, first != slash, !bytes.contains(0),
              !bytes.split(separator: slash).contains(where: { $0.elementsEqual([dot, dot]) })
        else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }
}

// MARK: - Deflate

extension ZipArchive {
    /// Unpacks a raw deflate stream of exactly `size` bytes. The output never grows past that.
    private static func inflate(_ content: Data, size: Int) throws -> Data {
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        // Takes the byte that a stream longer than declared goes on with.
        let spare = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { spare.deallocate() }

        // What is called ZLIB here is raw deflate, without the header of zlib.
        let status = compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard status == COMPRESSION_STATUS_OK else { throw ZipError.corrupt("cannot start unpacking") }
        defer { compression_stream_destroy(stream) }

        var output = Data(count: size)
        try output.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) in
            try content.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
                guard let input = source.bindMemory(to: UInt8.self).baseAddress else {
                    throw ZipError.corrupt("empty deflate stream")
                }
                stream.pointee.src_ptr = input
                stream.pointee.src_size = source.count
                // There is no address if the declared size is zero.
                stream.pointee.dst_ptr = target.bindMemory(to: UInt8.self).baseAddress ?? spare
                stream.pointee.dst_size = target.count
                try unpack(stream, spare: spare)
            }
        }
        return output
    }

    private static func unpack(
        _ stream: UnsafeMutablePointer<compression_stream>, spare: UnsafeMutablePointer<UInt8>
    ) throws {
        var isOutputFull = false
        while true {
            if stream.pointee.dst_size == 0 {
                if isOutputFull { throw ZipError.corrupt("entry larger than declared") }
                // The end of the stream may still have to be read, which takes room for output.
                isOutputFull = true
                stream.pointee.dst_ptr = spare
                stream.pointee.dst_size = 1
            }
            let sourceLeft = stream.pointee.src_size, targetLeft = stream.pointee.dst_size
            let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
            if status == COMPRESSION_STATUS_END {
                guard stream.pointee.dst_size == (isOutputFull ? 1 : 0) else {
                    throw ZipError.corrupt("entry size differs from declared")
                }
                return
            }
            guard status == COMPRESSION_STATUS_OK,
                  stream.pointee.src_size != sourceLeft || stream.pointee.dst_size != targetLeft
            else { throw ZipError.corrupt("bad deflate stream") }
        }
    }
}

// MARK: - Little-endian fields

private extension UnsafeRawBufferPointer {
    /// Nil if the field is not completely inside the buffer.
    func uint16(at offset: Int) -> Int? {
        guard offset >= 0, count >= 2, offset <= count - 2 else { return nil }
        return Int(UInt16(littleEndian: loadUnaligned(fromByteOffset: offset, as: UInt16.self)))
    }

    /// Nil if the field is not completely inside the buffer.
    func uint32(at offset: Int) -> Int? {
        guard offset >= 0, count >= 4, offset <= count - 4 else { return nil }
        return Int(UInt32(littleEndian: loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
    }

    /// Nil if the field is not completely inside the buffer, or does not fit in `Int`.
    func uint64(at offset: Int) -> Int? {
        guard offset >= 0, count >= 8, offset <= count - 8 else { return nil }
        return Int(exactly: UInt64(littleEndian: loadUnaligned(fromByteOffset: offset, as: UInt64.self)))
    }
}
