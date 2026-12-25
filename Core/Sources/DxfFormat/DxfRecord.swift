import DrawingModel
import Foundation

/// Reads the geometry of some kinds of entities.
protocol DxfEntityDecoder: Sendable {
    /// Nil if the decoder does not know this kind. An empty array means that there is nothing to
    /// draw and nothing to count. `.unsupported` stands for an entity that cannot be read.
    /// Decoders enforce `DxfLimits.maxVerticesPerEntity` themselves.
    func decode(_ record: DxfEntityRecord, _ encoding: DxfEncoding) -> [EntityGeometry]?

    /// The color to use in place of the common one of the entity, nil to keep that. Asked only for
    /// records that `decode` knows; the color goes to all geometry of the record.
    func colorOverride(_ record: DxfEntityRecord) -> EntityColor?
}

extension DxfEntityDecoder {
    func colorOverride(_ record: DxfEntityRecord) -> EntityColor? { nil }
}

/// An entity, or an entry of a table, as it is in the file.
struct DxfEntityRecord {
    /// The value of the group code 0, for example "LINE".
    var kind: String
    /// What comes after the kind, in the order of the file, without binary data.
    var pairs: [DxfPair] = []
    /// The records after this one that belong to it, up to `SEQEND`, which is left out: `VERTEX`
    /// for `POLYLINE`, `ATTRIB` for an `INSERT` with 66 = 1. Always empty for other kinds.
    var children: [DxfEntityRecord] = []
    /// What the ranges of `DxfValue.text` index, the same for all records of a file.
    var data: Data
    /// In a block, not in the model space.
    var isInBlock = false
    var limits: DxfLimits
    /// By `Drawing.key(_:)`. The section of the tables comes before all entities. Empty for the
    /// entries of tables and for subentities.
    var textStyles: [String: TextStyle] = [:]
}

// The first pair with the code wins. Codes that repeat are read from `pairs`.
extension DxfEntityRecord {
    func value(_ code: Int) -> DxfValue? {
        pairs.first { $0.code == code }?.value
    }

    /// Nil if there is no such pair or its value is not a number.
    func real(_ code: Int) -> Double? {
        if case .real(let number)? = value(code) { return number }
        return nil
    }

    /// Nil if there is no such pair or its value is not a number.
    func integer(_ code: Int) -> Int? {
        if case .integer(let number)? = value(code) { return Int(number) }
        return nil
    }

    func text(_ code: Int, _ encoding: DxfEncoding) -> String? {
        value(code).flatMap { text($0, encoding) }
    }

    func text(_ value: DxfValue, _ encoding: DxfEncoding) -> String? {
        guard case .text(let range) = value else { return nil }
        return encoding.string(data[range])
    }

    /// X is in `code`, Y in `code + 10` and Z in `code + 20`. Missing Y and Z are zero; nil without X
    /// or if any of the three is not a number.
    func point(_ code: Int) -> SIMD3<Double>? {
        guard let x = real(code) else { return nil }
        let y = value(code + 10) ?? .real(0), z = value(code + 20) ?? .real(0)
        guard case .real(let y) = y, case .real(let z) = z else { return nil }
        return SIMD3(x, y, z)
    }

    /// An angle in radians, which the file has in degrees. Zero if it is missing.
    func angle(_ code: Int) -> Double {
        (real(code) ?? 0) / 180 * .pi
    }

    /// All numbers with the code.
    func reals(_ code: Int) -> [Double] {
        pairs.compactMap { pair in
            if pair.code == code, case .real(let number) = pair.value { return number }
            return nil
        }
    }

    /// All points with the code, which are read like the one of `point(_:)`.
    func points(_ code: Int) -> [SIMD3<Double>] {
        var points: [SIMD3<Double>] = []
        points.reserveCapacity(pairs.count(where: { $0.code == code }))
        for pair in pairs {
            guard case .real(let number) = pair.value else { continue }
            if pair.code == code {
                points.append(SIMD3(number, 0, 0))
            } else if !points.isEmpty {
                if pair.code == code + 10 { points[points.count - 1].y = number }
                if pair.code == code + 20 { points[points.count - 1].z = number }
            }
        }
        return points
    }

