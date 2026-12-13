import Foundation
#if os(Android)
import Android
#endif
import RuneMotion

enum CaptureViewerTheme {
    static let ui = Tok.theme(dark: true)
    static let jump = oklch(0.68, 0.20, 25)
    static let moved = oklch(0.84, 0.15, 85)
    static let appeared = oklch(0.76, 0.15, 150)
    static let disappeared = oklch(0.70, 0.16, 15)
    static let selected = oklch(0.74, 0.16, 245)
    static let perf = oklch(0.74, 0.17, 310)
    static let idle = oklch(0.55, 0.03, 255)
    static let well = oklch(0.145, 0.004, 265)

    static func color(_ delta: CaptureAnalysis.ElementDelta) -> Color {
        if delta.jump { return jump }
        switch delta.kind {
        case .appeared: return appeared
        case .disappeared: return disappeared
        default: return moved
        }
    }
}

/// Emit just one canvas operation for all of the bars or outlines. Clipping
/// here also keeps coordinates from untrusted files inside the raster surface.
private struct CaptureRects {
    let size: Vec2
    private var points: [Vec2] = []
    private var colors: [Color] = []

    init(_ size: Vec2) { self.size = size }

    mutating func fill(_ rect: SIMD4<Float>, color: Color) {
        guard rect.x.isFinite, rect.y.isFinite, rect.z.isFinite, rect.w.isFinite else { return }
        let x0 = max(0, rect.x), y0 = max(0, rect.y)
        let x1 = min(size.x, rect.x + rect.z), y1 = min(size.y, rect.y + rect.w)
        guard x0 < x1 && y0 < y1 else { return }
        let a = Vec2(x0, y0), b = Vec2(x1, y0), c = Vec2(x1, y1), d = Vec2(x0, y1)
        points.append(contentsOf: [a, b, c, c, d, a])
        colors.append(color)
        colors.append(color)
    }

    mutating func outline(_ rect: SIMD4<Float>, color: Color, width: Float = 1) {
        let w = max(width, rect.z), h = max(width, rect.w)
        fill(SIMD4(rect.x, rect.y, w, width), color: color)
        if h > width { fill(SIMD4(rect.x, rect.y + h - width, w, width), color: color) }
        guard h > 2 * width else { return }
        fill(SIMD4(rect.x, rect.y + width, width, h - 2 * width), color: color)
        if w > width { fill(SIMD4(rect.x + w - width, rect.y + width, width, h - 2 * width), color: color) }
    }

    var shape: Shape { Shape().triangles(points, colors: colors) }
}

extension CaptureViewer.Loaded {
    static var maxStageBoxes: Int { 512 }

    func stageShape(_ size: Vec2) -> Shape {
        typealias T = CaptureViewerTheme
        let projection = CaptureAnalysis.StageTransform.fit(
            viewport: analysis.viewportPt, stage: SIMD2(size.x, size.y), pad: CaptureViewer.stagePadPt
        )
        var image = CaptureRects(size)
        image.fill(projection.viewportStageRect, color: T.well)
        image.outline(projection.viewportStageRect, color: T.ui.text.alpha(0.22))
        func map(_ box: Runecap.Quantized) -> SIMD4<Float> { projection.viewportToStage(box.rectPt) }

        let freeze = analysis.isRewindDisabled
        if showUnchanged || freeze {
            let changed = Set(cachedDeltas.map(\.id))
            var drawn = 0
            for box in cachedElements where !changed.contains(box.id) && box.id != selectedElement {
                image.outline(map(box.shot), color: T.ui.text.alpha(freeze ? 0.36 : 0.13))
                drawn += 1
                if drawn == Self.maxStageBoxes { break }
            }
        }
        if showTrails, let id = selectedElement ?? cachedDeltas.first(where: \.jump)?.id {
            for sample in analysis.elementTrail(id: id, centerFrame: frame, halfWindow: 45) where sample.localFrame != frame {
                let level = 1 - Float(abs(sample.localFrame - frame)) / 46
                let accent = sample.jump ? T.jump : T.selected
                image.outline(map(sample.shot), color: accent.alpha(0.05 + 0.26 * level), width: 0.8)
            }
        }
        var selected: CaptureAnalysis.ElementDelta?
        for delta in cachedDeltas.prefix(Self.maxStageBoxes) {
            if delta.id == selectedElement { selected = delta }
            else { draw(delta: delta, transform: projection, into: &image) }
        }
        if let id = selectedElement {
            if let delta = selected ?? cachedDeltas.first(where: { $0.id == id }) {
                draw(delta: delta, transform: projection, into: &image)
            }
            if let box = cachedElements.first(where: { $0.id == id }) {
                image.outline(map(box.shot), color: T.selected, width: 2)
            }
        }
        return image.shape
    }

