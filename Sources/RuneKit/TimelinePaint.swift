#if !RuneKitCoreOnly || RuneKitTimeline
import Foundation
import Rune

/// Bounded drawing sources, shared by the built view and its input callbacks.
/// The model can be assembled off-screen without redrawing every added clip.
final class TimelineSurfaces: @unchecked Sendable, Equatable {
    let ruler = LiveShape()
    let lanes = LiveShape()
    let overlay = LiveShape()
    let readout = LiveText("")
    let playhead = LiveText(formatTimecode(0))

    struct Metrics {
        var viewport = Vec2(800, 320)
        var rulerHeight = TimelineDefaults.rulerHeight
        var kit = Kit.neutral(dark: true)
    }

    private let lock = NSLock()
    private var metrics = Metrics()
    private var active = false

    static func == (lhs: TimelineSurfaces, rhs: TimelineSurfaces) -> Bool { lhs === rhs || lhs.size == rhs.size }
    var size: Vec2 { lock.withLock { metrics.viewport } }
    var current: Metrics? { lock.withLock { active ? metrics : nil } }

    func prepare(_ size: Vec2, kit: Kit? = nil, rulerHeight: Float? = nil) {
        lock.withLock {
            metrics.viewport = Vec2(size.x.isFinite ? max(1, size.x) : 1, size.y.isFinite ? max(1, size.y) : 1)
            if let rulerHeight, rulerHeight.isFinite && rulerHeight > 0 { metrics.rulerHeight = rulerHeight }
            if let kit { metrics.kit = kit }
        }
    }

    func activate() -> Metrics {
        lock.withLock {
            active = true
            return metrics
        }
    }
}

extension TimelineState {
    public var rulerShape: LiveShape { activateShapes(); return surfaces.ruler }
    public var lanesShape: LiveShape { activateShapes(); return surfaces.lanes }
    public var overlayShape: LiveShape { activateShapes(); return surfaces.overlay }
    public var readoutText: LiveText { surfaces.readout }
    public var playheadText: LiveText { surfaces.playhead }

    private func activateShapes() {
        if surfaces.current == nil { syncLiveShapes() }
    }

    func syncIfMounted() {
        if surfaces.current != nil { syncLiveShapes() }
    }

    /// Regenerate all three surfaces in place, keeping existing handles valid.
    public func syncLiveShapes() {
        let metrics = surfaces.activate()
        let ticks = visibleRulerTicks()
        surfaces.ruler.update { paintRuler($0, metrics, ticks) }
        surfaces.lanes.update { paintLanes($0, metrics, ticks) }
        surfaces.overlay.update { paintOverlay($0, metrics) }
    }

    func syncRulerShape() {
        guard let metrics = surfaces.current else { return }
        surfaces.ruler.update { paintRuler($0, metrics, visibleRulerTicks()) }
    }

    func syncLanesShape() {
        guard let metrics = surfaces.current else { return }
        surfaces.lanes.update { paintLanes($0, metrics, visibleRulerTicks()) }
    }

    func syncOverlayShape() {
        guard let metrics = surfaces.current else { return }
        surfaces.overlay.update { paintOverlay($0, metrics) }
    }

    private func markerInk(_ tone: ClipTone, _ kit: Kit) -> Color {
        switch tone {
        case .neutral: kit.c.textMuted
        case .accent: kit.c.borderFocus
        case .success: kit.alpha(kit.c.success.icon, 0.32).alpha(0.95)
        case .warning: kit.c.warning.icon
        case .danger: kit.c.danger.icon
        case .info: kit.c.info.icon
        }
    }

    private func paintRuler(
        _ spare: Shape, _ metrics: TimelineSurfaces.Metrics, _ ticks: [RulerTick]
    ) -> Shape {
        let w = metrics.viewport.x, h = metrics.rulerHeight, kit = metrics.kit
        var shape = spare.viewBox(w, h)
            .rect([0, 0, w, h], color: kit.c.layer01)
            .rect([0, max(0, h - 1), w, 1], color: kit.c.borderMuted)
        for tick in ticks {
            let x = tick.x.rounded()
            guard x >= -1 && x <= w + 1 else { continue }
            let y = floor(h * (tick.major ? 0.35 : 0.68))
            shape = shape.line(Vec2(x, y), Vec2(x, h), width: 1, cap: .butt,
                               color: tick.major ? kit.c.textMuted : kit.c.borderStrong)
        }
        let frames = visibleFrameRange(overscanPx: 12)
        for marker in markers where frames.contains(marker.frame) {
            let x = frameToX(Double(marker.frame)), y = max(2, h - 9)
            shape = shape.fill([Vec2(x - 4, y), Vec2(x + 4, y), Vec2(x, h - 1)], color: markerInk(marker.tone, kit))
        }
        let x = frameToX(Double(playhead))
        if x >= -8 && x <= w + 8 {
            shape = shape.fill([Vec2(x - 5.5, 2), Vec2(x + 5.5, 2), Vec2(x + 5.5, 9),
                                Vec2(x, 16), Vec2(x - 5.5, 9)], color: kit.c.danger.icon)
        }
        return shape
    }

