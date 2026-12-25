import DrawingModel

// Roughly how much memory a drawing takes, for `DxfLimits.maxKeptBytes`: what is in place, and every
// array and string that is not.

private func allocated(_ bytes: Int) -> Int {
    // Every allocation is a multiple of 16 bytes.
    (bytes + 15) & ~15
}

extension Array {
    fileprivate var keptBytes: Int {
        isEmpty ? 0 : allocated(32 + count * MemoryLayout<Element>.stride)
    }
}

extension String {
    /// Up to 15 bytes are in place.
    var keptBytes: Int {
        let count = utf8.count
        return count <= 15 ? 0 : allocated(33 + count)
    }
}

extension EntityGeometry {
    /// With the entity it belongs to, but without the names in the properties of that.
    var keptBytes: Int {
        MemoryLayout<Entity>.stride + allocated(16 + ownBytes)
    }

    private var ownBytes: Int {
        switch self {
        case .line, .ray, .point, .circle, .arc: 64
        case .ellipse: 96
        case .polyline(let polyline): MemoryLayout<Polyline>.size + polyline.vertices.keptBytes
        case .spline(let spline): MemoryLayout<Spline>.size + spline.keptBytes
        case .fill(let points), .face(let points, _), .imageFrame(let points): 16 + points.keptBytes
        case .mesh(let mesh):
            mesh.faces.reduce(16 + mesh.vertices.keptBytes + mesh.faces.keptBytes) { $0 + $1.keptBytes }
        case .hatch(let hatch): MemoryLayout<Hatch>.size + hatch.keptBytes
        case .text(let text):
            MemoryLayout<Text>.size + text.string.keptBytes + text.style.keptBytes
        case .multilineText(let text): MemoryLayout<MultilineText>.size + text.keptBytes
        case .insert(let insert): MemoryLayout<Insert>.size + insert.keptBytes
        case .leader(let leader):
            leader.lines.reduce(MemoryLayout<MultiLeader>.size + leader.lines.keptBytes) { $0 + $1.keptBytes }
                + (leader.text?.keptBytes ?? 0) + (leader.block?.keptBytes ?? 0)
        case .tolerance(let tolerance):
            MemoryLayout<Tolerance>.size + tolerance.string.keptBytes + tolerance.style.keptBytes
        case .unsupported(let kind): 16 + kind.keptBytes
        }
    }
}

// Without what is in place.

extension Spline {
    fileprivate var keptBytes: Int {
        knots.keptBytes + controlPoints.keptBytes + weights.keptBytes + fitPoints.keptBytes
    }
}

extension Hatch {
    fileprivate var keptBytes: Int {
        var bytes = loops.keptBytes + pattern.keptBytes
        for line in pattern { bytes += line.dashes.keptBytes }
        for loop in loops {
            bytes += loop.edges.keptBytes
            for edge in loop.edges {
                switch edge {
                case .polyline(let polyline): bytes += polyline.vertices.keptBytes
                case .spline(let spline): bytes += spline.keptBytes
                case .line, .arc, .ellipse: break
                }
            }
        }
        return bytes
    }
}

extension MultilineText {
    fileprivate var keptBytes: Int { string.keptBytes + style.keptBytes }
}

extension Insert {
    fileprivate var keptBytes: Int {
        attributes.reduce(block.keptBytes) { bytes, attribute in
            bytes + attribute.geometry.keptBytes + attribute.properties.layer.keptBytes
                + (attribute.properties.lineType?.keptBytes ?? 0)
        }
    }
}

// MARK: - Entries of tables, with their keys

extension Layer {
    var keptBytes: Int { MemoryLayout<Self>.stride + 16 + 2 * name.keptBytes + lineType.keptBytes }
}

extension LineType {
    var keptBytes: Int { MemoryLayout<Self>.stride + 16 + 2 * name.keptBytes + pattern.keptBytes }
}

extension TextStyle {
    var keptBytes: Int {
        MemoryLayout<Self>.stride + 16 + 2 * name.keptBytes + fontFile.keptBytes + (fontFamily?.keptBytes ?? 0)
    }
}

extension Block {
    /// Without the entities.
    static func keptBytes(name: String) -> Int { MemoryLayout<Self>.stride + 16 + 2 * name.keptBytes }
}
