// Application-controlled animated SVG icon sampling for the Swift runtime (upstream d2a6e65a9
// `El::icon_anim_fps` + 2ba27b264 `El::icon_playback` / `El::icon_progress` /
// `El::live_icon_progress`, runtime `paint/content/icon.rs`, `paint/state.rs` icon clocks,
// `paint/cache_layer.rs` liveness).
//
// Swift stores the per-element settings in `El.runtimeExtras` (instead of upstream `VisualCold`
// fields) and keeps per-instance `PlaybackClock`s in `IconPlaybackRuntimeState` on the runtime.
// Elements that leave every setting at its default (`AnimRate.iconDefault`, `AnimPlayback.auto`,
// no live binding) never reach this file: the existing auto/mount-time path stays untouched.

import Foundation
import RuneMotion

/// `El.runtimeExtras` keys for animated SVG icon sampling and playback controls.
internal enum IconPlaybackExtrasKey {
    /// `AnimRate` (`El::icon_anim_fps`, upstream `VisualCold::icon_anim_rate`).
    static let animRate = "rune.icon.animRate"
    /// `AnimPlayback` (`El::icon_playback`, upstream `VisualCold::icon_playback`).
    static let playback = "rune.icon.playback"
    /// `Binding<Float>` (`El::live_icon_progress`, upstream `live::Property::IconProgress`).
    static let liveProgress = "rune.icon.liveProgress"
}

extension El {
    /// Sampling frequency in Hz for a monochrome animated SVG `icon` on this element
    /// (`El::icon_anim_fps`, upstream d2a6e65a9). Default `AnimRate.defaultIconFps` (30 Hz):
    /// positive rates (clamped to `>= 1` Hz) cap sampling with timer wakes and forward
    /// pixel-change probing; `Cycle.DISPLAY_RATE` (`0.0`), negative, or non-finite values ride
    /// the host display link while motion is active (still skipping atlas writes whenever the
    /// quantized coverage is unchanged, and sleeping on flat holds or completion). On a text
    /// element this also applies to its pills and inline icons.
    public func iconAnimFps(_ fps: Float) -> Self {
        iconAnimRate(AnimRate.fromFps(fps))
    }

    /// Typed form of `iconAnimFps(_:)` taking an `AnimRate`.
    public func iconAnimRate(_ rate: AnimRate) -> Self {
        var copy = self
        if rate == .iconDefault {
            if copy.runtimeExtra(IconPlaybackExtrasKey.animRate) != nil {
                copy.runtimeExtras.removeValue(forKey: IconPlaybackExtrasKey.animRate)
            }
        } else {
            copy.runtimeExtras[IconPlaybackExtrasKey.animRate] = rate
        }
        return copy
    }

    /// Configures application-controlled playback for a monochrome animated SVG `icon` on this
    /// element: play, pause, speed (including reverse `< 0.0`), loop mode (`once`, `loop`,
    /// `pingPong`), restart tokens, and explicit progress or timestamp seeks (`El::icon_playback`,
    /// upstream 2ba27b264).
    ///
    /// Composes with `iconAnimFps(_:)` and `liveIconProgress(_:)` (which takes precedence while
    /// bound). Under reduced motion, automatic playback pauses at rest (or snaps to its target
    /// endpoint when `AnimPlayback.snapOnReducedMotion(_:)` is set), while explicit progress and
    /// seconds seeks are always honored. On a text element this is also the playback used by its
    /// pills and inline icons.
    public func iconPlayback(_ playback: AnimPlayback) -> Self {
        var copy = self
        if playback == .auto {
            if copy.runtimeExtra(IconPlaybackExtrasKey.playback) != nil {
                copy.runtimeExtras.removeValue(forKey: IconPlaybackExtrasKey.playback)
            }
        } else {
            copy.runtimeExtras[IconPlaybackExtrasKey.playback] = playback
        }
        return copy
    }

    /// Holds a monochrome animated SVG `icon` at normalized `progress` in `0.0...1.0` of its clip
    /// duration (shorthand for `iconPlayback(.progress(progress))`, `El::icon_progress`).
    /// For zero-rebuild scrubbing from a handler, see `liveIconProgress(_:)`.
    public func iconProgress(_ progress: Float) -> Self {
        iconPlayback(.progress(progress))
    }

