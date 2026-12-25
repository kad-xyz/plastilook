import DrawingModel
import ModelCore
import simd

/// Walks over the model space and all copies of blocks and gives everything to a `PartBuilder`.
///
/// What depends on how much there is comes after the rest: text, patterns of hatches, and lines
/// without ends, which are cut at the bounds of the others.
struct Painter {
    /// Where a block is drawn, and what its entities take from the insert.
    private struct Placement {
        var matrix = matrix_identity_double4x4
        /// nil in the model space.
        var color: Colors.Resolved?
        var layer: Int?
        var lineType = LookTable.solidLineType
    }

    /// A label with all its copies: it is laid out once for all of them.
    private struct PlacedLabel {
        var label: Label
        var look: EntityLook
        /// Indices into `savedPlacements`, and heights in drawing units.
        var uses: [(placement: Int, height: Double)]
    }

    private struct PlacedPattern {
        var pattern: PatternHatch
        var uses: [(matrix: simd_double4x4, color: SIMD4<Float>?)]
    }

    private(set) var builder: PartBuilder
    /// Entities drawn, each copy counted.
    private(set) var objectCount = 0
    /// Numbers of the layers with something drawn on them.
    private(set) var layers: Set<Int> = []
    /// Entities that could not be drawn, each counted once.
    private(set) var unreadCount = 0
    /// Keys of the blocks that are used.
    private(set) var usedBlocks: Set<String> = []
    private(set) var isFlat = true

    private let drawing: Drawing
    private let graph: BlockGraph
    private let looks: LookTable
    private let scale: DrawingScale
    private let options: MeshOptions
    private let limits: DrawingRenderLimits
    private let meshes: GlyphMeshes
    private let cancel: CancelCheck
    private let clock: FillClock

    private let meter: ShapeMeter

    /// Whether a space has been drawn.
    private var isUsed: [Bool]
    /// Of the spaces that are drawn more than once, made for the first time. Shapes take several
    /// times the memory of entities, so the others are not kept.
    private var shapes: [[Shape]?]
    /// The same for the attributes of the inserts in a space.
    private var attributes: [[[Shape]]]
    /// Inserts that are nested too deep, as numbers of the space and the copy.
    private var cutCopies: Set<SIMD2<Int>> = []
    private var dashVertexCount = 0

    private var savedPlacements: [Placement] = []
    private var placedLabels: [PlacedLabel] = []
    /// Uses of all of them.
    private var waitingLabels = 0
    private var placedPatterns: [PlacedPattern] = []
    private var waitingPatterns = 0
    private var patternNumbers: [ObjectIdentifier: Int] = [:]
    private var placedRays: [(ray: Shape.Ray, color: SIMD4<Float>?)] = []

    init(
        _ drawing: Drawing, graph: BlockGraph, looks: LookTable, scale: DrawingScale, unit: Double,
        options: MeshOptions, limits: DrawingRenderLimits, clock: FillClock, meshes: GlyphMeshes, cancel: CancelCheck
    ) {
        self.drawing = drawing
        self.graph = graph
        self.looks = looks
        self.scale = scale
        self.options = options
        self.limits = limits
        self.meshes = meshes
        self.cancel = cancel
        self.clock = clock
        let maxLineVertices = options.detailFloor > 0 ? limits.maxLineVertices / 2 : limits.maxLineVertices
        let maxTriangles = min(options.hardTriangleLimit, limits.maxTriangles)
        meter = ShapeMeter(maxLineVertices: maxLineVertices, maxTriangles: maxTriangles)
        let modelSpace = graph.spaces[0]
        builder = PartBuilder(
            center: (modelSpace.box.isEmpty ? modelSpace.rayOrigins : modelSpace.box).center, unit: unit,
            limits: GeometryLimits(
                maxLineVertices: maxLineVertices, maxTriangles: maxTriangles, maxShares: limits.maxShares))
        isUsed = Array(repeating: false, count: graph.spaces.count)
        shapes = Array(repeating: nil, count: graph.spaces.count)
        attributes = Array(repeating: [], count: graph.spaces.count)
    }

