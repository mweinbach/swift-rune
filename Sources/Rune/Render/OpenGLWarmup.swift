#if (os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
import Dispatch
import Foundation
import CRuneGL

/// Window contexts stay on their owning thread. Linux display warm-up
/// waits for a real X11 or Wayland context. Explicit headless work owns
/// an offscreen context on its worker through the entire linger interval.
final class OpenGLWarmup: @unchecked Sendable {
    #if os(Linux)
    static let shared = OpenGLWarmup(presented: true)
    #else
    static let shared = OpenGLWarmup()
    #endif
    typealias Prepare = @Sendable (GpuHandle) -> Void

    private struct Request: Sendable {
        let features: GpuRequiredFeatures
        let owner: GpuLossLatch?
        let prepare: Prepare?
    }

    private struct Surface {
        let key: DeviceKey
        let app: ObjectIdentifier
        let tracker: GpuDeviceTracker
        let wake: Waker
        var work: [Request] = []
    }

    private final class SurfaceRegistry {
        var live: [Surface] = []
        var pool = WindowGpuPool()
    }

    private final class Reservation: @unchecked Sendable {
        weak var app: AnyObject?
        let global: Bool
        let request: Request
        var deadline: Double

        init(app: AnyObject?, request: Request, deadline: Double) {
            self.app = app
            self.global = app == nil
            self.request = request
            self.deadline = deadline
        }
    }

    private let lock = NSCondition()
    private var lifetime = WarmMachine.Lifetime()
    private var revision: UInt64 = 0
    private var state: WarmMachine.State { lifetime.state }
    private var display = GpuDisplayGeneration()
    private var registries = GpuInstanceCache<GpuInstanceKey, SurfaceRegistry>()
    private var registry = SurfaceRegistry()
    private var waiting: Reservation?
    private let presented: Bool
    private let linger: Double

    init(linger: Double = GpuWarmPolicy.lingerDuration, presented: Bool = false) {
        self.linger = linger.isFinite ? max(0, linger) : GpuWarmPolicy.lingerDuration
        self.presented = presented
        let headless = registry
        _ = registries.cachedInstance(key: display.key([.gl]), isCurrent: { _ in true }) { (headless, false) }
    }

    var displayGeneration: UInt64 { lock.withLock { display.current } }

    /// The SDL video group owns all display-bound EGL handles. Never
    /// dispatch a warm-up request into the previous group's contexts.
    func setDisplay(_ registered: Bool) {
        let previous = lock.withLock {
            let old = registry
            display.setDisplay(registered, evicting: &registries)
            registry = registries.cachedInstance(key: display.key([.gl]), isCurrent: { _ in true }) {
                (SurfaceRegistry(), false)
            }
            return old
        }
        withExtendedLifetime(previous) {}
    }

    var status: WarmMachine.State { lock.withLock { state } }

    func attach(_ renderer: PortableGLRenderer, app: AnyObject, wake: Waker) {
        renderer.setFrameWake(wake)
        var surface = Surface(key: renderer.compositorDeviceKey, app: ObjectIdentifier(app),
                              tracker: renderer.gpuTracker, wake: wake)
        let pending: Reservation? = lock.withLock {
            _ = lifetime.step(.reopen)
            guard !registry.live.contains(where: { $0.key == surface.key }) else { return nil }
            let pending = waiting
            if let pending, pending.global || pending.app === app {
                waiting = nil
                if !state.isStopped, pending.deadline > ProcessInfo.processInfo.systemUptime,
                   pending.request.owner?.isFailed != true {
                    surface.work.append(pending.request)
                }
            }
            registry.live.append(surface)
            registry.pool.attach(surface.key, adapter: renderer.adapter, tracker: surface.tracker)
            return pending
        }
        withExtendedLifetime(pending) {}
        if !surface.work.isEmpty { wake.wake() }
    }

    func detach(_ key: DeviceKey) {
        // A captured value's deinit may itself post work. Drop callbacks
        // outside the condition lock.
        let old: Surface? = lock.withLock {
            guard let index = registry.live.firstIndex(where: { $0.key == key }) else { return nil }
            registry.pool.detach(key)
            return registry.live.remove(at: index)
        }
        withExtendedLifetime(old) {}
    }

    func park(_ key: DeviceKey, supported: Bool, terminal: Bool) -> WindowGpuPool.Generation? {
        var retired: Surface?
        let ticket: WindowGpuPool.Generation? = lock.withLock {
            guard let epoch = registry.pool.mayPark(key, allow: !state.isStopped,
                                                    supported: supported, terminal: terminal),
                  let index = registry.live.firstIndex(where: { $0.key == key }) else { return nil }
            registry.pool.detach(key)
            retired = registry.live.remove(at: index)
            return epoch
        }
        withExtendedLifetime(retired) {}
        return ticket
    }

