import DrawingModel
import Foundation

/// `TEXT`, `ATTDEF`, `MTEXT` and `TOLERANCE`. A text without characters is neither drawn nor counted.
struct DxfTextDecoder: DxfEntityDecoder {
    func decode(_ record: DxfEntityRecord, _ encoding: DxfEncoding) -> [EntityGeometry]? {
        switch record.kind {
        case "TEXT": Self.text(record, encoding, styles: record.textStyles)
        // In a block it is only a template for the attributes of the inserts.
        case "ATTDEF": record.isInBlock ? [] : Self.text(record, encoding, styles: record.textStyles)
        case "MTEXT": Self.multilineText(record, encoding)
        case "TOLERANCE": Self.tolerance(record, encoding)
        default: nil
        }
    }

    /// `TEXT`, `ATTRIB` or `ATTDEF`. Empty for an invisible attribute. Of the style only a fixed
    /// height is used: the other values are copied into the entity when it is made, and left out
    /// there if they are the defaults of the format, whatever the style has.
    static func text(
        _ record: DxfEntityRecord, _ encoding: DxfEncoding, styles: [String: TextStyle]
    ) -> [EntityGeometry] {
        let record = record.withoutEmbeddedObject
        let isAttribute = record.kind != "TEXT"
        // What an attribute adds to a text is in a subclass, where 71 and 72 mean other things.
        let (main, attribute) = isAttribute ? record.attributeParts(encoding) : (text: record, attribute: record)
        if isAttribute, (attribute.integer(70) ?? 0) & 1 != 0 { return [] }
        guard !record.hasInvalidValue, let position = main.point(10) else {
            return record.unsupported
        }
        // A definition shows its tag.
        let shown = record.kind == "ATTDEF" ? attribute.text(2, encoding) : main.text(1, encoding)
        guard let string = shown, !string.isEmpty else { return [] }

        // Some programs write these after the marker of the attribute, as the table of Autodesk has them.
        let late = isAttribute ? attribute.beforeLock : main
        func source(of code: Int) -> DxfEntityRecord {
            main.pairs.contains { $0.code == code } ? main : late
        }

        var text = Text(string: string, position: position, height: main.real(40) ?? 0)
        text.style = source(of: 7).styleName(7, encoding) ?? DxfEntityRecord.defaultTextStyle
        if text.height == 0 { text.height = styles[Drawing.key(text.style)]?.fixedHeight ?? 0 }
        text.rotation = source(of: 50).angle(50)
        if let factor = source(of: 41).real(41), factor > 0 { text.widthFactor = factor }
        text.oblique = source(of: 51).angle(51)
        text.horizontal = switch source(of: 72).integer(72) {
        case 1: .center
        case 2: .right
        case 3: .aligned
        case 4: .middle
        case 5: .fit
        default: .left
        }
        // In attributes 73 is something else.
        text.vertical = switch attribute.integer(isAttribute ? 74 : 73) {
        case 1: .bottom
        case 2: .middle
        case 3: .top
        default: .baseline
        }
        // Otherwise the second point has no meaning, and often is zero.
        if text.horizontal != .left || text.vertical != .baseline { text.alignmentPoint = source(of: 11).point(11) }
        let flags = main.integer(71) ?? 0
        text.isBackward = flags & 2 != 0
        text.isUpsideDown = flags & 4 != 0
        return [.text(text)]
    }

    private static func multilineText(_ record: DxfEntityRecord, _ encoding: DxfEncoding) -> [EntityGeometry] {
        let record = record.withoutEmbeddedObject
        guard !record.hasInvalidValue, let position = record.point(10) else {
            return record.unsupported
        }
        // Joined before decoding: a chunk may end in the middle of a character.
        var bytes = Data()
        for pair in record.pairs where pair.code == 1 || pair.code == 3 {
            if case .text(let range) = pair.value { bytes.append(record.data[range]) }
        }
        guard !bytes.isEmpty else { return [] }

        var text = MultilineText(string: encoding.string(bytes), position: position, height: record.real(40) ?? 0)
        text.width = max(0, record.real(41) ?? 0)
        if let direction = record.direction(11) {
            text.direction = direction
        } else if record.real(50) != nil {
            text.direction = DxfPlane(normal: record.point(210)).direction(angle: record.angle(50))
        }
        if let attachment = record.integer(71), (1...9).contains(attachment) { text.attachment = attachment }
        if let spacing = record.real(44), spacing > 0 { text.lineSpacing = spacing }
        text.style = record.styleName(7, encoding) ?? DxfEntityRecord.defaultTextStyle
        return [.multilineText(text)]
    }

