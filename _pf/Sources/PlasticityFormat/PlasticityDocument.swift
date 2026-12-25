import Foundation
import simd

/// Everything a viewer needs from a `.plasticity` file.
public struct PlasticityDocument: Sendable {
    /// `asset.generator`, for example "Plasticity 26.2.10".
    public var generator: String?
    /// `asset.version`, for example "2.8".
    public var formatVersion: String?
    /// `units.length` as stored. This is the display unit; coordinates are always metres.
    public var lengthUnit: String?
    /// One entry per mesh definition that is used by at least one instance.
    public var meshes: [PlasticityMesh]
    /// Visible drawable occurrences in scene order.
    public var instances: [PlasticityInstance]
    /// Camera of the first viewport.
    public var camera: PlasticityCamera?
    /// Bytes of the thumbnail chunk. They are not checked to be a valid PNG.
    public var thumbnailPNG: Data?
    /// What could not be read, and why.
    public var skipped: [PlasticitySkipped]

    public init(
        generator: String? = nil,
        formatVersion: String? = nil,
        lengthUnit: String? = nil,
        meshes: [PlasticityMesh] = [],
        instances: [PlasticityInstance] = [],
        camera: PlasticityCamera? = nil,
        thumbnailPNG: Data? = nil,
        skipped: [PlasticitySkipped] = []
    ) {
        self.generator = generator
        self.formatVersion = formatVersion
        self.lengthUnit = lengthUnit
        self.meshes = meshes
        self.instances = instances
        self.camera = camera
        self.thumbnailPNG = thumbnailPNG
        self.skipped = skipped
    }
}

/// Display mesh of a part, in metres, Z up.
public struct PlasticityMesh: Sendable {
    public var positions: [SIMD3<Float>]
    /// Same count as `positions`. A normal that is not finite in the file is zero here.
    public var normals: [SIMD3<Float>]
    /// Three per triangle; every index is less than `positions.count`.
    public var indices: [UInt32]
    /// Edge lines as separate segments: vertices 0 and 1 are the ends of the first one, 2 and 3
    /// of the second, and so on. The count is even.
    public var edgeVertices: [SIMD3<Float>]

    public init(
        positions: [SIMD3<Float>] = [],
        normals: [SIMD3<Float>] = [],
        indices: [UInt32] = [],
        edgeVertices: [SIMD3<Float>] = []
    ) {
        self.positions = positions
        self.normals = normals
        self.indices = indices
        self.edgeVertices = edgeVertices
    }
}

/// One visible occurrence of a mesh in the scene.
public struct PlasticityInstance: Sendable {
    /// Name of the part node, also when the part is drawn through an instance; "" if it has none.
    public var name: String
    /// Index into `PlasticityDocument.meshes`.
    public var meshIndex: Int
    /// Mesh to world, in metres. Mirrored instances are common: their determinant is negative,
    /// which reverses the winding of the triangles.
    public var transform: simd_float4x4
    /// `baseColorFactor` as stored, in linear light, not sRGB encoded. nil if there is no
    /// material or it has no color.
    public var baseColor: SIMD4<Float>?

    public init(name: String, meshIndex: Int, transform: simd_float4x4, baseColor: SIMD4<Float>? = nil) {
        self.name = name
        self.meshIndex = meshIndex
        self.transform = transform
        self.baseColor = baseColor
    }
}

/// Camera saved with a viewport.
public struct PlasticityCamera: Sendable {
    public var isOrthographic: Bool
    public var position: SIMD3<Float>
    /// Camera to world, as stored, not normalized. The camera looks along its -Z axis, +Y is up.
    public var rotation: simd_quatf
    public var target: SIMD3<Float>?

    public init(isOrthographic: Bool, position: SIMD3<Float>, rotation: simd_quatf, target: SIMD3<Float>? = nil) {
        self.isOrthographic = isOrthographic
        self.position = position
        self.rotation = rotation
        self.target = target
    }
}

/// A part of the file that could not be read.
public struct PlasticitySkipped: Sendable, Equatable {
    /// Name of the affected node; nil if it has none or the problem is not tied to a node.
    public var name: String?
    public var reason: String
    /// How many visible occurrences are not in `instances` because of this. A group or an instance
    /// that is dropped as a whole counts as one. 0 if every part is there, for example when only a
    /// material, the camera or edge lines are unreadable.
    public var missingParts: Int

    public init(name: String?, reason: String, missingParts: Int = 0) {
        self.name = name
        self.reason = reason
        self.missingParts = missingParts
    }
}
