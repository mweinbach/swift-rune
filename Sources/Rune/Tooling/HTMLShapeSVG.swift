import Foundation
import RuneMotion

extension HTMLCSSExporter {
    /// Shape geometry is expressed in view-box coordinates. Angle gradients are
    /// resolved against each operation's own bounds, including compound holes.
    public static func svg(_ shape: Shape, size: (Float, Float)) -> String {
        let box = shape.viewBox ?? Vec2(size.0, size.1)
        var out = "<svg viewBox=\"0 0 \(num(box.x)) \(num(box.y))\" preserveAspectRatio=\"none\""
        out += " width=\"100%\" height=\"100%\" aria-hidden=\"true\" focusable=\"false\">"
        var svg = HTMLShapeWriter()
        for op in shape.ops { svg.write(op) }
        svg.flush()
        if !svg.defs.isEmpty { out += "<defs>" + svg.defs + "</defs>" }
        return out + svg.body + "</svg>"
    }
}

private struct HTMLShapeWriter {
    var defs = ""
    var body = ""
    private var gradientID = 0
    private var pendingFill: Color?
    private var pendingPath = ""

    private func num(_ v: Float) -> String { HTMLCSSExporter.num(v) }
    private func color(_ c: Color) -> String { HTMLCSSExporter.color(c) }
    private func pair(_ v: Vec2) -> String { "\(num(v.x)),\(num(v.y))" }

