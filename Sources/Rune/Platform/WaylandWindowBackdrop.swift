#if os(Linux)
import CRuneLinux

private struct NativeWaylandBlur: WaylandBlurSeam {
    var backdrop: OpaquePointer?

    func createRegion() -> OpaquePointer? { rune_linux_backdrop_region(backdrop) }

    func regionAdd(_ region: OpaquePointer, rect: WaylandBlurRegionMath.RegionRect) {
        rune_linux_backdrop_add(region, rect.x, rect.y, rect.width, rect.height)
    }

    func regionDestroy(_ region: OpaquePointer) { rune_linux_backdrop_release_region(region) }
    func extGetBackgroundEffect() -> Bool { rune_linux_backdrop_ext_create(backdrop) }
    func extSetBlurRegion(_ region: OpaquePointer?) { rune_linux_backdrop_ext_set(backdrop, region) }
    func extDestroyEffect() { rune_linux_backdrop_ext_destroy(backdrop) }
    func kdeCreate() -> Bool { rune_linux_backdrop_kde_create(backdrop) }
    func kdeSetRegion(_ region: OpaquePointer?) { rune_linux_backdrop_kde_set(backdrop, region) }
    func kdeCommit() { rune_linux_backdrop_kde_commit(backdrop) }
    func kdeUnset() { rune_linux_backdrop_kde_unset(backdrop) }
    func kdeRelease() { rune_linux_backdrop_kde_release(backdrop) }
}

extension MaterialDraw {
    var waylandBlur: WaylandMaterialBlur? {
        guard let clip = waylandBlurClip else { return nil }
        return WaylandMaterialBlur(
            rect: [rect.left, rect.top, rect.width, rect.height], radius: radius,
            clip: [clip.x, clip.y, clip.z, clip.w], opacity: opacity
        )
    }
}

/// The SDL display owns the protocol objects. No surface is committed by
/// this helper. The next GL swap latches the updated regions with its buffer.
final class WaylandWindowBackdrop {
    private typealias Policy = WaylandBackdropPolicy
    private typealias Regions = WaylandBlurRegionMath
    private var tracker = Policy.SurfaceBlurTracker()
    private var wire = NativeWaylandBlur()
    private var inputs = Policy.Inputs(isWayland: false)
    private var region = Regions.BlurRegion.empty
    private var spec = Regions.RegionSpec(logicalSize: (0, 0))
    private var attempted = false
    var presented = false
    var materialsEnabled = false
    private(set) var commitPending = false

    var supported: Set<WindowBackdrop> { Policy.hostSupportsBlur(inputs) ? [.blur] : [] }

    private func observeProtocol(requested: WindowBackdrop, transparent: Bool, cpu: Bool) -> Bool {
        let proto: Policy.CompositorProtocol
        switch rune_linux_backdrop_protocol(wire.backdrop) {
        case 1: proto = .extBackgroundEffect(blurCapable: false)
        case 2: proto = .extBackgroundEffect(blurCapable: true)
        case 3: proto = .kdeKwinBlur
        default: proto = .none
        }
        let observed = Policy.Inputs(
            requested: requested, isWayland: wire.backdrop != nil, transparent: transparent,
            alphaMode: transparent ? .preMultiplied : .opaque, cpuPainter: cpu, protocol: proto
        )
        let changed = observed != inputs
        inputs = observed
        return changed
    }

    /// GTK layer surfaces are transient. The host closes this binding at
    /// unmap, before GTK can release the underlying Wayland surface.
    func observeOverlay(_ window: OpaquePointer, requested: WindowBackdrop, viewport: Vec2) -> Bool {
        if !attempted, let display = rune_overlay_wayland_display(window),
           let surface = rune_overlay_wayland_surface(window) {
            attempted = true
            wire.backdrop = rune_linux_backdrop_open_surface(display, surface, UnsafeMutableRawPointer(window)) {
                if let window = $0 { rune_overlay_redraw(OpaquePointer(window)) }
            }
        }
        func dimension(_ value: Float) -> Int32 {
            guard value.isFinite && value > 0 else { return 0 }
            return Int32(exactly: value.rounded()) ?? Int32.max
        }
        let candidate = Regions.RegionSpec(logicalSize: (dimension(viewport.x), dimension(viewport.y)))
        let resized = candidate != spec
        spec = candidate
        return observeProtocol(requested: requested, transparent: true, cpu: false) || resized
    }

    func observe(_ window: OpaquePointer, requested: WindowBackdrop, transparent: Bool, cpu: Bool,
                 enablingAlpha: Bool) -> Bool {
        if !attempted && !cpu && (presented || transparent || enablingAlpha || requested == .blur) {
            attempted = true
            wire.backdrop = rune_linux_backdrop_open(window)
        }
        let changed = observeProtocol(requested: requested, transparent: transparent, cpu: cpu)
        let radius = rune_linux_content_corner_radius(window)
        if wire.backdrop != nil || radius > 0 || spec.bottomCornerRadius > 0 {
            var w: Int32 = 0, h: Int32 = 0, pw: Int32 = 0, ph: Int32 = 0
            rune_linux_size(window, &w, &h, &pw, &ph)
            let candidate = Regions.RegionSpec(logicalSize: (w, h), bottomCornerRadius: Int32(radius))
            if candidate != spec {
                if !transparent, radius > 0 || spec.bottomCornerRadius > 0 {
                    _ = rune_linux_surface_transparent(window, false)
                }
                spec = candidate
                return true
            }
        }
        return changed
    }

    func synchronize(transparent: Bool, overlay: Bool) -> WaylandBackdropPolicy.BlurSync {
        inputs.transparent = transparent
        inputs.alphaMode = transparent ? .preMultiplied : .opaque
        let outcome = tracker.syncBackdrop(
            inputs: inputs, wholeSurfaceSpec: spec, materialRegion: region, envMode: .launchMode,
            isOverlay: overlay, forceReapply: false, seam: &wire
        )
        commitPending = commitPending || outcome.needsCommit
        materialsEnabled = outcome.materialBlurEnabled
        if !materialsEnabled { region = .empty }
        return outcome
    }

    func preparePresent(_ frame: RenderFrame, scale: Float, overlay: Bool, bottomCornerRadiusPoints: Float = 0) {
        guard wire.backdrop != nil else { return }
        spec = .fromSurface(
            physicalSize: (UInt32(clamping: frame.width), UInt32(clamping: frame.height)),
            windowScale: scale, bottomCornerRadiusPoints: bottomCornerRadiusPoints
        )
        if materialsEnabled {
            region = Regions.buildElementsRegion(
                materials: frame.materials.compactMap(\.waylandBlur), hasMaterials: !frame.materials.isEmpty,
                windowScale: scale, surfaceLogical: spec.logicalSize
            )
        }
        let sync = tracker.syncFrameMaterials(
            inputs: inputs, wholeSurfaceSpec: spec, materialRegion: region, envMode: .launchMode,
            isOverlay: overlay, seam: &wire
        )
        commitPending = commitPending || sync.needsCommit
    }

    func didPresent() {
        presented = true
        commitPending = false
    }

    func close() {
        _ = tracker.close(seam: &wire)
        rune_linux_backdrop_close(wire.backdrop)
        wire.backdrop = nil
        tracker = Policy.SurfaceBlurTracker()
        inputs = Policy.Inputs(isWayland: false)
        region = .empty
        spec = Regions.RegionSpec(logicalSize: (0, 0))
        attempted = false
        presented = false
        materialsEnabled = false
        commitPending = false
    }
}
#endif
