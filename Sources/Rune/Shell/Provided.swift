import Foundation

/// A stable identity for a value shared by a subtree. Keep the same handle while a value is
/// unchanged and replace it to invalidate memos under the provider, even for equal values.
@dynamicMemberLookup
public final class Provided<Value>: Identifiable {
    public let id: UInt64
    public let value: Value

    public init(_ value: Value) {
        id = ProvidedIdentity.shared.allocate()
        self.value = value
    }

    public func ptrEq(_ other: Provided<Value>) -> Bool { self === other }
    public subscript<Member>(dynamicMember key: KeyPath<Value, Member>) -> Member { value[keyPath: key] }
}

extension Provided: Sendable where Value: Sendable {}

private final class ProvidedIdentity: @unchecked Sendable {
    static let shared = ProvidedIdentity()
    private let lock = NSLock()
    private var next: UInt64 = 1

    func allocate() -> UInt64 {
        lock.withLock {
            defer { next += 1 }
            return next
        }
    }
}

/// Persistent, ordered identities only. A cached dependency must not extend a value's lifetime.
internal final class ProvidedScopeIDs: Equatable, Sendable {
    let parent: ProvidedScopeIDs?
    let id: UInt64

    init(parent: ProvidedScopeIDs?, id: UInt64) {
        self.parent = parent
        self.id = id
    }

    static func == (lhs: ProvidedScopeIDs, rhs: ProvidedScopeIDs) -> Bool {
        var left: ProvidedScopeIDs? = lhs
        var right: ProvidedScopeIDs? = rhs
        while let a = left, let b = right {
            if a === b { return true }
            if a.id != b.id { return false }
            left = a.parent
            right = b.parent
        }
        return left == nil && right == nil
    }
}

internal final class ProvidedScope {
    private let parent: ProvidedScope?
    private let handle: AnyObject
    let ids: ProvidedScopeIDs

    init<Value>(parent: ProvidedScope?, _ value: Provided<Value>) {
        self.parent = parent
        self.handle = value
        self.ids = ProvidedScopeIDs(parent: parent?.ids, id: value.id)
    }

    func lookup<Value>() -> Provided<Value>? {
        var next: ProvidedScope? = self
        while let node = next {
            if let handle = node.handle as? Provided<Value> { return handle }
            next = node.parent
        }
        return nil
    }
}

private final class ActiveProvider {
    var scope: ProvidedScope?

    static var current: ActiveProvider {
        runeExecutionLocal(forKey: "rune.provided", create: ActiveProvider.init)
    }
}

internal func captureProvided() -> ProvidedScope? { ActiveProvider.current.scope }

internal func withProvided<R>(_ scope: ProvidedScope?, _ body: () throws -> R) rethrows -> R {
    guard let scope else { return try body() }
    let active = ActiveProvider.current
    let previous = active.scope
    active.scope = scope
    defer { active.scope = previous }
    return try body()
}

/// The innermost matching value, including while building a deferred virtual row or column.
public func provided<Value>(_ type: Value.Type = Value.self) -> Provided<Value>? {
    captureProvided()?.lookup()
}

public extension Cx {
    /// Scopes a shared value to a subtree. Nested bindings shadow only their own type.
    mutating func provide<Value, R>(
        _ value: Provided<Value>,
        _ build: (inout Self) throws -> R
    ) rethrows -> R {
        let previous = providedScope
        let next = ProvidedScope(parent: previous, value)
        providedScope = next
        defer { providedScope = previous }
        return try withProvided(next) { try build(&self) }
    }

    /// Looks up the nearest binding on this context, including after retyping a sub-view.
    func provided<Value>(_ type: Value.Type = Value.self) -> Provided<Value>? {
        providedScope?.lookup()
    }
}
