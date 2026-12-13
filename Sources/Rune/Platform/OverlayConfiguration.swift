// SPDX-License-Identifier: MIT
import Foundation

// The initial placement belongs to the spec. A configuration can refine it
// before the host creates the first native surface or canvas client.
extension OverlaySpec {
    public func edge(_ edge: ScreenEdge) -> Self {
        var copy = self
        copy.edge = edge
        return copy
    }

    public func margin(_ points: Float) -> Self {
        var copy = self
        copy.margin = points
        return copy
    }

    public func align(_ alignment: OverlayAlign) -> Self {
        var copy = self
        copy.align = alignment
        return copy
    }

    public func inset(_ points: Float) -> Self {
        var copy = self
        copy.inset = points
        return copy
    }

    public func interactive(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.interactive = enabled
        copy.options.interactive = enabled
        return copy
    }

    public func options(_ options: OverlayOptions) -> ConfiguredOverlay<State> {
        configured(options)
    }
}

extension ConfiguredOverlay {
    /// Install the same model hooks used by application windows. Setup, updates,
    /// callbacks and frame evaluation all see the model inside the scope.
    public func turnScope(
        enter: @escaping (inout State) -> Void,
        leave: @escaping (inout State) -> Void
    ) -> Self {
        turnScopeWithKey(enter: { state, _ in enter(&state) }, leave: { state, _ in leave(&state) })
    }

    public func turnScopeWithKey(
        enter: @escaping (inout State, String?) -> Void,
        leave: @escaping (inout State, String?) -> Void
    ) -> Self {
        var copy = self
        copy.turnHooks = WindowTurnHooks(enter: enter, leave: leave)
        return copy
    }

    public func edge(_ edge: ScreenEdge) -> Self {
        var copy = self
        copy.spec.edge = edge
        return copy
    }

    public func margin(_ points: Float) -> Self {
        var copy = self
        copy.spec.margin = points
        return copy
    }

    public func align(_ alignment: OverlayAlign) -> Self {
        var copy = self
        copy.spec.align = alignment
        return copy
    }

    public func inset(_ points: Float) -> Self {
        var copy = self
        copy.spec.inset = points
        return copy
    }

    public func interactive(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.spec.interactive = enabled
        copy.options.interactive = enabled
        return copy
    }

    public func options(_ options: OverlayOptions) -> Self {
        var copy = self
        copy.options = options
        if copy.spec.interactive { copy.options.interactive = true }
        return copy
    }

    public func keymap(_ map: Keymap) -> Self {
        var copy = self
        copy.initialKeymap = map
        return copy
    }
}

// Accept settings in any order. Once a setting needs a handler or renderer
// configuration, subsequent builders operate on the same configuration.
extension OverlaySpec {
    public func keymap(_ map: Keymap) -> ConfiguredOverlay<State> {
        configured(options).keymap(map)
    }

