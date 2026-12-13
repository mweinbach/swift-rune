// The single-instance transport and the desktop event loop meet here. An accepted
// launch stays pending until a shown app window serves it. If the loop ends first,
// a new process claims the old instance and receives the original arguments, working
// directory, and activation token (upstream 239089f70).
import Foundation
#if os(Windows) || os(Linux)
import Synchronization
#endif

final class InstanceLaunches: @unchecked Sendable {
    static let shared = InstanceLaunches()

    private struct Launch {
        let at: TimeInterval
        let handoff: InstanceHandoff
    }

    private let lock = NSLock()
    private let now: @Sendable () -> TimeInterval
    private let quitting: @Sendable () -> Bool
    private let restart: @Sendable (InstanceHandoff) -> Void
    private var pending = [Launch]()
    private var exited = false
    // A compositor token has a lifetime independent of the launch receipt. A
    // URL hook may open a new window after the receiving window has served it.
    private var handedToken: (at: TimeInterval, value: String)?
    #if os(Windows) || os(Linux)
    private let waiting = Atomic(false)
    #endif

    init(now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         quitting: @escaping @Sendable () -> Bool = { QuitLifecycle.isQuitting },
         restartHandoff: @escaping @Sendable (InstanceHandoff) -> Void = {
             RelaunchController.spawnHanded($0)
         }) {
        self.now = now
        self.quitting = quitting
        self.restart = restartHandoff
    }

    /// String-argument form kept for callers that only track arguments.
    convenience init(now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                     quitting: @escaping @Sendable () -> Bool = { QuitLifecycle.isQuitting },
                     restart: @escaping @Sendable ([String]) -> Void) {
        self.init(now: now, quitting: quitting, restartHandoff: { restart($0.lossyArguments) })
    }

    var loopExited: Bool { lock.withLock { exited } }
    var launchesWaiting: Bool {
        #if os(Windows) || os(Linux)
        waiting.load(ordering: .acquiring)
        #else
        lock.withLock { !pending.isEmpty }
        #endif
    }

    func started() {
        lock.withLock { exited = false }
    }

    func keepToken(_ token: String?) {
        guard let token, !token.isEmpty else { return }
        lock.withLock { handedToken = (now(), token) }
    }

    private var unexpiredToken: String? {
        guard let handedToken, now() < handedToken.at + 20 else { return nil }
        return handedToken.value
    }

    var tokenWaiting: Bool { lock.withLock { unexpiredToken != nil } }

    func takeToken() -> String? {
        lock.withLock {
            defer { handedToken = nil }
            return unexpiredToken
        }
    }

    func receive(_ arguments: [String], deliver: ([String]) -> Bool) {
        receive(InstanceHandoff(args: arguments.map { OSString($0) })) { deliver($0.lossyArguments) }
    }

    func receive(_ handoff: InstanceHandoff, deliver: (InstanceHandoff) -> Bool) {
        let shouldRestart = lock.withLock {
            if exited || quitting() { return true }
            let time = now()
            if let oldest = pending.first, time - oldest.at >= 5 {
                pending.removeAll { time - $0.at >= 5 }
            }
            if let token = handoff.token, !token.isEmpty { handedToken = (time, token) }
            pending.append(Launch(at: time, handoff: handoff))
            #if os(Windows) || os(Linux)
            waiting.store(true, ordering: .releasing)
            #endif
            return false
        }
        if shouldRestart {
            restart(handoff)
        } else if !deliver(handoff) {
            ended()
        }
    }

    func served() {
        lock.withLock { clearPending() }
    }

    private func clearPending() {
        pending.removeAll(keepingCapacity: true)
        #if os(Windows) || os(Linux)
        waiting.store(false, ordering: .releasing)
        #endif
    }

    func ended() {
        let launches = lock.withLock {
            exited = true
            let time = now()
            let recent = pending.filter { time - $0.at < 5 }
            clearPending()
            return recent
        }
        for launch in launches { restart(launch.handoff) }
    }
}
