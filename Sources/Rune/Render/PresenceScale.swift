import RuneMotion

/// An opacity transition can isolate the whole subtree once and animate
/// its uniform presence scale on the already-required composite. Descendants
/// then retain their full-size layout, masks, text raster and instance data.
struct PresenceScale {
    let factor: Float
    let pivot: Vec2

    init?(factor: Float, pivot: Vec2) {
        guard factor.isFinite, factor > 0, abs(factor - 1) > 1e-5,
              pivot.x.isFinite, pivot.y.isFinite else { return nil }
        self.factor = factor
        self.pivot = pivot
    }

    func turn(pixelsPerPoint: Float = 1) -> Turn {
        let k = Double(factor)
        let x = Double(pivot.x) * Double(pixelsPerPoint)
        let y = Double(pivot.y) * Double(pixelsPerPoint)
        return Turn(a: factor, b: 0, c: 0, d: factor, tx: Float(x - k*x), ty: Float(y - k*y))
    }

    func transform(pixelsPerPoint: Float) -> RenderLayerTransform {
        let t = turn(pixelsPerPoint: pixelsPerPoint)
        return .affine([factor, 0, 0, factor, t.tx, t.ty])
    }

    static func blocks<State>(_ node: borrowing Runtime<State>.FlatNode) -> Bool {
        let el = node.el
        return node.screenScale.any || el.isScreenBox || el._cold?.nativeView != nil || el.surfacePayload != nil
            || el.runtimeExtra("systemMaterial") != nil || el.backdropBlur != 0
            || el.runtimeExtra(RenderExtrasKey.effectSpec) != nil || el.elementShader != nil
    }

    static func eligible<State>(el: borrowing El<State>, presented: Presented,
                                scene: Scene, store: AnimationStore) -> Bool {
        let id = presented.id
        let k = presented.scale
        guard k.x.isFinite, k.x > 0, abs(k.x - 1) > 1e-5, k.x == k.y,
              store.isAnimating(id, Props.PRESENCE), scene.presenceScales(id),
              presented.mask.isNone, presented.rotate == 0, presented.blur == 0,
              presented.revealClip == nil, !el.hasLayerAffine, el.blendMode.isNormal,
              el.mask == nil, el.motionBlur == nil, el._cold?.cutoutCircles?.isEmpty != false,
              el.runtimeExtra(RenderExtrasKey.cacheEnabled) as? Bool != true,
              (el.runtimeExtra(RenderExtrasKey.clipSpec) as? RenderClipSpec)?.cutoutCircle == nil,
              !el.liveBindings.contains(where: { $0.target == .scale }),
              abs(el.authoredScale.x - 1) <= 1e-5, abs(el.authoredScale.y - 1) <= 1e-5,
              !store.isAnimating(id, Props.SCALE), !store.isAnimating(id, Props.UNIFORM_SCALE),
              !store.isAnimating(id, Props.PRESS_SCALE), !store.isAnimating(id, Props.HOVER_SCALE),
              !store.isAnimating(id, Props.GROUP_SCALE)
        else { return false }
        return true
    }
}
