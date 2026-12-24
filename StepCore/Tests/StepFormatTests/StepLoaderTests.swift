import XCTest
import simd
import ModelCore
@testable import StepFormat

final class StepLoaderTests: XCTestCase {
    func testBox() throws {
        let m = try StepLoader.load(fixture("box"), options: .preview)
        XCTAssertEqual(m.partCount, 1)
        XCTAssertEqual(m.triangleCount, 12)
        assertBounds(m, min: (0, 0, 0), max: (10, 20, 30), accuracy: 0.01)
        XCTAssertNil(m.parts[0].color)
        XCTAssertEqual(m.parts[0].edges.count, 12)
        // The product in the file is called "box 1": OpenCascade's writer adds the number.
        XCTAssertEqual(m.parts[0].name, "box 1")
        XCTAssertFalse(m.isApproximate)
    }

    func testAssemblyInstancesColorsTransforms() throws {
        let m = try StepLoader.load(fixture("assembly"), options: .preview)
        XCTAssertEqual(m.partCount, 4)
        XCTAssertEqual(m.parts.filter { $0.name == "pin" }.count, 3)
        assertColor(m.parts.first { $0.name == "plate" }!.color, (1, 0, 0))
        assertColor(m.parts.first { $0.name == "pin" }!.color, (0, 0, 1))
        assertBounds(m, min: (0, 0, 0), max: (40, 30, 25), accuracy: 0.05)
    }

    func testInchFileReportsMillimetres() throws {
        let m = try StepLoader.load(fixture("inch"), options: .preview)
        assertBounds(m, min: (0, 0, 0), max: (25.4, 25.4, 25.4), accuracy: 0.01)
    }

    func testSurfaceOnlyFileLoads() throws {
        let m = try StepLoader.load(fixture("surface"), options: .preview)
        XCTAssertEqual(m.triangleCount, 2)
    }

    /// `multi` has two orange boxes, a grey box and a loose uncoloured face, and occurs twice.
    func testBodiesAreGroupedByColor() throws {
        let m = try StepLoader.load(fixture("bodies"), options: .preview)
        XCTAssertEqual(m.partCount, 3)
        let multi = m.parts.filter { $0.name == "multi" }
        XCTAssertEqual(multi.map { $0.indices.count / 3 }, [24, 12, 2, 24, 12, 2])
        XCTAssertEqual(multi.map(\.edges.count), [24, 12, 4, 24, 12, 4])
        assertColor(multi[0].color, (1, 0.5, 0))
        assertColor(multi[1].color, (0.5, 0.5, 0.5))
        XCTAssertNil(multi[2].color)
        // The second occurrence is turned 90 degrees about Z and moved by 100 along X.
        assertExtent(multi[4].positions, min: (90, 40, 0), max: (100, 50, 10))
        assertExtent(multi[4].edges.flatMap { $0 }, min: (90, 40, 0), max: (100, 50, 10))
    }

    func testColorIsInheritedFromAssembly() throws {
        let m = try StepLoader.load(fixture("bodies"), options: .preview)
        let plain = try XCTUnwrap(m.parts.first { $0.name == "plain" })
        assertColor(plain.color, (0, 1, 0))
        assertExtent(plain.positions, min: (0, 100, 20), max: (10, 110, 30))
    }

    /// Normals are unit, agree with the winding and point out of the boxes.
    func testNormalsPointOutward() throws {
        for name in ["box", "bodies"] {
            let m = try StepLoader.load(fixture(name), options: .preview)
            for part in m.parts where part.indices.count == 36 {
                XCTAssertEqual(part.normals.count, part.positions.count)
                let center = part.positions.reduce(.zero, +) / Float(part.positions.count)
                for t in stride(from: 0, to: part.indices.count, by: 3) {
                    let i = part.indices[t..<t + 3].map(Int.init)
                    let (a, b, c) = (part.positions[i[0]], part.positions[i[1]], part.positions[i[2]])
                    let flat = simd_normalize(simd_cross(b - a, c - a))
                    XCTAssertGreaterThan(simd_dot(flat, (a + b + c) / 3 - center), 0)
                    for k in i { XCTAssertEqual(simd_dot(part.normals[k], flat), 1, accuracy: 1e-4) }
                }
            }
        }
    }

