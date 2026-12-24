import Foundation
import ModelCore
import simd

/// What one model part of the archive holds. Lengths are in the units of the file.
struct ThreeMFModelPart {
    var millimetersInUnit = 1.0
    /// The program that wrote the file.
    var application: String?
    var objects: [UInt32: ThreeMFObject] = [:]
    /// By the identifier of the group; nil for a color that cannot be read.
    var colors: [UInt32: [ThreeMFColor?]] = [:]
    var items: [ThreeMFReference] = []

    /// nil if there is no such color. Textures and mixtures are not read, so theirs are missing too.
    func color(_ reference: ThreeMFColorReference) -> ThreeMFColor? {
        guard let group = colors[reference.group], Int(reference.index) < group.count else { return nil }
        return group[Int(reference.index)]
    }
}

struct ThreeMFObject {
    enum Content {
        /// Empty for an object without any content.
        case mesh(ThreeMFMesh)
        case components([ThreeMFReference])
    }

    var name = ""
    /// Supports and helper objects are not drawn. Says nothing about an object made of components:
    /// each of those has a type of its own.
    var isDrawn = true
    /// For the triangles without a color of their own.
    var color = ThreeMFColorReference()
    var content = Content.mesh(ThreeMFMesh())
}

struct ThreeMFMesh {
    /// Vertices that cannot be read are NaN: the others keep their indices.
    var vertices: [SIMD3<Float>] = []
    /// Three for each triangle; may point outside of `vertices`.
    var indices: [UInt32] = []
    /// One for each triangle, or empty if none has a color of its own.
    var triangleColors: [ThreeMFColorReference] = []
}

/// Opaque, in sRGB, a byte for each channel.
struct ThreeMFColor: Hashable {
    /// 0xRRGGBB
    var rgb: UInt32

    var rgba: SIMD4<Float> {
        func channel(_ shift: UInt32) -> Float { Float(rgb >> shift & 0xFF) / 255 }
        return SIMD4(channel(16), channel(8), channel(0), 1)
    }
}

/// There is one for every triangle of a colored mesh, so it is kept small.
struct ThreeMFColorReference: Equatable {
    static let missing = UInt32.max

    /// The identifier of the group.
    var group = missing
    var index = missing
}

/// An item of the build or a component of an object.
struct ThreeMFReference {
    /// nil if it cannot be read.
    var objectID: UInt32?
    var path = ThreeMFPath.same
    /// nil if it cannot be read.
    var transform: simd_double4x4?
}

/// A mesh to be drawn.
struct ThreeMFOccurrence {
    var name: String
    var mesh: ThreeMFMesh
    /// To the space of the whole model, still in the units of the file.
    var toModel: simd_double4x4
    /// Holds the colors that the mesh refers to.
    var part: ThreeMFModelPart
    var objectColor: ThreeMFColorReference

    /// Colors cannot change inside a triangle, the one of the first corner counts.
    func color(_ triangleColor: ThreeMFColorReference) -> ThreeMFColor? {
        let byDefault = part.color(objectColor)
        // Without an index the default of the object counts, whatever the group is.
        guard triangleColor.index != ThreeMFColorReference.missing else { return byDefault }
        var own = triangleColor
        if own.group == ThreeMFColorReference.missing { own.group = objectColor.group }
        return part.color(own) ?? byDefault
    }
}

/// The model part an object is in.
enum ThreeMFPath: Equatable {
    case same
    /// Normalized and in lower case, as names in the archive ignore the case. This is done once,
    /// while parsing: a reference may be followed thousands of times.
    case part(String)
    case unreadable

    /// Far more than any real path has.
    static let maxLength = 1024

    /// Without the leading "/"; nil if the path is very long or not a plain one inside the archive.
    static func normalized(_ path: String) -> String? {
        guard path.utf8.count <= maxLength else { return nil }
        let relative = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let names = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !relative.contains("\\"), names.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        return relative
    }
}

/// Follows the build and the components down to the meshes.
struct ThreeMFAssembler {
    /// Every part becomes scene nodes of its own, see `PlasticityLoader`.
    static let maxParts = 10_000
    /// Levels of objects; the item of the build points to the first one.
    static let maxDepth = 32
    /// A small file can describe billions of references that lead to nothing, so not only
    /// the meshes are counted.
    private static let maxVisits = 200_000

    private struct Node: Equatable {
        var part: String
        var object: UInt32
    }

    private(set) var occurrences: [ThreeMFOccurrence] = []
    private(set) var unreadCount = 0
    /// The limit for the triangles of all occurrences, and for their vertices.
    private let maxTriangles: Int
    private var triangles = 0
    private var vertices = 0
    private var visits = 0
    /// By the path in lower case.
    private var parts: [String: ThreeMFModelPart] = [:]
    private var unreadableParts: Set<String> = []

    init(maxTriangles: Int) {
        self.maxTriangles = maxTriangles
    }

    /// `loadPart` gets the path of another model part and returns nil if it cannot be read.
    mutating func addBuild(
        of root: ThreeMFModelPart, at rootPath: String, isCancelled: () -> Bool,
        loadPart: (String) throws -> ThreeMFModelPart?
    ) throws {
        let rootPath = rootPath.lowercased()
        parts[rootPath] = root
        for item in root.items {
            try add(
                item, from: rootPath, to: matrix_identity_double4x4, ancestors: [],
                isCancelled: isCancelled, loadPart: loadPart)
        }
    }

    private mutating func add(
        _ reference: ThreeMFReference, from currentPath: String, to parent: simd_double4x4, ancestors: [Node],
        isCancelled: () -> Bool, loadPart: (String) throws -> ThreeMFModelPart?
    ) throws {
        if isCancelled() { throw ModelError.cancelled }
        visits += 1
        if visits > Self.maxVisits { throw ModelError.tooLarge }

        let target: String? = switch reference.path {
        case .same: currentPath
        case .part(let path): path
        case .unreadable: nil
        }
        guard ancestors.count < Self.maxDepth, let path = target,
              let id = reference.objectID, let transform = reference.transform,
              let part = try part(at: path, loadPart: loadPart), let object = part.objects[id]
        else {
            unreadCount += 1
            return
        }
        let node = Node(part: path, object: id)
        guard !ancestors.contains(node) else {
            unreadCount += 1
            return
        }

        let toModel = parent * transform
        switch object.content {
        case .components(let components):
            for component in components {
                try add(
                    component, from: path, to: toModel, ancestors: ancestors + [node],
                    isCancelled: isCancelled, loadPart: loadPart)
            }
        case .mesh(let mesh):
            guard object.isDrawn else { return }
            guard !mesh.indices.isEmpty else {
                unreadCount += 1
                return
            }
            triangles += mesh.indices.count / 3
            vertices += mesh.vertices.count
            occurrences.append(ThreeMFOccurrence(
                name: object.name, mesh: mesh, toModel: toModel, part: part, objectColor: object.color))
            guard triangles <= maxTriangles, vertices <= maxTriangles, occurrences.count <= Self.maxParts else {
                throw ModelError.tooLarge
            }
        }
    }

    private mutating func part(
        at path: String, loadPart: (String) throws -> ThreeMFModelPart?
    ) throws -> ThreeMFModelPart? {
        if let part = parts[path] { return part }
        if unreadableParts.contains(path) { return nil }
        guard let part = try loadPart(path) else {
            unreadableParts.insert(path)
            return nil
        }
        parts[path] = part
        return part
    }
}
