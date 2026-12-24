import Foundation
import simd

public enum PlasticityError: Error, Equatable {
    /// The file does not start with the `plasticity` signature.
    case notPlasticity
    /// The file ends before its header or JSON chunk does.
    case truncated
    case unsupportedContainerVersion(UInt32)
    /// The JSON is unusable, there is no scene root, or there are too many chunks.
    case corrupt(String)
    /// The file may be fine, but it needs more than `PlasticityLimits` allow.
    case limitExceeded(String)
    case cancelled
}

/// Bounds on the work and memory that one file may cause.
public struct PlasticityLimits: Sendable {
    public var maxFileBytes: Int64
    public var maxNodes: Int
    /// Nesting below a scene root, which is at depth 0. Deeper nodes are skipped.
    public var maxDepth: Int
    public var maxInstances: Int
    /// Counts each mesh definition once, however many instances it has.
    public var maxTotalTriangles: Int
    /// Bounds the memory for vertices and indices to this many times the size of the binary
    /// buffer, because any number of primitives may refer to the same bytes. Decoding every
    /// byte once takes at most 2 times its size, so the rest is room for shared buffer views.
    public var maxDecodedBytesPerBufferByte: Int

    /// Bounds the JSON chunk before it is parsed, because the parsed tree takes several times its size.
    public var maxJSONBytes: Int

    public static let `default` = PlasticityLimits()

    public init(
        maxFileBytes: Int64 = 2 * 1024 * 1024 * 1024,
        maxNodes: Int = 1_000_000,
        maxDepth: Int = 64,
        maxInstances: Int = 1_000_000,
        maxTotalTriangles: Int = 20_000_000,
        maxDecodedBytesPerBufferByte: Int = 4,
        maxJSONBytes: Int = 256 * 1024 * 1024
    ) {
        self.maxFileBytes = maxFileBytes
        self.maxNodes = maxNodes
        self.maxDepth = maxDepth
        self.maxInstances = maxInstances
        self.maxTotalTriangles = maxTotalTriangles
        self.maxDecodedBytesPerBufferByte = maxDecodedBytesPerBufferByte
        self.maxJSONBytes = maxJSONBytes
    }
}

/// Reads `.plasticity` files.
///
/// Reading throws when the scene cannot be used at all:
/// - the signature or the container version is wrong;
/// - the file ends inside the header or the JSON chunk, or has no JSON chunk;
/// - the file has more than 1024 chunks;
/// - the JSON cannot be parsed or is not an object;
/// - there is no scene root;
/// - one of `PlasticityLimits` is exceeded, except `maxDepth`;
/// - reading is cancelled.
///
/// It then throws even if the file holds an intact thumbnail. All other problems are listed
/// in `PlasticityDocument.skipped`, and the rest of the file is returned; `instances` is
/// empty if no mesh can be read.
public enum PlasticityFile {
    /// Throws `PlasticityError`, or a Foundation error if the file cannot be opened.
    public static func read(
        _ url: URL,
        limits: PlasticityLimits = .default,
        isCancelled: () -> Bool = { false }
    ) throws -> PlasticityDocument {
        if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            try checkFileSize(size, limits: limits)
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try read(data, limits: limits, isCancelled: isCancelled)
    }

    public static func read(
        _ data: Data,
        limits: PlasticityLimits = .default,
        isCancelled: () -> Bool = { false }
    ) throws -> PlasticityDocument {
        try checkFileSize(data.count, limits: limits)
        let container = try Container(data)
        if isCancelled() { throw PlasticityError.cancelled }

        guard container.json.count <= limits.maxJSONBytes else {
            throw PlasticityError.limitExceeded("the JSON chunk is larger than \(limits.maxJSONBytes) bytes")
        }
        guard let parsed = try? JSONSerialization.jsonObject(with: container.json) else {
            throw PlasticityError.corrupt("the JSON chunk cannot be parsed")
        }
        guard let json = JSONValue.object(parsed) else {
            throw PlasticityError.corrupt("the JSON chunk is not an object")
        }

        var log = SkipLog(entries: container.problems)
        let scene = try Scene(json, limits: limits)
        var walker = SceneWalker(scene: scene, limits: limits, log: log)
        let parts = try walker.walk(isCancelled: isCancelled)
        log = walker.log

        var document = PlasticityDocument()
        try readMeshes(of: parts, json: json, bin: container.bin, limits: limits,
                       into: &document, log: &log, isCancelled: isCancelled)

        let asset = JSONValue.object(json["asset"])
        document.generator = JSONValue.string(asset?["generator"])
        document.formatVersion = JSONValue.text(asset?["version"])
        document.lengthUnit = JSONValue.string(JSONValue.object(json["units"])?["length"])
        document.camera = readCamera(json, log: &log)
        document.thumbnailPNG = container.thumbnail
        document.skipped = log.entries
        return document
    }

