#if os(Windows) || os(Linux)
import Foundation
import CRuneGL

enum DesktopOverlayCommand {
    case prewarm, show(Double), hide(Double), configure, refollow, pointerEdge, focus, wake, armTimer, release, discardSurface
    #if os(Linux)
    case inhibition, releaseKeys, outside
    case activationToken(OverlayActivationReply)
    #endif
}

@MainActor
protocol DesktopOverlayHost: AnyObject {
    func apply(_ command: DesktopOverlayCommand)
    func systemAppearance(_ settings: OverlayAppearance)
    func close()
    func releaseGPUOnHide() -> Bool
}

extension DesktopOverlayHost {
    func releaseGPUOnHide() -> Bool { false }
}

/// A handle can be created before App.run and updated from any thread. Only the
/// native event loop creates, dispatches to, and tears down its platform window.
final class DesktopOverlayRegistry: @unchecked Sendable {
    static let shared = DesktopOverlayRegistry()
    private typealias Work = @MainActor () -> Void
    private let lock = NSLock()
    private let appWakeGate = WakeGate()
    private var wake: (@Sendable () -> Void)?
    private var pending: [(id: UUID, work: Work)] = []
    private var pendingWakes: Set<UUID> = []
    private var pendingQuit: Shell?
    @MainActor private var hosts: [UUID: any DesktopOverlayHost] = [:]
    @MainActor private var draining = false
    @MainActor private var hiddenTimers: [UUID: (due: Double, run: Work)] = [:]
    @MainActor var nextHiddenDeadline: Double? { hiddenTimers.values.map(\.due).min() }

    @MainActor private func serviceHidden<State>(_ handle: OverlayHandle<State>, woken: Bool) {
        let id = handle.desktopID
        let now = Date().timeIntervalSinceReferenceDate
        hiddenTimers[id] = nil
        handle.serviceOverlayFileDialogs(at: now)
        guard let next = handle.serviceFramelessWake(at: now, woken: woken) else { return }
        let due = RuneExecutionContext.hostUptime + max(0, next - now)
        hiddenTimers[id] = (due, { [weak handle, weak self] in
            guard let handle else { return }
            self?.serviceHidden(handle, woken: false)
        })
    }
    @MainActor private var latestAppearance: OverlayAppearance?

    @MainActor func publishAppearance(_ settings: OverlayAppearance) {
        guard latestAppearance != settings else { return }
        latestAppearance = settings
        for host in hosts.values { host.systemAppearance(settings) }
    }

    private init() {}

    @MainActor func start(wake: @escaping @Sendable () -> Void) {
        let coalesced = appWakeGate.makeCallback {
            wake()
            return true
        }
        lock.withLock { self.wake = coalesced }
    }

    /// Keep app requests alive even when the requesting panel closes first.
    /// The owning desktop session handles deferred Wayland quit and cleanup.
    func requestQuit(_ shell: Shell) {
        let signal = lock.withLock { () -> (@Sendable () -> Void)? in
            guard shell != .close, let wake else { return nil }
            pendingQuit = max(pendingQuit ?? shell, shell)
            return wake
        }
        signal?()
    }

    func takeQuit() -> Shell? {
        lock.withLock {
            defer { pendingQuit = nil }
            return pendingQuit
        }
    }

    func send<State>(_ command: DesktopOverlayCommand, handle: OverlayHandle<State>, id: UUID) {
        let signal = lock.withLock { () -> (@Sendable () -> Void)? in
            // Keep setup wakes delivered before the first native event turn.
            // They can ask for a poll without creating a surface.
            if wake == nil && !pending.contains(where: { $0.id == id }) {
                switch command { case .show, .prewarm, .wake, .armTimer: break; default: return nil }
            }
            if case .wake = command, !pendingWakes.insert(id).inserted { return nil }
            pending.append((id, { [weak handle] in
                guard let handle else { return }
                guard !handle.pollTerminalGpuLoss() else { return }
                switch command {
                case .wake:
                    self.serviceHidden(handle, woken: true)
                    self.hosts[id]?.apply(.wake)
                case .armTimer, .hide:
                    self.hosts[id]?.apply(command)
                    self.serviceHidden(handle, woken: false)
                case .discardSurface:
                    if let host = self.hosts.removeValue(forKey: id) {
                        handle.releaseOverlayCompositor()
                        host.close()
                    }
                case .release:
                    if self.hosts[id] != nil { handle.releaseOverlayCompositor() }
                    if self.hosts[id]?.releaseGPUOnHide() != true { self.hosts.removeValue(forKey: id)?.close() }
                case .show, .prewarm:
                    do {
                        #if os(Linux)
                        if case .show = command { LinuxOverlayHideSync.cancel(id) }
                        #endif
                        self.hiddenTimers[id] = nil
                        handle.applySystemAppearance(.current(
                            forceReducedMotion: self.latestAppearance?.forceReducedMotion ?? false
                        ))
                        if self.hosts[id] == nil {
                            #if os(Windows)
                            self.hosts[id] = try RuneWindowsOverlayHost(handle: handle)
                            #else
                            self.hosts[id] = try RuneLinuxOverlayHost(handle: handle)
                            #endif
                        }
                        self.hosts[id]?.apply(command)
                        // Timers remain active while waiting for a compositor's
                        // initial configure, even if no frame has been produced.
                        self.serviceHidden(handle, woken: false)
                    } catch {
                        let reason = String(describing: error)
                        if !handle.recordOverlayGpuFailure(.initFailed, reason) { handle.desktopFailure(reason) }
                    }
                default: self.hosts[id]?.apply(command)
                }
            }))
            return wake
        }
        signal?()
    }

