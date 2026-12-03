// Port of upstream `crates/rune/src/a11y/virtual_set_pos_tests.rs` (42b15002b):
// `El.virtualRowSetPos` and eager `El.virtualize` ordered-set item counting.
//
// The core resolvers (`VirtualRowSetPos`, `VirtualEagerSetItems`, `VirtualA11ySetSource`,
// `VirtualA11ySetResolver`, `RuntimeVirtualListState.a11y*`) are exercised directly and through
// real runtime expansion. The tree-level assertions (`accessibilitySnapshot()`) need the S3 hook
// in `A11y/MacOSAccessibility.swift` (VirtualIndex carries `setSource`); they are gated on
// `awaitingProjectionHook` and run once that hook lands.

import Foundation
import Testing
@testable import Rune

/// Flip to `false` once `A11y/MacOSAccessibility.swift` resolves virtual rows through
/// `VirtualA11ySetSource` (S3 hook, upstream 42b15002b `a11y/tree.rs`).
private let awaitingProjectionHook = false

private final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: Set<Int> = []
    func insert(_ i: Int) { lock.lock(); seen.insert(i); lock.unlock() }
    func clear() { lock.lock(); seen.removeAll(); lock.unlock() }
    var all: Set<Int> { lock.lock(); defer { lock.unlock() }; return seen }
}

private func find(_ node: AccessibilityNode, _ id: String) -> AccessibilityNode? {
    if node.id == id { return node }
    for c in node.children {
        if let hit = find(c, id) { return hit }
    }
    return nil
}

private func listPath<S>(_ rt: Runtime<S>, _ key: String) -> String? {
    rt.virtualLists.keys.first { $0.hasSuffix("@\(key)") || $0.hasSuffix("/\(key)") }
}

// MARK: - Fixtures

private enum FeedRow: Equatable {
    case divider(id: String, title: String)
    case article(id: String, title: String)
    var id: String {
        switch self {
        case .divider(let id, _), .article(let id, _): return id
        }
    }
}

private struct FeedState {
    var rows: [FeedRow]
    var knownTotal = true
    var containerRole = "feed"
}

private final class BuildCounts {
    var counts: [String: Int] = [:]
}

private func feedRuntime(builds: BuildCounts) -> Runtime<FeedState> {
    let initial: [FeedRow] = [
        .divider(id: "d0", title: "Today"),
        .article(id: "a1", title: "First"),
        .article(id: "a2", title: "Second"),
        .divider(id: "d1", title: "Yesterday"),
        .article(id: "a3", title: "Third"),
    ]
    return Runtime<FeedState>(state: FeedState(rows: initial), viewport: Vec2(320, 400), pixelScale: 1) { s, _ in
        let total = s.rows.filter { if case .article = $0 { return true } else { return false } }.count
        var ord = 0
        let positions: [(position: Int, size: Int?)?] = s.rows.map { row in
            switch row {
            case .divider: return nil
            case .article:
                ord += 1
                return (ord, s.knownTotal ? total : nil)
            }
        }
        let feed: El<FeedState> = col()
            .key("feed")
            .role(s.containerRole)
            .label("Timeline")
            .growth(.default)
            .virtualRows(s.rows.count, 40, key: { s, i in s.rows[i].id }, build: { s, i in
                switch s.rows[i] {
                case .divider(_, let title):
                    return text(title).h(40).role(.heading)
                case .article(let id, let title):
                    return memo(id, deps: 1) { () -> El<FeedState> in
                        builds.counts[id, default: 0] += 1
                        return el().role(.article).label(title).h(40)
                    }
                }
            })
            .virtualRowSetPos { i in i < positions.count ? positions[i] : nil }
        return col().size(320, 400).scroll(stickBottom: false).child(feed)
    }
}

private func eagerFeedRuntime() -> Runtime<Int> {
    Runtime<Int>(state: 0, viewport: Vec2(300, 150), pixelScale: 1) { _, _ in
        // 40 eager rows: every 4th (10 rows) is a heading, row 2 is an a11yHidden article -> 29 articles.
        let children: [El<Int>] = (0..<40).map { i in
            if i % 4 == 0 {
                return text("Section \(i / 4)").key("r\(i)").role(.heading).h(30)
            } else if i == 2 {
                return el().key("r\(i)").role(.article).label("Hidden").a11yHidden().h(30)
            } else {
                return memo("r\(i)", deps: 0) { () -> El<Int> in
                    el().role(.article).label("Article \(i)").h(30)
                }
            }
        }
        return col().key("scroller").size(300, 150).scroll(stickBottom: false).child(
            col().key("feed").role("feed").label("News").growth(.default).virtualize(30).children(children)
        )
    }
}

