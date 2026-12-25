import DrawingModel
import Foundation

/// How much of a file is kept. What is beyond is skipped.
public struct DxfLimits: Sendable {
    /// In the model space and all blocks together. Those of AutoCAD take 150 bytes or more in a file.
    public var maxEntities = 750_000
    /// Also the limit for each of the tables.
    public var maxBlocks = 100_000
    /// Vertices of a polyline or a mesh, control points, fit points or knots of a curve, points of the
    /// boundary of a hatch, and subentities. An entity with more is not read. It also sets
    /// `maxPairsPerEntity`.
    public var maxVerticesPerEntity = 500_000
    /// A mesh with more is not read, and the rest of the drawing is shown. The same number as
    /// `DrawingRenderLimits.maxTriangles`: with more in one mesh the whole drawing would be refused.
    /// A closed mesh of triangles has two for each vertex, so it reaches both limits at once.
    public var maxTrianglesPerMesh = 1_000_000

    /// With more values an entity is not read. The most for each vertex are in a `POLYLINE`, where
    /// they are entities of their own: 15 with the names of classes, handles, a point, widths, a
    /// bulge and flags. A `MESH` of triangles has 11, without its edges.
    var maxPairsPerEntity: Int { 1024 + 15 * min(max(0, maxVerticesPerEntity), 1 << 32) }

    /// With more an entity is not read. `DrawingRenderLimits.maxTextBytes` allows no more either.
    public var maxTextBytesPerEntity = 4_000_000

    /// For the whole file: what entities take in memory, about, in the model space and in all blocks,
    /// used or not, with the blocks themselves and the entries of the tables. An entity that does not
    /// fit is not read; a smaller one after it may still fit. A vertex of a polyline takes 48 bytes and
    /// a triangle of a mesh about 90, so there is room for all the lines the renderer draws,
    /// `DrawingRenderLimits.maxLineVertices`, as polylines, or for twice its triangles. A plain line
    /// takes 224 bytes, which is 168 MB for `maxEntities` of them.
    public var maxKeptBytes = 200_000_000

    public init() {}
}

public struct DxfReadResult {
    public var drawing: Drawing
    /// Entities that would be visible but are not in the drawing.
    public var unreadInModelSpace: Int
    /// The same for the blocks that have any, by `Drawing.key(_:)` of the name.
    public var unreadInBlocks: [String: Int]
    /// The file is cut or broken in the middle; the drawing has what comes before.
    public var isTruncated: Bool
}

public enum DxfParser {
    /// The decoders of all kinds of entities; new ones are added here. The first that knows a kind wins.
    static let decoders: [any DxfEntityDecoder] = [
        DxfTextDecoder(),
        DxfInsertDecoder(),
        DxfLeaderDecoder(),
        DxfCurveDecoder(),
        DxfHatchDecoder(),
        DxfMeshDecoder(),
    ]

    /// Kinds that show nothing of the drawing itself, and parts of other entities without their owner.
    private static let silentKinds: Set<String> = [
        "VIEWPORT", "WIPEOUT", "OLE2FRAME", "LIGHT", "SUN",
        "VERTEX", "ATTRIB", "SEQEND", "ENDBLK",
    ]

    /// Whether an entity of this kind that is not read counts as unread. The one place to name the
    /// kinds that are left out silently.
    static func isCounted(kind: String) -> Bool {
        !silentKinds.contains(kind)
    }

    /// Throws `DxfError`: `.wrongFormat`, `.damaged` if nothing can be read, or `.cancelled`.
    ///
    /// The caller limits the size of the file, and maps it instead of reading it: the limits here are for
    /// what is kept of it. The saved picture is not read, see `thumbnail(in:)`.
    public static func read(
        _ data: Data, limits: DxfLimits = .init(), isCancelled: () -> Bool
    ) throws -> DxfReadResult {
        try read(data, limits: limits, decoders: decoders, isCancelled: isCancelled)
    }

    static func read(
        _ data: Data, limits: DxfLimits, decoders: [any DxfEntityDecoder], isCancelled: () -> Bool
    ) throws -> DxfReadResult {
        let tokens = try DxfTokens(data)
        return try withoutActuallyEscaping(isCancelled) { isCancelled in
            var reader = DxfFileReader(tokens: tokens, limits: limits, decoders: decoders, isCancelled: isCancelled)
            return try reader.read()
        }
    }
}

// MARK: - Thumbnail

