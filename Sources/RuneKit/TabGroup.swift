import Rune

// MARK: - TabGroup (`rune_kit::shell::tab_strip::group`, upstream e56a8096b)
//
// Tab groups for `TabStrip`: normalizing group ranges, partitioning the strip into draggable
// units (groups + ungrouped tabs), and each group's drag lane. The header and ghost builders
// live with the strip (`TabStrip.buildGroupHeader` / `buildGroupGhost`), the gesture half in
// `TabGroupDrag.swift`.

/// A drop that moved tab group `id` across the strip (`TabGroupReorder`, `TabStrip.onGroupReorder`).
public struct TabGroupReorder: Sendable, Equatable {
    /// The dragged group's id.
    public var id: String
    /// Original contiguous tab range (`start..<end`) owned by the group.
    public var from: Range<Int>
    /// Destination start index in the tab list after removing `from`:
    /// `let moved = tabs[from]; tabs.removeSubrange(from); tabs.insert(contentsOf: moved, at: to)`.
    public var to: Int
    /// Original 0-based index among the strip's groups (in strip order).
    public var fromGroup: Int
    /// Destination 0-based index among the strip's groups after removing `fromGroup`.
    public var toGroup: Int
    /// Ordered member tab IDs belonging to the group.
    public var tabIds: [String]

    public init(id: String, from: Range<Int>, to: Int, fromGroup: Int, toGroup: Int, tabIds: [String]) {
        self.id = id
        self.from = from
        self.to = to
        self.fromGroup = fromGroup
        self.toGroup = toGroup
        self.tabIds = tabIds
    }
}

/// A tab group dragged off the strip and released (`TabGroupTearOut`, `TabStrip.onGroupTearOut`):
/// the app opens the group in a window of its own.
public struct TabGroupTearOut: Sendable, Equatable {
    public var id: String
    public var range: Range<Int>
    /// Ordered member tab IDs belonging to the group.
    public var tabIds: [String]
    /// Pointer travel since the press, in points.
    public var offset: Vec2
    /// Where it was released, in window points.
    public var windowPoint: Vec2?
    /// The same point on the desktop in physical pixels (`Drag::screen_point`), for placing the
    /// new window under the pointer. `nil` headless.
    public var screenPoint: (Int32, Int32)?

    public init(
        id: String,
        range: Range<Int>,
        tabIds: [String],
        offset: Vec2,
        windowPoint: Vec2? = nil,
        screenPoint: (Int32, Int32)? = nil
    ) {
        self.id = id
        self.range = range
        self.tabIds = tabIds
        self.offset = offset
        self.windowPoint = windowPoint
        self.screenPoint = screenPoint
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.range == rhs.range && lhs.tabIds == rhs.tabIds && lhs.offset == rhs.offset
            && lhs.windowPoint == rhs.windowPoint && lhs.screenPoint?.0 == rhs.screenPoint?.0
            && lhs.screenPoint?.1 == rhs.screenPoint?.1
    }
}

/// The pointer moving a torn-out tab group, or bringing it back to the strip (`torn` false),
/// while the button is still down (`TabGroupTearMove`, `TabStrip.onGroupTearMove`): the app can
/// open the group's window now and move it with the pointer, handing off with
/// `TabDragState.handOff()`.
public struct TabGroupTearMove: Sendable, Equatable {
    public var id: String
    public var range: Range<Int>
    /// Ordered member tab IDs belonging to the group.
    public var tabIds: [String]
    /// Off the strip; false once the group came back within the reattach distance.
    public var torn: Bool
    /// Where the press landed in the group header, in points from its top-left.
    public var grab: Vec2
    /// The pointer in window points.
    public var windowPoint: Vec2
    /// The pointer on the desktop in physical pixels. `nil` headless.
    public var screenPoint: (Int32, Int32)?

    public init(
        id: String,
        range: Range<Int>,
        tabIds: [String],
        torn: Bool,
        grab: Vec2,
        windowPoint: Vec2,
        screenPoint: (Int32, Int32)? = nil
    ) {
        self.id = id
        self.range = range
        self.tabIds = tabIds
        self.torn = torn
        self.grab = grab
        self.windowPoint = windowPoint
        self.screenPoint = screenPoint
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.range == rhs.range && lhs.tabIds == rhs.tabIds && lhs.torn == rhs.torn
            && lhs.grab == rhs.grab && lhs.windowPoint == rhs.windowPoint
            && lhs.screenPoint?.0 == rhs.screenPoint?.0 && lhs.screenPoint?.1 == rhs.screenPoint?.1
    }
}

