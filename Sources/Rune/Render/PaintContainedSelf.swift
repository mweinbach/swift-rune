import Foundation
import RuneMotion

// `El::paint_contained_self` (`crates/rune/src/el/pixel_snap.rs`, upstream `98a4aa3a1`).

/// Paint-time pixel-snapping containment mode (`el::PaintContain`).
public enum PaintContain: Sendable, Equatable {
    /// Snap children against an explicit window-point origin (`El.paintContained(_:)`).
    case origin(Vec2)
    /// Snap this element and its subtree rigidly against its own window-point origin
    /// (`El.paintContainedSelf()`).
    case selfOrigin
}

internal enum PaintContainExtrasKey {
    static let selfOrigin = "rune.paint.containSelf"
}

extension El {
    /// Snaps this element and its subtree rigidly against this element's own resting window
    /// origin: the outer box, borders, icons, shapes, and text baselines all move by one shared
    /// whole-pixel shift `round(origin * s)` without the caller computing or snapping coordinates
    /// (`El::paint_contained_self`).
    ///
    /// Intended for containers outside a scroll viewport (floating `.absolute(x, y)` overlays,
    /// split-pane children, and resizing panels) rather than rows inside a scrolling list: it
    /// drops parent centring on this element. Anchored overlays (`El.anchored`) already establish
    /// rigid containment. Replaces an earlier ``paintContained(_:)``; a later one replaces it.
    public func paintContainedSelf() -> Self {
        var copy = self
        copy.paintContain = nil
        copy.runtimeExtras[PaintContainExtrasKey.selfOrigin] = true
        return copy
    }

    /// This element's paint containment mode (`VisualCold::paint_contain`).
    public var paintContainMode: PaintContain? {
        if let o = paintContain { return .origin(o) }
        if runtimeExtraCount > 0, (runtimeExtra(PaintContainExtrasKey.selfOrigin) as? Bool) == true {
            return .selfOrigin
        }
        return nil
    }

    /// `El.paintContainedSelf()` is this element's containment.
    internal var paintContainsSelf: Bool {
        paintContain == nil && runtimeExtraCount > 0
            && (runtimeExtra(PaintContainExtrasKey.selfOrigin) as? Bool) == true
    }
}

extension Runtime {
    /// Resolves a painted node's `paint_contained_self` containment and paint-only offset snap
    /// (`build.rs`, `98a4aa3a1` / `798ef62cd`), applying a fresh containment to `snap`.
    /// `shifted` is the node's drawn rect in window points, `rest` its scene resting rect, and
    /// `inheritedOffset` the inherited paint translation (`pinh.dx, pinh.dy`).
    internal func paintNodeRigid(
        el: borrowing El<State>,
        path: String,
        snap: inout PixelSnap.Inherit,
        inheritedUnitScale: Bool,
        inheritedOffset: SIMD2<Float>,
        shifted: MotionRect,
        canSnap: Bool,
        snapDisabled: Bool,
        inFlight: Bool,
        unscaled: Bool,
        moving: Bool,
        steps: Bool,
        rest: MotionRect?,
        offsetNow: Vec2?,
        offsetTarget: Vec2?,
        offsetAnimating: Bool,
        scale: Float,
        marquee: Bool = false
    ) -> PixelSnap.NodeRigid {
        // A static `El.offset` the scene holds no track for yet still lands where its track would
        // (`prop::OFFSET` carries every `El::offset` upstream).
        var offsetNow = offsetNow ?? (el.offset != .zero ? el.offset : nil)
        var offsetTarget = offsetTarget
        var offsetAnimating = offsetAnimating
        // Live offsets are stored independently of the authored scene pose.
        // Snap their sum once and pass that same correction down to glyphs.
        if let binding = el.liveBindings.first(where: { $0.target == .offset }) {
            let id = NodeId.hash("live:\(path):\(binding.target)")
            if let live = liveStore.get(id, Props.OFFSET) {
                let base = offsetNow ?? .zero
                offsetNow = Vec2(base.x + live.x, base.y + live.y)
                let moving = liveStore.isAnimating(id, Props.OFFSET)
                if moving || offsetAnimating {
                    let to = offsetTarget ?? base
                    let end = moving ? liveStore.target(id, Props.OFFSET) ?? live : live
                    offsetTarget = Vec2(to.x + end.x, to.y + end.y)
                    offsetAnimating = true
                }
            }
        }
        // Nothing above or here snaps rigidly: the common case pays nothing more.
        if snap.offsetSnap == .zero, snap.offsetSnapNow == nil, snap.selfOrigin == .zero, snap.selfDelta == .zero,
           offsetNow == nil || offsetNow == .zero, el.pixelSnapOffsetEnabled, !el.paintContainsSelf, !marquee {
            return PixelSnap.NodeRigid()
        }
        var input = PixelSnap.NodeRigidInput(canSnap: canSnap)
        input.snapDisabled = snapDisabled
        input.snapOffset = el.pixelSnapOffsetEnabled
        input.isFlight = inFlight
        input.anchored = el.anchor != nil
        input.unscaled = unscaled
        input.inheritedUnitScale = inheritedUnitScale
        input.containSelf = el.paintContainsSelf
        input.looping = el.loopingSpec != nil && !marquee
        input.animating = moving
        input.steps = steps
        input.restOrigin = rest.map { SIMD2<Float>($0.left, $0.top) + inheritedOffset }
        input.rawOrigin = SIMD2<Float>(shifted.left, shifted.top)
        input.offsetNow = offsetNow.map { SIMD2<Float>($0.x, $0.y) }
        input.offsetTarget = offsetTarget.map { SIMD2<Float>($0.x, $0.y) }
        input.offsetAnimating = offsetAnimating
        return PixelSnap.resolveNodeRigid(input, snap: &snap, scale: scale)
    }
}
