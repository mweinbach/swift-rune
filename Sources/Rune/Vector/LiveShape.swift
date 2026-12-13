import Foundation
import RuneMotion

/// Thread-safe revision signal for a canvas backed by externally owned data.
/// Updating the revision wakes subscribed windows without scheduling layout.
public final class LiveRev: Sendable {
    let source = LiveSource(initial: .zero)
    public init() {}
    public func get() -> UInt64 { source.readSnapshot().seq }
    @discardableResult public func bump() -> UInt64 { source.bump() }
    public func subscribe(_ wake: LiveWake) -> LiveSubscription { source.subscribe(wake) }
}

/// Latest-wins geometry. A writer constructs its next value outside the
/// critical section and publishes a complete snapshot to every reader.
public final class LiveShape: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Shape
    private var spare = Shape()
    private var revision: UInt64 = 0
    let source = LiveSource(initial: .zero)

    public init(_ initial: Shape = Shape()) { current = initial }

    public func get() -> Shape { lock.withLock { current } }
    public var rev: UInt64 { lock.withLock { revision } }

    internal var retainedBytes: Int {
        // Sample the two references atomically. Traversing a complex path
        // must not block the producer for the duration of a memo sweep.
        let shapes = lock.withLock { (current, spare) }
        var size = VisualFootprint()
        size.add(VisualFootprint.objectHeader)
        size.add(MemoryLayout<(Shape, Shape, UInt64, LiveSource, NSLock)>.stride)
        size.add(shapes.0.retainedBytes)
        size.add(shapes.1.retainedBytes)
        return size.bytes
    }

    @discardableResult
    public func readInto(_ destination: inout Shape) -> UInt64 {
        lock.withLock {
            destination = current
            return revision
        }
    }

    @discardableResult
    public func set(_ value: Shape) -> Bool {
        let changed = lock.withLock {
            let changed = current != value
            var recycled = changed ? current : value
            if changed {
                current = value
                revision &+= 1
            }
            if recycled.ops.capacity >= spare.ops.capacity {
                recycled.clear()
                spare = recycled
            }
            return changed
        }
        if changed { source.bump() }
        return changed
    }

    @discardableResult
    public func update(_ build: (Shape) -> Shape) -> Bool {
        let buffer = lock.withLock {
            defer { spare = Shape() }
            return spare
        }
        return set(build(buffer))
    }

    public func subscribe(_ wake: LiveWake) -> LiveSubscription { source.subscribe(wake) }
}
