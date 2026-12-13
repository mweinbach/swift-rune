import Foundation

/// Bridges the Swift Task handle to a pooled synchronous job. Retaining a
/// scheduled timer after cancellation costs only this empty completion box.
final class PooledTaskCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var waiter: CheckedContinuation<Void, Never>?
    private var completed = false
    private var job: (@Sendable () -> Void)?

    private init(_ job: @escaping @Sendable () -> Void) { self.job = job }

    private func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = lock.withLock {
                if completed { return true }
                waiter = continuation
                return false
            }
            if ready { continuation.resume() }
        }
    }

    private func finish(cancel: Bool) {
        let work = lock.withLock {
            defer { job = nil }
            return job
        }
        guard let work else { return }
        if !cancel { work() }
        let continuation = lock.withLock {
            completed = true
            defer { waiter = nil }
            return waiter
        }
        continuation?.resume()
    }

    static func start(name: String, delay: Double? = nil,
                      work: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        let completion = PooledTaskCompletion(work)
        #if os(WASI)
        if let delay {
            guard delay.isFinite else { return Task {} }
            // Wait outside the pool. The Swift executor retains timers
            // across unmount and a cancelled delay never runs its work.
            Task.detached(priority: .userInitiated) {
                await RuneTask.sleep(seconds: delay)
                WebTaskPool.shared.submit(.foreground) { completion.finish(cancel: false) }
            }
        } else {
            WebTaskPool.shared.submit(.foreground) { completion.finish(cancel: false) }
        }
        #else
        do {
            try RuneTaskPool.shared.runAfter(name: name, delaySeconds: delay ?? 0) {
                completion.finish(cancel: false)
            }
        } catch {
            completion.finish(cancel: true)
        }
        #endif
        return Task.detached(priority: .userInitiated) {
            if delay != nil {
                await withTaskCancellationHandler {
                    await completion.wait()
                } onCancel: {
                    completion.finish(cancel: true)
                }
            } else {
                await completion.wait()
            }
        }
    }
}