    func testUnnamedPartsAreNamedAfterFile() throws {
        let one = try edited("box", as: "Bracket.step") {
            $0.replacingOccurrences(of: "'box 1'", with: "''")
        }
        XCTAssertEqual(try StepLoader.load(one, options: .preview).parts.map(\.name), ["Bracket"])
        let many = try edited("assembly", as: "Rack.step") {
            $0.replacingOccurrences(of: "'pin'", with: "''")
        }
        XCTAssertEqual(
            Set(try StepLoader.load(many, options: .preview).parts.map(\.name)),
            ["plate", "Rack #1", "Rack #2", "Rack #3"])
    }

    func testErrors() {
        XCTAssertThrowsError(try StepLoader.load(fixture("empty"), options: .preview)) { XCTAssertEqual($0 as? ModelError, .empty) }
        XCTAssertThrowsError(try StepLoader.load(fixture("notstep"), options: .preview)) { XCTAssertEqual($0 as? ModelError, .wrongFormat) }
        XCTAssertThrowsError(try StepLoader.load(fixture("truncated"), options: .preview)) { XCTAssertEqual($0 as? ModelError, .damaged) }
        var o = MeshOptions.preview; o.maxFileBytes = 10
        XCTAssertThrowsError(try StepLoader.load(fixture("box"), options: o)) { XCTAssertEqual($0 as? ModelError, .tooLarge) }
        // Size is checked before the content.
        o.maxFileBytes = 1
        XCTAssertThrowsError(try StepLoader.load(fixture("notstep"), options: o)) { XCTAssertEqual($0 as? ModelError, .tooLarge) }
        let missing = fixture("box").deletingLastPathComponent().appendingPathComponent("missing.step")
        XCTAssertThrowsError(try StepLoader.load(missing, options: .preview)) { XCTAssertEqual($0 as? ModelError, .damaged) }
    }

    /// Cut between two records: the rest of the file is well-formed.
    func testFileCutAtRecordBoundaryIsDamaged() throws {
        let url = try edited("assembly", as: "cut.step") { text in
            String(text[..<text.range(of: "\n#524 ")!.lowerBound]) + "\n"
        }
        XCTAssertThrowsError(try StepLoader.load(url, options: .preview)) { XCTAssertEqual($0 as? ModelError, .damaged) }
    }

    func testUnreadableContentIsDamaged() throws {
        let url = try garbage()
        XCTAssertThrowsError(try StepLoader.load(url, options: .preview)) { XCTAssertEqual($0 as? ModelError, .damaged) }
    }

    func testFileWithoutGeometryIsEmpty() throws {
        let url = try edited("box", as: "nogeometry.step") { text in
            let data = text.range(of: "DATA;\n")!.upperBound
            return text[..<data] + "#1 = CARTESIAN_POINT('',(0.,0.,0.));\nENDSEC;\nEND-ISO-10303-21;\n"
        }
        XCTAssertThrowsError(try StepLoader.load(url, options: .preview)) { XCTAssertEqual($0 as? ModelError, .empty) }
    }

    func testTriangleCapCoarsens() throws {
        let full = try StepLoader.load(fixture("assembly"), options: .preview)
        var o = MeshOptions.preview; o.maxTriangles = 40          // у трёх цилиндров больше
        let m = try StepLoader.load(fixture("assembly"), options: o)
        XCTAssertTrue(m.isApproximate)
        XCTAssertLessThan(m.triangleCount, full.triangleCount)
    }

