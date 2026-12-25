import DrawingModel

/// What an entity or an insert says about how it is drawn, with numbers instead of names.
struct EntityLook {
    enum LineTypeSource {
        case byLayer, byBlock
        /// A number of `LookTable.patterns`.
        case own(Int)
    }

    /// A number of `LookTable.layers`.
    var layer: Int
    var lineType: LineTypeSource
    var color: EntityColor
    /// nil means that of the layer.
    var transparency: Double?
}

/// What is taken from a layer.
struct LayerLook {
    var color: EntityColor
    var transparency: Double?
    /// A number of `LookTable.patterns`.
    var lineType: Int
}

/// Numbers for the names of layers and line types. A name is looked up once for each entity, however
/// many copies are drawn: this takes many times as long as drawing a line.
final class LookTable {
    static let layerZero = 0
    /// Of the layers that are not in the drawing too.
    static let solidLineType = 0

    /// Each name has its own, also one that is not in the drawing.
    private(set) var layers: [LayerLook] = []
    /// Of the line types; empty for a solid line.
    private(set) var patterns: [[Double]] = [[]]

    private let drawingLayers: [String: Layer]
    private let drawingLineTypes: [String: LineType]
    private var layerNumbers: [String: Int] = [:]
    private var lineTypeNumbers: [String: Int] = [:]
    /// Most entities have the same as the one before.
    private var lastLayer: (name: String, number: Int)?
    private var lastLineType: (name: String, source: EntityLook.LineTypeSource)?

    init(layers: [String: Layer], lineTypes: [String: LineType]) {
        drawingLayers = layers
        drawingLineTypes = lineTypes
        _ = number(ofLayer: "0")
    }

    func look(of p: EntityProperties) -> EntityLook {
        EntityLook(
            layer: number(ofLayer: p.layer), lineType: p.lineType.map(source(ofLineType:)) ?? .byLayer,
            color: p.color, transparency: p.transparency)
    }

    private func number(ofLayer name: String) -> Int {
        if let lastLayer, lastLayer.name == name { return lastLayer.number }
        let key = Drawing.key(name), number: Int
        if let known = layerNumbers[key] {
            number = known
        } else {
            number = layers.count
            layerNumbers[key] = number
            let layer = drawingLayers[key]
            layers.append(
                LayerLook(
                    color: layer?.color ?? .index(7), transparency: layer?.transparency,
                    lineType: layer.map { self.number(ofLineType: Drawing.key($0.lineType)) } ?? Self.solidLineType))
        }
        lastLayer = (name, number)
        return number
    }

    private func source(ofLineType name: String) -> EntityLook.LineTypeSource {
        if let lastLineType, lastLineType.name == name { return lastLineType.source }
        let source: EntityLook.LineTypeSource = switch Drawing.key(name) {
        case "BYLAYER": .byLayer
        case "BYBLOCK": .byBlock
        case let key: .own(number(ofLineType: key))
        }
        lastLineType = (name, source)
        return source
    }

    private func number(ofLineType key: String) -> Int {
        if let known = lineTypeNumbers[key] { return known }
        var number = Self.solidLineType
        if let pattern = drawingLineTypes[key]?.pattern, !pattern.isEmpty {
            number = patterns.count
            patterns.append(pattern)
        }
        lineTypeNumbers[key] = number
        return number
    }
}
