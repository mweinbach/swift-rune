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

extension Props {
    // Swift's public PRESS_OY already uses Rust's icon id (99).
    // Keep icon playback separate from the new conic, dash and rotation tracks.
    static let ICON_PROGRESS = Prop<Float>(id: PropId(113), propClass: .other, name: "icon-progress")
}

/// `El.runtimeExtras` keys for animated SVG icon sampling and playback controls.
internal enum IconPlaybackExtrasKey {
    /// `AnimRate` (`El::icon_anim_fps`, upstream `VisualCold::icon_anim_rate`).
    static let animRate = "rune.icon.animRate"
    /// `AnimPlayback` (`El::icon_playback`, upstream `VisualCold::icon_playback`).
    static let playback = "rune.icon.playback"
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
    /// Smoothing, pulses and tween clocks are shared with other live properties.
    public func liveIconProgress(_ binding: Binding<Float>) -> Self {
        bindLive(.iconProgress, binding)
    }

    public func liveIconProgress(_ live: Live<Float>) -> Self {
        liveIconProgress(live.binding)
    }

    public func liveIconProgress(_ tween: Tween<Float>) -> Self {
        liveIconProgress(tween.binding)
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

/// The same SVG can occur several times inside one node with independent
/// rates, seeks or restart tokens. The UTF-8 start distinguishes each clock.
internal struct InlineIconPlayback: Sendable, Equatable {
    var start: Int
    var rate: AnimRate?
    var playback: AnimPlayback?

    init(_ pill: PillChip) {
        start = pill.range.lowerBound
        rate = pill.style.iconAnimRateValue
        playback = pill.style.iconPlaybackValue
    }

    func scope(_ node: NodeId) -> UInt64 {
        let byte = UInt64(UInt32(clamping: start))
        return ((node.rawValue &* 0x9E37_79B9_7F4A_7C15) ^ ((byte + 1) << 32) ^ 0xA5A5_5A5A) | 1
    }

    func resolving(_ inherited: IconAnimControls?) -> IconAnimControls {
        IconAnimControls(rate: rate ?? inherited?.rate ?? .iconDefault,
                         playback: playback ?? inherited?.playback ?? .auto,
                         liveBound: playback == nil && inherited?.liveBound == true)
    }
}

/// Per-instance icon playback clock key (`paint/state.rs` `(NodeId, scope_id, icon_ptr)`).
internal struct IconPlaybackClockKey: Hashable, Sendable {
    let node: NodeId
    let icon: IconCacheKey
    let scopeID: UInt64

    init(node: NodeId, icon: SVGIcon, inline: InlineIconPlayback? = nil) {
        self.node = node
        self.icon = icon.cacheKey
        self.scopeID = inline?.scope(node) ?? node.rawValue
    }
}

/// Runtime-owned playback clocks (`PaintState::icon_anim_clocks`).
internal final class IconPlaybackRuntimeState: @unchecked Sendable {
    var clocks: [IconPlaybackClockKey: PlaybackClock] = [:]
    static let pruneThreshold = 64

    init() {}
}

extension Runtime {
    /// Reads the non-default animated icon controls of `el`, or `nil` when every setting is at its
    /// default (so the existing auto path runs unchanged).
    internal func iconAnimControls(el: borrowing El<State>, path: String? = nil) -> IconAnimControls? {
        let rate = el.runtimeExtra(IconPlaybackExtrasKey.animRate) as? AnimRate
        let playback = el.runtimeExtra(IconPlaybackExtrasKey.playback) as? AnimPlayback
        let live = el._cold?.liveBindings?.first { $0.target == .iconProgress }
        guard rate != nil || playback != nil || live != nil else { return nil }
        var resolved = playback ?? .auto
        if let live {
            let value = path.flatMap { path in
                liveStore.get(LiveKey(path: path, target: .iconProgress).id, Props.ICON_PROGRESS)
            } ?? peekLiveScalar(live.source)
            resolved = .progress(value.isFinite ? min(1, max(0, value)) : 0)
        }
        return IconAnimControls(rate: rate ?? .iconDefault, playback: resolved, liveBound: live != nil)
    }

    /// `iconAnimControls(el:)` for the mounted node `nodeId`.
    internal func iconAnimControls(nodeId: NodeId, inline: InlineIconPlayback? = nil) -> IconAnimControls? {
        guard let index = nodeIndexById[nodeId], flatNodes.indices.contains(index) else {
            return inline?.resolving(nil)
        }
        let inherited = iconAnimControls(el: flatNodes[index].el, path: flatNodes[index].path)
        return inline?.resolving(inherited) ?? inherited
    }

    /// True when `nodeId` carries explicit playback that must still animate/seek under reduced
    /// motion (`(!reduced_motion || !icon_playback.is_auto())`).
    internal func iconPlaybackHonoredUnderReducedMotion(_ nodeId: NodeId) -> Bool {
        guard let controls = iconAnimControls(nodeId: nodeId) else { return false }
        return !controls.playback.isAuto
    }

    /// A node can keep its path while swapping an owned SVG. The former generation
    /// must release its clock even when the new SVG has the same name and body.
    func stillMounted(_ key: IconPlaybackClockKey) -> Bool {
        guard let node = mountedNode(key.node) else { return false }
        if key.scopeID == key.node.rawValue { return node.el.iconPayload?.0.cacheKey == key.icon }
        // Layout may shift byte offsets for paragraph isolation and middle elision.
        // Match the authoring node and SVG identity, retaining independent scopes.
        if node.el.pillChips.contains(where: { $0.icon?.svg?.cacheKey == key.icon }) { return true }
        guard let shaped = nodeTextLayouts[key.node]?.box.shaped else { return false }
        return shaped.pillChips.contains { $0.icon?.cacheKey == key.icon }
            || shaped.inlineIcons.contains { $0.icon?.cacheKey == key.icon }
    }

    private func pruneIconPlaybackClocksIfNeeded() {
        let state = iconPlayback
        guard state.clocks.count > IconPlaybackRuntimeState.pruneThreshold else { return }
        state.clocks = state.clocks.filter { stillMounted($0.key) }
    }

    /// Cached text and its inline SVGs share a node but each icon owns its
    /// playback clock. A paused or sought pill need not keep its layer live.
    internal func iconLiveForCache(_ svg: SVGIcon, nodeId: NodeId,
                                   inline: InlineIconPlayback? = nil, at now: Double) -> Bool {
        guard let controls = iconAnimControls(nodeId: nodeId, inline: inline) else {
            return textSystem.iconAnimLive(svg, at: now, mountTime: iconMountTime(node: nodeId, icon: svg, fallback: now))
        }
        if controls.liveBound { return true }
        let key = IconPlaybackClockKey(node: nodeId, icon: svg, inline: inline)
        let input = IconPlaybackInput(playback: controls.playback, clock: iconPlayback.clocks[key] ?? PlaybackClock(),
                                      reducedMotion: reducedMotion)
        return textSystem.iconAnimLive(svg, at: now, playback: input)
    }

    /// Samples `svg` for `nodeId` under its explicit rate/playback controls, advancing the
    /// per-instance `PlaybackClock` (`IconPaint::animated`, upstream 2ba27b264). Returns `nil`
    /// (caller draws the static resting quad) when nothing should animate.
    internal func sampleControlledAnimatedIcon(
        _ svg: SVGIcon,
        controls: IconAnimControls,
        nodeId: NodeId,
        inline: InlineIconPlayback? = nil,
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
        let key = IconPlaybackClockKey(node: nodeId, icon: svg, inline: inline)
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
        let (mountT, input) = iconPlaybackSample(key, playback: playback, duration: dur,
                                                 indefinite: isIndef, at: scaledNow, advance: true)
        guard let anim = textSystem.animatedIconQuad(
            svg,
            pixelSize: pixelSize,
            drawnSize: drawnSize,
            origin: origin,
            mirrored: mirrored,
            strokeScale: inline == nil ? mountedNode(nodeId)?.el.iconStrokeScaleValue ?? 1 : 1,
            rate: controls.rate,
            at: scaledNow,
            mountTime: mountT,
            playback: input,
            scopeID: key.scopeID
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

    /// Sample the same playback clock for full paint, a loop step or a
    /// prediction. Checking advances a local copy without arming a clock.
    func iconPlaybackSample(_ key: IconPlaybackClockKey, playback: AnimPlayback, duration: Double,
                            indefinite: Bool, at now: Double, advance: Bool) -> (Double, IconPlaybackInput) {
        let existing = iconPlayback.clocks[key]
        var clock = existing ?? PlaybackClock()
        var mountTime = 0.0
        if !(playback.isAuto && indefinite && existing == nil) {
            let sample = clock.advance(playback, duration: duration, isIndefinite: indefinite,
                                       now: now, reducedMotion: reducedMotion)
            if playback.isAuto && !indefinite { mountTime = now - sample.sampleT }
            if advance {
                if existing == nil { pruneIconPlaybackClocksIfNeeded() }
                iconPlayback.clocks[key] = clock
            }
        }
        return (mountTime, IconPlaybackInput(playback: playback, clock: clock, reducedMotion: reducedMotion))
    }
}
