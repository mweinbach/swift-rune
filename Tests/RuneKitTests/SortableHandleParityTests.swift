#if !RuneKitCoreOnly || RuneKitSortable
import Testing
import Rune
@testable import RuneKit

@Suite("Sortable drag handles and scoped focus")
struct SortableHandleParityTests {
    struct Model {
        var sortable = SortableState()
        var order = ["a", "b", "c"]
        var presentation = SortableDragPresentation.lift
        var keyboard = SortableKeyboardMode.standard
        var virtual = false
        var sharedKey: String?
        var customLabels = false
        var locked: Set<String> = []
        var fullRows: Set<String> = []
        var pressable: Set<String> = []
        var moves: [SortableMove] = []
        var bodyDrags = 0
        var starts = 0
        var presses: [String] = []

        func rowItem(_ id: String) -> SortableItem<Self> {
            let labels = customLabels, key = sharedKey
            var item: SortableItem<Self>
            if fullRows.contains(id) {
                item = .init(id, id, el().key("body-\(id)").h(40).wFull())
            } else {
                item = .withHandle(id, id) { handle in
                    var grip: El<Self> = el().size(28, 40).child(text("::"))
                    if let key { grip = grip.key(key) }
                    if labels { grip = grip.label("Move \(id)") }
                    let body: El<Self> = el().key("body-\(id)").h(40).grow(1)
                        .onDrag { (model: inout Self, d: Drag, _: inout Tx) in
                            if case .move = d.phase { model.bodyDrags += 1 }
                        }.child(text(id))
                    return row().wFull().h(40).child(body).child(handle.bind(grip))
                }
            }
            if pressable.contains(id) { item = item.onPress { $0.presses.append(id) } }
            return item.draggable(!locked.contains(id))
        }

        func view() -> El<Self> {
            var list = SortableList<Self>("hlist").gap(4).state(sortable, \.sortable)
                .keyboardMode(keyboard).dragPresentation(presentation)
                .onDragStart { $0.starts += 1 }
                .onMoveTx { state, move, tx in
                    applySingleMove(&state.order, from: move.fromIndex, to: move.toIndex)
                    state.moves.append(move)
                    tx.instant()
                }
            if virtual {
                list = list.virtualRows(order.count, 40, id: { $0.order[$1] },
                                        build: { $0.rowItem($0.order[$1]) })
                    .virtualRowsVersion(moves.count)
            } else { list = list.items(order.map(rowItem)) }
            return col().sizeFull().child(list.build(.neutral(dark: true)))
        }
    }

    final class Driver {
        let rt: Runtime<Model>
        var time = 0.0
        var state: Model { rt.state }

        init(_ model: Model) {
            rt = Runtime(state: model, viewport: Vec2(260, 220)) { model, _ in model.view() }
            rt.setFullKeyboardAccess(true)
            rt.frame(at: time)
            frames()
        }

        func frames(_ count: Int = 2) {
            for _ in 0..<count { time += 1 / 60; rt.frame(at: time) }
        }

        func point(_ key: String, _ fraction: Float = 0.5) throws -> Vec2 {
            let rect = try #require(rt.element(byKey: key)?.rect)
            return Vec2(rect[0] + rect[2] / 2, rect[1] + rect[3] * fraction)
        }

        func down(_ point: Vec2) {
            rt.pointerMove(to: point, at: time)
            rt.pointerDown(at: point, at: time)
            frames(1)
        }

        func move(_ point: Vec2) { rt.pointerMove(to: point, at: time); frames(1) }
        func up(_ point: Vec2) { rt.pointerUp(at: point, at: time); frames(3) }

        func key(_ key: Key, _ mods: Mods = .none) {
            _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: time)
            frames(3)
        }

        func actions(_ key: String) -> [String]? {
            func find(_ node: AccessibilityNode) -> [String]? {
                if node.id == key { return node.customActions.map(\.description) }
                for child in node.children {
                    if let actions = find(child) { return actions }
                }
                return nil
            }
            return find(rt.accessibilitySnapshot())
        }

        var focusedPath: String? { rt.elements().first { $0.focused }?.path }

