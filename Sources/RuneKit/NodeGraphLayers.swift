#if !RuneKitCoreOnly || RuneKitNodeGraph
import Foundation
import Rune

extension PortTone {
    func color(in kit: Kit) -> Color {
        switch self {
        case .neutral: kit.c.iconMuted
        case .accent: kit.c.iconAccent
        case .success: kit.c.success.icon
        case .warning: kit.c.warning.icon
        case .danger: kit.c.danger.icon
        case .info: kit.c.info.icon
        }
    }
}

/// Share only the resolved colors and grid settings with event handlers. The
/// display layers keep their identities as the application rebuilds the view.
final class NodeGraphAppearance: @unchecked Sendable {
    struct Style: Sendable {
        let grid: GridStyle
        let overscan: Float
        let gridColor: Color
        let edge: Color
        let hover: Color
        let selected: Color
        let accent: Color
        let success: Color
        let warning: Color
        let danger: Color
        let info: Color
        let marquee: Color

        init(_ kit: Kit, grid: GridStyle, overscan: Float) {
            self.grid = grid
            self.overscan = max(0, overscan)
            gridColor = kit.alpha(kit.c.borderMuted, 0.75)
            edge = kit.c.borderStrong
            hover = kit.c.textMuted
            selected = kit.c.borderFocus
            accent = kit.c.iconAccent
            success = kit.c.success.icon
            warning = kit.c.warning.icon
            danger = kit.c.danger.icon
            info = kit.c.info.icon
            marquee = kit.alpha(kit.c.borderFocus, 0.14)
        }

        func wire(_ tone: PortTone) -> Color {
            switch tone {
            case .neutral: edge
            case .accent: accent
            case .success: success
            case .warning: warning
            case .danger: danger
            case .info: info
            }
        }
    }

    private let lock = NSLock()
    private var current = Style(.neutral(dark: true), grid: .standard, overscan: 120)
    func set(_ style: Style) { lock.withLock { current = style } }
    func get() -> Style { lock.withLock { current } }
}

private extension Shape {
    mutating func appendGraphStroke(_ path: Path, width: Float, color: Color) {
        for subpath in path.subpaths where subpath.points.count >= 2 {
            appendOp(.stroke(points: subpath.points, closed: subpath.closed, width: width, cap: .round, color: color))
        }
    }

    mutating func appendGraphCircle(center: Vec2, radius: Float, color: Color) {
        let rect = [center.x - radius, center.y - radius, radius * 2, radius * 2]
        appendOp(.rect(rect: rect, radii: [radius, radius, radius, radius], color: color))
    }
}

private func graphGrid(
    _ buffer: Shape, grid: GridStyle, viewport: Vec2, scale: Float, origin: Vec2, color: Color
) -> Shape {
    let spacing: Float, minimum: Float
    switch grid {
    case .none: return buffer
    case .dots(let value): spacing = value; minimum = 10
    case .lines(let value): spacing = value; minimum = 12
    }
    let w = viewport.x, h = viewport.y
    guard w > 0, h > 0, w.isFinite, h.isFinite, scale > 0, scale.isFinite, spacing > 0, spacing.isFinite,
          origin.x.isFinite, origin.y.isFinite else { return buffer }
    var step = spacing * scale
    for _ in 0..<8 {
        if step >= minimum { break }
        step *= 2
    }
    guard step > 0 && step.isFinite else { return buffer }
    func start(_ value: Float) -> Float {
        let remainder = value.truncatingRemainder(dividingBy: step)
        return remainder < 0 ? remainder + step : remainder
    }
    let x0 = start(origin.x), y0 = start(origin.y)
    func count(_ extent: Float) -> Int {
        // Clamp before conversion, including tiny steps and absurd viewports.
        Int(min(12_000, max(0, (extent / step).rounded(.up)))) + 1
    }
    let columns = count(w - x0), rows = count(h - y0)
    var shape = buffer
    if case .dots = grid {
        guard rows * columns <= 12_000 else { return shape }
        let diameter = min(2.5, max(1.25, 1.5 * scale.squareRoot()))
        let radius = diameter * 0.5
        let radii = [radius, radius, radius, radius]
        for row in 0..<rows {
            let y = y0 + Float(row) * step
            if y > h + diameter { break }
            for column in 0..<columns {
                let x = x0 + Float(column) * step
                if x > w + diameter { break }
                let rect = [x - radius, y - radius, diameter, diameter]
                shape.appendOp(.rect(rect: rect, radii: radii, color: color))
            }
        }
    } else {
        for i in 0..<min(512, columns) {
            let x = x0 + Float(i) * step
            if x > w + 1 { break }
            shape.appendOp(.stroke(points: [Vec2(x, 0), Vec2(x, h)], closed: false, width: 1, cap: .butt, color: color))
        }
        for i in 0..<min(512, rows) {
            let y = y0 + Float(i) * step
            if y > h + 1 { break }
            shape.appendOp(.stroke(points: [Vec2(0, y), Vec2(w, y)], closed: false, width: 1, cap: .butt, color: color))
        }
    }
    return shape
}

