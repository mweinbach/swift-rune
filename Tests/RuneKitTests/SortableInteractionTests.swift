#if !RuneKitCoreOnly || RuneKitSortable
import Testing
import Rune
@testable import RuneKit

@Suite("Sortable selection, drop policy and input")
struct SortableInteractionTests {
    struct Model {
        var order = ["one", "two", "three", "four", "five"]
        var sortable = SortableState()
        var selected: Set<String> = []
        var locked: Set<String> = []
        var mode: SortableKeyboardMode = .standard
        var presentation: SortableDragPresentation = .lift
        var tree = false
        var readOnly = false
        var rejectDrops = false
        var acceptsDrops = false
        var allowOne = false
        var multi = true
        var presses: [String] = []
        var moves: [SortableMove] = []
        var multiple: [SortableMultiMove] = []
        var drops: [SortableDropOnto] = []
        var started = 0
        var hooked = false
        var layouts: [[Float]] = []
        var viewports: [[Float]] = []
        var customLabels = false
    }

    final class Driver {
        var time: Double = 0
        let rt: Runtime<Model>
        var state: Model { rt.state }

        static func item(_ model: Model, _ id: String) -> SortableItem<Model> {
            var item = SortableItem<Model>(id, "Item \(id)", el().h(40).wFull().child(text("Row \(id)")))
                .selected(model.selected.contains(id)).draggable(!model.locked.contains(id))
                .description(id == "one" ? "Extra information" : "   ")
                .onPress { $0.presses.append(id) }
                .onDoublePressTx { state, _ in state.presses.append("double \(id)") }
            if model.tree {
                item = item.level(id == "one" ? 1 : 2)
                if id == "one" { item = item.expanded(true).positionInSet(1, size: 1) }
            }
            if id == "one", model.allowOne { item = item.allowDropOnto() }
            if id == "four" { item = item.allowDropOnto(false) }
            return item
        }

        static func view(_ model: Model) -> El<Model> {
            var list = SortableList<Model>("tasks").label("Tasks")
                .tree(model.tree).items(model.order.map { item(model, $0) })
                .keyboardMode(model.mode).dragPresentation(model.presentation)
                .onMove { state, move in
                    state.moves.append(move)
                    applySingleMove(&state.order, from: move.fromIndex, to: move.toIndex)
                }
                .onDragStartTx { state, tx in
                    state.started += 1
                    tx.announce("Started \(state.started)")
                }
                .onDropOnto { state, target in state.drops.append(target) }
            if !model.readOnly { list = list.state(model.sortable, \.sortable) }
            if model.multi {
                list = list.onMoveMultiTx { state, move, tx in
                    state.multiple.append(move)
                    applyMultiMove(&state.order, idOf: { $0 }, movedIds: move.itemIds, toIndex: move.toIndex)
                    tx.instant()
                }
            }
            if model.acceptsDrops {
                list = list.canDropOnto { model, ids, destination in
                    !model.rejectDrops && !(ids.contains("two") && destination == "three")
                }
            }
            if model.hooked {
                list = list.scrollable(true).noScrollAnchor()
                    .onLayoutTx { app, rect, _ in app.layouts.append(rect) }
                    .onViewportLayoutTx { app, rect, _ in app.viewports.append(rect) }
                    .decorateScrollViewport { $0.help("Styled viewport") }
            }
            if model.customLabels {
                list = list.labels { label in
                    switch label {
                    case .moveUp: return "Ascend"
                    case .moveDown: return "  "
                    case .announceLift(let name, _, let pos, let count):
                        return "Lift \(name) \(pos)/\(count)"
                    case .announceCancelled(let name): return "Cancel \(name)"
                    default: return nil
                    }
                }
            }
            return col().sizeFull().child(list.build(.neutral(dark: true)))
        }

        init(_ model: Model = Model(), viewport: Vec2 = Vec2(270, 270)) {
            rt = Runtime(state: model, viewport: viewport) { model, _ in Self.view(model) }
            rt.setFullKeyboardAccess(true)
            rt.frame(at: time)
            frame()
        }

        func frame(_ advance: Double = 0.016) {
            time += advance
            rt.frame(at: time)
        }

        func update(_ action: (inout Model, inout Tx) -> Void) {
            rt.update(at: time, action)
            frame()
        }

