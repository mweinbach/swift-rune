import Foundation
import Rune

public struct EmbedOptions: Sendable {
    public var title: String
    public var size: Vec2
    public var transparent: Bool
    public var fitContentHeight: Bool
    public var limits: Limits

    public init(title: String = "Rune", size: Vec2 = Vec2(640, 480), transparent: Bool = false,
                fitContentHeight: Bool = false, limits: Limits = .init()) {
        self.title = title
        self.size = size
        self.transparent = transparent
        self.fitContentHeight = fitContentHeight
        self.limits = limits
    }
    var sanitizedSize: Vec2 {
        Vec2(size.x.isFinite && size.x > 0 ? size.x : 640, size.y.isFinite && size.y > 0 ? size.y : 480)
    }
}

public struct EmbedState: Sendable {
    public internal(set) var store: TreeStore
    let events: EventQueue

    public init(limits: Limits = .init()) {
        self.init(limits: limits, events: EventQueue(capacity: limits.maxEventsQueued))
    }
    init(limits: Limits, events: EventQueue) {
        self.store = TreeStore(limits: limits)
        self.events = events
    }

    public func drainEvents() -> [EmbedEvent] { events.drain() }
    public var droppedEvents: UInt64 { events.droppedEvents }
    public func setOnEvent(_ body: @escaping @Sendable (EmbedEvent) -> Void) { events.setCallback(body) }
    public func clearOnEvent() { events.setCallback(nil) }
    public func inputSeq(_ id: NodeID) -> UInt64? { store.inputSeq(id) }
    public func inputValue(_ id: NodeID) -> String? { store.inputValue(id) }

    public mutating func replaceTree(_ tree: TreeSpec) throws { try store.replaceTree(tree) }

    @discardableResult
    public mutating func applyPatch(_ patch: Patch, tx: inout Tx) throws -> Bool {
        try applyOps(patch.ops, tx: &tx)
    }

    @discardableResult
    public mutating func applyOps(_ ops: [TreeOp], tx: inout Tx) throws -> Bool {
        defer {
            for command in store.pending {
                switch command {
                case let .focus(id, ring): tx.focus(id.elementKey, ring: ring)
                case .blur: tx.blur()
                case let .scrollTo(id, x, y, instant):
                    if instant { tx.scrollToInstant(id.elementKey, x: x, y: y) }
                    else { tx.scrollTo(id.elementKey, x: x, y: y) }
                case .scrollIntoView(let id): tx.scrollIntoView(id.elementKey)
                default: break
                }
            }
            store.pending.removeAll(keepingCapacity: true)
        }
        return try store.applyOps(ops)
    }

    @discardableResult
    public mutating func wantRects(_ ids: [NodeID]) throws -> Bool {
        try store.setWantRects(ids)
    }

    mutating func execute(_ command: HostCommand, tx: inout Tx) throws -> Bool {
        switch command {
        case .replaceTree(let tree):
            try replaceTree(tree)
            return true
        case .patch(let ops): return try applyOps(ops, tx: &tx)
        case .wantRects(let ids): return try wantRects(ids)
        case .focus(let id, let ring): return try applyOps([.focus(id: id, ring: ring)], tx: &tx)
        case .blur: tx.blur()
        case let .scrollTo(id, x, y, instant):
            return try applyOps([.scrollTo(id: id, x: x, y: y, instant: instant)], tx: &tx)
        case .scrollIntoView(let id): return try applyOps([.scrollIntoView(id: id)], tx: &tx)
        case .unmount: events.unmount()
        }
        return false
    }
}

public func embedSpec(_ options: EmbedOptions = .init()) -> AppSpec<EmbedState> {
    AppSpec(title: options.title, size: options.sanitizedSize, state: EmbedState(limits: options.limits), view: embedView)
}

public func buildApp(_ options: EmbedOptions = .init()) -> (app: App<EmbedState>, handle: EmbedHandle) {
    let events = EventQueue(capacity: options.limits.maxEventsQueued)
    let app = App(title: options.title, size: options.sanitizedSize,
                  state: EmbedState(limits: options.limits, events: events), view: embedView)
        .windowOptions(WindowOptions(transparent: options.transparent))
        .fitContentHeight(options.fitContentHeight)
        .onQuit { state, _ in state.events.unmount() }
    return (app, EmbedHandle(appHandle: app.handle(), events: events))
}

/// Thread-safe asynchronous driver. Mutations run on Rune's event thread.
/// A malformed patch is reported as an error event on that same thread.
public struct EmbedHandle: Sendable {
    public let appHandle: AppHandle<EmbedState>
    let events: EventQueue
    public internal(set) var islandHandle: IslandHandle?

    public var isMounted: Bool { events.isMounted && (islandHandle?.isMounted ?? true) }
    public func replaceTree(_ tree: TreeSpec) { dispatch(.replaceTree(tree: tree)) }
    public func applyPatch(_ patch: Patch) { dispatch(.patch(ops: patch.ops)) }
    public func wantRects(_ ids: [NodeID]) { dispatch(.wantRects(ids: ids)) }
    public func focus(_ id: NodeID, ring: Bool = false) { dispatch(.focus(id: id, ring: ring)) }
    public func blur() { dispatch(.blur) }
    public func scrollTo(_ id: NodeID, x: Float, y: Float, instant: Bool = false) {
        dispatch(.scrollTo(id: id, x: x, y: y, instant: instant))
    }
    public func scrollIntoView(_ id: NodeID) { dispatch(.scrollIntoView(id: id)) }

    @discardableResult
    public func dispatch(_ command: HostCommand) -> Bool {
        if case .unmount = command { unmount(); return false }
        guard isMounted else { return false }
        appHandle.updateIf { state, tx in
            let before = state.store.revision
            do { return try state.execute(command, tx: &tx) }
            catch {
                // Direct host commands have no patch index. Preserve the
                // index when the client sent a batch of patch operations.
                if case .patch = command {
                    state.events.push(.error(message: String(describing: error)))
                } else if case PatchError.atOp(_, let source) = error {
                    state.events.push(.error(message: source.description))
                } else {
                    state.events.push(.error(message: String(describing: error)))
                }
                return state.store.revision != before
            }
        }
        return true
    }

    public func unmount() {
        guard events.unmount() else { return }
        if let islandHandle { islandHandle.unmount() }
        else { appHandle.quit() }
    }
    public func drainEvents() -> [EmbedEvent] { events.drain() }
    public var droppedEvents: UInt64 { events.droppedEvents }
    public func setOnEvent(_ body: @escaping @Sendable (EmbedEvent) -> Void) { events.setCallback(body) }
    public func clearOnEvent() { events.setCallback(nil) }
}

/// Dispatch one desktop IPC line. False tells the reader to stop after unmount.
@discardableResult
public func dispatchNDJSONLine(_ line: String, to handle: EmbedHandle) throws -> Bool {
    let input = line.trimmingCharacters(in: .whitespacesAndNewlines)
    return input.isEmpty ? true : try handle.dispatch(parseCommandJSON(input))
}
