import Foundation
import RuneMotion
import RuneRef

// MARK: - `El::brightness` / `hover_brightness` / `press_brightness` / `brightness_motion`,
// `El::shadow_sequence`, and their paint (upstream 84d1f5837: `el/visual.rs`,
// `el/visuals/{interaction,paint}.rs`, `el/motion.rs`, `runtime/paint/{blend,build,inh,tracks}.rs`,
// `runtime/motion/{props,tracks}.rs`, `runtime/elements.rs`, `runtime/paint_probe.rs`).

internal enum BrightnessExtrasKey {
    /// `VisualCold::brightness` (absent means `1.0`).
    static let brightness = "rune.paint.brightness"
    /// `VisualCold::hover_brightness`.
    static let hover = "rune.paint.hoverBrightness"
    /// `VisualCold::press_brightness`.
    static let press = "rune.paint.pressBrightness"
    /// `VisualCold::brightness_motion`.
    static let motion = "rune.paint.brightnessMotion"
}

/// `El.brightness`'s presented sRGB brightness multiplier (`P_BRIGHTNESS`, custom prop 100,
/// opacity class). Default `1.0`; springs in the scene store like the other paint tracks.
internal let brightnessProp = Prop<Float>.custom(100, .opacity, name: "brightness")

extension El {
    /// Brightness filter multiplier for this element and its subtree, matching CSS
    /// `filter: brightness(factor)` in sRGB space: `1.0` leaves colours unchanged, `0.0` turns
    /// painted RGB black while preserving alpha, and values above `1.0` brighten and clamp each
    /// channel to `1.0`. Negative values clamp to `0.0`; non-finite values reset to `1.0`.
    /// Nested brightness multipliers compose multiplicatively. Changes animate on the element's
    /// colour spring (override with ``brightnessMotion(_:)``) (`El::brightness`).
    ///
    /// Applies to painted colours across fills, borders, gradients, shadows, text, monochrome
    /// icons, vector shapes, outlines and tinted images with zero offscreen layer overhead;
    /// untinted raster images and native video surfaces pass through unchanged.
    public func brightness(_ factor: Float) -> Self {
        let b: Float = factor.isFinite ? max(factor, 0) : 1
        var copy = self
        if b != 1 {
            copy.runtimeExtras[BrightnessExtrasKey.brightness] = b
        } else if runtimeExtraCount > 0, runtimeExtra(BrightnessExtrasKey.brightness) != nil {
            copy.runtimeExtras[BrightnessExtrasKey.brightness] = nil
        }
        return copy
    }

    /// Target ``brightness(_:)`` multiplier while hovered, matching CSS
    /// `:hover { filter: brightness(factor) }` (e.g. `1.1`). Animates on the hover track
    /// (``hoverMotion(_:_:)``); negative values clamp to `0.0`, non-finite values remove it
    /// (`El::hover_brightness`).
    public func hoverBrightness(_ factor: Float) -> Self {
        var copy = self
        if factor.isFinite {
            copy.runtimeExtras[BrightnessExtrasKey.hover] = max(factor, 0)
        } else if runtimeExtraCount > 0, runtimeExtra(BrightnessExtrasKey.hover) != nil {
            copy.runtimeExtras[BrightnessExtrasKey.hover] = nil
        }
        return copy
    }

    /// Target ``brightness(_:)`` multiplier while pressed, matching CSS
    /// `:active { filter: brightness(factor) }` (e.g. `0.92`). Overrides ``hoverBrightness(_:)``
    /// while held and animates on the press track (``pressMotion(_:_:)``); negative values clamp
    /// to `0.0`, non-finite values remove it (`El::press_brightness`).
    public func pressBrightness(_ factor: Float) -> Self {
        var copy = self
        if factor.isFinite {
            copy.runtimeExtras[BrightnessExtrasKey.press] = max(factor, 0)
        } else if runtimeExtraCount > 0, runtimeExtra(BrightnessExtrasKey.press) != nil {
            copy.runtimeExtras[BrightnessExtrasKey.press] = nil
        }
        return copy
    }

    /// Override the curve ``brightness(_:)`` changes on. Ordinary changes use the element's
    /// colour motion spring (`El::brightness_motion`).
    public func brightnessMotion(_ anim: Anim<Float>) -> Self {
        var copy = self
        copy.runtimeExtras[BrightnessExtrasKey.motion] = anim
        return copy
    }