extension DxfParser {
    /// A larger picture is not read. Those of programs have a few hundred kilobytes at most.
    static let maxPictureBytes = 16 * 1024 * 1024
    /// Hexadecimal digits take twice the bytes of the picture, the group codes and ends of lines some more.
    private static let maxPictureSection = 2 * maxPictureBytes + maxPictureBytes / 8

    /// The picture from the section `THUMBNAILIMAGE`, nil if there is none or it is too large. Reads no
    /// entities, and finds the picture even if the file is broken before it.
    public static func thumbnail(in data: Data) -> Data? {
        guard let tokens = try? DxfTokens(data) else { return nil }
        // Unlike `data`, it starts at zero.
        let file = tokens.data
        let name = Data("THUMBNAILIMAGE".utf8)
        guard tokens.isBinary else {
            // The name may also be in some text, but hardly many times. The section is the last one.
            var end = file.endIndex
            for _ in 0..<4 {
                guard let range = file.range(of: name, options: .backwards, in: 0..<end) else { return nil }
                if let picture = readPicture(file[range.upperBound...].prefix(maxPictureSection)) { return picture }
                end = range.lowerBound
            }
            return nil
        }
        // Group codes take two bytes, or one in old files.
        for (zero, two) in [(Data([0, 0]), Data([2, 0])), (Data([0]), Data([2]))] {
            let start = Data("SECTION\0".utf8) + two + name + Data([0])
            guard let range = file.range(of: start, options: .backwards) else { continue }
            let signature = Data("AutoCAD Binary DXF\r\n\u{1A}\0".utf8)
            let section = file[range.lowerBound...].prefix(maxPictureSection)
            if let picture = readPicture(signature + zero + section, skipping: 2) { return picture }
        }
        return nil
    }

    /// `data` is a DXF that starts inside of the section, after `skipping` pairs. Nil if it has
    /// anything but a complete picture up to the end of the section.
    private static func readPicture(_ data: Data, skipping: Int = 0) -> Data? {
        guard var tokens = try? DxfTokens(data) else { return nil }
        for _ in 0..<skipping { _ = try? tokens.next() }
        var picture = Data()
        while let pair = try? tokens.next() {
            switch (pair.code, pair.value) {
            case (0, _): return picture.isEmpty ? nil : picture
            case (90, _): break
            case (310, .binary(let chunk)):
                guard chunk.count <= maxPictureBytes - picture.count else { return nil }
                picture.append(chunk)
            default: return nil
            }
        }
        return nil
    }
}

// MARK: - Sections

/// Reads one file from start to end.
private struct DxfFileReader {
    private struct EntityList {
        var entities: [Entity] = []
        var unread = 0
    }

    private var tokens: DxfTokens
    private let limits: DxfLimits
    private let decoders: [any DxfEntityDecoder]
    private let isCancelled: () -> Bool

    /// The pair to look at; nil at the end of the data, also if it is broken there.
    private var current: DxfPair?
    /// The value of the current pair if its code is 0, which starts everything in a DXF. One that is too
    /// long for a name is empty, which is an unknown kind.
    private var marker: String?
    private var pairCount = 0
    private var encoding = DxfEncoding(formatVersion: nil, codePage: nil)
    private var result = DxfReadResult(
        drawing: Drawing(header: DrawingHeader(isMetric: true)),
        unreadInModelSpace: 0, unreadInBlocks: [:], isTruncated: false)
    /// Entities kept, in the model space and in blocks, with the attributes of inserts.
    private var entityCount = 0
    /// Of `DxfLimits.maxKeptBytes`.
    private var bytesLeft: Int
    /// Those of layers and line types that are not stored in place. Most entities share a few.
    private var names: Set<String> = []
    /// A table entry, a block or an entity has been read.
    private var hasContent = false
    /// One of the sections that are read is complete, even if it is empty.
    private var hasSection = false

    init(
        tokens: DxfTokens, limits: DxfLimits, decoders: [any DxfEntityDecoder], isCancelled: @escaping () -> Bool
    ) {
        self.tokens = tokens
        self.limits = limits
        self.decoders = decoders
        self.isCancelled = isCancelled
        bytesLeft = limits.maxKeptBytes
    }

    mutating func read() throws -> DxfReadResult {
        if isCancelled() { throw DxfError.cancelled }
        try advance()
        while current != nil {
            let marker = marker
            if marker == "EOF" { break }
            try advance()
            if marker == "SECTION" { try readSection() }
        }
        guard hasContent || (hasSection && !result.isTruncated) else { throw DxfError.damaged }
        return result
    }

