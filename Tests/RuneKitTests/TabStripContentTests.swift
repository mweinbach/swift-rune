import Rune
@testable import RuneKit
import Testing

@MainActor
@Suite("Tab strip content widths, overflow and OS drag sources")
struct TabStripContentTests {
    private struct TabApp {
        var drag = TabDragState()
        var picks: [String] = []
        var closes: [String] = []
        var starts: [String] = []
        var ends: [DragOutcome] = []
        var orders: [TabReorder] = []
        var drop: TabReorder?
        var deferred = false
        var touch = false
        var dragWindow = false
        var width: Float?
        var max: Float?
        var pin: Float?
        var scale: Float = 1
        var floor: Float? = TabOverflow.titleFloor
        var showEdges = true
        var wheel = true
    }

    private static let long = "Very Long Unpinned Document Filename That Definitely Exceeds The Default Cap.swift"

    private final class Rig {
        let rt: Runtime<TabApp>
        var t = 0.0
        init(width: Float, height: Float = 80, _ build: @escaping (TabApp, Kit) -> El<TabApp>) {
            let kit = Kit.neutral(dark: true)
            rt = Runtime(state: TabApp(), viewport: Vec2(width, height)) { s, _ in
                col().size(width, height).child(build(s, kit.withTextScale(s.scale)))
            }
            rt.nativeHelp = true
            settle()
        }
        func step() -> Double { t += 1 / 60; return t }
        func frame() { _ = rt.frame(at: step()) }
        func settle() { frame(); rt.settleAll(); frame() }
        func animate() { for _ in 0..<50 { frame() } }
        func update(_ f: (inout TabApp) -> Void) {
            rt.update(at: step()) { s, _ in f(&s) }
            settle()
        }
        func info(_ key: String) throws -> ElementInfo { try #require(rt.element(byKey: key), "Missing \(key)") }
        func rect(_ id: String) throws -> [Float] { try info("s-tab-\(id)").rect }
        func width(_ id: String) throws -> Float { try rect(id)[2] }
        func center(_ id: String) throws -> Vec2 {
            let r = try rect(id)
            return Vec2(r[0] + r[2] / 2, r[1] + r[3] / 2)
        }
        func down(_ p: Vec2) { rt.pointerDown(at: p, at: step()) }
        func move(_ p: Vec2) { rt.pointerMove(to: p, at: step()) }
        func up(_ p: Vec2) { rt.pointerUp(at: p, at: step()) }
    }

    @Test func scrollMeasuresTitlesPinsAndBounds() throws {
        let rig = Rig(width: 320) { s, kit in
            var strip = TabStrip<TabApp>(key: "s").overflow(.scroll(fadeWidth: 24))
                .tabs([
                    .init(id: "pin", title: "Pinned").pinned(),
                    .init(id: "short", title: "Hi"),
                    .init(id: "medium", title: "Architecture.rs"),
                    .init(id: "long", title: Self.long)
                ])
                .trailingAction(el().key("plus").size(28, 28))
                .onClose { s, id, _ in s.closes.append(id) }
            if let min = s.width { strip = strip.tabMinWidth(min) }
            if let max = s.max { strip = strip.tabMaxWidth(max) }
            if let pin = s.pin { strip = strip.pinnedTabWidth(pin) }
            return strip.build(s, kit: kit)
        }
        let short = try rig.width("short")
        let middle = try rig.width("medium")
        #expect(try rig.width("pin") == 36)
        #expect(short > 28 && short < middle && middle < 224)
        #expect(try rig.width("long") == 224)
        let list = try rig.info("s-list")
        let port = try rig.info("s-scroll")
        #expect(port.scrollAxes.first == true)
        #expect(list.rect[2] > port.rect[2])
        let trailing = try rig.info("plus").rect
        #expect(trailing[0] + trailing[2] <= 320.5)
        rig.update { $0.width = 96; $0.max = 150; $0.pin = 44 }
        #expect(try rig.width("pin") == 44)
        #expect(try rig.width("short") == 96)
        #expect(try rig.width("long") == 150)
        rig.update { $0.max = .infinity }
        let uncapped = try rig.width("long")
        #expect(uncapped.isFinite && uncapped > 224)
        rig.update { $0.width = 200; $0.max = 100 }
        #expect(try rig.width("short") == 200)
        #expect(try rig.width("long") == 200)
        rig.update { $0.width = .nan; $0.max = .nan; $0.pin = .nan }
        let reopened = try rig.width("medium")
        #expect(reopened.isFinite && reopened == middle)
        #expect(try rig.width("pin") == 36)
    }