/// A named group of contiguous tabs in a `TabStrip` (`TabGroup`, `TabStrip.groups`): a draggable
/// header chip ahead of its member tabs that reorders or tears out the whole group as one unit,
/// and optionally collapses or tints its tabs.
public struct TabGroup<State> {
    public var id: String
    public var range: Range<Int>
    public var header: El<State>
    public var headerLength: Float
    public var isCollapsed: Bool
    public var accent: Color?
    public var explicitTabIds: [String]?
    public var wrap: ((El<State>) -> El<State>)?

    /// A group identified by `id` owning the contiguous tab range `range` (`start..<end` in the
    /// strip's tabs), preceded by `header` (`headerLength` points along the strip: width in a
    /// horizontal strip, height in a vertical one). The header wrapper is keyed `g-{id}`.
    ///
    /// An empty range (`at..<at`) places a header with no tabs in the strip's tab list (for
    /// example when the app omits collapsed tabs); use `tabIds(_:)` to supply the group's
    /// ordered member tab IDs for tear-out callbacks (`TabGroup::new`).
    public init(_ id: String, range: Range<Int>, header: El<State>, headerLength: Float) {
        self.id = id
        self.range = range
        self.header = header
        self.headerLength = max(0, headerLength)
        self.isCollapsed = false
        self.accent = nil
        self.explicitTabIds = nil
        self.wrap = nil
    }

    /// Whether the group's member tabs are collapsed behind its header chip (default `false`).
    /// When `true`, tabs in `range` are hidden from layout and rendering while the header
    /// remains visible, draggable, reorderable, and tear-out-able with all member tab IDs.
    public func collapsed(_ on: Bool) -> Self { var c = self; c.isCollapsed = on; return c }
    /// Optional accent colour drawn along expanded member tabs (bottom edge horizontally,
    /// leading edge vertically).
    public func color(_ color: Color) -> Self { var c = self; c.accent = color; return c }
    /// Explicit ordered member tab IDs for group reorder and tear-out callbacks (useful when the
    /// app omits collapsed tabs from `TabStrip.tabs` and passes an empty `range`). When omitted,
    /// IDs are collected automatically from the tabs in `range`.
    public func tabIds<S: Sequence>(_ ids: S) -> Self where S.Element == String {
        var c = self
        c.explicitTabIds = Array(ids)
        return c
    }
    /// Wraps the built group header element (for example, to attach a context menu handler).
    public func decorate(_ f: @escaping (El<State>) -> El<State>) -> Self { var c = self; c.wrap = f; return c }
}

/// One top-level draggable unit in the unpinned strip: either an ungrouped tab or a whole group
/// (header + all member tabs, whether expanded or collapsed) (`group::StripUnit`).
struct TabStripUnit: Sendable, Equatable {
    var tabRange: Range<Int>
    var groupIndex: Int?
    /// Visual length of the whole unit along the strip axis, including its trailing gap.
    var span: Float
}

/// A group's drag geometry and lane bounds (all unpinned units it may reorder across)
/// (`group::GroupLane`).
struct TabGroupLane: Sendable {
    var id: String
    var groupIndex: Int
    var unitIndex: Int
    /// Unit range this group may reorder within: `loUnit..<hiUnit`.
    var loUnit: Int
    var hiUnit: Int
    var range: Range<Int>
    var tabIds: [String]
    var headerPitch: Float
    var dragSpan: Float
    var units: [TabStripUnit]
    var tear: TearOutSpec?

    /// Minimum clamped travel along the strip (dragging to `loUnit`).
    func minDelta() -> Float {
        -units[loUnit..<unitIndex].reduce(0) { $0 + $1.span }
    }

    /// Maximum clamped travel along the strip (dragging to `hiUnit - 1`).
    func maxDelta() -> Float {
        guard unitIndex + 1 < hiUnit else { return 0 }
        return units[(unitIndex + 1)..<hiUnit].reduce(0) { $0 + $1.span }
    }