    private mutating func advance() throws {
        pairCount += 1
        if pairCount % 4096 == 0, isCancelled() { throw DxfError.cancelled }
        do {
            current = try tokens.next()
        } catch {
            current = nil
            result.isTruncated = true
        }
        marker = current.flatMap { $0.code == 0 ? fixedName($0.value) ?? "" : nil }
    }

    /// Far more than any name of the format has, or any version or code page.
    private static let maxNameBytes = 256

    /// A name that the format defines, always ASCII. Nil if it is too long for one.
    private func fixedName(_ value: DxfValue) -> String? {
        guard case .text(let range) = value, range.count <= Self.maxNameBytes else { return nil }
        return String(decoding: tokens.data[range], as: UTF8.self)
    }

    /// The start of another section is an end too, should `ENDSEC` be missing.
    private var isAtSectionEnd: Bool {
        guard current != nil else { return true }
        guard let marker else { return false }
        switch marker {
        case "ENDSEC", "SECTION", "EOF": return true
        default: return false
        }
    }

    /// The current pair is the one after (0, SECTION).
    private mutating func readSection() throws {
        guard let pair = current, pair.code == 2, let name = fixedName(pair.value) else {
            if current == nil { result.isTruncated = true }
            return
        }
        try advance()
        var isKnown = true
        switch name {
        case "HEADER": try readHeader()
        case "TABLES": try readTables()
        case "BLOCKS": try readBlocks()
        case "ENTITIES": try readEntities()
        default:
            isKnown = false
            while !isAtSectionEnd { try advance() }
        }
        if marker == "ENDSEC" {
            if isKnown { hasSection = true }
            try advance()
        } else {
            result.isTruncated = true
        }
    }

    private mutating func readHeader() throws {
        var variable = "", codePage: String?
        while !isAtSectionEnd, let pair = current {
            if pair.code == 9 {
                variable = fixedName(pair.value) ?? ""
            } else {
                switch (variable, pair.code, pair.value) {
                case ("$ACADVER", 1, let value):
                    let version = fixedName(value)?.trimmingCharacters(in: .whitespaces) ?? ""
                    result.drawing.header.formatVersion = version.isEmpty ? nil : version
                case ("$DWGCODEPAGE", 3, let value): codePage = fixedName(value)
                case ("$INSUNITS", 70, .integer(let code)): result.drawing.header.units = DrawingUnits(dxfCode: code)
                case ("$MEASUREMENT", 70, .integer(let flag)): result.drawing.header.isMetric = flag != 0
                case ("$LTSCALE", 40, .real(let scale)) where scale > 0: result.drawing.header.lineTypeScale = scale
                default: break
                }
            }
            try advance()
        }
        encoding = DxfEncoding(formatVersion: result.drawing.header.formatVersion, codePage: codePage)
    }

    private mutating func readTables() throws {
        while !isAtSectionEnd {
            // The entries of a table have its name, so there is no need to know where it starts.
            guard let kind = marker, kind == "LAYER" || kind == "LTYPE" || kind == "STYLE" else {
                try advance()
                continue
            }
            let (record, isComplete) = try readRecord(kind)
            guard isComplete else { continue }
            switch kind {
            case "LAYER":
                if let layer = Layer(record, encoding) {
                    add(layer, named: layer.name, bytes: layer.keptBytes, to: \.layers)
                }
            case "LTYPE":
                if let lineType = LineType(record, encoding) {
                    add(lineType, named: lineType.name, bytes: lineType.keptBytes, to: \.lineTypes)
                }
            default:
                if let style = TextStyle(record, encoding) {
                    add(style, named: style.name, bytes: style.keptBytes, to: \.textStyles)
                }
            }
        }
    }

    /// Above the limits an entry is left out, as if the file did not have it.
    private mutating func add<Entry>(
        _ entry: Entry, named name: String, bytes: Int, to table: WritableKeyPath<Drawing, [String: Entry]>
    ) {
        hasContent = true
        guard result.drawing[keyPath: table].count < limits.maxBlocks, takeBytes(bytes) else { return }
        result.drawing[keyPath: table][Drawing.key(name)] = entry
    }

    /// False if there is no room for so many.
    private mutating func takeBytes(_ count: Int) -> Bool {
        guard count <= bytesLeft else { return false }
        bytesLeft -= count
        return true
    }

    // MARK: Blocks and entities

    private mutating func readBlocks() throws {
        while !isAtSectionEnd {
            if marker == "BLOCK" {
                try readBlock()
            } else {
                try advance()
            }
        }
    }

