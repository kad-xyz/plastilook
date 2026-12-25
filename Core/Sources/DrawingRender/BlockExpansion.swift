import DrawingModel
import Foundation
import ModelCore
import simd

/// Asks whether to stop, but not for every small entity.
final class CancelCheck {
    private let isCancelled: () -> Bool
    private var count = 0
    private var wasCancelled = false

    init(_ isCancelled: @escaping () -> Bool) { self.isCancelled = isCancelled }

    /// Throws `ModelError.cancelled`. The first call always asks, and every one before heavy work.
    func tick(isHeavy: Bool = false) throws {
        defer { count += 1 }
        if wasCancelled || ((isHeavy || count % 256 == 0) && isCancelledNow()) { throw ModelError.cancelled }
    }

    /// For work that cannot throw. The next call of `tick` does.
    func isCancelledNow() -> Bool {
        if !wasCancelled { wasCancelled = isCancelled() }
        return wasCancelled
    }
}

extension Entity {
    /// May take as long as hundreds of others.
    var isHeavy: Bool {
        let many = 1000
        return switch geometry {
        case .hatch: true
        case .polyline(let polyline): polyline.vertices.count > many
        case .spline(let spline): max(spline.controlPoints.count, spline.fitPoints.count) > many
        case .mesh(let mesh): max(mesh.vertices.count, mesh.faces.count) > many
        default: textBytes > many
        }
    }

    /// Length of the text in it, with the markup.
    var textBytes: Int {
        switch geometry {
        case .text(let text): text.string.utf8.count
        case .multilineText(let text): text.string.utf8.count
        case .leader(let leader): leader.text?.string.utf8.count ?? 0
        case .tolerance(let tolerance): tolerance.string.utf8.count
        default: 0
        }
    }
}

/// An insert inside a block or the model space.
struct BlockCopy {
    var insert: Insert
    var look: EntityLook
    /// Of the position of the insert.
    var extrusion: SIMD3<Double>
    /// The visible ones that can be drawn.
    var attributes: [Entity] = []
    /// Number of the space of the block.
    var space: Int
    /// The block is not drawn, only the attributes: it contains itself, is too large or lands too
    /// far away.
    var isDropped = false

    var columns: Int { max(insert.columns, 1) }
    var rows: Int { max(insert.rows, 1) }
    /// In `Double`: the numbers of a hostile file do not fit `Int`.
    var count: Double { Double(columns) * Double(rows) }

    func matrix(for block: Block, column: Int, row: Int) -> simd_double4x4 {
        Coordinates.transform(of: insert, block: block, column: column, row: row, extrusion: extrusion)
    }
}

/// The model space or a block, with what is known before anything is drawn.
struct DrawingSpace {
    var block: Block
    /// nil for the model space.
    var blockKey: String?
    /// Numbers of the entities that are drawn, without inserts.
    var entities: [Int] = []
    var copies: [BlockCopy] = []
    /// Entities that are visible but cannot be drawn. Each counts once, however often the block is
    /// used.
    var unreadCount = 0
    /// Entities in all, with those of the blocks inside.
    var size = 0.0
    /// Approximate, without rays.
    var box = Box()
    /// Where rays start.
    var rayOrigins = Box()
    /// The largest scale the block is drawn at.
    var scale = 0.0
    /// How often it is drawn; more if some of its copies are nested too deep.
    var useCount = 0.0
    /// Neither it nor the blocks inside have anything to draw.
    var isBlank = true
    /// Nothing in it or in the blocks inside leaves the planes parallel to XY.
    var isFlat = true
}

/// All blocks that are used in the model space. Each is looked at once, so this takes as long as
/// the file is large, however many copies there are.
struct BlockGraph {
    /// The first one is the model space.
    private(set) var spaces: [DrawingSpace]

    private enum State { case new, open, done }

    private let drawing: Drawing
    private let extent: EntityExtent
    private let looks: LookTable
    private let maxEntities: Int
    /// What is left for the texts of all blocks.
    private var textBytesLeft: Int
    private let cancel: CancelCheck
    private var states: [State] = [.new]
    /// Numbers of spaces by the key of their block.
    private var numbers: [String: Int] = [:]

