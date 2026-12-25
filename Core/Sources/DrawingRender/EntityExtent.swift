import DrawingModel
import simd

/// A look at entities before anything is drawn.
struct EntityExtent {
    /// Enough for bounds: what a curve misses is a thousandth of its size.
    private static let rough = Flattening(tolerance: 0, maxSegments: 48)

    let maxCoordinate: Double
    let styles: [String: TextStyle]
    let meshes: GlyphMeshes

    // MARK: - Numbers

    /// Whether the entity can be drawn: all its coordinates are finite and within the limit.
    func isUsable(_ entity: Entity) -> Bool {
        guard isUsable(entity.properties.thickness) else { return false }
        switch entity.geometry {
        case .line(let a, let b): return isUsable(a) && isUsable(b)
        case .ray(let origin, let direction, _): return isUsable(origin) && direction.isFinite
        case .point(let point): return isUsable(point)
        case .circle(let center, let radius): return isUsable(center) && isUsable(radius)
        case .arc(let center, let radius, let start, let end):
            return isUsable(center) && isUsable(radius) && start.isFinite && end.isFinite
        case .ellipse(let center, let majorAxis, let ratio, let start, let end):
            return isUsable(center) && isUsable(majorAxis) && isUsable(ratio) && start.isFinite && end.isFinite
        case .polyline(let polyline): return isUsable(polyline)
        case .spline(let spline): return isUsable(spline)
        case .fill(let corners), .face(let corners, _), .imageFrame(let corners):
            return corners.allSatisfy(isUsable)
        case .mesh(let mesh): return mesh.vertices.allSatisfy(isUsable)
        case .hatch(let hatch):
            return isUsable(hatch.elevation) && hatch.loops.allSatisfy { $0.edges.allSatisfy(isUsable) }
        case .text(let text):
            return isUsable(text.position) && isUsable(text.height)
                && text.alignmentPoint.map(isUsable) ?? true
        case .multilineText(let text): return isUsable(text)
        case .insert(let insert): return isUsable(insert.position)
        case .leader(let leader):
            return leader.lines.allSatisfy { $0.allSatisfy(isUsable) } && isUsable(leader.arrowSize)
                && leader.text.map(isUsable) ?? true
        case .tolerance(let tolerance): return isUsable(tolerance.position) && isUsable(tolerance.height)
        case .unsupported: return false
        }
    }

    private func isUsable(_ value: Double) -> Bool { abs(value) <= maxCoordinate }

    func isUsable(_ point: SIMD3<Double>) -> Bool {
        isUsable(point.x) && isUsable(point.y) && isUsable(point.z)
    }

    private func isUsable(_ point: SIMD2<Double>) -> Bool { isUsable(point.x) && isUsable(point.y) }

    private func isUsable(_ text: MultilineText) -> Bool { isUsable(text.position) && isUsable(text.height) }

    private func isUsable(_ polyline: Polyline) -> Bool {
        isUsable(polyline.elevation) && isUsable(polyline.constantWidth)
            && polyline.vertices.allSatisfy {
                isUsable($0.position) && isUsable($0.startWidth) && isUsable($0.endWidth) && $0.bulge.isFinite
            }
    }

    private func isUsable(_ spline: Spline) -> Bool {
        spline.controlPoints.allSatisfy(isUsable) && spline.fitPoints.allSatisfy(isUsable)
            && spline.knots.allSatisfy(\.isFinite) && spline.weights.allSatisfy(\.isFinite)
    }

    private func isUsable(_ edge: HatchEdge) -> Bool {
        switch edge {
        case .polyline(let polyline): isUsable(polyline)
        case .line(let a, let b): isUsable(a) && isUsable(b)
        case .arc(let center, let radius, let start, let end, _):
            isUsable(center) && isUsable(radius) && start.isFinite && end.isFinite
        case .ellipse(let center, let majorAxis, let ratio, let start, let end, _):
            isUsable(center) && isUsable(majorAxis) && isUsable(ratio) && start.isFinite && end.isFinite
        case .spline(let spline): isUsable(spline)
        }
    }

    // MARK: - Bounds

