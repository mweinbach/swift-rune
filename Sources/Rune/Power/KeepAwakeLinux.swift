import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif
#if canImport(Dispatch)
import Dispatch
#endif

// =============================================================================
// Linux keep-awake backends (`platform/idle_inhibit/wayland.rs`, `idle_inhibit/x11.rs`,
// commit `38695c064`)
// =============================================================================

// MARK: - Wayland (`idle_inhibit/wayland.rs`)

/// Host-supplied Wayland seam for one window's `wl_surface`, reusing the existing
/// ``WaylandIdleInhibitWire`` / ``WaylandIdleInhibitSurface`` machinery
/// (`SharedGlobals::create_idle_inhibitor`).
///
/// `create` calls `zwp_idle_inhibit_manager_v1.create_inhibitor(wl_surface)` (lazily binding the
/// manager) and returns the `zwp_idle_inhibitor_v1` proxy, or `nil` when the compositor does not
/// advertise the manager or the display is dead. Neither `create_inhibitor` nor `destroy` is
/// double-buffered surface state, so `flush` (no `wl_surface.commit`) is enough. Holds must be
/// released strictly before the native window (and its `wl_surface`) drops.
public final class KeepAwakeWaylandSurface {
    public let hasManager: () -> Bool
    public let create: () -> UnsafeMutableRawPointer?
    public let destroy: (UnsafeMutableRawPointer) -> Void
    public let flush: () -> Void

    public init(
        hasManager: @escaping () -> Bool,
        create: @escaping () -> UnsafeMutableRawPointer?,
        destroy: @escaping (UnsafeMutableRawPointer) -> Void,
        flush: @escaping () -> Void
    ) {
        self.hasManager = hasManager
        self.create = create
        self.destroy = destroy
        self.flush = flush
    }
}

/// ``WaylandIdleInhibitWire`` adapter over a ``KeepAwakeWaylandSurface``.
internal struct KeepAwakeWaylandWire: WaylandIdleInhibitWire {
    let surface: KeepAwakeWaylandSurface

    mutating func hasIdleInhibitManager() -> Bool { surface.hasManager() }
    mutating func createInhibitor() -> UnsafeMutableRawPointer? { surface.create() }
    mutating func destroyInhibitor(_ inhibitor: UnsafeMutableRawPointer) { surface.destroy(inhibitor) }
    mutating func flush() { surface.flush() }
}

/// RAII wrapper around one window surface's `zwp_idle_inhibitor_v1` (`WaylandGuard`).
public final class WaylandKeepAwakeHold: KeepAwakeHold {
    private var wire: KeepAwakeWaylandWire
    private var inhibit: WaylandIdleInhibitSurface<KeepAwakeWaylandWire>

    private init(wire: KeepAwakeWaylandWire, inhibit: WaylandIdleInhibitSurface<KeepAwakeWaylandWire>) {
        self.wire = wire
        self.inhibit = inhibit
    }

    /// Creates the inhibitor and flushes (`WaylandGuard::acquire`).
    public static func acquire(_ surface: KeepAwakeWaylandSurface) -> Result<WaylandKeepAwakeHold, KeepAwakeError> {
        var wire = KeepAwakeWaylandWire(surface: surface)
        let inhibit = WaylandIdleInhibitSurface(inhibitIdle: true, wire: &wire)
        guard inhibit.hasLiveInhibitor else {
            return .failure(KeepAwakeError("compositor does not advertise zwp_idle_inhibit_manager_v1"))
        }
        wire.flush()
        return .success(WaylandKeepAwakeHold(wire: wire, inhibit: inhibit))
    }

    /// Whether the `zwp_idle_inhibitor_v1` is still live.
    public var isActive: Bool { inhibit.hasLiveInhibitor }

    public func release() {
        if inhibit.end(wire: &wire) {
            wire.flush()
        }
    }

    deinit { release() }
}

// MARK: - X11 D-Bus `org.freedesktop.ScreenSaver` (`idle_inhibit/x11.rs`)