    /// The 12 triangles of a box cannot be reduced by coarsening.
    func testModelFarAboveTriangleCapIsTooLarge() throws {
        var o = MeshOptions.preview; o.maxTriangles = 3
        XCTAssertThrowsError(try StepLoader.load(fixture("box"), options: o)) { XCTAssertEqual($0 as? ModelError, .tooLarge) }
        // Exactly three times the cap is still accepted.
        o.maxTriangles = 4
        XCTAssertEqual(try StepLoader.load(fixture("box"), options: o).triangleCount, 12)
    }

    func testPreviewRefusesFilesAbove200MB() throws {
        let url = try edited("box", as: "huge.step") { $0 }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        // Sparse, takes no space on the disk. Its end mark is not at the end, hence "damaged".
        try file.truncate(atOffset: 200 * 1024 * 1024)
        XCTAssertThrowsError(try StepLoader.load(url, options: .preview)) { XCTAssertEqual($0 as? ModelError, .damaged) }
        try file.truncate(atOffset: 200 * 1024 * 1024 + 1)
        XCTAssertThrowsError(try StepLoader.load(url, options: .preview)) { XCTAssertEqual($0 as? ModelError, .tooLarge) }
    }

    func testCancelled() {
        XCTAssertThrowsError(try StepLoader.load(fixture("assembly"), options: .preview, isCancelled: { true })) { XCTAssertEqual($0 as? ModelError, .cancelled) }
    }

    /// `open` has no checks of its own: only OpenCascade can notice the cancellation here.
    func testCancelInterruptsReading() {
        XCTAssertThrowsError(try OCCTBackend().open(fixture("assembly"), isCancelled: { true })) { XCTAssertEqual($0 as? ModelError, .cancelled) }
    }

    /// Whichever poll answers "cancel", the load stops and reports it.
    func testCancelAtAnyMoment() throws {
        let polls = Counter()
        _ = try StepLoader.load(fixture("assembly"), options: .preview, isCancelled: { polls.next(); return false })
        let total = polls.value
        XCTAssertGreaterThan(total, 4)
        for stop in 1...total {
            let n = Counter()
            XCTAssertThrowsError(try StepLoader.load(fixture("assembly"), options: .preview, isCancelled: { n.next() == stop }), "poll \(stop) of \(total)") { XCTAssertEqual($0 as? ModelError, .cancelled) }
        }
    }

    /// The kernel would report this content as damaged, so `.cancelled` means it was not asked.
    func testCancelledLoadIsNotParsed() throws {
        let url = try garbage()
        // Polled at the start, while waiting for the turn and when the turn comes.
        for stop in 1...3 {
            let n = Counter()
            XCTAssertThrowsError(try StepLoader.load(url, options: .preview, isCancelled: { n.next() >= stop }), "poll \(stop)") { XCTAssertEqual($0 as? ModelError, .cancelled) }
        }
    }

