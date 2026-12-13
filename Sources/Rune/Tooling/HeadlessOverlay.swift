// crates/rune/src/overlay/headless.rs and tooling/{headless,virtual_desktop}/overlay.rs
import Foundation
import RuneRef

extension OverlayHandle {
    /// Represent an overlay as a transparent, borderless member of either
    /// virtual host. Keep the handle's actual runtime, including pre-show
    /// updates, instead of constructing a second copy of the child state.
    func headlessWindowSpec() -> AnyWindowSpec? {
        guard let configured = headlessConfig else { return nil }
        let spec = configured.spec
        var app = AppSpec<State>(
            title: name, size: size, srgbBlend: options.srgbBlend,
            state: self.runtime.state, scenes: spec.scenes, poll: configured.poll,
            onKey: configured.onKey, view: spec.view
        )
        app.sceneRegistry = spec.sceneRegistry
        app.turnHooks = configured.turnHooks
        var window = AppWindowSpec(key: name, app: app)
        window.headlessOverlay = HeadlessOverlay(self)
        window.compositor = configured.compositorValue
        window.appShared = nil
        window.keepRunning = true
        window.maxNativeMaterials = options.maxNativeMaterials
        window.options.transparent = true
        window.options.borderless = true
        window.options.alwaysOnTop = true
        window.options.hasShadow = false
        window.options.visible = false
        window.options.clickThrough = options.input.resolved(interactive: options.interactive) == .none
        window.inWindowPopupMenusEnabled = configured.inWindowPopupMenusEnabled
        window.onPopupMenu = configured.onPopupMenu
        window.pointerMap = configured.pointerMap
        window.onFieldMenu = configured.onFieldMenu
        return window.boxed()
    }
}

private protocol HeadlessOverlayProvider {
    var containsOverlay: Bool { get }
    func makeOverlays() -> [AnyWindowSpec]
    func rejectOverlay(_ reason: String)
}

extension TypedHostedWindowEntry: HeadlessOverlayProvider {
    fileprivate var containsOverlay: Bool { spec.headlessOverlay != nil }

    fileprivate func makeOverlays() -> [AnyWindowSpec] {
        let attached = spec.headlessAttachments?() ?? []
        guard let shared = spec.appShared, shared.deferredOverlays.hasPending else { return attached }
        #if os(Windows) || os(Linux) || os(macOS)
        if let builder = spec.desktopBuilder {
            return attached + shared.deferredOverlays.takeHeadless(OverlayDefaults(from: builder))
        }
        #endif
        return attached + shared.deferredOverlays.takeHeadless(OverlayDefaults())
    }

    fileprivate func rejectOverlay(_ reason: String) {
        spec.headlessOverlay?.handle.rejectHeadless(reason)
    }
}

extension AnyWindowSpec {
    var isHeadlessOverlay: Bool {
        (nativeHostEntry as? HeadlessOverlayProvider)?.containsOverlay == true
    }

    func rejectHeadlessOverlay(_ reason: String) {
        (nativeHostEntry as? HeadlessOverlayProvider)?.rejectOverlay(reason)
    }
}

extension RuneMultiWindow {
    /// Window order is independent of where an app declared its overlays.
    /// Literal and dynamically queued overlays follow *all* regular windows.
    static func flattenWithOverlays(_ windows: [AnyWindowSpec]) -> [AnyWindowSpec] {
        let regular = flatten(windows)
        return regular + regular.flatMap {
            ($0.nativeHostEntry as? HeadlessOverlayProvider)?.makeOverlays() ?? []
        }
    }
}

final class HeadlessOverlay<State> {
    let handle: OverlayHandle<State>
    var runtime: Runtime<State> { handle.runtime }
    private var virtualArea: Vec2?
    private var placedDisplay: UInt32?
    private var lastSizing: NativeOverlaySizing?
    private(set) var frame: [Float] = [0, 0, 1, 1]
    private(set) var placed: [String: Any]?
    var drawing: Bool { handle.headlessStatus().drawing }
    var finished: Bool { handle.isClosed }
    var opacity: Float { handle.headlessStatus().opacity }
    var pending: Bool { handle.headlessStatus().pending }
    var fading: Bool { handle.headlessStatus().fading }
    var zRank: Int {
        switch handle.headlessGeometry().1.level {
        case .status: return 2
        case .aboveStatus: return 3
        case .aboveOverlays: return 4
        }
    }
    var canKey: Bool { handle.headlessStatus().accepting && handle.headlessGeometry().1.keyPolicy.takesKeys }
    var clickThrough: Bool {
        let options = handle.headlessGeometry().1
        return !handle.headlessStatus().accepting || options.input.resolved(interactive: options.interactive) == .none
    }

    init(_ handle: OverlayHandle<State>) { self.handle = handle }

