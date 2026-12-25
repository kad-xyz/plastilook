import DrawingModel
import Foundation

/// `LEADER` and `MULTILEADER`.
struct DxfLeaderDecoder: DxfEntityDecoder {
    func decode(_ record: DxfEntityRecord, _ encoding: DxfEncoding) -> [EntityGeometry]? {
        let leader: MultiLeader?
        switch record.kind {
        case "LEADER": leader = Self.canRead(record) ? Self.leader(record) : nil
        case "MULTILEADER", "MLEADER": leader = Self.canRead(record) ? Self.multileader(record, encoding) : nil
        default: return nil
        }
        return leader.map { [.leader($0)] } ?? record.unsupported
    }

    private static func canRead(_ record: DxfEntityRecord) -> Bool {
        guard !record.hasInvalidValue else { return false }
        let vertexCount = record.pairs.reduce(0) { $1.code == 10 ? $0 + 1 : $0 }
        return vertexCount <= record.limits.maxVerticesPerEntity
    }

    /// The size of the arrow is in the dimension style, which is not read: it is zero, and the
    /// renderer has to choose one. The note is an entity of its own.
    private static func leader(_ record: DxfEntityRecord) -> MultiLeader? {
        let line = record.points(10)
        guard line.count > 1 else { return nil }
        return MultiLeader(lines: [line], hasArrow: record.integer(71) != 0)
    }

    /// A block in place of the text is left out: the file has only its handle.
    private static func multileader(_ record: DxfEntityRecord, _ encoding: DxfEncoding) -> MultiLeader? {
        let parts = MultileaderParts(record)
        // 0 means that the lines are invisible.
        let lines = parts.entity.integer(170) == 0 ? [] : parts.lines()
        let text = Self.text(parts.context, encoding)
        guard !lines.isEmpty || text != nil else { return nil }
        let arrowSize = parts.entity.real(42) ?? parts.context.real(140)
        return MultiLeader(lines: lines, arrowSize: max(0, arrowSize ?? 0), hasArrow: arrowSize != 0, text: text)
    }

    private static func text(_ context: DxfEntityRecord, _ encoding: DxfEncoding) -> MultilineText? {
        guard let string = context.text(304, encoding), !string.isEmpty,
              let position = context.point(12) else { return nil }
        var text = MultilineText(string: string, position: position, height: context.real(41) ?? 0)
        text.width = max(0, context.real(43) ?? 0)
        if let direction = context.direction(13) {
            text.direction = direction
        } else if let angle = context.real(42) {
            // Unlike most angles in a DXF, in radians.
            text.direction = DxfPlane(normal: context.point(11)).direction(angle: angle)
        }
        if let attachment = context.integer(171), (1...9).contains(attachment) { text.attachment = attachment }
        if let spacing = context.real(45), spacing > 0 { text.lineSpacing = spacing }
        // The style is a handle too.
        text.style = DxfEntityRecord.defaultTextStyle
        return text
    }
}

/// A `MULTILEADER` taken apart. Its sections are nested, and the same group code means different
/// things in them: `CONTEXT_DATA{ LEADER{ LEADER_LINE{ } } }`. A missing end of a section is no
/// problem if the next one starts.
private struct MultileaderParts {
    private enum Section {
        case entity, context, leader, line
    }

    /// The pairs outside of all sections.
    private(set) var entity: DxfEntityRecord
    /// The pairs of `CONTEXT_DATA` without the leaders.
    private(set) var context: DxfEntityRecord
    /// The lines of each leader, and its own pairs, which tell where all of them end.
    private var leaders: [(lines: [[SIMD3<Double>]], connection: DxfEntityRecord)] = []

    private var section = Section.entity
    /// The same for the current leader, and the pairs of the current line.
    private var leaderLines: [[SIMD3<Double>]] = []
    private var connection: DxfEntityRecord
    private var line: DxfEntityRecord

    init(_ record: DxfEntityRecord) {
        entity = record
        entity.pairs = []
        context = entity
        connection = entity
        line = entity
        for pair in record.pairs { add(pair) }
        endLeader()
    }

    private mutating func add(_ pair: DxfPair) {
        switch (section, pair.code) {
        case (.entity, 300):
            section = .context
        case (.context, 301), (.leader, 301), (.line, 301):
            endLeader()
            section = .entity
        case (.context, 302), (.leader, 302), (.line, 302):
            endLeader()
            section = .leader
        case (.leader, 303), (.line, 303):
            endLeader()
            section = .context
        // In the context this is the text.
        case (.leader, 304), (.line, 304):
            endLine()
            section = .line
        case (.line, 305):
            endLine()
            section = .leader
        case (.entity, _): entity.pairs.append(pair)
        case (.context, _): context.pairs.append(pair)
        case (.leader, _): connection.pairs.append(pair)
        case (.line, _): line.pairs.append(pair)
        }
    }

    private mutating func endLine() {
        let points = line.points(10)
        if !points.isEmpty { leaderLines.append(points) }
        line.pairs = []
    }

    private mutating func endLeader() {
        endLine()
        if !leaderLines.isEmpty { leaders.append((leaderLines, connection)) }
        leaderLines = []
        connection.pairs = []
    }

    /// All lines of all leaders, from the arrow to the note.
    func lines() -> [[SIMD3<Double>]] {
        // The landing is a short horizontal line at the end. A spline never bends there.
        let hasLanding = entity.integer(291) != 0 && entity.integer(170) != 2
        return leaders.flatMap { leader in
            let end = Self.end(of: leader.connection, hasLanding: hasLanding)
            return leader.lines.map { $0 + end }.filter { $0.count > 1 }
        }
    }

    /// The point where the lines of a leader meet, and the end of the landing. Without a landing they
    /// go straight to where it would end.
    private static func end(of connection: DxfEntityRecord, hasLanding: Bool) -> [SIMD3<Double>] {
        guard let last = connection.points(10).first else { return [] }
        // Lines that come to the note from above or below end at the point itself.
        guard (connection.integer(271) ?? 0) == 0, let length = connection.real(40), length > 0 else { return [last] }
        var direction = SIMD3<Double>(1, 0, 0)
        if connection.integer(291) != 0, let own = connection.direction(11) {
            // Divided first: the square of a large number may not fit.
            let scaled = own / max(abs(own.x), abs(own.y), abs(own.z))
            direction = scaled / (scaled * scaled).sum().squareRoot()
        }
        let landing = last + direction * length
        return hasLanding ? [last, landing] : [landing]
    }
}
