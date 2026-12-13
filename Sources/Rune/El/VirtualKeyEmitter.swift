// A key can be borrowed for a single comparison. The UTF-8 path lets the
// producer format it on the stack and avoids a temporary String when keys
// match. A newly accepted identity has the same storage and escaping rules
// as any Swift row key.
internal enum VirtualRowKeySource<State> {
    case value((State, Int) -> String)
    case emit((State, Int, (String) -> Void) -> Void)
    case utf8((State, Int, (UnsafeBufferPointer<UInt8>) -> Void) -> Void)

    func provided(_ scope: ProvidedScope) -> Self {
        switch self {
        case let .value(key):
            .value { state, i in withProvided(scope) { key(state, i) } }
        case let .emit(key):
            .emit { state, i, emit in withProvided(scope) { key(state, i, emit) } }
        case let .utf8(key):
            .utf8 { state, i, emit in withProvided(scope) { key(state, i, emit) } }
        }
    }

    func lifted<Parent>(_ child: @escaping () -> State?) -> VirtualRowKeySource<Parent> {
        switch self {
        case let .value(key):
            .value { _, i in child().map { key($0, i) } ?? "vrow-\(i)" }
        case let .emit(key):
            .emit { _, i, emit in
                guard let state = child() else { emit("vrow-\(i)"); return }
                key(state, i, emit)
            }
        case let .utf8(key):
            .utf8 { _, i, emit in
                guard let state = child() else {
                    var fallback = "vrow-\(i)"
                    fallback.withUTF8(emit)
                    return
                }
                key(state, i, emit)
            }
        }
    }

    func raw(_ state: State, _ index: Int) -> String {
        switch self {
        case let .value(key): return key(state, index)
        case let .emit(key):
            var result = ""
            key(state, index) { result = $0 }
            return result
        case let .utf8(key):
            var result = ""
            key(state, index) { result = String(decoding: $0, as: UTF8.self) }
            return result
        }
    }

    /// Return nil for a match or the spelling the runtime should store.
    func read(_ state: State, _ index: Int, byteExact: Bool, matching expected: String?) -> String? {
        func stored(_ authored: String) -> String? {
            let id = VirtualRowKeyEncoding.storageKey(authored, byteExact: byteExact)
            return expected == id ? nil : id
        }
        switch self {
        case let .value(key):
            return stored(key(state, index))
        case let .emit(key):
            var result: String? = expected == "" ? nil : ""
            key(state, index) { result = stored($0) }
            return result
        case let .utf8(key):
            var result: String? = expected == "" ? nil : ""
            key(state, index) { bytes in
                if let expected, expected.utf8.elementsEqual(bytes), !bytes.contains(0x7e) {
                    result = nil
                } else {
                    result = stored(String(decoding: bytes, as: UTF8.self))
                }
            }
            return result
        }
    }
}

extension VirtualRowSource {
    func storageKey(_ state: State, _ index: Int, matching expected: String? = nil) -> String? {
        keySource.read(state, index, byteExact: byteExactKeys, matching: expected)
    }

    /// Scan the prefix without allocating an array on an unchanged commit.
    /// On the first difference, preserve the prefix and collect the suffix
    /// in one pass. Each key callback sees the same state snapshot.
    func changedKeys(_ state: State, previous: [String]?) -> [String]? {
        var result: [String]?
        if previous?.count != count {
            result = []
            result?.reserveCapacity(count)
        }
        for index in 0..<count {
            let expected = result == nil ? previous?[index] : nil
            guard let key = storageKey(state, index, matching: expected) else { continue }
            if result == nil, let previous {
                result = []
                result?.reserveCapacity(count)
                result?.append(contentsOf: previous.prefix(index))
            }
            result?.append(key)
        }
        return result
    }
}

extension El {
    /// Build an indexed virtual list with keys emitted synchronously by the
    /// callback. Emit once per row. An omitted key defaults to the empty
    /// string and the final emission wins if a callback emits more than once.
    public func virtualRowsKeyWith(
        count: Int, estimatedRowHeight: Float, byteExactKeys: Bool = false,
        key: @escaping (State, Int, (String) -> Void) -> Void,
        build: @escaping (State, Int) -> El<State>
    ) -> Self {
        virtualRowsEmitting(count, estimatedRowHeight, byteExactKeys, .emit(key)) {
            VirtualRowContent(build($0, $1))
        }
    }

    public func virtualRowsKeyWith(
        _ count: Int, _ estimatedRowHeight: Float,
        key: @escaping (State, Int, (String) -> Void) -> Void,
        build: @escaping (State, Int) -> El<State>
    ) -> Self {
        virtualRowsKeyWith(count: count, estimatedRowHeight: estimatedRowHeight, key: key, build: build)
    }

    public func virtualRowsKeyWithErased(
        count: Int, estimatedRowHeight: Float, byteExactKeys: Bool = false,
        key: @escaping (StateRef, Int, (String) -> Void) -> Void,
        build: @escaping (StateRef, Int) -> El<State>
    ) -> Self {
        virtualRowsKeyWith(count: count, estimatedRowHeight: estimatedRowHeight, byteExactKeys: byteExactKeys,
                           key: { key(StateRef($0), $1, $2) }, build: { build(StateRef($0), $1) })
    }

    /// Supply a temporary UTF-8 buffer. Its storage only needs to remain
    /// valid while calling the emitter. Invalid UTF-8 uses Swift's usual
    /// replacement characters.
    public func virtualRowsKeyWith(
        count: Int, estimatedRowHeight: Float, byteExactKeys: Bool = false,
        keyUTF8: @escaping (State, Int, (UnsafeBufferPointer<UInt8>) -> Void) -> Void,
        build: @escaping (State, Int) -> El<State>
    ) -> Self {
        virtualRowsEmitting(count, estimatedRowHeight, byteExactKeys, .utf8(keyUTF8)) {
            VirtualRowContent(build($0, $1))
        }
    }

    package func virtualRowsKeyWith(
        count: Int, estimatedRowHeight: Float,
        keyUTF8: @escaping (State, Int, (UnsafeBufferPointer<UInt8>) -> Void) -> Void,
        buildContent: @escaping (State, Int) -> VirtualRowContent<State>
    ) -> Self {
        virtualRowsEmitting(count, estimatedRowHeight, false, .utf8(keyUTF8), buildContent)
    }

    private func virtualRowsEmitting(
        _ count: Int, _ estimate: Float, _ exact: Bool, _ keys: VirtualRowKeySource<State>,
        _ content: @escaping (State, Int) -> VirtualRowContent<State>
    ) -> Self {
        var copy = self
        copy.virtualRowsSource = VirtualRowSource(count: count, byteExactKeys: exact,
                                                  keySource: keys, buildContent: content)
        copy.virtualAxis = .vertical
        return copy.virtualize(estimate)
    }
}
