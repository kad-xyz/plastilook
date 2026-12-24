import Foundation
import ModelCore
import simd

/// How much the model parts of one file may still take, all together. What is parsed stays in
/// memory, drawn or not, so everything counts.
struct ThreeMFBudget {
    var vertices: Int
    var triangles: Int
    /// The ones above are ignored.
    var colors = 200_000
    /// Objects, components, items of the build and groups of colors.
    var elements = 200_000
    /// Of any kind: each takes time, even one that means nothing here.
    var xmlElements = 20_000_000

    /// `limit` is for the triangles, and for the vertices.
    init(limit: Int) {
        vertices = limit
        triangles = limit
    }
}

/// Streams an XML document from an untrusted file. A subclass gets the elements.
///
/// 3MF forbids DTDs, because entities declared there can expand to gigabytes or point to other
/// files. `XMLParser` does not report every one of them, external entities are dropped silently,
/// so a document with a DOCTYPE is refused before the parsing. Should one get past that check,
/// external entities are still never loaded, and the declaration of an internal one ends the
/// parsing before it can be used.
class ThreeMFXMLReader: NSObject, XMLParserDelegate {
    private var failure: ModelError?
    private var parser: XMLParser?
    private var isCancelled: () -> Bool = { false }
    /// Elements and pieces of text.
    private var eventCount = 0
    private(set) var elementsLeft: Int
    /// The URIs each prefix stands for, the innermost one is the last.
    private var namespaces: [String: [String]] = [:]
    /// Of the element being started or ended, 1 for the root.
    private(set) var depth = 0

    init(maxElements: Int) {
        elementsLeft = maxElements
        super.init()
    }

    /// Throws `damaged` if the document is broken anywhere, even if most of it could be read.
    final func run(_ data: Data, isCancelled: () -> Bool) throws {
        if Self.hasDocumentType(data) { throw ModelError.damaged }
        try withoutActuallyEscaping(isCancelled) { isCancelled in
            let parser = XMLParser(data: data)
            self.isCancelled = isCancelled
            self.parser = parser
            // The closure must be gone before `withoutActuallyEscaping` returns.
            defer {
                parser.delegate = nil
                self.parser = nil
                self.isCancelled = { false }
            }
            parser.shouldProcessNamespaces = true
            // Attributes come with their prefix, and only this tells what it stands for.
            parser.shouldReportNamespacePrefixes = true
            parser.shouldResolveExternalEntities = false
            parser.delegate = self
            let isComplete = parser.parse()
            if let failure { throw failure }
            if !isComplete { throw ModelError.damaged }
        }
    }

    final func fail(_ error: ModelError) {
        guard failure == nil else { return }
        failure = error
        parser?.abortParsing()
    }

    /// Looks through what may come before the root element. Zeros are skipped, which makes UTF-16
    /// look like ASCII.
    private static func hasDocumentType(_ data: Data) -> Bool {
        data.withUnsafeBytes { (all: UnsafeRawBufferPointer) in
            var bytes = all.lazy.filter { $0 != 0 }.makeIterator()
            /// Goes on past the first occurrence of `end`, which has two or three bytes.
            func skip(past end: StaticString) -> Bool {
                let size = end.utf8CodeUnitCount
                var last: UInt32 = 0, wanted: UInt32 = 0
                for i in 0..<size { wanted = wanted << 8 | UInt32(end.utf8Start[i]) }
                let mask: UInt32 = size == 2 ? 0xFFFF : 0xFF_FFFF
                while let byte = bytes.next() {
                    last = (last << 8 | UInt32(byte)) & mask
                    if last == wanted { return true }
                }
                return false
            }
            while let byte = bytes.next() {
                guard byte == UInt8(ascii: "<") else { continue }
                switch bytes.next() {
                case UInt8(ascii: "?"):
                    guard skip(past: "?>") else { return false }
                case UInt8(ascii: "!"):
                    // Either a comment or the document type.
                    guard bytes.next() == UInt8(ascii: "-") else { return true }
                    _ = bytes.next()
                    guard skip(past: "-->") else { return false }
                default:
                    return false
                }
            }
            return false
        }
    }

    /// A long text or a long list of elements must not delay the cancellation.
    private func countEvent() {
        eventCount += 1
        if eventCount & 0xFFFF == 0 { checkCancelled() }
    }

    final func checkCancelled() {
        if isCancelled() { fail(.cancelled) }
    }

