import Foundation
import os
import simd

public enum StepLoader {
    /// Held while a file is read. The kernel reads one file at a time anyway, but its own lock
    /// cannot be left before the file has been parsed. Fair, because Quick Look asks for the shown
    /// file first and then for its neighbors.
    static let reading = FairLock()

    /// Blocks until the model is ready; do not call on the main thread.
    /// `isCancelled` is polled while waiting for other loads, while the file is read and between
    /// parts, possibly from several threads; once it returns true, `StepError.cancelled` is thrown.
    /// Only the parsing at the start of reading cannot be interrupted.
    public static func load(
        _ url: URL,
        options: MeshOptions,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> Model {
        if isCancelled() { throw StepError.cancelled }
        let size = try check(url, maxBytes: options.maxFileBytes)
        let document = try open(url, size: size, isCancelled: isCancelled)

        // The kernel refuses deflections below 1e-7.
        var deflection = max(document.diagonal * options.relativeDeflection, 1e-6)
        var angle = 0.5
        var triangles = try document.mesh(deflection: deflection, angle: angle, isCancelled: isCancelled)
        var isApproximate = false
        for _ in 0..<2 where triangles > options.maxTriangles {
            let factor = (Double(triangles) / Double(max(options.maxTriangles, 1))).squareRoot()
            deflection *= factor
            // On small rounded faces the angle alone sets the number of triangles.
            angle = min(angle * factor, 1.5)
            triangles = try document.mesh(deflection: deflection, angle: angle, isCancelled: isCancelled)
            isApproximate = true
        }
        guard triangles > 0 else { throw StepError.empty }

        let parts = try document.parts(isCancelled: isCancelled)
        var low = SIMD3(repeating: Float.infinity), high = -low
        for part in parts {
            for point in part.positions {
                low = simd_min(low, point)
                high = simd_max(high, point)
            }
        }
        return Model(
            parts: parts,
            boundsMin: SIMD3<Double>(low),
            boundsMax: SIMD3<Double>(high),
            partCount: document.partCount,
            isApproximate: isApproximate)
    }

    /// Waits for its turn, then reads the file. Starts again if it had to give way to a smaller one:
    /// Quick Look may show another file without cancelling this one, and Finder always does so.
    private static func open(
        _ url: URL, size: UInt64, isCancelled: @Sendable () -> Bool
    ) throws -> any StepDocument {
        enum Stop { case cancelled, gaveWay }
        while true {
            guard reading.lock(size: size, unless: isCancelled) else { throw StepError.cancelled }
            defer { reading.unlock() }
            if isCancelled() { throw StepError.cancelled }
            let stop = OSAllocatedUnfairLock<Stop?>(initialState: nil)
            do {
                return try OCCTBackend().open(url, isCancelled: {
                    if stop.withLock({ $0 != nil }) { return true }
                    guard let reason: Stop = isCancelled() ? .cancelled : reading.shouldGiveWay ? .gaveWay : nil
                    else { return false }
                    stop.withLock { $0 = $0 ?? reason }
                    return true
                })
            } catch StepError.cancelled where stop.withLock({ $0 == .gaveWay }) {
                continue
            }
        }
    }

    /// Rejects a file that is not worth giving to the kernel, which has one error for everything.
    /// Returns the size of the file.
    private static func check(_ url: URL, maxBytes: Int64) throws -> UInt64 {
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let size = try file.seekToEnd()
            if size == 0 { throw StepError.empty }
            if size > UInt64(max(maxBytes, 0)) { throw StepError.tooLarge }

            try file.seek(toOffset: 0)
            let head = try file.read(upToCount: 256) ?? Data()
            guard head.range(of: Data("ISO-10303-21".utf8)) != nil else { throw StepError.notStep }

            // A file cut between two records may still be read, with some parts missing.
            // The end mark is not always last: signatures may follow it.
            try file.seek(toOffset: size - min(size, 65536))
            let tail = try file.readToEnd() ?? Data()
            guard tail.range(of: Data("END-ISO-10303-21".utf8)) != nil else { throw StepError.damaged }
            return size
        } catch let error as StepError {
            throw error
        } catch {
            throw StepError.damaged
        }
    }
}
