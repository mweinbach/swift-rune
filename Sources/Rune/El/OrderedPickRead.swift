/// Deferred queries retain their original order across query kinds. A copy
/// of a transaction shares a completion with its original and can consume
/// it only once.
internal final class OrderedPickRead {
    enum Request {
        case element(TxPickRead)
        case stack(TxMultiPickRead)
        case elements(TxElementsRead)
        case layout(TxLayoutRead)
        case presented(TxPresentedRead)
        case textOffset(TxTextOffsetRead)
        case textLine(TxTextLineRead)
        case anchor(String, (inout Any, ScrollAnchor?, inout Tx) -> Bool)
        case revealCaret(TxLayoutRead)
        case staticHTML(StaticHTMLOptions, (inout Any, Result<StaticHTMLSnapshot, StaticHTMLError>, inout Tx) -> Bool)
    }

    private(set) var request: Request?

    init(_ request: Request) { self.request = request }

    func take() -> Request? {
        defer { request = nil }
        return request
    }
}

extension Tx {
    internal mutating func enqueueRead(_ read: TxPickRead) { queuedReads.append(OrderedPickRead(.element(read))) }
    internal mutating func enqueueRead(_ read: TxMultiPickRead) { queuedReads.append(OrderedPickRead(.stack(read))) }
    internal mutating func enqueueRead(_ read: TxElementsRead) { queuedReads.append(OrderedPickRead(.elements(read))) }
    internal mutating func enqueueRead(_ read: TxLayoutRead) { queuedReads.append(OrderedPickRead(.layout(read))) }
    internal mutating func enqueueRead(_ read: TxPresentedRead) { queuedReads.append(OrderedPickRead(.presented(read))) }
    internal mutating func enqueueRead(_ read: TxTextOffsetRead) { queuedReads.append(OrderedPickRead(.textOffset(read))) }
    internal mutating func enqueueRead(_ read: TxTextLineRead) { queuedReads.append(OrderedPickRead(.textLine(read))) }

    // Per-kind views for transaction inspection. Dispatch uses the ordered
    // queue directly and does not allocate these projections.
    internal var pickReads: [TxPickRead] {
        queuedReads.compactMap { if case .element(let read) = $0.request { read } else { nil } }
    }

    internal var multiPickReads: [TxMultiPickRead] {
        queuedReads.compactMap { if case .stack(let read) = $0.request { read } else { nil } }
    }

    internal var elementsReads: [TxElementsRead] {
        queuedReads.compactMap { if case .elements(let read) = $0.request { read } else { nil } }
    }

    internal var layoutReads: [TxLayoutRead] {
        queuedReads.compactMap { if case .layout(let read) = $0.request { read } else { nil } }
    }

    internal var presentedReads: [TxPresentedRead] {
        queuedReads.compactMap { if case .presented(let read) = $0.request { read } else { nil } }
    }

    internal var textOffsetReads: [TxTextOffsetRead] {
        queuedReads.compactMap { if case .textOffset(let read) = $0.request { read } else { nil } }
    }

    internal var textLineReads: [TxTextLineRead] {
        queuedReads.compactMap { if case .textLine(let read) = $0.request { read } else { nil } }
    }
}

extension Tx {
    /// Reads the outgoing list's first visible, anchor-eligible item after
    /// this handler and before a view commit can replace it. A negative
    /// offset means the item's leading edge is above the viewport.
    public mutating func readAnchor<State>(
        _ key: String,
        _ body: @escaping (inout State, (key: String, offset: Float)?, inout Tx) -> Void
    ) {
        readAnchorWide(key) { (state: inout State, anchor, tx) in
            body(&state, anchor.map { ($0.key, Float($0.viewportRelativeStart)) }, &tx)
        }
    }

    public mutating func readAnchorErased(
        _ key: String,
        _ body: @escaping (inout StateAccess, (key: String, offset: Float)?, inout Tx) -> Void
    ) {
        queuedReads.append(OrderedPickRead(.anchor(key) { value, anchor, tx in
            StateAccess.erased(&value) { body(&$0, anchor.map { ($0.key, Float($0.viewportRelativeStart)) }, &tx) }
            return true
        }))
    }

    /// Keeps the relative coordinate as Double for very long lists.
    public mutating func readAnchorWide<State>(
        _ key: String, _ body: @escaping (inout State, ScrollAnchor?, inout Tx) -> Void
    ) {
        queuedReads.append(OrderedPickRead(.anchor(key) { value, anchor, tx in
            guard var state = value as? State else { return false }
            body(&state, anchor, &tx)
            value = state
            return true
        }))
    }

    public mutating func elementAtErased(
        _ x: Float, _ y: Float, _ body: @escaping (inout StateAccess, Picked?, inout Tx) -> Void
    ) {
        elementAtWithErased(x, y, pick: .default, body)
    }

