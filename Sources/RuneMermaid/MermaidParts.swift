import Foundation
import Rune

enum PartKind: Equatable {
    case node
    case edge
    case frame

    var prefix: String {
        switch self {
        case .node: "n:"
        case .edge: "e:"
        case .frame: "g:"
        }
    }

    var enter: Transition {
        switch self {
        case .node: .scale(0.96)
        case .edge: .draw
        case .frame: .opacity
        }
    }

    var labelEnter: (Transition, Float) {
        switch self {
        case .node: (.scale(0.96), 0.0)
        case .edge: (.opacity, 0.12)
        case .frame: (.opacity, 0.0)
        }
    }
}

#if !os(WASI) || !RUNE_BROWSER_ASSETS
enum Part: Equatable {
    case index(PartKind, Int)
    case key(PartKind, String)
}

struct PartNames {
    var nodes: [String] = []
    var edges: [String] = []
    var frames: [String] = []

    init(nodes: [String] = [], edges: [String] = [], frames: [String] = []) {
        self.nodes = nodes
        self.edges = edges
        self.frames = frames
    }

    static func fromLayered(nodes: [String], edges: [(from: Int, to: Int)], frames: [String]) -> PartNames {
        struct EdgePair: Hashable {
            let from: Int
            let to: Int
        }
        func nodeId(_ i: Int) -> String {
            nodes.indices.contains(i) ? nodes[i] : "#\(i)"
        }
        var seen = [EdgePair: Int](minimumCapacity: edges.count)
        var edgeNames: [String] = []
        edgeNames.reserveCapacity(edges.count)
        for e in edges {
            let pair = EdgePair(from: e.from, to: e.to)
            let count = (seen[pair] ?? 0) + 1
            seen[pair] = count
            let from = nodeId(e.from), to = nodeId(e.to)
            var name = String()
            name.reserveCapacity(from.utf8.count + 1 + to.utf8.count + (count > 1 ? 4 : 0))
            name += from
            name += ">"
            name += to
            if count > 1 { name += "~\(count - 1)" }
            edgeNames.append(name)
        }
        return PartNames(nodes: nodes, edges: edgeNames, frames: frames)
    }

    func key(for part: Part) -> (String, PartKind) {
        switch part {
        case let .index(kind, i):
            let list: [String] = switch kind {
            case .node: nodes
            case .edge: edges
            case .frame: frames
            }
            let name = list.indices.contains(i) ? list[i] : "#\(i)"
            return ("\(kind.prefix)\(name)", kind)
        case let .key(kind, s):
            return ("\(kind.prefix)\(s)", kind)
        }
    }
}

struct PartMark {
    let opIndex: Int
    let labelIndex: Int
    let part: Part?
}
#endif

struct ScenePiece {
    let key: String
    let kind: PartKind?
    let at: Vec2
    let size: Vec2
    let shapes: [Shape]
    var analytic: Bool = false

    func el<State>(streaming: Bool, scale: Float) -> El<State> {
        let enter: Transition = switch kind {
        case let .some(k) where streaming: k.enter
        case .none where streaming: .opacity
        default: .none
        }
        var node = El<State>(direction: .row)
            .role(.image)
            .key(key)
            .diagramPosition(at.x * scale, at.y * scale, streaming: streaming)
            .transition(enter)
        if analytic {
            // Rounding a stretched viewBox to whole pixels would introduce
            // unequal axis scales and force the analytic path to fall back.
            node = node.size(size.x, size.y).origin(0, 0)
            if scale.isFinite && scale > 1e-4 && abs(scale - 1) > 1e-6 {
                node = node.scale(scale)
                node.shapes = shapes.map { shape in
                    // Each sampled stroke is a separate shape. Compensate for fit
                    // shrink only so borders keep the same width as edge strokes.
                    guard case let .stroke(points, closed, width, cap, color) = shape.ops.first else {
                        return shape
                    }
                    return Shape().strokeWith(points, closed: closed, width: width / scale, cap: cap, color: color)
                }
            } else {
                node.shapes = shapes
            }
        } else {
            node = node.size(size.x * scale, size.y * scale)
            node.shapes = shapes
        }
        if streaming {
            node = node.animate(MotionTokens.SETTLE).animateLayout()
        }
        return node
    }
}

typealias LabelKey = (key: String, kind: PartKind?)