    func hitLocal(_ point: Vec2) -> Bool {
        guard handle.headlessStatus().accepting else { return false }
        let options = handle.headlessGeometry().1
        switch options.input.resolved(interactive: options.interactive) {
        case .none: return false
        case .all, .legacy: return true
        case .regions:
            return runtime.pointerCaptured || runtime.overlayInteractiveRegions().contains {
                point.x >= $0.left && point.x < $0.right && point.y >= $0.top && point.y < $0.bottom
            }
        }
    }

    func prepare(selected: Bool, area: Vec2?, wake: Waker) {
        virtualArea = area
        runtime.clearColor = .transparent
        runtime.windowEffects.transparent = true
        runtime.cxSettings.titlebarInset = 0
        runtime.setWindowKey(handle.name)
        handle.prepareHeadless(startShown: selected, wake: wake)
    }

    func resolve(_ desktop: VirtualDesktop, at now: Double, scale: Float,
                 fitted: OverlayGeometry.Placement? = nil) {
        let (placement, options, policy, dirty, retarget) = handle.takeHeadlessPlacement()
        if retarget { placedDisplay = nil }
        if dirty { lastSizing = nil }
        let d = desktop.displays.isEmpty ? VirtualDesktop.single(scale: Double(scale)) : desktop
        let pinned = options.display == .underPointer && !options.followPointer && virtualArea == nil
            ? d.displays.first(where: { $0.id == placedDisplay }) : nil
        let display = pinned ?? d.displays[d.resolveDisplayIndex(target: virtualArea == nil ? options.display : .primary)]
        placedDisplay = display.id
        let continuous = options.resolvedPlacement?.isFollowPointer == true
        let area = virtualArea ?? Vec2(Float(display.frame[2]), Float(display.frame[3]))
        let offset = virtualArea == nil ? Vec2(Float(display.frame[0]), Float(display.frame[1])) : .zero
        let pointer: (Float, Float)? = d.pointer.flatMap { x, y in
            let px = Float(x) - offset.x
            let py = Float(y) - offset.y
            guard px.isFinite, py.isFinite, continuous || (px >= 0 && py >= 0 && px < area.x && py < area.y)
            else { return nil }
            return (px, py)
        }
        let sizing = NativeOverlaySizing(options: options, workArea: area, scale: scale)
        let at: OverlayGeometry.Placement
        if let fitted { at = fitted }
        else if continuous && sizing == lastSizing && (!sizing.config.mode.fitsAny || !runtime.isStale) {
            var current = placement
            current.size = Vec2(frame[2], frame[3])
            at = current
        } else { at = handle.prepareNativeFit(sizing) }
        lastSizing = sizing
        let local = OverlayGeometry.localRectForPointer(at: at, placement: options.legacyPlacement,
                                                        area: area, sizing: sizing.config.mode, pointer: pointer, policy: policy)
        let origin = Vec2(offset.x + local[0], offset.y + local[1])
        let size = Vec2(max(local[2], 1), max(local[3], 1))
        frame = [origin.x, origin.y, size.x, size.y]
        func px(_ x: Float) -> Int32 {
            let n = Double(x * scale).rounded()
            return n.isFinite ? Int32(max(Double(Int32.min), min(Double(Int32.max), n))) : 0
        }
        let physical = (px(origin.x), px(origin.y))
        runtime.setViewport(size, pixelScale: scale)
        _ = runtime.setWindowOrigin(origin)
        runtime.setWindowPixels(physical)
        handle.publishScreenTransform((physical, scale))
        placed = ["t": now, "window": handle.name, "display": display.id, "frame": frame]
    }

    func drain(_ desktop: VirtualDesktop, at now: Double, scale: Float) -> HeadlessOverlayChanges {
        let changes = handle.drainHeadlessRequests(at: now)
        if changes.reposition { resolve(desktop, at: now, scale: scale) }
        // The committed extent can change without a move or resize request.
        // Keep the same anchored edge and avoid building the view a second time.
        if let fitted = handle.takeNativeFit() {
            resolve(desktop, at: now, scale: scale, fitted: fitted)
        }
        if handle.headlessStatus().accepting { _ = handle.drainInjectedPointers(at: now) }
        return changes
    }

    func tick(at now: Double) { handle.tickHeadlessPresence(at: now) }

    /// A completed capture is straight RGBA8. Reduce only alpha, preserving
    /// unassociated color and zeroing pixels that become transparent.
    func faded(_ source: Frame) -> Frame {
        let alpha = opacity
        guard alpha < 1 else { return source }
        var pixels = source.rgba
        for i in stride(from: 3, to: pixels.count, by: 4) {
            pixels[i] = UInt8((Float(pixels[i]) * alpha).rounded())
            if pixels[i] == 0 {
                pixels[i - 3] = 0
                pixels[i - 2] = 0
                pixels[i - 1] = 0
            }
        }
        return Frame(width: source.width, height: source.height, rgba: pixels)
    }
}