#if canImport(Dispatch)
/// Shared X11 screen-saver inhibitor: one refcounted hold per process, applied over D-Bus on a
/// background worker so D-Bus I/O never blocks the UI thread (`x11::SharedWorker`).
///
/// Bursty toggles coalesce so only the latest desired state runs over D-Bus. Fails soft (logged
/// once) when the session bus or `org.freedesktop.ScreenSaver` is unavailable.
public final class X11ScreenSaverInhibitor: @unchecked Sendable {
    /// D-Bus transport seam: `inhibit` returns the cookie (or `nil`), `uninhibit` releases it.
    public struct Transport: Sendable {
        public var inhibit: @Sendable (_ app: String, _ reason: String) -> UInt32?
        public var uninhibit: @Sendable (_ cookie: UInt32) -> Void

        public init(
            inhibit: @escaping @Sendable (_ app: String, _ reason: String) -> UInt32?,
            uninhibit: @escaping @Sendable (_ cookie: UInt32) -> Void
        ) {
            self.inhibit = inhibit
            self.uninhibit = uninhibit
        }
    }

    private enum Cmd {
        case inhibit(app: String, reason: String)
        case uninhibit
    }

    private let lock = NSLock()
    private var pending: Cmd?
    private var draining = false
    private var activeCookie: UInt32?
    private var loggedFailure = false
    private let transport: Transport
    private let queue = DispatchQueue(label: "rune-idle-inhibit")
    private var app = "rune"
    private var reason = KeepAwake.defaultReason
    private var refCount: KeepAwakeRefCount!

    public init(transport: Transport) {
        self.transport = transport
        self.refCount = KeepAwakeRefCount(
            engage: { [weak self] in
                guard let self else { return false }
                self.post(.inhibit(app: self.currentApp, reason: self.currentReason))
                return true
            },
            disengage: { [weak self] in self?.post(.uninhibit) }
        )
    }

    private var currentApp: String { lock.withLock { app } }
    private var currentReason: String { lock.withLock { reason } }

    /// Live holds across all X11 windows.
    public var count: Int { refCount.count }
    /// Cookie returned by the last successful `Inhibit`.
    public var cookie: UInt32? { lock.withLock { activeCookie } }

    /// Contributes one reference (`X11Guard::acquire`).
    public func acquire(app: String, reason: String) -> Result<any KeepAwakeHold, KeepAwakeError> {
        lock.withLock {
            if refCount.count == 0 {
                self.app = app.isEmpty ? "rune" : app
                self.reason = reason.isEmpty ? KeepAwake.defaultReason : reason
            }
        }
        return refCount.acquire()
    }

    /// Blocks until queued D-Bus work has run (tests).
    public func waitUntilIdle() {
        queue.sync {}
    }

    private func post(_ cmd: Cmd) {
        let schedule: Bool = lock.withLock {
            pending = cmd
            if draining { return false }
            draining = true
            return true
        }
        if schedule {
            queue.async { [self] in drain() }
        }
    }

    private func drain() {
        while true {
            let next: Cmd? = lock.withLock {
                let cmd = pending
                pending = nil
                if cmd == nil { draining = false }
                return cmd
            }
            guard let cmd = next else { return }
            switch cmd {
            case .inhibit(let app, let reason):
                if lock.withLock({ activeCookie != nil }) { continue }
                if let cookie = transport.inhibit(app, reason) {
                    lock.withLock { activeCookie = cookie }
                } else {
                    let first: Bool = lock.withLock {
                        defer { loggedFailure = true }
                        return !loggedFailure
                    }
                    if first {
                        FileHandle.standardError.write(Data("rune: keep_awake unavailable: org.freedesktop.ScreenSaver D-Bus service unavailable\n".utf8))
                    }
                }
            case .uninhibit:
                if let cookie = lock.withLock({ () -> UInt32? in
                    defer { activeCookie = nil }
                    return activeCookie
                }) {
                    transport.uninhibit(cookie)
                }
            }
        }
    }
}

#endif

