// rune-mermaid/src/wire/decode.rs
import Foundation
import Rune

extension MermaidWire {
    /// Validate the envelope before consuming any variable-length data.
    /// Count limits are cumulative across ordinary and hover shapes.
    final class Reader {
        private let bytes: [UInt8]
        private(set) var cursor = 5
        private var totalOperations = 0
        private var totalPoints = 0
        private var totalCommands = 0

        init(payload: [UInt8], limit: Int) throws {
            guard payload.count <= limit else { throw Failure.limitExceeded }
            bytes = payload
            cursor = 0
        }

        init(_ bytes: [UInt8], kind: Kind) throws {
            guard bytes.count <= kind.limit else { throw Failure.limitExceeded }
            guard bytes.count >= 5 else { throw Failure.truncated }
            guard bytes.starts(with: magic) || (kind == .style && bytes.starts(with: geometryMagic)) else {
                throw Failure.badMagic
            }
            guard bytes[4] == kind.rawValue else { throw Failure.badKind }
            self.bytes = bytes
        }

        func finish() throws {
            guard cursor == bytes.count else { throw Failure.trailingBytes }
        }

        func byte() throws -> UInt8 {
            guard cursor < bytes.count else { throw Failure.truncated }
            defer { cursor += 1 }
            return bytes[cursor]
        }

        func flag() throws -> Bool {
            switch try byte() {
            case 0: false
            case 1: true
            default: throw Failure.invalidTag
            }
        }

