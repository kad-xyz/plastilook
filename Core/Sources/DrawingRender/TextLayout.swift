import DrawingModel
import Foundation
import simd

/// A run of letters in its place.
struct PlacedText {
    /// Counter-clockwise as seen from the side the text is read from.
    var triangles: (positions: [SIMD3<Double>], indices: [UInt32])
    /// Lines under, over and through the letters.
    var lines: [[SIMD3<Double>]]
    /// Four corners, going around: from the baseline to the height of a capital letter, from the
    /// start of the first letter to the end of the last one. The first two are on the baseline.
    var box: [SIMD3<Double>]
    /// nil means that of the entity.
    var color: EntityColor?
}

/// Puts letters next to each other by their widths alone: no kerning, no ligatures, and scripts
/// written from right to left are not turned around.
///
/// Nothing is returned for what cannot be seen: no letters, or a height that is not positive.
enum TextLayout {
    /// For each text, paragraphs counted too; the rest is dropped. Protects from files made to exhaust the memory.
    static let maxLetters = 50_000

    /// The distance between baselines, for a capital letter of height 1.
    private static let linePitch = 5.0 / 3
    private static let steepestSlant = 85 * Double.pi / 180

    /// A letter with the numbers of its run applied.
    private struct Item {
        var letter: Letter
        /// Size of the em.
        var size: Double
        var advance: Double
        /// An index into the runs.
        var run: Int
        /// Lines may be wrapped here.
        var isSpace: Bool
    }

    /// The plane of the text. `x` runs along the line, `y` up.
    private struct Frame {
        var origin: SIMD3<Double>
        var x: SIMD3<Double>
        var y: SIMD3<Double>
        /// Letters are seen as in a mirror.
        var isMirrored = false

        func point(_ x: Double, _ y: Double) -> SIMD3<Double> { origin + x * self.x + y * self.y }
    }

    // MARK: - One line

    /// In the same coordinate system as `Text.position`. Only the font is taken from the style: the
    /// text has its own width factor, slant and direction.
    static func place(
        _ text: Text, style: TextStyle?, quality: GlyphQuality, meshes: GlyphMeshes
    ) -> [PlacedText] {
        guard isSize(text.height) else { return [] }
        var run = singleRun(text.string, height: text.height)
        run.widthFactor = text.widthFactor
        run.oblique = text.oblique
        run = checked(run)
        let face = Self.face(of: run, style, meshes)
        var remaining = maxLetters
        var items = Self.items(of: [run], style: style, meshes: meshes, remaining: &remaining)
        let width = items.reduce(0) { $0 + $1.advance }
        guard width > 0, width.isFinite else { return [] }

        var anchor = text.position
        var start = SIMD2<Double>.zero
        var angle = text.rotation.isFinite ? text.rotation : 0
        /// The distance between the two points the text is stretched between, or zero.
        var span = 0.0

        switch text.horizontal {
        case .aligned, .fit:
            guard let end = text.alignmentPoint else { break }
            let along = SIMD2(end.x - anchor.x, end.y - anchor.y)
            let length = simd_length(along)
            guard length > 0, length.isFinite else { break }
            span = length
            angle = atan2(along.y, along.x)
            let ratio = length / width
            for i in items.indices {
                items[i].advance *= ratio
                if text.horizontal == .aligned { items[i].size *= ratio }
            }
            if text.horizontal == .aligned { run.height *= ratio } else { run.widthFactor *= ratio }
        case .left, .center, .right, .middle:
            if text.horizontal != .left || text.vertical != .baseline {
                anchor = text.alignmentPoint ?? anchor
            }
            switch text.horizontal {
            case .center, .middle: start.x = -width / 2
            case .right: start.x = -width
            default: break
            }
            let vertical: TextVertical = text.horizontal == .middle ? .middle : text.vertical
            switch vertical {
            case .baseline: break
            case .bottom: start.y = face.descent * run.height
            case .middle: start.y = -run.height / 2
            case .top: start.y = -run.height
            }
        }

        let cosine = cos(angle), sine = sin(angle)
        var frame = Frame(origin: anchor, x: SIMD3(cosine, sine, 0), y: SIMD3(-sine, cosine, 0))
        if text.isBackward {
            // Text between two points stays between them.
            frame.origin += span * frame.x
            frame.x = -frame.x
        }
        if text.isUpsideDown { frame.y = -frame.y }
        frame.isMirrored = text.isBackward != text.isUpsideDown
        return place(items[...], of: run, at: start, frame, quality, meshes).map { [$0] } ?? []
    }

    private static func singleRun(_ string: String, height: Double) -> TextRun {
        let parsed = TextMarkup.parse(singleLine: string)
        return TextRun(
            string: parsed.string, height: height, isUnderlined: parsed.isUnderlined,
            isOverlined: parsed.isOverlined)
    }

    // MARK: - Several lines

