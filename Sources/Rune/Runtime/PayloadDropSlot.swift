/// A single payload type lives inline. Only targets that accept multiple
/// concrete types need a table, shared by value until a builder mutates it.
internal enum PayloadDropSlot {
    typealias Entry = (type: ObjectIdentifier, handler: PayloadDropHandler)
    case none
    case untyped(PayloadDropHandler)
    case typed(ObjectIdentifier, PayloadDropHandler)
    case multiple([Entry])

    var hasDrop: Bool {
        if case .none = self { return false }
        return true
    }

    func handler(for type: ObjectIdentifier) -> PayloadDropHandler? {
        switch self {
        case .none: return nil
        case .untyped(let fn): return fn
        case .typed(let id, let fn): return id == type ? fn : nil
        case .multiple(let entries): return entries.first { $0.type == type }?.handler
        }
    }

    mutating func setUntyped(_ handler: PayloadDropHandler) {
        // Replacing a handler must not widen an existing typed target.
        switch self {
        case .none, .untyped: self = .untyped(handler)
        case .typed(let id, _): self = .typed(id, handler)
        case .multiple(let entries): self = .multiple(entries.map { ($0.type, handler) })
        }
    }

    mutating func insert(_ type: ObjectIdentifier, _ handler: PayloadDropHandler) {
        switch self {
        case .none, .untyped: self = .typed(type, handler)
        case .typed(let id, let old):
            self = id == type ? .typed(type, handler) : .multiple([(id, old), (type, handler)])
        case .multiple(var entries):
            if let i = entries.firstIndex(where: { $0.type == type }) {
                entries[i].handler = handler
            } else {
                entries.append((type, handler))
            }
            self = .multiple(entries)
        }
    }

    var extraHeapBytes: Int {
        guard case .multiple(let entries) = self else { return 0 }
        return entries.capacity * MemoryLayout<Entry>.stride
    }

    func mapHandlers(_ body: (PayloadDropHandler) -> PayloadDropHandler) -> Self {
        switch self {
        case .none: return .none
        case .untyped(let fn): return .untyped(body(fn))
        case .typed(let id, let fn): return .typed(id, body(fn))
        case .multiple(let entries): return .multiple(entries.map { ($0.type, body($0.handler)) })
        }
    }

    /// A fresh memo probe may recreate callbacks. A reusable mounted handler
    /// also needs identical callback identities, including registration order.
    func matches(_ other: Self, identity: Bool) -> Bool {
        switch (self, other) {
        case (.none, .none): return true
        case let (.untyped(a), .untyped(b)): return !identity || a === b
        case let (.typed(x, a), .typed(y, b)): return x == y && (!identity || a === b)
        case let (.multiple(a), .multiple(b)):
            return a.count == b.count && zip(a, b).allSatisfy { x, y in
                x.type == y.type && (!identity || x.handler === y.handler)
            }
        default: return false
        }
    }
}

extension ElColdData {
    func matchesAppDrop(_ other: ElColdData<State>, identity: Bool) -> Bool {
        guard !runtimeExtras.isEmpty || !other.runtimeExtras.isEmpty else { return true }
        let key = AppDropSpec<State>.extraKey
        let current = runtimeExtras[key] as? AppDropSpec<State>
        let previous = other.runtimeExtras[key] as? AppDropSpec<State>
        switch (current, previous) {
        case (nil, nil): return true
        case let (.some(a), .some(b)):
            guard (a.accepts == nil) == (b.accepts == nil), (a.onHover == nil) == (b.onHover == nil) else {
                return false
            }
            // Predicate and hover closures carry no stable identity after a cold copy.
            if identity && (a.accepts != nil || a.onHover != nil) { return false }
            return a.drops.matches(b.drops, identity: identity)
        default: return false
        }
    }
}