#if os(Linux) || os(macOS)
/// Minimal `libdbus-1` client loaded with `dlopen` (no link-time dependency), holding one private
/// session-bus connection for the process. ScreenSaver inhibitions are tied to the calling
/// connection, so it stays open for the process lifetime. On macOS this only compiles (no
/// `libdbus-1.so.3`), and every call fails soft.
public final class ScreenSaverDBus: @unchecked Sendable {
    public static let destination = "org.freedesktop.ScreenSaver"
    public static let primaryPath = "/org/freedesktop/ScreenSaver"
    public static let fallbackPath = "/ScreenSaver"
    public static let interface = "org.freedesktop.ScreenSaver"
    /// `RPC_TIMEOUT` (5 s).
    public static let timeoutMs: Int32 = 5_000

    private typealias ThreadsInit = @convention(c) () -> UInt32
    private typealias BusGet = @convention(c) (Int32, UnsafeMutableRawPointer?) -> OpaquePointer?
    private typealias SetExitOnDisconnect = @convention(c) (OpaquePointer, UInt32) -> Void
    private typealias NewMethodCall = @convention(c) (
        UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>
    ) -> OpaquePointer?
    private typealias IterInitAppend = @convention(c) (OpaquePointer, UnsafeMutableRawPointer) -> Void
    private typealias IterAppendBasic = @convention(c) (UnsafeMutableRawPointer, Int32, UnsafeRawPointer) -> UInt32
    private typealias SendBlocking = @convention(c) (OpaquePointer, OpaquePointer, Int32, UnsafeMutableRawPointer?) -> OpaquePointer?
    private typealias IterInit = @convention(c) (OpaquePointer, UnsafeMutableRawPointer) -> UInt32
    private typealias IterArgType = @convention(c) (UnsafeMutableRawPointer) -> Int32
    private typealias IterGetBasic = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Void
    private typealias MessageUnref = @convention(c) (OpaquePointer) -> Void

    private struct API {
        let busGet: BusGet
        let setExitOnDisconnect: SetExitOnDisconnect
        let newMethodCall: NewMethodCall
        let iterInitAppend: IterInitAppend
        let iterAppendBasic: IterAppendBasic
        let sendBlocking: SendBlocking
        let iterInit: IterInit
        let iterArgType: IterArgType
        let iterGetBasic: IterGetBasic
        let messageUnref: MessageUnref
    }

    private static let typeString: Int32 = 115 // 's'
    private static let typeUInt32: Int32 = 117 // 'u'
    private static let busSession: Int32 = 0 // DBUS_BUS_SESSION
    /// Generous storage for the opaque `DBusMessageIter` (72 bytes on LP64).
    private static let iterBytes = 256

    private let lock = NSLock()
    private var api: API?
    private var loaded = false
    private var connection: OpaquePointer?
    private var path = ScreenSaverDBus.primaryPath

    public init() {}

    /// Transport for ``X11ScreenSaverInhibitor``.
    public var transport: X11ScreenSaverInhibitor.Transport {
        X11ScreenSaverInhibitor.Transport(
            inhibit: { [self] app, reason in inhibit(app: app, reason: reason) },
            uninhibit: { [self] cookie in uninhibit(cookie) }
        )
    }

    private static func load() -> API? {
        var handle: UnsafeMutableRawPointer?
        for name in ["libdbus-1.so.3", "libdbus-1.so"] {
            handle = dlopen(name, RTLD_NOW | RTLD_LOCAL)
            if handle != nil { break }
        }
        guard let handle else { return nil }
        func sym<T>(_ name: String, _ type: T.Type) -> T? {
            guard let raw = dlsym(handle, name) else { return nil }
            return unsafeBitCast(raw, to: type)
        }
        guard let threadsInit = sym("dbus_threads_init_default", ThreadsInit.self),
              let busGet = sym("dbus_bus_get_private", BusGet.self),
              let setExit = sym("dbus_connection_set_exit_on_disconnect", SetExitOnDisconnect.self),
              let newCall = sym("dbus_message_new_method_call", NewMethodCall.self),
              let initAppend = sym("dbus_message_iter_init_append", IterInitAppend.self),
              let appendBasic = sym("dbus_message_iter_append_basic", IterAppendBasic.self),
              let send = sym("dbus_connection_send_with_reply_and_block", SendBlocking.self),
              let iterInit = sym("dbus_message_iter_init", IterInit.self),
              let argType = sym("dbus_message_iter_get_arg_type", IterArgType.self),
              let getBasic = sym("dbus_message_iter_get_basic", IterGetBasic.self),
              let unref = sym("dbus_message_unref", MessageUnref.self)
        else { return nil }
        _ = threadsInit()
        return API(
            busGet: busGet, setExitOnDisconnect: setExit, newMethodCall: newCall,
            iterInitAppend: initAppend, iterAppendBasic: appendBasic, sendBlocking: send,
            iterInit: iterInit, iterArgType: argType, iterGetBasic: getBasic, messageUnref: unref
        )
    }

