import CoreText
import DrawingModel
import Foundation

enum Fonts {
    /// Drawn instead of the fonts of AutoCAD and those that are not installed.
    static let fallbackFamily = "Arial"
    /// The same for the narrow fonts of drafting standards, ISOCPEUR and GOST: files are often written
    /// with a label for every word, and in a wider font the words run into each other.
    static let narrowFallbackFamily = "Arial Narrow"
    /// Points in the em of every font made here. Outlines are scaled later.
    static let size = 1000.0
    /// Bytes of UTF-8. Longer names are ignored: they come from the file, and requests are made for
    /// every run of a text.
    static let maxNameLength = 256

    /// What to look for among the installed fonts.
    struct Request: Hashable {
        /// Of families or fonts, the best one first. Empty if only the fallback will do.
        var names: [String] = []
        var isBold: Bool
        var isItalic: Bool
        /// Of the two fallbacks the narrow one is closer.
        var isNarrow = false
    }

    /// The TrueType family of the style if installed, otherwise the fallback. Never nil.
    ///
    /// `family` is the font the markup asks for, if any; the style does not matter then. It may also
    /// be the name of a font file.
    static func font(for style: TextStyle?, family: String?, isBold: Bool, isItalic: Bool) -> CTFont {
        let request = Self.request(for: style, family: family, isBold: isBold, isItalic: isItalic)
        return installed(request) ?? fallback(for: request)
    }

    /// Takes the same as `font`, but does not ask Core Text yet.
    static func request(for style: TextStyle?, family: String?, isBold: Bool, isItalic: Bool) -> Request {
        var request = Request(isBold: isBold, isItalic: isItalic)
        if let family {
            add(family, to: &request)
        } else if let style {
            if let family = style.fontFamily { add(family, to: &request) }
            // The names of other fonts are not worth looking up: they are those of AutoCAD.
            if isTrueType(style.fontFile) {
                add(style.fontFile, to: &request)
            } else if isNarrow(style.fontFile) {
                request.isNarrow = true
            }
        }
        return request
    }

    /// Slow: asks Core Text for every name. nil if none of the fonts is there.
    static func installed(_ request: Request) -> CTFont? {
        for name in request.names {
            let font = matching(kCTFontFamilyNameAttribute, name) { CTFontCopyFamilyName($0) as String }
                ?? matching(kCTFontNameAttribute, name) { CTFontCopyPostScriptName($0) as String }
            if let font { return withTraits(font, isBold: request.isBold, isItalic: request.isItalic) }
        }
        return nil
    }

    /// The names do not matter.
    static func fallback(for request: Request) -> CTFont {
        let family = request.isNarrow ? narrowFallbackFamily : fallbackFamily
        return withTraits(
            CTFontCreateWithName(family as CFString, size, nil), isBold: request.isBold, isItalic: request.isItalic)
    }

    // MARK: - Names

    /// Adds the name of a family, a font or a font file, unless it cannot be installed.
    private static func add(_ name: String, to request: inout Request) {
        guard isShort(name) else { return }
        if isNarrow(name) { request.isNarrow = true }
        var name = name.trimmingCharacters(in: .whitespaces)
        // Windows marks the vertical variants of fonts this way.
        if name.hasPrefix("@") { name.removeFirst() }
        if isTrueType(name) {
            // The path may be from Windows.
            name = name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? name
            name = String(name.dropLast(4))
            if let known = windowsFiles[name.lowercased()] {
                name = known.family
                if known.isBold { request.isBold = true }
                if known.isItalic { request.isItalic = true }
            }
        }
        // Names of system fonts start with a point; they are not to be asked for.
        guard !name.isEmpty, !name.hasPrefix("."), !name.lowercased().hasSuffix(".shx") else { return }
        if !request.names.contains(name) { request.names.append(name) }
    }

    /// Files of Windows that are not named like the font inside, without their extension.
    private static let windowsFiles: [String: (family: String, isBold: Bool, isItalic: Bool)] = [
        "arialbd": ("Arial", true, false), "ariali": ("Arial", false, true), "arialbi": ("Arial", true, true),
        "times": ("Times New Roman", false, false), "timesbd": ("Times New Roman", true, false),
        "timesi": ("Times New Roman", false, true), "timesbi": ("Times New Roman", true, true),
        "cour": ("Courier New", false, false), "courbd": ("Courier New", true, false),
        "couri": ("Courier New", false, true), "courbi": ("Courier New", true, true),
        "verdanab": ("Verdana", true, false), "verdanai": ("Verdana", false, true),
        "verdanaz": ("Verdana", true, true), "tahomabd": ("Tahoma", true, false),
        "calibrib": ("Calibri", true, false), "calibrii": ("Calibri", false, true),
        "calibriz": ("Calibri", true, true),
    ]

    private static func isTrueType(_ file: String) -> Bool {
        guard isShort(file) else { return false }
        let file = file.lowercased()
        return [".ttf", ".otf", ".ttc"].contains { file.hasSuffix($0) }
    }

    /// Whether it is one of the fonts of drafting standards: ISOCPEUR, ISOCTEUR, "GOST type A",
    /// `isocp.shx`, `cs_gost2304.shx` and the like.
    private static func isNarrow(_ name: String) -> Bool {
        guard isShort(name) else { return false }
        let name = name.lowercased()
        return ["isocp", "isoct", "gost", "гост"].contains { name.contains($0) }
    }

    /// Does not go over all of a long name.
    private static func isShort(_ name: String) -> Bool {
        name.utf8.prefix(maxNameLength + 1).count <= maxNameLength
    }

    // MARK: - Core Text

    /// Core Text likes to return another font instead of none, so the name is compared.
    private static func matching(
        _ attribute: CFString, _ name: String, nameOf: (CTFont) -> String
    ) -> CTFont? {
        let descriptor = CTFontDescriptorCreateWithAttributes([attribute: name] as CFDictionary)
        let mandatory = NSSet(object: attribute) as CFSet
        guard let match = CTFontDescriptorCreateMatchingFontDescriptor(descriptor, mandatory) else { return nil }
        let font = CTFontCreateWithFontDescriptor(match, size, nil)
        return nameOf(font).caseInsensitiveCompare(name) == .orderedSame ? font : nil
    }

    /// The font itself if its family has no such variant.
    private static func withTraits(_ font: CTFont, isBold: Bool, isItalic: Bool) -> CTFont {
        var traits: CTFontSymbolicTraits = []
        if isBold { traits.insert(.traitBold) }
        if isItalic { traits.insert(.traitItalic) }
        guard !traits.isEmpty else { return font }
        return CTFontCreateCopyWithSymbolicTraits(font, size, nil, traits, traits) ?? font
    }
}
