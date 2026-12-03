// Accessibility set positions for virtual list rows (upstream 42b15002b,
// `crates/rune/src/el/virtual_rows.rs` `RowSetPos` / `EagerSetItems`, `el/virtual_list.rs`
// `set_pos` / `eager_set_items`, `runtime/commit/measure/virtuals.rs`, and the resolvers
// `a11y_virtual_set_pos` / `a11y_virtual_container_set_size` / `a11y_virtual_row_index` /
// `a11y_item_set_size` in `a11y/tree.rs`).

// MARK: - El API (`El::virtual_row_set_pos`)

extension El {
    static var virtualRowSetPosExtraKey: String { "a11y.virtualRowSetPos" }

    /// Supplies each mounted virtual row's accessibility set position without attaching
    /// ``positionInSet(_:size:)`` to the row element itself, so ``memo(_:deps:cache:file:line:column:build:)``
    /// rows do not invalidate when rows are prepended or inserted above them
    /// (`El::virtual_row_set_pos`).
    ///
    /// Called only for mounted rows during accessibility passes, with the row's 0-based index
    /// in the virtual list:
    /// - Return `nil` for non-item rows (date headers, section dividers, loaders): no
    ///   `positionInSet` / `aria-posinset` or `sizeOfSet` / `aria-setsize` is emitted.
    /// - Return `(position, size)` with a 1-based `position` and optional set `size`. A `nil`
    ///   `size` means the total is unknown: the web mirror emits `aria-setsize="-1"`, native
    ///   trees omit `sizeOfSet`, and the container does not fall back to the loaded row count.
    ///
    /// An explicit ``positionInSet(_:size:)`` on a row still takes precedence over this callback.
    ///
    /// ```swift
    /// let positions: [(position: Int, size: Int?)?] = rows.map { $0.isDivider ? nil : ($0.itemPos, totalItems) }
    /// col().key("feed").role("feed").growth(.default)
    ///     .virtualRows(rows.count, 48, key: { _, i in "r\(i)" }, build: { _, _ in el().role(.article).h(48) })
    ///     .virtualRowSetPos { i in i < positions.count ? positions[i] : nil }
    /// ```
    public func virtualRowSetPos(_ f: @escaping @Sendable (Int) -> (position: Int, size: Int?)?) -> Self {
        var copy = self
        copy.runtimeExtras[Self.virtualRowSetPosExtraKey] = VirtualRowSetPos(f)
        return copy
    }

    /// The callback from ``virtualRowSetPos(_:)``, if any (`ElCold::virtual_row_set_pos`).
    internal var virtualRowSetPosValue: VirtualRowSetPos? {
        runtimeExtra(Self.virtualRowSetPosExtraKey) as? VirtualRowSetPos
    }
}

// MARK: - RowSetPos

/// Callback from ``El/virtualRowSetPos(_:)``, invoked only for mounted rows during
/// accessibility passes (`RowSetPos`). Two values are equal only when they hold the same
/// callback instance (`RowSetPos::ptr_eq`), so memo reuse compares it by identity.
internal struct VirtualRowSetPos: Sendable, Equatable, CustomStringConvertible {
    final class Callback: Sendable {
        let f: @Sendable (Int) -> (position: Int, size: Int?)?
        init(_ f: @escaping @Sendable (Int) -> (position: Int, size: Int?)?) { self.f = f }
    }

    let callback: Callback

    init(_ f: @escaping @Sendable (Int) -> (position: Int, size: Int?)?) {
        callback = Callback(f)
    }

    @inline(__always)
    func get(_ index: Int) -> (position: Int, size: Int?)? { callback.f(index) }

    /// `RowSetPos::ptr_eq`.
    @inline(__always)
    func isSame(_ other: VirtualRowSetPos) -> Bool { callback === other.callback }

    static func == (a: VirtualRowSetPos, b: VirtualRowSetPos) -> Bool { a.isSame(b) }

    /// Optional identity comparison used by memo reuse (`same_el_cold`'s `virtual_row_set_pos` arm).
    static func same(_ a: VirtualRowSetPos?, _ b: VirtualRowSetPos?) -> Bool {
        switch (a, b) {
        case let (x?, y?): return x.isSame(y)
        case (nil, nil): return true
        default: return false
        }
    }

