#if !RuneKitCoreOnly || RuneKitSortable
import Testing
import Rune
@testable import RuneKit

@Suite("Sortable virtual rows")
struct VirtualSortableTests {
    final class Builds {
        var ids: Set<String> = []
    }
    enum Viewport { case automatic, explicit, external, disabled }
    struct Model {
        let builds = Builds()
        var rows: [String]
        var version = 0
        var height: (Int) -> Float = { _ in 32 }
        var presentation: SortableDragPresentation = .lift
        var mode = Viewport.automatic
        var sortable = SortableState()
        var selected: Set<String> = []
        var locked: Set<String> = []
        var multi = false
        var folders = false
        var buttons = false
        var show: String?
        var visible = 0..<0
        var layouts: [[Float]] = []
        var viewports: [[Float]] = []
        var moves: [SortableMove] = []
        var multiples: [SortableMultiMove] = []
        var drops: [SortableDropOnto] = []
        var starts: [[String]] = []
        init(_ count: Int) { rows = (0..<count).map { "r\($0)" } }
    }

    final class Driver {
        var time: Double = 0
        let rt: Runtime<Model>
        var state: Model { rt.state }

        static func item(_ state: Model, index: Int) -> SortableItem<Model> {
            let id = state.rows[index]
            state.builds.ids.insert(id)
            var content: El<Model> = el().h(state.height(index)).wFull()
            if state.buttons { content = content.child(el().key("btn-\(id)").label(id).focusable().size(20, 20)) }
            var item = SortableItem("builder-\(id)", "Row \(id.dropFirst())", content)
            if state.folders { item = item.allowDropOnto(index % 10 == 0) }
            if id == "r2" { item = item.draggable(false) }
            return item
        }

        static func view(_ state: Model) -> El<Model> {
            var list = SortableList<Model>("vlist")
                .state(state.sortable, \.sortable).dragPresentation(state.presentation)
                .virtualRows(count: state.rows.count, estimatedRowHeight: 32, id: { $0.rows[$1] }, build: item)
                .virtualRowsVersion(state.version)
                .virtualRowHeights { $0.height($1) }
                .virtualOverscan(0, 0)
                .virtualSelected { $0.selected.contains($0.rows[$1]) }
                .virtualDraggable { !$0.locked.contains($0.rows[$1]) }
                .onVisibleRows { app, visible in app.visible = visible; return false }
                .onLayoutTx { app, rect, _ in app.layouts.append(rect) }
                .onViewportLayoutTx { app, rect, _ in app.viewports.append(rect) }
                .decorateVirtualBody { $0.help("Virtual body") }
                .decorateScrollViewport { $0.help("Custom viewport") }
                .onMove { app, move in
                    app.moves.append(move)
                    applySingleMove(&app.rows, from: move.fromIndex, to: move.toIndex)
                    app.version += 1
                }
                .onDragStart { $0.starts.append($0.sortable.draggingIds) }
                .onDropOnto { $0.drops.append($1) }
            if state.multi {
                list = list.onMoveMulti { app, move in
                    app.multiples.append(move)
                    applyMultiMove(&app.rows, idOf: { $0 }, movedIds: move.itemIds, toIndex: move.toIndex)
                    app.version += 1
                }
            }
            if state.show != nil { list = list.revealSelected().virtualSelectedRow(state.show).noScrollAnchor() }
            var host: El<Model> = col().sizeFull()
            if state.buttons { host = host.child(el().key("outside").label("Outside").focusable().size(24, 24)) }
            let kit = Kit.neutral(dark: true)
            switch state.mode {
            case .automatic: return host.child(list.build(kit))
            case .explicit: return host.child(list.scroll(ScrollSpec()).build(kit))
            case .external:
                let viewport = col().key("outer").sizeFull().scroll(ScrollSpec())
                    .child(list.scrollViewportKey("outer").build(kit))
                return host.child(watchScrollViewport(viewport, listKey: "vlist"))
            case .disabled:
                return host.child(col().key("outer").sizeFull().scroll(ScrollSpec())
                    .child(list.scrollable(false).build(kit)))
            }
        }