    /// The value of an attribute that belongs to a namespace.
    final func value(_ name: String, in namespace: String, of attributes: [String: String]) -> String? {
        for (key, value) in attributes {
            let names = key.split(separator: ":", maxSplits: 1)
            if names.count == 2, names[1] == name, namespaces[String(names[0])]?.last == namespace { return value }
        }
        return nil
    }

    // MARK: - For subclasses

    func start(_ name: String, in namespace: String, _ attributes: [String: String]) {}
    func end(_ name: String, in namespace: String) {}
    func text(_ string: String) {}

    // MARK: - XMLParserDelegate

    final func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        guard failure == nil else { return }
        depth += 1
        elementsLeft -= 1
        guard elementsLeft >= 0 else { return fail(.tooLarge) }
        countEvent()
        start(elementName, in: namespaceURI ?? "", attributeDict)
    }

    final func parser(
        _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?
    ) {
        guard failure == nil else { return }
        end(elementName, in: namespaceURI ?? "")
        depth -= 1
    }

    final func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard failure == nil else { return }
        countEvent()
        text(string)
    }

    final func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        namespaces[prefix, default: []].append(namespaceURI)
    }

    final func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
        _ = namespaces[prefix]?.popLast()
    }

    final func parser(
        _ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?
    ) { fail(.damaged) }

    final func parser(
        _ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?
    ) { fail(.damaged) }

    final func parser(
        _ parser: XMLParser, foundUnparsedEntityDeclarationWithName name: String, publicID: String?,
        systemID: String?, notationName: String?
    ) { fail(.damaged) }

    final func parser(
        _ parser: XMLParser, foundNotationDeclarationWithName name: String, publicID: String?, systemID: String?
    ) { fail(.damaged) }

    final func parser(
        _ parser: XMLParser, foundElementDeclarationWithName elementName: String, model: String
    ) { fail(.damaged) }

    final func parser(
        _ parser: XMLParser, foundAttributeDeclarationWithName attributeName: String, forElement elementName: String,
        type: String?, defaultValue: String?
    ) { fail(.damaged) }
}

/// Finds the root model part in `_rels/.rels`.
final class ThreeMFRelationshipsParser: ThreeMFXMLReader {
    private static let modelType = "http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"
    private var target: String?

    private init() {
        // Real files have a handful of relationships.
        super.init(maxElements: 100_000)
    }

    static func modelPath(in data: Data, isCancelled: () -> Bool) throws -> String? {
        let parser = ThreeMFRelationshipsParser()
        try parser.run(data, isCancelled: isCancelled)
        return parser.target
    }

    override func start(_ name: String, in namespace: String, _ attributes: [String: String]) {
        guard name == "Relationship", target == nil, attributes["Type"] == Self.modelType else { return }
        target = attributes["Target"]
    }
}

/// Reads one model part. Meshes go straight to flat arrays, there is no tree of the document.
final class ThreeMFModelParser: ThreeMFXMLReader {
    private static let core = "http://schemas.microsoft.com/3dmanufacturing/core/2015/02"
    private static let materials = "http://schemas.microsoft.com/3dmanufacturing/material/2015/02"
    private static let production = "http://schemas.microsoft.com/3dmanufacturing/production/2015/06"
    /// In bytes. An attribute may have megabytes, and one `Character` may, too. Enough for
    /// the 80 characters the badge shows.
    private static let maxTextLength = 320
    /// An archive cannot have more parts anyway, see `ZipLimits`.
    private static let maxPaths = 10_000

    private var part = ThreeMFModelPart()
    private var budget: ThreeMFBudget
    private var hasModel = false

    private var object: ThreeMFObject?
    /// nil if it cannot be read; nothing can refer to such an object.
    private var objectID: UInt32?
    private var mesh = ThreeMFMesh()
    /// Stays false in the objects that are not drawn: their meshes are not kept.
    private var isInMesh = false
    private var components: [ThreeMFReference]?
    private var colorGroupID: UInt32?
    private var colorGroup: [ThreeMFColor?] = []
    /// What the value of each path attribute means.
    private var paths: [String: ThreeMFPath] = [:]
    /// The text of the metadata being read.
    private var application: String?
    private var isApplicationFull = false

    private init(budget: ThreeMFBudget) {
        self.budget = budget
        super.init(maxElements: budget.xmlElements)
    }

    static func parse(
        _ data: Data, budget: inout ThreeMFBudget, isCancelled: () -> Bool
    ) throws -> ThreeMFModelPart {
        let parser = ThreeMFModelParser(budget: budget)
        defer {
            budget = parser.budget
            budget.xmlElements = parser.elementsLeft
        }
        try parser.run(data, isCancelled: isCancelled)
        // `XMLParser` need not mind a document without elements.
        guard parser.hasModel else { throw ModelError.damaged }
        return parser.part
    }