        func word() throws -> UInt32 {
            guard cursor <= bytes.count - 4 else { throw Failure.truncated }
            defer { cursor += 4 }
            return bytes.withUnsafeBytes { buffer in
                UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: cursor, as: UInt32.self))
            }
        }

        func count(_ max: Int = Int.max) throws -> Int {
            guard let value = Int(exactly: try word()), value <= max else { throw Failure.limitExceeded }
            return value
        }

        func array<T>(_ n: Int, _ element: () throws -> T) rethrows -> [T] {
            var items: [T] = []
            items.reserveCapacity(min(n, 128))
            for _ in 0..<n { items.append(try element()) }
            return items
        }

        func float(allowInfinity: Bool = false) throws -> Float {
            let value = Float(bitPattern: try word())
            guard value.isFinite || allowInfinity && value == .infinity else { throw Failure.nonFiniteFloat }
            return value
        }

        func dimension(positive: Bool = false) throws -> Float {
            let value = try float()
            guard positive ? value > 0 : value >= 0 else { throw Failure.negativeDimension }
            return value
        }

        func point() throws -> Vec2 { try Vec2(float(), float()) }
        func size() throws -> Vec2 { try Vec2(dimension(), dimension()) }

        func color() throws -> Color {
            try Color(r: float(), g: float(), b: float(), a: float())
        }

        func string(_ limit: Int = maxString) throws -> String {
            let length = try count(limit)
            guard length <= bytes.count - cursor else { throw Failure.truncated }
            defer { cursor += length }
            guard let text = String(validating: bytes[cursor..<(cursor + length)], as: UTF8.self) else {
                throw Failure.invalidUTF8
            }
            return text
        }

        func budget() throws -> PathBudget {
            try PathBudget(
                maxCurvesPerBand: count(), maxTotalCurves: count(), maxProjectedAreaPx: dimension(),
                maxRecordTexels: count(), minStoreHeadroomTexels: count()
            )
        }

        func steady() throws -> SteadyMemory {
            let layouts = try array(count(256)) {
                try SteadyMemo(
                    rank: array(count(maxNodes)) { try count(maxNodes) },
                    along: array(count(maxNodes)) { try flag() ? float() : nil },
                    depth: array(count(maxNodes)) { try float() },
                    ids: array(count(maxNodes)) { try string() }
                )
            }
            return try SteadyMemory(layouts: layouts, turned: flag(), origin: flag() ? point() : nil, size: size())
        }

        func error() throws -> MermaidError {
            switch try byte() {
            case 0: return .empty
            case 1: return .unsupportedDiagram(header: try string())
            case 2:
                let diagram = try string()
                let limit = try count()
                let tag = Int(try byte())
                let kinds = ["items", "participants", "members", "attributes"]
                guard kinds.indices.contains(tag) else { throw Failure.invalidTag }
                return .itemLimitExceeded(diagram: diagram, limit: limit, kind: kinds[tag])
            case 3: return try .depthLimitExceeded(diagram: string(), limit: count())
            case 4: return .layoutLimitExceeded(diagram: try string())
            case 5:
                return try .noItems(diagram: string(), line: flag() ? count() : nil,
                                    statement: flag() ? string() : nil)
            case 6: return .internalError
            case 7: return .moduleUnavailable
            default: throw Failure.invalidTag
            }
        }

        func mode() throws -> MermaidHover {
            switch try byte() {
            case 0: .off
            case 1: .edges
            case 2: .neighbours
            default: throw Failure.invalidTag
            }
        }

        private func cap() throws -> LineCap {
            switch try byte() {
            case 0: .butt
            case 1: .round
            case 2: .square
            default: throw Failure.invalidTag
            }
        }

        private func partKind() throws -> PartKind? {
            switch try byte() {
            case 0: nil
            case 1: .node
            case 2: .edge
            case 3: .frame
            default: throw Failure.invalidTag
            }
        }

        private func alignment() throws -> TextAlign {
            switch try byte() {
            case 0: .leading
            case 1: .center
            case 2: .trailing
            default: throw Failure.invalidTag
            }
        }

        private func operations() throws -> Int {
            let length = try count(maxOperations - totalOperations)
            totalOperations += length
            return length
        }

        private func points(_ minimum: Int) throws -> [Vec2] {
            let length = try count(min(maxPoints, maxTotalPoints - totalPoints))
            guard length >= minimum else { throw Failure.limitExceeded }
            totalPoints += length
            return try array(length) { try point() }
        }

        private func command() throws -> PathCommand {
            switch try byte() {
            case 0: try .moveTo(point())
            case 1: try .lineTo(point())
            case 2: try .quadTo(control: point(), to: point())
            case 3: try .cubicTo(c1: point(), c2: point(), to: point())
            case 4: .close
            default: throw Failure.invalidTag
            }
        }

        // Swift scene pieces store separate shapes for fills and strokes
        // so that view-box fitting preserves the width of sampled strokes.
        private func shapes() throws -> [Shape] {
            let box = try flag() ? point() : nil
            if let box, box.x <= 0 || box.y <= 0 { throw Failure.nonPositiveScale }
            return try array(operations()) {
                var shape = Shape()
                switch try byte() {
                case 0:
                    let color = try color()
                    let antialias = try flag()
                    let contour = try points(3)
                    shape = antialias ? shape.fill(contour, color: color) : shape.fillCrisp(contour, color: color)
                case 1:
                    let closed = try flag()
                    let width = try dimension(positive: true)
                    let cap = try cap()
                    let color = try color()
                    shape = try shape.strokeWith(points(2), closed: closed, width: width, cap: cap, color: color)
                case 2:
                    let offset = try point()
                    let color = try color()
                    let budget = try flag() ? budget() : .default
                    let length = try count(maxCommands - totalCommands)
                    guard length > 0 else { throw Failure.limitExceeded }
                    totalCommands += length
                    let commands = try array(length) { try command() }
                    shape = shape.fillDiagramPathAt(DiagramPathSpec(commands), offset: offset, color: color, budget: budget)
                default: throw Failure.invalidTag
                }
                shape.viewBox = box
                return shape
            }
        }

        private func label(_ base: TextStyle) throws -> CanvasLabel {
            let text = try string()
            let whole = try flag()
            let ranges = try array(count(maxNodes)) {
                let start = try count()
                let end = try count()
                guard start <= end, end <= text.utf8.count,
                      MermaidWire.isBoundary(start, in: text), MermaidWire.isBoundary(end, in: text) else {
                    throw Failure.invalidCodeRange
                }
                return start..<end
            }
            let at = try point()
            let size = try size()
            var font = base
            font.size = try dimension(positive: true)
            font.weight = try dimension()
            let height = try float()
            font.lineHeight = height > 0 ? height : nil
            font.italic = try flag()
            return try CanvasLabel(text: text, code: MermaidCode(ranges: ranges, whole: whole),
                                   at: at, size: size, font: font, color: color(), wrap: flag(), align: alignment())
        }

        private func canvasOp() throws -> CanvasOp {
            switch try byte() {
            case 0:
                let color = try color()
                return .fill(points: try points(3), color: color)
            case 1:
                let closed = try flag()
                let width = try dimension()
                let cap = try cap()
                let color = try color()
                return .stroke(points: try points(2), closed: closed, width: width, cap: cap, color: color)
            default: throw Failure.invalidTag
            }
        }

        func scene(_ font: TextStyle) throws -> MermaidScene {
            let title = try flag() ? string() : nil
            let titleSize = try flag() ? size() : nil
            let measured = try size()
            let full = try size()
            let scale = try float()
            guard scale > 0 else { throw Failure.nonPositiveScale }
            let lit = try color()
            let pill = try color()
            let offset = try point()
            let pieces = try array(count(maxPieces)) {
                let key = try string()
                let kind = try partKind()
                let at = try point()
                let size = try size()
                let analytic = try flag()
                return try ScenePiece(key: key, kind: kind, at: at, size: size, shapes: shapes(), analytic: analytic)
            }
            var keys: [LabelKey] = []
            let labels = try array(count(maxPieces)) {
                keys.append(try (string(), partKind()))
                return try label(font)
            }
            let hovers = try array(count(maxPieces)) {
                let key = try string()
                let rect = try (float(), float(), dimension(), dimension())
                let lit = try shapes()
                let indices = try array(count(maxNodes)) {
                    let index = try count()
                    guard index < labels.count else { throw Failure.invalidLabelIndex }
                    return index
                }
                return HoverSpot(key: key, rect: rect, shapes: lit, labels: indices)
            }
            let ops = try array(operations()) { try canvasOp() }
            return MermaidScene(title: title, titleSize: titleSize, size: measured, full: full,
                                scale: scale, pieces: pieces, labels: labels, labelKeys: keys,
                                hovers: hovers, lit: lit, pill: pill, ops: ops, opsOffset: offset)
        }
    }

    static func isBoundary(_ offset: Int, in string: String) -> Bool {
        guard offset >= 0, offset <= string.utf8.count else { return false }
        if offset == string.utf8.count { return true }
        let i = string.utf8.index(string.utf8.startIndex, offsetBy: offset)
        return string.utf8[i] & 0xC0 != 0x80
    }

    static func decodeSceneResult(_ bytes: [UInt8], font: TextStyle) throws -> Response {
        let reader = try Reader(bytes, kind: .scene)
        let memory = try reader.flag() ? reader.steady() : nil
        let result: Result<MermaidScene, MermaidError> = try reader.flag()
            ? .success(reader.scene(font)) : .failure(reader.error())
        try reader.finish()
        return .init(result: result, steady: memory)
    }

    static func decodeSVGResult(_ bytes: [UInt8]) throws -> Result<String, MermaidError> {
        let reader = try Reader(bytes, kind: .svg)
        let result: Result<String, MermaidError> = try reader.flag()
            ? .success(reader.string(maxWire - 16)) : .failure(reader.error())
        try reader.finish()
        return result
    }

    static func decodeStyleRequest(_ bytes: [UInt8]) throws -> Request {
        let reader = try Reader(bytes, kind: .style)
        let colors = try reader.array(10) { try reader.color() }
        let size = try reader.dimension(positive: true)
        let weight = try reader.dimension()
        let height = try reader.float()
        let tracking = try reader.float()
        let italic = try reader.flag()
        var font = TextStyle(size: size, weight: weight)
        font.lineHeight = height > 0 ? height : nil
        font.letterSpacing = tracking
        font.italic = italic
        switch try reader.byte() {
        case 0: font.family = .systemUI
        case 1: font.family = .monospace
        case 2: font.family = .systemMono
        case 3: font.family = .custom(try reader.string())
        default: throw Failure.invalidTag
        }
        switch try reader.byte() {
        case 0: font.opticalSize = .auto
        case 1: font.opticalSize = .fontDefault
        case 2: font.opticalSize = .fixed(try reader.float())
        default: throw Failure.invalidTag
        }
        let width = try reader.float(allowInfinity: true)
        guard width >= 0 else { throw Failure.negativeDimension }
        let scale = try reader.float()
        let items = try reader.count()
        var style = try MermaidTheme(
            text: colors[0], muted: colors[1], surface: colors[2], surfaceBorder: colors[3], nodeFill: colors[4],
            nodeBorder: colors[5], line: colors[6], clusterFill: colors[7], noteFill: colors[8], noteBorder: colors[9],
            font: font, maxWidth: width, minScale: scale, maxItems: items
        ).analyticFills(reader.flag()).pathBudget(reader.budget())
        let hover = try reader.flag() ? (reader.mode(), reader.color()) : nil
        let previous = try reader.flag() ? reader.steady() : nil
        if bytes.starts(with: geometryMagic) {
            let geometry = try FlowchartGeometry()
                .rectMinSize(Vec2(reader.dimension(), reader.dimension()))
                .rectPadding(Vec2(reader.dimension(), reader.dimension()))
                .rectRadius(reader.dimension())
                .nodeSpacing(reader.dimension())
                .rankSpacing(reader.dimension())
            style = style.flowchartGeometry(geometry)
        }
        try reader.finish()
        return .init(style: style, hover: hover, previous: previous)
    }
}
