import DrawingModel
import DrawingRender
import Foundation
import ModelCore
import simd
import XCTest

typealias Point = SIMD3<Double>

func line(_ a: Point, _ b: Point, _ p: EntityProperties = EntityProperties()) -> Entity {
    Entity(properties: p, geometry: .line(a, b))
}

func insert(_ insert: Insert, _ p: EntityProperties = EntityProperties()) -> Entity {
    Entity(properties: p, geometry: .insert(insert))
}

func insert(_ block: String, at position: Point = .zero) -> Entity {
    insert(Insert(block: block, position: position))
}

func blocks(_ blocks: Block...) -> [String: Block] {
    Dictionary(uniqueKeysWithValues: blocks.map { (Drawing.key($0.name), $0) })
}

func render(
    _ drawing: Drawing, unread: Int = 0, unreadInBlocks: [String: Int] = [:], options: MeshOptions = .preview,
    limits: DrawingRenderLimits = DrawingRenderLimits(), isCancelled: () -> Bool = { false }
) throws -> Model {
    try DrawingRenderer.model(
        from: drawing, unreadInModelSpace: unread, unreadInBlocks: unreadInBlocks, options: options,
        limits: limits, isCancelled: isCancelled)
}

/// In millimeters.
func render(_ entities: [Entity], blocks: [String: Block] = [:]) throws -> Model {
    try render(Drawing(header: DrawingHeader(isMetric: true), blocks: blocks, modelSpace: entities))
}

extension Model {
    /// All lines, in the coordinates of the model.
    var lines: [[SIMD3<Float>]] { parts.flatMap(\.edges) }

    var size: Point { boundsMax - boundsMin }

    /// Of all triangles, from above.
    var area: Float {
        parts.reduce(0) { sum, part in
            stride(from: 0, to: part.indices.count, by: 3).reduce(sum) { sum, i in
                let corners = (0..<3).map { part.positions[Int(part.indices[i + $0])] }
                return sum + simd_cross(corners[1] - corners[0], corners[2] - corners[0]).z / 2
            }
        }
    }
}

func assertEqual(_ a: Point, _ b: Point, accuracy: Double = 1e-6, line: UInt = #line) {
    XCTAssertLessThan(simd_distance(a, b), accuracy, "\(a) \(b)", line: line)
}