    private func session() -> (API, OpaquePointer)? {
        if !loaded {
            loaded = true
            api = Self.load()
        }
        guard let api else { return nil }
        if connection == nil, let conn = api.busGet(Self.busSession, nil) {
            api.setExitOnDisconnect(conn, 0)
            connection = conn
        }
        guard let connection else { return nil }
        return (api, connection)
    }

    /// Sends `method` with string/uint32 `args` to `path`, returning the reply's first `u` arg.
    private func call(
        _ api: API, _ conn: OpaquePointer, path: String, method: String,
        strings: [String], uint32: UInt32?
    ) -> (ok: Bool, value: UInt32?) {
        guard let msg = Self.destination.withCString({ dest in
            path.withCString { p in
                Self.interface.withCString { iface in
                    method.withCString { m in api.newMethodCall(dest, p, iface, m) }
                }
            }
        }) else { return (false, nil) }
        defer { api.messageUnref(msg) }
        let iter = UnsafeMutableRawPointer.allocate(byteCount: Self.iterBytes, alignment: 16)
        defer { iter.deallocate() }
        api.iterInitAppend(msg, iter)
        for string in strings {
            let ok = string.withCString { cstr -> UInt32 in
                var ptr: UnsafePointer<CChar>? = cstr
                return withUnsafePointer(to: &ptr) { api.iterAppendBasic(iter, Self.typeString, UnsafeRawPointer($0)) }
            }
            if ok == 0 { return (false, nil) }
        }
        if var value = uint32 {
            let ok = withUnsafePointer(to: &value) { api.iterAppendBasic(iter, Self.typeUInt32, UnsafeRawPointer($0)) }
            if ok == 0 { return (false, nil) }
        }
        guard let reply = api.sendBlocking(conn, msg, Self.timeoutMs, nil) else { return (false, nil) }
        defer { api.messageUnref(reply) }
        let readIter = UnsafeMutableRawPointer.allocate(byteCount: Self.iterBytes, alignment: 16)
        defer { readIter.deallocate() }
        guard api.iterInit(reply, readIter) != 0, api.iterArgType(readIter) == Self.typeUInt32 else {
            return (true, nil)
        }
        var out: UInt32 = 0
        withUnsafeMutablePointer(to: &out) { api.iterGetBasic(readIter, UnsafeMutableRawPointer($0)) }
        return (true, out)
    }

    /// `Inhibit(app, reason)` on `/org/freedesktop/ScreenSaver`, falling back to `/ScreenSaver`.
    public func inhibit(app: String, reason: String) -> UInt32? {
        lock.withLock {
            guard let live = session() else { return nil }
            let (api, conn) = live
            if let cookie = call(api, conn, path: path, method: "Inhibit", strings: [app, reason], uint32: nil).value {
                return cookie
            }
            if path == Self.primaryPath,
               let cookie = call(api, conn, path: Self.fallbackPath, method: "Inhibit", strings: [app, reason], uint32: nil).value {
                path = Self.fallbackPath
                return cookie
            }
            return nil
        }
    }

    /// `UnInhibit(cookie)`.
    public func uninhibit(_ cookie: UInt32) {
        lock.withLock {
            guard let live = session() else { return }
            let (api, conn) = live
            _ = call(api, conn, path: path, method: "UnInhibit", strings: [], uint32: cookie)
        }
    }
}
#endif

