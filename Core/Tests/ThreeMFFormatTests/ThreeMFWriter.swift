import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Builds 3MF packages in memory, correct ones and broken ones.
struct ThreeMFWriter {
    struct Mesh {
        /// Text, so that a test can write something that is not a number.
        var vertices: [[String]]
        var triangles: [Triangle]

        init(vertices: [[Double]], triangles: [[Int]]) {
            self.vertices = vertices.map { $0.map { "\($0)" } }
            self.triangles = triangles.map { Triangle(corners: $0) }
        }
    }

    struct Triangle {
        var corners: [Int]
        var pid: Int?
        var p1: Int?
    }

    /// A component or an item of the build.
    struct Reference {
        var object: Int
        var path: String?
        var transform: String?

        init(_ object: Int, path: String? = nil, transform: [Double]? = nil) {
            self.object = object
            self.path = path
            self.transform = transform.map { $0.map { "\($0)" }.joined(separator: " ") }
        }
    }

    struct Object {
        enum Content {
            case mesh(Mesh)
            case components([Reference])
        }

        var id: Int
        var type: String?
        var name: String?
        var pid: Int?
        var pindex: Int?
        var content: Content
    }

    struct ModelPart {
        var unit: String? = "millimeter"
        var application: String?
        /// XML before the objects, for the groups of colors.
        var resources = ""
        var objects: [Object] = []
        var items: [Reference] = []
        /// Written instead of everything above.
        var raw: String?

        var xml: String {
            if let raw { return raw }
            var text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<model"
            text += attribute("unit", unit)
            text += " xmlns=\"http://schemas.microsoft.com/3dmanufacturing/core/2015/02\""
            text += " xmlns:m=\"http://schemas.microsoft.com/3dmanufacturing/material/2015/02\""
            // Not the usual prefix: only the namespace matters.
            text += " xmlns:prod=\"http://schemas.microsoft.com/3dmanufacturing/production/2015/06\">\n"
            if let application { text += "<metadata name=\"Application\">\(application)</metadata>\n" }
            text += "<resources>\n\(resources)\n"
            for object in objects { text += objectXML(object) }
            text += "</resources>\n<build>\n"
            for item in items { text += referenceXML(item, element: "item") }
            return text + "</build>\n</model>\n"
        }

        private func objectXML(_ object: Object) -> String {
            var text = "<object id=\"\(object.id)\"" + attribute("type", object.type) + attribute("name", object.name)
            text += attribute("pid", object.pid) + attribute("pindex", object.pindex) + ">\n"
            switch object.content {
            case .mesh(let mesh):
                text += "<mesh>\n<vertices>\n"
                for v in mesh.vertices { text += "<vertex x=\"\(v[0])\" y=\"\(v[1])\" z=\"\(v[2])\"/>\n" }
                text += "</vertices>\n<triangles>\n"
                for triangle in mesh.triangles {
                    let v = triangle.corners
                    text += "<triangle v1=\"\(v[0])\" v2=\"\(v[1])\" v3=\"\(v[2])\""
                    text += attribute("pid", triangle.pid) + attribute("p1", triangle.p1) + "/>\n"
                }
                text += "</triangles>\n</mesh>\n"
            case .components(let components):
                text += "<components>\n"
                for component in components { text += referenceXML(component, element: "component") }
                text += "</components>\n"
            }
            return text + "</object>\n"
        }

        private func referenceXML(_ reference: Reference, element: String) -> String {
            "<\(element) objectid=\"\(reference.object)\"" + attribute("prod:path", reference.path)
                + attribute("transform", reference.transform) + "/>\n"
        }

        private func attribute<Value>(_ name: String, _ value: Value?) -> String {
            value.map { " \(name)=\"\($0)\"" } ?? ""
        }
    }

    var root = ModelPart()
    var rootPath = "3D/3dmodel.model"
    /// What `_rels/.rels` says; nil for a package without this file.
    var rootTarget: String? = "/3D/3dmodel.model"
    /// By the name in the archive.
    var otherParts: [String: ModelPart] = [:]
    /// `Metadata/thumbnail.png`
    var thumbnail: Data?
    /// `Metadata/plate_1.png`
    var plate: Data?