    /// Whether `along` is still over the group's strip lane (within one header pitch of either
    /// end), used to decide when a torn-out group reattaches.
    func over(_ along: Float) -> Bool {
        let margin = max(headerPitch, 1)
        return along >= minDelta() - margin && along <= maxDelta() + margin
    }

    /// Resolves a pointer travel `along` into `(toUnit, clampedDelta, toTab, toGroup)`.
    ///
    /// Crossing a neighbour unit happens when `delta` reaches half that unit's visual span past
    /// all previously crossed units — monotonic and hysteresis-free across variable-width groups
    /// and ungrouped tabs, never splitting another group.
    func resolve(_ along: Float) -> (Int, Float, Int, Int) {
        let delta = min(max(along, min(minDelta(), 0)), max(maxDelta(), 0))
        var toUnit = unitIndex
        if delta > 0 {
            var acc: Float = 0
            var u = unitIndex + 1
            while u < hiUnit {
                let span = units[u].span
                guard delta >= acc + span * 0.5 else { break }
                acc += span
                toUnit = u
                u += 1
            }
        } else if delta < 0 {
            var acc: Float = 0
            var u = unitIndex - 1
            while u >= loUnit {
                let span = units[u].span
                guard delta <= -(acc + span * 0.5) else { break }
                acc += span
                toUnit = u
                u -= 1
            }
        }
        let (toTab, toGroup) = destination(toUnit)
        return (toUnit, delta, toTab, toGroup)
    }

    /// Maps a destination unit index `toUnit` to `(toTab, toGroup)`:
    /// - `toTab`: start index in the tab list after removing `range`
    /// - `toGroup`: index among the strip's groups after removing `groupIndex`
    func destination(_ toUnit: Int) -> (Int, Int) {
        if toUnit == unitIndex {
            return (range.lowerBound, groupIndex)
        } else if toUnit > unitIndex {
            let passed = units[(unitIndex + 1)...toUnit].filter { $0.groupIndex != nil }.count
            let toTab = max(0, units[toUnit].tabRange.upperBound - range.count)
            return (toTab, groupIndex + passed)
        } else {
            let passed = units[toUnit..<unitIndex].filter { $0.groupIndex != nil }.count
            return (units[toUnit].tabRange.lowerBound, max(0, groupIndex - passed))
        }
    }
}

/// Groups normalized against the strip's tab slots, before horizontal tab width is computed
/// (`group::PreparedGroups`).
struct PreparedTabGroups<State> {
    var groups: [TabGroup<State>]
    var tabIds: [[String]]
    /// Which group (index into `groups`) each tab belongs to, if any.
    var tabGroup: [Int?]
    /// Tabs hidden because their owning group is collapsed.
    var hidden: [Bool]
    /// Extra strip room taken by group headers at each tab index (`0...count`).
    var headerRoom: [Float]
    /// Group start/end boundaries (`0...count`) that confine single-tab reorders.
    var boundaries: [Bool]
    /// Where a group header stands before tab `i` (`0...count`).
    var starts: [Bool]