    /// The height is not in the entity but in its dimension style, which is not read: it is zero,
    /// and the renderer has to choose one.
    private static func tolerance(_ record: DxfEntityRecord, _ encoding: DxfEncoding) -> [EntityGeometry] {
        guard !record.hasInvalidValue, let position = record.point(10) else {
            return record.unsupported
        }
        guard let string = record.text(1, encoding), !string.isEmpty else { return [] }
        var tolerance = Tolerance(string: string, position: position, height: 0)
        if let direction = record.direction(11) { tolerance.direction = direction }
        if let style = record.styleName(3, encoding) { tolerance.style = style }
        return [.tolerance(tolerance)]
    }
}

// MARK: - Helpers

extension DxfEntityRecord {
    static let defaultTextStyle = "STANDARD"

    /// Since AC1032 texts may end with an object that uses the same group codes for other things.
    var withoutEmbeddedObject: DxfEntityRecord {
        guard let end = pairs.firstIndex(where: { $0.code == 101 }) else { return self }
        var record = self
        record.pairs.removeSubrange(end...)
        return record
    }

    /// Of an `ATTRIB` or `ATTDEF`: the pairs of the text, and those of the attribute, which end at
    /// the next subclass. In R12 there are no subclasses, and both parts are the whole record.
    func attributeParts(_ encoding: DxfEncoding) -> (text: DxfEntityRecord, attribute: DxfEntityRecord) {
        let marker = pairs.firstIndex { pair in
            guard pair.code == 100, let name = text(pair.value, encoding) else { return false }
            return name == "AcDbAttribute" || name == "AcDbAttributeDefinition"
        }
        guard let start = marker else { return (self, self) }
        var main = self, attribute = self
        main.pairs = Array(pairs[..<start])
        attribute.pairs = Array(pairs[(start + 1)...].prefix(while: { $0.code != 100 }))
        return (main, attribute)
    }

    /// Of the pairs of an attribute those before the second 280, which says whether its place is
    /// locked. Since AC1032 more pairs come after it, where 71 and 72 mean other things.
    var beforeLock: DxfEntityRecord {
        var record = self
        let flags = pairs.indices.filter { pairs[$0].code == 280 }
        if flags.count > 1 { record.pairs.removeSubrange(flags[1]...) }
        return record
    }

    /// Nil if the vector is missing or zero.
    func direction(_ code: Int) -> SIMD3<Double>? {
        point(code).flatMap { $0 == .zero ? nil : $0 }
    }

    /// Nil if the name is missing or empty.
    func styleName(_ code: Int, _ encoding: DxfEncoding) -> String? {
        guard let name = text(code, encoding)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        return name
    }
}

/// The X and Y axes of the coordinate system of an entity (OCS), which follow from its Z axis.
struct DxfPlane {
    let x: SIMD3<Double>
    let y: SIMD3<Double>

    /// Without a normal, or with a zero one, these are the axes of the world.
    init(normal: SIMD3<Double>?) {
        let z = normal.flatMap(Self.unit) ?? SIMD3(0, 0, 1)
        // The format defines it so: near the Z axis of the world its Y axis is taken instead.
        let isNearZ = abs(z.x) < 1.0 / 64 && abs(z.y) < 1.0 / 64
        let side = Self.cross(isNearZ ? SIMD3(0, 1, 0) : SIMD3(0, 0, 1), z)
        x = Self.unit(side) ?? SIMD3(1, 0, 0)
        y = Self.cross(z, x)
    }

    /// Through points of the world. In the plane if all have the same height over it: the file does
    /// not say so of a multiline, and a spatial one would make a flat drawing a solid.
    func polyline(_ points: [SIMD3<Double>], isClosed: Bool) -> Polyline {
        let z = Self.cross(x, y)
        let local = points.map { SIMD3(($0 * x).sum(), ($0 * y).sum(), ($0 * z).sum()) }
        let heights = local.map(\.z), largest = local.reduce(0) { max($0, abs($1.x), abs($1.y), abs($1.z)) }
        guard let low = heights.min(), let high = heights.max(), high - low <= 1e-9 * largest else {
            return Polyline(vertices: points.map { PolylineVertex(position: $0) }, isClosed: isClosed, isSpatial: true)
        }
        return Polyline(
            vertices: local.map { PolylineVertex(position: SIMD3($0.x, $0.y, 0)) }, isClosed: isClosed, elevation: low)
    }

    func direction(angle: Double) -> SIMD3<Double> {
        x * cos(angle) + y * sin(angle)
    }

    /// The angle from the X axis to a direction.
    func angle(of direction: SIMD3<Double>) -> Double {
        guard let direction = Self.unit(direction) else { return 0 }
        return atan2((direction * y).sum(), (direction * x).sum())
    }

    private static func unit(_ vector: SIMD3<Double>) -> SIMD3<Double>? {
        let largest = max(abs(vector.x), abs(vector.y), abs(vector.z))
        guard largest > 0 else { return nil }
        // Keeps the squares in range.
        let scaled = vector / largest
        return scaled / (scaled * scaled).sum().squareRoot()
    }

    private static func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }
}