    var description: String { "RowSetPos(..)" }
}

// MARK: - EagerSetItems

/// Ordered-set item ordinals computed from all eager ``El/virtualize(_:file:line:)`` children
/// before windowing culls offscreen rows, matching Chromium's `ComputeSetSizePosInSet`
/// (`EagerSetItems`).
internal struct VirtualEagerSetItems: Sendable, Equatable {
    /// 0-based ordinal among unconditional ordered-set item roles (`article`, `listitem`,
    /// `option`, `treeitem`, `tab`, `radio`, `menuitem*`); `nil` for non-items and `row`.
    private(set) var items: [Int?] = []
    private(set) var itemTotal = 0
    /// When any child carries `role(.row)`, 0-based ordinal counting both unconditional item
    /// roles and rows (used inside ordered-set containers such as `treegrid` or `rowgroup`).
    private(set) var withRows: [Int?] = []
    private(set) var withRowsTotal = 0

    enum RowKind: Equatable, Sendable {
        case none
        case item
        case row
    }

    /// `eager_row_kind`: hidden, transparent, `display: none`, and text-field rows are not items.
    static func rowKind<State>(_ el: El<State>) -> RowKind {
        if el.isA11yHidden || el.opacity <= 0.01 || el.layout.displayNone || el.handlers.editLens != nil {
            return .none
        }
        let role = el.role
        if role == .row { return .row }
        // `ordered_set_item_in(role, Window)`: only the unconditional item roles qualify.
        return AccessibilityRoleRules.orderedSetItem(role: role, inContainer: .presentation) ? .item : .none
    }

    init() {}

    /// `EagerSetItems::from_children`.
    init<State>(children: [El<State>]) {
        self.init(kinds: children.map { Self.rowKind($0) })
    }

    init(kinds: [RowKind]) {
        items.reserveCapacity(kinds.count)
        var hasRow = false
        for kind in kinds {
            switch kind {
            case .item:
                items.append(itemTotal)
                itemTotal += 1
            case .row:
                hasRow = true
                items.append(nil)
            case .none:
                items.append(nil)
            }
        }
        withRowsTotal = itemTotal
        guard hasRow else { return }
        withRows.reserveCapacity(kinds.count)
        withRowsTotal = 0
        for kind in kinds {
            if kind == .none {
                withRows.append(nil)
            } else {
                withRows.append(withRowsTotal)
                withRowsTotal += 1
            }
        }
    }

    /// 0-based `(ordinal, total)` for row `index`, or `nil` if it is not an ordered-set item
    /// (`EagerSetItems::pos_of`).
    func pos(of index: Int, containerIsOrderedSet: Bool) -> (ordinal: Int, total: Int)? {
        if containerIsOrderedSet && !withRows.isEmpty {
            guard withRows.indices.contains(index), let ord = withRows[index] else { return nil }
            return (ord, withRowsTotal)
        }
        guard items.indices.contains(index), let ord = items[index] else { return nil }
        return (ord, itemTotal)
    }

    /// `EagerSetItems::total`.
    func total(containerIsOrderedSet: Bool) -> Int {
        containerIsOrderedSet && !withRows.isEmpty ? withRowsTotal : itemTotal
    }
}

// MARK: - Resolution

/// What the accessibility projection needs of one virtual list to place its rows in their
/// set: the list's row count, its ``El/virtualRowSetPos(_:)`` callback, and the eager
/// ``El/virtualize(_:file:line:)`` item ordinals (`VirtualList::{keys, set_pos, eager_set_items}`).
internal struct VirtualA11ySetSource: Sendable, Equatable {
    var rowCount: Int
    var setPos: VirtualRowSetPos?
    var eagerSetItems: VirtualEagerSetItems?

    init(rowCount: Int, setPos: VirtualRowSetPos? = nil, eagerSetItems: VirtualEagerSetItems? = nil) {
        self.rowCount = rowCount
        self.setPos = setPos
        self.eagerSetItems = eagerSetItems
    }