    /// The only place that knows `ZipWriter`.
    func build(isZip64: Bool = false) -> Data {
        var files: [(name: String, data: Data, isStored: Bool)] = []
        files.append(("[Content_Types].xml", Data(Self.contentTypes.utf8), false))
        if let rootTarget { files.append(("_rels/.rels", Data(Self.relationships(to: rootTarget).utf8), false)) }
        files.append((rootPath, Data(root.xml.utf8), false))
        for (name, part) in otherParts.sorted(by: { $0.key < $1.key }) {
            files.append((name, Data(part.xml.utf8), false))
        }
        // Pictures do not compress. What is stored is read as a slice of the file.
        if let thumbnail { files.append(("Metadata/thumbnail.png", thumbnail, true)) }
        if let plate { files.append(("Metadata/plate_1.png", plate, true)) }

        var zip = ZipWriter(isZip64: isZip64)
        for file in files {
            zip = zip.add(name: file.name, data: file.data, method: file.isStored ? .stored : .deflated)
        }
        return zip.build()
    }

    private static let contentTypes = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/>
        <Default Extension="png" ContentType="image/png"/>
        </Types>
        """

    private static func relationships(to target: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rel0" Target="/Metadata/thumbnail.png" \
        Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/thumbnail"/>
        <Relationship Id="rel1" Target="\(target)" \
        Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/>
        </Relationships>
        """
    }
}

// MARK: - Samples

extension ThreeMFWriter {
    /// One object with the mesh, placed as it is.
    init(_ mesh: Mesh) {
        root.objects = [Object(id: 1, name: "body", content: .mesh(mesh))]
        root.items = [Reference(1)]
    }

    /// Changes the mesh of an object of the root part.
    mutating func editMesh(ofObject index: Int = 0, _ edit: (inout Mesh) -> Void) {
        guard case .mesh(var mesh) = root.objects[index].content else { return }
        edit(&mesh)
        root.objects[index].content = .mesh(mesh)
    }

    /// 8 by 8 pixels.
    static func picture(_ type: UTType = .png, gray: CGFloat = 0, frames: Int = 1) -> Data {
        let context = CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, frames, nil)!
        for _ in 0..<frames { CGImageDestinationAddImage(destination, context.makeImage()!, nil) }
        precondition(CGImageDestinationFinalize(destination), "cannot write the picture")
        return data as Data
    }
}

extension ThreeMFWriter.Mesh {
    /// From zero to `side` along each axis: 8 vertices, 12 triangles facing outwards, two for each
    /// face. The first two are the bottom.
    static func cube(side: Double = 10) -> Self {
        Self(
            vertices: (0..<8).map { [Double($0 & 1) * side, Double(($0 >> 1) & 1) * side, Double($0 >> 2) * side] },
            triangles: [
                [0, 2, 1], [1, 2, 3], [4, 5, 6], [5, 7, 6], [0, 1, 4], [1, 5, 4],
                [2, 6, 3], [3, 6, 7], [0, 4, 2], [2, 4, 6], [1, 3, 5], [3, 7, 5],
            ])
    }

    /// Around the Z axis, closed: two rings, then the centers of the bottom and the top.
    static func cylinder(segments n: Int, radius: Double = 10, height: Double = 20) -> Self {
        var vertices: [[Double]] = []
        for z in [0, height] {
            for i in 0..<n {
                let angle = 2 * Double.pi * Double(i) / Double(n)
                vertices.append([radius * cos(angle), radius * sin(angle), z])
            }
        }
        vertices += [[0, 0, 0], [0, 0, height]]
        var triangles: [[Int]] = []
        for i in 0..<n {
            let j = (i + 1) % n
            triangles += [[i, j, n + j], [i, n + j, n + i], [2 * n, j, i], [2 * n + 1, n + i, n + j]]
        }
        return Self(vertices: vertices, triangles: triangles)
    }
}