    /// ``brightnessMotion(_:)`` on a spring.
    public func brightnessMotion(_ spring: Spring) -> Self {
        brightnessMotion(Anim<Float>(curve: Curve.from(spring)))
    }

    /// A box-shadow keyframe sequence (``ShadowBeat``) on the shared render clock driving this
    /// element's first ``boxShadow(_:)`` (offset, blur, spread and alpha multiplier): one-shot
    /// holding its final pose by default, returning to the element's resting shadow with
    /// ``ShadowSequence/release()``, or looping continuously with ``ShadowSequence/repeating()``
    /// (holding its calm first pose under Reduce Motion and cooling smoothly on removal)
    /// (`El::shadow_sequence`).
    public func shadowSequence(_ frames: ShadowSequence) -> Self {
        looping(LoopSpec.shadow(frames))
    }

    /// `VisualCold::brightness` (`1.0` when unset).
    internal var elBrightness: Float {
        guard runtimeExtraCount > 0 else { return 1 }
        return runtimeExtra(BrightnessExtrasKey.brightness) as? Float ?? 1
    }

    /// `VisualCold::hover_brightness`.
    internal var elHoverBrightness: Float? {
        guard runtimeExtraCount > 0 else { return nil }
        return runtimeExtra(BrightnessExtrasKey.hover) as? Float
    }

    /// `VisualCold::press_brightness`.
    internal var elPressBrightness: Float? {
        guard runtimeExtraCount > 0 else { return nil }
        return runtimeExtra(BrightnessExtrasKey.press) as? Float
    }

    /// `VisualCold::brightness_motion`.
    internal var elBrightnessMotion: Anim<Float>? {
        guard runtimeExtraCount > 0 else { return nil }
        return runtimeExtra(BrightnessExtrasKey.motion) as? Anim<Float>
    }

    /// Hover paints a brightness state of its own (the `hover_brightness` term of
    /// `Visual::tracks_hover_paint` / `prune.rs`'s `vc_hover_paint`).
    internal var tracksHoverBrightness: Bool { elHoverBrightness != nil }

    /// A press shows as brightness (the `press_brightness` term of `Visual::tracks_press` /
    /// `prune.rs`'s `vc_press_paint`).
    internal var tracksPressBrightness: Bool { elPressBrightness != nil }
}

// MARK: - Colour scaling (`paint/blend.rs`)

/// Scales premultiplied colour `c`'s RGB channels by `brightness` in sRGB space (clamped to
/// `0...a`), leaving alpha intact, matching CSS `filter: brightness(brightness)`
/// (`blend::scale_premul_brightness`). `srgb` says the channels are already sRGB-encoded.
@inline(__always)
internal func scalePremulBrightness(_ c: inout SIMD4<Float>, _ brightness: Float, srgb: Bool) {
    let a = c.w
    if a <= 1e-6 { return }
    if brightness <= 0 {
        c.x = 0
        c.y = 0
        c.z = 0
        return
    }
    if srgb {
        c.x = min(max(c.x * brightness, 0), a)
        c.y = min(max(c.y * brightness, 0), a)
        c.z = min(max(c.z * brightness, 0), a)
    } else {
        let invA = 1 / a
        @inline(__always) func scale(_ ch: Float) -> Float {
            let enc = min(max(brightnessSrgbEncode(ch * invA) * brightness, 0), 1)
            return brightnessSrgbDecode(enc) * a
        }
        c.x = scale(c.x)
        c.y = scale(c.y)
        c.z = scale(c.z)
    }
}

@inline(__always)
private func brightnessSrgbEncode(_ c: Float) -> Float {
    let x = min(max(c, 0), 1)
    return x <= 0.0031308 ? x * 12.92 : 1.055 * powf(x, 1 / 2.4) - 0.055
}

@inline(__always)
private func brightnessSrgbDecode(_ c: Float) -> Float {
    let x = min(max(c, 0), 1)
    return x <= 0.04045 ? x / 12.92 : powf((x + 0.055) / 1.055, 2.4)
}