    private struct Line {
        var runs: [TextRun]
        /// Without the spaces at the end.
        var items: ArraySlice<Item>
        var width: Double
        /// Of the tallest letter.
        var height: Double
        var alignment: TextMarkup.Alignment?
    }

    /// In the same coordinate system as `MultilineText.position`, one element for each run in each
    /// line. Letters stand upright as seen from the end of `normal`. The width factor and the slant
    /// of the style are used until the markup sets others.
    ///
    /// The text goes from the top of the first line to the baseline of the last one, and is as wide
    /// as `MultilineText.width`, or as the longest line without that.
    static func place(
        _ text: MultilineText, style: TextStyle?, quality: GlyphQuality, meshes: GlyphMeshes,
        normal: SIMD3<Double> = SIMD3(0, 0, 1)
    ) -> [PlacedText] {
        guard isSize(text.height) else { return [] }
        let wrapWidth = isSize(text.width) ? text.width : 0
        let lines = Self.lines(of: text, wrapWidth: wrapWidth, style: style, meshes: meshes)

        let spacing = linePitch * (isSize(text.lineSpacing) ? text.lineSpacing : 1)
        var baselines: [Double] = []
        for line in lines {
            baselines.append(baselines.last.map { $0 - line.height * spacing } ?? -line.height)
        }
        let height = -(baselines.last ?? 0)
        let width = wrapWidth > 0 ? wrapWidth : lines.reduce(0) { max($0, $1.width) }

        let corner = (1...9).contains(text.attachment) ? text.attachment - 1 : 0
        let column = corner % 3, row = corner / 3
        let left = -width * Double(column) / 2, top = height * Double(row) / 2
        let usualAlignment: TextMarkup.Alignment = [.left, .center, .right][column]
        let frame = Self.frame(at: text.position, direction: text.direction, normal: normal)

        var result: [PlacedText] = []
        for (line, baseline) in zip(lines, baselines) {
            var x = left
            switch line.alignment ?? usualAlignment {
            case .left: break
            case .center: x += (width - line.width) / 2
            case .right: x += width - line.width
            }
            var rest = line.items
            while let first = rest.first {
                let items = rest.prefix { $0.run == first.run }
                rest = rest.dropFirst(items.count)
                let start = SIMD2(x, top + baseline)
                if let placed = place(items, of: line.runs[first.run], at: start, frame, quality, meshes) {
                    result.append(placed)
                }
                x += items.reduce(0) { $0 + $1.advance }
            }
        }
        return result
    }

    private static func lines(
        of text: MultilineText, wrapWidth: Double, style: TextStyle?, meshes: GlyphMeshes
    ) -> [Line] {
        let paragraphs = TextMarkup.paragraphs(
            text.string, baseHeight: text.height, widthFactor: style?.widthFactor ?? 1,
            oblique: style?.oblique ?? 0)
        var lines: [Line] = []
        var remaining = maxLetters
        for paragraph in paragraphs {
            guard remaining > 0 else { break }
            let runs = paragraph.runs.map(checked)
            let items = Self.items(of: runs, style: style, meshes: meshes, remaining: &remaining)
            for range in wrap(items, width: wrapWidth) {
                var visible = items[range]
                while visible.last?.isSpace == true { visible.removeLast() }
                // A line of spaces still has the height of its letters.
                let tallest = items[range].reduce(0) { max($0, runs[$1.run].height) }
                let height = tallest > 0 ? tallest : isSize(paragraph.height) ? paragraph.height : text.height
                lines.append(
                    Line(
                        runs: runs, items: visible, width: visible.reduce(0) { $0 + $1.advance }, height: height,
                        alignment: paragraph.alignment))
            }
        }
        return lines
    }

    /// Breaks lines at spaces, which stay at the end of the line before. A word wider than a line
    /// is not divided. At least one range, maybe an empty one; no wrapping if the width is zero.
    private static func wrap(_ items: [Item], width: Double) -> [Range<Int>] {
        guard width > 0 else { return [0..<items.count] }
        // Text exactly as wide as the line must not be wrapped because of rounding.
        let limit = width * (1 + 1e-9)
        var lines: [Range<Int>] = []
        var start = 0, x = 0.0, hasWord = false
        /// After the last spaces that follow a word.
        var wordStart: (index: Int, x: Double)?
        for (i, item) in items.enumerated() {
            if item.isSpace {
                if hasWord { wordStart = (i + 1, x + item.advance) }
            } else {
                if x + item.advance > limit, let word = wordStart {
                    lines.append(start..<word.index)
                    start = word.index
                    x -= word.x
                    wordStart = nil
                }
                hasWord = true
            }
            x += item.advance
        }
        lines.append(start..<items.count)
        return lines
    }

    private static func frame(
        at origin: SIMD3<Double>, direction: SIMD3<Double>, normal: SIMD3<Double>
    ) -> Frame {
        let normal = Coordinates.axis(normal), direction = Coordinates.axis(direction)
        let across = direction - simd_dot(direction, normal) * normal
        let length = simd_length(across)
        // The direction may be missing or wrong.
        let x = length > 1e-9 ? across / length : Coordinates.ocsToWcs(normal).columns.0
        return Frame(origin: origin, x: x, y: simd_cross(normal, x))
    }

