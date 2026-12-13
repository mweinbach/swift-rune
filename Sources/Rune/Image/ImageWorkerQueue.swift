#if !os(WASI)
import Foundation

/// A decoder pool limits its own active turns independently of the shared
/// native task threads. Jobs retain only their weak delivery tickets.
final class ImageWorkerQueue: @unchecked Sendable {
    typealias Spawn = @Sendable (String, @escaping @Sendable () -> Void) throws -> Void
    private struct Job {
        let run: @Sendable () throws -> Void
        let unavailable: @Sendable () -> Void
    }

    private let lock = NSLock()
    private let name: String
    private let label: String
    private let spawn: Spawn
    private var pending = QueueDeque<Job>()
    private var active = 0
    let capacity: Int

    static let lottie = ImageWorkerQueue(name: "rune-lottie", label: "lottie background")

    init(
        name: String = "rune-images",
        label: String = "image decode",
        capacity: Int = min(IMAGE_DECODERS, max(1, ProcessInfo.processInfo.activeProcessorCount)),
        spawn: @escaping Spawn = { try RuneTask.spawnPooled(name: $0, work: $1) }
    ) {
        self.name = name
        self.label = label
        self.capacity = max(1, capacity)
        self.spawn = spawn
    }

    var activeCount: Int { lock.withLock { active } }

    @discardableResult
    func enqueue(
        _ run: @escaping @Sendable () throws -> Void,
        unavailable: @escaping @Sendable () -> Void = {}
    ) -> Bool {
        let start = lock.withLock {
            pending.pushBack(Job(run: run, unavailable: unavailable))
            guard active < capacity else { return false }
            active += 1
            return true
        }
        return !start || launch(replacement: false)
    }

    /// No user callback runs under the queue lock. If concurrent spawns all
    /// fail, the last one must settle *all* pending handles, including jobs
    /// queued while an earlier attempt was in flight.
    private func launch(replacement: Bool) -> Bool {
        do {
            try spawn(name) { [self] in drain() }
            return true
        } catch {
            var abandoned = QueueDeque<Job>()
            let hasWorker = lock.withLock {
                active -= 1
                if active == 0 { swap(&pending, &abandoned) }
                return active > 0
            }
            let operation = replacement ? "respawn" : "start"
            Diagnostic.emit(
                .image, hasWorker && !replacement ? .degraded : .error, .imageWorkerUnavailable,
                message: "\(label) worker could not \(operation): \(error)"
            )
            while let job = abandoned.popFront() { job.unavailable() }
            return hasWorker
        }
    }

    private func drain() {
        while true {
            let next: Job? = lock.withLock {
                let item = pending.popFront()
                if item == nil { active -= 1 }
                return item
            }
            guard let next else { return }
            do { try next.run() }
            catch {
                let retry = lock.withLock {
                    if pending.isEmpty { active -= 1; return false }
                    return true
                }
                if retry { _ = launch(replacement: true) }
                return
            }
        }
    }
}
#endif
