import Foundation
#if os(Windows) || os(Linux)
import Synchronization
#endif

/// A browser host installs one fetch callback on its Swift reactor. URLs
/// selected before installation wait in order, without blocking layout.
public enum OnDemandFonts {
    public typealias FetchHook = @Sendable (String) -> Void
    static let shared = OnDemandFontRegistry()

    public static func setFetcher(_ hook: @escaping FetchHook) {
        shared.setFetcher(hook)
    }

    /// Returns whether glyph coverage or the fallback family list grew.
    @discardableResult
    public static func completeLoad(_ url: String, bytes: [UInt8]) -> Bool {
        completeLoad(url, data: Data(bytes))
    }

    @discardableResult
    public static func completeLoad(_ url: String, data: Data) -> Bool {
        shared.completeLoad(url, data: data)
    }

    public static func failLoad(_ url: String) {
        shared.failLoad(url)
    }
}

/// The shaping path reads the version and the idle flag without copying the
/// registered faces. Provider calls, decoding and callbacks run outside the
/// registry lock so synchronous fetchers can register additional rules.
final class OnDemandFontRegistry: @unchecked Sendable {
    typealias FetchHook = OnDemandFonts.FetchHook

    private let lock = NSLock()
    private var state = OnDemandFontState()
    private var fetcher: FetchHook?
    private var version: UInt64 = 0

    #if os(Windows) || os(Linux)
    private let published = Atomic<UInt64>(0)
    private let idle = Atomic<Bool>(false)
    var epoch: UInt64 { published.load(ordering: .acquiring) }
    var hasIdle: Bool { idle.load(ordering: .acquiring) }
    #else
    var epoch: UInt64 { lock.withLock { version } }
    var hasIdle: Bool { lock.withLock { state.hasIdle } }
    #endif

    private func publish(changed: Bool) {
        if changed { version &+= 1 }
        #if os(Windows) || os(Linux)
        idle.store(state.hasIdle, ordering: .releasing)
        if changed { published.store(version, ordering: .releasing) }
        #endif
    }

    var fallbackFamilies: [String] { lock.withLock { state.fallbackFamilies } }

    func isAdditive(_ url: String) -> Bool {
        lock.withLock { state.isAdditive(url) }
    }

    func status(of url: String) -> OnDemandFontState.Status? {
        lock.withLock { state.status(of: url) }
    }

    @discardableResult
    func register(_ font: LazyFont) -> Bool {
        lock.withLock {
            let before = state.fallbackFamilies.count
            let added = state.register(font)
            publish(changed: added || before != state.fallbackFamilies.count)
            return added
        }
    }

    func setFetcher(_ hook: @escaping FetchHook) {
        let queued = lock.withLock {
            fetcher = hook
            return state.drain()
        }
        for url in queued { hook(url) }
    }

    @discardableResult
    func completeLoad(_ url: String, data: Data) -> Bool {
        let additive = isAdditive(url)
        let result = commitFont(data, additive: additive)
        guard !result.families.isEmpty else {
            failLoad(url)
            return false
        }
        return markLoaded(url, families: result.families) || result.added
    }

    @discardableResult
    func markLoaded(_ url: String, families: [String]) -> Bool {
        lock.withLock {
            let grew = state.markLoaded(url, families: families)
            publish(changed: grew)
            return grew
        }
    }

    func failLoad(_ url: String) {
        lock.withLock {
            state.markFailed(url)
            publish(changed: false)
        }
    }

    /// Match on a copy, then acquire each URL once under the lock. Slots
    /// never move, so registrations during a lookup cannot retarget a URL.
    func request(_ matchingSlots: (OnDemandFontState) -> [Int]) {
        guard hasIdle else { return }
        let slots = matchingSlots(lock.withLock { state })
        guard !slots.isEmpty else { return }
        let (hook, urls) = lock.withLock {
            var urls = [String]()
            for slot in slots {
                guard let url = state.markLoading(slot) else { continue }
                if fetcher == nil { state.queue(url) }
                else { urls.append(url) }
            }
            publish(changed: false)
            return (fetcher, urls)
        }
        if let hook {
            for url in urls { hook(url) }
        }
    }
}
