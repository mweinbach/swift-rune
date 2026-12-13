import Foundation
#if os(Android)
import CRuneAndroid
#elseif os(Linux) || os(Windows)
import CRuneDesktopServices
#elseif os(macOS)
import Dispatch
#endif

/// Keep this guard for as long as changes should be delivered. A callback
/// can cancel its own subscription without waiting on a platform thread.
public final class ClipboardSubscription: @unchecked Sendable {
    private let lock = NSLock()
    private var unsubscribe: (@Sendable () -> Void)?

    internal init(_ unsubscribe: @escaping @Sendable () -> Void) {
        self.unsubscribe = unsubscribe
    }

    deinit { cancel() }

    public func cancel() {
        let release = lock.withLock {
            defer { unsubscribe = nil }
            return unsubscribe
        }
        release?()
    }

    public var isActive: Bool { lock.withLock { unsubscribe != nil } }
}

/// Compare for inequality because Win32's sequence number wraps. Missing
/// metadata on a push-only backend still represents an event. A failed
/// poll, on the other hand, should preserve the last good sample.
struct ClipboardRevisionTracker {
    private var seeded = false
    private var last: UInt64?

    mutating func seed(_ initial: UInt64?) {
        seeded = true
        last = initial
    }

    mutating func observePush(_ revision: UInt64?) -> Bool {
        guard revision == nil || revision != last else { return false }
        seed(revision)
        return true
    }

    mutating func observePoll(_ revision: UInt64?) -> Bool {
        guard let revision else { return false }
        if !seeded { seed(revision); return false }
        return observePush(revision)
    }
}

private final class ClipboardBackendWatch {
    let initialRevision: UInt64?
    let stop: () -> Void

    init(_ initialRevision: UInt64?, stop: @escaping () -> Void) {
        self.initialRevision = initialRevision
        self.stop = stop
    }
}

/// One fan-out table per in-memory or named board, one shared between all
/// users of the system clipboard. The platform callback carries a session
/// number so late events from an old worker cannot leak into a new listener.
final class ClipboardWatchHub: @unchecked Sendable {
    typealias Callback = @Sendable () -> Void
    private let lock = NSLock()
    private var slots: [(id: UInt64, body: Callback)] = []
    private var nextID: UInt64 = 0
    private var session: UInt64 = 0
    private var backend: ClipboardBackendWatch?
    private var tracker = ClipboardRevisionTracker()
    private var delivering = false
    private var pending = false

    var count: Int { lock.withLock { slots.count } }

    func subscribe(_ body: @escaping Callback, to board: Clipboard) -> ClipboardSubscription {
        let id = lock.withLock {
            nextID &+= 1
            if slots.isEmpty {
                session &+= 1
                if board.kind == .system {
                    backend = makeBackend(board, session: session)
                    if let backend { tracker.seed(backend.initialRevision) }
                }
            }
            slots.append((nextID, body))
            return nextID
        }
        return ClipboardSubscription { [self] in unsubscribe(id) }
    }

    private func unsubscribe(_ id: UInt64) {
        let (removed, closing) = lock.withLock { () -> (Callback?, ClipboardBackendWatch?) in
            guard let index = slots.firstIndex(where: { $0.id == id }) else { return (nil, nil) }
            let removed = slots.remove(at: index).body
            guard slots.isEmpty else { return (removed, nil) }
            let closing = backend
            session &+= 1
            backend = nil
            tracker = ClipboardRevisionTracker()
            pending = false
            return (removed, closing)
        }
        // A captured object can itself own a subscription. Do not destroy
        // closures, remove platform observers or invoke users under the lock.
        withExtendedLifetime(removed) { closing?.stop() }
    }

    /// Re-entrant memory writes coalesce into another pass. Stack depth stays
    /// bounded even when one subscriber writes in reaction to another.
    func memoryChanged() {
        let drain = lock.withLock {
            guard !slots.isEmpty else { return false }
            pending = true
            guard !delivering else { return false }
            delivering = true
            return true
        }
        guard drain else { return }
        while true {
            let snapshot = lock.withLock { () -> [Callback]? in
                guard pending else { delivering = false; return nil }
                pending = false
                return slots.map(\.body)
            }
            guard let snapshot else { break }
            for callback in snapshot { callback() }
        }
    }

    func changed(_ revision: UInt64?, session source: UInt64? = nil, polling: Bool = false) {
        let callbacks = lock.withLock { () -> [Callback] in
            guard !slots.isEmpty, source == nil || session == source else { return [] }
            let notify = polling ? tracker.observePoll(revision) : tracker.observePush(revision)
            return notify ? slots.map(\.body) : []
        }
        for callback in callbacks { callback() }
    }

    private func makeBackend(_ board: Clipboard, session: UInt64) -> ClipboardBackendWatch? {
        #if os(Android)
        rune_android_clipboard_watch(session) { token, revision in
            Clipboard.shared.changes.changed(revision, session: token)
        }
        return ClipboardBackendWatch(Clipboard.revision()) { rune_android_clipboard_unwatch(session) }
        #elseif os(Linux) || os(Windows)
        var initial: UInt64 = 0
        guard let watch = rune_clipboard_watch_start(session, { token, revision in
            Clipboard.shared.changes.changed(revision, session: token)
        }, &initial) else { return nil }
        return ClipboardBackendWatch(initial) { rune_clipboard_watch_stop(watch) }
        #elseif os(macOS)
        let initial = UInt64(exactly: board.changeCount)
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250))
        timer.setEventHandler { [weak self, weak board] in
            guard let board else { return }
            self?.changed(UInt64(exactly: board.changeCount), session: session, polling: true)
        }
        timer.resume()
        return ClipboardBackendWatch(initial) { timer.cancel() }
        #elseif os(iOS)
        let center = NotificationCenter.default
        let names = ["UIPasteboardChangedNotification", "UIPasteboardRemovedNotification"]
        let tokens = names.map { name in
            center.addObserver(forName: Notification.Name(name), object: nil, queue: nil) { [weak self] _ in
                self?.changed(Clipboard.revision(), session: session)
            }
        }
        return ClipboardBackendWatch(Clipboard.revision()) { tokens.forEach(center.removeObserver) }
        #else
        return nil
        #endif
    }
}

extension Clipboard {
    /// Subscribes to native change notifications. The observer does not
    /// request clipboard contents. Deliveries may be on a worker thread.
    public static func onChanged(_ callback: @escaping @Sendable () -> Void) -> ClipboardSubscription {
        shared.onChanged(callback)
    }

    /// Memory boards notify synchronously after a successful revision change,
    /// outside the mutation lock. PRIMARY selection changes are independent.
    public func onChanged(_ callback: @escaping @Sendable () -> Void) -> ClipboardSubscription {
        let board = forwardTarget
        return board.changes.subscribe(callback, to: board)
    }
}

public func clipboardOnChanged(_ callback: @escaping @Sendable () -> Void) -> ClipboardSubscription {
    Clipboard.onChanged(callback)
}
