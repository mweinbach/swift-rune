#if !os(WASI) || !RUNE_BROWSER_ASSETS
import Foundation
import Rune

/// A diagram fill in node-local coordinates. Placement stays outside the geometry
/// so equal nodes share the same compiled path, even across different colors.
struct CanvasPath {
    var origin: Vec2
    var spec: DiagramPathSpec

    private static let kappa: Float = 0.552_284_8

    static func ellipse(center: Vec2, rx: Float, ry: Float) -> Self {
        Self(origin: center, spec: .ellipse(center: .zero, rx: rx, ry: ry))
    }

    static func roundedRect(_ origin: Vec2, _ w: Float, _ h: Float, radius: Float = 0) -> Self {
        let bounded = radius.isFinite ? max(0, min(radius, w * 0.5, h * 0.5)) : 0
        return Self(origin: origin, spec: .roundedRect([0, 0, w, h], radius: bounded < 0.5 ? 0 : bounded))
    }

    static func cylinderBody(_ origin: Vec2, _ w: Float, _ h: Float, ry: Float) -> Self? {
        guard w > 0, h > 0, ry >= 0, w.isFinite, h.isFinite, ry.isFinite else { return nil }
        let cx = w * 0.5, ry = min(ry, h * 0.5)
        guard ry >= 1e-3 else { return roundedRect(origin, w, h) }
        let kx = cx * kappa, ky = ry * kappa
        var commands: [PathCommand] = [
            .moveTo(Vec2(0, ry)),
            .cubicTo(c1: Vec2(0, ry - ky), c2: Vec2(cx - kx, 0), to: Vec2(cx, 0)),
            .cubicTo(c1: Vec2(cx + kx, 0), c2: Vec2(w, ry - ky), to: Vec2(w, ry)),
        ]
        if h - 2 * ry > 1e-4 { commands.append(.lineTo(Vec2(w, h - ry))) }
        commands.append(.cubicTo(c1: Vec2(w, h - ry + ky), c2: Vec2(cx + kx, h), to: Vec2(cx, h)))
        commands.append(.cubicTo(c1: Vec2(cx - kx, h), c2: Vec2(0, h - ry + ky), to: Vec2(0, h - ry)))
        commands.append(.close)
        return Self(origin: origin, spec: DiagramPathSpec(commands))
    }

    static func horizontalCylinderBody(_ origin: Vec2, _ w: Float, _ h: Float, rx: Float) -> Self? {
        guard w > 0, h > 0, rx >= 0, w.isFinite, h.isFinite, rx.isFinite else { return nil }
        let cy = h * 0.5, rx = min(rx, w * 0.5)
        guard rx >= 1e-3 else { return roundedRect(origin, w, h) }
        let kx = rx * kappa, ky = cy * kappa
        var commands: [PathCommand] = [
            .moveTo(Vec2(w - rx, 0)),
            .cubicTo(c1: Vec2(w - rx + kx, 0), c2: Vec2(w, cy - ky), to: Vec2(w, cy)),
            .cubicTo(c1: Vec2(w, cy + ky), c2: Vec2(w - rx + kx, h), to: Vec2(w - rx, h)),
        ]
        if w - 2 * rx > 1e-4 { commands.append(.lineTo(Vec2(rx, h))) }
        commands.append(.cubicTo(c1: Vec2(rx - kx, h), c2: Vec2(0, cy + ky), to: Vec2(0, cy)))
        commands.append(.cubicTo(c1: Vec2(0, cy - ky), c2: Vec2(rx - kx, 0), to: Vec2(rx, 0)))
        commands.append(.close)
        return Self(origin: origin, spec: DiagramPathSpec(commands))
    }

    private static func delay(_ origin: Vec2, _ w: Float, _ h: Float, curved: Bool) -> Self? {
        let r = h * 0.5, inset: Float = curved ? h * 0.25 : 0
        guard w > r + inset else { return nil }
        let k = r * kappa
        var commands: [PathCommand] = [
            .moveTo(Vec2(inset, 0)),
            .lineTo(Vec2(w - r, 0)),
            .cubicTo(c1: Vec2(w - r + k, 0), c2: Vec2(w, r - k), to: Vec2(w, r)),
            .cubicTo(c1: Vec2(w, r + k), c2: Vec2(w - r + k, h), to: Vec2(w - r, h)),
            .lineTo(Vec2(inset, h)),
        ]
        if curved {
            commands.append(.quadTo(control: Vec2(0, h), to: Vec2(0, r)))
            commands.append(.quadTo(control: Vec2(0, 0), to: Vec2(inset, 0)))
        }
        commands.append(.close)
        return Self(origin: origin, spec: DiagramPathSpec(commands))
    }

