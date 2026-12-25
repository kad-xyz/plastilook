import CoreGraphics
import CoreText
import DrawingModel
import Foundation
import simd

enum GlyphQuality {
    case coarse, fine

    /// The largest distance from an outline to its straight segments, in ems.
    var flatness: Double {
        switch self {
        case .coarse: 0.05
        case .fine: 0.01
        }
    }
}

/// In ems, from the start of the letter on the baseline.
struct GlyphMesh {
    var positions: [SIMD2<Float>]
    /// Three for each triangle, counter-clockwise. Empty for a space.
    var indices: [UInt32]
    var advance: Double
    /// Not made, because there are too many: a line is drawn instead of the text.
    var isMissing = false
}

/// A character as a certain font shows it.
struct Letter {
    /// Another one than asked for if that does not have the character.
    var font: CTFont
    var fontName: String
    var glyph: CGGlyph
    /// In ems.
    var advance: Double
}

/// A font with the letters looked up so far.
final class Face {
    let font: CTFont
    /// Size of the em if a capital letter has the height 1.
    let emSize: Double
    /// How far letters like "p" go below the baseline, positive; for a capital letter of height 1.
    let descent: Double
    private let fontName: String
    private var letters: [Unicode.Scalar: Letter] = [:]

    init(_ font: CTFont) {
        self.font = font
        fontName = CTFontCopyPostScriptName(font) as String
        let size = Double(CTFontGetSize(font))
        let capHeight = Double(CTFontGetCapHeight(font)) / size
        emSize = 1 / (capHeight > 0 && capHeight.isFinite ? capHeight : 0.7)
        descent = abs(Double(CTFontGetDescent(font))) / size * emSize
    }

    /// `mayLookFurther` is asked before a search in the other fonts, which is slow. Without it a character
    /// that the font does not have is shown as a missing one.
    func letter(_ scalar: Unicode.Scalar, mayLookFurther: () -> Bool = { true }) -> Letter {
        if let letter = letters[scalar] { return letter }
        let letter = makeLetter(scalar, mayLookFurther)
        letters[scalar] = letter
        return letter
    }

    private func makeLetter(_ scalar: Unicode.Scalar, _ mayLookFurther: () -> Bool) -> Letter {
        if let glyph = Self.glyph(scalar, in: font) ?? (mayLookFurther() ? nil : 0) {
            return Letter(font: font, fontName: fontName, glyph: glyph, advance: Self.advance(glyph, in: font))
        }
        // Without the selector some symbols come from the font of emoji, which has no outlines.
        let string = scalar.properties.isEmoji ? "\(scalar)\u{FE0E}" : String(scalar)
        let range = CFRange(location: 0, length: string.utf16.count)
        let other = CTFontCreateForString(font, string as CFString, range)
        let glyph = Self.glyph(scalar, in: other) ?? 0
        return Letter(
            font: other, fontName: CTFontCopyPostScriptName(other) as String, glyph: glyph,
            advance: Self.advance(glyph, in: other))
    }

    private static func glyph(_ scalar: Unicode.Scalar, in font: CTFont) -> CGGlyph? {
        let characters = Array(String(scalar).utf16)
        // A character of two units has its glyph at the first one.
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        guard CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count) else { return nil }
        return glyphs.first.flatMap { $0 == 0 ? nil : $0 }
    }

    private static func advance(_ glyph: CGGlyph, in font: CTFont) -> Double {
        let advance = CTFontGetAdvancesForGlyphs(font, .horizontal, [glyph], nil, 1)
        return advance.isFinite ? advance / Double(CTFontGetSize(font)) : 0
    }
}

/// Remembers fonts and the triangles of letters. Made for one render; must not be used from two
/// threads at a time.
final class GlyphMeshes {
    /// Fonts looked for in all; any more get the fallback. Names come from the file, and Core Text
    /// is slow to look for them.
    static let maxLookups = 256

    private struct MeshKey: Hashable {
        /// PostScript name.
        var font: String
        var glyph: CGGlyph
        var quality: GlyphQuality
    }

    /// Made in all, coarse and fine ones together. A drawing in Chinese has a few thousand letters.
    /// Also the limit for characters looked for in other fonts than that of the text.
    private let maxMeshes: Int
    private let cancel: CancelCheck?
    private var meshes: [MeshKey: GlyphMesh] = [:]
    private var faces: [Fonts.Request: Face] = [:]

    /// Number of meshes made so far.
    var count: Int { meshes.count }
    /// Number of fonts looked for so far.
    private(set) var lookupCount = 0
    /// Number of characters looked for in other fonts so far.
    private(set) var letterLookupCount = 0

    init(maxMeshes: Int = 20_000, cancel: CancelCheck? = nil) {
        self.maxMeshes = maxMeshes
        self.cancel = cancel
    }

