import DrawingModel
import ModelCore
import simd

public struct DrawingRenderLimits: Sendable {
    /// After blocks are expanded. An insert that does not fit is left out as a whole.
    public var maxExpandedEntities = 3_000_000
    /// How deep blocks may be nested.
    public var maxBlockDepth = 32
    /// Half of this for thumbnails.
    public var maxLineVertices = 4_000_000
    /// More is `ModelError.tooLarge`, like above `MeshOptions.hardTriangleLimit`. Lower than that:
    /// triangles of drawings share few corners, so each takes several times the memory of one of a
    /// solid.
    public var maxTriangles = 1_000_000
    /// Lines and triangles together, each as a part of its limit: all of one kind leave room for 0.4 of
    /// the other. Text and patterns give way first.
    public var maxShares = 1.4
    /// Of `MeshOptions.maxTriangles`. The smallest text above this becomes lines.
    public var maxTextShare = 0.6
    /// For all texts of the file together, each block counted once. A text that does not fit is
    /// left out and counted as unread.
    public var maxTextBytes = 4_000_000
    /// How many copies of texts, and as many of patterns of hatches, wait until the rest is drawn.
    /// Later texts become lines whatever their size, and later hatches get only their boundary.
    public var maxWaitingCopies = 100_000
    /// Lines without an end. More is `ModelError.tooLarge`.
    public var maxRays = 500_000
    /// With more dashes a line is drawn solid.
    public var maxDashesPerEntity = 2_000
    /// For all fills and hatches together, within the time `HatchRender` and `Triangulator` allow for
    /// a single one. Those left over get only their outline.
    public var maxFillSeconds = 3.0
    /// In drawing units. Entities with larger coordinates are not drawn.
    public var maxCoordinate = 1e12

    public init() {}
}

public enum DrawingRenderer {
    /// `unreadInModelSpace` and `unreadInBlocks` come from the reader: entities that are not in the
    /// drawing, the latter by the key of the block. Throws `ModelError.cancelled`, `.tooLarge`,
    /// `.empty`, or `.damaged` if there are only unread entities.
    ///
    /// A thumbnail is asked for with `options.detailFloor` above 0: text lower than this part of the
    /// longer side is left out, curves are coarser, and there are fewer lines. The number of triangles
    /// and the tolerance are the other options in any case.
    ///
    /// The center of the drawing becomes the origin of the model: far from it `Float` is not precise
    /// enough.
    public static func model(
        from drawing: Drawing, unreadInModelSpace: Int, unreadInBlocks: [String: Int], options: MeshOptions,
        limits: DrawingRenderLimits = .init(), isCancelled: () -> Bool
    ) throws -> Model {
        try withoutActuallyEscaping(isCancelled) { isCancelled in
            let cancel = CancelCheck(isCancelled)
            try cancel.tick()
            let meshes = GlyphMeshes(cancel: cancel)
            let extent = EntityExtent(
                maxCoordinate: limits.maxCoordinate, styles: drawing.textStyles, meshes: meshes)
            let looks = LookTable(layers: drawing.layers, lineTypes: drawing.lineTypes)
            let graph = try BlockGraph(
                drawing, extent: extent, looks: looks, maxEntities: limits.maxExpandedEntities,
                maxTextBytes: limits.maxTextBytes, cancel: cancel)
            // Both tries share the time.
            let clock = FillClock(limit: limits.maxFillSeconds)
            func painted(isCoarse: Bool) throws -> Painter {
                let scale = DrawingScale(
                    graph.spaces[0].box, isFlat: graph.spaces[0].isFlat, options: options, isCoarse: isCoarse)
                var painter = Painter(
                    drawing, graph: graph, looks: looks, scale: scale, unit: unit(of: drawing.header),
                    options: options, limits: limits, clock: clock, meshes: meshes, cancel: cancel)
                try painter.paint()
                return painter
            }
            let painter: Painter
            do {
                do {
                    painter = try painted(isCoarse: false)
                } catch is TooManyLineVertices where options.detailFloor == 0 {
                    // Curves, dashes or patterns may be what is too much.
                    painter = try painted(isCoarse: true)
                }
            } catch is TooManyLineVertices {
                throw ModelError.tooLarge
            }
            var unreadCount = unreadInModelSpace + painter.unreadCount
            for (block, count) in unreadInBlocks where painter.usedBlocks.contains(Drawing.key(block)) {
                unreadCount += count
            }
            guard !painter.builder.isEmpty else { throw unreadCount > 0 ? ModelError.damaged : .empty }

            let bounds = painter.builder.bounds(of: painter.bounds)
            return Model(
                parts: painter.builder.finished(), boundsMin: bounds.low, boundsMax: bounds.high,
                partCount: painter.objectCount, isApproximate: false, displayUnit: displayUnit(of: drawing.header),
                sourceLine: sourceLine(of: drawing.header), unreadPartCount: unreadCount,
                drawing: DrawingInfo(
                    objectCount: painter.objectCount, layerCount: painter.layers.count,
                    isFlat: painter.isFlat && !isVertical(painter.bounds)))
        }
    }

    /// From above a drawing in a vertical plane would be a single line, whatever its entities say.
    private static func isVertical(_ box: Box) -> Bool {
        min(box.size.x, box.size.y) < 1e-9 * box.size.z
    }

    // MARK: - Header

    /// Length of a drawing unit in millimeters.
    private static func unit(of header: DrawingHeader) -> Double {
        header.units.millimeters ?? (header.isMetric ? 1 : 25.4)
    }

    private static func displayUnit(of header: DrawingHeader) -> LengthUnit {
        switch header.units {
        case .unitless: header.isMetric ? .millimeter : .inch
        case .inches, .feet, .miles, .yards, .microinches, .mils, .surveyInches, .surveyFeet, .surveyYards,
            .surveyMiles:
            .inch
        case .millimeters, .angstroms, .nanometers, .microns: .millimeter
        case .centimeters, .decimeters: .centimeter
        case .meters, .kilometers, .decameters, .hectometers, .gigameters, .astronomicalUnits, .lightYears,
            .parsecs:
            .meter
        }
    }

    /// The first AutoCAD that writes each version.
    private static let releases = [
        "AC1006": "R10", "AC1009": "R12", "AC1012": "R13", "AC1014": "R14", "AC1015": "2000", "AC1018": "2004",
        "AC1021": "2007", "AC1024": "2010", "AC1027": "2013", "AC1032": "2018",
    ]

    /// nil if the drawing does not know its version.
    private static func sourceLine(of header: DrawingHeader) -> String? {
        guard let version = header.formatVersion, !version.isEmpty else { return nil }
        guard let release = releases[version.uppercased()] else {
            // From the file, so it may be anything.
            return "DXF \(version.prefix(16))"
        }
        return "DXF AutoCAD \(release)"
    }
}
