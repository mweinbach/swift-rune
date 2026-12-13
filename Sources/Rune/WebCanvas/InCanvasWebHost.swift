import Foundation
import RuneMotion
import RuneRef

extension WebAppHost {
    func configureInCanvas(_ app: App<State>) {
        runtime.setWindowKey("main")
        runtime.browserOwnsOverlays = true
        canvasReady = app.onReadyHook
        let manager = InCanvasManager(size: runtime.windowViewport(), scale: runtime.pixelScale,
            dark: runtime.systemDark, reducedMotion: runtime.systemReducedMotion(), waker: runtime.waker,
            acceptsDynamicWindows: Self.isPrimaryReactor || RuneMultiWindow.openedScope != nil)
        inCanvas = manager
        for spec in RuneMultiWindow.flatten(app.childWindows) {
            if let host = spec.nativeHostEntry as? any InCanvasHostable, let island = host.canvasIsland {
                canvasIslands.append(island)
            } else {
                manager.open(spec)
            }
        }
        for case let overlay as any InCanvasOverlayHostable in app.createAttachedOverlays(inCanvas: true) {
            manager.addOverlay(overlay)
        }
        _ = drainInCanvas(at: runtime.currentTime)
    }

    private static var isPrimaryReactor: Bool {
        #if os(WASI)
        true
        #else
        false
        #endif
    }

    /// Drain both before and after primary evaluation. The second pass makes
    /// locations and windows created by a view callback visible in that draw.
    @discardableResult
    func drainInCanvas(at now: Double) -> Bool {
        guard let manager = inCanvas else { return false }
        if let queue = appShared?.deferredOverlays, queue.hasWork {
            for case let overlay as any InCanvasOverlayHostable in queue.drain(.canvas, runtime: runtime, at: now) {
                manager.addOverlay(overlay)
            }
        }
        manager.setCanvasSize(runtime.windowViewport(), scale: devicePixelRatio)
        manager.preferences(dark: runtime.systemDark, reducedMotion: runtime.systemReducedMotion())
        let old = manager.focused
        let result = manager.drainAll(at: now, primaryFocus: runtime.takeFocusWindow(),
                                      opened: runtime.takeNativeSharedWindows())
        if result.shouldQuit { runtime.quitRequested = true }
        if old != manager.focused || (manager.focused != nil && runtime.windowFocused) {
            synchronizeCanvasFocus(at: now)
        }
        return result.changed || manager.needsCompositeRedraw
    }

    func synchronizeCanvasFocus(at now: Double) {
        guard let manager = inCanvas, runtime.windowFocused != manager.primaryFocused else { return }
        runtime.windowFocus(manager.primaryFocused, at: now)
        if !manager.primaryFocused {
            clearTouchHandles()
            runtime.pointerLeave(at: now)
        }
        invalidateFieldMirror()
        syncField(activate: false)
    }

    func finishInCanvas() {
        inCanvas?.markPresented()
        canvasHandle?.setReady(true)
        if let ready = canvasReady {
            canvasReady = nil
            let handle = canvasHandle ?? WindowHandle(key: runtime.windowKey ?? "main")
            handle.setReady(true)
            WebCanvasReady.enqueue(ready, handle: handle)
        }
    }

    func shutdownInCanvas() {
        webShortcuts?.close()
        webShortcuts = nil
        inCanvas?.shutdown()
        if runtime.browserOwnsOverlays { appShared?.deferredOverlays.close() }
        inCanvas = nil
        canvasReady = nil
        canvasHandle?.markClosed()
        canvasHandle = nil
        runtime.unlinkSharedState()
    }

    /// Swift's reference API consumes normalized, straight-color primitives.
    /// Convert the combined production stream only once, after slot ordering.
    func referenceCanvas(_ frame: RenderFrame) -> RefScene {
        let pages = frame.glyphPages
        let glyph = pages.first ?? frame.glyphs
        let screen = SIMD4<Float>(0, 0, Float(frame.width), Float(frame.height))
        let images = frame.imagePages
        return RefScene(width: frame.width, height: frame.height, srgbBlend: frame.srgbBlend,
            clearColor: frame.clearColor.w == 1 ? frame.clearColor : runtime.clearColor.simd4(srgb: frame.srgbBlend),
            glyphs: glyph, glyphPages: pages.count > 1 ? pages : [], images: frame.images, imagePages: images,
            primitives: frame.instances.map {
                $0.referencePrimitive(glyph: glyph, pages: pages, image: frame.images, imagePages: images, screen: screen)
            })
    }
}

/// MainQueueDispatcher is shared with the Swift WASI microtask bridge. Keep
/// user closures on the UI turn and drop them if the target has since closed.
internal final class WebCanvasReady: @unchecked Sendable {
    private let body: (WindowHandle) -> Void
    private let handle: WindowHandle

    private init(_ body: @escaping (WindowHandle) -> Void, handle: WindowHandle) {
        self.body = body
        self.handle = handle
    }

    static func enqueue(_ body: @escaping (WindowHandle) -> Void, handle: WindowHandle) {
        let item = WebCanvasReady(body, handle: handle)
        MainQueueDispatcher.shared.enqueue { if !item.handle.isClosed { item.body(item.handle) } }
    }
}
