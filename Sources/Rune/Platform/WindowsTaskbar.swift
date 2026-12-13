import Foundation
#if os(Windows)
import CRuneWin32
#endif

/// A shell button can be recreated by Explorer even while updates are queued. Preserve the
/// actual baseline through coalescing, and start from empty after a recreation.
internal struct TaskbarDelta: Equatable {
    private(set) var before: TaskbarState
    private(set) var state: TaskbarState

    init(before: TaskbarState?, state: TaskbarState) {
        self.before = before ?? TaskbarState()
        self.state = state
    }

    mutating func replace(before expected: TaskbarState?, state next: TaskbarState) {
        if expected != state { before = expected ?? TaskbarState() }
        state = next
    }

    var progressChanged: Bool { before.progress != state.progress }
    var badgeChanged: Bool {
        before.badgeCount != state.badgeCount || before.badgeDescription != state.badgeDescription
    }
}

#if os(Windows)
final class WindowsTaskbar: @unchecked Sendable {
    private let lock = NSLock()
    private var window: UnsafeMutableRawPointer?
    private var lastState: TaskbarState?

    init(window: UnsafeMutableRawPointer?) {
        self.window = window
    }

    func set(_ state: TaskbarState) {
        lock.withLock {
            guard window != nil, (lastState ?? TaskbarState()) != state else { return }
            Worker.shared.submit(self, before: lastState, state: state)
            lastState = state
        }
    }

    func reapply() {
        lock.withLock {
            guard window != nil, let lastState, lastState != TaskbarState() else { return }
            Worker.shared.submit(self, before: nil, state: lastState)
        }
    }

    func close() {
        lock.withLock { window = nil }
    }

    private func apply(_ delta: TaskbarDelta, worker: OpaquePointer) {
        guard delta.badgeChanged || delta.progressChanged, let window = lock.withLock({ self.window }) else { return }
        let flag: Int32 = switch delta.state.progress {
        case .none: 0
        case .busy: 1
        case .paused: 2
        case .error: 3
        }
        let description = delta.badgeChanged ? Array(delta.state.badgeDescription.utf16) + [0] : []
        _ = description.withUnsafeBufferPointer {
            rune_win_taskbar_apply(worker, window, delta.progressChanged ? 1 : 0, flag,
                                   delta.badgeChanged ? 1 : 0, delta.state.badgeCount, $0.baseAddress)
        }
    }

    /// ITaskbarList3 belongs to one COM apartment. A dispatch queue can change threads
    /// between jobs, so keep it and the DPI-specific badge icons on one worker thread.
    private final class Worker: @unchecked Sendable {
        static let shared = Worker()
        private struct Job {
            let owner: WindowsTaskbar
            var delta: TaskbarDelta
        }
        private let condition = NSCondition()
        private var running = false
        private var pending: [ObjectIdentifier: Job] = [:]

        func submit(_ owner: WindowsTaskbar, before: TaskbarState?, state: TaskbarState) {
            let key = ObjectIdentifier(owner)
            condition.lock()
            if pending[key] != nil {
                pending[key]?.delta.replace(before: before, state: state)
            } else {
                pending[key] = Job(owner: owner, delta: TaskbarDelta(before: before, state: state))
            }
            let start = !running
            running = true
            condition.signal()
            condition.unlock()
            if start { Thread.detachNewThread { [self] in run() } }
        }

        private func take() -> [Job] {
            condition.lock()
            defer { condition.unlock() }
            let deadline = Date(timeIntervalSinceNow: 30)
            while pending.isEmpty && condition.wait(until: deadline) {}
            guard !pending.isEmpty else {
                running = false
                return []
            }
            return Array(pending.keys.prefix(64)).compactMap { pending.removeValue(forKey: $0) }
        }

        private func run() {
            Thread.current.name = "rune-taskbar"
            var native: OpaquePointer?
            defer { if let native { rune_win_taskbar_close(native) } }
            while true {
                let jobs = take()
                if jobs.isEmpty { return }
                if native == nil { native = rune_win_taskbar_open() }
                guard let native else { continue }
                for job in jobs { job.owner.apply(job.delta, worker: native) }
            }
        }
    }
}
#endif