    private func contour(_ points: [Vec2]) -> String {
        guard points.count >= 3, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return "" }
        return "M" + points.map(pair).joined(separator: "L") + "Z"
    }

    private mutating func path(_ d: String, _ paint: String, evenOdd: Bool = false, antiAliased: Bool = true) {
        guard !d.isEmpty else { return }
        body += "<path fill=\"\(paint)\""
        if evenOdd { body += " fill-rule=\"evenodd\"" }
        if !antiAliased { body += " shape-rendering=\"crispEdges\"" }
        body += " d=\"\(d)\"/>"
    }

    mutating func flush() {
        if let fill = pendingFill { path(pendingPath, color(fill)) }
        pendingFill = nil
        pendingPath.removeAll(keepingCapacity: true)
    }

    private mutating func fill(_ points: [Vec2], _ paint: Color) {
        let d = contour(points)
        guard !d.isEmpty else { return }
        if pendingFill != paint { flush() }
        pendingFill = paint
        pendingPath += d
    }

    private mutating func stroke(_ points: [Vec2], _ closed: Bool, _ width: Float, _ style: StrokeStyle, _ paint: Color) {
        flush()
        let tag = closed ? "polygon" : "polyline"
        body += "<\(tag) fill=\"none\" stroke=\"\(color(paint))\" stroke-width=\"\(num(width))\""
        body += " stroke-linecap=\"\(style.cap)\" stroke-linejoin=\"\(style.join)\""
        if style.join == .miter { body += " stroke-miterlimit=\"\(num(style.miterLimit))\"" }
        if style.isDashed {
            body += " stroke-dasharray=\"\(style.dashArray.map(num).joined(separator: " "))\""
            if style.dashOffset != 0 { body += " stroke-dashoffset=\"\(num(style.dashOffset))\"" }
        }
        body += " vector-effect=\"non-scaling-stroke\" points=\"\(points.map(pair).joined(separator: " "))\"/>"
    }

    private mutating func gradient(_ g: ShapeGradient, from low: Vec2, to high: Vec2) -> String {
        let id = "sg\(gradientID)"
        gradientID += 1
        let attributes = " id=\"\(id)\" gradientUnits=\"userSpaceOnUse\""
        let stops = g.stops.map { "<stop offset=\"\(num($0.offset))\" stop-color=\"\(color($0.color))\"/>" }.joined()
        func linear(_ start: Vec2, _ end: Vec2) -> String {
            "<linearGradient\(attributes) x1=\"\(num(start.x))\" y1=\"\(num(start.y))\" x2=\"\(num(end.x))\" y2=\"\(num(end.y))\">\(stops)</linearGradient>"
        }
        switch g.kind {
        case let .linear(start, end):
            defs += linear(start, end)
        case let .linearAngle(angle):
            let dx = sinf(angle), dy = -cosf(angle)
            let center = Vec2((low.x + high.x) * 0.5, (low.y + high.y) * 0.5)
            let half = (abs(dx) * max(0, high.x - low.x) + abs(dy) * max(0, high.y - low.y)) * 0.5
            let offset = Vec2(dx * half, dy * half)
            defs += linear(Vec2(center.x - offset.x, center.y - offset.y),
                           Vec2(center.x + offset.x, center.y + offset.y))
        case let .radial(center, radii, rotation):
            let r = max(radii.x, radii.y, 0.001)
            defs += "<radialGradient\(attributes) cx=\"\(num(center.x))\" cy=\"\(num(center.y))\" r=\"\(num(r))\""
            if abs(rotation) > 1e-6 || abs(radii.x - radii.y) > 1e-4 {
                defs += " gradientTransform=\"translate(\(num(center.x)) \(num(center.y))) rotate(\(num(rotation * 180 / .pi)))"
                defs += " scale(\(num(radii.x / r)) \(num(radii.y / r))) translate(\(num(-center.x)) \(num(-center.y)))\""
            }
            defs += ">\(stops)</radialGradient>"
        }
        return "url(#\(id))"
    }

    private mutating func gradientPath(_ groups: [[Vec2]], _ g: ShapeGradient, evenOdd: Bool = false, antiAliased: Bool = true) {
        flush()
        guard !g.stops.isEmpty else { return }
        var low = Vec2(.infinity, .infinity), high = Vec2(-.infinity, -.infinity)
        var d = ""
        for group in groups {
            let segment = contour(group)
            guard !segment.isEmpty else { continue }
            for point in group {
                low.x = min(low.x, point.x)
                low.y = min(low.y, point.y)
                high.x = max(high.x, point.x)
                high.y = max(high.y, point.y)
            }
            d += segment
        }
        guard !d.isEmpty else { return }
        let paint = gradient(g, from: low, to: high)
        path(d, paint, evenOdd: evenOdd, antiAliased: antiAliased)
    }

    /// Normalize adjacent radii together so the arcs meet without crossing.
    private mutating func rectangle(_ rect: [Float], _ radii: [Float], _ paint: String) {
        guard rect.count >= 4, rect[2] >= 0, rect[3] >= 0 else { return }
        let x = rect[0], y = rect[1], w = rect[2], h = rect[3]
        let r = (0..<4).map { max(0, $0 < radii.count ? radii[$0] : radii.first ?? 0) }
        var factor: Float = 1
        for (sum, limit) in [(r[0]+r[1], w), (r[3]+r[2], w), (r[0]+r[3], h), (r[1]+r[2], h)] where sum > limit {
            factor = min(factor, limit / sum)
        }
        let tl = r[0] * factor, tr = r[1] * factor, br = r[2] * factor, bl = r[3] * factor
        if tl == tr && tr == br && br == bl {
            body += "<rect x=\"\(num(x))\" y=\"\(num(y))\" width=\"\(num(w))\" height=\"\(num(h))\""
            if tl > 0 { body += " rx=\"\(num(tl))\" ry=\"\(num(tl))\"" }
            body += " fill=\"\(paint)\"/>"
        } else {
            func arc(_ radius: Float, _ x: Float, _ y: Float) -> String {
                " A\(num(radius)),\(num(radius)),0,0,1,\(num(x)),\(num(y))"
            }
            var d = "M\(num(x + tl)),\(num(y)) H\(num(x + w - tr))"
            d += arc(tr, x + w, y + tr) + " V\(num(y + h - br))"
            d += arc(br, x + w - br, y + h) + " H\(num(x + bl))"
            d += arc(bl, x, y + h - bl) + " V\(num(y + tl))"
            d += arc(tl, x + tl, y) + " Z"
            path(d, paint)
        }
    }

    mutating func write(_ op: Shape.Op) {
        switch op {
        case let .fill(points, c):
            fill(points, c)
        case let .tris(points, colors):
            guard !colors.isEmpty else { return }
            for index in 0..<(points.count / 3) {
                fill(Array(points[3 * index..<(3 * index + 3)]), colors[min(index, colors.count - 1)])
            }
        case let .fillCompound(contours, rule, c):
            flush()
            path(contours.map(contour).joined(), color(c), evenOdd: rule == .evenOdd)
        case let .fillDiagram(spec, offset, c, _):
            flush()
            var d = ""
            spec.writeSVGPathData(&d, offset: offset)
            if !d.isEmpty { path(d, color(c), evenOdd: spec.fillRule == .evenOdd, antiAliased: spec.antiAlias) }
        case let .fillArea(area, c):
            flush()
            path(area.contours.map(contour).joined(), color(c), evenOdd: area.rule == .evenOdd, antiAliased: area.antiAliased)
        case .hidden: break
        case let .segment(a, b, width, cap, c):
            stroke([a, b], false, width, StrokeStyle(cap: cap), c)
        case let .stroke(points, closed, width, cap, c):
            stroke(points, closed, width, StrokeStyle(cap: cap), c)
        case let .strokeStyled(points, closed, width, style, c):
            stroke(points, closed, width, style, c)
        case let .rect(rect, radii, c):
            flush()
            rectangle(rect, radii, color(c))
        case let .fillGradient(points, g):
            gradientPath([points], g)
        case let .fillCompoundGradient(contours, rule, g):
            gradientPath(contours, g, evenOdd: rule == .evenOdd)
        case let .fillAreaGradient(area, g):
            gradientPath(area.contours, g, evenOdd: area.rule == .evenOdd, antiAliased: area.antiAliased)
        case let .rectGradient(rect, radii, g):
            flush()
            guard rect.count >= 4, !g.stops.isEmpty else { return }
            let paint = gradient(g, from: Vec2(rect[0], rect[1]), to: Vec2(rect[0] + rect[2], rect[1] + rect[3]))
            rectangle(rect, radii, paint)
        }
    }
}