    public mutating func elementAtWithErased(
        _ x: Float, _ y: Float, pick: Pick,
        _ body: @escaping (inout StateAccess, Picked?, inout Tx) -> Void
    ) {
        enqueueRead(TxPickRead(within: nil, x: x, y: y, pick: pick, invoke: Self.eraseRead(body)))
    }

    public mutating func elementAtInErased(
        _ within: String, x: Float, y: Float,
        _ body: @escaping (inout StateAccess, Picked?, inout Tx) -> Void
    ) {
        elementAtInWithErased(within, x: x, y: y, pick: .default, body)
    }

    public mutating func elementAtInWithErased(
        _ within: String, x: Float, y: Float, pick: Pick,
        _ body: @escaping (inout StateAccess, Picked?, inout Tx) -> Void
    ) {
        enqueueRead(TxPickRead(within: within, x: x, y: y, pick: pick, invoke: Self.eraseRead(body)))
    }

    public mutating func elementsAtErased(
        _ x: Float, _ y: Float, _ body: @escaping (inout StateAccess, [Picked], inout Tx) -> Void
    ) {
        elementsAtWithErased(x, y, pick: .default, body)
    }

    public mutating func elementsAtWithErased(
        _ x: Float, _ y: Float, pick: Pick,
        _ body: @escaping (inout StateAccess, [Picked], inout Tx) -> Void
    ) {
        enqueueRead(TxMultiPickRead(within: nil, x: x, y: y, pick: pick, invoke: Self.eraseRead(body)))
    }

    public mutating func elementsAtInErased(
        _ within: String, x: Float, y: Float,
        _ body: @escaping (inout StateAccess, [Picked], inout Tx) -> Void
    ) {
        elementsAtInWithErased(within, x: x, y: y, pick: .default, body)
    }

    public mutating func elementsAtInWithErased(
        _ within: String, x: Float, y: Float, pick: Pick,
        _ body: @escaping (inout StateAccess, [Picked], inout Tx) -> Void
    ) {
        enqueueRead(TxMultiPickRead(within: within, x: x, y: y, pick: pick, invoke: Self.eraseRead(body)))
    }

    public mutating func textOffsetAtErased(
        _ key: String, x: Float, y: Float, _ body: @escaping (inout StateAccess, Int?, inout Tx) -> Void
    ) {
        enqueueRead(TxTextOffsetRead(key: key, x: x, y: y, invoke: Self.eraseRead(body)))
    }

    public mutating func textLineErased(
        _ key: String, byteOffset: Int, _ body: @escaping (inout StateAccess, TextLine?, inout Tx) -> Void
    ) {
        enqueueRead(TxTextLineRead(key: key, byteOffset: max(0, byteOffset), invoke: Self.eraseRead(body)))
    }

    public mutating func readLayoutErased(
        _ key: String, _ body: @escaping (inout StateAccess, [Float]?, inout Tx) -> Void
    ) {
        enqueueRead(TxLayoutRead(key: key, invoke: Self.eraseRead(body)))
    }

    public mutating func readPresentedErased(
        _ key: String, _ body: @escaping (inout StateAccess, (rect: [Float], opacity: Float)?, inout Tx) -> Void
    ) {
        enqueueRead(TxPresentedRead(key: key, invoke: Self.eraseRead(body)))
    }

    /// The trailing visual caret of the last revealed grapheme within a
    /// mounted, non-secure text node or container.
    public mutating func readRevealCaret<State>(
        _ key: String, _ body: @escaping (inout State, [Float]?, inout Tx) -> Void
    ) {
        queuedReads.append(OrderedPickRead(.revealCaret(TxLayoutRead(key: key) { value, rect, tx in
            guard var state = value as? State else { return false }
            body(&state, rect, &tx)
            value = state
            return true
        })))
    }

    public mutating func readRevealCaretErased(
        _ key: String, _ body: @escaping (inout StateAccess, [Float]?, inout Tx) -> Void
    ) {
        queuedReads.append(OrderedPickRead(.revealCaret(TxLayoutRead(key: key, invoke: Self.eraseRead(body)))))
    }

    internal static func eraseRead<Value>(
        _ body: @escaping (inout StateAccess, Value, inout Tx) -> Void
    ) -> (inout Any, Value, inout Tx) -> Bool {
        { state, value, tx in
            StateAccess.erased(&state) { body(&$0, value, &tx) }
            return true
        }
    }
}

extension Tx {
    @_disfavoredOverload
    public mutating func readElementsErased(
        _ body: @escaping (inout StateAccess, [ElementInfo], inout Tx) -> Void
    ) {
        enqueueRead(TxElementsRead.elements(Self.eraseRead(body)))
    }

    @_disfavoredOverload
    public mutating func readFrameDamageErased(
        _ body: @escaping (inout StateAccess, FrameDamageInfo, inout Tx) -> Void
    ) {
        enqueueRead(TxElementsRead.damage(Self.eraseRead(body)))
    }
}