extension NodeGraphState {
    func prepareBuild(_ kit: Kit, grid: GridStyle, overscan: Float) {
        appearance.set(.init(kit, grid: grid, overscan: overscan))
        syncLiveShapes()
    }

    /// Refresh the grid, wires and preview in the measured viewport. This is
    /// also useful after an application directly edits the camera.
    public func syncLiveShapes() {
        let geom = camera.geom
        let (scale, pan) = geom.resolve(camera.view)
        let origin = geom.worldToScreen(scale: scale, pan: pan, at: .zero)
        let style = appearance.get()
        gridShape.update {
            graphGrid($0, grid: style.grid, viewport: geom.viewport, scale: scale, origin: origin, color: style.gridColor)
        }
        syncEdgesShape()
        syncOverlayShape()
    }

    func syncEdgesShape() {
        if edges.isEmpty {
            if !edgesShape.get().isEmpty { edgesShape.set(Shape()) }
            return
        }
        let geom = camera.geom
        let (scale, pan) = geom.resolve(camera.view)
        let theme = appearance.get()
        let visible = visibleWorldRect(geom.viewport, overscan: theme.overscan)
        let base = min(4, max(1.25, 1.75 * scale))
        edgesShape.update { buffer in
            var shape = buffer
            // Preserve input order within a pass and paint selected wires last.
            for pass in 0..<3 {
                for edge in edges {
                    let bucket = selectedEdges.contains(edge.id) ? 2 : hoveredEdge == edge.id ? 1 : 0
                    guard bucket == pass, let a = resolvePort(edge.from), let b = resolvePort(edge.to) else { continue }
                    let bounds = edgeBounds(edge.style, a.point, a.side, b.point, b.side, pad: 24)
                    guard rectsIntersect(bounds, visible) else { continue }
                    let path = projectedEdgePath(edge.style, a.point, a.side, b.point, b.side) {
                        geom.worldToScreen(scale: scale, pan: pan, at: $0)
                    }
                    let color: Color, width: Float
                    switch pass {
                    case 2:
                        color = theme.selected
                        width = base + 1
                        shape.appendGraphStroke(path, width: width + 3, color: color.alpha(0.22))
                    case 1:
                        color = theme.hover
                        width = base + 0.6
                    default:
                        color = edge.color ?? theme.wire(edge.tone)
                        width = base
                    }
                    shape.appendGraphStroke(path, width: width, color: color)
                }
            }
            return shape
        }
    }

    func syncOverlayShape() {
        let geom = camera.geom
        let (scale, pan) = geom.resolve(camera.view)
        let theme = appearance.get()
        func project(_ point: Vec2) -> Vec2 { geom.worldToScreen(scale: scale, pan: pan, at: point) }
        overlayShape.update { buffer in
            var shape = buffer
            switch phase {
            case .connecting(let from, let cursor, let target, let valid):
                guard let a = resolvePort(from) else { return shape }
                let snapped = target.flatMap(resolvePort)
                let to = snapped?.point ?? cursor
                let side = snapped?.side ?? a.side.opposite
                let color = snapped == nil ? theme.accent : valid ? theme.success : theme.danger
                let width = min(4, max(1.5, 2 * scale))
                let path = projectedEdgePath(.bezier, a.point, a.side, to, side, project: project)
                shape.appendGraphStroke(path, width: width + 3, color: color.alpha(0.22))
                shape.appendGraphStroke(path, width: width, color: color)
                let worldRadius = NodeGraphDefaults.portRadius + (snapped == nil ? 1 : 3.5)
                let radius = min(12, max(4, worldRadius * scale))
                let end = project(to)
                shape.appendGraphCircle(center: end, radius: radius, color: color.alpha(0.35))
                shape.appendGraphCircle(center: end, radius: max(2, radius * 0.55), color: color)
            case .marquee(let start, let end, _):
                let rect = normalizeRect(project(start), project(end))
                let x = rect[0], y = rect[1], w = rect[2], h = rect[3]
                if w < 0.5 && h < 0.5 { return shape }
                shape.appendOp(.rect(rect: rect, radii: [3, 3, 3, 3], color: theme.marquee))
                let points = [Vec2(x, y), Vec2(x + w, y), Vec2(x + w, y + h), Vec2(x, y + h)]
                shape.appendOp(.stroke(points: points, closed: true, width: 1.25, cap: .butt, color: theme.selected))
            default: break
            }
            return shape
        }
    }
}
#endif
