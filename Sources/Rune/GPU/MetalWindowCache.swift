import Foundation

/// The layer supplied to an embedded renderer can move between hosts at any
/// time. Only cache the two common, constant-depth paths. Even there the
/// delegate's window must be checked on each frame to detect reparenting.
final class MetalWindowCache<Layer: AnyObject, Delegate: AnyObject, Window: AnyObject>: @unchecked Sendable {
    private final class Entry {
        let usesParent: Bool
        weak var parent: Layer?
        weak var delegate: Delegate?
        weak var window: Window?
        let supportsOcclusion: Bool

        init(parent: Layer?, delegate: Delegate, window: Window, supportsOcclusion: Bool) {
            usesParent = parent != nil
            self.parent = parent
            self.delegate = delegate
            self.window = window
            self.supportsOcclusion = supportsOcclusion
        }
    }

    // Configuration may invalidate a cache from outside the main thread.
    // No window, layer or delegate methods may execute with this lock held.
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var entry: Entry?

    func invalidate() {
        lock.withLock {
            generation &+= 1
            entry = nil
        }
    }

    @MainActor
    func occluded(
        _ layer: Layer, parent: (Layer) -> Layer?, delegate: (Layer) -> Delegate?,
        hasWindow: (Delegate) -> Bool, window: (Delegate) -> Window?,
        supportsOcclusion: (Window) -> Bool, isOccluded: (Window) -> Bool
    ) -> Bool {
        let (expected, snapshot) = lock.withLock { (generation, entry) }
        let own = delegate(layer)
        if let snapshot, let view = snapshot.delegate, let previous = snapshot.window {
            let matches: Bool
            if snapshot.usesParent {
                if own == nil, let container = snapshot.parent, parent(layer) === container {
                    matches = delegate(container) === view
                } else {
                    matches = false
                }
            } else {
                matches = own === view && parent(layer) == nil
            }
            if matches, window(view) === previous {
                return snapshot.supportsOcclusion && isOccluded(previous)
            }
        }

        var next: Entry?
        defer {
            lock.withLock {
                if expected == generation { entry = next }
            }
        }
        var cursor: Layer? = layer
        var depth = 0
        while let current = cursor {
            if let view = depth == 0 ? own : delegate(current), hasWindow(view) {
                // A detached view must not inherit a farther ancestor's window.
                guard let resolved = window(view) else { return false }
                let responds = supportsOcclusion(resolved)
                if (depth == 0 && parent(layer) == nil) || (depth == 1 && own == nil) {
                    next = Entry(parent: depth == 0 ? nil : current, delegate: view,
                                 window: resolved, supportsOcclusion: responds)
                }
                return responds && isOccluded(resolved)
            }
            cursor = parent(current)
            depth += 1
        }
        return false
    }
}