private func tableRuntime(_ containerRole: String) -> Runtime<Int> {
    Runtime<Int>(state: 0, viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
        let children: [El<Int>] = [
            text("Group").key("r0").role(.heading).h(24),
            row().key("r1").role(.row).label("First").h(24),
            row().key("r2").role(.row).label("Second").h(24),
        ]
        return col().size(300, 200).scroll(stickBottom: false).child(
            col().key("tbl").role(containerRole).label("Table").growth(.default).virtualize(24).children(children)
        )
    }
}

private let treeSpec: [(level: Int, pos: Int, size: Int)] = [(1, 1, 2), (2, 1, 3), (2, 2, 3), (2, 3, 3), (1, 2, 2)]

private func flatTreeRuntime() -> Runtime<Int> {
    Runtime<Int>(state: 0, viewport: Vec2(300, 300), pixelScale: 1) { _, _ in
        let tree: El<Int> = col().key("tree").role(.tree).label("Files").growth(.default)
            .virtualRows(treeSpec.count, 24, key: { _, i in "t\(i)" }, build: { _, i in
                let base: El<Int> = el().role(.treeItem).label("Item \(i)").level(treeSpec[i].level).h(24)
                // An explicit positionInSet on row 4 overrides the callback.
                return i == 4 ? base.positionInSet(9, size: 10) : base
            })
            .virtualRowSetPos { i in (treeSpec[i].pos, treeSpec[i].size) }
        return col().size(300, 300).scroll(stickBottom: false).child(tree)
    }
}

@Suite("Sync3355 runtime: El.virtualRowSetPos + eager virtualize set items (upstream 42b15002b)")
struct Sync3355RuntimeVirtualSetPosTests {

    // MARK: Core: RowSetPos / EagerSetItems / resolvers

    @Test("RowSetPos compares by callback identity (memo_reuse/same.rs ptr_eq)")
    func rowSetPosIdentity() {
        let a = VirtualRowSetPos { i in (i + 1, nil) }
        let b = VirtualRowSetPos { i in (i + 1, nil) }
        let aCopy = a
        #expect(a == aCopy)
        #expect(a != b, "distinct closures with identical behaviour are not the same callback")
        #expect(VirtualRowSetPos.same(nil, nil))
        #expect(!VirtualRowSetPos.same(a, nil))
        #expect(VirtualRowSetPos.same(a, aCopy))
        #expect(a.description == "RowSetPos(..)")

        let host: El<Int> = col().virtualRowSetPos { i in (i, 3) }
        let stored = host.virtualRowSetPosValue
        #expect(stored != nil)
        #expect(stored?.get(2)?.position == 2)
        #expect(stored?.get(2)?.size == 3)
        // Copies of the El share the callback, so a reused memo subtree compares equal.
        let copy = host.key("x")
        #expect(VirtualRowSetPos.same(copy.virtualRowSetPosValue, stored))
        #expect((col() as El<Int>).virtualRowSetPosValue == nil)
    }

    @Test("eager_row_kind: hidden, transparent, display:none and field rows are not items; rows are rows")
    func eagerRowKinds() {
        typealias K = VirtualEagerSetItems.RowKind
        #expect(VirtualEagerSetItems.rowKind(el().role(.article) as El<Int>) == K.item)
        for role: ElementRole in [.listItem, .option, .treeItem, .tab, .radio, .menuItem, .menuItemCheckbox, .menuItemRadio] {
            #expect(VirtualEagerSetItems.rowKind(el().role(role) as El<Int>) == K.item, "\(role)")
        }
        #expect(VirtualEagerSetItems.rowKind(row().role(.row) as El<Int>) == K.row)
        #expect(VirtualEagerSetItems.rowKind(text("H").role(.heading) as El<Int>) == K.none)
        #expect(VirtualEagerSetItems.rowKind(el() as El<Int>) == K.none, "an unroled group is not an item")
        #expect(VirtualEagerSetItems.rowKind(el().role(.article).a11yHidden() as El<Int>) == K.none)
        var transparent: El<Int> = el().role(.article)
        transparent.opacity = 0.005
        #expect(VirtualEagerSetItems.rowKind(transparent) == K.none)
        var gone: El<Int> = el().role(.article)
        gone.layout.displayNone = true
        #expect(VirtualEagerSetItems.rowKind(gone) == K.none)
        // A memo row resolves its built element's role.
        let memoRow: El<Int> = memo("sync3355-vsp-memo-kind", deps: 0) { () -> El<Int> in el().role(.article) }
        #expect(VirtualEagerSetItems.rowKind(memoRow) == K.item)
    }

