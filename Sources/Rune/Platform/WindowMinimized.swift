import Foundation
#if os(Linux)
import CRuneLinux
#elseif os(Windows)
import CRuneWin32
#elseif os(macOS)
import AppKit
import CRuneAppKit
#endif

/// Kept separate from request routing. An off-thread query must not wait
/// for a turn on the window thread, even while the UI is joining a worker.
final class WindowMinimizedState: @unchecked Sendable {
    typealias Query = @Sendable () -> Bool?
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var shown = false
    private var panel = false
    private var cacheOnlyOffMain = false
    private var cached: Bool?
    private var live: Query?
    private weak var observer: AnyObject?
    #if os(macOS)
    // Only AppKit windows set cacheOnlyOffMain. The zero sentinel leaves a
    // non-AppKit provider's existing background query behavior untouched.
    private let snapshot: UnsafeMutablePointer<UInt8> = {
        let storage = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        storage.initialize(to: 1)
        return storage
    }()
    deinit {
        snapshot.deinitialize(count: 1)
        snapshot.deallocate()
    }
    #endif

    private func publish(_ value: Bool?) {
        cached = value
        #if os(macOS)
        let raw: UInt8
        if !shown { raw = 1 }
        else if panel { raw = 2 }
        else if !cacheOnlyOffMain { raw = 0 }
        else { raw = value.map { $0 ? 3 : 2 } ?? 1 }
        rune_minimized_cache_store(snapshot, raw)
        #endif
    }

    func install(shown: Bool, panel: Bool = false, cacheOnlyOffMain: Bool = false,
                 initial: Bool? = nil, observer: AnyObject? = nil, query: @escaping Query) {
        let previous = lock.withLock {
            let old = live
            generation &+= 1
            self.shown = shown
            self.panel = panel
            self.cacheOnlyOffMain = cacheOnlyOffMain
            self.observer = observer
            live = query
            publish(shown ? initial : nil)
            return old
        }
        withExtendedLifetime(previous) {}
    }

    fileprivate func observed(_ value: Bool, by source: AnyObject) {
        lock.withLock {
            guard shown && !panel && observer === source else { return }
            publish(value)
        }
    }

    func setShown(_ value: Bool) {
        let refresh = lock.withLock {
            guard shown != value else { return false }
            generation &+= 1
            shown = value
            publish(nil)
            return value && cacheOnlyOffMain
        }
        if refresh { _ = query() }
    }

    func clear() {
        let previous = lock.withLock {
            let old = live
            generation &+= 1
            shown = false
            live = nil
            observer = nil
            panel = false
            publish(nil)
            return old
        }
        withExtendedLifetime(previous) {}
    }

    func query() -> Bool? {
        #if os(macOS)
        query(onMain: Thread.isMainThread)
        #else
        query(onMain: true)
        #endif
    }

    func query(onMain: Bool) -> Bool? {
        #if os(macOS)
        if !onMain {
            switch rune_minimized_cache_load(snapshot) {
            case 1: return nil
            case 2: return false
            case 3: return true
            default: break
            }
        }
        #endif
        lock.lock()
        guard shown else { lock.unlock(); return nil }
        if panel { lock.unlock(); return false }
        if cacheOnlyOffMain && !onMain {
            let result = cached
            lock.unlock()
            return result
        }
        let source = live
        let ticket = generation
        lock.unlock()
        let current = source?()
        return lock.withLock {
            guard shown, ticket == generation else { return nil }
            // A failed live read returns unknown to the caller. Workers
            // retain the last observation until an explicit hide or release.
            if let current { publish(current) }
            return current
        }
    }
}

extension WindowHandle {
    /// True for a minimized desktop window and false for a restored one.
    /// Hidden, closed, uncreated and unsupported windows (including Wayland)
    /// return nil. AppKit worker threads read the last main-thread observation.
    public var isMinimized: Bool? { minimizedState.query() }

    #if os(Windows) || os(Linux)
    func installMinimizedQuery(for window: OpaquePointer, shown: Bool) {
        #if os(Windows)
        let raw = UInt(bitPattern: rune_win_hwnd(window))
        minimizedState.install(shown: shown) {
            let result = rune_win_query_minimized(raw)
            return result < 0 ? nil : result > 0
        }
        #else
        var native = RuneLinuxNativeHandles()
        guard rune_linux_native_handles(window, &native) != 0,
              native.surface == nil, let xid = UInt32(exactly: native.xid), xid != 0 else {
            minimizedState.clear()
            return
        }
        minimizedState.install(shown: shown) {
            let result = rune_linux_query_minimized(xid)
            return result < 0 ? nil : result > 0
        }
        #endif
    }
    #elseif os(macOS)
    @MainActor func installMinimizedQuery(for window: NSWindow) {
        let observations = MiniaturizationObservers(window, state: minimizedState,
            miniaturize: NSWindow.didMiniaturizeNotification,
            deminiaturize: NSWindow.didDeminiaturizeNotification)
        let read: @MainActor @Sendable () -> Bool? = { [weak window] in window?.isMiniaturized }
        minimizedState.install(shown: isVisible, panel: window is NSPanel,
                               cacheOnlyOffMain: true, initial: window.isMiniaturized,
                               observer: observations) {
            withExtendedLifetime(observations) { MainActor.assumeIsolated { read() } }
        }
    }
    #endif
}

#if os(macOS) || os(Linux) || os(Windows)
/// Consume the value carried by each notification without consulting a
/// potentially closing window. A replaced window's callback cannot update
/// the state now owned by its replacement.
final class MiniaturizationObservers: @unchecked Sendable {
    private let center: NotificationCenter
    private var observations: [NSObjectProtocol] = []

    init(_ window: AnyObject, state: WindowMinimizedState,
         miniaturize: Notification.Name, deminiaturize: Notification.Name,
         center: NotificationCenter = .default) {
        self.center = center
        observations = [(miniaturize, true), (deminiaturize, false)].map { name, minimized in
            center.addObserver(forName: name, object: window, queue: nil) { [weak state, weak self] _ in
                guard let self else { return }
                state?.observed(minimized, by: self)
            }
        }
    }

    deinit {
        for observation in observations { center.removeObserver(observation) }
    }
}
#endif