    @Test func closeAndStatusShareASlotWithoutMovingTheTitle() throws {
        let rig = Rig(width: 680) { s, kit in
            TabStrip<TabApp>(key: "s").overflow(.scroll())
                .tabs([
                    .init(id: "plain", title: "Data").closable(false),
                    .init(id: "closable", title: "Data"),
                    .init(id: "status", title: "Data").closable(false).status(.unread),
                    .init(id: "both", title: "Data").status(.failed),
                    .init(id: "after", title: "After")
                ])
                .dragState(\.drag, current: s.drag).hoverNone(s.touch)
                .onClose { s, id, _ in s.closes.append(id) }
                .build(s, kit: kit)
        }
        let plain = try rig.width("plain")
        #expect(try rig.width("closable") == plain + 20)
        #expect(try rig.width("status") == plain + 20)
        #expect(try rig.width("both") == plain + 20)
        let after = try rig.rect("after")[0]
        for id in ["plain", "closable", "status", "both"] {
            let width = try rig.width(id)
            rig.move(try rig.center(id))
            rig.settle()
            #expect(try rig.width(id) == width)
            #expect(try rig.rect("after")[0] == after)
            let label = try rig.info("s-title-\(id)")
            #expect(label.opacity > 0.99 && !label.textCut)
        }
        rig.update { $0.touch = true }
        #expect(try rig.width("both") == plain + 40)
        let close = try rig.rt.findClickPoint("s-close-both")
        rig.down(close)
        rig.up(close)
        rig.frame()
        #expect(rig.rt.state.closes == ["both"])
        #expect(rig.rt.state.drag.widthLock == nil)
    }

    @Test func largeTextFloorOptOutAndChevrons() throws {
        let base = TabOverflow.horizontalDefault
        for scale: Float in [1, 0.8, .nan, .infinity] {
            #expect(base.withTitleFloor(96, scale: scale) == base)
        }
        #expect(base.withTitleFloor(.nan, scale: 1.5) == base)
        #expect(TabOverflow.verticalDefault.withTitleFloor(96, scale: 2) == .verticalDefault)
        let mid = TabOverflow.shrinkThenScroll(minWidth: 28 * 1.15).withTitleFloor(96, scale: 1.15)
        let width = try #require(mid.tabWidth(available: 0, unpinnedCount: 10, pinnedCount: 0))
        #expect(abs(width - (28 * 1.15 + (96 - 28) * 1.15 * 0.5)) < 0.01)
        let rig = Rig(width: 400) { s, kit in
            let items = (0..<8).map { StripTabItem<TabApp>(id: String($0), title: "Document \($0)") }
            return TabStrip(key: "s", tabs: items, selected: "0")
                .viewportWidth(400).titleFloor(s.floor).overflowChevrons(s.showEdges)
                .scrollXWheel(s.wheel).rowHeight(32)
                .onSelect { s, id, _ in s.picks.append(id) }.build(s, kit: kit)
        }
        rig.update { $0.scale = 1.6 }
        rig.animate()
        #expect(try rig.width("0") >= 153.59)
        #expect(try rig.rect("0")[3] == 32)
        #expect(try rig.info("s-list").rect[2] > 800)
        #expect(try rig.info("overflow-end").opacity > 0.99)
        #expect(try rig.info("overflow-start").opacity == 0)
        let next = try rig.rt.findClickPoint("overflow-end")
        rig.down(next)
        rig.up(next)
        rig.animate()
        #expect(rig.rt.scrollOffset(forKey: "s-scroll").x > 240)
        #expect(rig.rt.state.picks.isEmpty)
        rig.update { $0.floor = nil; $0.showEdges = false }
        #expect(try rig.width("0") < 60)
        #expect(rig.rt.element(byKey: "overflow-start") == nil)
        #expect(rig.rt.element(byKey: "overflow-end") == nil)
    }

    @Test func variableWidthReorderUsesNeighborMidpoints() throws {
        let rig = Rig(width: 520) { s, kit in
            TabStrip<TabApp>(key: "s").overflow(.scroll())
                .tabs([.init(id: "a", title: "A"), .init(id: "b", title: "Very long second tab name"),
                       .init(id: "c", title: "Short")])
                .dragState(\.drag, current: s.drag)
                .onReorder { s, move, _ in
                    s.orders.append(move)
                    s.drop = s.drag.dropping
                }
                .build(s, kit: kit)
        }
        let point = try rig.center("a")
        let half = try rig.width("b") / 2 + 1
        rig.down(point)
        rig.move(Vec2(point.x + half - 1, point.y))
        guard case .reorder(_, let before, _, _, _) = rig.rt.state.drag.mode else {
            Issue.record("Missing reorder phase")
            return
        }
        #expect(before == 0)
        rig.move(Vec2(point.x + half + 1, point.y))
        rig.frame()
        rig.up(Vec2(point.x + half + 1, point.y))
        rig.settle()
        #expect(rig.rt.state.orders == [TabReorder(id: "a", from: 0, to: 1)])
        #expect(rig.rt.state.drop == rig.rt.state.orders.first)
        #expect(rig.rt.state.drag.dropping == nil)
        let incoming = try rig.center("c")
        rig.update { $0.drag.setIncoming(point: incoming) }
        #expect(rig.rt.state.drag.incomingSlot() == 2)
        let a = try rig.width("a"), b = try rig.width("b"), c = try rig.width("c")
        let place = try rig.info("s-list-incoming").rect
        #expect(abs(place[2] - (a + b + c) / 3) < 0.6)
    }