    /// `PreparedGroups::prepare`. Each header takes its length plus the list's gap after it, as a
    /// `TabBreak` does in this port's strip (the strip's row/column gap stands between children).
    static func prepare(_ input: [TabGroup<State>], slots: [TabSlot], pinned: Int, gap: Float) -> Self {
        let count = slots.count
        var groups = input.map { g -> TabGroup<State> in
            var g = g
            let start = min(max(g.range.lowerBound, pinned), count)
            let end = min(max(g.range.upperBound, start), count)
            g.range = start..<end
            g.headerLength = max(0, g.headerLength)
            return g
        }
        // A stable sort by `(start, end)`, as `sort_by_key`.
        groups = groups.enumerated().sorted { lhs, rhs in
            let l = lhs.element.range, r = rhs.element.range
            if l.lowerBound != r.lowerBound { return l.lowerBound < r.lowerBound }
            if l.upperBound != r.upperBound { return l.upperBound < r.upperBound }
            return lhs.offset < rhs.offset
        }.map(\.element)
        // Enforce strictly non-overlapping group ranges defensively.
        var cursor = pinned
        for i in groups.indices {
            let start = max(groups[i].range.lowerBound, cursor)
            let end = max(groups[i].range.upperBound, start)
            groups[i].range = start..<end
            cursor = end
        }

        var tabGroup = [Int?](repeating: nil, count: count)
        var hidden = [Bool](repeating: false, count: count)
        var boundaries = [Bool](repeating: false, count: count + 1)
        var starts = [Bool](repeating: false, count: count + 1)
        var headerRoom = [Float](repeating: 0, count: count + 1)
        var tabIds: [[String]] = []
        tabIds.reserveCapacity(groups.count)
        for (gi, g) in groups.enumerated() {
            boundaries[g.range.lowerBound] = true
            boundaries[g.range.upperBound] = true
            starts[g.range.lowerBound] = true
            for i in g.range {
                tabGroup[i] = gi
                if g.isCollapsed { hidden[i] = true }
            }
            tabIds.append(g.explicitTabIds ?? slots[g.range].map(\.id))
            headerRoom[g.range.lowerBound] += g.headerLength + gap
        }
        return Self(groups: groups, tabIds: tabIds, tabGroup: tabGroup, hidden: hidden, headerRoom: headerRoom, boundaries: boundaries, starts: starts)
    }

    /// Partitions the unpinned strip into draggable units and builds each group's drag lane
    /// (`PreparedGroups::layout`).
    func layout(pitches: [Float], pinned: Int, broken: [Bool], gap: Float, tear: TearOutSpec?) -> TabGroupLayout {
        let count = pitches.count
        var units: [TabStripUnit] = []
        var tabUnit = [Int?](repeating: nil, count: count)
        var groupUnit = [Int](repeating: 0, count: groups.count)
        var nextGroup = 0
        var i = pinned
        while i <= count {
            while nextGroup < groups.count && groups[nextGroup].range.lowerBound == i {
                let g = groups[nextGroup]
                let u = units.count
                groupUnit[nextGroup] = u
                let membersSpan = g.range.reduce(Float(0)) { $0 + pitches[$1] }
                units.append(TabStripUnit(tabRange: g.range, groupIndex: nextGroup, span: g.headerLength + gap + membersSpan))
                for j in g.range { tabUnit[j] = u }
                i = g.range.upperBound
                nextGroup += 1
            }
            if i >= count { break }
            // Tab `i` is ungrouped.
            tabUnit[i] = units.count
            units.append(TabStripUnit(tabRange: i..<(i + 1), groupIndex: nil, span: pitches[i]))
            i += 1
        }

        let totalUnits = pinned + units.count
        let groupTear = tear.flatMap { (totalUnits > 1 || $0.lone) ? $0 : nil }

        // An explicit `TabBreak` at index `b` acts as a barrier between unit `u - 1` and `u` when
        // `units[u - 1]` started strictly before `b` and `units[u]` starts at `b`.
        var barrier = [Bool](repeating: false, count: units.count)
        if units.count > 1 {
            for u in 1..<units.count {
                let b = units[u].tabRange.lowerBound
                if units[u - 1].tabRange.lowerBound < b && broken[b] { barrier[u] = true }
            }
        }

        let lanes: [TabGroupLane] = groups.enumerated().map { gi, g in
            let u = groupUnit[gi]
            let lo = (0...u).reversed().first(where: { barrier[$0] }) ?? 0
            let hi = (u + 1 < units.count ? ((u + 1)..<units.count).first(where: { barrier[$0] }) : nil) ?? units.count
            return TabGroupLane(
                id: g.id,
                groupIndex: gi,
                unitIndex: u,
                loUnit: lo,
                hiUnit: hi,
                range: g.range,
                tabIds: tabIds[gi],
                headerPitch: g.headerLength + gap,
                dragSpan: units[u].span,
                units: units,
                tear: groupTear
            )
        }
        return TabGroupLayout(tabUnit: tabUnit, lanes: lanes)
    }
}

/// `group::GroupLayout`.
struct TabGroupLayout: Sendable {
    var tabUnit: [Int?]
    var lanes: [TabGroupLane]
}
