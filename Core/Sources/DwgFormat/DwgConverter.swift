internal import DwgBridge
import Foundation

public enum DwgError: Error, Equatable {
    case wrongFormat, unsupportedVersion, encrypted, damaged, tooLarge
}

public struct DwgConversion: Sendable {
    /// The text of a DXF file. It is the buffer of the bridge, not a copy, and is freed with the last `Data`
    /// that uses it.
    public var dxf: Data
    /// In the DXF: model space, sheets and blocks.
    public let entities: Int
    /// Records of any kind that are not in the DXF, or at least 1 if it is not known how many.
    public let skippedRecords: Int
}

public enum DwgConverter {
    /// Each conversion has a memory limit of its own, so two at once could take twice as much.
    static let turn = NSLock()

    /// The drawing as the text of a DXF file. Throws `DwgError`, or `CancellationError` if `isCancelled`
    /// says so before the conversion starts. A conversion that runs cannot be stopped, only its limits
    /// end it.
    ///
    /// Only one conversion runs at a time in the process. The others block their threads. Without `failsafe`
    /// a drawing that is known to be incomplete is `.damaged`; with it, what can be read is returned.
    /// `willStart` is called when the wait is over.
    public static func dxf(
        from data: Data, limits: DwgLimits, failsafe: Bool, isCancelled: () -> Bool = { false },
        willStart: () -> Void = {}
    ) throws -> DwgConversion {
        var limits = DwgBridge.DwgLimits(limits, failsafe: failsafe)
        var output = DwgOutput()
        repeat {
            if isCancelled() { throw CancellationError() }
        } while !turn.lock(before: Date(timeIntervalSinceNow: 0.05))
        // The turn may have come long after the last question.
        if isCancelled() {
            turn.unlock()
            throw CancellationError()
        }
        willStart()
        let status = data.withUnsafeBytes { bytes in
            dwg_to_dxf(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &limits, &output)
        }
        turn.unlock()
        if let error = DwgError(status: status) { throw error }
        return DwgConversion(
            dxf: Data(freeing: output),
            entities: Int(clamping: output.entities),
            skippedRecords: Int(clamping: output.skipped_records.addingClamped(output.dropped_objects))
        )
    }

    /// The picture saved in the file, a BMP or PNG file, or nil if there is none. The drawing itself may be
    /// damaged, encrypted or of an unsupported version. Does not wait for conversions.
    public static func preview(in data: Data) -> Data? {
        var output = DwgOutput()
        let status = data.withUnsafeBytes { bytes in
            dwg_preview(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &output)
        }
        return status == DWG_OK ? Data(freeing: output) : nil
    }

    /// Whether the first 6 bytes are `AC10` and two digits, or `AD1009` as in some old files. The version may
    /// still be unsupported.
    public static func isDwg(_ data: Data) -> Bool {
        let start = data.prefix(6)
        if start.elementsEqual("AD1009".utf8) { return true }
        return start.count == 6 && start.starts(with: "AC10".utf8)
            && start.suffix(2).allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
    }

    /// What conversions that ran out of memory or time hold until the process ends. Over zero, later
    /// conversions have less memory, and the process should end when it can.
    public static var abandonedBytes: Int {
        Int(clamping: dwg_abandoned_bytes())
    }
}

extension DwgError {
    /// Nil for a success.
    init?(status: Int32) {
        switch Int(status) {
        case DWG_OK: return nil
        case DWG_WRONG_FORMAT: self = .wrongFormat
        case DWG_UNSUPPORTED_VERSION: self = .unsupportedVersion
        case DWG_ENCRYPTED: self = .encrypted
        case DWG_TOO_LARGE: self = .tooLarge
        default: self = .damaged
        }
    }
}

private extension DwgBridge.DwgLimits {
    init(_ limits: DwgLimits, failsafe: Bool) {
        self.init(
            max_output_bytes: UInt64(clamping: limits.maxOutputBytes),
            max_decompressed_bytes: UInt64(clamping: limits.maxDecompressedBytes),
            max_section_bytes: UInt64(clamping: limits.maxSectionBytes),
            max_mesh_faces: UInt64(clamping: limits.maxMeshFaces),
            max_mesh_face_indices: UInt64(clamping: limits.maxMeshFaceIndices),
            max_memory_bytes: UInt64(clamping: limits.maxMemoryBytes),
            max_milliseconds: limits.bridgeMilliseconds,
            failsafe: failsafe
        )
    }
}

private extension Data {
    /// Takes over the bytes of a successful call. The bridge needs the length and the capacity to free them.
    init(freeing output: DwgOutput) {
        guard let bytes = output.data else {
            self.init()
            return
        }
        self.init(bytesNoCopy: bytes, count: output.len, deallocator: .custom { _, _ in
            var output = output
            dwg_output_free(&output)
        })
    }
}

private extension UInt64 {
    func addingClamped(_ other: UInt64) -> UInt64 {
        let (sum, overflow) = addingReportingOverflow(other)
        return overflow ? .max : sum
    }
}