        init(_ count: Int = 200, configure: (inout Model) -> Void = { _ in }) {
            var model = Model(count)
            configure(&model)
            rt = Runtime(state: model, viewport: Vec2(260, model.buttons ? 224 : 200)) { model, _ in
                Self.view(model)
            }
            rt.setFullKeyboardAccess(true)
            rt.frame(at: time)
            frames(2)
        }

        func frames(_ count: Int = 1) {
            for _ in 0..<count { time += 0.016; rt.frame(at: time) }
        }
        func update(_ action: (inout Model, inout Tx) -> Void) { rt.update(at: time, action); frames(3) }
        func scroll(_ row: Int) {
            update { _, tx in
                tx.scrollToY(scrollViewportKey("vlist"), Float(row) * 36)
                tx.instant()
            }
        }
        func focus(_ id: String) { update { _, tx in tx.focus(itemKey("vlist", id), ring: true) } }
        func info(_ key: String) -> ElementInfo? { rt.element(byKey: key) }
        func row(_ id: String) -> ElementInfo? { info(itemKey("vlist", id)) }
        func center(_ id: String, fraction: Float = 0.5) throws -> Vec2 {
            let r = try #require(row(id)?.rect)
            return Vec2(r[0] + 20, r[1] + r[3] * fraction)
        }
        func begin(_ id: String) throws {
            let p = try center(id)
            rt.pointerMove(to: p, at: time)
            rt.pointerDown(at: p, at: time)
            rt.pointerMove(to: Vec2(p.x, p.y + 12), at: time)
            frames(2)
        }
        func move(_ p: Vec2) { rt.pointerMove(to: p, at: time); frames() }
        func drop(_ p: Vec2) { move(p); rt.pointerUp(at: p, at: time); frames(2) }
        func key(_ key: Key, _ mods: Mods = .none) {
            _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: time)
            frames(3)
        }
    }

    @Test func sparseMountAndViewportOverrides() throws {
        for mode in [Viewport.automatic, .explicit, .external, .disabled] {
            let d = Driver(10_000) { $0.mode = mode }
            #expect(d.state.builds.ids.count < 32)
            #expect(d.row("r0") != nil)
            #expect(d.row("r450") == nil)
            #expect(!d.state.visible.isEmpty && d.state.visible.count <= 7)
            #expect(d.info("vlist-body")?.help == "Virtual body")
            #expect(!d.state.layouts.isEmpty)
            if mode == .external || mode == .disabled {
                #expect(d.info("outer") != nil)
                #expect(d.info(scrollViewportKey("vlist")) == nil)
            } else {
                #expect(d.info(scrollViewportKey("vlist"))?.help == "Custom viewport")
                #expect(!d.state.viewports.isEmpty)
            }
        }
    }

    @Test func versionedRowHeightsAndReveal() throws {
        let d = Driver(300) { $0.height = { 24 * Float(1 + $0 % 3) } }
        for (i, h) in [Float(24), 48, 72].enumerated() {
            let rect = try #require(d.row("r\(i)")?.rect)
            #expect(abs(rect[3] - h) < 0.5)
        }
        #expect(d.state.builds.ids.count < 30)
        d.update { _, tx in tx.scrollIntoView(itemKey("vlist", "r299")) }
        let end = try #require(d.row("r299")?.rect)
        #expect(abs(end[3] - 72) < 0.5)
        #expect(end[1] >= -1 && end[1] + end[3] <= 201)
        #expect(d.state.builds.ids.count < 60)
        d.update { model, _ in
            model.version += 1
            model.height = { _ in 44 }
            model.selected = ["r120"]
            model.show = "r120"
        }
        d.frames(40)
        let selected = try #require(d.row("r120")?.rect)
        #expect(abs(selected[3] - 44) < 0.5)
        #expect(selected[1] >= -1 && selected[1] + selected[3] <= 201)
    }

    @Test func sparseWindowMidpointsAndMultiIndexResolution() {
        let vm = SortableVirtualMeasure<Model>()
        let generation = vm.begin(count: 500, estimate: 32, gap: 4, held: false)
        for i in 40..<45 {
            let rect = vm.register(generation, index: i, id: "r\(i)", allowDropOnto: false,
                                   selected: false, draggable: true)
            rect.set(SIMD4(0, Float(i - 40) * 36, 260, 32))
        }
        func target(_ y: Float) -> SortableTarget? {
            if case let .gap(t, _) = vm.target(from: 0, primary: "r0", ids: ["r0"],
                                                viewport: nil, y: y, allowOnto: false) { return t }
            return nil
        }
        #expect(target(4)?.gap == 40)
        #expect(target(16)?.gap == 41)
        #expect(target(16)?.index == 40)
        #expect(multiMoveFromIndices([1, 3, 250], gap: 102, count: 300) == (100, false))
        #expect(multiMoveFromIndices([1, 2, 3], gap: 2, count: 300) == (1, true))
        let resolved = multiMoveFromIds(count: 300, gap: 102, ids: ["r1", "r3", "r250"]) {
            "r\($0 == 3 ? 120 : $0 == 120 ? 3 : $0)"
        }
        #expect(resolved == (101, false))
    }

    @Test func pointerDragSurvivesSourceUnmount() throws {
        for style in [SortableDragPresentation.ghost(), .lift] {
            let d = Driver { $0.presentation = style }
            try d.begin("r0")
            #expect(d.state.sortable.draggingId == "r0")
            #expect(d.state.starts == [["r0"]])
            d.scroll(100)
            #expect(d.row("r0") == nil)
            #expect(d.state.sortable.draggingId == "r0")
            d.move(try d.center("r100", fraction: 0.125))
            d.frames()
            #expect(d.info(dragGhostKey("vlist")) != nil)
            #expect(d.state.sortable.target?.gap == 100)
            #expect(d.state.sortable.target?.index == 99)
            d.drop(try d.center("r102", fraction: 0.8))
            #expect(d.state.moves == [.init(itemId: "r0", fromGroup: nil, fromIndex: 0,
                                             toGroup: nil, toIndex: 102)])
            #expect(d.state.rows[102] == "r0")
            #expect(!d.state.sortable.isActive)
        }
    }

    @Test func edgeAutoScrollAndDropOnVisibleItem() throws {
        let d = Driver()
        try d.begin("r0")
        d.move(Vec2(20, 197))
        d.frames(40)
        #expect(d.row("r0") == nil)
        #expect(d.state.sortable.draggingId == "r0")
        let i = d.state.visible.lowerBound + 2
        #expect(i >= 6)
        let before = try d.center("r\(i)")
        d.drop(try d.center("r\(i)", fraction: 0.8))
        #expect(d.state.moves.first?.toIndex == i)
        #expect(d.state.rows[i] == "r0")
        d.frames(60)
        let after = try d.center("r0")
        #expect(abs(before.y - after.y) < 0.5)
    }

    @Test func selectedAndLockedRowsOutsideMountedWindow() throws {
        let d = Driver(300) {
            $0.multi = true
            $0.selected = ["r1", "r2", "r3", "r250", "r251"]
            $0.locked = ["r251"]
        }
        try d.begin("r1")
        #expect(d.state.sortable.draggingIds == ["r1", "r3", "r250"])
        #expect(d.state.starts == [["r1", "r3", "r250"]])
        #expect(!d.state.builds.ids.contains("r250"))
        d.scroll(100)
        #expect(d.row("r1") == nil)
        d.drop(try d.center("r102", fraction: 0.125))
        #expect(d.state.multiples == [.init(itemIds: ["r1", "r3", "r250"], toIndex: 100)])
        #expect(d.state.rows[100...102] == ["r1", "r3", "r250"])
        d.scroll(102)
        try d.begin("r104")
        #expect(d.state.sortable.draggingIds == ["r104"])
        d.drop(try d.center("r106", fraction: 0.8))
        #expect(d.state.multiples.last?.itemIds == ["r104"])
    }

    @Test func offscreenDropOverrides() throws {
        let d = Driver { $0.folders = true; $0.presentation = .indicator }
        try d.begin("r1")
        d.scroll(79)
        #expect(d.row("r1") == nil)
        d.move(try d.center("r81"))
        #expect(d.state.sortable.dropOntoTarget == nil)
        #expect(d.state.sortable.target != nil)
        let point = try d.center("r80")
        d.move(point)
        #expect(d.state.sortable.dropOntoTarget == "r80")
        #expect(d.state.sortable.target == nil)
        d.drop(point)
        #expect(d.state.moves.isEmpty)
        #expect(d.state.drops == [.init(itemIds: ["r1"], targetId: "r80")])
    }

    @Test func offscreenEscapeAndRowDeletionCancelTheHeldPointer() throws {
        for escape in [true, false] {
            let d = Driver()
            try d.begin("r0")
            d.scroll(80)
            #expect(d.row("r0") == nil)
            #expect(d.state.sortable.isActive)
            if escape { d.key(.escape) }
            else { d.update { $0.rows.removeFirst(); $0.version += 1; $1.instant() } }
            #expect(!d.state.sortable.isActive)
            #expect(d.state.moves.isEmpty)
        }
    }

    @Test func keyboardLiftHoldsListFocusAcrossUnmountCommitAndEscape() throws {
        let d = Driver { $0.buttons = true }
        d.key(.tab)
        #expect(d.rt.focusedKey == "outside")
        d.key(.tab)
        #expect(d.rt.focusedKey == itemKey("vlist", "r0"))
        d.key(.tab)
        #expect(d.rt.focusedKey == "btn-r0")
        d.focus("r0")
        d.key(.space)
        #expect(d.state.sortable.keyboardLiftedId == "r0")
        #expect(d.rt.focusedKey == "vlist")
        #expect(d.rt.lastAnnouncement?.text.contains("Row 0") == true)
        #expect(d.rt.lastAnnouncement?.text.contains("200") == true)
        d.key(.pageDown)
        #expect((d.state.sortable.target?.index ?? 0) >= 2)
        d.key(.end)
        #expect(d.state.sortable.keyboardLiftedId == "r0")
        #expect(d.state.sortable.target?.index == 199)
        #expect(d.rt.focusedKey == "vlist")
        #expect(d.row("r0") == nil)
        d.key(.arrowUp)
        #expect(d.state.sortable.target?.index == 198)
        d.key(.enter)
        #expect(d.state.sortable.keyboardLiftedId == nil)
        #expect(d.state.moves.first?.toIndex == 198)
        #expect(d.state.rows[198] == "r0")
        #expect(d.rt.focusedKey == itemKey("vlist", "r0"))
        d.update { _, tx in
            tx.scrollIntoView(itemKey("vlist", "r1"))
            tx.focusWhenShown(itemKey("vlist", "r1"), ring: true)
        }
        #expect(d.rt.focusedKey == itemKey("vlist", "r1"))
        d.key(.space)
        #expect(d.rt.focusedKey == "vlist")
        d.key(.end)
        #expect(d.row("r1") == nil)
        d.key(.escape)
        #expect(d.state.sortable.keyboardLiftedId == nil)
        #expect(d.state.moves.count == 1)
        #expect(d.state.rows[0] == "r1")
        #expect(d.row("r1") != nil)
        #expect(d.rt.focusedKey == itemKey("vlist", "r1"))
        d.key(.arrowDown, Mods(alt: true))
        #expect(d.state.moves.count == 2)
        #expect(d.state.rows[1] == "r1")
        #expect(d.rt.focusedKey == itemKey("vlist", "r1"))
        d.key(.space)
        #expect(d.state.sortable.keyboardLiftedId == "r1")
        d.update { _, tx in tx.focus("outside", ring: true) }
        #expect(d.state.sortable.keyboardLiftedId == nil)
        #expect(d.rt.focusedKey == "outside")
    }
}
#endif
