import Foundation

/// One system monitor serves the live windows. OS callbacks only enqueue data
/// and signal Wakers. Application handlers run inside their own window turn.
internal final class NetworkWatch: @unchecked Sendable {
    typealias Emit = @Sendable (NetworkStatus) -> Void
    typealias Cancel = () -> Void
    typealias Start = (@escaping Emit) -> Cancel?

    static let shared = NetworkWatch(start: systemMonitor)

    private final class Generation: Sendable {}

    private struct Listener {
        let waker: Waker
        var interested = false
        var pending: [NetworkStatus] = []
    }

    private let lock = NSLock()
    private let start: Start
    private var listeners: [ObjectIdentifier: Listener] = [:]
    private var generation: Generation?
    private var cancel: Cancel?
    private var latest: NetworkStatus?

    init(start: @escaping Start) {
        self.start = start
    }

    private static func systemMonitor(_ emit: @escaping Emit) -> Cancel? {
        #if os(Linux) && canImport(CRuneDesktopServices)
        return LinuxNetworkWatch.start(emit)
        #elseif os(Windows) && canImport(CRuneDesktopServices)
        return WindowsNetworkWatch.start(emit)
        #elseif (os(macOS) || os(iOS)) && canImport(Network)
        return AppleNetworkWatch.start(emit)
        #else
        return nil
        #endif
    }

    /// A host takes ownership of its subscription. Keep the host and user
    /// state out of the watcher's listener table so closing a window unlinks it.
    final class Subscription {
        private let watch: NetworkWatch
        private let eager: Bool
        private var interested = false

        init(watch: NetworkWatch, waker: Waker, eager: Bool) {
            self.watch = watch
            self.eager = eager
            watch.insert(ObjectIdentifier(self), waker: waker)
            if eager { sync(true) }
        }

        func sync(_ needed: Bool) {
            let wanted = eager || needed
            guard interested != wanted else { return }
            interested = wanted
            watch.update(ObjectIdentifier(self), interested: wanted)
        }

        func take() -> [NetworkStatus] { watch.take(ObjectIdentifier(self)) }

        deinit { watch.update(ObjectIdentifier(self), interested: nil) }
    }

    private func insert(_ id: ObjectIdentifier, waker: Waker) {
        let replay = lock.withLock {
            listeners[id] = Listener(waker: waker, pending: latest.map { [$0] } ?? [])
            return latest != nil
        }
        if replay { waker.wake() }
    }

    private func take(_ id: ObjectIdentifier) -> [NetworkStatus] {
        lock.withLock {
            guard let pending = listeners[id]?.pending, !pending.isEmpty else { return [] }
            listeners[id]?.pending = []
            return pending
        }
    }

    private func update(_ id: ObjectIdentifier, interested: Bool?) {
        var begin: Generation?
        var end: Cancel?
        var removed: Listener?
        lock.withLock {
            if let interested { listeners[id]?.interested = interested }
            else { removed = listeners.removeValue(forKey: id) }
            if listeners.values.contains(where: \.interested) {
                if generation == nil {
                    let token = Generation()
                    generation = token
                    begin = token
                }
            } else {
                generation = nil
                latest = nil
                end = cancel
                cancel = nil
            }
        }
        // Construction may synchronously publish a snapshot. Cancellation
        // may wait for callbacks to finish. Neither can run under the lock.
        withExtendedLifetime(removed) { end?() }
        guard let token = begin else { return }
        let stop = start { [weak self] status in self?.publish(status.sanitized(), from: token) }
        let kept = lock.withLock {
            guard generation === token else { return false }
            cancel = stop
            return true
        }
        if !kept { stop?() }
    }

    private func publish(_ status: NetworkStatus, from token: Generation) {
        let wakes = lock.withLock { () -> [Waker] in
            guard generation === token, latest != status else { return [] }
            latest = status
            var wakes: [Waker] = []
            for id in listeners.keys {
                if listeners[id]!.pending.isEmpty { wakes.append(listeners[id]!.waker) }
                listeners[id]!.pending.append(status)
            }
            return wakes
        }
        for wake in wakes { wake.wake() }
    }
}
