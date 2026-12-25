import Foundation

/// The outer layer of the file: an 18-byte header followed by chunks.
struct Container {
    private static let magic = Array("plasticity".utf8)
    private static let headerSize = 18
    private static let chunkHeaderSize = 8
    /// Three chunks are expected. The bound keeps a file full of empty chunks from costing time.
    private static let maxChunks = 1024

    private enum ChunkType {
        static let json: UInt32 = 0x4E4F_534A   // "JSON"
        static let bin: UInt32 = 0x004E_4942    // "BIN\0"
        static let thumbnail: UInt32 = 0x424D_4854   // "THMB"
    }

    let json: Data
    /// Whatever is present of the binary buffer; empty if there is none.
    let bin: Data
    let thumbnail: Data?
    let problems: [PlasticitySkipped]

    init(_ data: Data) throws {
        guard Self.magic.starts(with: data.prefix(Self.magic.count)) else {
            throw PlasticityError.notPlasticity
        }
        guard data.count >= Self.headerSize,
              let version = data.littleEndianUInt32(at: 10),
              let declaredSize = data.littleEndianUInt32(at: 14) else {
            throw PlasticityError.truncated
        }
        guard version == 1 else {
            throw PlasticityError.unsupportedContainerVersion(version)
        }

        var json: Data?
        var bin = Data()
        var thumbnail: Data?
        var problems: [PlasticitySkipped] = []

        var offset = Self.headerSize
        var chunkCount = 0
        while data.count - offset >= Self.chunkHeaderSize,
              let declaredLength = data.littleEndianUInt32(at: offset),
              let type = data.littleEndianUInt32(at: offset + 4) {
            chunkCount += 1
            guard chunkCount <= Self.maxChunks else {
                throw PlasticityError.corrupt("too many chunks")
            }
            offset += Self.chunkHeaderSize
            let available = data.count - offset
            let isComplete = UInt64(declaredLength) <= UInt64(available)
            let length = isComplete ? Int(declaredLength) : available
            let body = data.slice(offset: offset, count: length)
            offset += length

            switch type {
            case ChunkType.json:
                guard isComplete else { throw PlasticityError.truncated }
                json = body
            case ChunkType.bin:
                // The meshes that lie within the available part are still readable.
                bin = body
                if !isComplete {
                    problems.append(PlasticitySkipped(name: nil, reason: "the BIN chunk is truncated"))
                }
            case ChunkType.thumbnail:
                if isComplete {
                    thumbnail = Data(body)
                } else {
                    problems.append(PlasticitySkipped(name: nil, reason: "the THMB chunk is truncated"))
                }
            default:
                if !isComplete {
                    problems.append(PlasticitySkipped(name: nil, reason: "an unknown chunk is truncated"))
                }
            }
        }

        let sizeMatches = UInt64(declaredSize) == UInt64(data.count)
        guard let json else {
            throw sizeMatches && problems.isEmpty
                ? PlasticityError.corrupt("there is no JSON chunk")
                : PlasticityError.truncated
        }
        if !sizeMatches && problems.isEmpty {
            problems.append(PlasticitySkipped(
                name: nil,
                reason: "the header declares \(declaredSize) bytes, the file has \(data.count)"
            ))
        }

        self.json = json
        self.bin = bin
        self.thumbnail = thumbnail
        self.problems = problems
    }
}

private extension Data {
    /// Reads at an offset from the start of the data, whatever `startIndex` is.
    func littleEndianUInt32(at offset: Int) -> UInt32? {
        guard offset >= 0, count >= 4, offset <= count - 4 else { return nil }
        return withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> UInt32 in
            UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
    }

    /// A view without copying. The caller guarantees that the range is inside the data.
    func slice(offset: Int, count: Int) -> Data {
        dropFirst(offset).prefix(count)
    }
}