    func canResume(_ ticket: WindowGpuPool.Generation, tracker: GpuDeviceTracker) -> Bool {
        lock.withLock { !state.isStopped && registry.pool.canResume(ticket, tracker: tracker) }
    }

    func pending(_ renderer: PortableGLRenderer) -> Bool {
        lock.withLock { registry.live.contains { $0.key == renderer.compositorDeviceKey && !$0.work.isEmpty } }
    }

    func start(features: GpuRequiredFeatures = [], app: AnyObject? = nil,
               owner: GpuLossLatch? = nil, prepare: Prepare?) {
        guard owner?.isFailed != true else { return }
        let request = Request(features: features, owner: owner, prepare: prepare)
        let identity = app.map(ObjectIdentifier.init)
        lock.lock()
        if state.isStopped { lock.unlock(); return }
        if let i = registry.live.lastIndex(where: { identity == nil || $0.app == identity }) {
            let tracker = registry.live[i].tracker
            if tracker.isLost {
                lock.unlock()
                owner?.recordDeviceLost(destroyed: false, message: tracker.lossReason ?? "The live GPU was lost before warm-up")
                return
            }
            guard prepare != nil else { lock.unlock(); return }
            registry.live[i].work.append(request)
            let wake = registry.live[i].wake
            lock.unlock()
            wake.wake()
            return
        }
        if presented {
            // Before the display is registered a surfaceless EGL context
            // cannot serve a real window. Once registered, its window's
            // GPU worker owns provisioning until attach().
            guard prepare != nil, linger > 0 else { lock.unlock(); return }
            let deadline = ProcessInfo.processInfo.systemUptime + linger
            let old = waiting
            if let old, (old.global || old.app != nil), old.request.owner?.isFailed != true {
                old.deadline = deadline
            } else {
                waiting = Reservation(app: app, request: request, deadline: deadline)
            }
            let reservation = waiting
            lock.unlock()
            withExtendedLifetime(old) {}
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + linger) { [weak self, weak reservation] in
                guard let self, let reservation else { return }
                self.lock.withLock {
                    if self.waiting === reservation && reservation.deadline <= ProcessInfo.processInfo.systemUptime {
                        self.waiting = nil
                    }
                }
            }
            return
        }
        // Starting again extends a running or parked lease. It cannot
        // replace the callback or terminal owner that initiated this build.
        let spawn = lifetime.start(linger: linger, now: ProcessInfo.processInfo.systemUptime).contains(.spawnWorker)
        lock.broadcast()
        lock.unlock()
        guard spawn else { return }
        Thread.detachNewThread { [self] in
            Thread.current.name = "rune-gpu-warm"
            build(request)
            workerExited()
        }
    }

    /// The caller made the matching SDL or WGL context current.
    func drain(_ renderer: PortableGLRenderer) {
        let batch: [Request] = lock.withLock {
            guard let i = registry.live.firstIndex(where: { $0.key == renderer.compositorDeviceKey }),
                  !registry.live[i].work.isEmpty,
                  lifetime.step(.attachWorker).contains(.workerAttached) else { return [] }
            let work = registry.live[i].work
            registry.live[i].work = []
            return work
        }
        if batch.isEmpty { return }
        defer { workerExited() }
        for request in batch where !status.isStopped {
            _ = perform(request, on: renderer)
        }
    }

    private func perform(_ request: Request, on renderer: PortableGLRenderer, ownerAttached: Bool = false) -> Bool {
        let tracker = renderer.gpuTracker
        guard request.owner?.isFailed != true else { return false }
        if tracker.isLost {
            request.owner?.recordDeviceLost(destroyed: false, message: tracker.lossReason ?? "GPU lost before preparation")
            return false
        }
        guard currentGpuExperimentalFeatures().filter(request.features).isSubset(of: renderer.warmFeatures) else {
            let message = "The OpenGL device lacks required warm-up features"
            Diagnostic.emit(.gpu, .error, .gpuBackendFeatureMissing, message: message)
            request.owner?.recordFailure(kind: .initFailed, message: message)
            return false
        }
        guard let prepare = request.prepare else { return true }
        let registration = ownerAttached ? nil : request.owner.map { owner in
            owner.rearm()
            return tracker.attachTerminalLatch(owner)
        }
        defer { registration?.cancel() }
        guard !tracker.isLost, request.owner?.isFailed != true, let handle = renderer.handle else { return false }
        let framebuffer = rune_gl_draw_framebuffer(handle)
        defer { rune_gl_bind_draw_framebuffer(handle, framebuffer) }
        let access = renderer.deviceAccess
        access.perform { prepare(access.handle) }
        if let address = renderer.resolver("glGetError") {
            let get = unsafeBitCast(address, to: (@convention(c) () -> UInt32).self)
            for _ in 0..<16 {
                let error = get()
                if error == 0 { break }
                let message = String(format: "Warm-up GL error 0x%04x", error)
                tracker.noteOpenGLFailure(message)
                if error == 0x0507 { break }
            }
        }
        return !tracker.isLost && request.owner?.isFailed != true
    }

    private func build(_ request: Request) {
        var context: OffscreenGLContext?
        var renderer: PortableGLRenderer?
        var terminal: GpuLossRegistration?
        var lossWake: GpuLossRegistration?
        defer {
            // A deliberate lease expiry must not report a device loss to
            // the owner that requested the initial warm-up.
            lossWake?.cancel()
            terminal?.cancel()
            renderer?.close()
            context?.close()
        }
        var success = false
        if !status.isStopped && request.owner?.isFailed != true {
            do {
                GpuEvents.starting()
                let warmContext = try OffscreenGLContext()
                context = warmContext
                let device = try PortableGLRenderer.forSurface(
                    resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES, signalStarting: false)
                renderer = device
                if let owner = request.owner {
                    owner.rearm()
                    terminal = device.gpuTracker.attachTerminalLatch(owner)
                }
                lossWake = device.gpuTracker.registerRecoverWake(Waker { [weak self] in self?.discard() })
                if !status.isStopped, !device.gpuTracker.isLost, request.owner?.isFailed != true {
                    try device.prepareFrameProgram()
                    if !status.isStopped {
                        try warmContext.bindFramebuffer(width: 8, height: 8)
                        try device.draw(RenderFrame(width: 8, height: 8, clearColor: .zero))
                        _ = try warmContext.finishSubmission(device.handle)
                    }
                    if !status.isStopped, !device.gpuTracker.isLost, request.owner?.isFailed != true {
                        GpuEvents.presented()
                        success = perform(request, on: device, ownerAttached: terminal != nil)
                    }
                }
            } catch {
                if !status.isStopped {
                    request.owner?.recordFailure(kind: .initFailed, message: String(describing: error))
                    Diagnostic.emit(.gpu, .error, .gpuBackendUnavailable, message: String(describing: error))
                }
            }
        }
        lock.lock()
        let now = ProcessInfo.processInfo.systemUptime
        let stored = lifetime.step(.buildFinished(ok: success, now: now)).contains(.storePayload)
        lock.broadcast()
        while stored, case .parked(let until, _) = state {
            let now = ProcessInfo.processInfo.systemUptime
            if now >= until {
                _ = lifetime.step(.tick(now: now))
                break
            }
            _ = lock.wait(until: Date(timeIntervalSinceNow: until - now))
        }
        lock.unlock()
    }

    private func workerExited() {
        lock.withLock {
            _ = lifetime.step(.workerExited)
            lock.broadcast()
        }
    }

    func reopen() {
        lock.withLock { _ = lifetime.step(.reopen) }
    }

    func cancel() {
        let old = lock.withLock {
            revision &+= 1
            _ = lifetime.step(.cancel)
            lock.broadcast()
            defer { waiting = nil }
            return waiting
        }
        withExtendedLifetime(old) {}
    }

    /// Track the host's own EGL and WGL preparation threads with the same
    /// drain barrier as early device creation and live callbacks.
    /// The worker may finish before a window consumes its result. Carry
    /// this ticket through both stages so a policy change or shutdown
    /// between publication and adoption also retires an obsolete context.
    struct Ticket: Sendable {
        fileprivate let coordinator: OpenGLWarmup
        fileprivate let revision: UInt64

        var isCurrent: Bool {
            coordinator.lock.withLock { !coordinator.state.isStopped && coordinator.revision == revision }
        }
    }

    final class Worker: Sendable {
        let ticket: Ticket
        fileprivate init(_ ticket: Ticket) { self.ticket = ticket }
        deinit { ticket.coordinator.workerExited() }
    }

    func registerWorker() -> Worker? {
        lock.withLock {
            guard lifetime.step(.attachWorker).contains(.workerAttached) else { return nil }
            return Worker(Ticket(coordinator: self, revision: revision))
        }
    }

    func discard() {
        let old = lock.withLock {
            revision &+= 1
            registry.pool.invalidate()
            _ = lifetime.step(.discard(now: ProcessInfo.processInfo.systemUptime))
            lock.broadcast()
            defer { waiting = nil }
            return waiting
        }
        withExtendedLifetime(old) {}
    }

    func shutdown(timeout: Double) -> Bool {
        shutdownOutcome(timeout: timeout) == .drained
    }

    func shutdownOutcome(timeout: Double) -> WarmMachine.ShutdownOutcome {
        let timeout = timeout.isFinite ? max(0, timeout) : WarmMachine.shutdownTimeoutSeconds
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var pending: [Request] = []
        lock.lock()
        if let waiting { pending.append(waiting.request) }
        waiting = nil
        registry.pool.invalidate()
        for i in registry.live.indices {
            pending += registry.live[i].work
            registry.live[i].work = []
        }
        revision &+= 1
        _ = lifetime.step(.shutdown(deadline: deadline))
        lock.broadcast()
        while case .cancelled(let end, _) = state {
            // A callback may call shutdown while holding the live context.
            // Do not join our own thread.
            if OpenGLDeviceAccess.current != nil { break }
            let now = ProcessInfo.processInfo.systemUptime
            let due = end ?? deadline
            if now >= due {
                _ = lifetime.step(.tick(now: now))
                break
            }
            _ = lock.wait(until: Date(timeIntervalSinceNow: due - now))
        }
        let remaining = state.liveWorkers
        lock.unlock()
        withExtendedLifetime(pending) {}
        return remaining == 0 ? .drained : .timedOut(remaining: remaining)
    }
}