    private func draw(
        delta: CaptureAnalysis.ElementDelta, transform: CaptureAnalysis.StageTransform, into image: inout CaptureRects
    ) {
        let accent = CaptureViewerTheme.color(delta)
        if let before = delta.before {
            let rect = transform.viewportToStage(before.rectPt)
            image.outline(rect, color: accent.alpha(delta.after == nil ? 0.94 : 0.36), width: 1)
        }
        if let after = delta.after {
            let rect = transform.viewportToStage(after.rectPt)
            image.fill(rect, color: accent.alpha(delta.jump ? 0.16 : 0.07))
            image.outline(rect, color: accent, width: delta.jump ? 2 : 1)
        }
    }

    func timelineShape(_ size: Vec2) -> Shape {
        typealias T = CaptureViewerTheme
        let count = analysis.retainedFrameCount
        guard count > 0, size.x.isFinite, size.x > 0, size.y.isFinite, size.y > 0 else { return Shape() }
        let bins = max(1, Int(min(Float(count), size.x / 3)))
        let pitch = size.x / Float(bins)
        let threshold = max(25, (analysis.summary.medianIntervalMS ?? 0) * 2.5)
        var image = CaptureRects(size)
        for ms: Float in [16.67, 8.33] {
            let y = 26 - 24 * ms / 50
            image.fill(SIMD4(0, y, size.x, 0.5), color: T.ui.text.alpha(ms > 10 ? 0.16 : 0.10))
        }
        image.fill(SIMD4(0, 29.5, size.x, 0.5), color: T.ui.text.alpha(0.08))
        let fullMovement = log1p(Float(40))
        for bin in 0..<bins {
            let start = bin * count / bins, end = (bin + 1) * count / bins
            var interval: Float = 0, activity: Float = 0
            var idle = false, jump = false
            for frame in start..<end {
                if let ms = analysis.frameIntervalMS(frame) {
                    if ms >= Runecap.idleGapThresholdMS { idle = true }
                    else { interval = max(interval, ms) }
                }
                activity = max(activity, analysis.frameActivity(frame))
                jump = jump || analysis.frameHasJump(frame)
            }
            let x = Float(bin) * pitch, width = max(1, pitch - 1)
            if interval > 0 || idle {
                let spike = interval > threshold
                let level = interval > 0 ? min(1, max(spike ? 0.18 : 0.1, interval / 50)) : 0.95
                let h = 2 + 24 * level
                let accent = spike ? T.jump : interval > 0 ? T.selected.alpha(0.65) : T.idle.alpha(0.55)
                image.fill(SIMD4(x, 27 - h, width, h), color: accent)
            }
            if activity > 0 || jump {
                let level = min(1, max(0.1, log1p(activity) / fullMovement))
                let h = 2 + 22 * level
                let accent = jump ? T.jump : T.moved.alpha(0.35 + 0.65 * level)
                image.fill(SIMD4(x, 57 - h, width, h), color: accent)
            }
        }
        func pin(_ local: Int, _ width: Float) -> Float {
            let center = (Float(local) + 0.5) * size.x / Float(count)
            return max(0, min(size.x - width, center - width * 0.5))
        }
        for observation in analysis.runecap.perfObservations {
            if let local = analysis.localFrameIndex(UInt64(observation.frameIndex)) {
                image.fill(SIMD4(pin(local, 3), 27, 3, 5), color: T.perf)
            }
        }
        if let first = analysis.initialFocus.target?.retainedFrame {
            image.fill(SIMD4(pin(first, 2), 0, 2, size.y), color: T.jump.alpha(0.8))
        }
        image.fill(SIMD4(pin(frame, 2), 0, 2, size.y), color: T.ui.text)
        return image.shape
    }
}