#if os(Linux)
/// Linux backend: Wayland windows bind `zwp_idle_inhibitor_v1` on their surface; other (X11)
/// windows share the D-Bus `org.freedesktop.ScreenSaver` inhibitor (`acquire_platform`).
public struct LinuxKeepAwakeBackend: KeepAwakeBackend {
    /// Process-wide X11 inhibitor over the real session bus.
    public static let x11 = X11ScreenSaverInhibitor(transport: ScreenSaverDBus().transport)

    public init() {}

    public func acquire(_ request: KeepAwakeRequest) -> Result<any KeepAwakeHold, KeepAwakeError> {
        switch request.surface {
        case .wayland(let surface):
            return WaylandKeepAwakeHold.acquire(surface).map { $0 as any KeepAwakeHold }
        case .window:
            return Self.x11.acquire(app: request.appId, reason: request.reason)
        }
    }
}
#endif

#if os(Linux) && canImport(CRuneLinux) && canImport(Dispatch)
import CRuneLinux

/// Independent queues let a delayed session bus reply coexist with a live
/// logind system assertion. Only the matching queue ever sees the native handle.
final class LinuxSleepInhibitor: @unchecked Sendable {
    struct Transport: Sendable {
        let acquire: @Sendable (KeepAwakeScope, String, String) -> OpaquePointer?
        let release: @Sendable (OpaquePointer) -> Void

        static let native = Self(acquire: { scope, app, reason in
            guard !app.utf8.contains(0), !reason.utf8.contains(0) else { return nil }
            return rune_linux_sleep_hold_acquire(scope == .display, app, reason)
        }, release: { rune_linux_sleep_hold_release($0) })
    }

    private static let system = LinuxSleepInhibitor(.system)
    private static let display = LinuxSleepInhibitor(.display)

    static func shared(_ scope: KeepAwakeScope) -> LinuxSleepInhibitor {
        scope == .display ? display : system
    }

    private enum Command {
        case acquire(app: String, reason: String)
        case release
    }

    private let scope: KeepAwakeScope
    private let transport: Transport
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var state = KeepAwake.RefCountState.idle
    private var pending: Command?
    private var draining = false

    // Only touched on the serial D-Bus queue.
    private var active: OpaquePointer?
    private var loggedFailure = false

    init(_ scope: KeepAwakeScope, transport: Transport = .native) {
        self.scope = scope
        self.transport = transport
        self.queue = DispatchQueue(label: "rune.keep-awake.\(scope)")
    }

    var count: Int { lock.withLock { state.count } }

    func acquire(app: String, reason: String) -> KeepAwakeGuard {
        lock.withLock {
            if KeepAwake.stepRefCount(state: &state, event: .acquire).contains(.engage) {
                let app = app.trimmingCharacters(in: .whitespacesAndNewlines)
                let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
                let fallback = scope == .system ? "Keeping system awake" : KeepAwake.defaultReason
                postLocked(.acquire(app: app.isEmpty ? "rune" : app, reason: reason.isEmpty ? fallback : reason))
            }
        }
        return KeepAwakeGuard(scope) { [self] in
            lock.withLock {
                if KeepAwake.stepRefCount(state: &state, event: .release).contains(.disengage) {
                    postLocked(.release)
                }
            }
        }
    }

    // Posting under the same lock as the first / last reference prevents a
    // concurrent acquisition and release from reversing their order.
    private func postLocked(_ command: Command) {
        pending = command
        if draining { return }
        draining = true
        queue.async { [self] in drain() }
    }

    private func drain() {
        while true {
            let command = lock.withLock {
                defer { pending = nil }
                if pending == nil { draining = false }
                return pending
            }
            guard let command else { return }
            switch command {
            case .acquire(let app, let reason):
                guard active == nil else { continue }
                active = transport.acquire(scope, app, reason)
                if active == nil, !loggedFailure {
                    loggedFailure = true
                    let primary = scope == .system ? "org.freedesktop.login1" : "org.freedesktop.ScreenSaver"
                    RuneStandardIO.error("rune: keep_awake (\(scope)) unavailable: " +
                                         "\(primary) and org.freedesktop.portal.Inhibit D-Bus services unavailable\n")
                }
            case .release:
                if let active { transport.release(active) }
                active = nil
            }
        }
    }

    func waitUntilIdle() { queue.sync {} }
}
#endif
