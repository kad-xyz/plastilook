import Foundation

/// Builds `.plasticity` files in memory, following FORMAT.md.
struct PlasticityWriter {
    struct Mesh {
        var positions: [SIMD3<Float>]
        var normals: [SIMD3<Float>]
        var indices: [UInt32]
        var edgeVertices: [SIMD3<Float>]
        /// Width of the stored indices; nil picks `uint32` from 65 536 vertices on.
        var hasWideIndices: Bool?
        /// Real files name the element type of the index buffer view.
        var declaresIndexType = true
    }

    struct Node {
        enum Kind {
            case part(mesh: Int)
            /// An item without `lods`.
            case curve
            case group([Int])
            case instance(of: Int)
        }

        var kind: Kind
        var name: String?
        var material: Int?
        var transform: [Double]?
        var isHidden = false
        var isInvisible = false
    }

    struct Camera {
        var type: String
        var translation: [Double]
        var rotation: [Double]
        var target: [Double]
    }

    /// One step into the JSON tree.
    enum Step: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral {
        case key(String)
        case index(Int)

        init(stringLiteral value: String) { self = .key(value) }
        init(integerLiteral value: Int) { self = .index(value) }
    }

    /// Order of the buffer views of one mesh.
    enum Role: Int, CaseIterable {
        case positions, normals, indices, edgeVertices
    }

    struct Output {
        var data: Data
        /// Whole chunks, including their 8-byte headers.
        var jsonChunk: Range<Int>
        var binChunk: Range<Int>
        var thumbnailChunk: Range<Int>?
        /// Where the data of each mesh ends in the file.
        var meshEnds: [Int]
    }

    var generator = "Plasticity 26.2.10"
    var formatVersion: Any = "2.8"
    var lengthUnit = "millimeter"
    var meshes: [Mesh] = []
    var nodes: [Node] = []
    /// `baseColorFactor` of each material; nil writes a material without one.
    var materials: [[Double]?] = []
    var camera: Camera?
    var thumbnail: Data?
    private var replacements: [(path: [Step], value: Any)] = []

    init(meshes: [Mesh] = [], nodes: [Node] = []) {
        self.meshes = meshes
        self.nodes = nodes
    }

    /// Overwrites an existing JSON value after the tree is built.
    mutating func replace(_ path: Step..., with value: Any) {
        replacements.append((path: path, value: value))
    }

    func bufferView(mesh: Int, _ role: Role) -> Int {
        mesh * Role.allCases.count + role.rawValue
    }

