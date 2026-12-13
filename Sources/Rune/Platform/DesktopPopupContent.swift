#if os(Linux) || os(Windows)
import Foundation
import RuneMotion

/// A retained runtime for the native desktop backends using PortableGLRenderer.
/// Its monotonic clock starts at construction. A parent can be completely idle
/// while a popup keeps processing a Live value, a caret blink or an animation.
@MainActor
final class DesktopPopupContent<State> {
    let runtime: Runtime<State>
    private var presentedRect: MotionRect?
    private let started = ProcessInfo.processInfo.systemUptime

    init(_ spec: AppSpec<State>, configuration: PopupConfiguration, waker: Waker) {
        HeadlessRunner.registerFonts(spec.fonts)
        let rect = configuration.rect
        let runtime = Runtime(state: spec.makeState(), viewport: Vec2(rect.width, rect.height),
                              pixelScale: configuration.scale, systemDark: spec.dark ?? true,
                              waker: waker, onKey: spec.onKey, view: spec.view)
        self.runtime = runtime
        if let strict = spec.strictKeys { runtime.setStrictKeys(strict) }
        runtime.enableAsyncSystemFallbacks()
        runtime.recordEvents = false
        runtime.useClipboard(.shared)
        runtime.urlOpener.headless = false
        runtime.windowTitle = spec.title
        runtime.clearColor = Color(r: 0, g: 0, b: 0, a: 0)
        runtime.srgbBlend = spec.srgbBlend
        runtime.configureFamilyFeatures(spec.familyFeatureDefaults)
        runtime.setMaxNativeMaterials(spec.maxNativeMaterials)
        runtime.onAppFileDrop = spec.onFileDrop
        runtime.onFileDrop = spec.onFileDropPhase
        runtime.poll = spec.poll
        runtime.setOnClockChange(spec.onClockChange)
        runtime.motionNeedsCause = true
        runtime.turnHooks = spec.turnHooks
        runtime.readSystemContrastSettings()
        _ = runtime.refreshSystemCaretBlink()
        runtime.setGpuResourcesHosted(true)
        #if os(Linux)
        runtime.setTrackpadMomentum(TrackpadMomentum.nativeDefault)
        #endif
        runtime.applyCapturePresets()
        runtime.runInitialSetup(spec.setupState, then: spec.setup, waker: waker)
    }

    var elapsed: Double { ProcessInfo.processInfo.systemUptime - started }
    var closeRequested: Bool { runtime.closeWindowRequested || runtime.quitRequested }

    func setVirtualFocus(_ focused: Bool) {
        guard runtime.windowFocused != focused else { return }
        runtime.dispatchFocus(focused, at: elapsed)
        runtime.waker.wake()
    }

    func requestFrame() {
        runtime.markNeedsCommit()
        runtime.waker.wake()
    }

    func updateEnvironment(dark: Bool?, srgbBlend: Bool?) {
        if let dark { runtime.systemDark = dark }
        if let srgbBlend { runtime.setSrgbBlend(srgbBlend, at: elapsed) }
        requestFrame()
    }

    func submit(configuration: PopupConfiguration, renderer: PortableGLRenderer, present: () -> Bool) throws {
        let time = elapsed
        let rect = configuration.rect
        // Context builders can depend on the origin even when the viewport
        // stays unchanged, e.g. after a compositor flips a menu.
        if rect != presentedRect { runtime.markNeedsCommit() }
        runtime.setWindowViewport(Vec2(rect.width, rect.height), pixelScale: configuration.scale)
        let frame = renderer.frame(runtime, at: time)
        try renderer.draw(frame)
        guard present() else { throw PopupFallbackReason.surfaceFailed }
        runtime.recordPresentedDamage(renderer.presentedDamageRects())
        runtime.flushDesktopLinksAndPaths()
        presentedRect = rect
        runtime.interactionSubmitted(at: ProcessInfo.processInfo.systemUptime)
        if runtime.serviceGpuResources(renderer, at: time) { runtime.waker.wake() }
    }

    /// A native swap may already have paced the previous frame. The Wayland
    /// backend uses a compositor frame callback for continuous animation.
    var nextWait: Int32? {
        let time = elapsed
        guard let due = runtime.nextWakeDeadline(after: time), due.isFinite else { return nil }
        return Int32(min(Double(Int32.max), max(1, ceil((due - time) * 1000))))
    }

    func close() {
        runtime.setGpuResourcesHosted(false)
        runtime.cancelPreparedText()
        runtime.dispatchQuit(at: elapsed)
        runtime.waker.setCallback {}
    }
}
#endif