    // MARK: - Elements

    override func start(_ name: String, in namespace: String, _ attributes: [String: String]) {
        guard hasModel else {
            // The root element.
            guard name == "model", namespace == Self.core else { return fail(.damaged) }
            hasModel = true
            part.millimetersInUnit = Self.millimeters(in: attributes["unit"])
            return
        }
        if namespace == Self.core {
            startCore(name, attributes)
        } else if namespace == Self.materials {
            switch name {
            case "colorgroup": startColorGroup(attributes)
            case "color": addColor(attributes["color"])
            default: break
            }
        }
    }

    private func startCore(_ name: String, _ attributes: [String: String]) {
        switch name {
        // The first two are nearly the whole file.
        case "vertex":
            if isInMesh { addVertex(attributes) }
        case "triangle":
            if isInMesh { addTriangle(attributes) }
        case "object":
            startObject(attributes)
        case "mesh":
            isInMesh = object?.isDrawn == true
        case "components":
            if object != nil, components == nil { components = [] }
        case "component":
            if components != nil, takeElement() { components?.append(reference(attributes)) }
        case "item":
            if takeElement() { part.items.append(reference(attributes)) }
        case "basematerials":
            startColorGroup(attributes)
        case "base":
            addColor(attributes["displaycolor"])
        case "metadata":
            // Deeper ones belong to objects and items.
            if depth == 2, part.application == nil, attributes["name"] == "Application" {
                application = ""
                isApplicationFull = false
            }
        default:
            break
        }
    }

    override func end(_ name: String, in namespace: String) {
        if namespace == Self.core {
            switch name {
            case "mesh": isInMesh = false
            case "object": endObject()
            case "basematerials": endColorGroup()
            case "metadata":
                if let application { part.application = application }
                application = nil
            default: break
            }
        } else if namespace == Self.materials, name == "colorgroup" {
            endColorGroup()
        }
    }

    override func text(_ string: String) {
        guard application != nil, !isApplicationFull else { return }
        isApplicationFull = !Self.append(string, to: &application!)
    }

    /// Appends what fits into the limit, returns false if that is not everything.
    private static func append(_ string: String, to text: inout String) -> Bool {
        var room = maxTextLength - text.utf8.count
        for scalar in string.unicodeScalars {
            room -= UTF8.width(scalar)
            if room < 0 { return false }
            text.unicodeScalars.append(scalar)
        }
        return true
    }

    // MARK: - Objects

    private func startObject(_ attributes: [String: String]) {
        checkCancelled()
        guard takeElement() else { return }
        var object = ThreeMFObject()
        if let name = attributes["name"] { _ = Self.append(name, to: &object.name) }
        object.isDrawn = !["support", "solidsupport", "other"].contains(attributes["type"] ?? "model")
        object.color = Self.colorReference(group: attributes["pid"], index: attributes["pindex"])
        self.object = object
        objectID = Self.index(attributes["id"])
        mesh = ThreeMFMesh()
        isInMesh = false
        components = nil
    }

    private func endObject() {
        guard var object else { return }
        if let components {
            object.content = .components(components)
        } else {
            object.content = .mesh(mesh)
        }
        // Identifiers are unique in a valid file.
        if let objectID, part.objects[objectID] == nil { part.objects[objectID] = object }
        self.object = nil
        mesh = ThreeMFMesh()
        components = nil
    }

    private func addVertex(_ attributes: [String: String]) {
        budget.vertices -= 1
        guard budget.vertices >= 0 else { return fail(.tooLarge) }
        if let x = Self.number(attributes["x"]), let y = Self.number(attributes["y"]),
           let z = Self.number(attributes["z"]) {
            mesh.vertices.append(SIMD3(Float(x), Float(y), Float(z)))
        } else {
            mesh.vertices.append(SIMD3(repeating: .nan))
        }
    }

    /// One whose corners cannot be read is left out.
    private func addTriangle(_ attributes: [String: String]) {
        budget.triangles -= 1
        guard budget.triangles >= 0 else { return fail(.tooLarge) }
        guard let a = Self.index(attributes["v1"]), let b = Self.index(attributes["v2"]),
              let c = Self.index(attributes["v3"]) else { return }

        let color = Self.colorReference(group: attributes["pid"], index: attributes["p1"])
        if mesh.triangleColors.isEmpty, color.index != ThreeMFColorReference.missing {
            // The triangles before this one had no colors.
            mesh.triangleColors = Array(repeating: ThreeMFColorReference(), count: mesh.indices.count / 3)
            mesh.triangleColors.append(color)
        } else if !mesh.triangleColors.isEmpty {
            mesh.triangleColors.append(color)
        }
        mesh.indices.append(a)
        mesh.indices.append(b)
        mesh.indices.append(c)
    }

