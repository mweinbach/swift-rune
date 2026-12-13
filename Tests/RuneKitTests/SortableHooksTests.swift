#if !RuneKitCoreOnly || RuneKitSortable
import Testing
import Rune
@testable import RuneKit

@Suite("Sortable row hooks and grouped drops")
struct SortableHooksTests {
    struct Model {
        var order = (0..<120).map { "row-\($0)" }
        var sortable = SortableState()
        var version = 0
        var selected: String? = "row-0"
        var before = false
        var reveal = true
        var noAnchor = false
        var hoverSelect = false
        var press = false
        var rowPress = false
        var tree = false
        var virtual = true
        var presses: [String] = []
        var moves: [SortableMultiMove] = []
        var drops: [SortableDropOnto] = []
        var layouts: [[Float]] = []
        var viewports: [[Float]] = []
        var ranges: [Range<Int>] = []
        var reject = false
    }

    final class Driver {
        var time: Double = 0
        let rt: Runtime<Model>
        var state: Model { rt.state }
        let y = Live<Float>(0)

        static func item(_ model: Model, _ index: Int) -> SortableItem<Model> {
            let id = model.order[index]
            var body: El<Model> = el().wFull().h(32)
            if model.hoverSelect {
                body = body.onHoverChange { state, hover, _ in
                    if hover && index == 0 { state.selected = "row-75" }
                }
            }
            if model.press {
                body = body.label(id).onPress { state in state.presses.append(id) }
                    .onDoublePress { state in state.presses.append("double-\(id)") }
            }
            var item = SortableItem(id, "Item \(id)", body).selected(model.selected == id)
            if model.rowPress {
                item = item.onPress { $0.presses.append(id) }
                    .onDoublePress { $0.presses.append("double-\(id)") }
            }
            if model.tree {
                item = item.level(index == 0 ? 1 : 2).expanded(index == 0)
                    .description(index == 0 ? "Folder" : "  ")
                    .draggable(index != 1)
                    .positionInSet(index == 0 ? 1 : index, size: index == 0 ? 1 : model.order.count - 1)
                if index == 3 { item = item.allowDropOnto(false) }
            }
            return item
        }

        static func view(_ model: Model, y: Live<Float>) -> El<Model> {
            var list = SortableList<Model>("tasks").state(model.sortable, \.sortable).tree(model.tree)
                .onMoveMulti { state, move in
                    state.moves.append(move)
                    applyMultiMove(&state.order, idOf: { $0 }, movedIds: move.itemIds, toIndex: move.toIndex)
                    state.version += 1
                }
                .onDropOnto { state, drop in state.drops.append(drop) }
            if model.tree {
                list = list.canDropOnto { app, ids, _ in !ids.contains("row-0") && !app.reject }
            }
            if model.virtual {
                if model.before { list = list.revealSelected(model.reveal).virtualSelectedRow(model.selected) }
                list = list.virtualRows(model.order.count, 32, id: { $0.order[$1] }, build: item)
                    .virtualRowsVersion(model.version)
                    .decorateVirtualBody { $0.px(12) }
                    .decorateScrollViewport { $0.onScrollOffset { position in y.set(position.offset.y) } }
                    .onLayoutTx { app, r, tx in app.layouts.append(r); tx.liveOnly() }
                    .onViewportLayoutTx { app, r, tx in app.viewports.append(r); tx.liveOnly() }
                    .onVisibleRows { app, visible in app.ranges.append(visible); return false }
                if !model.before { list = list.revealSelected(model.reveal).virtualSelectedRow(model.selected) }
                if model.noAnchor { list = list.noScrollAnchor() }
            } else {
                list = list.items((0..<5).map { item(model, $0) })
            }
            return col().sizeFull().child(list.build(.neutral(dark: false)))
        }

        init(_ model: Model = Model()) {
            let y = self.y
            rt = Runtime(state: model, viewport: Vec2(260, 200)) { model, _ in Self.view(model, y: y) }
            rt.setFullKeyboardAccess(true)
            rt.frame(at: time)
            frame()
        }

        func frame(_ delta: Double = 0.016) { time += delta; rt.frame(at: time) }
        func update(_ action: (inout Model, inout Tx) -> Void) {
            rt.update(at: time, action)
            frame(); frame(0.5); frame(0.5)
        }
        func scroll(_ offset: Float) {
            update { _, tx in tx.scrollToY(scrollViewportKey("tasks"), offset); tx.instant() }
        }
        func row(_ id: Int) -> ElementInfo? { rt.element(byKey: itemKey("tasks", "row-\(id)")) }
        func node(_ id: Int) -> AccessibilityNode? {
            func visit(_ node: AccessibilityNode) -> AccessibilityNode? {
                if node.id == itemKey("tasks", "row-\(id)") { return node }
                for child in node.children {
                    if let n = visit(child) { return n }
                }
                return nil
            }
            return visit(rt.accessibilitySnapshot())
        }
        func point(_ id: Int, _ fraction: Float = 0.5) throws -> Vec2 {
            let r = try #require(row(id)?.rect)
            return Vec2(r[0] + 20, r[1] + r[3] * fraction)
        }
        func down(_ p: Vec2) { rt.pointerDown(at: p, at: time); frame() }
        func move(_ p: Vec2) { rt.pointerMove(to: p, at: time); frame() }
        func up(_ p: Vec2) { rt.pointerUp(at: p, at: time); frame() }
    }