    /// Live normalized progress (`0.0...1.0`) scrubbing a monochrome animated SVG `icon` without
    /// rebuilding views (compatible with `Tx.liveOnly()`), taking precedence over
    /// `iconPlayback(_:)` while bound and honored even under reduced motion
    /// (`El::live_icon_progress`, upstream 2ba27b264).
    ///
    /// Swift note: the binding's current value is sampled at paint time and a change to the
    /// `Live` wakes the window; the binding's smoothing curves (`Live.smooth`) are not applied.
    public func liveIconProgress(_ binding: Binding<Float>) -> Self {
        var copy = self
        copy.runtimeExtras[IconPlaybackExtrasKey.liveProgress] = binding
        return copy
    }

    /// `liveIconProgress(_:)` for a bare `Live<Float>`.
    public func liveIconProgress(_ live: Live<Float>) -> Self {
        liveIconProgress(live.binding)
    }

    /// The animated SVG icon sampling rate set by `iconAnimFps(_:)` (default 30 Hz).
    public var iconAnimRateValue: AnimRate {
        (runtimeExtra(IconPlaybackExtrasKey.animRate) as? AnimRate) ?? .iconDefault
    }

    /// The animated SVG icon playback set by `iconPlayback(_:)` (default `AnimPlayback.auto`).
    public var iconPlaybackValue: AnimPlayback {
        (runtimeExtra(IconPlaybackExtrasKey.playback) as? AnimPlayback) ?? .auto
    }
}

/// Resolved per-element animated icon controls (`paint/content/icon.rs` `anim_rate` +
/// `icon_playback` with `P_ICON_PROGRESS` precedence).
internal struct IconAnimControls: Sendable, Equatable {
    var rate: AnimRate
    var playback: AnimPlayback
    /// True while a `liveIconProgress` binding supplies `playback`.
    var liveBound: Bool
}

/// Per-instance icon playback clock key (`paint/state.rs` `(NodeId, scope_id, icon_ptr)`).
internal struct IconPlaybackClockKey: Hashable, Sendable {
    let node: NodeId
    let icon: SVGIcon
}

/// Runtime-owned playback clocks and live-progress subscriptions (`PaintState::icon_anim_clocks`).
internal final class IconPlaybackRuntimeState: @unchecked Sendable {
    var clocks: [IconPlaybackClockKey: PlaybackClock] = [:]
    var liveSubscriptions: [UInt64: LiveSubscription] = [:]
    static let pruneThreshold = 64

    init() {}
}

extension Runtime {
    /// Reads the non-default animated icon controls of `el`, or `nil` when every setting is at its
    /// default (so the existing auto path runs unchanged).
    internal func iconAnimControls(el: borrowing El<State>) -> IconAnimControls? {
        let rate = el.runtimeExtra(IconPlaybackExtrasKey.animRate) as? AnimRate
        let playback = el.runtimeExtra(IconPlaybackExtrasKey.playback) as? AnimPlayback
        let live = el.runtimeExtra(IconPlaybackExtrasKey.liveProgress) as? Binding<Float>
        guard rate != nil || playback != nil || live != nil else { return nil }
        var resolved = playback ?? .auto
        if let live {
            subscribeIconLiveProgress(live)
            let v = live.live.get()
            resolved = .progress(v.isFinite ? min(1.0, max(0.0, v)) : 0.0)
        }
        return IconAnimControls(rate: rate ?? .iconDefault, playback: resolved, liveBound: live != nil)
    }

    /// `iconAnimControls(el:)` for the mounted node `nodeId`.
    internal func iconAnimControls(nodeId: NodeId) -> IconAnimControls? {
        guard let index = nodeIndexById[nodeId], flatNodes.indices.contains(index) else { return nil }
        return iconAnimControls(el: flatNodes[index].el)
    }

    /// True when `nodeId` carries explicit playback that must still animate/seek under reduced
    /// motion (`(!reduced_motion || !icon_playback.is_auto())`).
    internal func iconPlaybackHonoredUnderReducedMotion(_ nodeId: NodeId) -> Bool {
        guard let controls = iconAnimControls(nodeId: nodeId) else { return false }
        return !controls.playback.isAuto
    }

    private func subscribeIconLiveProgress(_ binding: Binding<Float>) {
        let state = iconPlayback
        let id = binding.live.source.id
        if let existing = state.liveSubscriptions[id], existing.isActive { return }
        if state.liveSubscriptions.count >= IconPlaybackRuntimeState.pruneThreshold {
            // `LiveSource.subscribe` shares one subscription per wake, so never deactivate here.
            state.liveSubscriptions.removeAll(keepingCapacity: true)
        }
        state.liveSubscriptions[id] = binding.live.subscribe(liveLane.waker)
    }

