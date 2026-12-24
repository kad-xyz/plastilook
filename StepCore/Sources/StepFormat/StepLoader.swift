import Foundation
import ModelCore
import os
import simd

public enum StepLoader {
    /// Held while a file is read. The kernel reads one file at a time anyway, but its own lock
    /// cannot be left before the file has been parsed. Loads take it in the order they asked for it,
    /// but a large file gives way to a much smaller one, see `takeTurn`.
    static let reading = FairLock()

    /// Seconds without other reads before an interrupted load starts again. Covers the pauses of
    /// someone who goes through files quickly, and is short next to reading a large file.
    static let quietPeriod: TimeInterval = 0.3
    /// How many times one load may be interrupted. Each time wastes a parse and makes the smaller
    /// file wait for the rest of it, so after two the load is better finished.
    static let maxInterruptions = 2
    /// Flat faces do not get coarser, and an extension that runs out of memory is killed without
    /// a message: a mesh this many times over `maxTriangles` is refused.
    static let maxTriangleExcess = 3

    /// Blocks until the model is ready; do not call on the main thread.
    /// `isCancelled` is polled while waiting for other loads, while the file is read and between
    /// parts, possibly from several threads; once it returns true, `ModelError.cancelled` is thrown.
    /// Only the parsing at the start of reading cannot be interrupted.
    public static func load(
        _ url: URL,
        options: MeshOptions,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> Model {
        if isCancelled() { throw ModelError.cancelled }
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
        guard triangles > 0 else { throw ModelError.empty }
        if triangles > options.maxTriangles * maxTriangleExcess { throw ModelError.tooLarge }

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

    private static func open(
        _ url: URL, size: UInt64, isCancelled: @Sendable () -> Bool
    ) throws -> any StepDocument {
        try takeTurn(on: reading, size: size, isCancelled: isCancelled) { shouldStop in
            try OCCTBackend().open(url, isCancelled: shouldStop)
        }
    }

    private enum Stop { case cancelled, gaveWay }

    /// Waits for its turn, then calls `read`, which throws `ModelError.cancelled` when `shouldStop`
    /// returns true.
    ///
    /// Finder does not cancel the load of a file that is no longer shown. Such a load must not hold
    /// up the files looked at next, so it gives way to a much smaller file. It then waits for
    /// a quiet period, out of the queue, and starts again.
    static func takeTurn<Output>(
        on lock: FairLock,
        size: UInt64,
        quietPeriod: TimeInterval = StepLoader.quietPeriod,
        isCancelled: @Sendable () -> Bool,
        read: @escaping (_ shouldStop: @Sendable () -> Bool) throws -> Output
    ) throws -> Output {
        var interruptions = 0
        while true {
            guard lock.lock(size: size, unless: isCancelled) else { throw ModelError.cancelled }
            do {
                defer { lock.unlock() }
                if isCancelled() { throw ModelError.cancelled }
                // Giving way before the read wastes nothing, so it is not counted.
                if !lock.shouldGiveWay {
                    let mayStop = interruptions < maxInterruptions
                    let stop = OSAllocatedUnfairLock<Stop?>(initialState: nil)
                    do {
                        return try read({
                            if stop.withLock({ $0 != nil }) { return true }
                            let reason: Stop
                            if isCancelled() {
                                reason = .cancelled
                            } else if mayStop, lock.shouldGiveWay {
                                reason = .gaveWay
                            } else {
                                return false
                            }
                            stop.withLock { $0 = $0 ?? reason }
                            return true
                        })
                    } catch ModelError.cancelled where stop.withLock({ $0 == .gaveWay }) {
                        interruptions += 1
                    }
                }
            }
            guard lock.waitUntilIdle(for: quietPeriod, unless: isCancelled) else {
                throw ModelError.cancelled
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
            if size == 0 { throw ModelError.empty }
            if size > UInt64(max(maxBytes, 0)) { throw ModelError.tooLarge }

            try file.seek(toOffset: 0)
            let head = try file.read(upToCount: 256) ?? Data()
            guard head.range(of: Data("ISO-10303-21".utf8)) != nil else { throw ModelError.wrongFormat }

            // A file cut between two records may still be read, with some parts missing.
            // The end mark is not always last: signatures may follow it.
            try file.seek(toOffset: size - min(size, 65536))
            let tail = try file.readToEnd() ?? Data()
            guard tail.range(of: Data("END-ISO-10303-21".utf8)) != nil else { throw ModelError.damaged }
            return size
        } catch let error as ModelError {
            throw error
        } catch {
            throw ModelError.damaged
        }
    }
}
