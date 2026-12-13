#if os(macOS)
import AppKit
import QuartzCore
import RuneMotion

/// Topmost animated dots may run at the compositor's cadence while Rune sleeps.
/// Keep the clipped body keyed by the owning node, so scrolling or moving a
/// window changes placement without restarting the keyframe phase.
@MainActor
final class DotCycleLayers {
    private static let animationKey = "rune.dot_cycle"
    private static let driftTolerance = 0.1

    @MainActor
    private final class Slot {
        let clip = CALayer()
        let body = CALayer()
        var dots: [CALayer] = []
        var applied: HostDotCycleDraw?

        init() {
            clip.masksToBounds = true
            clip.addSublayer(body)
        }
    }

    private var host: CALayer?
    private var slots: [NodeId: Slot] = [:]
    private var applied: [HostDotCycleDraw] = []
    private var scale: CGFloat = 0
    private var epoch: Double?
    private var appliedColor = DotCycleColorConfig()

    func matches(_ draws: [HostDotCycleDraw], in metal: CAMetalLayer, color: DotCycleColorConfig = .init()) -> Bool {
        if draws.isEmpty { return slots.isEmpty }
        return applied == draws && appliedColor == color && scale == metal.contentsScale && host?.superlayer === metal &&
            host?.frame == metal.bounds && host?.isGeometryFlipped == !metal.contentsAreFlipped()
    }

    /// A successful submit and its layer changes must land in the same
    /// transaction. On submission failure the previously visible tree survives.
    func present<T>(
        _ draws: [HostDotCycleDraw], in metal: CAMetalLayer, at clock: Double, synchronized: Bool,
        color: DotCycleColorConfig = .init(), submit: (Bool) -> T?
    ) -> T? {
        let now = CACurrentMediaTime()
        let candidate = now - clock
        let reset = !draws.isEmpty && (epoch.map { abs($0 - candidate) >= Self.driftTolerance } ?? true)
        if !reset && matches(draws, in: metal, color: color) { return submit(synchronized) }

        let previous = metal.presentsWithTransaction
        var sync = PresentSyncFlag(materials: previous)
        if let changed = sync.setDotCycles(true) { metal.presentsWithTransaction = changed }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer {
            CATransaction.commit()
            if let changed = sync.setDotCycles(false) { metal.presentsWithTransaction = changed }
        }
        guard let result = submit(true) else { return nil }
        if reset { epoch = candidate }
        if appliedColor != color {
            appliedColor = color
            for slot in slots.values { slot.applied = nil }
        }
        apply(draws, in: metal, epoch: epoch ?? candidate, mediaNow: now, reset: reset)
        return result
    }

    private func apply(
        _ draws: [HostDotCycleDraw], in metal: CAMetalLayer, epoch: Double, mediaNow: Double, reset: Bool
    ) {
        guard !draws.isEmpty else {
            host?.removeFromSuperlayer()
            slots.removeAll()
            host = nil
            applied = []
            self.epoch = nil
            scale = 0
            return
        }
        let host = self.host ?? CALayer()
        self.host = host
        let scale = max(0.001, metal.contentsScale)
        host.frame = metal.bounds
        host.isGeometryFlipped = !metal.contentsAreFlipped()
        host.contentsScale = scale
        host.zPosition = 1.5
        if host.superlayer !== metal { metal.addSublayer(host) }
        var next: [NodeId: Slot] = [:]
        next.reserveCapacity(draws.count)
        for draw in draws {
            let slot = slots.removeValue(forKey: draw.id) ?? Slot()
            if slot.applied != draw || self.scale != scale || reset {
                place(draw, slot: slot, scale: scale, epoch: epoch, mediaNow: mediaNow, reset: reset)
            }
            next[draw.id] = slot
        }
        for slot in slots.values { slot.clip.removeFromSuperlayer() }
        host.sublayers = draws.compactMap { next[$0.id]?.clip }
        self.scale = scale
        slots = next
        applied = draws
    }

    private func place(_ draw: HostDotCycleDraw, slot: Slot, scale: CGFloat, epoch: Double, mediaNow: Double, reset: Bool) {
        let (rect, clip) = draw.points(scale: Float(scale))
        slot.clip.frame = CGRect(x: clip.x, y: clip.y, width: clip.z, height: clip.w)
        slot.clip.contentsScale = scale
        slot.body.frame = CGRect(x: rect.x - clip.x, y: rect.y - clip.y, width: rect.z, height: rect.w)
        slot.body.contentsScale = scale
        slot.body.opacity = draw.opacity
        let previous = slot.applied
        defer { slot.applied = draw }
        if !reset && self.scale == scale, let previous, previous.spec == draw.spec,
           previous.rect.z == draw.rect.z && previous.rect.w == draw.rect.w,
           previous.continuous == draw.continuous && previous.mirrorX == draw.mirrorX { return }

        let layout = DotCycleLayout(draw.spec, size: SIMD2(Float(rect.z), Float(rect.w)),
                                    mirrorX: draw.mirrorX, continuous: draw.continuous)
        let color = appliedColor.convert(draw.spec.color).appKitColor.cgColor
        while slot.dots.count > layout.quads.count {
            slot.dots.removeLast().removeFromSuperlayer()
        }
        for (i, quad) in layout.quads.enumerated() {
            if i == slot.dots.count {
                let layer = CALayer()
                slot.body.addSublayer(layer)
                slot.dots.append(layer)
            }
            let layer = slot.dots[i]
            let dot = draw.spec.dots[quad.source]
            let q = quad.offset
            layer.contentsScale = scale
            layer.frame = CGRect(x: CGFloat(q.x), y: CGFloat(q.y), width: CGFloat(q.z), height: CGFloat(q.w))
            layer.cornerRadius = CGFloat(abs(quad.radius))
            layer.cornerCurve = draw.continuous ? .continuous : .circular
            layer.backgroundColor = color
            layer.opacity = dot.sampledOpacity(at: mediaNow - epoch, reduced: false)
            if reset || previous?.spec != draw.spec {
                layer.removeAnimation(forKey: Self.animationKey)
                if let cycle = dot.cycle {
                    let animation = Self.animation(cycle, epoch: epoch, mediaNow: mediaNow)
                    layer.add(animation, forKey: Self.animationKey)
                }
            }
        }
    }

    static func animation(_ cycle: Cycle, epoch: Double, mediaNow: Double) -> CAKeyframeAnimation {
        var stops = cycle.stops
        if let first = stops.first, first.fraction > 0 { stops.insert((0, first.opacity), at: 0) }
        if let last = stops.last, last.fraction < 1 { stops.append((1, last.opacity)) }
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.keyTimes = stops.map { NSNumber(value: $0.fraction) }
        animation.values = stops.map { NSNumber(value: $0.opacity) }
        animation.duration = Double(cycle.period)
        animation.beginTime = HostDotCycleDraw.phaseBeginTime(
            epoch: epoch, mediaNow: mediaNow, period: Double(cycle.period), phase: Double(cycle.phase))
        animation.repeatCount = .infinity
        animation.calculationMode = .linear
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        animation.fillMode = .both
        animation.isRemovedOnCompletion = false
        return animation
    }
}
#endif
