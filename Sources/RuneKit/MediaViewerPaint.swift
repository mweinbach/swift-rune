#if !RuneKitCoreOnly || RuneKitMediaViewer
import Foundation
import Rune

struct ViewerTheme: Sendable {
    let stageBorder: Color
    let wipeLine: Color
    let wipeShadow: Color
    let handleBackground: Color
    let handleBorder: Color
    let eraserFill: Color
    let defaultStroke: Color

    init(_ k: Kit) {
        stageBorder = k.c.borderBase
        wipeLine = k.c.textStrong
        wipeShadow = k.alpha(k.c.bgDeep, 0.72)
        handleBackground = k.c.layer02
        handleBorder = k.c.borderStrong
        eraserFill = k.alpha(k.c.danger.icon, 0.16)
        defaultStroke = k.c.danger.icon
    }
}

/// The view and the gesture handlers retain the same drawing sources. Viewport
/// and theme are captured together so a drawing sample uses one build's metrics.
final class ViewerSurfaces: @unchecked Sendable {
    let primary = LiveShape()
    let secondary = LiveShape()
    let shared = LiveShape()
    let chrome = LiveShape()

    private let lock = NSLock()
    private var size = Vec2(960, 540)
    private var colors = ViewerTheme(.neutral(dark: true))

    var metrics: (viewport: Vec2, theme: ViewerTheme) {
        lock.withLock { (size, colors) }
    }

    func prepare(_ viewport: Vec2, theme: ViewerTheme? = nil) {
        lock.withLock {
            size = Vec2(viewport.x.isFinite ? max(1, viewport.x) : 1,
                        viewport.y.isFinite ? max(1, viewport.y) : 1)
            if let theme { colors = theme }
        }
    }
}

struct ViewerEraserPreview: Sendable, Equatable {
    let slot: MediaSlot
    let point: NormPoint
}

extension MediaViewerState {
    func prepareBuild(_ kit: Kit, viewport: Vec2) {
        surfaces.prepare(viewport, theme: ViewerTheme(kit))
        syncLiveShapes()
    }

    /// Refresh the drawing surfaces without rebuilding the supplied media.
    /// A wipe has two clipped per-slot overlays and one continuous shared overlay.
    public func syncLiveShapes() {
        let (size, theme) = surfaces.metrics
        let view = computeViewerLayout(viewport: size, aspect: aspect, mode: mode, camera: camera,
                                       wipePosition: wipePosition, wipeOrientation: wipeOrientation, twoUpGap: twoUpGap)
        let visible = visibleAnnotationsForFrame(annotations, currentFrame: playhead, config: ghostConfig)
        func paint(
            _ surface: LiveShape, _ slot: MediaSlot, _ stage: MediaRect,
            strokes: [(AnnotationStroke, GhostVisibility)]
        ) {
            surface.update { spare in
                var shape = spare
                shape.clear()
                guard !stage.isEmpty else { return shape }
                let rect = MediaRect(0, 0, stage.width, stage.height)
                let pixelHeight = stage.height * camera.zoom
                func matches(_ authored: MediaSlot) -> Bool {
                    mode == .splitWipe ? slot == authored : slotMatches(authored, slot)
                }
                func draw(_ stroke: AnnotationStroke, _ visibility: GhostVisibility?) {
                    guard matches(stroke.slot) else { return }
                    let alpha = stroke.color.a * stroke.opacity * (visibility?.opacityScale ?? 1)
                    guard alpha > 0.002 else { return }
                    let ink = (visibility?.tint ?? stroke.color).alpha(min(1, alpha))
                    let width = max(1, stroke.strokeWidth * pixelHeight)
                    paintStroke(stroke.kind, in: &shape, rect: rect, width: width, ink: ink)
                }
                for (stroke, visibility) in strokes { draw(stroke, visibility) }
                if let activeStroke { draw(activeStroke, nil) }
                if let eraserPreview, mode != .splitWipe || slot == .shared,
                   slotMatches(eraserPreview.slot, slot) {
                    let point = camera.mediaToScreen(eraserPreview.point.xy, stage: rect)
                    let radius = max(3, eraserRadius * pixelHeight)
                    let ring = (0..<24).map { i -> Vec2 in
                        let angle = (Float(i) / 24) * (2 * Float.pi)
                        return Vec2(point.x + radius * cosf(angle), point.y + radius * sinf(angle))
                    }
                    shape = shape.fill(ring, color: theme.eraserFill)
                        .strokeWith(ring, closed: true, width: 1.25, cap: .round, color: theme.wipeLine)
                }
                return shape
            }
        }
        paint(surfaces.primary, .primary, view.primary.stage, strokes: visible)
        if let secondary = view.secondary {
            let other = mode == .twoUp && secondaryFrame != playhead
                ? visibleAnnotationsForFrame(annotations, currentFrame: secondaryFrame, config: ghostConfig) : visible
            paint(surfaces.secondary, .secondary, secondary.stage, strokes: other)
        } else {
            surfaces.secondary.set(Shape())
        }
        if mode == .splitWipe {
            paint(surfaces.shared, .shared, view.primary.stage, strokes: visible)
        } else {
            surfaces.shared.set(Shape())
        }
        surfaces.chrome.update { paintChrome($0, view: view, theme: theme) }
    }

