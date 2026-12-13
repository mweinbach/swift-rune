/// The SDL display is shared. Each window owns its own activation binding,
/// observes a single close and contributes at most one blocker to app quit.
final class WaylandFlashGroup {
    private var blocking = Set<ObjectIdentifier>()
    private var pending: PendingQuit?
    var hasDeferredQuit: Bool { pending != nil }

    func update(_ window: AnyObject, blocking wait: Bool) {
        let id = ObjectIdentifier(window)
        if wait { blocking.insert(id) } else { blocking.remove(id) }
    }

    func deferQuit(_ request: PendingQuit, unless bypass: Bool) -> Bool {
        guard !bypass, !request.reason.isSessionEnd else {
            pending = nil
            return false
        }
        guard !blocking.isEmpty || pending != nil else { return false }
        if pending == nil { pending = request } else { pending?.merge(request) }
        return true
    }

    func takeIfReady() -> PendingQuit? {
        guard blocking.isEmpty else { return nil }
        defer { pending = nil }
        return pending
    }
}

enum WaylandFlashReply {
    case waiting, bound, unsupported, token(String), synced, failed
}

protocol WaylandFlashWire {
    mutating func discover(window: UInt32) -> Bool
    mutating func requestToken() -> Bool
    mutating func activateAndSync(_ token: String) -> Bool
    mutating func poll() -> WaylandFlashReply
    mutating func cancel()
    mutating func destroy()
}

final class WaylandFlashWindow<Wire: WaylandFlashWire> {
    private enum Binding { case unbound, discovering, ready, unavailable }
    private var binding = Binding.unbound
    private var wire: Wire
    private var window: UInt32 = 0
    private var blocking = false
    private(set) var machine = WaylandFlash()
    private(set) var closePending = false
    var group: WaylandFlashGroup?

    init(_ wire: Wire) { self.wire = wire }
    deinit { close() }

    private func report() {
        guard machine.blocksClose != blocking else { return }
        blocking = machine.blocksClose
        group?.update(self, blocking: blocking)
    }

    private func apply(_ event: WaylandFlash.Event) {
        for effect in machine.step(event) {
            switch effect {
            case let .beginRegistry(id):
                binding = .discovering
                if !wire.discover(window: window) {
                    apply(.failed(id))
                    binding = .unavailable
                }
            case .destroyRegistry:
                wire.destroy()
                binding = .unbound
            case let .requestToken(id):
                if !wire.requestToken() { apply(.failed(id)) }
            case let .activateAndSync(id, token):
                if !wire.activateAndSync(token) { apply(.failed(id)) }
            case .destroyToken, .destroySync:
                wire.cancel()
            case .clearSync:
                break // wl_callback.done released the proxy.
            }
        }
        report()
    }

    func request(window: UInt32, wait: Duration, now: Double) {
        guard !closePending, group?.hasDeferredQuit != true else { return }
        self.window = window
        // Reuse a discovery in progress. A completed discovery belongs to
        // the new request, so do not dispatch the replaced token first.
        if binding == .discovering { poll(now: now, replacing: true) }
        switch binding {
        case .unavailable: return
        case .ready: apply(.start(canRequest: true, wait: wait, now: now))
        case .discovering, .unbound: apply(.startWhileBinding(wait: wait, now: now))
        }
    }

    func poll(now: Double, replacing: Bool = false) {
        guard let id = machine.attempt else { return }
        switch wire.poll() {
        case .waiting: break
        case .bound:
            binding = .ready
            if replacing {
                // Transfer ownership to the bound slot, retaining the latch.
                _ = machine.step(.cancel)
                report()
            } else {
                apply(.registryDone(supported: true, now: now))
            }
        case .unsupported:
            apply(.registryDone(supported: false, now: now))
            binding = .unavailable
        case .token(let token): apply(.tokenDone(id, token: token))
        case .synced: apply(.syncDone(id))
        case .failed:
            let discovering = binding == .discovering
            apply(.failed(id))
            if discovering { binding = .unavailable }
        }
        if machine.isPending { apply(.tick(now: now)) }
    }

    func shown() { apply(.shown) }
    func cancel() { apply(.cancel) }

    func deferClose(shown: Bool, bypass: Bool) -> Bool {
        guard !bypass, shown, machine.blocksClose else {
            closePending = false
            cancel()
            return false
        }
        closePending = true
        return true
    }

    func takeCloseIfReady() -> Bool {
        guard closePending, !machine.blocksClose else { return false }
        closePending = false
        return true
    }

    func unmap() {
        cancel()
        wire.destroy()
        if binding != .unavailable { binding = .unbound }
    }

    func close() {
        closePending = false
        unmap()
    }
}

#if os(Linux)
import CRuneLinux

struct LinuxFlashWire: WaylandFlashWire {
    private var handle: OpaquePointer?

    mutating func discover(window: UInt32) -> Bool {
        handle = rune_linux_flash_create(window)
        return handle != nil && rune_linux_flash_discover(handle)
    }

    func requestToken() -> Bool { rune_linux_flash_request(handle) }
    func activateAndSync(_ token: String) -> Bool { rune_linux_flash_activate(handle, token) }

    func poll() -> WaylandFlashReply {
        var value: UnsafePointer<CChar>?
        switch Int(rune_linux_flash_poll(handle, &value)) {
        case RuneFlashWaiting: return .waiting
        case RuneFlashBound: return .bound
        case RuneFlashUnsupported: return .unsupported
        case RuneFlashToken: return .token(value.map { String(cString: $0) } ?? "")
        case RuneFlashSynced: return .synced
        default: return .failed
        }
    }

    func cancel() { rune_linux_flash_cancel(handle) }

    mutating func destroy() {
        rune_linux_flash_destroy(handle)
        handle = nil
    }
}
#endif
