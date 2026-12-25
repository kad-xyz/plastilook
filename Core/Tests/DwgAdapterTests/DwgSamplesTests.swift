import DwgAdapter
import DxfAdapter
import Foundation
import ModelCore
import simd
import XCTest

/// Private drawings that are not in the repository: the folder `DWG_SAMPLES` has pairs `X.dwg` and `X.dxf`
/// with the same drawing. Messages have only the number of a pair, never a name or anything from a file.
final class DwgSamplesTests: XCTestCase {
    func testDrawingsAreTheSameAsTheirDxf() throws {
        guard let path = ProcessInfo.processInfo.environment["DWG_SAMPLES"] else {
            throw XCTSkip("DWG_SAMPLES is not set")
        }
        let folder = URL(fileURLWithPath: path)
        let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let drawings = (files ?? []).filter { $0.pathExtension.lowercased() == "dwg" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertFalse(drawings.isEmpty, "no drawings")
        for (index, url) in drawings.enumerated() {
            let pair = "pair \(index + 1)"
            guard let dwg = counts(DwgReader(), url),
                  let copy = files?.first(where: { isCopy($0, of: url) }), let dxf = counts(DxfReader(), copy) else {
                XCTFail("\(pair) cannot be read")
                continue
            }
            print("\(pair): DWG \(dwg), DXF \(dxf)")
            XCTAssertEqual([dwg.parts, dwg.triangles, dwg.unread], [dxf.parts, dxf.triangles, dxf.unread], pair)
            // Two programs write an angle with different last digits. An arc of exactly so many segments
            // may then get one more, in each insert of its block.
            XCTAssertLessThanOrEqual(abs(dwg.lineVertices - dxf.lineVertices), dxf.lineVertices / 5000, pair)
            let accuracy = 1e-6 * simd_length(dxf.high - dxf.low)
            XCTAssertLessThanOrEqual(simd_distance(dwg.low, dxf.low), accuracy, pair)
            XCTAssertLessThanOrEqual(simd_distance(dwg.high, dxf.high), accuracy, pair)
        }
    }

    private func isCopy(_ url: URL, of drawing: URL) -> Bool {
        url.pathExtension.lowercased() == "dxf" && url.deletingPathExtension() == drawing.deletingPathExtension()
    }

    private struct Counts: CustomStringConvertible {
        var parts: Int, lineVertices: Int, triangles: Int, unread: Int
        var low: SIMD3<Double>, high: SIMD3<Double>

        var description: String {
            "\(parts) parts, \(lineVertices) line vertices, \(triangles) triangles, \(unread) unread"
        }
    }

    /// nil if there is no drawing. The error is not shown, as it might name the file.
    private func counts(_ reader: any ModelReader, _ url: URL) -> Counts? {
        guard let model = try? reader.load(url, options: .preview, isCancelled: { false }),
              model.fallbackReason == nil else { return nil }
        return Counts(
            parts: model.parts.count,
            lineVertices: model.parts.reduce(0) { $0 + $1.edges.reduce(0) { $0 + $1.count } },
            triangles: model.triangleCount, unread: model.unreadPartCount,
            low: model.boundsMin, high: model.boundsMax)
    }
}
