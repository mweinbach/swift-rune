import Foundation

/// The callback is immutable after publication. An exclusive builder can disarm
/// it before publishing, provided no other owner still holds the guard.
internal final class FrameRelease: @unchecked Sendable {
    private var action: (@Sendable () -> Void)?

    init(_ action: @escaping @Sendable () -> Void) { self.action = action }
    deinit { action?() }

    static func disarmIfUnique(_ slot: inout FrameRelease?) {
        if isKnownUniquelyReferenced(&slot) { slot?.action = nil }
    }

    static func replace(_ slot: inout FrameRelease?, _ action: @escaping @Sendable () -> Void) {
        disarmIfUnique(&slot)
        slot = FrameRelease(action)
    }
}

/// Class-backed publications may have several immutable metadata views.
/// They share one release hook. Discard a superseded hook off the lock:
/// destroying its captures can itself call a producer or publish a frame.
internal final class FrameReleaseSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var token: FrameRelease?

    var isArmed: Bool { lock.withLock { token != nil } }

    func take() -> FrameRelease? {
        lock.withLock {
            defer { token = nil }
            return token
        }
    }

    func attach(_ next: FrameRelease) {
        var previous = lock.withLock {
            let previous = token
            token = next
            return previous
        }
        FrameRelease.disarmIfUnique(&previous)
    }
}