    @Test("EagerSetItems counts ordered-set items across all children, before culling")
    func eagerOrdinals() {
        typealias K = VirtualEagerSetItems.RowKind
        let kinds: [K] = (0..<40).map { i in i % 4 == 0 || i == 2 ? .none : .item }
        let eager = VirtualEagerSetItems(kinds: kinds)
        #expect(eager.total(containerIsOrderedSet: true) == 29)
        #expect(eager.total(containerIsOrderedSet: false) == 29)
        #expect(eager.pos(of: 0, containerIsOrderedSet: true) == nil, "heading")
        #expect(eager.pos(of: 1, containerIsOrderedSet: true)?.ordinal == 0)
        #expect(eager.pos(of: 2, containerIsOrderedSet: true) == nil, "hidden article")
        #expect(eager.pos(of: 3, containerIsOrderedSet: true)?.ordinal == 1)
        #expect(eager.pos(of: 4, containerIsOrderedSet: true) == nil)
        #expect(eager.pos(of: 5, containerIsOrderedSet: true)?.ordinal == 2)
        // Before r21: 6 headings + 1 hidden = 7 non-items -> 14 articles before it -> 15th.
        #expect(eager.pos(of: 21, containerIsOrderedSet: true)?.ordinal == 14)
        #expect(eager.pos(of: 21, containerIsOrderedSet: true)?.total == 29)
        #expect(eager.pos(of: 40, containerIsOrderedSet: true) == nil, "out of range")

        // Rows count only inside ordered-set containers (treegrid / rowgroup).
        let table = VirtualEagerSetItems(kinds: [.none, .row, .row])
        #expect(table.total(containerIsOrderedSet: true) == 2)
        #expect(table.total(containerIsOrderedSet: false) == 0)
        #expect(table.pos(of: 1, containerIsOrderedSet: true)?.ordinal == 0)
        #expect(table.pos(of: 2, containerIsOrderedSet: true)?.ordinal == 1)
        #expect(table.pos(of: 1, containerIsOrderedSet: false) == nil)
        let mixed = VirtualEagerSetItems(kinds: [.item, .row, .none, .item])
        #expect(mixed.pos(of: 3, containerIsOrderedSet: true)?.ordinal == 2)
        #expect(mixed.pos(of: 3, containerIsOrderedSet: false)?.ordinal == 1)
        #expect(mixed.total(containerIsOrderedSet: true) == 3)
        #expect(mixed.total(containerIsOrderedSet: false) == 2)
    }

    @Test("a11y_virtual_set_pos / container_set_size / row_index resolution order")
    func setSourceResolution() {
        // Plain list: index + 1 of keys.len().
        let plain = VirtualA11ySetSource(rowCount: 5)
        #expect(plain.setPos(rowIndex: 2, containerIsOrderedSet: true)! == (3, 5, false))
        #expect(plain.containerSetSize(containerIsOrderedSet: true) == 5)
        #expect(plain.containerSetSize(containerIsOrderedSet: false) == nil)
        #expect(plain.rowIndex(4) == 4)
        #expect(plain.rowIndex(5) == nil)
        #expect(plain.setPos(rowIndex: 5, containerIsOrderedSet: true) == nil)

        // Callback: None marks a non-item; size passes through, unknown stays nil; the
        // container never falls back to the loaded row count.
        let cb = VirtualA11ySetSource(rowCount: 5, setPos: VirtualRowSetPos { i in
            i == 0 ? nil : (i, i == 4 ? nil : 999)
        }, eagerSetItems: VirtualEagerSetItems(kinds: [.item, .item, .item, .item, .item]))
        #expect(cb.setPos(rowIndex: 0, containerIsOrderedSet: true) == nil)
        #expect(cb.setPos(rowIndex: 1, containerIsOrderedSet: true)! == (1, 999, true))
        #expect(cb.setPos(rowIndex: 4, containerIsOrderedSet: true)! == (4, nil, true))
        #expect(cb.containerSetSize(containerIsOrderedSet: true) == nil)
        #expect(cb.rowIndex(1) == 1, "table row index ignores set filtering")

        // Eager: filtered ordinals and total.
        let eager = VirtualA11ySetSource(rowCount: 3, eagerSetItems: VirtualEagerSetItems(kinds: [.none, .row, .row]))
        #expect(eager.setPos(rowIndex: 0, containerIsOrderedSet: true) == nil)
        #expect(eager.setPos(rowIndex: 2, containerIsOrderedSet: true)! == (2, 2, false))
        #expect(eager.containerSetSize(containerIsOrderedSet: true) == 2)
        #expect(eager.containerSetSize(containerIsOrderedSet: false) == nil)
    }

