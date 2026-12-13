// Port of upstream `crates/rune-text/src/system/icons.rs` rate/playback entry points
// (upstream d2a6e65a9 `*_with_rate`, 2ba27b264 `*_with_playback`, `icon_anim_clip_info`).
//
// Swift folds the Rust `_with_rate` / `_with_playback` variants into overloads taking an explicit
// `rate:` (and optional `playback:`) so existing default-rate callers keep their signatures.

import Foundation
import RuneMotion

extension TextSystem {
    /// Natural clip duration (seconds) and whether any track repeats indefinitely for monochrome
    /// animated `icon`, or `nil` when `icon` is not animated (`TextSystem::icon_anim_clip_info`).
    public func iconAnimClipInfo(_ icon: SVGIcon) -> (duration: Double, isIndefinite: Bool)? {
        guard iconKind(icon) == .animatedMono else { return nil }
        let (resolved, _) = IconSwapRegistry.resolvedIcon(for: icon)
        return animatedIcons.clipInfo(resolved)
    }

    /// Whether animated `icon` is live under application-controlled `input` at runtime time `t`
    /// (`TextSystem::icon_anim_live_with_playback`).
    public func iconAnimLive(_ icon: SVGIcon, at t: Double, playback input: IconPlaybackInput) -> Bool {
        guard iconKind(icon) == .animatedMono else { return false }
        let (resolved, _) = IconSwapRegistry.resolvedIcon(for: icon)
        return animatedIcons.isLiveControlled(resolved, at: t, input: input)
    }

    /// `iconAnimSlotsReady` with an explicit sampling `AnimRate` and playback config
    /// (`TextSystem::icon_anim_slots_ready_with_rate` / `_with_playback`).
    public func iconAnimSlotsReady(
        _ icon: SVGIcon,
        pixelSize px: Int,
        drawnSize: Float? = nil,
        mirrored: Bool = false,
        strokeScale: Float = 1,
        rate: AnimRate,
        playback: AnimPlayback = .auto,
        scopeID: UInt64 = 0
    ) -> Bool {
        let (resolved, _) = IconSwapRegistry.resolvedIcon(for: icon)
        return animatedIcons.slotsReady(
            in: glyphAtlas,
            icon: resolved,
            pixelSize: px,
            drawnSize: drawnSize,
            mirrored: mirrored,
            strokeScale: strokeScale,
            rate: rate,
            playback: playback,
            scopeID: scopeID
        )
    }

    /// `animatedIconQuad` with an explicit sampling `AnimRate` and application-controlled
    /// playback (`TextSystem::animated_icon_quad_with_rate` / `animated_icon_quad_with_playback`).
    ///
    /// Positive capped rates pace active motion through `.waitingUntil` at `1 / fps` with forward
    /// pixel-change probing; `AnimRate.displayRate` returns `.moving` so the host rides the display
    /// link. Non-auto `playback` samples clip time from `playback.clock` (peeked at `t`) and reports
    /// `.finished` while paused or seeked.
    public func animatedIconQuad(
        _ icon: SVGIcon,
        pixelSize px: Int,
        drawnSize: Float? = nil,
        origin: SIMD2<Float> = .zero,
        mirrored: Bool = false,
        strokeScale: Float = 1,
        rate: AnimRate,
        at t: Double,
        mountTime mountT: Double = 0.0,
        playback input: IconPlaybackInput = .auto,
        scopeID: UInt64 = 0
    ) -> AnimatedIconQuad? {
        guard iconKind(icon) == .animatedMono else { return nil }
        let (resolved, _) = IconSwapRegistry.resolvedIcon(for: icon)
        return animatedIcons.frameQuad(
            in: glyphAtlas,
            icon: resolved,
            pixelSize: px,
            drawnSize: drawnSize,
            origin: origin,
            mirrored: mirrored,
            strokeScale: strokeScale,
            rate: rate,
            at: t,
            mountTime: mountT,
            playback: input,
            scopeID: scopeID
        )
    }

    /// Loop-step variant of `animatedIconQuad(_:pixelSize:drawnSize:origin:mirrored:rate:at:mountTime:playback:scopeID:)`
    /// (`TextSystem::animated_icon_quad_in_place_with_rate` / `_with_playback`).
    public func animatedIconQuadInPlace(
        _ icon: SVGIcon,
        pixelSize px: Int,
        drawnSize: Float? = nil,
        origin: SIMD2<Float> = .zero,
        mirrored: Bool = false,
        strokeScale: Float = 1,
        rate: AnimRate,
        at t: Double,
        mountTime mountT: Double = 0.0,
        playback input: IconPlaybackInput = .auto,
        scopeID: UInt64 = 0
    ) -> AnimatedIconQuad? {
        let (resolved, _) = IconSwapRegistry.resolvedIcon(for: icon)
        return animatedIcons.frameQuadInPlace(
            in: glyphAtlas.inPlace(),
            icon: resolved,
            pixelSize: px,
            drawnSize: drawnSize,
            origin: origin,
            mirrored: mirrored,
            strokeScale: strokeScale,
            rate: rate,
            at: t,
            mountTime: mountT,
            playback: input,
            scopeID: scopeID
        )
    }

    /// Total CPU coverage rasterizations performed by the animated-icon cache (current frames plus
    /// forward pixel-change probes); test/perf probe (`AnimatedIcons::rasterizations`).
    internal var animatedIconRasterizations: Int {
        animatedIcons.rasterizationTotal
    }
}