    @Test func revealByBareIdRespectsNilDisabledAndHover() throws {
        for before in [false, true] {
            let d = Driver(Model(before: before, hoverSelect: true))
            #expect(d.row(0) != nil && d.row(80) == nil)
            d.move(try d.point(0))
            d.frame()
            #expect(d.state.selected == "row-75")
            #expect(d.row(75) == nil)
            d.update { state, _ in state.selected = "row-80" }
            #expect(d.row(80) != nil)
            d.update { state, tx in
                state.selected = nil
                tx.scrollToY(scrollViewportKey("tasks"), 0)
            }
            #expect(d.row(80) == nil)
            d.update { state, _ in state.selected = "row-80" }
            #expect(d.row(80) != nil)
            d.update { state, tx in
                state.reveal = false
                tx.scrollToY(scrollViewportKey("tasks"), 0)
            }
            d.update { state, _ in state.selected = "row-95" }
            #expect(d.row(95) == nil)
        }
    }

    @Test func prependingAnchorsUnlessExplicitlyDisabled() {
        for noAnchor in [false, true] {
            let d = Driver(Model(selected: nil, reveal: false, noAnchor: noAnchor))
            d.scroll(360)
            #expect(abs(d.y.get() - 360) < 1)
            d.update { state, _ in
                state.order.insert(contentsOf: (0..<5).map { "prepended-\($0)" }, at: 0)
                state.version += 1
            }
            #expect(abs(d.y.get() - (noAnchor ? 360 : 540)) < 1)
        }
    }

    @Test func hooksObserveActualContentViewportAndVisibleRange() throws {
        let d = Driver(Model(selected: nil, reveal: false))
        let body = try #require(d.state.layouts.last)
        let viewport = try #require(d.state.viewports.last)
        #expect(abs(body[3] - 4316) < 1)
        #expect(abs(viewport[3] - 200) < 1)
        #expect(d.row(0)?.rect[0] == 12)
        #expect(d.state.ranges.first?.lowerBound == 0)
        d.scroll(1800)
        #expect(abs(d.y.get() - 1800) < 1)
        let range = try #require(d.state.ranges.last)
        #expect(range.lowerBound >= 48 && range.upperBound > 52)
        d.down(try d.point(50))
        let p = try d.point(52, 0.8)
        d.move(p)
        d.up(p)
        #expect(d.state.moves == [.init(itemIds: ["row-50"], toIndex: 52)])
    }

    @Test func singleDoubleAndDragShareChildAndBuiltInPressHandlers() throws {
        for virtual in [true, false] {
            for child in [true, false] {
                let d = Driver(Model(reveal: false, press: child, rowPress: !child, virtual: virtual))
                let p = try d.point(0)
                d.down(p); d.up(p)
                #expect(d.state.presses == ["row-0"])
                d.down(p); d.up(p)
                #expect(d.state.presses.contains("double-row-0"))
                d.frame(1)
                let presses = d.state.presses
                d.down(p)
                d.move(Vec2(p.x, p.y + 12))
                if virtual { d.scroll(1800) }
                let target = virtual ? 52 : 3
                let q = try d.point(target, 0.8)
                d.move(q); d.up(q)
                #expect(d.state.moves == [.init(itemIds: ["row-0"], toIndex: target)])
                #expect(d.state.presses == presses)
            }
        }
    }

    @Test func treeMetadataLockedActivationAndLiveDescendantGuard() throws {
        for virtual in [true, false] {
            let d = Driver(Model(reveal: false, rowPress: true, tree: true, virtual: virtual))
            #expect(d.rt.element(byKey: "tasks")?.role == .tree)
            let first = try #require(d.node(0))
            #expect(first.role == .treeItem)
            #expect(first.isExpanded == true)
            #expect(first.level == 0 && first.positionInSet == 0 && first.sizeOfSet == 1)
            #expect(first.isSelected && first.help == "Folder")
            let locked = try #require(d.node(1))
            #expect(!locked.isSelected && locked.help == nil)
            #expect(locked.level == 1 && locked.positionInSet == 0 && locked.sizeOfSet == 119)
            #expect(locked.customActions.isEmpty)
            let p = try d.point(1)
            d.down(p); d.up(p)
            #expect(d.state.presses == ["row-1"])
            d.down(p)
            let q = try d.point(3)
            d.move(q); d.up(q)
            #expect(d.state.moves.isEmpty && d.state.drops.isEmpty)
            d.down(try d.point(0))
            d.move(p)
            #expect(d.state.sortable.dropOntoTarget == nil)
            #expect(d.state.sortable.target != nil)
            d.up(p)
            #expect(d.state.moves.count == 1 && d.state.drops.isEmpty)

            let guardTest = Driver(Model(reveal: false, tree: true, virtual: virtual))
            guardTest.down(try guardTest.point(2))
            guardTest.move(try guardTest.point(3))
            #expect(guardTest.state.sortable.dropOntoTarget == nil)
            let to = try guardTest.point(0)
            guardTest.move(to)
            #expect(guardTest.state.sortable.dropOntoTarget == "row-0")
            guardTest.update { state, _ in state.reject = true }
            guardTest.up(to)
            #expect(guardTest.state.drops.isEmpty)
            #expect(guardTest.state.moves.count == 1)
        }
    }
}
#endif