    func letter(_ scalar: Unicode.Scalar, in face: Face) -> Letter {
        face.letter(scalar) {
            guard letterLookupCount < maxMeshes, !isCancelled() else { return false }
            letterLookupCount += 1
            return true
        }
    }

    /// Without triangles if there are too many already or the render is cancelled.
    func mesh(_ letter: Letter, _ quality: GlyphQuality) -> GlyphMesh {
        let key = MeshKey(font: letter.fontName, glyph: letter.glyph, quality: quality)
        if let mesh = meshes[key] { return mesh }
        guard meshes.count < maxMeshes, !isCancelled() else {
            return GlyphMesh(positions: [], indices: [], advance: letter.advance, isMissing: true)
        }
        let contours = Self.contours(of: letter.glyph, in: letter.font, flatness: quality.flatness)
        let mesh = GlyphMesh(
            positions: contours.joined().map { SIMD2<Float>($0) },
            indices: Triangulator.triangulate(contours), advance: letter.advance)
        meshes[key] = mesh
        return mesh
    }

    /// Asked for every new letter, which may take a millisecond: a single text may have thousands.
    private func isCancelled() -> Bool { cancel?.isCancelledNow() ?? false }

    /// Takes the same as `Fonts.font`. All fonts that are not found share the faces of the fallbacks.
    func face(for style: TextStyle?, family: String?, isBold: Bool, isItalic: Bool) -> Face {
        let request = Fonts.request(for: style, family: family, isBold: isBold, isItalic: isItalic)
        if let face = faces[request] { return face }
        guard !request.names.isEmpty, lookupCount < Self.maxLookups else {
            // The request itself is not remembered: there may be any number of names.
            return fallbackFace(for: request)
        }
        lookupCount += 1
        let face = Fonts.installed(request).map { Face($0) } ?? fallbackFace(for: request)
        faces[request] = face
        return face
    }

    private func fallbackFace(for request: Fonts.Request) -> Face {
        var request = request
        request.names = []
        if let face = faces[request] { return face }
        let face = Face(Fonts.fallback(for: request))
        faces[request] = face
        return face
    }

    // MARK: - Outlines

    /// Closed loops in ems, without the first point repeated at the end.
    private static func contours(of glyph: CGGlyph, in font: CTFont, flatness: Double) -> [[SIMD2<Double>]] {
        guard let path = CTFontCreatePathForGlyph(font, glyph, nil) else { return [] }
        let size = Double(CTFontGetSize(font))
        var contours: [[SIMD2<Double>]] = []
        var contour: [SIMD2<Double>] = []

        func point(_ point: CGPoint) -> SIMD2<Double> { SIMD2(Double(point.x), Double(point.y)) / size }
        func endContour() {
            if contour.count > 1, contour.first == contour.last { contour.removeLast() }
            if contour.count > 2 { contours.append(contour) }
            contour = []
        }
        /// `bend` is the largest second difference of the control points, `factor` how far from the
        /// chord a curve of its degree gets with a bend of 1.
        func addCurve(bend: Double, factor: Double, _ curve: (Double) -> SIMD2<Double>) {
            // The distance falls with the square of the number of segments.
            let count = Int(min(max((bend * factor / flatness).squareRoot().rounded(.up), 1), 32))
            for i in 1...count { contour.append(curve(Double(i) / Double(count))) }
        }

        path.applyWithBlock { pointer in
            let element = pointer.pointee, points = element.points
            switch element.type {
            case .moveToPoint:
                endContour()
                contour = [point(points[0])]
            case .addLineToPoint:
                contour.append(point(points[0]))
            case .addQuadCurveToPoint:
                guard let a = contour.last else { return }
                let b = point(points[0]), c = point(points[1])
                addCurve(bend: simd_length(a - 2 * b + c), factor: 1.0 / 4) { t in
                    let s = 1 - t
                    let weights = SIMD3<Double>(s * s, 2 * s * t, t * t)
                    return weights.x * a + weights.y * b + weights.z * c
                }
            case .addCurveToPoint:
                guard let a = contour.last else { return }
                let b = point(points[0]), c = point(points[1]), d = point(points[2])
                let bend = max(simd_length(a - 2 * b + c), simd_length(b - 2 * c + d))
                addCurve(bend: bend, factor: 3.0 / 4) { t in
                    let s = 1 - t
                    let weights = SIMD4<Double>(s * s * s, 3 * s * s * t, 3 * s * t * t, t * t * t)
                    let start = weights.x * a + weights.y * b
                    return start + weights.z * c + weights.w * d
                }
            case .closeSubpath:
                endContour()
            @unknown default:
                break
            }
        }
        endContour()
        return contours
    }
}