    /// Throws `ModelError.cancelled`, `.tooLarge` or `TooManyLineVertices`.
    mutating func paint() throws {
        try paint(space: 0, at: Placement(), depth: 0)
        try paintLabels()
        try paintPatterns()
        try paintRays()
    }

    // MARK: - Blocks

    private mutating func paint(space number: Int, at placement: Placement, depth: Int) throws {
        let space = graph.spaces[number]
        if !isUsed[number] {
            isUsed[number] = true
            unreadCount += space.unreadCount
            if let key = space.blockKey { usedBlocks.insert(key) }
        }
        let isKept = space.useCount > 1
        if isKept {
            let shapes = try keptShapes(of: number)
            try paint(shapes, at: placement)
        } else {
            let shapeBuilder = self.shapeBuilder(for: space), step = 256
            var end = 0
            while end < space.entities.count {
                let start = end
                // The shape of a large entity goes away before the next one is made.
                repeat {
                    end += 1
                } while end < space.entities.count && end - start < step
                    && !space.block.entities[space.entities[end - 1]].isHeavy
                let numbers = space.entities[start..<end]
                var shapes = try makeShapes(numbers.lazy.map { space.block.entities[$0] }, shapeBuilder)
                try paint(&shapes, isKept: false, at: placement)
            }
        }

        for (i, copy) in space.copies.enumerated() {
            try cancel.tick()
            var inner = self.placement(inside: copy, at: placement)
            if !copy.attributes.isEmpty {
                let shapes = try isKept
                    ? attributes[number][i] : makeShapes(copy.attributes, shapeBuilder(for: space))
                try paint(shapes, at: inner)
            }
            guard !copy.isDropped else { continue }
            guard depth < limits.maxBlockDepth else {
                if cutCopies.insert(SIMD2(number, i)).inserted { unreadCount += 1 }
                continue
            }
            let block = graph.spaces[copy.space]
            // One is enough to count what is unread in it.
            let (columns, rows) = block.isBlank ? (1, 1) : (copy.columns, copy.rows)
            for row in 0..<rows {
                for column in 0..<columns {
                    inner.matrix = placement.matrix * copy.matrix(for: block.block, column: column, row: row)
                    try paint(space: copy.space, at: inner, depth: depth + 1)
                }
            }
        }
    }

    private mutating func keptShapes(of number: Int) throws -> [Shape] {
        if let known = shapes[number] { return known }
        let space = graph.spaces[number], shapeBuilder = self.shapeBuilder(for: space)
        let made = try makeShapes(space.entities.lazy.map { space.block.entities[$0] }, shapeBuilder)
        shapes[number] = made
        attributes[number] = try space.copies.map { try makeShapes($0.attributes, shapeBuilder) }
        return made
    }

    private func makeShapes(_ entities: some Collection<Entity>, _ shapeBuilder: ShapeBuilder) throws -> [Shape] {
        var made: [Shape] = []
        made.reserveCapacity(entities.count)
        for entity in entities {
            try cancel.tick(isHeavy: entity.isHeavy)
            let shape = try shapeBuilder.shape(of: entity)
            if !shape.isEmpty { made.append(shape) }
        }
        return made
    }

    private func shapeBuilder(for space: DrawingSpace) -> ShapeBuilder {
        let blockScale = space.scale > 0 && space.scale.isFinite ? space.scale : 1
        return ShapeBuilder(
            styles: drawing.textStyles, looks: looks, meshes: meshes,
            flattening: Flattening(tolerance: scale.tolerance / blockScale, minSegments: scale.minSegments),
            defaultSize: scale.longSide / 150 / blockScale, clock: clock, meter: meter,
            // Two is enough: kept shapes then take no more than half of the limits.
            useCount: space.useCount > 1 ? 2 : 1)
    }

