/// A spatial window managed by the app, such as the visible nodes under a
/// canvas camera. A changed version exchanges keys without re-running the
/// view. Change an item's key to rebuild it, or bind its changing properties
/// using Live values inside `build(_:)`.
///
/// This complements `VirtualItems`, Swift Rune's indexed, vertically
/// windowed source. Both use the same `El.virtualItems(_:)` builder.
public protocol WindowedVirtualItems<State>: AnyObject {
    associatedtype State

    /// A cheap generation counter. Change this whenever `keys()` changes.
    func version() -> UInt64
    /// Desired back-to-front order, with stable item identities.
    func keys() -> [String]
    /// Called when a key enters the window and when the app rebuilds its view.
    func build(_ key: String) -> El<State>
    /// Maximum newly mounted items per frame. Nil mounts every entering key.
    func mountBudget() -> Int?
    /// Finite priorities mount in ascending order. Ties preserve key order.
    func mountPriority(_ key: String) -> Float
}

public extension WindowedVirtualItems {
    func mountBudget() -> Int? { nil }
    func mountPriority(_ key: String) -> Float { 0 }
}

internal struct WindowedItemSource<State> {
    let identity: ObjectIdentifier
    let version: () -> UInt64
    let keys: () -> [String]
    let build: (String) -> El<State>
    let budget: () -> Int?
    let priority: (String) -> Float

    func map<Parent>(_ transform: @escaping (El<State>) -> El<Parent>) -> WindowedItemSource<Parent> {
        WindowedItemSource<Parent>(identity: identity, version: version, keys: keys,
            build: { transform(build($0)) }, budget: budget, priority: priority)
    }
}

extension AnyVirtualItems {
    public convenience init<Source: WindowedVirtualItems>(_ source: Source) where Source.State == State {
        let scope = captureProvided()
        let window = WindowedItemSource<State>(
            identity: ObjectIdentifier(source), version: source.version, keys: source.keys,
            build: { key in withProvided(scope) { source.build(key) } },
            budget: source.mountBudget, priority: source.mountPriority
        )
        self.init(window: window)
    }
}

extension El {
    public func virtualItems<Source: WindowedVirtualItems>(_ source: Source) -> Self where Source.State == State {
        virtualItems(AnyVirtualItems(source))
    }
}