    /// Resolved 1-based `(pos, size, fromCallback)` for the direct row at `rowIndex`, or `nil`
    /// when the row is outside the list or marked a non-item by ``El/virtualRowSetPos(_:)`` or
    /// by eager `virtualize` role filtering (`a11y_virtual_set_pos`). Only call it for mounted
    /// rows: the app callback runs on every call.
    func setPos(rowIndex: Int, containerIsOrderedSet: Bool) -> (pos: Int, size: Int?, fromCallback: Bool)? {
        guard rowIndex >= 0, rowIndex < rowCount else { return nil }
        if let setPos {
            guard let hit = setPos.get(rowIndex) else { return nil }
            return (hit.position, hit.size, true)
        }
        if let eagerSetItems {
            guard let hit = eagerSetItems.pos(of: rowIndex, containerIsOrderedSet: containerIsOrderedSet) else { return nil }
            return (hit.ordinal + 1, hit.total, false)
        }
        return (rowIndex + 1, rowCount, false)
    }

    /// Container-level fallback `sizeOfSet` for the list: `nil` unless the container is an
    /// ordered set, and suppressed when ``El/virtualRowSetPos(_:)`` is set so unknown totals do
    /// not leak the loaded row count (`a11y_virtual_container_set_size`).
    func containerSetSize(containerIsOrderedSet: Bool) -> Int? {
        guard containerIsOrderedSet, setPos == nil else { return nil }
        return eagerSetItems?.total(containerIsOrderedSet: true) ?? rowCount
    }

    /// Table `rowIndex` (0-based) for a direct row: the raw list index, unaffected by set
    /// filtering (`a11y_virtual_row_index`).
    func rowIndex(_ rowIndex: Int) -> Int? {
        rowIndex >= 0 && rowIndex < rowCount ? rowIndex : nil
    }
}

/// Item-level resolution rules shared by the native projections (`a11y/tree.rs`).
internal enum VirtualA11ySetResolver {
    /// The 0-based `positionInSet` for an item: an app's explicit ``El/positionInSet(_:size:)``
    /// wins over the virtual list's placement (`position.saturating_sub(1)`).
    static func positionInSet(explicit: Int?, virtual: (pos: Int, size: Int?, fromCallback: Bool)?) -> Int? {
        if let explicit { return max(1, explicit) - 1 }
        if let virtual { return max(1, virtual.pos) - 1 }
        return nil
    }

    /// Per-item `sizeOfSet` (`a11y_item_set_size`), keeping swift-rune's convention that
    /// virtual items carry their set size beside the container: explicit sizes win; levelled
    /// items take only a callback-supplied size; a `nil` virtual size (unknown total) emits none.
    static func itemSizeOfSet(
        isSetItem: Bool,
        explicit: Int?,
        levelled: Bool,
        virtual: (pos: Int, size: Int?, fromCallback: Bool)?
    ) -> Int? {
        guard isSetItem else { return nil }
        if let explicit { return explicit }
        guard let virtual else { return nil }
        if levelled { return virtual.fromCallback ? virtual.size : nil }
        return virtual.size
    }
}

extension RuntimeVirtualListState {
    /// This list's set source, as captured by its last expansion.
    var a11ySetSource: VirtualA11ySetSource {
        VirtualA11ySetSource(rowCount: rowPlaces.keys.count, setPos: setPos, eagerSetItems: eagerSetItems)
    }

    /// `a11y_virtual_set_pos` for the direct row at `rowIndex`.
    func a11ySetPos(rowIndex: Int, containerIsOrderedSet: Bool) -> (pos: Int, size: Int?, fromCallback: Bool)? {
        a11ySetSource.setPos(rowIndex: rowIndex, containerIsOrderedSet: containerIsOrderedSet)
    }

    /// `a11y_virtual_container_set_size`.
    func a11yContainerSetSize(containerIsOrderedSet: Bool) -> Int? {
        a11ySetSource.containerSetSize(containerIsOrderedSet: containerIsOrderedSet)
    }

    /// `a11y_virtual_row_index`.
    func a11yRowIndex(_ rowIndex: Int) -> Int? {
        a11ySetSource.rowIndex(rowIndex)
    }

    /// Captures `set_pos` / `eager_set_items` while the list expands, before offscreen rows
    /// are culled (`runtime/commit/measure/virtuals.rs`).
    mutating func captureA11ySetPositions<State>(from el: El<State>, indexed: Bool) {
        setPos = el.virtualRowSetPosValue
        eagerSetItems = (!indexed && setPos == nil) ? VirtualEagerSetItems(children: el.children) : nil
    }
}