    /// What the entities of a block and the attributes take from the insert. The matrix is still that
    /// of the space the insert is in.
    private func placement(inside copy: BlockCopy, at outer: Placement) -> Placement {
        Placement(
            matrix: outer.matrix, color: color(of: copy.look, at: outer), layer: layer(of: copy.look, at: outer),
            lineType: lineType(of: copy.look, at: outer))
    }

    /// Entities on layer 0 of a block are drawn on the layer of the insert.
    private func layer(of look: EntityLook, at placement: Placement) -> Int {
        look.layer == LookTable.layerZero ? placement.layer ?? look.layer : look.layer
    }

    private func color(of look: EntityLook, at placement: Placement) -> Colors.Resolved {
        Colors.resolve(look, layer: looks.layers[layer(of: look, at: placement)], insertColor: placement.color)
    }

    /// A number of `LookTable.patterns`.
    private func lineType(of look: EntityLook, at placement: Placement) -> Int {
        switch look.lineType {
        case .byLayer: looks.layers[layer(of: look, at: placement)].lineType
        case .byBlock: placement.lineType
        case .own(let number): number
        }
    }

    // MARK: - Entities

    private mutating func paint(_ shapes: [Shape], at placement: Placement) throws {
        var shapes = shapes
        try paint(&shapes, isKept: true, at: placement)
    }

    /// Lets go of the surfaces as they are drawn, unless the shapes are kept: a large one would take
    /// its memory twice.
    private mutating func paint(_ shapes: inout [Shape], isKept: Bool, at placement: Placement) throws {
        let matrixScale = placement.matrix.linear.largestScale
        /// Set when a label needs it.
        var savedPlacement: Int?
        for i in shapes.indices {
            try cancel.tick()
            var surface = shapes[i].surface
            if !isKept { shapes[i].surface = SurfacePieces() }
            let shape = shapes[i]
            let color = self.color(of: shape.look, at: placement).value

            let hasLabels = try placeLabels(of: shape, at: placement, saved: &savedPlacement)
            // A text too small for a thumbnail, and nothing else.
            if !hasLabels, !shape.labels.isEmpty, shape.solidLines.isEmpty { continue }
            objectCount += 1
            layers.insert(layer(of: shape.look, at: placement))
            if isFlat { isFlat = shape.isFlat && isUpright(shape.properties.extrusion, at: placement.matrix) }

            while let piece = surface.popFirst() {
                try builder.add(piece, as: shape.isHatch ? .hatch : .fill, color: color, matrix: placement.matrix)
            }
            if !shape.lines.isEmpty {
                try paintLines(
                    of: shape, color, looks.patterns[lineType(of: shape.look, at: placement)],
                    matrix: placement.matrix, matrixScale: matrixScale)
            }
            for line in shape.solidLines {
                try builder.addLine(line, color: color, matrix: placement.matrix)
            }
            for point in shape.points { try paintCross(at: placement.matrix.point(point), color) }
            for ray in shape.rays {
                let moved = Shape.Ray(
                    origin: placement.matrix.point(ray.origin), direction: placement.matrix.linear * ray.direction,
                    isBothWays: ray.isBothWays)
                guard placedRays.count < limits.maxRays else { throw ModelError.tooLarge }
                placedRays.append((moved, color))
            }
            if let pattern = shape.pattern, waitingPatterns >= limits.maxWaitingCopies {
                for line in pattern.rememberedBoundary() {
                    try builder.addLine(line, as: .pattern, color: color, matrix: placement.matrix)
                }
            } else if let pattern = shape.pattern {
                waitingPatterns += 1
                let key = ObjectIdentifier(pattern)
                if let number = patternNumbers[key] {
                    placedPatterns[number].uses.append((placement.matrix, color))
                } else {
                    patternNumbers[key] = placedPatterns.count
                    placedPatterns.append(
                        PlacedPattern(pattern: pattern, uses: [(placement.matrix, color)]))
                }
            }
        }
    }