    /// Adds the approximate bounds of an entity, in the coordinates of its block. Rays have none.
    func add(_ entity: Entity, to box: inout Box) {
        let normal = entity.properties.extrusion
        let toWcs = Coordinates.ocsToWcs(normal)
        let lift = toWcs.columns.2 * entity.properties.thickness
        func include(_ points: [SIMD3<Double>]) {
            for point in points {
                box.add(point)
                box.add(point + lift)
            }
        }
        func includeFlat(_ points: [SIMD3<Double>]) { include(points.map { toWcs * $0 }) }

        switch entity.geometry {
        case .line(let a, let b): include([a, b])
        case .point(let point): box.add(point)
        case .circle(let center, let radius):
            includeFlat(Curves.arc(center: center, radius: radius, start: 0, end: 2 * .pi, Self.rough))
        case .arc(let center, let radius, let start, let end):
            includeFlat(Curves.arc(center: center, radius: radius, start: start, end: end, Self.rough))
        case .ellipse(let center, let majorAxis, let ratio, let start, let end):
            include(
                Curves.ellipse(
                    center: center, majorAxis: majorAxis, ratio: ratio, start: start, end: end, normal: normal,
                    Self.rough))
        case .polyline(let polyline):
            if polyline.isSpatial {
                include(polyline.vertices.map(\.position))
            } else {
                includeFlat(points(of: polyline))
            }
        case .spline(let spline): include(points(of: spline))
        case .fill(let corners): includeFlat(corners)
        case .face(let corners, _), .imageFrame(let corners): corners.forEach { box.add($0) }
        case .mesh(let mesh): mesh.vertices.forEach { box.add($0) }
        case .hatch(let hatch):
            for edge in hatch.loops.lazy.flatMap(\.edges) {
                for point in points(of: edge) { box.add(toWcs * SIMD3(point.x, point.y, hatch.elevation)) }
            }
        case .text(let text):
            let label = Label(
                .line(text), plane: simd_double4x4(toWcs), styles: styles)
            add(label, to: &box)
        case .multilineText(let text): add(text, entity.properties, to: &box)
        case .leader(let leader):
            leader.lines.joined().forEach { box.add($0) }
            if let text = leader.text { add(text, entity.properties, to: &box) }
        case .tolerance(let tolerance):
            box.add(tolerance.position)
            let frame = ToleranceFrame(
                tolerance, height: tolerance.height, properties: entity.properties, styles: styles, meshes: meshes)
            frame.cells.joined().forEach { box.add($0) }
        case .ray, .insert, .unsupported: break
        }
    }

    private func add(_ text: MultilineText, _ properties: EntityProperties, to box: inout Box) {
        let content = Label.Content.lines(text, normal: properties.extrusion)
        let label = Label(content, plane: matrix_identity_double4x4, styles: styles)
        add(label, to: &box)
    }

    private func add(_ label: Label, to box: inout Box) {
        for placed in label.place(.coarse, meshes) {
            for corner in placed.box { box.add(label.plane.point(corner)) }
        }
    }

    /// Of a flat one, in its own coordinates.
    private func points(of polyline: Polyline) -> [SIMD3<Double>] {
        if polyline.vertices.contains(where: { $0.bulge != 0 }) { return Curves.polyline(polyline, Self.rough) }
        return polyline.vertices.map { SIMD3($0.position.x, $0.position.y, polyline.elevation) }
    }

    /// The curve stays within its control points.
    private func points(of spline: Spline) -> [SIMD3<Double>] {
        spline.controlPoints.isEmpty ? spline.fitPoints : spline.controlPoints
    }

    private func points(of edge: HatchEdge) -> [SIMD3<Double>] {
        switch edge {
        case .polyline(var polyline):
            polyline.isClosed = true
            return points(of: polyline)
        case .line(let a, let b): return [SIMD3(a, 0), SIMD3(b, 0)]
        case .arc(let center, let radius, let start, let end, let isCounterClockwise):
            let (from, to) = isCounterClockwise ? (start, end) : (end, start)
            return Curves.arc(center: SIMD3(center, 0), radius: radius, start: from, end: to, Self.rough)
        case .ellipse(let center, let majorAxis, let ratio, let start, let end, let isCounterClockwise):
            let (from, to) = isCounterClockwise ? (start, end) : (end, start)
            return Curves.ellipse(
                center: SIMD3(center, 0), majorAxis: SIMD3(majorAxis, 0), ratio: ratio, start: from, end: to,
                Self.rough)
        case .spline(let spline): return points(of: spline)
        }
    }

    // MARK: - Shape

    /// Whether everything the entity draws lies in planes parallel to XY of its block.
    static func isFlat(_ entity: Entity) -> Bool {
        guard isUpright(entity.properties.extrusion) else { return false }
        switch entity.geometry {
        case .face, .mesh: return false
        case .polyline(let polyline): return !polyline.isSpatial && entity.properties.thickness == 0
        case .line, .circle, .arc, .fill: return entity.properties.thickness == 0
        default: return true
        }
    }

    /// Along Z, up or down.
    static func isUpright(_ extrusion: SIMD3<Double>) -> Bool {
        let axis = Coordinates.axis(extrusion)
        return max(abs(axis.x), abs(axis.y)) < 1e-6
    }
}