        func expectFocus(_ key: String, _ id: String, sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(rt.focusedKey == key, sourceLocation: sourceLocation)
            #expect(focusedPath?.contains(itemKey("hlist", id)) == true, sourceLocation: sourceLocation)
        }
    }

    @Test func bodyRetainsItsOwnDragAndHandleMeasuresFromWholeRow() throws {
        for virtual in [false, true] {
            for presentation in [SortableDragPresentation.lift, .ghost()] {
                let d = Driver(Model(presentation: presentation, virtual: virtual))
                let body = try d.point("body-a")
                d.down(body)
                d.move(Vec2(body.x, body.y + 12))
                let endBody = try d.point("body-c", 0.8)
                d.move(endBody)
                d.up(endBody)
                #expect(d.state.order == ["a", "b", "c"])
                #expect(d.state.bodyDrags > 0)
                #expect(d.state.starts == 0)
                let grip = try d.point(itemHandleKey("hlist", "a"))
                let slot = try #require(d.rt.element(byKey: itemKey("hlist", "a"))?.rect)
                #expect(grip.x - slot[0] > 100)
                d.down(grip)
                d.move(Vec2(grip.x, grip.y + 12))
                let ghost = try #require(d.state.sortable.ghostPosition)
                #expect(abs(ghost.x - slot[0]) < 1)
                let finish = Vec2(grip.x, endBody.y)
                d.move(finish)
                d.up(finish)
                #expect(d.state.order == ["b", "c", "a"])
                #expect(d.state.moves.count == 1)
                #expect(d.state.starts == 1)
                #expect(d.state.sortable.phase == .idle)
            }
        }
    }

    @Test func tabStopsAndActionsBelongToHandle() throws {
        for virtual in [false, true] {
            let d = Driver(Model(virtual: virtual, customLabels: true))
            for id in d.state.order {
                let key = itemHandleKey("hlist", id)
                d.key(.tab)
                d.expectFocus(key, id)
                #expect(d.actions(itemKey("hlist", id)) == [])
                #expect(d.rt.element(byKey: key)?.label == "Move \(id)")
            }
            #expect(d.actions(itemHandleKey("hlist", "a")) == ["Move down"])
            #expect(d.actions(itemHandleKey("hlist", "b")) == ["Move up", "Move down"])
            #expect(d.actions(itemHandleKey("hlist", "c")) == ["Move up"])
            d.key(.space)
            #expect(d.state.sortable.keyboardLiftedId == "c")
            d.key(.arrowUp)
            d.key(.enter)
            #expect(d.state.order == ["a", "c", "b"])
            d.expectFocus(itemHandleKey("hlist", "c"), "c")
            d.key(.arrowDown, Mods(alt: true))
            #expect(d.state.order == ["a", "b", "c"])
            d.expectFocus(itemHandleKey("hlist", "c"), "c")
        }
    }

    @Test func repeatedHandleKeysResolveRelativeToTheCorrectMovedItem() {
        for virtual in [false, true] {
            let d = Driver(Model(virtual: virtual, sharedKey: "grip"))
            for _ in 0..<3 { d.key(.tab) }
            d.expectFocus("grip", "c")
            d.key(.space)
            d.key(.arrowUp)
            d.key(.enter)
            #expect(d.state.order == ["a", "c", "b"])
            d.expectFocus("grip", "c")
            d.key(.arrowDown, Mods(alt: true))
            #expect(d.state.order == ["a", "b", "c"])
            d.expectFocus("grip", "c")
            d.key(.space)
            d.key(.escape)
            #expect(d.state.sortable.phase == .idle)
            d.expectFocus("grip", "c")
        }
    }

    @Test func virtualLiftDoesNotShareHandleFocusBetweenWindows() {
        let first = Driver(Model(virtual: true, sharedKey: "one"))
        let second = Driver(Model(virtual: true, sharedKey: "two"))
        for d in [first, second] {
            d.key(.tab)
            d.key(.space)
            d.key(.arrowDown)
            #expect(d.state.sortable.keyboardLiftedId == "a")
        }
        first.key(.enter)
        second.key(.escape)
        first.expectFocus("one", "a")
        second.expectFocus("two", "a")
        #expect(first.state.order == ["b", "a", "c"])
        #expect(second.state.order == ["a", "b", "c"])
    }

    @Test func pressableSlotsAndFullRowsRetainTheirOwnFocusStops() throws {
        for virtual in [false, true] {
            let d = Driver(Model(virtual: virtual, locked: ["c"], fullRows: ["b"], pressable: ["a"]))
            d.key(.tab)
            d.expectFocus(itemKey("hlist", "a"), "a")
            d.key(.enter)
            #expect(d.state.presses == ["a"])
            d.key(.tab)
            d.expectFocus(itemHandleKey("hlist", "a"), "a")
            #expect(d.rt.element(byKey: itemHandleKey("hlist", "a"))?.label == "a")
            d.key(.tab)
            d.expectFocus(itemKey("hlist", "b"), "b")
            #expect(d.actions(itemHandleKey("hlist", "c")) == [])
            let c = try d.point(itemHandleKey("hlist", "c"))
            d.down(c)
            d.move(Vec2(c.x, c.y - 80))
            d.up(Vec2(c.x, c.y - 80))
            #expect(d.state.starts == 0)
            let b = try d.point("body-b")
            d.down(b)
            d.move(Vec2(b.x, b.y - 48))
            d.up(Vec2(b.x, b.y - 48))
            #expect(d.state.order == ["b", "a", "c"])

            let disabled = Driver(Model(keyboard: .disabled, virtual: virtual))
            disabled.key(.tab)
            #expect(disabled.rt.focusedKey == nil)
            #expect(disabled.actions(itemHandleKey("hlist", "a")) == [])
            let a = try disabled.point(itemHandleKey("hlist", "a"))
            disabled.down(a)
            disabled.move(Vec2(a.x, a.y + 56))
            disabled.up(Vec2(a.x, a.y + 56))
            #expect(disabled.state.order == ["b", "a", "c"])
        }
    }

    @Test func containerBoundsKeepFullWidthAvailableFromRightGrip() throws {
        for virtual in [false, true] {
            let d = Driver(Model(sortable: SortableState().cancelOutsideBoundsX(12), virtual: virtual))
            d.down(try d.point(itemHandleKey("hlist", "a")))
            let finish = Vec2(12, 124)
            d.move(finish)
            #expect(d.state.sortable.target != nil)
            d.up(finish)
            #expect(d.state.order == ["b", "c", "a"])
            d.down(try d.point(itemHandleKey("hlist", "b")))
            let outside = Vec2(276, 124)
            d.move(outside)
            #expect(d.state.sortable.target == nil)
            d.up(outside)
            #expect(d.state.order == ["b", "c", "a"])
            #expect(d.state.moves.count == 1)
        }
    }
}
#endif