    private static func checkFileSize(_ size: Int, limits: PlasticityLimits) throws {
        if Int64(size) > limits.maxFileBytes {
            throw PlasticityError.limitExceeded("the file is larger than \(limits.maxFileBytes) bytes")
        }
    }

    /// Reads every mesh that `parts` use once, and drops the parts whose mesh is unreadable.
    private static func readMeshes(
        of parts: [ScenePart],
        json: [String: Any],
        bin: Data,
        limits: PlasticityLimits,
        into document: inout PlasticityDocument,
        log: inout SkipLog,
        isCancelled: () -> Bool
    ) throws {
        var reader = MeshReader(json: json, bin: bin, limits: limits)
        enum Slot {
            /// Index in the document.
            case mesh(Int)
            /// Index of its entry in the log.
            case unreadable(Int)
        }
        // By the index in the file.
        var slots: [Int: Slot] = [:]

        for part in parts {
            let slot: Slot
            if let known = slots[part.mesh] {
                slot = known
            } else {
                if isCancelled() { throw PlasticityError.cancelled }
                do {
                    let result = try reader.read(part.mesh)
                    if let problem = result.edgeProblem {
                        log.add(name: part.name, reason: problem)
                    }
                    slot = .mesh(document.meshes.count)
                    document.meshes.append(result.mesh)
                } catch let error as Unreadable {
                    slot = .unreadable(log.add(name: part.name, reason: error.reason))
                }
                slots[part.mesh] = slot
            }
            switch slot {
            case .unreadable(let entry):
                log.addMissingPart(toEntry: entry)
            case .mesh(let index):
                document.instances.append(PlasticityInstance(
                    name: part.name ?? "",
                    meshIndex: index,
                    transform: part.transform,
                    baseColor: part.baseColor
                ))
            }
        }
    }

    private static func readCamera(_ json: [String: Any], log: inout SkipLog) -> PlasticityCamera? {
        guard let viewport = JSONValue.object(JSONValue.array(json["viewports"])?.first),
              let stored = JSONValue.present(viewport["camera"]) else {
            return nil
        }
        guard let camera = JSONValue.object(stored),
              let position = JSONValue.floats(camera["translation"], count: 3),
              let rotation = JSONValue.floats(camera["rotation"], count: 4),
              rotation.contains(where: { $0 != 0 }) else {
            log.add(name: nil, reason: "the camera is unreadable")
            return nil
        }
        let target = JSONValue.floats(viewport["target"], count: 3)
        return PlasticityCamera(
            isOrthographic: JSONValue.string(camera["type"]) == "orthographic",
            position: SIMD3<Float>(position[0], position[1], position[2]),
            rotation: simd_quatf(ix: rotation[0], iy: rotation[1], iz: rotation[2], r: rotation[3]),
            target: target.map { SIMD3<Float>($0[0], $0[1], $0[2]) }
        )
    }
}

/// A local problem: it ends up in `skipped` and does not stop reading.
struct Unreadable: Error {
    let reason: String
}

/// Collects `skipped` entries. A broken node that is drawn many times is reported once, with
/// the number of parts it misses.
struct SkipLog {
    private struct Key: Hashable {
        let node: Int
        let reason: String
    }

    private(set) var entries: [PlasticitySkipped]
    /// Index into `entries`.
    private var seen: [Key: Int] = [:]

    init(entries: [PlasticitySkipped] = []) {
        self.entries = entries
    }

    /// Returns the index of the new entry.
    @discardableResult
    mutating func add(name: String?, reason: String, missingParts: Int = 0) -> Int {
        entries.append(PlasticitySkipped(name: name, reason: reason, missingParts: missingParts))
        return entries.count - 1
    }

    mutating func add(node: Int, name: String?, reason: String, missingParts: Int) {
        let key = Key(node: node, reason: reason)
        if let entry = seen[key] {
            entries[entry].missingParts += missingParts
        } else {
            seen[key] = add(name: name, reason: reason, missingParts: missingParts)
        }
    }

    mutating func addMissingPart(toEntry entry: Int) {
        entries[entry].missingParts += 1
    }
}