    /// Throws `ModelError.cancelled`.
    init(
        _ drawing: Drawing, extent: EntityExtent, looks: LookTable, maxEntities: Int, maxTextBytes: Int,
        cancel: CancelCheck
    ) throws {
        self.drawing = drawing
        self.extent = extent
        self.looks = looks
        self.maxEntities = maxEntities
        textBytesLeft = maxTextBytes
        self.cancel = cancel
        spaces = [DrawingSpace(block: Block(name: "", entities: drawing.modelSpace))]
        try visit()
    }

    /// Goes into blocks depth first, without recursion: a file may nest any number of them.
    private mutating func visit() throws {
        var path = [(space: 0, next: 0)]
        /// Every block comes after those it contains.
        var finished: [Int] = []
        try scan(0)
        while let (space, next) = path.last {
            guard next < spaces[space].copies.count else {
                try finish(space)
                finished.append(space)
                path.removeLast()
                continue
            }
            path[path.count - 1].next += 1
            let inner = spaces[space].copies[next].space
            switch states[inner] {
            case .new:
                try scan(inner)
                path.append((inner, 0))
            case .open: spaces[space].copies[next].isDropped = true
            case .done: break
            }
        }

        spaces[0].scale = 1
        spaces[0].useCount = 1
        for space in finished.reversed() {
            for copy in spaces[space].copies where !copy.isDropped {
                var stretch = simd_abs(copy.insert.scale)
                // Moves the planes of a flat block, but does not enlarge anything in them.
                if spaces[copy.space].isFlat { stretch.z = 0 }
                let scale = spaces[space].scale * simd_reduce_max(stretch)
                spaces[copy.space].scale = max(spaces[copy.space].scale, scale)
                spaces[copy.space].useCount += spaces[space].useCount * copy.count
            }
        }
    }

    /// Sorts the entities into drawn, copied and unread ones.
    private mutating func scan(_ number: Int) throws {
        states[number] = .open
        var space = spaces[number]
        let isInBlock = number != 0
        for (i, entity) in space.block.entities.enumerated() {
            try cancel.tick()
            guard isVisible(entity.properties, isInBlock: isInBlock), !Self.isDimensionPoint(entity) else { continue }
            guard extent.isUsable(entity), takeText(of: entity) else {
                space.unreadCount += 1
                continue
            }
            switch entity.geometry {
            case .insert(let insert):
                add(insert, entity.properties, extrusion: entity.properties.extrusion, to: &space)
            case .leader(let leader):
                space.entities.append(i)
                if let insert = leader.block {
                    add(insert, entity.properties, extrusion: SIMD3(0, 0, 1), to: &space)
                }
            case .mesh(let mesh):
                space.entities.append(i)
                // The other faces are drawn.
                let indices = mesh.vertices.indices
                let hasBadFace = mesh.faces.contains { face in face.contains { !indices.contains($0) } }
                if hasBadFace { space.unreadCount += 1 }
            default:
                space.entities.append(i)
            }
        }
        spaces[number] = space
    }

    private mutating func add(
        _ insert: Insert, _ properties: EntityProperties, extrusion: SIMD3<Double>, to space: inout DrawingSpace
    ) {
        var attributes: [Entity] = []
        for attribute in insert.attributes where isVisible(attribute.properties, isInBlock: true) {
            if extent.isUsable(attribute), takeText(of: attribute) {
                attributes.append(attribute)
            } else {
                space.unreadCount += 1
            }
        }
        var copy = BlockCopy(
            insert: insert, look: looks.look(of: properties), extrusion: extrusion, attributes: attributes, space: 0)
        if let inner = self.number(ofBlock: insert.block) {
            copy.space = inner
        } else {
            copy.isDropped = true
        }
        space.copies.append(copy)
    }

    /// False if the texts so far leave no room for that of the entity. A smaller one may still fit.
    private mutating func takeText(of entity: Entity) -> Bool {
        let bytes = entity.textBytes
        guard bytes <= textBytesLeft else { return false }
        textBytesLeft -= bytes
        return true
    }