    private mutating func readBlock() throws {
        let (record, isComplete) = try readRecord("BLOCK")
        guard isComplete else { return }
        let name = record.text(2, encoding) ?? ""
        let key = Drawing.key(name)
        // The second name is the one of R12.
        let isPaperSpace = key.hasPrefix("*PAPER_SPACE") || key.hasPrefix("$PAPER_SPACE")
        var isKept = !name.isEmpty && !isPaperSpace && result.drawing.blocks.count < limits.maxBlocks
        if isKept { isKept = takeBytes(Block.keptBytes(name: name)) }
        var list = EntityList()
        while !isAtSectionEnd {
            let kind = marker
            if kind == "ENDBLK" || kind == "BLOCK" { break }
            if isKept, let kind {
                try readEntity(kind, isInBlock: true, into: &list)
            } else {
                try advance()
            }
        }
        guard isKept else { return }
        hasContent = true
        // An external reference, or one that is laid over the drawing.
        let isExternal = (record.integer(70) ?? 0) & (4 | 8) != 0
        result.drawing.blocks[key] = Block(
            name: name, basePoint: record.point(10) ?? .zero, entities: list.entities,
            isExternalReference: isExternal)
        result.unreadInBlocks[key] = list.unread == 0 ? nil : list.unread
    }

    private mutating func readEntities() throws {
        var list = EntityList()
        // Memory that is not written to costs nothing, while an array that grows leaves its old copies
        // behind for some time. No entity takes less than 16 bytes of a file.
        list.entities.reserveCapacity(min(limits.maxEntities - entityCount, tokens.data.count / 16))
        while !isAtSectionEnd {
            if let kind = marker {
                try readEntity(kind, isInBlock: false, into: &list)
            } else {
                try advance()
            }
        }
        // A file has one such section, but nothing says that it must.
        if result.drawing.modelSpace.isEmpty {
            // Adding would copy all of them.
            result.drawing.modelSpace = list.entities
        } else {
            result.drawing.modelSpace += list.entities
        }
        result.unreadInModelSpace += list.unread
    }

    private mutating func readEntity(_ kind: String, isInBlock: Bool, into list: inout EntityList) throws {
        var (record, isComplete) = try readRecord(kind, isInBlock: isInBlock)
        record.textStyles = result.drawing.textStyles
        if !isInBlock, record.integer(67) == 1 {
            hasContent = true
            result.drawing.paperSpaceEntityCount += 1
            return
        }
        guard isComplete, entityCount < limits.maxEntities else {
            if DxfParser.isCounted(kind: kind) { list.unread += 1 }
            return
        }
        hasContent = true
        var drawn: [EntityGeometry] = []
        let (decoded, color) = decode(record)
        for geometry in decoded {
            if case .unsupported(let kind) = geometry {
                if DxfParser.isCounted(kind: kind) { list.unread += 1 }
            } else {
                drawn.append(geometry)
            }
        }
        guard !drawn.isEmpty else { return }
        // The attributes of an insert are entities too.
        let count = drawn.reduce(0) { count, geometry in
            if case .insert(let insert) = geometry { return count + 1 + insert.attributes.count }
            return count + 1
        }
        var properties = record.properties(encoding)
        if let color { properties.color = color }
        let newNames = shareNames(of: &properties)
        let bytes = (drawn.map(\.keptBytes) + newNames.map(\.keptBytes)).reduce(0, +)
        guard count <= limits.maxEntities - entityCount, takeBytes(bytes) else {
            list.unread += 1
            return
        }
        entityCount += count
        names.formUnion(newNames)
        for geometry in drawn { list.entities.append(Entity(properties: properties, geometry: geometry)) }
    }

    /// Entities with the same long name keep it once. Returns the names that are not known yet.
    private func shareNames(of properties: inout EntityProperties) -> [String] {
        var new: [String] = []
        func shared(_ name: String) -> String {
            guard name.keptBytes > 0 else { return name }
            if let index = names.firstIndex(of: name) { return names[index] }
            new.append(name)
            return name
        }
        properties.layer = shared(properties.layer)
        properties.lineType = properties.lineType.map(shared)
        return new
    }

    /// The color is nil if the entity keeps its own.
    private func decode(_ record: DxfEntityRecord) -> (geometry: [EntityGeometry], color: EntityColor?) {
        for decoder in decoders {
            if let geometry = decoder.decode(record, encoding) { return (geometry, decoder.colorOverride(record)) }
        }
        return (record.unsupported, nil)
    }

