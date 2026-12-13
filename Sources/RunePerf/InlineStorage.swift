// Swift's InlineArray requires macOS/iOS 26. These small nested value
// buffers keep telemetry out of its own allocator traffic on older systems.
struct InlineFour<Element: Sendable>: Sendable {
    private var a: Element
    private var b: Element
    private var c: Element
    private var d: Element

    init(repeating value: Element) {
        a = value
        b = value
        c = value
        d = value
    }

    subscript(_ index: Int) -> Element {
        _read {
            switch index {
            case 0: yield a
            case 1: yield b
            case 2: yield c
            case 3: yield d
            default: preconditionFailure("out of bounds")
            }
        }
        _modify {
            switch index {
            case 0: yield &a
            case 1: yield &b
            case 2: yield &c
            case 3: yield &d
            default: preconditionFailure("out of bounds")
            }
        }
    }
}

/// Nested tens hold exactly 1,000 latency samples without a backing array.
struct InlineTen<Element: Sendable>: Sendable {
    private var first: InlineFour<Element>
    private var second: InlineFour<Element>
    private var ninth: Element
    private var tenth: Element

    init(repeating value: Element) {
        first = .init(repeating: value)
        second = .init(repeating: value)
        ninth = value
        tenth = value
    }

    subscript(_ index: Int) -> Element {
        _read {
            switch index {
            case 0...3: yield first[index]
            case 4...7: yield second[index - 4]
            case 8: yield ninth
            case 9: yield tenth
            default: preconditionFailure("out of bounds")
            }
        }
        _modify {
            switch index {
            case 0...3: yield &first[index]
            case 4...7: yield &second[index - 4]
            case 8: yield &ninth
            case 9: yield &tenth
            default: preconditionFailure("out of bounds")
            }
        }
    }
}

struct Inline16<Element: Sendable>: Sendable {
    private var storage: InlineFour<InlineFour<Element>>
    init(repeating value: Element) { storage = .init(repeating: .init(repeating: value)) }
    subscript(_ index: Int) -> Element {
        _read { yield storage[index >> 2][index & 3] }
        _modify { yield &storage[index >> 2][index & 3] }
    }
}

struct Inline256<Element: Sendable>: Sendable {
    private var storage: Inline16<Inline16<Element>>
    init(repeating value: Element) { storage = .init(repeating: .init(repeating: value)) }
    subscript(_ index: Int) -> Element {
        _read { yield storage[index >> 4][index & 15] }
        _modify { yield &storage[index >> 4][index & 15] }
    }
}
