import Foundation

/// A drawing in memory, whatever file it came from. Lengths are in drawing units, angles in radians.
public struct Drawing: Sendable {
    public var header: DrawingHeader
    /// The keys of this and the other tables come from `key(_:)`.
    public var layers: [String: Layer]
    public var lineTypes: [String: LineType]
    public var textStyles: [String: TextStyle]
    public var blocks: [String: Block]
    public var modelSpace: [Entity]
    /// Entities on the sheets. They are only counted, not kept.
    public var paperSpaceEntityCount: Int

    public init(
        header: DrawingHeader = DrawingHeader(),
        layers: [String: Layer] = [:],
        lineTypes: [String: LineType] = [:],
        textStyles: [String: TextStyle] = [:],
        blocks: [String: Block] = [:],
        modelSpace: [Entity] = [],
        paperSpaceEntityCount: Int = 0
    ) {
        self.header = header
        self.layers = layers
        self.lineTypes = lineTypes
        self.textStyles = textStyles
        self.blocks = blocks
        self.modelSpace = modelSpace
        self.paperSpaceEntityCount = paperSpaceEntityCount
    }
}

extension Drawing {
    /// Key of a table entry: names that differ only in case mean the same entry.
    public static func key(_ name: String) -> String {
        name.uppercased()
    }
}

public struct DrawingHeader: Sendable {
    /// Version code of the file format, for example "AC1027".
    public var formatVersion: String?
    public var units: DrawingUnits
    /// Whether the drawing uses metric measurement. Decides the unit when `units` is `.unitless`.
    public var isMetric: Bool
    /// Scale of all line type patterns in the drawing.
    public var lineTypeScale: Double

    public init(
        formatVersion: String? = nil,
        units: DrawingUnits = .unitless,
        isMetric: Bool = false,
        lineTypeScale: Double = 1
    ) {
        self.formatVersion = formatVersion
        self.units = units
        self.isMetric = isMetric
        self.lineTypeScale = lineTypeScale
    }
}

/// The unit of the coordinates.
public enum DrawingUnits: Sendable {
    case unitless
    case inches, feet, miles, yards, microinches, mils
    case millimeters, centimeters, meters, kilometers
    case angstroms, nanometers, microns, decimeters, decameters, hectometers, gigameters
    case astronomicalUnits, lightYears, parsecs
    case surveyInches, surveyFeet, surveyYards, surveyMiles

    /// Length of one unit in millimetres; nil if the drawing has no unit.
    public var millimeters: Double? {
        switch self {
        case .unitless: nil
        case .inches: 25.4
        case .feet: 304.8
        case .miles: 1_609_344
        case .yards: 914.4
        case .microinches: 25.4e-6
        case .mils: 0.0254
        case .millimeters: 1
        case .centimeters: 10
        case .meters: 1000
        case .kilometers: 1e6
        case .angstroms: 1e-7
        case .nanometers: 1e-6
        case .microns: 1e-3
        case .decimeters: 100
        case .decameters: 1e4
        case .hectometers: 1e5
        case .gigameters: 1e12
        case .astronomicalUnits: 149_597_870_700_000
        case .lightYears: 9.4607304725808e18
        case .parsecs: 3.0856775814913673e19
        // The US survey foot is exactly 1200/3937 of a metre.
        case .surveyInches: 100_000.0 / 3937
        case .surveyFeet: 1_200_000.0 / 3937
        case .surveyYards: 3_600_000.0 / 3937
        case .surveyMiles: 6_336_000_000.0 / 3937
        }
    }
}
