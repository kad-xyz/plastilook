public struct Layer: Sendable {
    public var name: String
    public var color: EntityColor
    public var lineType: String
    /// Neither turned off nor frozen.
    public var isVisible: Bool
    /// Alpha from 0 to 1; nil means opaque.
    public var transparency: Double?

    public init(
        name: String,
        color: EntityColor = .index(7),
        lineType: String = "Continuous",
        isVisible: Bool = true,
        transparency: Double? = nil
    ) {
        self.name = name
        self.color = color
        self.lineType = lineType
        self.isVisible = isVisible
        self.transparency = transparency
    }
}

public struct LineType: Sendable {
    public var name: String
    /// Lengths along the line: a dash if positive, a gap if negative, a dot if zero. Empty for a
    /// solid line. Letters and shapes inside the pattern are dropped.
    public var pattern: [Double]

    public init(name: String, pattern: [Double] = []) {
        self.name = name
        self.pattern = pattern
    }
}

public struct TextStyle: Sendable {
    public var name: String
    /// The font file as named in the drawing, for example "txt.shx" or "arial.ttf".
    public var fontFile: String
    public var fontFamily: String?
    public var widthFactor: Double
    /// Slant of the letters from the vertical.
    public var oblique: Double
    /// Zero if every text sets its own height.
    public var fixedHeight: Double
    public var isBackward: Bool
    public var isUpsideDown: Bool

    public init(
        name: String,
        fontFile: String = "",
        fontFamily: String? = nil,
        widthFactor: Double = 1,
        oblique: Double = 0,
        fixedHeight: Double = 0,
        isBackward: Bool = false,
        isUpsideDown: Bool = false
    ) {
        self.name = name
        self.fontFile = fontFile
        self.fontFamily = fontFamily
        self.widthFactor = widthFactor
        self.oblique = oblique
        self.fixedHeight = fixedHeight
        self.isBackward = isBackward
        self.isUpsideDown = isUpsideDown
    }
}

/// Entities drawn together wherever an `Insert` names the block.
public struct Block: Sendable {
    public var name: String
    /// The point of the block that lands on the position of the insert.
    public var basePoint: SIMD3<Double>
    public var entities: [Entity]
    /// The contents are in another file.
    public var isExternalReference: Bool

    public init(
        name: String,
        basePoint: SIMD3<Double> = .zero,
        entities: [Entity] = [],
        isExternalReference: Bool = false
    ) {
        self.name = name
        self.basePoint = basePoint
        self.entities = entities
        self.isExternalReference = isExternalReference
    }
}