    @Test func operatingSystemDragKeepsClickPolicySeparateFromReorder() throws {
        let rig = Rig(width: 460) { s, kit in
            let native = StripTabItem<TabApp>(id: "native", title: "Native").dragOut().windowDrag(s.dragWindow)
                .decorate { tab, _ in
                    tab.dragOut { _ in DragItem().text("tab-native") }
                        .onDragStart { state, _ in state.starts.append("native") }
                        .onDragOutEnd { state, outcome, _ in state.ends.append(outcome) }
                }
            return TabStrip<TabApp>(key: "s")
                .tabs([native, .init(id: "next", title: "Next")])
                .viewportWidth(420)
                .selectOnDragStart(!s.deferred)
                .dragState(\.drag, current: s.drag)
                .onSelect { state, id, _ in state.picks.append(id) }
                .onReorder { state, order, _ in state.orders.append(order) }
                .build(s, kit: kit)
        }
        let p = try rig.center("native")
        rig.down(p)
        #expect(rig.rt.state.picks == ["native"])
        #expect(rig.rt.state.drag.phase == .idle)
        rig.up(p)
        rig.frame()
        #expect(rig.rt.state.picks == ["native"])
        for deferSelect in [false, true] {
            rig.update { $0.deferred = deferSelect; $0.picks = []; $0.starts = []; $0.ends = [] }
            rig.down(p)
            rig.move(Vec2(p.x + 12, p.y))
            #expect(rig.rt.takeDragOutStart()?.key == "s-tab-native")
            #expect(rig.rt.state.starts == ["native"])
            #expect(rig.rt.state.drag.phase == .idle)
            rig.rt.finishDragOut(.cancelled, at: rig.step())
            #expect(rig.rt.state.ends == [.cancelled])
            #expect(rig.rt.state.picks == (deferSelect ? [] : ["native"]))
            #expect(rig.rt.state.orders.isEmpty)
        }
        rig.down(p)
        #expect(rig.rt.state.picks.isEmpty)
        rig.up(p)
        #expect(rig.rt.state.picks == ["native"])
    }

    @Test func largeTextEndRevealsLastTab() throws {
        let rig = Rig(width: 400, height: 120) { state, kit in
            let items = (0..<8).map { StripTabItem<TabApp>(id: String($0), title: "Document \($0)") }
            return TabStrip(key: "s", tabs: items, selected: state.picks.last ?? "0")
                .viewportWidth(400).onSelect { s, id, _ in s.picks.append(id) }
                .build(state, kit: kit)
        }
        rig.update { $0.scale = 2.5 }
        let first = try rig.center("0")
        rig.move(first)
        rig.down(first)
        rig.up(first)
        rig.frame()
        _ = rig.rt.keyDown(KeyEvent(key: .end, mods: .none), at: rig.step())
        rig.animate()
        #expect(rig.rt.state.picks.last == "7")
        let viewport = try rig.info("s-scroll").rect
        let last = try rig.rect("7")
        #expect(last[0] >= viewport[0] - 0.5)
        #expect(last[0] + last[2] <= viewport[0] + viewport[2] + 0.5)
    }

    @Test func lazyContentBuildsOnlyTheNearbyBand() {
        var builds: [Int] = []
        let slots = (0..<500).map { TabSlot(id: String($0)) }
        let tree = TabStrip<TabApp>(key: "s").viewportWidth(460)
            .overflow(.scroll())
            .lazyTabs(slots) { index in
                builds.append(index)
                return .init(id: String(index), title: "Doc \(index)")
            }.build(TabApp(), kit: .neutral(dark: true))
        #expect(!tree.children.isEmpty)
        #expect(builds.contains(0))
        #expect(!builds.contains(400))
        #expect(builds.count < 50)
        #expect(Set(builds).count == builds.count)
    }
}