    /// Whether planes across the extrusion stay parallel to XY.
    private func isUpright(_ extrusion: SIMD3<Double>, at matrix: simd_double4x4) -> Bool {
        let normal = matrix.linear.forNormals * Coordinates.axis(extrusion)
        // Without an area there is no plane to leave.
        return normal == .zero || EntityExtent.isUpright(normal)
    }

    private mutating func paintLines(
        of shape: Shape, _ color: SIMD4<Float>?, _ pattern: [Double], matrix: simd_double4x4, matrixScale: Double
    ) throws {
        let dashes = pattern.isEmpty || scale.isCoarse || !(matrixScale > 0) ? nil : DashPattern(
            pattern, scale: LineTypes.scale(of: shape.properties, header: drawing.header),
            detail: scale.detail / matrixScale)
        /// For all lines of the entity.
        var left = limits.maxDashesPerEntity
        for line in shape.lines {
            let isAllowed = dashVertexCount < Budget.dashVertices(limit: builder.maxLineVertices)
            guard isAllowed, let pieces = dashes?.dashes(along: line, limit: left) else {
                try builder.addLine(line, color: color, matrix: matrix)
                continue
            }
            left -= pieces.count
            // All points of the line are looked at, also those in gaps.
            dashVertexCount += max(pieces.reduce(0) { $0 + $1.count }, line.count)
            for piece in pieces {
                try builder.addLine(piece, color: color, matrix: matrix)
            }
        }
    }

    private mutating func paintCross(at point: SIMD3<Double>, _ color: SIMD4<Float>?) throws {
        let half = scale.longSide / 400
        for arm in [SIMD3(half, 0, 0), SIMD3(0, half, 0)] {
            try builder.addLine([point - arm, point + arm], color: color)
        }
    }

    // MARK: - Text

    /// Puts the labels aside, or draws them as lines if there are too many. False if there are none,
    /// or none is large enough to be seen.
    private mutating func placeLabels(
        of shape: Shape, at placement: Placement, saved: inout Int?
    ) throws -> Bool {
        var hasLabels = false
        for label in shape.labels {
            let area = simd_length((placement.matrix * label.plane).linear.forNormals * label.normal)
            let height = label.height * area.squareRoot()
            if options.detailFloor > 0, height < scale.detail { continue }
            hasLabels = true
            guard waitingLabels < limits.maxWaitingCopies else {
                let runs = label.keptLines(meshes), matrix = placement.matrix * label.plane
                for (run, color) in zip(runs, colors(of: runs, shape.look, at: placement)) {
                    for line in run.lines { try builder.addLine(line, color: color, matrix: matrix) }
                }
                continue
            }
            waitingLabels += 1
            let index: Int
            if let saved {
                index = saved
            } else {
                index = savedPlacements.count
                savedPlacements.append(placement)
                saved = index
            }
            if let number = label.number {
                placedLabels[number].uses.append((index, height))
            } else {
                label.number = placedLabels.count
                placedLabels.append(PlacedLabel(label: label, look: shape.look, uses: [(index, height)]))
            }
        }
        return hasLabels
    }

    private mutating func paintLabels() throws {
        var heights: [Double] = [], triangleCounts: [Int] = []
        for placed in placedLabels {
            try cancel.tick(isHeavy: placed.label.isLong)
            for use in placed.uses {
                heights.append(use.height)
                triangleCounts.append(placed.label.triangleCount(quality(forHeight: use.height), meshes))
            }
        }
        // Rays are drawn last.
        let linesAfter = 2 * placedRays.count + Budget.lineVerticesAfterText(limit: builder.maxLineVertices)
        let isLine = Budget.labelsAsLines(
            heights: heights, triangleCounts: triangleCounts,
            limit: min(
                Int(limits.maxTextShare * Double(options.maxTriangles)),
                builder.trianglesLeft(withMoreLineVertices: linesAfter)))

        var next = 0
        for placed in placedLabels {
            try cancel.tick(isHeavy: placed.label.isLong)
            try paint(placed, isLine: isLine[next..<next + placed.uses.count])
            next += placed.uses.count
        }
        // The last label may have been cut short.
        try cancel.tick()
    }

