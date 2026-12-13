#if !RuneKitCoreOnly || RuneKitSortable
import Testing
import Rune
@testable import RuneKit

@Suite("Sortable cross-group and nested drops")
struct SortableGroupedDropTests {
    struct Model {
        var sortable = SortableState()
        var moves: [SortableMultiMove] = []
        var single: [SortableMove] = []
        var drops: [SortableDropOnto] = []
    }

    final class Driver {
        let rt: Runtime<Model>
        var state: Model { rt.state }
        var time = 0.0

        static func group(_ id: String, _ names: [String]) -> SortableGroup<Model> {
            let items = names.map { name in
                SortableItem<Model>(name, "Item \(name)", el().h(32).wFull())
                    .selected(name == "a" || name == "c")
            }
            return SortableGroup<Model>(id, "Group \(id)")
                .description(id == "one" ? "Extra information" : "   ")
                .items(items).collapsed(id == "closed")
        }

        init(style: SortableDragPresentation = .lift, attach: Bool = true) {
            rt = Runtime(state: Model(), viewport: Vec2(280, 460)) { state, _ in
                var list = SortableList<Model>("demo")
                    .groups([Self.group("one", ["a", "b", "c"]), Self.group("two", ["d", "e"]),
                             Self.group("empty", []), Self.group("closed", ["f", "g"])])
                    .state(state.sortable, \.sortable)
                    .dragPresentation(style)
                    .canDropOnto { _, ids, dest in !ids.contains(dest) }
                    .onMove { $0.single.append($1) }
                if attach {
                    list = list.onMoveMulti { $0.moves.append($1) }
                        .onDropOnto { $0.drops.append($1) }
                }
                return list.build(.neutral(dark: false))
            }
            rt.frame(at: time)
            frame()
        }

        func frame() { time += 0.016; rt.frame(at: time) }
        func point(_ key: String, _ fraction: Float = 0.5) throws -> Vec2 {
            let r = try #require(rt.element(byKey: key)?.rect)
            return Vec2(r[0] + 30, r[1] + r[3] * fraction)
        }
        func down(_ id: String) throws { rt.pointerDown(at: try point(itemKey("demo", id)), at: time); frame() }
        func move(_ p: Vec2) { rt.pointerMove(to: p, at: time); frame() }
        func up(_ p: Vec2) { rt.pointerUp(at: p, at: time); frame() }
        func group(_ id: String) -> AccessibilityNode? {
            func visit(_ node: AccessibilityNode) -> AccessibilityNode? {
                if node.id == groupKey("demo", id) { return node }
                for child in node.children {
                    if let n = visit(child) { return n }
                }
                return nil
            }
            return visit(rt.accessibilitySnapshot())
        }
    }

    @Test func groupDescriptionsAndMultiRowMovesIntoHeadersAndEmptyGroups() throws {
        for (key, group, index) in [
            ("demo-empty-empty", "empty", 0),
            (groupHeaderKey("demo", "two"), "two", 2),
            (groupHeaderKey("demo", "closed"), "closed", 2)
        ] {
            let d = Driver()
            #expect(d.group("one")?.help == "Extra information")
            #expect(d.group("two")?.help == nil)
            try d.down("c")
            let dest = try d.point(key)
            d.move(dest)
            #expect(d.state.sortable.draggingIds == ["a", "c"])
            #expect(d.state.sortable.target?.group == group)
            #expect(d.state.sortable.target?.onHeader == (group != "empty"))
            d.up(dest)
            #expect(d.state.moves == [.init(itemIds: ["a", "c"], toGroup: group, toIndex: index)])
            #expect(d.state.single.isEmpty && d.state.drops.isEmpty)
        }
    }

    @Test func groupedNestingRetainsTargetGroupAndUsesNoGapOrShift() throws {
        for style in [SortableDragPresentation.indicator, .lift, .ghost()] {
            let d = Driver(style: style)
            try d.down("a")
            d.move(try d.point(itemKey("demo", "c")))
            #expect(d.state.sortable.dropOntoTarget == nil)
            let target = try d.point(itemKey("demo", "d"))
            d.move(target)
            #expect(d.state.sortable.isDropOntoTarget("two", "d"))
            #expect(d.state.sortable.target == nil)
            #expect(d.rt.element(byKey: "demo-drop-bar") == nil)
            #expect(d.state.sortable.itemShift(group: "one", index: 0, gap: 4) > 0)
            for i in 0..<2 { #expect(d.state.sortable.itemShift(group: "two", index: i, gap: 4) == 0) }
            for i in 1..<3 { #expect(d.state.sortable.itemShift(group: "one", index: i, gap: 4) == 0) }
            d.up(target)
            #expect(d.state.drops == [.init(itemIds: ["a", "c"], targetId: "d", targetGroup: "two")])
            #expect(d.state.moves.isEmpty && d.state.single.isEmpty)
        }
    }

    @Test func missingMultiAndDropCallbacksDoNotTurnIntoSingleMoves() throws {
        for fraction in [Float(0.5), 0.9] {
            let d = Driver(attach: false)
            try d.down("a")
            let target = try d.point(itemKey("demo", "d"), fraction)
            d.move(target); d.up(target)
            #expect(!d.state.sortable.isActive)
            #expect(d.state.single.isEmpty && d.state.moves.isEmpty && d.state.drops.isEmpty)
        }
    }

    @Test func keyboardLiftAndAltArrowOnlyReorderEvenWhenNestingIsEnabled() {
        for direct in [false, true] {
            let d = Driver()
            d.rt.update(at: d.time) { _, tx in tx.focus(itemKey("demo", "b"), ring: true) }
            d.frame()
            func key(_ key: Key, _ mods: Mods = .none) {
                _ = d.rt.keyDown(KeyEvent(key: key, mods: mods), at: d.time)
                d.frame()
            }
            if direct { key(.arrowDown, Mods(alt: true)) }
            else { key(.space); key(.arrowDown); key(.enter) }
            #expect(d.state.moves == [.init(itemIds: ["b"], toGroup: "one", toIndex: 2)])
            #expect(d.state.single.isEmpty && d.state.drops.isEmpty)
        }
    }
}
#endif