    private func pruneIconPlaybackClocksIfNeeded() {
        let state = iconPlayback
        guard state.clocks.count > IconPlaybackRuntimeState.pruneThreshold else { return }
        state.clocks = state.clocks.filter { nodeIndexById[$0.key.node] != nil }
    }

    /// Liveness of `nodeId`'s own animated icon under explicit controls for `El.cache` /
    /// `PaintKeep` (`paint/cache_layer.rs`), or `nil` when the node uses default controls or has
    /// no element icon (pills and inline icons then use the existing auto liveness check).
    internal func controlledIconAnimLive(nodeId: NodeId, el: borrowing El<State>, icons: [SVGIcon], at scaledNow: Double) -> Bool? {
        guard !icons.isEmpty, let controls = iconAnimControls(el: el) else { return nil }
        if controls.liveBound { return true }
        for svg in icons {
            let clock = iconPlayback.clocks[IconPlaybackClockKey(node: nodeId, icon: svg)] ?? PlaybackClock()
            let input = IconPlaybackInput(playback: controls.playback, clock: clock, reducedMotion: false)
            if textSystem.iconAnimLive(svg, at: scaledNow, playback: input) {
                return true
            }
        }
        return false
    }

    /// Samples `svg` for `nodeId` under its explicit rate/playback controls, advancing the
    /// per-instance `PlaybackClock` (`IconPaint::animated`, upstream 2ba27b264). Returns `nil`
    /// (caller draws the static resting quad) when nothing should animate.
    internal func sampleControlledAnimatedIcon(
        _ svg: SVGIcon,
        controls: IconAnimControls,
        nodeId: NodeId,
        pixelSize: Int,
        drawnSize: Float?,
        origin: SIMD2<Float>,
        mirrored: Bool,
        color: Color,
        opacity: Float,
        at now: Double
    ) -> AnimatedIconQuad? {
        let alphaMin: Float = 1.0 / 255.0
        let playback = controls.playback
        guard !reducedMotion || !playback.isAuto, opacity > alphaMin, color.a > alphaMin else { return nil }
        guard let (dur, isIndef) = textSystem.iconAnimClipInfo(svg) else { return nil }
        let scaledNow = cxSettings.scaledTime(at: now)
        let key = IconPlaybackClockKey(node: nodeId, icon: svg)
        let state = iconPlayback
        // Occluded or hidden windows must not rasterize or keep the frame loop awake, but still
        // report `animatedIconsShown` so occlusion polling wakes when uncovered.
        if !liveVisible {
            let input = IconPlaybackInput(playback: playback, clock: state.clocks[key] ?? PlaybackClock(), reducedMotion: reducedMotion)
            if textSystem.iconAnimLive(svg, at: scaledNow, playback: input) {
                animatedIconsShown = true
            }
            return nil
        }
        let mountT: Double
        let clockSnap: PlaybackClock
        if playback.isAuto && isIndef && state.clocks[key] == nil {
            mountT = 0.0
            clockSnap = PlaybackClock()
        } else {
            if state.clocks[key] == nil { pruneIconPlaybackClocksIfNeeded() }
            var clock = state.clocks[key] ?? PlaybackClock()
            let sample = clock.advance(playback, duration: dur, isIndefinite: isIndef, now: scaledNow, reducedMotion: reducedMotion)
            state.clocks[key] = clock
            mountT = (playback.isAuto && !isIndef) ? scaledNow - sample.sampleT : 0.0
            clockSnap = clock
        }
        let input = IconPlaybackInput(playback: playback, clock: clockSnap, reducedMotion: reducedMotion)
        guard let anim = textSystem.animatedIconQuad(
            svg,
            pixelSize: pixelSize,
            drawnSize: drawnSize,
            origin: origin,
            mirrored: mirrored,
            rate: controls.rate,
            at: scaledNow,
            mountTime: mountT,
            playback: input,
            scopeID: nodeId.rawValue
        ) else {
            return nil
        }
        switch anim.state {
        case .moving:
            animatedIconsShown = true
            if cxSettings.viewTimeScale > 0 {
                animatedIconsActive = true
            }
        case .waitingUntil(let wakeAt):
            animatedIconsShown = true
            if cxSettings.viewTimeScale > 0 {
                noteIconAnimWake(wakeAt)
            }
        case .finished:
            break
        }
        return anim
    }
}