    /// nil if there is no such block, or its contents are in another file.
    private mutating func number(ofBlock name: String) -> Int? {
        let key = Drawing.key(name)
        if let number = numbers[key] { return number }
        guard let block = drawing.blocks[key], !(block.isExternalReference && block.entities.isEmpty) else {
            return nil
        }
        numbers[key] = spaces.count
        spaces.append(DrawingSpace(block: block, blockKey: key))
        states.append(.new)
        return spaces.count - 1
    }

    /// Entities on layer 0 of a block are drawn on the layer of the insert, which is visible if the
    /// insert is looked at.
    private func isVisible(_ p: EntityProperties, isInBlock: Bool) -> Bool {
        guard p.isVisible else { return false }
        return (isInBlock && p.layer == "0") || drawing.layers[Drawing.key(p.layer)]?.isVisible ?? true
    }

    /// Every dimension of AutoCAD has the points it was made from in its block, on a layer that is never
    /// printed. As crosses they would cover the drawing.
    private static func isDimensionPoint(_ entity: Entity) -> Bool {
        guard case .point = entity.geometry else { return false }
        return entity.properties.layer.caseInsensitiveCompare("Defpoints") == .orderedSame
    }

    /// The blocks inside are finished already.
    private mutating func finish(_ number: Int) throws {
        var space = spaces[number]
        let isModelSpace = number == 0
        if isModelSpace, space.entities.count > maxEntities {
            space.unreadCount += space.entities.count - maxEntities
            space.entities.removeLast(space.entities.count - maxEntities)
        }
        for i in space.entities {
            let entity = space.block.entities[i]
            try cancel.tick(isHeavy: entity.isHeavy)
            extent.add(entity, to: &space.box)
            if case .ray(let origin, _, _) = entity.geometry { space.rayOrigins.add(origin) }
            if !EntityExtent.isFlat(entity) { space.isFlat = false }
        }
        space.size = Double(space.entities.count)
        for attribute in space.copies.lazy.flatMap(\.attributes) {
            try cancel.tick(isHeavy: attribute.isHeavy)
            extent.add(attribute, to: &space.box)
            space.size += 1
        }
        space.isBlank = space.size == 0

        for i in space.copies.indices {
            try cancel.tick()
            let copy = space.copies[i]
            // One more, so that copies of nothing are not free.
            let size = copy.count * (spaces[copy.space].size + 1)
            // In a block only what never fits is left out. The model space has to fit as a whole.
            let limit = Double(maxEntities) - (isModelSpace ? space.size : 0)
            guard !copy.isDropped, size <= limit, let box = bounds(of: copy, \.box),
                let rayOrigins = bounds(of: copy, \.rayOrigins)
            else {
                space.copies[i].isDropped = true
                space.unreadCount += 1
                continue
            }
            space.size += size
            space.box.add(box)
            space.rayOrigins.add(rayOrigins)
            if !spaces[copy.space].isBlank { space.isBlank = false }
            if !spaces[copy.space].isFlat || !EntityExtent.isUpright(copy.extrusion) { space.isFlat = false }
        }
        // Or every copy of this block would look at them again. Those with attributes stay: they are
        // paid for in the size.
        space.copies.removeAll { $0.isDropped && $0.attributes.isEmpty }
        spaces[number] = space
        states[number] = .done
    }

    /// Of all copies in the grid; nil if some are out of range.
    private func bounds(of copy: BlockCopy, _ part: KeyPath<DrawingSpace, Box>) -> Box? {
        let inner = spaces[copy.space]
        var result = Box()
        for column in Set([0, copy.columns - 1]) {
            for row in Set([0, copy.rows - 1]) {
                let matrix = copy.matrix(for: inner.block, column: column, row: row)
                guard matrix.isFinite else { return nil }
                let box = inner[keyPath: part].transformed(by: matrix)
                guard box.isEmpty || (extent.isUsable(box.low) && extent.isUsable(box.high)) else { return nil }
                result.add(box)
            }
        }
        return result
    }
}