/// Applies `El.brightness` to every colour-bearing instance in `instances[from...]` (fills,
/// borders, gradients, shadows, text, monochrome icons, shapes, outlines and tinted images).
/// Layer scopes, effect slots, backdrop blurs, colour glyphs and untinted raster images are
/// left untouched (`blend::apply_instances_brightness`).
internal func applyInstancesBrightness(_ instances: inout [RenderInstance], from start: Int, brightness: Float, srgb: Bool) {
    mapInstanceColors(&instances, from: start) { scalePremulBrightness(&$0, brightness, srgb: srgb) }
}

internal func applyInstancesColorMatrix(_ instances: inout [RenderInstance], from start: Int, matrix: ColorMatrix, srgb: Bool) {
    mapInstanceColors(&instances, from: start) { color in
        // Empty color slots include unused borders and gradient stops. An alpha
        // bias in the matrix must not turn these into visible geometry.
        if color.w > 1e-6 { color = matrix.applyPremul(color, srgb: srgb) }
    }
}

private func mapInstanceColors(
    _ instances: inout [RenderInstance], from start: Int, _ apply: (inout SIMD4<Float>) -> Void
) {
    // Publicly supplied frames may contain non-finite flags. Rust's saturating
    // conversion maps NaN to zero and positive overflow to UInt32.max.
    func tinted(_ flags: Float) -> Bool {
        guard flags > 0 else { return false }
        if flags >= Float(UInt32.max) { return true }
        return UInt32(flags + 0.5) & IMAGE_FLAG_TINT != 0
    }
    guard start >= 0, start < instances.count else { return }
    for i in start..<instances.count {
        guard let kind = RenderPrimitiveKind.fromFloat(instances[i].params.y) else { continue }
        switch kind {
        case .rect, .dashed, .radial:
            apply(&instances[i].fill)
            apply(&instances[i].border)
        case .gradient:
            apply(&instances[i].fill)
            apply(&instances[i].border)
            apply(&instances[i].uv)
        case .shadow, .inset, .segment, .triangle:
            apply(&instances[i].fill)
        case .glyph where instances[i].params.w >= 0:
            apply(&instances[i].fill)
        case .image where tinted(instances[i].params.z):
            apply(&instances[i].fill)
        case .glyph, .image, .layer, .layerEnd, .effect, .backdropBlur:
            break
        }
    }
}

// MARK: - Runtime: paint brightness, shadow loops, brightness springs

/// A pending `P_BRIGHTNESS` change gathered before the scene commit and applied after it
/// (`paint/tracks.rs::commit_cold_paint`'s brightness arm).
internal struct BrightnessCommit {
    var id: NodeId
    /// Value to seed an untracked node at before it moves (`was_b`, or `1.0`).
    var seed: Float?
    var target: Float
    /// `nil` lands `target` at once (`quiet`).
    var anim: Anim<Float>?
}

extension Runtime {
    /// The node's own brightness after its hover and press states, multiplied into the
    /// inherited subtree multiplier `parent` (`build.rs`'s `eff_brightness`). `hoverFrac` is the
    /// presented hover track (`P_HOVER`); a flat focus-within suppresses the hover term.
    internal func paintBrightness(
        nid: NodeId,
        el: borrowing El<State>,
        parent: Float,
        flatFocusWithin: Bool,
        hoverFrac: () -> Float
    ) -> Float {
        var own = scene.store.get(nid, brightnessProp) ?? el.elBrightness
        if el.runtimeExtraCount > 0 {
            if !flatFocusWithin, let hb = el.elHoverBrightness {
                let h = hoverFrac().clamped(to: 0...1)
                if h > 0 { own += (hb - own) * h }
            }
            if let pb = el.elPressBrightness {
                let p = (liveStore.get(Self.pressTrackId(nid), Self.pressProp) ?? 0).clamped(to: 0...1)
                if p > 0 { own += (pb - own) * p }
            }
        }
        return max(parent * own, 0)
    }

    /// The `ShadowSequence` loop pose and its cooling weight for node `id`'s first shadow.
    @inline(__always)
    private func shadowLoopPose(_ id: NodeId, _ k: Int) -> (beat: ShadowBeat, weight: Float)? {
        guard k == 0, !loopRuntime.tracks.isEmpty, let track = loopRuntime.tracks[id] else { return nil }
        return track.shadowPose(at: scene.store.nodeTime(id), reduced: reducedMotion)
    }

