import Foundation
import RuneMotion

// MARK: - scrollWatchState (`crates/rune/src/runtime/scroll/watch.rs`)

/// Scroll callback context available during `El.onScrollOffset` execution
/// (`rune::runtime::scroll::watch::ScrollWatchState`).
public struct ScrollWatchState: Sendable, Equatable {
    public var active: Bool
    public var scrolled: Bool
    public var instant: Bool
    public var now: Double

    public init(active: Bool = false, scrolled: Bool = false, instant: Bool = false, now: Double = 0.0) {
        self.active = active
        self.scrolled = scrolled
        self.instant = instant
        self.now = now
    }
}

internal enum ScrollWatchTLS {
    @TaskLocal static var current = ScrollWatchState()
}

/// Returns whether the caller is currently inside an `onScrollOffset` notification and whether
/// a user/direct scroll caused the offset change since the last notification.
public func scrollWatchState() -> ScrollWatchState {
    ScrollWatchTLS.current
}

private enum ScrollOffsetTokenAllocator {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var counter: UInt64 = 1

    static func next() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        let out = counter
        counter &+= 1
        if counter == 0 { counter = 1 }
        return out
    }
}

@usableFromInline
internal func allocateScrollOffsetHandlerToken() -> UInt64 {
    ScrollOffsetTokenAllocator.next()
}

/// Normal observers and native chrome subscribe independently. A new
/// scrollbar should not re-notify an unchanged observer, or vice versa.
internal struct ScrollWatchBinding {
    var observerToken: UInt64 = 0
    var chrome: ScrollChromeWatch?
}

internal final class ScrollChromeWatch {
    weak var driver: AnyObject?
    var told: ScrollPos?

    func accept(_ position: ScrollPos, from owner: AnyObject, byHand: Bool) -> Bool? {
        guard owner !== driver || !ScrollWatch.sameGeometry(told, position) else { return nil }
        let scrolled = byHand && ScrollWatch.moved(from: told?.offset64, to: position)
        driver = owner
        told = position
        return scrolled
    }
}

internal extension Runtime {
    func pruneScrollWatches() {
        for path in scrollWatchBindings.keys where nodeByPath[path] == nil {
            scrollWatchBindings[path] = nil
            lastScrollObserverOffsets[path] = nil
            lastScrollOffsetReports[path] = nil
            scrollMovedByHand.remove(path)
        }
    }

    /// Marks `path` as moved by user/direct scroll since the last `onScrollOffset` delivery.
    /// An explicit scrollToWithHand reports a direct source while releasing hover
    /// through its glide. Only gesture-driven motion extends the wheel hover deadline.
    func markScrollMovedByHand(path: String, source: ScrollSource = .direct, at now: Double? = nil,
                               trackHover: Bool = true) {
        if source == .direct || source == .momentum { slice2State.userDirectScrolls.insert(path) }
        if trackHover, source == .direct || source == .momentum {
            armHandScroll(path: path, at: now ?? nowClock())
        }
        noteScrollSource(source, path: path)
        if let current = scrollOffsets[path]?.y { rearmReleasedBottom(path: path, at: current) }
        scrollMovedByHand.insert(path)
    }

    /// Returns `true` when `token` differs from the previously notified scroll handler on `path`
    /// (`watch.rs::new_handler`).
    func consumeNewScrollOffsetHandlerToken(path: String, token: UInt64) -> Bool {
        guard token != 0 else { return false }
        if scrollWatchBindings[path]?.observerToken != token {
            scrollWatchBindings[path, default: ScrollWatchBinding()].observerToken = token
            return true
        }
        return false
    }

    func takeScrollHand(path: String) -> Bool {
        // Sampled motion records only the lanes that actually moved. A
        // completed hand lane must not claim later programmatic steps.
        scrollMovedByHand.remove(path) != nil
    }

    /// Invokes `handler(pos)` under `scrollWatchState()` indicating `active = true`, whether
    /// `path` moved by hand since the previous delivery, whether the commit was instant/settled,
    /// and the current scene animation clock `now`.
    func dispatchScrollOffsetWithWatch(
        path: String,
        pos: ScrollPos,
        instant: Bool = false,
        now: Double = 0.0,
        byHand suppliedHand: Bool? = nil,
        handler: (ScrollPos) -> Void
    ) {
        let byHand = suppliedHand ?? takeScrollHand(path: path)
        let prev = lastScrollObserverOffsets[path]
        lastScrollObserverOffsets[path] = pos.offset64
        let scrolled = byHand && ScrollWatch.moved(from: prev, to: pos)
        ScrollWatchTLS.$current.withValue(ScrollWatchState(active: true, scrolled: scrolled, instant: instant, now: now)) {
            handler(pos)
        }
    }
}
