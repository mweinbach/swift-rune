import Foundation
import RuneMotion
import RuneRef

/// One compatible device for concurrent layers. The window owner can close
/// the display connection after the last surface goes away, so the cache
/// must not extend the lifetime of the device on its own.
final class EmbedDeviceCache<Device: AnyObject>: @unchecked Sendable {
    private let lock = NSLock()
    private weak var slot: Device?

    func acquire<Surface>(
        lost: (Device) -> Bool,
        reuse: (Device) throws -> Surface?,
        create: () throws -> (Device, Surface)
    ) rethrows -> (Device, Surface) {
        lock.lock()
        let previous = slot
        defer {
            lock.unlock()
            withExtendedLifetime(previous) {}
        }
        if let previous {
            if lost(previous) { slot = nil }
            else if let attached = try? reuse(previous) { return (previous, attached) }
        }
        let fresh = try create()
        slot = fresh.0
        return fresh
    }
}

#if canImport(CRuneGL) && (os(Linux) || os(Windows) || os(Android))
import CRuneGL

private func checkedEmbedPointer(_ create: (UnsafeMutablePointer<CChar>?, Int) -> OpaquePointer?) throws -> OpaquePointer {
    var error = [CChar](repeating: 0, count: 512)
    if let pointer = create(&error, 512) { return pointer }
    let message = error.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    throw EmbedSurfaceError(message.isEmpty ? "Unable to open the embedded graphics surface" : message)
}

private final class NativeLayerDevice {
    static let cache = EmbedDeviceCache<NativeLayerDevice>()
    let owner = Thread.current
    let target: EmbedNativeTarget
    let pointer: OpaquePointer

    init(_ target: EmbedNativeTarget) throws {
        self.target = target
        pointer = try checkedEmbedPointer { error, capacity in
            rune_gl_embed_device(
                target.kind.rawValue, UnsafeMutableRawPointer(target.display), target.screen, target.window,
                error, capacity
            )
        }
    }

    deinit { rune_gl_embed_device_release(pointer) }

    func compatible(_ next: EmbedNativeTarget) -> Bool {
        owner === Thread.current && target.kind == next.kind && target.display == next.display && target.screen == next.screen
    }

    var lost: Bool { rune_gl_embed_device_lost(pointer) != 0 }

    func attach(_ target: EmbedNativeTarget, viewport: EmbedViewport, transparent: Bool) throws -> OpaquePointer {
        if transparent {
            let alpha = rune_gl_embed_supports_alpha(pointer, target.window) != 0
            _ = try selectEmbedAlphaMode(transparent: true, supported: alpha ? [.preMultiplied] : [.opaque])
        }
        return try checkedEmbedPointer { error, capacity in
            rune_gl_embed_attach(pointer, target.window, Int32(clamping: viewport.width), Int32(clamping: viewport.height),
                                 error, capacity)
        }
    }
}

/// A native surface attached to a borrowed window. EGL and WGL save and
/// restore the embedder's context on every call, including failed draws.
final class NativeLayerSurface {
    private let device: NativeLayerDevice
    private let surface: OpaquePointer
    private let renderer: PortableGLRenderer
    var adapter: DisplayGpuAdapter { renderer.adapter }
    let maxDimension: UInt32
    var deviceIdentity: ObjectIdentifier { ObjectIdentifier(device) }
    var lost: Bool { device.lost }

    init(_ target: EmbedNativeTarget, viewport: EmbedViewport, transparent: Bool = false) throws {
        let (device, surface) = try NativeLayerDevice.cache.acquire(
            lost: { $0.owner === Thread.current && $0.lost },
            reuse: { device -> OpaquePointer? in
                guard device.compatible(target) else { return nil }
                return try device.attach(target, viewport: viewport, transparent: transparent)
            },
            create: {
                let device = try NativeLayerDevice(target)
                return (device, try device.attach(target, viewport: viewport, transparent: transparent))
            }
        )
        guard rune_gl_embed_begin(surface) == 1 else {
            rune_gl_embed_detach(surface)
            throw EmbedSurfaceError("Could not activate the native window's graphics context")
        }
        do {
            defer { rune_gl_embed_end(surface) }
            maxDimension = rune_gl_embed_dimension()
            renderer = try PortableGLRenderer.forSurface(resolve: rune_gl_embed_proc, isGLES: target.kind != .win32)
        } catch {
            rune_gl_embed_detach(surface)
            throw error
        }
        self.device = device
        self.surface = surface
    }

    deinit {
        if rune_gl_embed_begin(surface) == 1 {
            renderer.close()
            rune_gl_embed_end(surface)
        } else {
            renderer.abandon()
        }
        rune_gl_embed_detach(surface)
    }

    func resize(_ size: EmbedViewport) {
        rune_gl_embed_resize(surface, Int32(clamping: size.width), Int32(clamping: size.height))
        if rune_gl_embed_begin(surface) == 1 {
            renderer.releaseDamageCopy()
            rune_gl_embed_end(surface)
        }
    }

    func releaseCompositorResources(_ release: () -> Void) {
        let current = rune_gl_embed_begin(surface) == 1
        defer { if current { rune_gl_embed_end(surface) } }
        release()
    }

    func trimSpareLayers<State>(_ runtime: Runtime<State>) {
        guard rune_gl_embed_begin(surface) == 1 else { return }
        defer { rune_gl_embed_end(surface) }
        runtime.trimEmbeddedSpareLayers(renderer)
    }

    func trimMemory(all: Bool) {
        guard rune_gl_embed_begin(surface) == 1 else { return }
        defer { rune_gl_embed_end(surface) }
        renderer.giveBackForWindowRest(all: all)
    }

    func present<State>(
        _ runtime: Runtime<State>, scene: RefScene?, at now: Double, compositor: AnyCompositor<State>?,
        stepped: inout Bool
    ) throws -> EmbedSurfaceMissed? {
        let acquired = runtime.embedFrameClock?.measureAcquire { rune_gl_embed_begin(surface) }
            ?? rune_gl_embed_begin(surface)
        guard acquired == 1 else { return acquired < 0 ? .unconfigured : .timeout }
        defer { rune_gl_embed_end(surface) }
        let activity: CompositorActivity
        if let scene {
            activity = .whole
            try renderer.draw(scene)
        } else {
            let frame = FrameStageEmitter.withStage(.runtime) { renderer.frame(runtime, at: now) }
            stepped = true
            let timing = runtime.embedFrameClock
            timing?.didUpdate(runtime, at: now)
            activity = frame.compositorActivity(compositor)
            try renderer.draw(frame, compositor: compositor, runtime: runtime, at: now,
                              updateMilliseconds: timing?.updateMilliseconds ?? 0, frameDelta: timing?.delta,
                              activity: activity)
        }
        let presented = rune_gl_embed_present(surface)
        guard presented == 1 else { return presented < 0 ? .unconfigured : .outdated }
        runtime.recordPresentedDamage(activity.presentedDamage(renderer.presentedDamageRects()))
        GpuEvents.presented()
        return nil
    }
}
#endif