    private func paintStroke(
        _ kind: AnnotationKind, in shape: inout Shape, rect: MediaRect, width: Float, ink: Color
    ) {
        func project(_ point: Vec2) -> Vec2 { camera.mediaToScreen(point, stage: rect) }
        switch kind {
        case .freehand(let points):
            guard let first = points.first else { return }
            let scaled = max(1, width * (0.35 + 0.65 * first.pressure))
            if points.count == 1 {
                let p = project(first.xy)
                shape = shape.line(p, Vec2(p.x + 0.1, p.y), width: scaled, cap: .round, color: ink)
            } else if points.allSatisfy({ abs($0.pressure - first.pressure) < 0.03 }) {
                shape = shape.stroke(points.map { project($0.xy) }, width: scaled, color: ink)
            } else {
                for (a, b) in zip(points, points.dropFirst()) {
                    let pressure = 0.5 * (a.pressure + b.pressure)
                    let w = max(1, width * (0.35 + 0.65 * pressure))
                    shape = shape.line(project(a.xy), project(b.xy), width: w, cap: .round, color: ink)
                }
            }
        case .line(let start, let end), .arrow(let start, let end):
            let a = project(start.xy), b = project(end.xy)
            shape = shape.line(a, b, width: width, cap: .round, color: ink)
            guard case .arrow = kind else { return }
            let dx = b.x - a.x, dy = b.y - a.y
            let length = hypotf(dx, dy)
            guard length > 1 else { return }
            let ux = dx / length, uy = dy / length
            let head = min(max(width * 3.8, 8), length * 0.45)
            let wing = head * 0.48
            let x = b.x - ux * head, y = b.y - uy * head
            let left = Vec2(x - uy * wing, y + ux * wing)
            let right = Vec2(x + uy * wing, y - ux * wing)
            shape = shape.strokeWith([left, b, right], closed: false, width: width, cap: .round, color: ink)
        case .rect, .ellipse:
            let path = kind.contour(ellipseSegments: 32).dropLast().map(project)
            shape = shape.strokeWith(path, closed: true, width: width, cap: .round, color: ink)
        }
    }

    private func paintChrome(_ spare: Shape, view: ViewerLayout, theme: ViewerTheme) -> Shape {
        var shape = spare
        shape.clear()
        func outline(_ rect: MediaRect) {
            guard !rect.isEmpty else { return }
            let path = [Vec2(rect.x, rect.y), Vec2(rect.right, rect.y),
                        Vec2(rect.right, rect.bottom), Vec2(rect.x, rect.bottom)]
            shape = shape.strokeWith(path, closed: true, width: 1, cap: .butt, color: theme.stageBorder)
        }
        outline(view.primary.stage)
        if mode == .twoUp, let secondary = view.secondary { outline(secondary.stage) }
        guard let divider = view.wipeDivider, let handle = view.wipeHandle else { return shape }
        let dragging = interaction.isDraggingWipe
        let width: Float = dragging ? 2.5 : 1.5
        shape = shape.line(divider.start, divider.end, width: width + 2, cap: .butt, color: theme.wipeShadow)
            .line(divider.start, divider.end, width: width, cap: .butt, color: theme.wipeLine)
        let radius: Float = dragging || wipeHovered ? 13 : 11
        let x = handle.x - radius, y = handle.y - radius, diameter = 2 * radius
        shape = shape.roundedRect([x, y, diameter, diameter], radius: radius, color: theme.handleBorder)
            .roundedRect([x + 1.5, y + 1.5, diameter - 3, diameter - 3],
                         radius: radius - 1.5, color: theme.handleBackground)
        for sign: Float in [-1, 1] {
            func point(_ along: Float, _ across: Float) -> Vec2 {
                wipeOrientation == .vertical
                    ? Vec2(handle.x + along * sign, handle.y + across)
                    : Vec2(handle.x + across, handle.y + along * sign)
            }
            let arrow = [point(2.5, -3.5), point(5.5, 0), point(2.5, 3.5)]
            shape = shape.strokeWith(arrow, closed: false, width: 1.5, cap: .round, color: theme.wipeLine)
        }
        return shape
    }
}
#endif