    public func onKey(_ handler: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> ConfiguredOverlay<State> {
        configured(options).onKey(handler)
    }

    public func onFocus(_ handler: @escaping (inout State, Bool, inout Tx) -> Void) -> ConfiguredOverlay<State> {
        configured(options).onFocus(handler)
    }

    public func onAvailability(
        _ handler: @escaping (inout State, OverlayAvailability, inout Tx) -> Void
    ) -> ConfiguredOverlay<State> {
        configured(options).onAvailability(handler)
    }

    public func onMaterials(_ handler: @escaping ([MaterialDraw], Float) -> Void) -> ConfiguredOverlay<State> {
        configured(options).onMaterials(handler)
    }

    public func compositor<C: Compositor>(_ compositor: C) -> ConfiguredOverlay<State> where C.State == State {
        configured(options).compositor(compositor)
    }

    public func poll(_ handler: @escaping (inout State, Double, inout Tx) -> Bool) -> ConfiguredOverlay<State> {
        configured(options).poll(handler)
    }

    public func onCreated(_ handler: @escaping (OverlayCreated) -> Void) -> ConfiguredOverlay<State> {
        configured(options).onCreated(handler)
    }

    public func turnScope(
        enter: @escaping (inout State) -> Void,
        leave: @escaping (inout State) -> Void
    ) -> ConfiguredOverlay<State> {
        configured(options).turnScope(enter: enter, leave: leave)
    }

    public func turnScopeWithKey(
        enter: @escaping (inout State, String?) -> Void,
        leave: @escaping (inout State, String?) -> Void
    ) -> ConfiguredOverlay<State> {
        configured(options).turnScopeWithKey(enter: enter, leave: leave)
    }

    public func setup(_ handler: @escaping (inout State, Waker) -> Void) -> ConfiguredOverlay<State> {
        configured(options).setup(handler)
    }

    public func srgbBlend(_ enabled: Bool) -> ConfiguredOverlay<State> {
        configured(options).srgbBlend(enabled)
    }

    public func macosLevel(_ level: Int) -> ConfiguredOverlay<State> {
        configured(options).macosLevel(level)
    }

    public func macosColorSpace(_ colorSpace: MacColorSpace) -> ConfiguredOverlay<State> {
        configured(options).macosColorSpace(colorSpace)
    }

    public func windowBackdrop(_ backdrop: WindowBackdrop) -> ConfiguredOverlay<State> {
        configured(options).windowBackdrop(backdrop)
    }

    public func frameLatency(_ frames: UInt32) -> ConfiguredOverlay<State> {
        configured(options).frameLatency(frames)
    }

    public func wideColor(_ enabled: Bool) -> ConfiguredOverlay<State> {
        configured(options).wideColor(enabled)
    }

    public func wideColorBlend(_ blend: WideColorBlend) -> ConfiguredOverlay<State> {
        configured(options).wideColorBlend(blend)
    }

    public func vsync(_ enabled: Bool) -> ConfiguredOverlay<State> {
        configured(options).vsync(enabled)
    }

    public func fontSmoothing(_ mode: FontSmoothing) -> ConfiguredOverlay<State> {
        configured(options).fontSmoothing(mode)
    }

    public func wheelGlide(_ on: Bool) -> ConfiguredOverlay<State> {
        configured(options).wheelGlide(on)
    }

    public func wheelLine(_ points: Float) -> ConfiguredOverlay<State> {
        configured(options).wheelLine(points)
    }

    public func renderer(_ kind: RendererKind) -> ConfiguredOverlay<State> {
        configured(options).renderer(kind)
    }

    public func sizing(_ sizing: ContentSizing) -> ConfiguredOverlay<State> {
        configured(options).sizing(sizing)
    }

    public func fitContentHeight() -> ConfiguredOverlay<State> {
        configured(options).fitContentHeight()
    }

    public func minSize(_ size: (Float, Float)) -> ConfiguredOverlay<State> {
        configured(options).minSize(size)
    }

    public func maxSize(_ size: (Float, Float)) -> ConfiguredOverlay<State> {
        configured(options).maxSize(size)
    }

    public func maxNativeMaterials(_ count: Int) -> ConfiguredOverlay<State> {
        configured(options).maxNativeMaterials(count)
    }

    public func revealFps(_ fps: Float) -> ConfiguredOverlay<State> {
        configured(options).revealFps(fps)
    }

    public func modifierKeys(_ enabled: Bool = true) -> ConfiguredOverlay<State> {
        configured(options).modifierKeys(enabled)
    }

    public func mediaKeys(_ enabled: Bool = true) -> ConfiguredOverlay<State> {
        configured(options).mediaKeys(enabled)
    }

    public func animateReveal(_ enabled: Bool = true) -> ConfiguredOverlay<State> {
        configured(options).animateReveal(enabled)
    }

    public func releaseGpuWhenHidden() -> ConfiguredOverlay<State> {
        configured(options).releaseGpuWhenHidden()
    }

    public func releaseGpuAfter(_ seconds: Double) -> ConfiguredOverlay<State> {
        configured(options).releaseGpuAfter(seconds)
    }

    public func prewarm(_ enabled: Bool = true) -> ConfiguredOverlay<State> {
        configured(options).prewarm(enabled)
    }

    public func wayland(_ surface: WaylandSurface) -> ConfiguredOverlay<State> {
        configured(options).wayland(surface)
    }

    public func wheelCurve(_ curve: WheelCurve) -> ConfiguredOverlay<State> {
        configured(options).wheelCurve(curve)
    }
}
