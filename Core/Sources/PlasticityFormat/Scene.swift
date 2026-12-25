import Foundation
import simd

/// The scene tables of the JSON chunk, decoded once. Broken entries keep their place
/// and are reported only when the scene uses them.
struct Scene {
    struct Node {
        enum Content {
            case item(Int)
            case group(Int)
            case empty(Int)
            /// None of the known kinds; ignored.
            case nothing
        }

        var name: String?
        var isHidden = false
        var material: Int?
        var transform: simd_double4x4?
        var content = Content.nothing
        /// Why the node cannot be used, if it cannot.
        var problem: String?
    }

    enum Item {
        /// A curve or sketch, which has no display mesh.
        case withoutMesh
        case mesh(Int)
        case unreadable
    }

    enum Empty {
        case instance(of: Int)
        case other
        case unreadable
    }

    enum Material {
        case color(SIMD4<Float>?)
        case unreadable
    }

    /// Stands in for an index that is not an integer. It is out of range in every table.
    private static let invalidIndex = -1

    let nodes: [Node]
    /// Node indices of each group; nil marks an unreadable group.
    let groups: [[Int]?]
    let items: [Item]
    let empties: [Empty]
    let materials: [Material]
    /// Group nodes that are in no group. Never empty.
    let roots: [Int]

    init(_ json: [String: Any], limits: PlasticityLimits) throws {
        let storedNodes = JSONValue.array(json["nodes"]) ?? []
        guard storedNodes.count <= limits.maxNodes else {
            throw PlasticityError.limitExceeded("more than \(limits.maxNodes) nodes")
        }
        let nodes = storedNodes.map { Self.node($0) }
        let groups = (JSONValue.array(json["groups"]) ?? []).map { Self.group($0) }

        var isChild = [Bool](repeating: false, count: nodes.count)
        for case let children? in groups {
            for child in children where isChild.indices.contains(child) {
                isChild[child] = true
            }
        }
        let roots = nodes.indices.filter { index in
            if case .group = nodes[index].content { return !isChild[index] }
            return false
        }
        guard !roots.isEmpty else {
            throw PlasticityError.corrupt("there is no scene root")
        }

        self.nodes = nodes
        self.groups = groups
        self.roots = roots
        items = (JSONValue.array(json["items"]) ?? []).map { Self.item($0) }
        empties = (JSONValue.array(json["empties"]) ?? []).map { Self.empty($0) }
        materials = (JSONValue.array(json["materials"]) ?? []).map { Self.material($0) }
    }

    private static func index(_ value: Any) -> Int {
        JSONValue.int(value) ?? invalidIndex
    }

    private static func node(_ value: Any) -> Node {
        var node = Node()
        guard let object = JSONValue.object(value) else {
            node.problem = "the node is unreadable"
            return node
        }
        node.name = JSONValue.string(object["name"])
        node.isHidden = JSONValue.isTrue(object["hidden"]) || JSONValue.isTrue(object["invisible"])
        node.material = JSONValue.present(object["material"]).map { index($0) }

        if let group = JSONValue.present(object["group"]) {
            node.content = .group(index(group))
        } else if let empty = JSONValue.present(object["empty"]) {
            node.content = .empty(index(empty))
        } else if let item = JSONValue.present(object["item"]) {
            node.content = .item(index(item))
        }

        if let transform = JSONValue.present(object["transform"]) {
            if let m = JSONValue.doubles(transform, count: 16) {
                node.transform = simd_double4x4(columns: (
                    SIMD4<Double>(m[0], m[1], m[2], m[3]),
                    SIMD4<Double>(m[4], m[5], m[6], m[7]),
                    SIMD4<Double>(m[8], m[9], m[10], m[11]),
                    SIMD4<Double>(m[12], m[13], m[14], m[15])
                ))
            } else {
                node.problem = "the transform is unreadable"
            }
        }
        return node
    }

    private static func group(_ value: Any) -> [Int]? {
        JSONValue.array(JSONValue.object(value)?["children"])?.map { index($0) }
    }

    private static func item(_ value: Any) -> Item {
        guard let object = JSONValue.object(value) else { return .unreadable }
        guard let stored = JSONValue.present(object["lods"]) else { return .withoutMesh }
        guard let lods = JSONValue.array(stored) else { return .unreadable }
        guard let first = lods.first else { return .withoutMesh }
        guard let mesh = JSONValue.int(JSONValue.object(first)?["mesh"]) else { return .unreadable }
        return .mesh(mesh)
    }

    private static func empty(_ value: Any) -> Empty {
        guard let object = JSONValue.object(value) else { return .unreadable }
        guard JSONValue.string(object["type"]) == "Instance" else { return .other }
        guard let node = JSONValue.int(object["node"]) else { return .unreadable }
        return .instance(of: node)
    }

    private static func material(_ value: Any) -> Material {
        guard let object = JSONValue.object(value) else { return .unreadable }
        let surface = JSONValue.object(object["pbrMetallicRoughness"])
        guard let stored = JSONValue.present(surface?["baseColorFactor"]) else { return .color(nil) }
        guard let c = JSONValue.floats(stored, count: 4) else { return .unreadable }
        return .color(SIMD4<Float>(c[0], c[1], c[2], c[3]))
    }
}

/// A visible part found in the scene; its mesh is not read yet.
struct ScenePart {
    let name: String?
    /// Index into the `meshes` of the file, not checked.
    let mesh: Int
    let transform: simd_float4x4
    let baseColor: SIMD4<Float>?
}