        func focus(_ id: String) { update { _, tx in tx.focus(itemKey("tasks", id), ring: true) } }
        func info(_ key: String) -> ElementInfo? { rt.element(byKey: key) }
        func row(_ id: String) -> ElementInfo? { info(itemKey("tasks", id)) }
        func inner(_ id: String) -> ElementInfo? {
            guard let path = row(id)?.path else { return nil }
            return rt.elements().first { $0.path.hasPrefix(path + "/") && $0.key == "inner" }
        }
        func center(_ id: String, fraction: Float = 0.5) throws -> Vec2 {
            let rect = try #require(row(id)?.rect)
            return Vec2(rect[0] + rect[2] * 0.5, rect[1] + rect[3] * fraction)
        }
        func node(_ id: String) -> AccessibilityNode? {
            func find(_ node: AccessibilityNode) -> AccessibilityNode? {
                if node.id == itemKey("tasks", id) { return node }
                for child in node.children {
                    if let hit = find(child) { return hit }
                }
                return nil
            }
            return find(rt.accessibilitySnapshot())
        }
        func down(_ point: Vec2) { rt.pointerDown(at: point, at: time); frame() }
        func move(_ point: Vec2) { rt.pointerMove(to: point, at: time); frame() }
        func up(_ point: Vec2) { rt.pointerUp(at: point, at: time); frame() }
        func key(_ key: Key, _ mods: Mods = .none) {
            _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: time)
            frame()
        }
        func drag(_ source: String, _ target: String, fraction: Float = 0.5) throws {
            let destination = try center(target, fraction: fraction)
            down(try center(source))
            move(destination)
            up(destination)
        }
    }

    @Test func multiDragPreservesOrderAndIgnoresTheSingleHandler() throws {
        let d = Driver(Model(selected: ["one", "three", "four"], locked: ["four"]))
        d.down(try d.center("three"))
        #expect(d.state.started == 0)
        let last = try d.center("five", fraction: 0.9)
        d.move(last)
        #expect(d.state.sortable.draggingIds == ["one", "three"])
        #expect(d.state.started == 1)
        #expect(d.rt.lastAnnouncement?.text == "Started 1")
        #expect(d.info(dragCountBadgeKey("tasks")) != nil)
        #expect(d.info("tasks-drop-bar") != nil)
        #expect(d.inner("one")?.opacity == 0.45)
        d.move(last)
        d.up(last)
        #expect(d.state.multiple == [.init(itemIds: ["one", "three"], toIndex: 3)])
        #expect(d.state.order == ["two", "four", "five", "one", "three"])
        #expect(d.state.presses.isEmpty)
        #expect(d.state.moves.isEmpty)
        #expect(d.state.started == 1)
    }

    @Test func contiguousNoopUnselectedSingleAndMissingMultiCallback() throws {
        let d = Driver(Model(selected: ["two", "three"]))
        try d.drag("two", "three")
        #expect(d.state.multiple.isEmpty && d.state.moves.isEmpty)
        try d.drag("one", "four")
        #expect(d.state.multiple == [.init(itemIds: ["one"], toIndex: 3)])
        let single = Driver(Model(selected: ["one", "two"], multi: false))
        try single.drag("one", "four")
        #expect(single.state.moves.isEmpty && single.state.order.first == "one")
        try single.drag("three", "one", fraction: 0.1)
        #expect(single.state.moves.count == 1)
        #expect(single.state.order.first == "three")
    }

    @Test func previewsDifferentiateLiftIndicatorAndGhost() throws {
        for presentation: SortableDragPresentation in [.lift, .indicator, .ghost()] {
            let d = Driver(Model(selected: ["one", "three"], presentation: presentation))
            d.down(try d.center("three"))
            let last = try d.center("five")
            d.move(last)
            let ghost = d.info(dragGhostKey("tasks"))
            switch presentation {
            case .ghost:
                #expect(ghost != nil)
                #expect(d.inner("one")?.opacity == 0.5)
                #expect(d.inner("three")?.opacity == 0.5)
                #expect(d.info(dragCountBadgeKey("tasks")) != nil)
            case .lift:
                #expect(ghost == nil)
                #expect(d.inner("one")?.opacity == 0.45)
                #expect(d.inner("three")?.opacity == 1)
            case .indicator:
                #expect(ghost == nil)
                #expect(d.inner("three")?.opacity == 0.45)
                #expect(d.info(dragCountBadgeKey("tasks")) == nil)
            }
            d.up(last)
        }
        #expect(SortableDragPresentation.ghostWith(opacity: .nan, sourceOpacity: 7)
                == .ghost(opacity: 0.95, sourceOpacity: 1))
    }

    @Test func dropOntoChecksBandOverridesAndLiveRejection() throws {
        for presentation: SortableDragPresentation in [.lift, .ghost(), .indicator] {
            let d = Driver(Model(presentation: presentation, acceptsDrops: true))
            d.down(try d.center("one"))
            let destination = try d.center("three")
            d.move(destination)
            #expect(d.state.sortable.dropOntoTarget == "three")
            #expect(d.state.sortable.target == nil)
            #expect(d.info("tasks-drop-bar") == nil)
            #expect(d.inner("three")?.fill.a ?? 0 > 0)
            d.up(destination)
            #expect(d.state.drops == [.init(itemIds: ["one"], targetId: "three")])
            #expect(d.state.multiple.isEmpty)
        }
        let d = Driver(Model(acceptsDrops: true))
        d.down(try d.center("one"))
        let destination = try d.center("three")
        d.move(destination)
        #expect(d.state.sortable.dropOntoTarget == "three")
        d.update { state, _ in state.rejectDrops = true }
        d.up(destination)
        #expect(d.state.drops.isEmpty)
        #expect(d.state.multiple == [.init(itemIds: ["one"], toIndex: 2)])
        for (source, target, fraction) in [("two", "three", Float(0.5)), ("one", "four", 0.5),
                                            ("one", "three", 0.1), ("one", "three", 0.9)] {
            let rejected = Driver(Model(acceptsDrops: true))
            try rejected.drag(source, target, fraction: fraction)
            #expect(rejected.state.drops.isEmpty)
            #expect(rejected.state.multiple.count == 1)
        }
        let override = Driver(Model(allowOne: true))
        try override.drag("five", "one")
        #expect(override.state.drops == [.init(itemIds: ["five"], targetId: "one")])
    }

    @Test func treeMetadataCustomLabelsAndNoAnnouncementOfDescriptions() throws {
        let d = Driver(Model(tree: true, customLabels: true))
        #expect(d.info("tasks")?.role == .tree)
        let one = try #require(d.node("one"))
        #expect(one.role == .treeItem)
        #expect(one.level == 0)
        #expect(one.isExpanded == true)
        #expect(d.row("one")?.level == 1)
        #expect(d.row("two")?.level == 2)
        #expect(d.rt.accessibilityJSON().contains(#""level":1"#))
        #expect(one.help == "Extra information")
        #expect(one.positionInSet == 0 && one.sizeOfSet == 1)
        #expect(d.node("two")?.help == nil)
        #expect(d.node("two")?.customActions.map(\.description) == ["Ascend", "Move down"])
        d.focus("one")
        d.key(.enter)
        #expect(d.state.sortable.keyboardLiftedId == "one")
        #expect(d.rt.lastAnnouncement?.text == "Lift Item one 1/5")
        #expect(d.state.started == 0)
        #expect(d.state.presses.isEmpty)
        d.key(.arrowDown)
        #expect(d.rt.lastAnnouncement?.text == "Item one, position 2 of 5")
        d.key(.escape)
        #expect(d.rt.lastAnnouncement?.text == "Cancel Item one")
    }

    @Test func keyboardAndPointerActivationRespectLockedAndReadOnlyItems() throws {
        for model in [
            Model(locked: ["one"]), Model(mode: .disabled),
            Model(mode: .altArrowsOnly), Model(readOnly: true)
        ] {
            let d = Driver(model)
            #expect(d.node("one")?.isFocusable == true)
            d.focus("one")
            d.key(.enter)
            d.key(.space)
            #expect(d.state.presses == ["one", "one"])
            #expect(d.state.sortable.keyboardLiftedId == nil)
            d.key(.arrowDown, Mods(alt: true))
            #expect(d.state.multiple.count == (model.mode == .altArrowsOnly ? 1 : 0))
        }
        let d = Driver(Model(locked: ["one"]))
        #expect(d.node("one")?.customActions.isEmpty == true)
        try d.drag("one", "five")
        #expect(d.state.moves.isEmpty && d.state.multiple.isEmpty)
        #expect(d.state.started == 0)
    }

    @Test func frameHooksComposeWithTapAndEdgeAutoScroll() throws {
        let d = Driver(Model(hooked: true), viewport: Vec2(250, 120))
        #expect(!d.state.layouts.isEmpty && !d.state.viewports.isEmpty)
        #expect(d.info(scrollViewportKey("tasks"))?.help == "Styled viewport")
        let first = try d.center("one")
        d.down(first)
        d.up(first)
        #expect(d.state.presses == ["one"])
        #expect(d.state.started == 0)
        d.down(first)
        d.up(first)
        #expect(d.state.presses.contains("double one"))
        d.frame(1)
        d.down(first)
        let edge = Vec2(first.x, 119)
        d.move(edge)
        for _ in 0..<20 { d.frame(1 / 120) }
        #expect((d.info(scrollViewportKey("tasks"))?.scrolled.last ?? 0) > 30)
        d.up(edge)
        #expect(d.state.started == 1)
    }

    @Test func liveMeasurementsSurviveInactiveRegistryChurn() {
        let active = SortableMeasure.forList("active")
        for i in 0..<SortableMeasure.kept { _ = SortableMeasure.forList("temp-\(i)") }
        #expect(SortableMeasure.forList("active") === active)
        active.hostRect.set(SIMD4(20, 30, 100, 80))
        active.setHostIsScrolled(true)
        active.setScrollX(4)
        active.setScrollY(8)
        active.updateGhostOffset(Vec2(60, 100))
        #expect(active.ghostOffset.get() == Vec2(44, 78))
    }
}
#endif
