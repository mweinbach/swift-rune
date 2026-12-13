#if os(macOS)
import AppKit
import QuartzCore

/// Shared by the typed application and erased multi-window Metal views.
/// AppKit reports a zero-alpha window as occluded. A rising fade needs one
/// nonzero sample to re-enable its display link.
@MainActor
final class MacWindowEffects {
    private var clickThrough: Bool?
    private var zero = false
    private var requestedBackdrop: WindowBackdrop?
    private var nudged = false
    private var concealment = WindowConcealment()
    private var unmaskedAlpha: CGFloat = 1

    func bindConcealment(_ handle: WindowHandle, window: NSWindow) {
        handle.installMinimizedQuery(for: window)
        handle.attachNativeHandles { [weak window] in
            guard Thread.isMainThread, let window,
                  let view = MainActor.assumeIsolated({ window.contentView }) else { return nil }
            return NativeWindowBorrow(window: .appKit(nsView: Unmanaged.passUnretained(view).toOpaque()),
                                      display: .appKit) { [view] in
                MainActor.assumeIsolated {
                    guard let window = view.window, window.isVisible else { return false }
                    window.orderFront(nil)
                    return true
                }
            }
        }
        handle.attachConcealment { [weak self, weak window] command in
            let apply: @MainActor @Sendable () -> Bool = {
                guard let window, let self else { return false }
                return self.applyConcealment(command, window: window)
            }
            if Thread.isMainThread { return MainActor.assumeIsolated { apply() } }
            return DispatchQueue.main.sync { apply() }
        }
    }

    func didHide(_ window: NSWindow?) {
        guard let window else { concealment = WindowConcealment(); return }
        _ = applyConcealment(.hidden, window: window)
    }

    private func applyConcealment(_ command: WindowConcealment.Command, window: NSWindow) -> Bool {
        let passthrough = clickThrough ?? window.ignoresMouseEvents
        var accepts: Bool?
        let result = concealment.apply(
            command, visible: window.isVisible, clickThrough: passthrough, zeroAlpha: zero,
            visual: { _ in true }, acceptsInput: { accepts = $0; return true }
        )
        // Setting alpha can synchronously deliver an occlusion notification.
        // Publish the state and finish exclusive access before invoking AppKit.
        if let accepts {
            clickThrough = passthrough
            if concealment.active { unmaskedAlpha = window.alphaValue }
            window.alphaValue = concealment.active ? 0 : unmaskedAlpha
            window.ignoresMouseEvents = !accepts
        }
        return result
    }

    func setClickThrough(_ on: Bool, window: NSWindow) {
        clickThrough = on
        window.ignoresMouseEvents = on || zero || concealment.active
    }

    func backdropChanged(_ value: WindowBackdrop, runtime: AnyObject, window: NSWindow, layer: CALayer) {
        requestedBackdrop = value
        guard let source = runtime as? any WindowEffectSource else { return }
        source.setWindowBackdrop(value)
        source.setTransparent(!window.isOpaque)
        layer.isOpaque = window.isOpaque
    }

    private func surface(_ source: any WindowEffectSource, window: NSWindow, layer: CALayer) {
        let effects = source.windowEffects
        let transparent = effects.pendingTransparent
        let backdrop = source.takeWindowBackdrop()
        effects.pendingTransparent = nil
        if requestedBackdrop == nil {
            source.setSupportedWindowBackdrops(MacOSBackdropBridge.supportedBackdrops)
            requestedBackdrop = source.windowBackdrop()
        }
        if let backdrop { requestedBackdrop = backdrop }
        let wanted = requestedBackdrop ?? .none
        guard transparent != nil || backdrop != nil else {
            source.setTransparent(!window.isOpaque)
            return
        }
        let on = transparent ?? (!window.isOpaque || MacOSBackdropBridge.material(for: wanted) != nil)
        let changed = on == window.isOpaque
        let applied = MacOSBackdropBridge.apply(on ? wanted : .none, to: window)
        window.isOpaque = !on
        window.backgroundColor = on ? .clear : .windowBackgroundColor
        layer.isOpaque = !on
        source.setTransparent(on)
        source.setWindowBackdrop(applied)
        if changed {
            window.invalidateShadow()
            source.markNeedsCommit(settle: false, external: true)
        }
    }

    func step(_ runtime: AnyObject, window: NSWindow, layer: CALayer, handle: WindowHandle?,
              at now: Double, canDraw: Bool) {
        guard let source = runtime as? any WindowEffectSource else { return }
        let effects = source.windowEffects
        surface(source, window: window, layer: layer)
        let opacity = effects.opacity
        let shown = window.isVisible && !window.isMiniaturized
        effects.setShown(shown)
        if let on = effects.pendingClickThrough {
            effects.pendingClickThrough = nil
            setClickThrough(on, window: window)
        }
        let rising = opacity.current <= WindowOpacity.wakeFloor
        let painting = shown && (canDraw || rising)
        let changed = effects.step(at: now, handle: handle, reducedMotion: source.reducedMotion, painting: painting)
        let nudge = !canDraw && shown && opacity.isAnimating && opacity.current <= WindowOpacity.wakeFloor
            && opacity.target > opacity.current
        guard changed != nil || nudge != nudged else { return }
        nudged = nudge
        if zero != opacity.isZeroAlpha {
            if clickThrough == nil { clickThrough = window.ignoresMouseEvents }
            zero = opacity.isZeroAlpha
            window.ignoresMouseEvents = zero || clickThrough == true || concealment.active
        }
        unmaskedAlpha = CGFloat(nudge ? WindowOpacity.wakeFloor : opacity.current)
        if !concealment.active { window.alphaValue = unmaskedAlpha }
    }

    func occlude(_ runtime: AnyObject, window: NSWindow, layer: CALayer, handle: WindowHandle?, at now: Double) {
        guard let source = runtime as? any WindowEffectSource else { return }
        let opacity = source.windowEffects.opacity
        if WindowOpacity.shouldLandOnOcclude(current: opacity.current, target: opacity.target, animating: opacity.isAnimating) {
            if opacity.land() != nil { opacity.markNativeDirty() }
        }
        step(runtime, window: window, layer: layer, handle: handle, at: now, canDraw: false)
    }
}
#endif
