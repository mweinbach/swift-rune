import Foundation

/// Windows observe the same player independently of its public state-change
/// callback. A surface must not keep a closed window (or its Runtime) alive.
internal final class VideoWindowWakes: @unchecked Sendable {
    private struct Observer {
        weak var target: Waker?
    }

    private let lock = NSLock()
    private var windows: [Observer] = []
    private let direct = WakerSlot()

    func register(_ observer: Waker) {
        lock.withLock {
            windows.removeAll { $0.target == nil }
            if !windows.contains(where: { $0.target === observer }) {
                windows.append(Observer(target: observer))
            }
        }
    }

    var canWait: Bool {
        direct.current != nil || lock.withLock { windows.contains { $0.target != nil } }
    }

    func set(_ callback: @escaping @Sendable () -> Void) { direct.set(callback) }

    func wake() {
        let live = lock.withLock { windows.compactMap { $0.target } }
        direct.wake()
        for observer in live { observer.wake() }
    }
}

/// Native Player attachments have a control revision independent of the
/// underlying texture revision. External Swift attachments retain their own
/// scheduling contract through SurfaceVideoAttachment.pull.
internal protocol VideoPresentationControl: SurfaceVideoAttachment {
    var frameWaker: VideoWindowWakes { get }
    var controlGeneration: UInt64 { get }
}
