import Foundation

/// Turns buffer views into vertex and index arrays.
struct MeshReader {
    /// Size of a vector in the file.
    private static let vectorSize = 3 * MemoryLayout<Float>.size
    /// Sizes in memory: 16 bytes for a vector, 4 for an index.
    private static let decodedVectorSize = MemoryLayout<SIMD3<Float>>.stride
    private static let decodedIndexSize = MemoryLayout<UInt32>.stride
    private static let decodedBytesUnit = "decoded bytes for the size of the BIN chunk"

    private let meshes: [Any]
    private let bufferViews: [Any]
    private let bin: Data

    // Any number of primitives may refer to the same bytes, so the file size alone does not
    // bound the result; `remainingDecodedBytes` ties the two together. The other budgets are
    // absolute: a triangle needs at most 3 vertices and 3 edge segments.
    private var remainingDecodedBytes: Int
    private var remainingTriangles: Int
    private var remainingVertices: Int
    private var remainingEdgeVertices: Int

    init(json: [String: Any], bin: Data, limits: PlasticityLimits) {
        meshes = JSONValue.array(json["meshes"]) ?? []
        bufferViews = JSONValue.array(json["bufferViews"]) ?? []
        self.bin = bin
        remainingDecodedBytes = Self.product(bin.count, limits.maxDecodedBytesPerBufferByte)
        remainingTriangles = limits.maxTotalTriangles
        remainingVertices = Self.product(limits.maxTotalTriangles, 3)
        remainingEdgeVertices = Self.product(limits.maxTotalTriangles, 6)
    }

    /// Throws `Unreadable` if this mesh is broken and `PlasticityError` if a limit is exceeded.
    /// Broken edge lines do not make the mesh unreadable; they are described in `edgeProblem`.
    mutating func read(_ index: Int) throws -> (mesh: PlasticityMesh, edgeProblem: String?) {
        guard meshes.indices.contains(index) else {
            throw Unreadable(reason: "the mesh index is out of range")
        }
        guard let primitives = JSONValue.array(JSONValue.object(meshes[index])?["primitives"]) else {
            throw Unreadable(reason: "the mesh is unreadable")
        }

        var mesh = PlasticityMesh()
        var edgeProblem: String?
        for value in primitives {
            guard let primitive = JSONValue.object(value) else {
                throw Unreadable(reason: "the mesh is unreadable")
            }
            switch JSONValue.int(primitive["mode"]) {
            case .some(4):
                try appendTriangles(of: primitive, to: &mesh)
            case .some(1):
                do {
                    try appendEdges(of: primitive, to: &mesh)
                } catch let error as Unreadable {
                    edgeProblem = "edge lines: " + error.reason
                }
            default:
                continue
            }
        }
        return (mesh, edgeProblem)
    }

    private mutating func appendTriangles(of primitive: [String: Any], to mesh: inout PlasticityMesh) throws {
        let attributes = JSONValue.object(primitive["attributes"])
        let positionBytes = try view(attributes?["POSITION"], role: "POSITION")
        let normalBytes = try view(attributes?["NORMAL"], role: "NORMAL")
        let indexBytes = try view(primitive["indices"], role: "indices")

        let vertexCount = try vectorCount(positionBytes, role: "POSITION")
        guard try vectorCount(normalBytes, role: "NORMAL") == vertexCount else {
            throw Unreadable(reason: "POSITION and NORMAL differ in length")
        }
        let indexWidth = try indexWidth(of: primitive["indices"], vertexCount: vertexCount)
        guard indexBytes.count % (3 * indexWidth) == 0 else {
            throw Unreadable(reason: "the length of indices is not a whole number of triangles")
        }
        let base = mesh.positions.count
        guard let firstIndex = UInt32(exactly: base), UInt32(exactly: base + vertexCount) != nil else {
            throw Unreadable(reason: "the mesh has too many vertices")
        }

        let indexCount = indexBytes.count / indexWidth
        try Self.spend(indexCount / 3, from: &remainingTriangles, unit: "triangles")
        try Self.spend(vertexCount, from: &remainingVertices, unit: "vertices")
        // Cannot overflow: the counts come from views that lie inside `bin`.
        let decodedBytes = 2 * vertexCount * Self.decodedVectorSize + indexCount * Self.decodedIndexSize
        try Self.spend(decodedBytes, from: &remainingDecodedBytes, unit: Self.decodedBytesUnit)

        mesh.indices += try indices(in: indexBytes, width: indexWidth, vertexCount: vertexCount, firstIndex: firstIndex)
        mesh.positions += try vectors(in: positionBytes, nonFinite: .isAnError)
        mesh.normals += try vectors(in: normalBytes, nonFinite: .becomesZero)
    }