extension PortableGLRenderer {
    /// Features supported by the actual GL profile. Desktop GL 3.3 and
    /// GLES 3.0 support uniform buffers and sampler arrays in core.
    var warmFeatures: GpuRequiredFeatures {
        var result: GpuRequiredFeatures = [.immediates, .textureBindingArray, .bufferBindingArray]
        if adapter.backend == .openGL { result.formUnion([.polygonModeLine, .timestampQuery]) }
        guard let getAddress = resolver("glGetIntegerv") else { return result }
        let get = unsafeBitCast(getAddress, to: (@convention(c) (UInt32, UnsafeMutablePointer<Int32>?) -> Void).self)
        var major: Int32 = 0, minor: Int32 = 0, count: Int32 = 0
        get(0x821B, &major)
        get(0x821C, &minor)
        let version = major * 10 + minor
        if version >= (adapter.backend == .openGL ? 43 : 31) { result.insert(.storageResourceBindingArray) }
        if adapter.backend == .openGL && version >= 33 { result.insert(.dualSourceBlending) }
        guard let ext = resolver("glGetStringi") else { return result }
        let name = unsafeBitCast(ext, to: (@convention(c) (UInt32, UInt32) -> UnsafePointer<CChar>?).self)
        get(0x821D, &count)
        for i in 0..<UInt32(clamping: count) {
            guard let value = name(0x1F03, i) else { continue }
            switch String(cString: value) {
            case "GL_OVR_multiview2": result.insert(.multiview)
            case "GL_EXT_blend_func_extended": result.insert(.dualSourceBlending)
            case "GL_EXT_disjoint_timer_query": result.insert(.timestampQuery)
            default: break
            }
        }
        return result
    }
}
#endif