    @Test("a11y_item_set_size and explicit positionInSet precedence")
    func itemResolution() {
        typealias R = VirtualA11ySetResolver
        #expect(R.positionInSet(explicit: 9, virtual: (2, 3, true)) == 8, "explicit position wins")
        #expect(R.positionInSet(explicit: nil, virtual: (2, 3, true)) == 1)
        #expect(R.positionInSet(explicit: nil, virtual: (0, nil, true)) == 0, "saturating_sub(1)")
        #expect(R.positionInSet(explicit: nil, virtual: nil) == nil)

        #expect(R.itemSizeOfSet(isSetItem: false, explicit: 4, levelled: false, virtual: (1, 3, false)) == nil)
        #expect(R.itemSizeOfSet(isSetItem: true, explicit: 10, levelled: true, virtual: (1, 3, true)) == 10)
        #expect(R.itemSizeOfSet(isSetItem: true, explicit: nil, levelled: true, virtual: (1, 3, true)) == 3)
        #expect(R.itemSizeOfSet(isSetItem: true, explicit: nil, levelled: true, virtual: (1, 3, false)) == nil,
                "levelled items take only callback-supplied sizes")
        #expect(R.itemSizeOfSet(isSetItem: true, explicit: nil, levelled: false, virtual: (1, nil, true)) == nil,
                "unknown total emits no size")
        #expect(R.itemSizeOfSet(isSetItem: true, explicit: nil, levelled: false, virtual: (1, 4, true)) == 4)
        #expect(R.itemSizeOfSet(isSetItem: true, explicit: nil, levelled: false, virtual: nil) == nil)
    }

    // MARK: Runtime expansion (measure/virtuals.rs)

    @Test("expansion stores setPos (no eager items) on virtualRows lists; memo rows survive prepend")
    func expansionStoresCallbackAndKeepsMemoRows() throws {
        let builds = BuildCounts()
        let rt = feedRuntime(builds: builds)
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.016)
        let path = try #require(listPath(rt, "feed"))
        let list = try #require(rt.virtualLists[path])
        #expect(list.setPos != nil)
        #expect(list.eagerSetItems == nil, "eager items are only for eager virtualize lists without a callback")
        let ordered = AccessibilityRoleRules.orderedSet(role: .group, rawRole: "feed")
        #expect(list.a11yContainerSetSize(containerIsOrderedSet: ordered) == nil, "callback suppresses keys.len() fallback")
        #expect(list.a11ySetPos(rowIndex: 0, containerIsOrderedSet: ordered) == nil, "divider d0")
        #expect(list.a11ySetPos(rowIndex: 1, containerIsOrderedSet: ordered)! == (1, 3, true))
        #expect(list.a11ySetPos(rowIndex: 4, containerIsOrderedSet: ordered)! == (3, 3, true))
        #expect(builds.counts == ["a1": 1, "a2": 1, "a3": 1])

        rt.update(at: 0.02) { s, _ in
            s.rows.insert(.article(id: "a0", title: "Prepended"), at: 0)
            s.rows.insert(.divider(id: "d-pre", title: "Earlier"), at: 0)
        }
        _ = rt.frame(at: 0.032)
        #expect(builds.counts["a0"] == 1, "new prepended row builds once")
        #expect(builds.counts["a1"] == 1, "a1 memo must not invalidate on prepend")
        #expect(builds.counts["a2"] == 1)
        #expect(builds.counts["a3"] == 1)
        let shifted = try #require(rt.virtualLists[path])
        #expect(shifted.a11ySetPos(rowIndex: 0, containerIsOrderedSet: ordered) == nil)
        #expect(shifted.a11ySetPos(rowIndex: 1, containerIsOrderedSet: ordered)! == (1, 4, true))
        #expect(shifted.a11ySetPos(rowIndex: 3, containerIsOrderedSet: ordered)! == (2, 4, true))
        #expect(shifted.a11ySetPos(rowIndex: 6, containerIsOrderedSet: ordered)! == (4, 4, true))

        rt.update(at: 0.04) { s, _ in s.knownTotal = false }
        _ = rt.frame(at: 0.048)
        let unknown = try #require(rt.virtualLists[path])
        #expect(unknown.a11ySetPos(rowIndex: 1, containerIsOrderedSet: ordered)! == (1, nil, true))
        #expect(unknown.a11yContainerSetSize(containerIsOrderedSet: ordered) == nil)
    }

    @Test("expansion never invokes the callback; it captures it for mounted-row a11y passes")
    func expansionDoesNotInvokeCallback() throws {
        let called = CallLog()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            col().size(300, 200).scroll(stickBottom: false).child(
                col().key("rows").role("feed").label("Big feed").growth(.default)
                    .virtualRows(1_000, 25, key: { _, i in "r\(i)" }, build: { _, i in
                        el().role(.article).label("Row \(i)").h(25)
                    })
                    .virtualRowSetPos { i in
                        called.insert(i)
                        return i == 0 ? nil : (i, 999)
                    }
            )
        }
        for _ in 0..<4 { _ = rt.frame(at: 0) }
        let path = try #require(listPath(rt, "rows"))
        let list = try #require(rt.virtualLists[path])
        let mounted = list.lastMountedRange
        #expect(mounted.count < 150, "list must be windowed: \(mounted)")
        #expect(called.all.isEmpty, "commit/layout must not call the a11y callback")
        for i in mounted { _ = list.a11ySetPos(rowIndex: i, containerIsOrderedSet: true) }
        #expect(called.all == Set(mounted))
        #expect(list.a11ySetPos(rowIndex: 0, containerIsOrderedSet: true) == nil, "None suppresses an article row")
    }

    @Test("eager virtualize captures item ordinals over all children even when rows are culled")
    func eagerExpansionCountsOffscreenRows() throws {
        let rt = eagerFeedRuntime()
        for _ in 0..<4 { _ = rt.frame(at: 0) }
        let path = try #require(listPath(rt, "feed"))
        let list = try #require(rt.virtualLists[path])
        #expect(list.lastMountedRange.upperBound < 40, "offscreen rows must be culled: \(list.lastMountedRange)")
        #expect(list.setPos == nil)
        let eager = try #require(list.eagerSetItems)
        #expect(eager.total(containerIsOrderedSet: true) == 29)
        #expect(list.a11yContainerSetSize(containerIsOrderedSet: true) == 29)
        #expect(list.a11ySetPos(rowIndex: 0, containerIsOrderedSet: true) == nil)
        #expect(list.a11ySetPos(rowIndex: 1, containerIsOrderedSet: true)?.pos == 1)
        #expect(list.a11ySetPos(rowIndex: 3, containerIsOrderedSet: true)?.pos == 2)
        #expect(list.a11ySetPos(rowIndex: 5, containerIsOrderedSet: true)?.pos == 3)
        #expect(list.a11ySetPos(rowIndex: 21, containerIsOrderedSet: true)! == (15, 29, false))
    }

    // MARK: Tree level (await the S3 projection hook)

    @Test("feed: dividers excluded, positions shift on prepend, unknown totals omit sizeOfSet",
          .disabled(if: awaitingProjectionHook, "awaits the S3 MacOSAccessibility VirtualIndex.setSource hook"))
    func treeFeedPositions() throws {
        let builds = BuildCounts()
        let rt = feedRuntime(builds: builds)
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.016)

        // 1. 3 articles report 1..3 of 3; dividers get no position.
        var snap = rt.accessibilitySnapshot()
        #expect(find(snap, "feed")?.sizeOfSet == 3, "feed setSize must equal the article count, not 5")
        #expect(find(snap, "d0")?.positionInSet == nil)
        #expect(find(snap, "d1")?.positionInSet == nil)
        #expect(find(snap, "a1")?.positionInSet == 0)
        #expect(find(snap, "a2")?.positionInSet == 1)
        #expect(find(snap, "a3")?.positionInSet == 2)
        // swift-rune convention: virtual items carry their set size beside the container
        // (upstream AccessKit leaves it on the unlevelled feed only).
        #expect(find(snap, "a1")?.sizeOfSet == 3)

        // 2. Prepend a divider + article: memo rows do not rebuild; positions shift to 1..4 of 4.
        rt.update(at: 0.02) { s, _ in
            s.rows.insert(.article(id: "a0", title: "Prepended"), at: 0)
            s.rows.insert(.divider(id: "d-pre", title: "Earlier"), at: 0)
        }
        _ = rt.frame(at: 0.032)
        snap = rt.accessibilitySnapshot()
        #expect(builds.counts == ["a0": 1, "a1": 1, "a2": 1, "a3": 1])
        #expect(find(snap, "feed")?.sizeOfSet == 4)
        #expect(find(snap, "d-pre")?.positionInSet == nil)
        #expect(find(snap, "d0")?.positionInSet == nil)
        #expect(find(snap, "a0")?.positionInSet == 0)
        #expect(find(snap, "a1")?.positionInSet == 1)
        #expect(find(snap, "a2")?.positionInSet == 2)
        #expect(find(snap, "a3")?.positionInSet == 3)

        // 3. Unknown total: no sizeOfSet on the container (no keys.len() fallback) or items.
        rt.update(at: 0.04) { s, _ in s.knownTotal = false }
        _ = rt.frame(at: 0.048)
        snap = rt.accessibilitySnapshot()
        #expect(find(snap, "feed")?.sizeOfSet == nil, "unknown total must suppress the container fallback")
        #expect(find(snap, "a0")?.positionInSet == 0)
        #expect(find(snap, "a0")?.sizeOfSet == nil)
        #expect(find(snap, "a3")?.positionInSet == 3)
        #expect(find(snap, "a3")?.sizeOfSet == nil)

        // 4. Non-ordered-set container (`log`): unknown omits item size; known restores it.
        rt.update(at: 0.05) { s, _ in s.containerRole = "log" }
        _ = rt.frame(at: 0.064)
        snap = rt.accessibilitySnapshot()
        #expect(find(snap, "feed")?.sizeOfSet == nil)
        #expect(find(snap, "a0")?.positionInSet == 0)
        #expect(find(snap, "a0")?.sizeOfSet == nil)
        rt.update(at: 0.07) { s, _ in s.knownTotal = true }
        _ = rt.frame(at: 0.08)
        snap = rt.accessibilitySnapshot()
        #expect(find(snap, "feed")?.sizeOfSet == nil)
        #expect(find(snap, "a0")?.sizeOfSet == 4)
        #expect(find(snap, "a3")?.sizeOfSet == 4)
    }

    @Test("callback runs only for mounted rows; None suppresses an item role",
          .disabled(if: awaitingProjectionHook, "awaits the S3 MacOSAccessibility VirtualIndex.setSource hook"))
    func treeCallbackOnlyMounted() throws {
        let called = CallLog()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            col().size(300, 200).scroll(stickBottom: false).child(
                col().key("rows").role("feed").label("Big feed").growth(.default)
                    .virtualRows(1_000, 25, key: { _, i in "r\(i)" }, build: { _, i in
                        el().role(.article).label("Row \(i)").h(25)
                    })
                    .virtualRowSetPos { i in
                        called.insert(i)
                        return i == 0 ? nil : (i, 999)
                    }
            )
        }
        for _ in 0..<4 { _ = rt.frame(at: 0) }
        let path = try #require(listPath(rt, "rows"))
        let mounted = try #require(rt.virtualLists[path]).lastMountedRange
        #expect(mounted.count < 150, "list must be windowed: \(mounted)")
        called.clear()

        let snap = rt.accessibilitySnapshot()
        let seen = called.all
        #expect(!seen.isEmpty, "callback must run for mounted rows")
        #expect(seen.allSatisfy { mounted.contains($0) }, "never for unmounted rows; mounted=\(mounted) called=\(seen)")
        #expect(find(snap, "rows")?.sizeOfSet == 999)
        let r0 = try #require(find(snap, "r0"))
        #expect(r0.positionInSet == nil, "None from the callback omits position")
        #expect(r0.sizeOfSet == nil, "None from the callback omits size")
        #expect(find(snap, "r1")?.positionInSet == 0)
    }

    @Test("levelled flat trees take callback sizes; an explicit row positionInSet wins",
          .disabled(if: awaitingProjectionHook, "awaits the S3 MacOSAccessibility VirtualIndex.setSource hook"))
    func treeLevelledFlatTree() {
        let rt = flatTreeRuntime()
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.016)
        let snap = rt.accessibilitySnapshot()
        #expect(find(snap, "t0")?.positionInSet == 0)
        #expect(find(snap, "t0")?.sizeOfSet == 2)
        #expect(find(snap, "t1")?.positionInSet == 0)
        #expect(find(snap, "t1")?.sizeOfSet == 3)
        #expect(find(snap, "t2")?.positionInSet == 1)
        #expect(find(snap, "t2")?.sizeOfSet == 3)
        #expect(find(snap, "t4")?.positionInSet == 8)
        #expect(find(snap, "t4")?.sizeOfSet == 10)
    }

    @Test("eager virtualize counts only visible ordered-set items, including offscreen rows",
          .disabled(if: awaitingProjectionHook, "awaits the S3 MacOSAccessibility VirtualIndex.setSource hook"))
    func treeEagerCounts() throws {
        let rt = eagerFeedRuntime()
        for _ in 0..<4 { _ = rt.frame(at: 0) }
        var snap = rt.accessibilitySnapshot()
        #expect(find(snap, "feed")?.sizeOfSet == 29, "eager virtualize counts only visible ordered-set items")
        #expect(find(snap, "r0")?.positionInSet == nil, "heading has no position")
        #expect(find(snap, "r1")?.positionInSet == 0, "first article is 1")
        #expect(find(snap, "r2") == nil, "a11yHidden article is omitted from the tree")
        #expect(find(snap, "r3")?.positionInSet == 1, "second visible article skips hidden r2")
        #expect(find(snap, "r4")?.positionInSet == nil, "second heading has no position")
        #expect(find(snap, "r5")?.positionInSet == 2, "third visible article skips heading r4")

        rt.update(at: 0) { _, tx in tx.scrollKeyTo("r21", at: 0) }
        var t = 0.0
        for _ in 0..<6 {
            t += 0.016
            _ = rt.frame(at: t)
        }
        snap = rt.accessibilitySnapshot()
        #expect(find(snap, "feed")?.sizeOfSet == 29)
        #expect(find(snap, "r21")?.positionInSet == 14)
        #expect(find(snap, "r20")?.positionInSet == nil)
    }

    @Test("eager virtualize rows count in a treegrid but not a plain grid",
          .disabled(if: awaitingProjectionHook, "awaits the S3 MacOSAccessibility VirtualIndex.setSource hook"))
    func treeTreegridVsGrid() {
        // TreeGrid is an ordered set and a table: rows get 1..2 of 2 while keeping
        // rowCount 3 and rowIndex 2, 3 (0-based 1, 2).
        let tg = tableRuntime("treegrid")
        _ = tg.frame(at: 0)
        _ = tg.frame(at: 0.016)
        var snap = tg.accessibilitySnapshot()
        #expect(find(snap, "tbl")?.sizeOfSet == 2)
        #expect(find(snap, "tbl")?.rowCount == 3)
        #expect(find(snap, "r0")?.positionInSet == nil)
        #expect(find(snap, "r1")?.positionInSet == 0)
        #expect(find(snap, "r1")?.rowIndex == 1)
        #expect(find(snap, "r2")?.positionInSet == 1)
        #expect(find(snap, "r2")?.rowIndex == 2)

        // A plain grid is not an ordered set: rowCount/rowIndex only.
        let grid = tableRuntime("grid")
        _ = grid.frame(at: 0)
        _ = grid.frame(at: 0.016)
        snap = grid.accessibilitySnapshot()
        #expect(find(snap, "tbl")?.sizeOfSet == nil)
        #expect(find(snap, "tbl")?.rowCount == 3)
        #expect(find(snap, "r1")?.positionInSet == nil)
        #expect(find(snap, "r1")?.rowIndex == 1)
    }
}
