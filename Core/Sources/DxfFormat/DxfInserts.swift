import DrawingModel
import Foundation

/// `INSERT`, and the entities that keep their picture in a block: dimensions and tables. Whether
/// the block exists is not known here.
struct DxfInsertDecoder: DxfEntityDecoder {
    func decode(_ record: DxfEntityRecord, _ encoding: DxfEncoding) -> [EntityGeometry]? {
        switch record.kind {
        case "INSERT": Self.insert(record, encoding)
        case _ where record.isDimension: Self.dimension(record, encoding)
        case "ACAD_TABLE": Self.table(record, encoding)
        default: nil
        }
    }

    private static func insert(_ record: DxfEntityRecord, _ encoding: DxfEncoding) -> [EntityGeometry] {
        // Without the attributes, which are checked one by one.
        var own = record
        own.children = []
        guard !own.hasInvalidValue, let block = blockName(record, encoding),
              let position = record.point(10) else { return record.unsupported }
        var insert = Insert(block: block, position: position)
        insert.scale = SIMD3(record.real(41) ?? 1, record.real(42) ?? 1, record.real(43) ?? 1)
        insert.rotation = record.angle(50)
        insert.columns = count(record.integer(70))
        insert.rows = count(record.integer(71))
        insert.columnSpacing = record.real(44) ?? 0
        insert.rowSpacing = record.real(45) ?? 0

        var unread: [EntityGeometry] = []
        for child in record.children {
            for geometry in DxfTextDecoder.text(child, encoding, styles: record.textStyles) {
                if case .unsupported = geometry {
                    // A stray `ATTRIB` is not counted, but this one is missing from the insert.
                    unread += record.unsupported
                } else {
                    insert.attributes.append(Entity(properties: child.properties(encoding), geometry: geometry))
                }
            }
        }
        return [.insert(insert)] + unread
    }

    /// The block is drawn as it is: its contents are already in place, so the numbers of the
    /// dimension do not matter.
    private static func dimension(_ record: DxfEntityRecord, _ encoding: DxfEncoding) -> [EntityGeometry] {
        guard let block = blockName(record, encoding) else { return record.unsupported }
        return [.insert(Insert(block: block))]
    }

    private static func table(_ record: DxfEntityRecord, _ encoding: DxfEncoding) -> [EntityGeometry] {
        // The rest describes the cells, which are not read.
        var used = record
        used.pairs = record.pairs.filter { [10, 20, 30, 11, 21, 31, 210, 220, 230].contains($0.code) }
        guard !used.hasInvalidValue, let block = blockName(record, encoding),
              let position = record.point(10) else { return record.unsupported }
        var insert = Insert(block: block, position: position)
        if let direction = record.direction(11) {
            insert.rotation = DxfPlane(normal: record.point(210)).angle(of: direction)
        }
        return [.insert(insert)]
    }

    private static func blockName(_ record: DxfEntityRecord, _ encoding: DxfEncoding) -> String? {
        record.text(2, encoding).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Rows or columns. The format has 16 bits for them.
    private static func count(_ value: Int?) -> Int {
        min(max(1, value ?? 1), Int(Int16.max))
    }
}

extension DxfEntityRecord {
    /// One of the kinds whose picture is a block in the coordinates of the drawing.
    var isDimension: Bool {
        kind == "DIMENSION" || kind == "ARC_DIMENSION" || kind == "LARGE_RADIAL_DIMENSION"
    }
}