    /// Shadow `k` of node `id` with its geometry where any `ShadowSequence` loop has it, on top
    /// of the spring-resolved `base` (the loop half of `tracks.rs::shadow_at`).
    internal func loopPosedShadow(_ id: NodeId, _ k: Int, _ base: Shadow) -> Shadow {
        guard let (beat, w) = shadowLoopPose(id, k) else { return base }
        @inline(__always) func lerp(_ a: Float, _ b: Float) -> Float { a + (b - a) * w }
        var out = base
        out.x = lerp(base.x, beat.x)
        out.y = lerp(base.y, beat.y)
        out.blur = max(lerp(base.blur, beat.blur), 0)
        out.spread = lerp(base.spread, beat.spread)
        return out
    }

    /// `shadows` (already spring-resolved) with the first one posed by a `ShadowSequence` loop.
    internal func loopPosedShadows(_ id: NodeId, _ shadows: [Shadow]) -> [Shadow] {
        guard !shadows.isEmpty, shadowLoopPose(id, 0) != nil else { return shadows }
        var out = shadows
        out[0] = loopPosedShadow(id, 0, shadows[0])
        return out
    }

    /// Alpha multiplier applied to shadow `k` of node `id` by a `ShadowSequence` loop (`1.0`
    /// otherwise) (`tracks.rs::shadow_loop_alpha`).
    internal func shadowLoopAlpha(_ id: NodeId, _ k: Int) -> Float {
        guard let (beat, w) = shadowLoopPose(id, k) else { return 1 }
        return (1 + (beat.alpha - 1) * w).clamped(to: 0...1)
    }

    /// Presented springs, first-shadow loop and the frozen geometry of retiring shadows.
    internal func presentedLoopShadows(for id: NodeId, authored: [Shadow]) -> [Shadow] {
        var out = resolvedShadows(for: id, authored: authored)
        if !out.isEmpty, shadowLoopPose(id, 0) != nil {
            out[0] = loopPosedShadow(id, 0, out[0])
            out[0].color.a *= shadowLoopAlpha(id, 0)
        }
        return appendingRetreatingShadows(id, to: out)
    }

    /// Outer shadow bleed in points before scale, including fading shadows.
    internal func paintShadowMargin(_ id: NodeId, _ shadows: [Shadow]) -> Float {
        var margin: Float = 0
        for sh in presentedLoopShadows(for: id, authored: shadows) where !sh.inset {
            margin = max(margin, abs(sh.x) + abs(sh.y) + max(sh.spread, 0) + sh.blur * 1.5)
        }
        return margin
    }

    /// Whether node `id` is springing its brightness (`props.rs::paint_pose_springing`'s
    /// `P_BRIGHTNESS` term).
    internal func brightnessSpringing(_ id: NodeId) -> Bool {
        scene.store.isMoving(id, brightnessProp)
    }

    /// The brightness arm of `paint/tracks.rs::commit_cold_paint`: `was` is the previous
    /// element's brightness (`nil` when it is new), `spring` the element's colour spring (`nil`
    /// when the commit lands), and `instant` a cut.
    internal func collectBrightnessCommit(
        id: NodeId,
        el: borrowing El<State>,
        was: Float?,
        spring: Spring?,
        instant: Bool
    ) -> BrightnessCommit? {
        let to = el.elBrightness
        let tracked = scene.store.has(id, brightnessProp)
        guard was != to || (instant && tracked) else { return nil }
        let anim = el.elBrightnessMotion ?? spring.map { Anim<Float>(curve: Curve.from($0)) }
        let quiet = instant || anim == nil || anim?.curve == .instant
        guard tracked || (was != nil && !quiet) else { return nil }
        return BrightnessCommit(id: id, seed: tracked ? nil : (was ?? 1), target: to, anim: quiet ? nil : anim)
    }

    /// Lands or springs the gathered brightness changes after the scene commit.
    internal func applyBrightnessCommits(_ commits: [BrightnessCommit]) {
        for c in commits {
            if let seed = c.seed { scene.set(c.id, brightnessProp, seed) }
            if let anim = c.anim {
                if scene.store.target(c.id, brightnessProp) != c.target {
                    scene.animate(c.id, brightnessProp, to: c.target, anim: anim)
                }
            } else {
                scene.set(c.id, brightnessProp, c.target)
            }
        }
    }
}