    // MARK: - Budget

    /// Number of triangles in all the letters of a string with its markup, as `place` would return
    /// them. Cheap once the letters have been seen.
    static func triangleCount(
        _ string: String, style: TextStyle?, quality: GlyphQuality, meshes: GlyphMeshes,
        isSingleLine: Bool = false
    ) -> Int {
        let runs = isSingleLine
            ? [singleRun(string, height: 1)] : TextMarkup.parse(multiline: string, baseHeight: 1).flatMap { $0 }
        var remaining = maxLetters
        return items(of: runs.map(checked), style: style, meshes: meshes, remaining: &remaining)
            .reduce(0) { $0 + meshes.mesh($1.letter, quality).indices.count / 3 }
    }

    // MARK: - Common

    private static func isSize(_ value: Double) -> Bool { value > 0 && value.isFinite }

    /// With usable numbers, except for the height.
    private static func checked(_ run: TextRun) -> TextRun {
        var run = run
        if !isSize(run.widthFactor) { run.widthFactor = 1 }
        if !isSize(run.tracking) { run.tracking = 1 }
        // Files also have slants to the left as angles just below a full turn.
        let slant = run.oblique.isFinite ? run.oblique.remainder(dividingBy: 2 * .pi) : 0
        run.oblique = min(max(slant, -steepestSlant), steepestSlant)
        return run
    }

    private static func face(of run: TextRun, _ style: TextStyle?, _ meshes: GlyphMeshes) -> Face {
        meshes.face(for: style, family: run.fontFamily, isBold: run.isBold, isItalic: run.isItalic)
    }

    /// `remaining` is the number of letters that may still be added.
    private static func items(
        of runs: [TextRun], style: TextStyle?, meshes: GlyphMeshes, remaining: inout Int
    ) -> [Item] {
        var items: [Item] = []
        for (index, run) in runs.enumerated() where remaining > 0 && isSize(run.height) {
            let face = Self.face(of: run, style, meshes)
            let size = run.height * face.emSize
            // Letters with accents as single characters: marks are not moved to their letters here.
            for scalar in run.string.precomposedStringWithCanonicalMapping.unicodeScalars {
                let properties = scalar.properties
                if properties.isDefaultIgnorableCodePoint || properties.generalCategory == .control { continue }
                guard remaining > 0 else { break }
                remaining -= 1
                let letter = meshes.letter(scalar, in: face)
                items.append(
                    Item(
                        letter: letter, size: size,
                        advance: letter.advance * size * run.widthFactor * run.tracking, run: index,
                        isSpace: scalar == " "))
            }
        }
        return items
    }

    /// Puts the letters of one run on a baseline from `start` on. nil if nothing is visible.
    private static func place(
        _ items: ArraySlice<Item>, of run: TextRun, at start: SIMD2<Double>, _ frame: Frame,
        _ quality: GlyphQuality, _ meshes: GlyphMeshes
    ) -> PlacedText? {
        let end = items.reduce(start.x) { $0 + $1.advance }
        let top = start.y + run.height
        let box = [
            frame.point(start.x, start.y), frame.point(end, start.y), frame.point(end, top),
            frame.point(start.x, top),
        ]
        guard box.allSatisfy(\.isFinite) else { return nil }

        let slant = tan(run.oblique)
        var positions: [SIMD3<Double>] = []
        var indices: [UInt32] = []
        var x = start.x
        var hasAllLetters = true
        for item in items {
            let mesh = meshes.mesh(item.letter, quality)
            if mesh.isMissing { hasAllLetters = false }
            let first = UInt32(positions.count)
            for p in mesh.positions {
                let up = Double(p.y) * item.size
                let along = Double(p.x) * item.size * run.widthFactor + up * slant
                positions.append(frame.point(x + along, start.y + up))
            }
            for triangle in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
                let b = mesh.indices[triangle + 1], c = mesh.indices[triangle + 2]
                indices.append(first + mesh.indices[triangle])
                indices.append(first + (frame.isMirrored ? c : b))
                indices.append(first + (frame.isMirrored ? b : c))
            }
            x += item.advance
        }

        var heights: [Double] = []
        if run.isUnderlined { heights.append(-0.2) }
        if run.isOverlined { heights.append(1.2) }
        if run.isStruckThrough { heights.append(0.5) }
        if !hasAllLetters {
            // Like the texts that are too many for the triangles.
            (positions, indices, heights) = ([], [], [0.5])
        }
        let lines: [[SIMD3<Double>]] = heights.map { height in
            let y = start.y + height * run.height
            return [frame.point(start.x, y), frame.point(end, y)]
        }

        guard !indices.isEmpty || !lines.isEmpty else { return nil }
        return PlacedText(triangles: (positions, indices), lines: lines, box: box, color: run.color)
    }
}
