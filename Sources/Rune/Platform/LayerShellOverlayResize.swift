import Foundation

// =============================================================================
// Wayland layer-shell content-driven resize planning (`overlay/sizing.rs`, `c4b6020e0`,
// fractional-scale expected-buffer variant `ae6e40434`).
// =============================================================================

/// Outcome of handling a content-driven resize on a Wayland layer-shell overlay
/// (`overlay/sizing.rs::WaylandContentResize`).
public enum WaylandContentResize: Sendable, Equatable {
    /// Not backed by a Wayland layer surface; use the synchronous GPU resize path.
    case notLayer
    /// The layer surface is already configured at the quantized integer size and is not awaiting
    /// a configure; present this frame without holding or reacquiring.
    case unchanged
    /// A `set_size` + `commit` is in flight; drop this drawable and wait for `configure`.
    case hold
}

/// Resolved outcome of applying a `zwlr_layer_surface_v1.configure(w, h)` event
/// (`overlay/sizing.rs::WaylandConfiguredSize`).
public struct WaylandConfiguredSize: Sendable, Equatable {
    /// Confirmed logical overlay width to store in `at.size` and pass to `rescale`.
    public var width: Float
    /// Confirmed logical overlay height.
    public var height: Float
    /// Whether the GPU swapchain or runtime viewport needs `rescale` to match the size.
    public var needsRescale: Bool

    public init(width: Float, height: Float, needsRescale: Bool) {
        self.width = width
        self.height = height
        self.needsRescale = needsRescale
    }

    public var size: (Float, Float) { (width, height) }
}

extension OverlaySizing {
    /// Both initial creation and resize use the device's per-axis texture bound.
    public static func overlaySurfaceSize(_ size: (Float, Float), scale: Float, maxDim: UInt32) -> (UInt32, UInt32) {
        overlayRescaleSize(size, scale: scale, maxDim: maxDim)
    }

    /// Physical drawable size for an overlay rescale, clamped to `1...maxDim`
    /// (`overlay/surface.rs::overlay_rescale_size`).
    public static func overlayRescaleSize(_ size: (Float, Float), scale: Float, maxDim: UInt32) -> (UInt32, UInt32) {
        let maxDim = max(maxDim, 1)
        func clamp(_ v: Float) -> UInt32 {
            let px = (v * scale).rounded()
            let floored = px.isFinite ? max(px, 1.0) : (px > 0 ? Float(UInt32.max) : 1.0)
            let asU32 = floored >= Float(UInt32.max) ? UInt32.max : UInt32(floored)
            return min(max(asU32, 1), maxDim)
        }
        return (clamp(size.0), clamp(size.1))
    }

    /// Plans a content-driven resize on a Wayland layer-shell surface without mutating the
    /// currently configured `currentSize` (`at.size`) (`plan_wayland_content_resize`, `c4b6020e0`).
    ///
    /// Leaving `currentSize` intact until the compositor confirms via `configure` ensures
    /// `applyWaylandConfigure` always detects the transition and rescales the swapchain, while
    /// keeping input bounds accurate for the frame still on screen. When `state` is `.ready` and
    /// the integer layer target already matches `currentSize`, returns `.unchanged` instead of
    /// sending a no-op commit that may never elicit a `configure`.
    public static func planWaylandContentResize(
        state: inout WaylandOverlayResize,
        currentSize: (Float, Float),
        next: (Float, Float)
    ) -> (action: WaylandContentResize, commitTarget: (UInt32, UInt32)?) {
        func quantize(_ v: Float) -> UInt32 {
            let c = max(v.rounded(.up), 1.0)
            guard c.isFinite else { return c > 0 ? UInt32.max : 1 }
            return c >= Float(UInt32.max) ? UInt32.max : UInt32(c)
        }
        let target = (quantize(next.0), quantize(next.1))
        if !state.isPending && Float(target.0) == currentSize.0 && Float(target.1) == currentSize.1 {
            return (.unchanged, nil)
        }
        var commit: (UInt32, UInt32)?
        for effect in state.step(.requestResize(width: target.0, height: target.1)) {
            if case let .commitAndHold(w, h) = effect {
                commit = (w, h)
            }
        }
        return (.hold, commit)
    }

    /// Steps `state` on a compositor `configure(w, h)` and decides whether the live GPU surface
    /// must be rescaled, comparing against `currentSize`, the runtime viewport, and the live
    /// swapchain pixels at a float `scale` (`apply_wayland_configure`, `c4b6020e0`).
    public static func applyWaylandConfigure(
        state: inout WaylandOverlayResize,
        configured: (UInt32, UInt32),
        currentSize: (Float, Float),
        runtimeViewport: (Float, Float),
        liveConfigPx: (UInt32, UInt32)?,
        scale: Float,
        maxSurfaceDim: UInt32
    ) -> WaylandConfiguredSize? {
        applyWaylandConfigureInner(
            state: &state,
            configured: configured,
            currentSize: currentSize,
            runtimeViewport: runtimeViewport,
            liveConfigPx: liveConfigPx
        ) { overlayRescaleSize($0, scale: scale, maxDim: maxSurfaceDim) }
    }

    /// Like `applyWaylandConfigure`, computing expected swapchain dimensions from an exact
    /// `LayerShellSurfaceScale` so fractional 120ths match `wp_viewport` buffers without float
    /// drift (`apply_wayland_configure_with_scale`, `ae6e40434`).
    public static func applyWaylandConfigure(
        state: inout WaylandOverlayResize,
        configured: (UInt32, UInt32),
        currentSize: (Float, Float),
        runtimeViewport: (Float, Float),
        liveConfigPx: (UInt32, UInt32)?,
        surfaceScale: LayerShellSurfaceScale,
        maxSurfaceDim: UInt32
    ) -> WaylandConfiguredSize? {
        applyWaylandConfigureInner(
            state: &state,
            configured: configured,
            currentSize: currentSize,
            runtimeViewport: runtimeViewport,
            liveConfigPx: liveConfigPx
        ) { surfaceScale.bufferSize($0, maxDim: maxSurfaceDim) }
    }

    private static func applyWaylandConfigureInner(
        state: inout WaylandOverlayResize,
        configured: (UInt32, UInt32),
        currentSize: (Float, Float),
        runtimeViewport: (Float, Float),
        liveConfigPx: (UInt32, UInt32)?,
        expectedPx: ((Float, Float)) -> (UInt32, UInt32)
    ) -> WaylandConfiguredSize? {
        var out: WaylandConfiguredSize?
        for effect in state.step(.configured(width: configured.0, height: configured.1)) {
            guard case let .applyConfigured(cw, ch) = effect else { continue }
            let size = (cw == 0 ? currentSize.0 : Float(cw), ch == 0 ? currentSize.1 : Float(ch))
            let expected = expectedPx(size)
            let needsRescale = size != currentSize
                || runtimeViewport != size
                || (liveConfigPx.map { $0 != expected } ?? false)
            out = WaylandConfiguredSize(width: size.0, height: size.1, needsRescale: needsRescale)
        }
        return out
    }
}
