import Foundation

/// Compiled pipeline states are reusable even after their source library is
/// discarded. Give other windows time to request related specializations.
enum ShaderCachePurge: Equatable {
    case clean
    case compiled(at: ContinuousClock.Instant)

    enum Event {
        case compiled(ContinuousClock.Instant)
        case activeTrim(ContinuousClock.Instant)
        case release
    }
    enum Effect { case keep, dropLocal, purge }

    mutating func step(_ event: Event) -> Effect {
        switch event {
        case .compiled(let time):
            self = .compiled(at: time)
            return .keep
        case .activeTrim(let time):
            guard case .compiled(let last) = self else { return .dropLocal }
            guard time - last >= .seconds(5) else { return .keep }
        case .release: break
        }
        self = .clean
        return .purge
    }
}

/// Only active trimming needs an exclusive turn. In particular, never make
/// the UI thread wait for a compiler worker. No driver callback runs under
/// the mutable state lock or the device registry lock.
final class ShaderBuildGate: @unchecked Sendable {
    #if os(WASI)
    private let lock = NSLock()
    #else
    private let lock = NSCondition()
    #endif
    private var state = ShaderCachePurge.clean
    private var builders = 0
    private var trimming = false

    var canStartBuild: Bool { lock.withLock { !trimming } }

    func withBuild<T>(at time: ContinuousClock.Instant? = nil,
                      _ build: () throws -> T) rethrows -> T {
        lock.lock()
        #if !os(WASI)
        while trimming { lock.wait() }
        #endif
        builders += 1
        lock.unlock()
        var completed = false
        defer {
            lock.withLock {
                if completed { _ = state.step(.compiled(time ?? .now)) }
                builders -= 1
            }
        }
        let result = try build()
        completed = true
        return result
    }

    @discardableResult
    func trim(at now: ContinuousClock.Instant, _ apply: (ShaderCachePurge.Effect) -> Void) -> Bool {
        let action: ShaderCachePurge.Effect? = lock.withLock {
            guard !trimming, builders == 0 else { return nil }
            trimming = true
            return state.step(.activeTrim(now))
        }
        guard let action else { return false }
        defer {
            lock.withLock {
                trimming = false
                #if !os(WASI)
                lock.broadcast()
                #endif
            }
        }
        apply(action)
        return true
    }

    /// An explicit release changes the module cache generation. A worker
    /// finishing afterward starts a new quiet period.
    func release() { lock.withLock { _ = state.step(.release) } }
}