/// Starts preparing a desktop GPU before a window exists. A later request
/// extends the warm interval while a preparation is already active.
public func warmGpu(_ features: GpuRequiredFeatures = []) {
    #if (os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    OpenGLWarmup.shared.start(features: features, prepare: nil)
    #endif
}

/// Runs preparation on the owning GL thread. Linux waits up to 30 seconds
/// for the first matching window so the callback uses a display-bound
/// context. Issue GL commands inside the callback through its resolver.
public func warmGpuWith(_ features: GpuRequiredFeatures = [],
                        prepare: @escaping @Sendable (GpuHandle) -> Void) {
    #if (os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    OpenGLWarmup.shared.start(features: features, prepare: prepare)
    #endif
}

public extension AppHandle {
    /// Attributes device loss and preparation failures to this application.
    func warmGpuWith(_ features: GpuRequiredFeatures = [],
                     prepare: @escaping @Sendable (GpuHandle) -> Void) {
        #if (os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
        OpenGLWarmup.shared.start(features: features, app: shared, owner: shared.gpuLossLatch, prepare: prepare)
        #endif
    }
}

/// Prepares Windows' frame and text pipelines synchronously with an invisible
/// WGL context. On other platforms the driver manages its own shader cache.
public func warmGpuCache() throws {
    #if os(Windows) && canImport(CRuneOffscreenGL)
    let context = try OffscreenGLContext()
    defer { context.close() }
    let renderer = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: false)
    defer { renderer.close() }
    try renderer.prepareFrameProgram()
    _ = renderer.prepareOutlineText(lcd: true)
    _ = try context.finishSubmission(renderer.handle)
    #endif
}