    /// Something in the entity or its subentities is not a number where one must be. The extended
    /// data of applications does not matter.
    var hasInvalidValue: Bool {
        pairs.contains { $0.value == .invalid && $0.code < 1000 }
            || children.contains(where: \.hasInvalidValue)
    }

    /// What a decoder returns for an entity that it knows but cannot read.
    var unsupported: [EntityGeometry] {
        [.unsupported(kind: kind)]
    }
}

// MARK: - Common properties

extension DxfEntityRecord {
    /// The properties that entities of all kinds have. Subentities have their own.
    func properties(_ encoding: DxfEncoding) -> EntityProperties {
        var handle: Range<Int>?, layer: Range<Int>?, lineType: Range<Int>?
        var color: Int64?, trueColor: Int64?, visibility: Int64?, transparency: Int64?
        var lineTypeScale: Double?, thickness: Double?
        var extrusionX: Double?, extrusionY: Double?, extrusionZ: Double?
        // One pass, because an entity may have millions of pairs.
        for pair in pairs {
            switch (pair.code, pair.value) {
            case (5, .text(let range)): handle = handle ?? range
            case (6, .text(let range)): lineType = lineType ?? range
            case (8, .text(let range)): layer = layer ?? range
            case (39, .real(let number)): thickness = thickness ?? number
            case (48, .real(let number)): lineTypeScale = lineTypeScale ?? number
            case (60, .integer(let number)): visibility = visibility ?? number
            case (62, .integer(let number)): color = color ?? number
            case (210, .real(let number)): extrusionX = extrusionX ?? number
            case (220, .real(let number)): extrusionY = extrusionY ?? number
            case (230, .real(let number)): extrusionZ = extrusionZ ?? number
            case (420, .integer(let number)): trueColor = trueColor ?? number
            case (440, .integer(let number)): transparency = transparency ?? number
            default: break
            }
        }

        var properties = EntityProperties()
        properties.handle = handle.flatMap(parseHandle)
        if let layer { properties.layer = encoding.string(data[layer]) }
        properties.color = trueColor.flatMap(EntityColor.init(dxfTrueColor:))
            ?? color.map(EntityColor.init(dxfIndex:)) ?? .byLayer
        if let lineType {
            let name = encoding.string(data[lineType])
            if !name.isEmpty, Drawing.key(name) != "BYLAYER" { properties.lineType = name }
        }
        if let lineTypeScale, lineTypeScale > 0 { properties.lineTypeScale = lineTypeScale }
        properties.isVisible = visibility != 1
        // The high byte tells what the value is: 2 is an alpha, others are "by layer" and "by block".
        if let transparency, transparency >> 24 == 2 {
            properties.transparency = Double(transparency & 0xFF) / 255
        }
        properties.thickness = thickness ?? 0
        let extrusion = SIMD3(extrusionX ?? 0, extrusionY ?? 0, extrusionZ ?? 0)
        // The block of a dimension is drawn in place, whatever the plane of the dimension is.
        if extrusion != .zero, !isDimension { properties.extrusion = extrusion }
        return properties
    }

    /// A hexadecimal number of at most 64 bits.
    private func parseHandle(_ range: Range<Int>) -> UInt64? {
        guard (1...16).contains(range.count) else { return nil }
        var handle: UInt64 = 0
        for byte in data[range] {
            guard let digit = hexDigit(byte) else { return nil }
            handle = handle << 4 | UInt64(digit)
        }
        return handle
    }
}

extension EntityColor {
    /// Group code 62 of an entity.
    init(dxfIndex index: Int64) {
        if index == 0 {
            self = .byBlock
        } else if let index = UInt8(exactly: index) {
            self = .index(index)
        } else {
            self = .byLayer
        }
    }

    /// Group code 420: 0xRRGGBB.
    init?(dxfTrueColor color: Int64) {
        guard (0...0xFFFFFF).contains(color) else { return nil }
        self = .rgb(UInt8(color >> 16), UInt8(color >> 8 & 0xFF), UInt8(color & 0xFF))
    }
}
