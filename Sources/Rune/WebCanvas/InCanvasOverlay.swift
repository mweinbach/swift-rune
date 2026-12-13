import RuneMotion

@MainActor internal protocol InCanvasOverlayHostable {
    func webOverlay(waker: Waker, dark: Bool, reducedMotion: Bool) -> InCanvas.Slot
}

extension OverlayHandle: InCanvasOverlayHostable {
    @MainActor func webOverlay(waker: Waker, dark: Bool, reducedMotion: Bool) -> InCanvas.Slot {
        connectCanvas(wake: waker)
        var config = WebAppConfig()
        config.transparent = true
        runtime.systemDark = dark
        runtime.reducedMotion = reducedMotion
        let host = WebAppHost(runtime: runtime, compositor: nil, config: config,
                              requestedSize: size, followsSystemAppearance: true,
                              forceReducedMotion: reducedMotion, mediaKeys: options.mediaKeys)
        let slot = InCanvas.Slot(key: nil, handle: nil, metrics: .borderless,
                                 outer: .fromXYWH(0, 0, size.x, size.y), band: .overlay(options.level))
        slot.transparent = true
        slot.acceptsFocus = options.keyPolicy.takesKeys
        slot.child = InCanvasClient(host: host, overlay: self)
        return slot
    }
}