#if !os(WASI) || !RUNE_BROWSER_ASSETS
enum PartSplitter {
    static func split(
        canvas: Canvas, analytic: PathBudget? = nil, map: (Vec2) -> Vec2
    ) -> ([ScenePiece], [LabelKey]) {
        var pieces: [ScenePiece] = []
        pieces.reserveCapacity(canvas.marks.count)
        var labelKeys: [LabelKey] = Array(repeating: ("", nil), count: canvas.labels.count)
        var seen = [String: Int](minimumCapacity: canvas.marks.count)
        var restLabels = 0
        var restRuns = 0

        for (part, opRange, labelRange) in canvas.runs() {
            let (key, kind): (String, PartKind?)
            if let p = part {
                let resolved = canvas.partKey(p)
                key = resolved.0
                kind = resolved.1
            } else {
                restRuns += 1
                key = restRuns == 1 ? "shape" : "shape\(restRuns)"
                kind = nil
            }
            let n = seen[key] ?? 0
            let runKey = n == 0 ? key : "\(key)~\(n)"
            seen[key] = n + 1

            for (j, i) in labelRange.enumerated() {
                if let k = kind {
                    labelKeys[i] = ("\(runKey).t\(j)", k)
                } else {
                    restLabels += 1
                    labelKeys[i] = ("t\(restLabels - 1)", nil)
                }
            }

            if let piece = makePiece(canvas, opRange, key: runKey, kind: kind, analytic: analytic, map: map) {
                pieces.append(piece)
            }
        }
        return (pieces, labelKeys)
    }

    private static func makePiece(
        _ canvas: Canvas, _ range: Range<Int>, key: String, kind: PartKind?,
        analytic: PathBudget?, map: (Vec2) -> Vec2
    ) -> ScenePiece? {
        var x0 = Float.greatestFiniteMagnitude
        var y0 = Float.greatestFiniteMagnitude
        var x1 = -Float.greatestFiniteMagnitude
        var y1 = -Float.greatestFiniteMagnitude

        func add(_ p: Vec2, _ r: Float) {
            x0 = min(x0, p.x - r)
            y0 = min(y0, p.y - r)
            x1 = max(x1, p.x + r)
            y1 = max(y1, p.y + r)
        }

        var hasAnalytic = false
        for i in range {
            switch canvas.ops[i] {
            case let .fill(points, _):
                for p in points { add(map(p), 0) }
                if analytic != nil, let path = canvas.opPaths[i] {
                    hasAnalytic = true
                    if let b = path.spec.bounds {
                        let o = path.origin
                        add(map(Vec2(o.x + b.left, o.y + b.top)), 0)
                        add(map(Vec2(o.x + b.right, o.y + b.bottom)), 0)
                    }
                }
            case let .stroke(points, _, width, _, _):
                for p in points { add(map(p), width / 2.0 + 1.0) }
            }
        }

        if x0 > x1 { return nil }
        let origin = Vec2(x0, y0)
        let size = Vec2(max(x1 - x0, 1.0), max(y1 - y0, 1.0))

        let shapes: [Shape] = range.map { i in
            let op = canvas.ops[i]
            if let budget = analytic, case .fill(_, let color) = op, let path = canvas.opPaths[i] {
                let p = map(path.origin)
                let offset = Vec2(p.x - origin.x, p.y - origin.y)
                return Shape().fillDiagramPathAt(path.spec, offset: offset, color: color, budget: budget)
            }
            let localPoints: [Vec2] = switch op {
            case let .fill(pts, _), let .stroke(pts, _, _, _, _):
                pts.map {
                    let mapped = map($0)
                    return Vec2(mapped.x - origin.x, mapped.y - origin.y)
                }
            }
            let shape = op.toShape(points: localPoints)
            return hasAnalytic ? shape : shape.viewBox(size.x, size.y)
        }

        return ScenePiece(key: key, kind: kind, at: origin, size: size, shapes: shapes, analytic: hasAnalytic)
    }
}
#endif

extension El {
    /// Growth stacks may settle layout immediately. Spring the offset so streamed
    /// pieces still glide, and commit quiet diagrams at their final coordinates.
    consuming func diagramPosition(_ x: Float, _ y: Float, streaming: Bool) -> Self {
        if streaming { return absolute(x: 0, y: 0).offset(x, y) }
        return absolute(x: x, y: y)
    }
}