    private mutating func appendEdges(of primitive: [String: Any], to mesh: inout PlasticityMesh) throws {
        let attributes = JSONValue.object(primitive["attributes"])
        let bytes = try view(attributes?["POSITION"], role: "POSITION")
        let count = try vectorCount(bytes, role: "POSITION")
        guard count % 2 == 0 else {
            throw Unreadable(reason: "the number of vertices is odd")
        }
        try Self.spend(count, from: &remainingEdgeVertices, unit: "edge vertices")
        try Self.spend(count * Self.decodedVectorSize, from: &remainingDecodedBytes, unit: Self.decodedBytesUnit)
        mesh.edgeVertices += try vectors(in: bytes, nonFinite: .isAnError)
    }

    // MARK: - Buffer views

    /// Byte range of a buffer view, checked to lie inside `bin`.
    private func view(_ reference: Any?, role: String) throws -> Range<Int> {
        guard let index = JSONValue.int(reference), bufferViews.indices.contains(index),
              let view = JSONValue.object(bufferViews[index]),
              let offset = JSONValue.int(view["byteOffset"]), offset >= 0,
              let length = JSONValue.int(view["byteLength"]), length >= 0 else {
            throw Unreadable(reason: "the \(role) buffer view is unreadable")
        }
        let (end, overflow) = offset.addingReportingOverflow(length)
        guard !overflow, end <= bin.count else {
            throw Unreadable(reason: "the \(role) buffer view is out of range")
        }
        return offset..<end
    }

    /// Bytes per index. Every real file seen names the type, always `uint16`. Without a name the
    /// width follows from the vertex count.
    private func indexWidth(of reference: Any?, vertexCount: Int) throws -> Int {
        guard let index = JSONValue.int(reference), bufferViews.indices.contains(index),
              let type = JSONValue.present(JSONValue.object(bufferViews[index])?["type"]) else {
            return vertexCount < 65_536 ? 2 : 4
        }
        switch JSONValue.string(type) {
        case "uint16": return 2
        case "uint32": return 4
        default: throw Unreadable(reason: "the type of the indices is unknown")
        }
    }

    private func vectorCount(_ range: Range<Int>, role: String) throws -> Int {
        guard range.count % Self.vectorSize == 0 else {
            throw Unreadable(reason: "the length of \(role) is not a whole number of vertices")
        }
        return range.count / Self.vectorSize
    }

    private enum NonFinite {
        case isAnError, becomesZero
    }

    /// `range` comes from `view`, so it is inside `bin`. Vectors are 12 bytes in the file
    /// and 16 in memory, which rules out a plain copy.
    private func vectors(in range: Range<Int>, nonFinite: NonFinite) throws -> [SIMD3<Float>] {
        let count = range.count / Self.vectorSize
        var allFinite = true
        let result = bin.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [SIMD3<Float>] in
            [SIMD3<Float>](unsafeUninitializedCapacity: count) { buffer, initializedCount in
                var offset = range.lowerBound
                for i in 0..<count {
                    let x = Self.float(bytes, at: offset)
                    let y = Self.float(bytes, at: offset + 4)
                    let z = Self.float(bytes, at: offset + 8)
                    let isFinite = x.isFinite && y.isFinite && z.isFinite
                    allFinite = allFinite && isFinite
                    buffer[i] = isFinite ? SIMD3<Float>(x, y, z) : .zero
                    offset += Self.vectorSize
                }
                initializedCount = count
            }
        }
        if nonFinite == .isAnError && !allFinite {
            throw Unreadable(reason: "a vertex position is not finite")
        }
        return result
    }

    /// `range` comes from `view`, so it is inside `bin`.
    private func indices(
        in range: Range<Int>,
        width: Int,
        vertexCount: Int,
        firstIndex: UInt32
    ) throws -> [UInt32] {
        let count = range.count / width
        var highest: UInt32 = 0
        let result = bin.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [UInt32] in
            [UInt32](unsafeUninitializedCapacity: count) { buffer, initializedCount in
                var offset = range.lowerBound
                for i in 0..<count {
                    let index: UInt32
                    if width == 2 {
                        index = UInt32(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self)))
                    } else {
                        index = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                    }
                    highest = max(highest, index)
                    // Cannot wrap for a valid index; an invalid one is rejected below.
                    buffer[i] = index &+ firstIndex
                    offset += width
                }
                initializedCount = count
            }
        }
        guard count == 0 || Int(highest) < vertexCount else {
            throw Unreadable(reason: "index \(highest) is out of range for \(vertexCount) vertices")
        }
        return result
    }

    private static func float(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> Float {
        Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
    }

    // MARK: - Limits

    private static func spend(_ amount: Int, from remaining: inout Int, unit: String) throws {
        guard amount <= remaining else {
            throw PlasticityError.limitExceeded("too many \(unit)")
        }
        remaining -= amount
    }

    private static func product(_ a: Int, _ b: Int) -> Int {
        let (result, overflow) = a.multipliedReportingOverflow(by: b)
        return overflow ? Int.max : result
    }
}