    private func paintLanes(
        _ spare: Shape, _ metrics: TimelineSurfaces.Metrics, _ ticks: [RulerTick]
    ) -> Shape {
        let size = metrics.viewport, kit = metrics.kit
        var shape = spare.viewBox(size.x, size.y)
        var bands: [String: (y: Float, height: Float)] = [:]
        for (index, track, y) in visibleBands {
            bands[track.id] = (y, track.height)
            let color = index.isMultiple(of: 2) ? kit.c.bgBase : kit.c.layer01
            let bounds: [Float] = [0, y, size.x, track.height]
            shape = shape.rect(bounds, color: color)
            if track.locked { shape = shape.rect(bounds, color: kit.alpha(kit.c.bgDeep, 0.45)) }
            shape = shape.rect([0, y + track.height - 1, size.x, 1], color: kit.c.borderMuted)
        }
        let major = kit.alpha(kit.c.borderStrong, 0.55), minor = kit.alpha(kit.c.borderMuted, 0.45)
        for tick in ticks {
            let x = tick.x.rounded()
            guard x >= -1 && x <= size.x + 1 else { continue }
            shape = shape.line(Vec2(x, 0), Vec2(x, size.y), width: 1, cap: .butt, color: tick.major ? major : minor)
        }

        let frames = visibleFrameRange(overscanPx: 8)
        let overrides = Dictionary(uniqueKeysWithValues: (activePreview?.allDiffs ?? []).map { ($0.clipID, $0) })
        let rejected = activePreview?.isValid == false
        for clip in clips {
            let diff = overrides[clip.id]
            if diff != nil, clip.end >= frames.lowerBound, clip.start <= frames.upperBound,
               let original = bands[clip.trackID] {
                let x = max(-2, frameToX(Double(clip.start)))
                let end = min(size.x + 2, frameToX(Double(clip.end)))
                let pad = min(4, original.height * 0.15)
                let box = [x, original.y + pad, max(2, end - x), max(4, original.height - pad * 2)]
                shape = shape.roundedRect(box, radius: 4, color: kit.alpha(kit.c.textMuted, 0.16))
            }
            let start = diff?.after.start ?? clip.start
            let end = start.timelineAdding(max(0, diff?.after.duration ?? clip.duration))
            guard end >= frames.lowerBound, start <= frames.upperBound,
                  let band = bands[diff?.after.trackID ?? clip.trackID] else { continue }
            let rawStart = frameToX(Double(start)), rawEnd = frameToX(Double(end))
            let x = max(-2, rawStart), pad = min(4, band.height * 0.15)
            let width = max(2, min(size.x + 2, rawEnd) - x)
            let y = band.y + pad, height = max(4, band.height - 2 * pad)
            let radius = min(4, width * 0.25, height * 0.25)

            let invalid = diff != nil && rejected
            let selected = selectedClips.contains(clip.id)
            let ripple = diff?.isRipple == true
            let border: Color
            if invalid { border = kit.c.danger.icon }
            else if ripple { border = kit.c.info.icon }
            else if selected { border = kit.c.borderFocus }
            else if hoveredClip == clip.id { border = kit.c.borderStrong }
            else { border = kit.c.borderBase }

            let inset: Float = selected || invalid || ripple ? 1.5 : 1
            shape = shape.roundedRect([x, y, width, height], radius: radius, color: border)
            if min(width, height) > inset * 2 {
                let fill: Color
                if invalid { fill = kit.alpha(kit.c.danger.icon, 0.38) }
                else if let custom = clip.color { fill = custom }
                else if clip.tone == .neutral { fill = kit.c.layer03 }
                else if clip.tone == .accent { fill = kit.alpha(kit.c.iconAccent, 0.32) }
                else { fill = kit.alpha(clip.tone.color(kit), 0.32) }
                let inner = [x + inset, y + inset, width - 2 * inset, height - 2 * inset]
                shape = shape.roundedRect(inner, radius: max(0, radius - inset), color: fill)
            }
            guard rawEnd - rawStart >= 14 else { continue }
            let handle = max(4, height - 10), top = y + (height - handle) / 2
            let color = kit.alpha(kit.c.textBase, 0.55)
            if rawStart >= -2, rawStart <= size.x {
                shape = shape.roundedRect([rawStart + 3, top, 2, handle], radius: 1, color: color)
            }
            if rawEnd >= 0, rawEnd <= size.x + 2 {
                shape = shape.roundedRect([rawEnd - 5, top, 2, handle], radius: 1, color: color)
            }
        }
        return shape
    }

    private func paintOverlay(_ spare: Shape, _ metrics: TimelineSurfaces.Metrics) -> Shape {
        let size = metrics.viewport, kit = metrics.kit
        var shape = spare.viewBox(size.x, size.y)
        let frames = visibleFrameRange(overscanPx: 4)
        for marker in markers where frames.contains(marker.frame) {
            let x = frameToX(Double(marker.frame)).rounded()
            shape = shape.line(Vec2(x, 0), Vec2(x, size.y), width: 1, cap: .butt,
                               color: markerInk(marker.tone, kit).alpha(0.35))
        }
        if let snap = activePreview?.snap {
            let x = frameToX(Double(snap.frame)).rounded()
            if x >= -2, x <= size.x + 2 {
                shape = shape.line(Vec2(x, 0), Vec2(x, size.y), width: 1.5, cap: .butt, color: kit.c.warning.icon)
            }
        }
        let x = frameToX(Double(playhead)).rounded()
        if x >= -2, x <= size.x + 2 {
            shape = shape.line(Vec2(x, 0), Vec2(x, size.y), width: 1.5, cap: .butt, color: kit.c.danger.icon)
        }
        return shape
    }
}
#endif