    private func quality(forHeight height: Double) -> GlyphQuality {
        height < scale.longSide / 300 ? .coarse : .fine
    }

    /// `isLine` has an element for each use.
    private mutating func paint(_ placed: PlacedLabel, isLine: ArraySlice<Bool>) throws {
        let label = placed.label
        /// The label as letters, and under nil as lines. Each is made when a copy needs it.
        var made: [GlyphQuality?: [LabelRun]] = [:]
        /// Of the runs. Most copies have the same as the one before.
        var colors: [SIMD4<Float>?] = []
        var last: (quality: GlyphQuality?, color: Colors.Resolved?, layer: Int?)?

        for (use, isLine) in zip(placed.uses, isLine) {
            try cancel.tick()
            let placement = savedPlacements[use.placement], matrix = placement.matrix * label.plane
            let look = isLine ? nil : quality(forHeight: use.height)
            let runs = made[look] ?? label.runs(look, meshes)
            made[look] = runs

            let isLikeLast = last.map {
                $0.quality == look && $0.color == placement.color && $0.layer == placement.layer
            }
            if isLikeLast != true {
                last = (look, placement.color, placement.layer)
                colors = self.colors(of: runs, placed.look, at: placement)
            }
            for (run, color) in zip(runs, colors) {
                try builder.add(run.surface, as: .text, color: color, matrix: matrix)
                for line in run.lines { try builder.addLine(line, color: color, matrix: matrix) }
            }
        }
    }

    private func colors(of runs: [LabelRun], _ look: EntityLook, at placement: Placement) -> [SIMD4<Float>?] {
        runs.map { run in
            var look = look
            look.color = run.color ?? look.color
            return color(of: look, at: placement).value
        }
    }

    // MARK: - Patterns and rays

    private mutating func paintPatterns() throws {
        for (pattern, uses) in placedPatterns.map({ ($0.pattern, $0.uses) }) {
            try cancel.tick(isHeavy: true)
            let limit = Budget.patternSegments(
                useCount: uses.count, used: builder.lineVertexCount, limit: builder.maxLineVertices)
            let lines = patternLines(of: pattern, maxSegments: limit)
            for (matrix, color) in uses {
                try cancel.tick(isHeavy: lines.count > 1000)
                for line in lines { try builder.addLine(line, as: .pattern, color: color, matrix: matrix) }
            }
        }
    }

    /// The boundary if the pattern does not fit, there is no time left, or there are too many lines.
    private func patternLines(of pattern: PatternHatch, maxSegments: Int) -> [[SIMD3<Double>]] {
        guard !clock.isOver, !scale.isCoarse else {
            return pattern.boundary()
        }
        let geometry = clock.measure {
            HatchRender.geometry(pattern.hatch, pattern.flattening, maxPatternSegments: maxSegments)
        }
        return geometry.patternWasDropped
            ? geometry.boundary.map { $0.map(pattern.point) }
            : geometry.patternSegments.map { [pattern.point($0.0), pattern.point($0.1)] }
    }

    /// The bounds of the drawing: rays do not count, unless there is nothing else.
    private(set) var bounds = Box()

    private mutating func paintRays() throws {
        bounds = builder.box
        if bounds.isEmpty {
            for (ray, _) in placedRays { bounds.add(ray.origin) }
            guard !bounds.isEmpty else { return }
            let size = simd_reduce_max(bounds.size)
            let margin = size > 0 ? size / 2 : 0.5
            bounds.add(bounds.low - SIMD3(margin, margin, 0))
            bounds.add(bounds.high + SIMD3(margin, margin, 0))
        }
        for (ray, color) in placedRays {
            if let line = ray.clipped(to: bounds, isFlat: isFlat) { try builder.addLine(line, color: color) }
        }
    }
}