/// Lists the visible parts depth first. Uses an explicit stack, so nesting cannot
/// overflow the call stack whatever `maxDepth` is.
struct SceneWalker {
    /// What a node inherits from the path that leads to it.
    private struct Context {
        var transform = matrix_identity_double4x4
        /// Material of the nearest instance node that has one.
        var instanceMaterial: Int?
        /// Material of the nearest group that has one.
        var groupMaterial: Int?
        /// The node is reached as the source of an instance, not at its own place.
        var isInstanceSource = false
    }

    private struct Frame {
        let node: Int
        let children: [Int]
        var next = 0
        let context: Context
    }

    private let scene: Scene
    private let limits: PlasticityLimits
    /// Nested instances can multiply without ever drawing a part, so `maxInstances`
    /// alone does not bound the walk.
    private let maxVisits: Int

    private(set) var log: SkipLog
    private var parts: [ScenePart] = []
    private var path: [Frame] = []
    private var isOnPath: [Bool]
    private var visits = 0

    init(scene: Scene, limits: PlasticityLimits, log: SkipLog) {
        self.scene = scene
        self.limits = limits
        self.log = log
        isOnPath = [Bool](repeating: false, count: scene.nodes.count)
        let (visits, overflow) = limits.maxInstances.multipliedReportingOverflow(by: 4)
        let (total, totalOverflow) = visits.addingReportingOverflow(limits.maxNodes)
        maxVisits = overflow || totalOverflow ? Int.max : total
    }

    mutating func walk(isCancelled: () -> Bool) throws -> [ScenePart] {
        for root in scene.roots {
            if isCancelled() { throw PlasticityError.cancelled }
            try visit(root, context: Context())

            while let top = path.indices.last {
                let frame = path[top]
                guard frame.next < frame.children.count else {
                    isOnPath[frame.node] = false
                    path.removeLast()
                    continue
                }
                // Between top-level nodes, and now and then inside large ones.
                if top == 0 || visits % 1024 == 0, isCancelled() {
                    throw PlasticityError.cancelled
                }
                path[top].next += 1
                try visit(frame.children[frame.next], context: frame.context)
            }
        }
        return parts
    }

    private mutating func visit(_ index: Int, context: Context) throws {
        visits += 1
        guard visits <= maxVisits else {
            throw PlasticityError.limitExceeded("the scene expands to too many nodes")
        }
        guard scene.nodes.indices.contains(index) else {
            if let parent = path.last?.node {
                skip(parent, "a child node index is out of range")
            }
            return
        }
        let node = scene.nodes[index]
        if isOnPath[index] {
            skip(index, "cycle")
            return
        }
        if node.isHidden && !context.isInstanceSource {
            return
        }
        if path.count > limits.maxDepth {
            skip(index, "too deep")
            return
        }
        if let problem = node.problem {
            skip(index, problem)
            return
        }

        var inner = context
        inner.isInstanceSource = false
        if let transform = node.transform {
            inner.transform = context.transform * transform
        }

        switch node.content {
        case .group(let group):
            guard scene.groups.indices.contains(group), let children = scene.groups[group] else {
                skip(index, "the group is unreadable")
                return
            }
            inner.groupMaterial = node.material ?? context.groupMaterial
            enter(index, children: children, context: inner)

        case .empty(let empty):
            guard scene.empties.indices.contains(empty) else {
                skip(index, "the instance is unreadable")
                return
            }
            switch scene.empties[empty] {
            case .instance(let source):
                inner.instanceMaterial = node.material ?? context.instanceMaterial
                inner.isInstanceSource = true
                enter(index, children: [source], context: inner)
            case .other:
                break
            case .unreadable:
                skip(index, "the instance is unreadable")
            }

        case .item(let item):
            guard scene.items.indices.contains(item) else {
                skip(index, "the item is unreadable")
                return
            }
            switch scene.items[item] {
            case .mesh(let mesh):
                let material = node.material ?? context.instanceMaterial ?? context.groupMaterial
                try addPart(index, name: node.name, mesh: mesh, transform: inner.transform, material: material)
            case .withoutMesh:
                break
            case .unreadable:
                skip(index, "the item is unreadable")
            }

        case .nothing:
            break
        }
    }

    private mutating func enter(_ node: Int, children: [Int], context: Context) {
        isOnPath[node] = true
        path.append(Frame(node: node, children: children, context: context))
    }

    private mutating func addPart(
        _ index: Int,
        name: String?,
        mesh: Int,
        transform: simd_double4x4,
        material: Int?
    ) throws {
        let columns = [
            SIMD4<Float>(transform.columns.0),
            SIMD4<Float>(transform.columns.1),
            SIMD4<Float>(transform.columns.2),
            SIMD4<Float>(transform.columns.3)
        ]
        guard columns.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite }) else {
            skip(index, "the transform is out of range")
            return
        }
        guard parts.count < limits.maxInstances else {
            throw PlasticityError.limitExceeded("more than \(limits.maxInstances) instances")
        }
        parts.append(ScenePart(
            name: name,
            mesh: mesh,
            transform: simd_float4x4(columns: (columns[0], columns[1], columns[2], columns[3])),
            baseColor: baseColor(ofMaterial: material, usedBy: index)
        ))
    }

    /// A part with a broken material is still drawn, without a color.
    private mutating func baseColor(ofMaterial material: Int?, usedBy node: Int) -> SIMD4<Float>? {
        guard let material else { return nil }
        if scene.materials.indices.contains(material), case .color(let color) = scene.materials[material] {
            return color
        }
        skip(node, "the material is unreadable", missingParts: 0)
        return nil
    }

    private mutating func skip(_ node: Int, _ reason: String, missingParts: Int = 1) {
        log.add(node: node, name: scene.nodes[node].name, reason: reason, missingParts: missingParts)
    }
}
