import Rune

public extension Headless {
    typealias Notify<Value> = EventHandler<Value, Void>
    typealias OptionalLens<Value> = Lens<Value?>

    /// A reusable field binding. The owner is resolved when a handler runs, so
    /// the same control can follow a selection or an optional editor.
    final class Lens<Value> {
        public typealias Read = (inout StateAccess) -> Value
        public typealias Write = (inout StateAccess, Value) -> Void
        private let read: Read
        private let write: Write

        private init(read: @escaping Read, write: @escaping Write) {
            self.read = read
            self.write = write
        }

        public convenience init<State>(
            get: @escaping (State) -> Value, set: @escaping (inout State, Value) -> Void
        ) {
            self.init(read: { $0.downcast(State.self) { get($0) } }, write: { state, value in
                state.downcast(State.self) { set(&$0, value) }
            })
        }

        public convenience init<State>(_ path: WritableKeyPath<State, Value>) {
            self.init(get: { (s: State) in s[keyPath: path] }, set: { $0[keyPath: path] = $1 })
        }

        public static func fromErased(get: @escaping Read, set: @escaping Write) -> Lens<Value> {
            Lens(read: get, write: set)
        }

        public func ptrEq(_ other: Lens<Value>) -> Bool { self === other }
        public func call(_ state: inout StateAccess) -> Value { read(&state) }

        @discardableResult
        public func call<Result>(
            _ state: inout StateAccess, _ body: (inout Value) throws -> Result
        ) rethrows -> Result {
            var value = read(&state)
            defer { write(&state, value) }
            return try body(&value)
        }

        public func appending<Part>(_ path: WritableKeyPath<Value, Part>) -> Lens<Part> {
            .fromErased(get: { self.read(&$0)[keyPath: path] }, set: { state, part in
                self.call(&state) { $0[keyPath: path] = part }
            })
        }

        internal func value<State>(_ state: State) -> Value {
            var copy = state
            return StateAccess.one(&copy, read)
        }

        @discardableResult
        internal func update<State, Result>(_ state: inout State, _ body: (inout Value) -> Result) -> Result {
            StateAccess.one(&state) { call(&$0, body) }
        }
    }
}

public extension Headless.Lens {
    /// A missing owner or an absent optional slot reads as nil. Writes skip a
    /// slot that a previous callback removed.
    convenience init<Owner, Wrapped>(ifPresent path: WritableKeyPath<Owner, Wrapped?>) where Value == Wrapped? {
        self.init(read: { state in state.cast(Owner.self) { $0[keyPath: path] } ?? nil },
                  write: { state, value in
                      state.cast(Owner.self) { owner in
                          if owner[keyPath: path] != nil { owner[keyPath: path] = value }
                      }
                  })
    }
}