    func build() throws -> Output {
        var bin = Data()
        var bufferViews: [[String: Any]] = []
        func addView(_ bytes: Data, type: String? = nil) -> Int {
            var view: [String: Any] = ["buffer": 0, "byteOffset": bin.count, "byteLength": bytes.count]
            if let type { view["type"] = type }
            bufferViews.append(view)
            bin.append(bytes)
            return bufferViews.count - 1
        }

        // An odd number of bytes in front of the meshes makes every read unaligned.
        bin.append(0xFF)

        var meshEndsInBin: [Int] = []
        var jsonMeshes: [[String: Any]] = []
        for mesh in meshes {
            let positions = addView(Self.bytes(of: mesh.positions))
            let normals = addView(Self.bytes(of: mesh.normals), type: "float32")
            let isWide = mesh.hasWideIndices ?? (mesh.positions.count >= 65_536)
            let indices = addView(
                Self.bytes(of: mesh.indices, wide: isWide),
                type: mesh.declaresIndexType ? (isWide ? "uint32" : "uint16") : nil
            )
            let edges = addView(Self.bytes(of: mesh.edgeVertices))
            meshEndsInBin.append(bin.count)
            let triangles: [String: Any] = [
                "mode": 4,
                "indices": indices,
                "attributes": ["POSITION": positions, "NORMAL": normals]
            ]
            let lines: [String: Any] = ["mode": 1, "attributes": ["POSITION": edges]]
            jsonMeshes.append(["primitives": [triangles, lines]])
        }

        var items: [[String: Any]] = []
        var groups: [[String: Any]] = []
        var empties: [[String: Any]] = []
        var jsonNodes: [[String: Any]] = []
        for (id, node) in nodes.enumerated() {
            var json: [String: Any] = ["id": id]
            switch node.kind {
            case .part(let mesh):
                json["item"] = items.count
                let body = addView(Data("PS: TRANSMIT FILE".utf8))
                items.append(["bufferView": body, "stableId": id, "lods": [["mesh": mesh]]])
            case .curve:
                json["item"] = items.count
                let body = addView(Data("PS: TRANSMIT FILE".utf8))
                items.append(["bufferView": body, "stableId": id])
            case .group(let children):
                json["group"] = groups.count
                groups.append(["children": children])
            case .instance(let source):
                json["empty"] = empties.count
                empties.append(["type": "Instance", "node": source])
            }
            if let name = node.name { json["name"] = name }
            if let material = node.material { json["material"] = material }
            if let transform = node.transform { json["transform"] = transform }
            if node.isHidden { json["hidden"] = true }
            if node.isInvisible { json["invisible"] = true }
            jsonNodes.append(json)
        }

        var root: [String: Any] = [
            "asset": ["version": formatVersion, "generator": generator] as [String: Any],
            "units": ["length": lengthUnit],
            "nodes": jsonNodes,
            "items": items,
            "meshes": jsonMeshes,
            "groups": groups,
            "empties": empties,
            "materials": materials.map { Self.material($0) },
            "bufferViews": bufferViews
        ]
        if let camera {
            let jsonCamera: [String: Any] = [
                "type": camera.type,
                "translation": camera.translation,
                "rotation": camera.rotation,
                "zoom": 1
            ]
            let viewport: [String: Any] = ["camera": jsonCamera, "target": camera.target]
            root["viewports"] = [viewport]
        }

        var tree: Any = root
        for replacement in replacements {
            tree = Self.replacing(replacement.path[...], in: tree, with: replacement.value)
        }
        let json = try JSONSerialization.data(withJSONObject: tree, options: [.sortedKeys])

        var chunks = Data()
        func addChunk(_ type: String, _ body: Data) -> Range<Int> {
            let start = 18 + chunks.count
            chunks.append(Self.littleEndian(UInt32(body.count)))
            chunks.append(Data(type.utf8))
            chunks.append(body)
            return start..<(18 + chunks.count)
        }
        let jsonChunk = addChunk("JSON", json)
        let binChunk = addChunk("BIN\0", bin)
        let thumbnailChunk = thumbnail.map { addChunk("THMB", $0) }

        var data = Data("plasticity".utf8)
        data.append(Self.littleEndian(1))
        data.append(Self.littleEndian(UInt32(18 + chunks.count)))
        data.append(chunks)
        return Output(
            data: data,
            jsonChunk: jsonChunk,
            binChunk: binChunk,
            thumbnailChunk: thumbnailChunk,
            meshEnds: meshEndsInBin.map { binChunk.lowerBound + 8 + $0 }
        )
    }

    // MARK: - Damage

    static func truncate(_ data: Data, to count: Int) -> Data {
        Data(data.prefix(count))
    }

    /// Overwrites a little-endian `uint32`, such as the container version or a chunk length.
    static func patch(_ data: Data, at offset: Int, with value: UInt32) -> Data {
        var bytes = [UInt8](data)
        bytes.replaceSubrange(offset..<(offset + 4), with: [UInt8](littleEndian(value)))
        return Data(bytes)
    }

    // MARK: - Encoding

    private static func littleEndian(_ value: UInt32) -> Data {
        Data([
            UInt8(truncatingIfNeeded: value),
            UInt8(truncatingIfNeeded: value >> 8),
            UInt8(truncatingIfNeeded: value >> 16),
            UInt8(truncatingIfNeeded: value >> 24)
        ])
    }

    private static func bytes(of vectors: [SIMD3<Float>]) -> Data {
        var data = Data(capacity: vectors.count * 12)
        for vector in vectors {
            data.append(littleEndian(vector.x.bitPattern))
            data.append(littleEndian(vector.y.bitPattern))
            data.append(littleEndian(vector.z.bitPattern))
        }
        return data
    }

    private static func bytes(of indices: [UInt32], wide: Bool) -> Data {
        var data = Data()
        for index in indices {
            data.append(littleEndian(index).prefix(wide ? 4 : 2))
        }
        return data
    }

    private static func material(_ color: [Double]?) -> [String: Any] {
        var surface: [String: Any] = ["metallicFactor": 0, "roughnessFactor": 0.5]
        if let color { surface["baseColorFactor"] = color }
        return ["type": "physical", "name": "material", "pbrMetallicRoughness": surface]
    }

    private static func replacing(_ path: ArraySlice<Step>, in tree: Any, with value: Any) -> Any {
        guard let step = path.first else { return value }
        switch step {
        case .key(let key):
            guard var object = tree as? [String: Any] else {
                fatalError("the test path does not match the JSON at \(key)")
            }
            object[key] = replacing(path.dropFirst(), in: object[key] ?? NSNull(), with: value)
            return object
        case .index(let index):
            guard var array = tree as? [Any], array.indices.contains(index) else {
                fatalError("the test path does not match the JSON at \(index)")
            }
            array[index] = replacing(path.dropFirst(), in: array[index], with: value)
            return array
        }
    }
}