    private static func bowRect(_ origin: Vec2, _ w: Float, _ h: Float) -> Self? {
        let rx = h * 0.25, cy = h * 0.5
        guard w > 2 * rx + 1e-2 else { return nil }
        let kx = rx * kappa, ky = cy * kappa
        return Self(origin: origin, spec: DiagramPathSpec([
            .moveTo(Vec2(w, 0)),
            .cubicTo(c1: Vec2(w - kx, 0), c2: Vec2(w - rx, cy - ky), to: Vec2(w - rx, cy)),
            .cubicTo(c1: Vec2(w - rx, cy + ky), c2: Vec2(w - kx, h), to: Vec2(w, h)),
            .lineTo(Vec2(rx, h)),
            .cubicTo(c1: Vec2(rx - kx, h), c2: Vec2(0, cy + ky), to: Vec2(0, cy)),
            .cubicTo(c1: Vec2(0, cy - ky), c2: Vec2(rx - kx, 0), to: Vec2(rx, 0)),
            .close,
        ]))
    }

    static func nodeFill(_ shape: NodeShape, center: Vec2, size: Vec2, rectRadius: Float = FlowchartGeometry.default.rectRadius) -> Self? {
        let w = size.x, h = size.y
        guard w > 0, h > 0, w.isFinite, h.isFinite, center.x.isFinite, center.y.isFinite else { return nil }
        let localCenter = Vec2(w * 0.5, h * 0.5)
        let origin = Vec2(center.x - localCenter.x, center.y - localCenter.y)
        func polygon(if valid: Bool) -> Self? {
            guard valid else { return nil }
            let points = ShapeRenderer.outline(shape: shape, center: localCenter, size: size)
            return Self(origin: origin, spec: .polygon(points))
        }
        switch shape {
        case .rect:
            return roundedRect(origin, w, h, radius: rectRadius)
        case .subroutine, .dividedRect, .linedRect, .windowPane, .taggedRect:
            return roundedRect(origin, w, h, radius: 3)
        case .round:
            return roundedRect(origin, w, h, radius: 10)
        case .stadium:
            return roundedRect(origin, w, h, radius: h * 0.5)
        case .fork:
            return roundedRect(origin, w, h, radius: 2)
        case .circle, .doubleCircle, .smallCircle, .filledCircle, .framedCircle, .crossedCircle:
            return ellipse(center: center, rx: w * 0.5, ry: h * 0.5)
        case .cylinder, .linedCylinder:
            return cylinderBody(origin, w, h, ry: ShapeRenderer.rim(w))
        case .hCylinder:
            return horizontalCylinderBody(origin, w, h, rx: 8)
        case .delay, .curvedTrapezoid:
            return delay(origin, w, h, curved: shape == .curvedTrapezoid)
        case .bowRect:
            return bowRect(origin, w, h)
        case .diamond, .triangle, .flippedTriangle:
            return polygon(if: true)
        case .hexagon:
            return polygon(if: w > h * 0.5)
        case .asymmetric:
            return polygon(if: w > h / 3)
        case .leanRight, .leanLeft:
            return polygon(if: w > h * 0.3)
        case .trapBottom, .trapTop:
            return polygon(if: w > 2 * (h * 0.3))
        case .card:
            return polygon(if: w > 12 && h > 12)
        case .note:
            return polygon(if: w > 10 && h > 10)
        case .notchedPentagon:
            return polygon(if: w > 24 && h > 12)
        case .slopedRect:
            return polygon(if: h > 12)
        case .stackedRect:
            let inset = 2 * ShapeRenderer.stack
            guard w > inset, h > inset else { return nil }
            return roundedRect(Vec2(origin.x, origin.y + inset), w - inset, h - inset)
        case .bolt:
            let glyphOrigin = Vec2(center.x - ShapeRenderer.glyph * 0.5, origin.y)
            return Self(origin: glyphOrigin, spec: .polygon(ShapeRenderer.bolt(origin: .zero)))
        case .bang, .cloud, .hourglass, .braceLeft, .braceRight, .braces, .document, .linedDocument,
             .documents, .taggedDocument, .flag, .text:
            return nil
        }
    }
}
#endif
