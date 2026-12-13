import Rune

public enum ClickError: Error, Equatable {
    case notFound(NodeID)
    case emptyBounds(NodeID)
}

/// A synchronous host for IPC, layout inspection and deterministic UI tests.
/// As with Runtime, run every call on the thread that created this instance.
public final class HeadlessEmbed {
    public let runtime: Runtime<EmbedState>
    private var now = 0.0
    private let events: EventQueue

    public init(viewport: Vec2 = Vec2(640, 480), env: Env = .init(), limits: Limits = .init()) {
        let (app, handle) = buildApp(EmbedOptions(size: viewport, limits: limits))
        events = handle.events
        runtime = app.headlessRuntime(env: env)
    }

    public var store: TreeStore { runtime.state.store }
    public var isMounted: Bool { events.isMounted }
    public func drainEvents() -> [EmbedEvent] { events.drain() }
    public var droppedEvents: UInt64 { events.droppedEvents }
    public func setOnEvent(_ body: @escaping @Sendable (EmbedEvent) -> Void) { events.setCallback(body) }
    public func clearOnEvent() { events.setCallback(nil) }

    @discardableResult
    private func apply(_ command: HostCommand) throws -> Bool {
        var result: Result<Bool, Error> = .success(false)
        runtime.updateIf(at: now) { state, tx in
            let before = state.store.revision
            do {
                let changed = try state.execute(command, tx: &tx)
                result = .success(changed)
                return changed
            } catch {
                result = .failure(error)
                return before != state.store.revision
            }
        }
        return try result.get()
    }

    public func replaceTree(_ tree: TreeSpec) throws { try apply(.replaceTree(tree: tree)) }
    @discardableResult public func applyPatch(_ patch: Patch) throws -> Bool { try applyOps(patch.ops) }
    @discardableResult public func applyOps(_ ops: [TreeOp]) throws -> Bool { try apply(.patch(ops: ops)) }
    @discardableResult public func wantRects(_ ids: [NodeID]) throws -> Bool { try apply(.wantRects(ids: ids)) }
    public func focus(_ id: NodeID, ring: Bool = false) throws { try apply(.focus(id: id, ring: ring)) }
    public func blur() { runtime.updateIf(at: now) { _, tx in tx.blur(); return false } }
    public func scrollTo(_ id: NodeID, x: Float, y: Float, instant: Bool = false) throws {
        try apply(.scrollTo(id: id, x: x, y: y, instant: instant))
    }
    public func scrollIntoView(_ id: NodeID) throws { try apply(.scrollIntoView(id: id)) }
    @discardableResult public func dispatch(_ command: HostCommand) throws -> Bool {
        guard isMounted else { return false }
        try apply(command)
        return isMounted
    }

    @discardableResult public func frame(_ dt: Double = 1.0 / 60.0) -> Bool {
        if dt.isFinite && dt > 0 { now += dt }
        _ = runtime.frame(at: now)
        return runtime.isAnimating || runtime.hasPendingCommit || runtime.hasPendingActions
    }

    public func nodeRect(_ id: NodeID) -> [Float]? { runtime.presented(id.elementKey)?.rect }

    public func tryClickNode(_ id: NodeID) throws {
        guard let rect = nodeRect(id) else { throw ClickError.notFound(id) }
        guard rect[2] > 0 && rect[3] > 0 else { throw ClickError.emptyBounds(id) }
        let point = Vec2(rect[0] + rect[2] / 2, rect[1] + rect[3] / 2)
        pointerMove(point)
        pointerDown(point)
        pointerUp(point)
    }

    public func unmount() { events.unmount() }
    public func clickNode(_ id: NodeID) { try? tryClickNode(id) }
    public func key(_ event: KeyEvent) { _ = runtime.keyDown(event, at: now) }
    public func pointerMove(_ point: Vec2) { runtime.pointerMove(to: point, at: now) }
    public func pointerDown(_ point: Vec2) { runtime.pointerDown(at: point, at: now) }
    public func pointerUp(_ point: Vec2) { runtime.pointerUp(at: point, at: now) }
}
