import Foundation
import XCTest
@testable import PlasticityFormat

/// Compares this package with the Python reference on real files:
/// `PLASTICITY_SAMPLES=/path/to/folder swift test --filter RealFilesTests`
final class RealFilesTests: XCTestCase {
    private struct Info: Decodable {
        let parts: Int
        let triangles: Int
    }

    private static let reference = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("plasticity_reader.py")

    func testRealFilesMatchPythonReference() throws {
        guard let folder = ProcessInfo.processInfo.environment["PLASTICITY_SAMPLES"], !folder.isEmpty else {
            throw XCTSkip("PLASTICITY_SAMPLES is not set")
        }
        let files = try FileManager.default
            .contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "plasticity" }
            .sorted { $0.path < $1.path }
        XCTAssertFalse(files.isEmpty, "no .plasticity files in the samples folder")

        for file in files {
            let name = file.lastPathComponent
            let document = try PlasticityFile.read(file)
            let output = try Self.python([Self.reference.path, "info", file.path])
            let info = try JSONDecoder().decode(Info.self, from: output)

            XCTAssertEqual(document.instances.count, info.parts, "instances in \(name)")
            XCTAssertEqual(document.meshes.count, try Self.referenceMeshCount(file), "meshes in \(name)")
            let triangles = document.instances.reduce(0) { sum, instance in
                sum + document.meshes[instance.meshIndex].indices.count / 3
            }
            XCTAssertEqual(triangles, info.triangles, "triangles in \(name)")
            XCTAssertEqual(document.skipped, [], "skipped in \(name)")
        }
    }

    /// `info` does not print the number of distinct meshes, so ask the module itself.
    private static func referenceMeshCount(_ file: URL) throws -> Int? {
        let script = """
        import sys
        sys.path.insert(0, sys.argv[1])
        from plasticity_reader import Document
        with open(sys.argv[2], "rb") as f:
            print(len({part[1] for part in Document(f.read()).instances()}))
        """
        let output = try python(["-c", script, reference.deletingLastPathComponent().path, file.path])
        return Int(String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func python(_ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-B"] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ReferenceFailed(status: process.terminationStatus)
        }
        return output
    }

    private struct ReferenceFailed: Error {
        let status: Int32
    }
}
