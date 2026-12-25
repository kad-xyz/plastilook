import DrawingModel
import simd

/// A text of the drawing with its place in its block. Remembers how many triangles it takes.
final class Label {
    enum Content {
        case line(Text)
        /// With the normal of its plane.
        case lines(MultilineText, normal: SIMD3<Double>)
    }

    let content: Content
    /// Takes the coordinates of the text to those of the block.
    let plane: simd_double4x4
    private let style: TextStyle?
    /// Set by the painter: which of the drawn labels it is.
    var number: Int?
    private var coarseCount: Int?
    private var fineCount: Int?
    private var lineRuns: [LabelRun]?

    init(_ content: Content, plane: simd_double4x4, styles: [String: TextStyle]) {
        self.content = content
        self.plane = plane
        let name = switch content {
        case .line(let text): text.style
        case .lines(let text, _): text.style
        }
        style = styles[Drawing.key(name)]
    }

    var height: Double {
        switch content {
        case .line(let text): text.height
        case .lines(let text, _): text.height
        }
    }

    /// Takes longer to lay out than others.
    var isLong: Bool {
        switch content {
        case .line(let text): text.string.utf8.count > 1000
        case .lines(let text, _): text.string.utf8.count > 1000
        }
    }

    /// In the coordinates of the text.
    var normal: SIMD3<Double> {
        switch content {
        case .line: SIMD3(0, 0, 1)
        case .lines(_, let normal): Coordinates.axis(normal)
        }
    }

    /// In the coordinates of the text.
    func place(_ quality: GlyphQuality, _ meshes: GlyphMeshes) -> [PlacedText] {
        switch content {
        case .line(let text):
            TextLayout.place(text, style: style, quality: quality, meshes: meshes)
        case .lines(let text, let normal):
            TextLayout.place(text, style: style, quality: quality, meshes: meshes, normal: normal)
        }
    }

    func triangleCount(_ quality: GlyphQuality, _ meshes: GlyphMeshes) -> Int {
        if let known = quality == .fine ? fineCount : coarseCount { return known }
        let count = switch content {
        case .line(let text):
            TextLayout.triangleCount(
                text.string, style: style, quality: quality, meshes: meshes, isSingleLine: true)
        case .lines(let text, _):
            TextLayout.triangleCount(text.string, style: style, quality: quality, meshes: meshes)
        }
        if quality == .fine { fineCount = count } else { coarseCount = count }
        return count
    }
}

/// A run of letters ready to be drawn any number of times.
struct LabelRun {
    var surface = Surface()
    /// Under, over and through the letters, or instead of them.
    var lines: [[SIMD3<Double>]]
    /// nil means that of the entity.
    var color: EntityColor?
}

extension Label {
    /// `quality` is nil for lines instead of letters.
    func runs(_ quality: GlyphQuality?, _ meshes: GlyphMeshes) -> [LabelRun] {
        place(quality ?? .coarse, meshes).map { text in
            guard quality != nil else {
                let middle = [(text.box[0] + text.box[3]) / 2, (text.box[1] + text.box[2]) / 2]
                return LabelRun(lines: [middle], color: text.color)
            }
            var run = LabelRun(lines: text.lines, color: text.color)
            run.surface.append(
                positions: text.triangles.positions, normal: normal, indices: text.triangles.indices)
            return run
        }
    }

    /// Lines instead of letters, remembered for the next copy.
    func keptLines(_ meshes: GlyphMeshes) -> [LabelRun] {
        if let lineRuns { return lineRuns }
        let made = runs(nil, meshes)
        lineRuns = made
        return made
    }
}

/// The frame of a tolerance: a cell for each value, drawn as wide as its text.
struct ToleranceFrame {
    /// In the coordinates of the block, as closed lines.
    var cells: [[SIMD3<Double>]] = []
    var labels: [Label] = []

    /// The middle of the left side of the first row is at the position of the tolerance. `height` is
    /// that of the letters: the tolerance may not know its own.
    init(
        _ tolerance: Tolerance, height: Double, properties: EntityProperties, styles: [String: TextStyle],
        meshes: GlyphMeshes
    ) {
        guard height > 0, height.isFinite else { return }
        let normal = Coordinates.axis(properties.extrusion)
        let along = tolerance.direction - simd_dot(tolerance.direction, normal) * normal
        let x = simd_length(along) > 1e-9 ? simd_normalize(along) : Coordinates.ocsToWcs(normal).columns.0
        let plane = simd_double4x4(
            simd_double3x3(x, simd_cross(normal, x), normal), origin: tolerance.position)

        let padding = height / 2
        for (row, cells) in TextMarkup.toleranceCells(tolerance.string).enumerated() {
            let middle = -2 * height * Double(row)
            var left = 0.0
            for string in cells {
                let text = Text(
                    string: string, position: SIMD3(left + padding, middle - height / 2, 0), height: height,
                    style: tolerance.style)
                let label = Label(.line(text), plane: plane, styles: styles)
                let end = label.place(.coarse, meshes).last?.box[1].x ?? left + padding
                let right = max(end + padding, left + 2 * height)
                let corners = [
                    SIMD3(left, middle - height, 0), SIMD3(right, middle - height, 0),
                    SIMD3(right, middle + height, 0), SIMD3(left, middle + height, 0),
                ]
                self.cells.append((corners + corners.prefix(1)).map(plane.point))
                labels.append(label)
                left = right
            }
        }
    }
}
