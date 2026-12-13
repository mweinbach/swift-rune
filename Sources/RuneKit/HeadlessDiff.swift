import Foundation
import Rune

public func ariaDiffRegion<State>(
    _ base: El<State>, label: String? = nil, activeDescendant: String? = nil
) -> El<State> {
    var region = base.role(.region).focusable()
    if let label, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        region = region.label(label)
    }
    if let activeDescendant, !activeDescendant.isEmpty { region = region.activeDescendant(activeDescendant) }
    return region
}

public func ariaDiffFile<State>(_ base: El<State>, path: String, collapsed: Bool) -> El<State> {
    base.role(.button).label("Diff file \(path)").focusable().expanded(!collapsed)
}

public func ariaDiffLine<State>(
    _ base: El<State>, kind: DiffLineKind, oldNum: UInt32?, newNum: UInt32?,
    selected: Bool, posInSet: Int, setSize: Int
) -> El<State> {
    let name: String = switch kind {
    case .deletion: "Removed"
    case .addition: "Added"
    case .context: "Context"
    }
    let location: String = switch (oldNum, newNum) {
    case (let old?, let new?): "old \(old), new \(new)"
    case (let old?, nil): "old \(old)"
    case (nil, let new?): "new \(new)"
    case (nil, nil): "line"
    }
    return base.role(.listItem).label("\(name), \(location)")
        .focusSelected(selected).positionInSet(posInSet, size: setSize)
}

public extension Headless {
    typealias DiffStateRef = (StateRef) -> DiffState
    typealias DiffRowRender<State> = (StateRef, Int, DiffVisibleRow) -> El<State>
    typealias DiffActionHandler = EventHandler<DiffKeyAction, Void>

    /// A chrome-free virtual list. The caller owns state and draws each row.
    /// Use the snapshot for row count and accessibility, and the lens for
    /// event-time state and any rows mounted after the view has been built.
    struct Diff<State> {
        private let key: String
        private var name: String?
        private var height: Float = 20
        private var page: Int = 20
        private var rowsVersion: UInt64 = 0
        private var root: El<State>?
        private var read: DiffStateRef?
        private var write: Lens<DiffState>?
        private var render: DiffRowRender<State>?
        private var handler: DiffActionHandler?

        public init(_ key: String) { self.key = key }

        private func with(_ update: (inout Self) -> Void) -> Self {
            var copy = self
            update(&copy)
            return copy
        }

        public func label(_ label: String) -> Self { with { $0.name = label } }
        public func estimatedRowHeight(_ value: Float) -> Self {
            with { $0.height = value.isFinite ? max(value, 1) : 20 }
        }
        public func pageStep(_ lines: Int) -> Self { with { $0.page = max(1, lines) } }
        public func version(_ version: UInt64) -> Self { with { $0.rowsVersion = version } }
        public func container(_ base: El<State>) -> Self { with { $0.root = base } }

        public func state(_ path: WritableKeyPath<State, DiffState>) -> Self {
            state(get: { $0[keyPath: path] }, set: { $0[keyPath: path] = $1 })
        }

        public func state(get: @escaping (State) -> DiffState, set: @escaping (inout State, DiffState) -> Void) -> Self {
            stateLens({ get($0.downcast(State.self)) }, Lens(get: get, set: set))
        }

        public func stateLens(_ read: @escaping DiffStateRef, _ write: Lens<DiffState>) -> Self {
            with { $0.read = read; $0.write = write }
        }

        public func renderRow(_ draw: @escaping (State, Int, DiffVisibleRow) -> El<State>) -> Self {
            renderRowErased { state, index, row in draw(state.downcast(State.self), index, row) }
        }

        public func renderRowErased(_ draw: @escaping DiffRowRender<State>) -> Self { with { $0.render = draw } }

        public func onAction(_ f: @escaping (inout State, DiffKeyAction, inout Tx) -> Void) -> Self {
            onActionHandler(DiffActionHandler(f))
        }
        public func onActionHandler(_ handler: DiffActionHandler) -> Self { with { $0.handler = handler } }

        public func build(_ snapshot: DiffState) -> El<State> {
            var container = root ?? col()
            if container.keyId == nil && !key.isEmpty { container = container.key(key) }
            let active = snapshot.cursorRowIndex.map { snapshot.visibleRows[$0].elementKey(key) }
            container = ariaDiffRegion(container, label: name, activeDescendant: active)
            if let write {
                let page = page
                let handler = handler
                container = container.onKeyHandler(.fromErased { state, event, tx in
                    let action = write.call(&state) { $0.handleKey(event, pageStep: page) }
                    guard action != .ignored else { return false }
                    handler?.call(&state, action, &tx)
                    return true
                })
            }
            guard let read else { return container }
            let prefix = key
            let draw = render
            let list: El<State> = col().key("\(prefix)-rows").role(.list).wFull().growth()
                .virtualRowsErased(count: snapshot.visibleRows.count, estimatedRowHeight: height, key: { state, i in
                    let rows = read(state).visibleRows
                    return rows.indices.contains(i) ? rows[i].elementKey(prefix) : "\(prefix)-r\(i)"
                }, build: { state, i in
                    let rows = read(state).visibleRows
                    guard rows.indices.contains(i) else { return el() }
                    let row = rows[i]
                    let output = draw?(state, i, row) ?? el()
                    return output.keyId == nil ? output.key(row.elementKey(prefix)) : output
                })
                .virtualRowsVersion(rowsVersion)
            return container.scroll(ScrollSpec()).child(list)
        }
    }
}

public typealias HeadlessDiff<State> = Headless.Diff<State>