    var hasOwner: Bool { lock.withLock { wake != nil } }

    func hasPendingWake(_ id: UUID) -> Bool {
        lock.withLock { pendingWakes.contains(id) }
    }

    /// Run after hide/release on the native owner, never from the producer
    /// that asked for the hide. Standalone handles have no desktop queue.
    func afterHidden<State>(_ handle: OverlayHandle<State>, epoch: UInt64) -> Bool {
        let id = handle.desktopID
        let signal = lock.withLock { () -> (@Sendable () -> Void)? in
            guard let wake else { return nil }
            pending.append((id, { [weak handle] in
                guard let handle else { return }
                #if os(Linux)
                if LinuxOverlayHideSync.start(handle, epoch: epoch) { return }
                #endif
                handle.finishAfterHidden(epoch: epoch)
            }))
            return wake
        }
        signal?()
        return signal != nil
    }

    func remove(_ id: UUID) {
        // Release discarded commands after unlocking. Their final token
        // replies may issue a new request or close a second overlay.
        var discarded = [Work]()
        let signal = lock.withLock { () -> (@Sendable () -> Void)? in
            discarded = pending.compactMap { $0.id == id ? $0.work : nil }
            pending.removeAll { $0.id == id }
            pendingWakes.remove(id)
            guard let wake else { return nil }
            pending.append((id, {
                #if os(Linux)
                LinuxOverlayHideSync.forget(id)
                #endif
                self.hiddenTimers.removeValue(forKey: id)
                self.hosts.removeValue(forKey: id)?.close()
            }))
            return wake
        }
        withExtendedLifetime(discarded) {}
        signal?()
    }

    @MainActor func drain() {
        guard !draining else { return }
        draining = true
        defer { draining = false }
        // Clear pending wake BEFORE draining the queue so concurrent producers never lose a wake (#2968).
        appWakeGate.clear()
        let work = lock.withLock {
            let work = pending
            pending.removeAll(keepingCapacity: true)
            pendingWakes.removeAll(keepingCapacity: true)
            return work
        }
        #if os(Linux)
        // Snapshot shows first. A lock queued before a show must be installed
        // before the associated output tries to claim its exclusive role.
        LinuxOverlayPump.pollSessionLock()
        #endif
        for item in work { item.work() }
        let now = RuneExecutionContext.hostUptime
        let due = hiddenTimers.compactMap { $0.value.due <= now ? $0.key : nil }
        for id in due { hiddenTimers.removeValue(forKey: id)?.run() }
    }

    @MainActor func finish() {
        appWakeGate.clear()
        let cancelled = lock.withLock {
            let cancelled = pending
            wake = nil
            pendingQuit = nil
            pending.removeAll()
            pendingWakes.removeAll()
            return cancelled
        }
        let retired = hosts
        #if os(Linux)
        LinuxOverlayHideSync.finish()
        #endif
        latestAppearance = nil
        hiddenTimers.removeAll()
        hosts.removeAll()
        for host in retired.values { host.close() }
        withExtendedLifetime(cancelled) {}
    }
}

// Unmapped native surfaces may have no drawable. Render the full-size prewarm
// frame on this same device, preserving the framebuffer for the next native draw.
extension PortableGLRenderer {
    func withOverlayPrewarmTarget(width: Int, height: Int, draw: () throws -> Void) throws {
        try withTemporaryFramebuffer(width: width, height: height) { _, _ in try draw() }
    }

    func withTemporaryFramebuffer<T>(
        width: Int, height: Int, draw: (OpaquePointer, RuneGLPassTarget) throws -> T
    ) throws -> T {
        guard let handle else { throw RenderError("The OpenGL renderer is closed") }
        guard let width = Int32(exactly: width), let height = Int32(exactly: height), width > 0, height > 0 else {
            throw RenderError("Invalid framebuffer dimensions")
        }
        var error = [CChar](repeating: 0, count: 512)
        guard let pass = rune_gl_pass_open(resolver, &error, 512) else {
            throw RenderError(String(decoding: error.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
        }
        defer { rune_gl_pass_close(pass) }
        let previous = rune_gl_draw_framebuffer(handle)
        var target = RuneGLPassTarget()
        guard rune_gl_pass_target(pass, RuneGLPassRGBA8, width, height, 0, &target, &error, 512) != 0 else {
            throw RenderError(String(decoding: error.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
        }
        defer { rune_gl_bind_draw_framebuffer(handle, previous); rune_gl_pass_delete_target(pass, &target) }
        rune_gl_bind_draw_framebuffer(handle, target.framebuffer)
        return try draw(pass, target)
    }
}
#endif