    func testQueuedLoadIsCancelledWithoutWaiting() throws {
        let url = try garbage()
        StepLoader.reading.lock(size: 1)   // another load is reading its file
        defer { StepLoader.reading.unlock() }
        let done = expectation(description: "load returned")
        DispatchQueue.global().async {
            let n = Counter()
            do {
                _ = try StepLoader.load(url, options: .preview, isCancelled: { n.next() > 4 })
                XCTFail("not cancelled")
            } catch {
                XCTAssertEqual(error as? ModelError, .cancelled)
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
    }

    /// Finder does not tell a preview that another file is shown now, so its load goes on.
    func testLargeFileGivesWayToSmallOne() throws {
        let small = fixture("surface"), large = fixture("bodies")   // 4 KB and 68 KB
        let expected = try StepLoader.load(large, options: .preview)
        let polls = Counter()
        let queued = DispatchSemaphore(value: 0), loaded = DispatchSemaphore(value: 0)
        let model = try StepLoader.load(large, options: .preview, isCancelled: {
            switch polls.next() {
            case 5:   // the first polls come before the reading
                Thread.detachNewThread {
                    let count = Counter()
                    let model = try? StepLoader.load(small, options: .preview, isCancelled: {
                        // The second poll is made by a load that already waits for its turn.
                        if count.next() == 2 { queued.signal() }
                        return false
                    })
                    XCTAssertNotNil(model)
                    loaded.signal()
                }
                XCTAssertEqual(queued.wait(timeout: .now() + 5), .success)
            case 6:
                // Possible only if the large file is not being read any more.
                XCTAssertEqual(loaded.wait(timeout: .now() + 2), .success)
            default:
                break
            }
            return false
        })
        XCTAssertEqual(model.partCount, expected.partCount)
        XCTAssertEqual(model.triangleCount, expected.triangleCount)
    }

    /// With the real lock and the real quiet period; `TakeTurnTests` has its own.
    func testLoadThatGaveWayWaitsForQuietPeriod() {
        let large = fixture("bodies")
        let lock = StepLoader.reading
        lock.lock(size: 1)
        let queued = DispatchSemaphore(value: 0), loaded = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            let polls = Counter()
            let model = try? StepLoader.load(large, options: .preview, isCancelled: {
                // The second poll is made by a load that already waits for its turn.
                if polls.next() == 2 { queued.signal() }
                return false
            })
            XCTAssertNotNil(model)
            loaded.signal()
        }
        XCTAssertEqual(queued.wait(timeout: .now() + 5), .success)
        enqueue(on: lock, size: 1)
        let start = ProcessInfo.processInfo.systemUptime
        lock.unlock()
        XCTAssertEqual(loaded.wait(timeout: .now() + 10), .success)
        XCTAssertGreaterThanOrEqual(
            ProcessInfo.processInfo.systemUptime - start, StepLoader.quietPeriod)
    }

    func testCyrillicPathLoads() throws {
        let dst = try edited("box", as: "Деталь v2.stp") { $0 }
        XCTAssertEqual(try StepLoader.load(dst, options: .preview).partCount, 1)
    }

    // MARK: - Helpers

    private func fixture(_ name: String) -> URL {
        Bundle.module.url(forResource: name, withExtension: "step", subdirectory: "Fixtures")!
    }

    /// A changed copy of a fixture in a temporary folder with a Cyrillic name.
    private func edited(_ name: String, as file: String, _ change: (String) -> String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Модели проба \(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(file)
        try change(String(contentsOf: fixture(name), encoding: .utf8)).write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Passes the checks made before the kernel is called.
    private func garbage() throws -> URL {
        try edited("box", as: "garbage.step") { _ in "ISO-10303-21;\ngarbage\nEND-ISO-10303-21;\n" }
    }

    private typealias Triple = (Double, Double, Double)

    private func assertBounds(_ m: Model, min: Triple, max: Triple, accuracy: Double, line: UInt = #line) {
        assertEqual(m.boundsMin, min, accuracy, line)
        assertEqual(m.boundsMax, max, accuracy, line)
    }

    private func assertExtent(_ points: [SIMD3<Float>], min: Triple, max: Triple, line: UInt = #line) {
        let lo = points.reduce(SIMD3(repeating: .infinity)) { simd_min($0, $1) }
        let hi = points.reduce(SIMD3(repeating: -.infinity)) { simd_max($0, $1) }
        assertEqual(SIMD3<Double>(lo), min, 0.01, line)
        assertEqual(SIMD3<Double>(hi), max, 0.01, line)
    }

    private func assertColor(_ color: SIMD4<Float>?, _ rgb: Triple, line: UInt = #line) {
        guard let color else { return XCTFail("no color", line: line) }
        assertEqual(SIMD3(Double(color.x), Double(color.y), Double(color.z)), rgb, 0.01, line)
        XCTAssertEqual(color.w, 1, line: line)
    }

    private func assertEqual(_ a: SIMD3<Double>, _ b: Triple, _ accuracy: Double, _ line: UInt) {
        XCTAssertEqual(a.x, b.0, accuracy: accuracy, line: line)
        XCTAssertEqual(a.y, b.1, accuracy: accuracy, line: line)
        XCTAssertEqual(a.z, b.2, accuracy: accuracy, line: line)
    }
}