    private func reference(_ attributes: [String: String]) -> ThreeMFReference {
        ThreeMFReference(
            objectID: Self.index(attributes["objectid"]),
            path: path(value("path", in: Self.production, of: attributes)),
            transform: Self.transform(attributes["transform"]))
    }

    /// Files use the same few paths many times.
    private func path(_ text: String?) -> ThreeMFPath {
        guard let text else { return .same }
        guard text.utf8.count <= ThreeMFPath.maxLength else { return .unreadable }
        if let known = paths[text] { return known }
        guard paths.count < Self.maxPaths else { return .unreadable }
        let path = ThreeMFPath.normalized(text).map { ThreeMFPath.part($0.lowercased()) } ?? .unreadable
        paths[text] = path
        return path
    }

    /// Whether there is room for one more.
    private func takeElement() -> Bool {
        budget.elements -= 1
        if budget.elements < 0 { fail(.tooLarge) }
        return budget.elements >= 0
    }

    // MARK: - Colors

    private func startColorGroup(_ attributes: [String: String]) {
        guard takeElement() else { return }
        colorGroupID = Self.index(attributes["id"])
        colorGroup = []
    }

    private func addColor(_ text: String?) {
        guard colorGroupID != nil, budget.colors > 0 else { return }
        budget.colors -= 1
        colorGroup.append(Self.color(text))
    }

    private func endColorGroup() {
        if let colorGroupID, part.colors[colorGroupID] == nil { part.colors[colorGroupID] = colorGroup }
        colorGroupID = nil
        colorGroup = []
    }

    private static func colorReference(group: String?, index: String?) -> ThreeMFColorReference {
        ThreeMFColorReference(
            group: Self.index(group) ?? ThreeMFColorReference.missing,
            index: Self.index(index) ?? ThreeMFColorReference.missing)
    }

    // MARK: - Values

    /// Millimeters is the default of the format.
    static func millimeters(in unit: String?) -> Double {
        switch unit {
        case "micron": 0.001
        case "centimeter": 10
        case "inch": 25.4
        case "foot": 304.8
        case "meter": 1000
        default: 1
        }
    }

    /// Only finite decimal numbers: `Double` alone would take "nan", "inf" and hexadecimal ones too.
    static func number(_ text: String?) -> Double? {
        guard let text, text.utf8.allSatisfy(isPartOfNumber), let number = Double(text), number.isFinite else {
            return nil
        }
        return number
    }

    private static func isPartOfNumber(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "-"), UInt8(ascii: "+"),
             UInt8(ascii: "e"), UInt8(ascii: "E"): true
        default: false
        }
    }

    static func index(_ text: String?) -> UInt32? {
        text.flatMap { UInt32($0) }
    }

    /// "#RRGGBB" or "#RRGGBBAA". The alpha is dropped: transparent materials are drawn opaque.
    static func color(_ text: String?) -> ThreeMFColor? {
        guard let text, text.utf8.count == 7 || text.utf8.count == 9, text.hasPrefix("#") else { return nil }
        let digits = text.dropFirst().compactMap(\.hexDigitValue)
        guard digits.count == text.utf8.count - 1 else { return nil }
        return ThreeMFColor(rgb: digits.prefix(6).reduce(0) { $0 << 4 | UInt32($1) })
    }

    /// Twelve numbers: the images of the three axes, then the shift. The file multiplies rows by
    /// matrices, so its rows are the columns here. No attribute means no change; nil is for one
    /// that cannot be read.
    static func transform(_ text: String?) -> simd_double4x4? {
        guard let text else { return matrix_identity_double4x4 }
        var words = text.split(maxSplits: 12, whereSeparator: \.isWhitespace)
        // The rest after twelve numbers, which may be spaces.
        if words.count == 13, words[12].allSatisfy(\.isWhitespace) { words.removeLast() }
        let m = words.compactMap { number(String($0)) }
        guard words.count == 12, m.count == 12 else { return nil }
        return simd_double4x4(columns: (
            SIMD4<Double>(m[0], m[1], m[2], 0), SIMD4<Double>(m[3], m[4], m[5], 0),
            SIMD4<Double>(m[6], m[7], m[8], 0), SIMD4<Double>(m[9], m[10], m[11], 1)))
    }
}