    // MARK: Records

    /// After so many pairs or subentities the rest is counted before more is kept: a record that is
    /// too large takes no more memory than these, and the arrays of others need not grow in steps.
    private static let countedFrom = (pairs: 1 << 16, children: 1 << 12)

    /// Reads the record at the current pair, with its subentities, and stops at the next one.
    ///
    /// It is not complete if the data ends in it, as something may be missing, or if it is too large.
    private mutating func readRecord(
        _ kind: String, isInBlock: Bool = false
    ) throws -> (record: DxfEntityRecord, isComplete: Bool) {
        var pairsLeft = limits.maxPairsPerEntity
        var record = try readPairs(kind, isInBlock: isInBlock, pairsLeft: &pairsLeft)
        let childKind: String? = switch kind {
        case "POLYLINE": "VERTEX"
        case "INSERT" where record.integer(66) == 1: "ATTRIB"
        default: nil
        }
        if let childKind {
            while marker == childKind {
                if pairsLeft > 0, record.children.count == Self.countedFrom.children {
                    let rest = try countAhead(kind: childKind, areChildren: true, upTo: pairsLeft)
                    if rest.pairs > pairsLeft || rest.children > limits.maxVerticesPerEntity {
                        pairsLeft = 0
                        record.children = []
                    } else {
                        record.children.reserveCapacity(record.children.count + rest.children)
                    }
                }
                let child = try readPairs(childKind, isInBlock: isInBlock, pairsLeft: &pairsLeft)
                if pairsLeft > 0 { record.children.append(child) }
            }
            if marker == "SEQEND" { _ = try readPairs("SEQEND", isInBlock: isInBlock, pairsLeft: &pairsLeft) }
        }
        return (record, current != nil && pairsLeft > 0)
    }

    /// Takes one from `pairsLeft` for the record itself too. At zero the pairs are dropped.
    private mutating func readPairs(
        _ kind: String, isInBlock: Bool, pairsLeft: inout Int
    ) throws -> DxfEntityRecord {
        var record = DxfEntityRecord(kind: kind, data: tokens.data, isInBlock: isInBlock, limits: limits)
        pairsLeft = max(0, pairsLeft - 1)
        try advance()
        var filter = PairFilter(kind: kind)
        var textBytesLeft = limits.maxTextBytesPerEntity
        while let pair = current, pair.code != 0 {
            if case .text(let range) = pair.value {
                textBytesLeft -= range.count
                if textBytesLeft < 0 {
                    pairsLeft = 0
                    record.pairs = []
                }
            }
            if pairsLeft > 0, filter.keeps(pair) {
                if record.pairs.count == Self.countedFrom.pairs {
                    let rest = try countAhead(kind: kind, areChildren: false, upTo: pairsLeft).pairs
                    if rest > pairsLeft {
                        pairsLeft = 0
                        record.pairs = []
                        continue
                    }
                    record.pairs.reserveCapacity(record.pairs.count + rest)
                }
                pairsLeft -= 1
                record.pairs.append(pair)
            }
            try advance()
        }
        return record
    }

    /// How much the record still has from the current pair on, or its subentities of the kind. Stops
    /// soon after `limit` pairs. Nothing is kept, and the current pair stays.
    private func countAhead(
        kind: String, areChildren: Bool, upTo limit: Int
    ) throws -> (pairs: Int, children: Int) {
        var tokens = tokens, next = current
        var filter = PairFilter(kind: kind)
        var pairs = 0, children = 0, seen = 0
        while let pair = next, pairs <= limit {
            if pair.code == 0 {
                guard areChildren, fixedName(pair.value) == kind else { break }
                children += 1
                pairs += 1
                filter = PairFilter(kind: kind)
            } else if filter.keeps(pair) {
                pairs += 1
            }
            seen += 1
            if seen % 4096 == 0, isCancelled() { throw DxfError.cancelled }
            // What is broken there is found when it is read.
            next = try? tokens.next()
        }
        return (pairs, children)
    }

    /// Leaves out what no decoder looks at and what may take more memory than all the rest.
    private struct PairFilter {
        private let isMesh: Bool
        private var isPastFaces = false

        init(kind: String) { isMesh = kind == "MESH" }

        mutating func keeps(_ pair: DxfPair) -> Bool {
            // The edges of a mesh and how sharp they are come after its faces.
            if isMesh, pair.code == 94 { isPastFaces = true }
            if case .binary = pair.value { return false }
            return !isPastFaces && !(310...319).contains(pair.code)
        }
    }
}
