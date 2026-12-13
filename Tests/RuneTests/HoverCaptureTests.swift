// crates/rune/src/runtime/hover_capture_tests.rs
import Testing
@testable import Rune
@testable import RuneMotion

@Suite("Pointer capture and hover")
struct HoverCaptureTests {
    private struct Model {
        var presses = 0
        var covered = false
        var cancel = false
        var resizing = false
        var handle: [Bool] = []
        var sibling: [Bool] = []
        var log: [String] = []
        var links: [String?] = []
        var linkPressed: [Bool] = []
        var secondary: [DragPhase] = []
        var cancelled = false
        var escaped = false
    }

    private final class Window {
        let rt: Runtime<Model>
        var now = 0.0
        var point = Vec2.zero
        let native: Bool
        init(_ native: Bool, size: Vec2 = Vec2(260, 140), view: @escaping (Model) -> El<Model>) {
            self.native = native
            rt = Runtime(state: Model(), viewport: size) { s, _ in view(s) }
            frame(0)
        }
        func frame(_ dt: Double = 1.0 / 60) {
            now += dt
            if native { _ = rt.renderFrame(at: now) } else { _ = rt.frame(at: now) }
        }
        func move(_ x: Float, _ y: Float, paint: Bool = true) {
            point = Vec2(x, y)
            rt.pointerMove(to: point, at: now)
            if paint { frame() }
        }
        func down(secondary: Bool = false) {
            if secondary { rt.secondaryDown(at: point, at: now) }
            else { rt.pointerDown(at: point, at: now) }
            frame()
        }
        func up(secondary: Bool = false) {
            if secondary { rt.secondaryUp(at: point, at: now) }
            else { rt.pointerUp(at: point, at: now) }
            frame()
        }
        func target(_ key: String) -> Float {
            guard let node = rt.flatNodes.first(where: { $0.key == key }) else { return -1 }
            return rt.hoverTarget(node.nodeId)
        }
        func value(_ key: String) -> Float {
            guard let node = rt.flatNodes.first(where: { $0.key == key }) else { return -1 }
            return rt.liveStore.get(Runtime<Model>.hoverTrackId(node.nodeId), Runtime<Model>.hoverProp) ?? 0
        }
        func group(_ key: String) -> Float {
            guard let node = rt.flatNodes.first(where: { $0.key == key }) else { return -1 }
            return rt.scene.store.target(node.nodeId, Props.GROUP_LIT) ?? 0
        }
        func center(_ index: Int) throws -> Vec2 {
            let path = try #require(rt.flatNodes.first { $0.key == "doc" }?.path)
            let rect = try #require(rt.linkBoxesByPath[path]?.first { $0.linkIndex == index }?.windowRects.first)
            return Vec2(rect.x + rect.z * 0.5, rect.y + rect.w * 0.5)
        }
    }

    @Test(arguments: [false, true])
    func pressOnDownAllowsImmediateSiblingEntryUnlessHoldingADrag(native: Bool) {
        for drag in [false, true] {
            let w = Window(native) { _ in
                var origin: El<Model> = el().key("button").size(80, 40)
                    .pressOnDown().onPress { $0.presses += 1 }
                if drag { origin = origin.onDrag { _, _, _ in } }
                return row().sizeFull().child(origin)
                    .child(el().key("other").size(80, 40).onHover { $0.log.append("other") }
                        .onHoverChange { s, on, _ in s.sibling.append(on) })
            }
            w.move(20, 20)
            w.down()
            #expect(w.rt.state.presses == 1)
            w.move(100, 20, paint: false)
            #expect(w.rt.state.sibling == (drag ? [] : [true]))
            #expect(w.rt.state.log == (drag ? [] : ["other"]))
            w.up()
            #expect(w.rt.state.sibling == [true])
            #expect(w.rt.state.log == ["other"])
            #expect(w.rt.state.presses == 1)
        }
    }

    @Test(arguments: [false, true])
    func swiftBooleanHoverFollowsChildrenAndExitsBeforeTheNextPaint(native: Bool) {
        let w = Window(native) { _ in
            row().sizeFull()
                .child(el().size(100, 50).onHover { s, on, _ in s.handle.append(on) }
                    .child(el().key("inside").size(90, 40).onPress { _ in }))
                .child(el().key("other").size(90, 40).onHover { $0.log.append("entered") })
        }
        w.move(20, 20)
        #expect(w.rt.state.handle == [true])
        w.down()
        w.move(120, 20, paint: false)
        #expect(w.rt.state.handle == [true, false])
        #expect(w.rt.state.log.isEmpty)
        w.up()
        #expect(w.rt.state.log == ["entered"])
        #expect(w.rt.state.handle == [true, false])
    }

    @Test(arguments: [false, true])
    func ancestorCaptureKeepsTheChildWashUntilThePointerLeaves(native: Bool) {
        for explicit in [false, true] {
            func item(_ key: String) -> El<Model> {
                let child: El<Model> = el().key(key).size(80, 40).hover(.white)
                if !explicit { return child }
                let fade = Anim<Float>(curve: .tween(duration: 0.1, easing: .easeOut))
                return child.hoverMotion(.instant, fade)
            }
            let w = Window(native) { _ in
                col().key("parent").size(100, 100).onPress { $0.presses += 1 }
                    .child(item("child")).child(item("other"))
            }
            w.move(40, 20)
            #expect(w.value("child") == 1)
            w.down()
            for _ in 0..<10 {
                #expect(w.target("child") == 1 && w.value("child") == 1 && w.target("other") == 0)
                w.frame()
            }
            w.up()
            #expect(w.rt.state.presses == 1 && w.value("child") == 1)
            w.down()
            w.move(40, 60)
            #expect(w.target("child") == 0 && w.target("other") == 0)
            w.move(40, 20)
            #expect(w.target("child") == 0)
            w.up()
            #expect(w.target("child") == 1)
        }
    }

    @Test(arguments: [false, true])
    func selectingRowsKeepsTheHoveredTextAndPadding(native: Bool) {
        func item(_ key: String) -> El<Model> {
            col().key(key).size(160, 40).p(10).hover(.white)
                .child(text(key).size(100, 20).selectable())
        }
        let w = Window(native) { _ in
            col().key("parent").size(200, 120).focusable().child(item("alpha")).child(item("beta"))
        }
        for point in [Vec2(25, 20), Vec2(5, 5)] {
            w.move(point.x, point.y)
            w.down()
            w.frame()
            #expect(w.target("alpha") == 1 && w.value("alpha") == 1)
            w.up()
            #expect(w.target("alpha") == 1)
        }
        w.move(25, 20)
        w.down()
        w.move(25, 60)
        #expect(w.target("alpha") == 0 && w.target("beta") == 0)
        w.up()
        #expect(w.target("beta") == 1)
    }

    @Test(arguments: [false, true])
    func ancestorPressKeepsGroupButCoverAndLeaveClearIt(native: Bool) {
        let instant = Anim<Float>.instant
        let w = Window(native) { s in
            let group: El<Model> = col().key("group").size(100, 40).hover(.white)
                .hoverGroup().hoverGroupShared("shared")
                .child(el().key("badge").size(20, 20).bg(.white).groupOpacity(0, 1)
                    .groupMotion(instant, instant))
            var parent: El<Model> = col().key("parent").size(200, 140)
                .onPress { _, tx in if s.cancel { tx.cancelPointer() } }
                .onSecondaryPress { s, _, _ in s.presses += 1 }
                .child(group)
                .child(el().key("peer").size(100, 40).hoverGroupShared("shared").hoverMotion(instant, instant))
                .child(el().key("own").size(100, 40).hover(.white).onPress { _ in })
            if s.covered { parent = parent.child(el().key("cover").absolute(x: 0, y: 0).size(100, 40).hit()) }
            return parent
        }
        w.move(30, 20)
        #expect(w.target("group") == 1 && w.group("badge") == 1 && w.target("peer") == 1)
        w.down()
        #expect(w.target("group") == 1 && w.group("badge") == 1 && w.target("peer") == 1)
        w.rt.update(at: w.now) { s, _ in s.covered = true }
        w.frame()
        #expect(w.target("group") == 0 && w.group("badge") == 0 && w.target("peer") == 0)
        w.rt.update(at: w.now) { s, _ in s.covered = false }
        w.up()
        #expect(w.target("group") == 1)
        w.down()
        w.rt.pointerLeave(at: w.now)
        w.frame()
        #expect(w.target("group") == 0)
        w.up()
        w.move(30, 20)
        w.down(secondary: true)
        #expect(w.target("group") == 1)
        w.up(secondary: true)
        #expect(w.rt.state.presses == 1 && w.target("group") == 1)
        w.move(30, 100)
        w.down()
        w.move(150, 100)
        #expect(w.target("own") == 0)
        w.up()
        w.rt.update(at: w.now) { s, _ in s.cancel = true }
        w.move(30, 20)
        w.down()
        w.up()
        #expect(w.target("group") == 0)
    }

    private func handles(_ native: Bool, bounds: Bool) -> Window {
        Window(native) { _ in
            let instant = Anim<Float>.instant
            let divider: El<Model> = el().key("handle").size(40, 60).cursor(.resizeEw)
                .hover(.white).hoverMotion(instant, instant).hoverTracksBounds(bounds)
                .pointerButtons([.primary, .secondary])
                .onHoverChange { s, on, _ in s.handle.append(on) }
                .onSecondaryPress { s, _, _ in s.log.append("click") }
                .onDrag { s, d, tx in
                    if tx.button == .secondary {
                        s.secondary.append(d.phase)
                        if d.phase == .up { s.log.append("up") }
                    } else if d.phase == .up {
                        s.cancelled = d.cancelled()
                        s.escaped = d.escaped()
                    }
                }
            return row().size(220, 60).child(divider)
                .child(el().key("sib").size(160, 60).cursor(.pointer).hover(.white)
                    .hoverMotion(instant, instant).onPress { _ in }
                    .onHover { $0.log.append("hover") }
                    .onHoverChange { s, on, _ in
                        s.sibling.append(on)
                        s.log.append(on ? "enter" : "leave")
                    })
        }
    }

    @Test(arguments: [false, true])
    func escapeTracksBoundsAndRestoresTheSiblingOnlyInsideTheWindow(native: Bool) {
        for left in [false, true] {
            let w = handles(native, bounds: !left)
            w.move(20, 30)
            w.down()
            w.move(100, 30)
            #expect(w.rt.state.handle == (left ? [true] : [true, false]))
            #expect(w.rt.state.log.isEmpty && w.target("sib") == 0)
            if left {
                w.rt.pointerLeave(at: w.now)
                w.frame()
                #expect(w.rt.pressing())
            } else {
                w.move(20, 30)
                w.move(100, 30)
                #expect(w.rt.state.handle == [true, false, true, false])
            }
            #expect(w.rt.keyDown(KeyEvent(key: .escape), at: w.now))
            w.frame()
            let state = w.rt.state
            #expect(state.cancelled && state.escaped)
            if left {
                #expect(w.rt.pointer() == nil && w.rt.hoveredPath == nil)
                #expect(state.log.isEmpty && state.handle == [true, false])
                #expect(w.target("sib") == 0 && w.rt.currentCursor() == .default)
            } else {
                #expect(state.sibling == [true] && state.log.filter { $0 == "hover" }.count == 1)
                #expect(w.target("sib") == 1 && w.rt.currentCursor() == .pointer)
            }
        }
    }

    @Test(arguments: [false, true])
    func secondaryUpFinishesTheDragBeforeASingleHoverAndRespectsLeave(native: Bool) {
        for left in [false, true] {
            let w = handles(native, bounds: true)
            w.move(20, 30)
            w.down(secondary: true)
            w.move(120, 30)
            #expect(w.rt.state.log.isEmpty && w.target("sib") == 0)
            if left { w.rt.pointerLeave(at: w.now) }
            w.up(secondary: true)
            #expect(w.rt.state.secondary == [.down, .move, .up])
            if left {
                #expect(w.rt.state.log == ["up"])
                #expect(w.rt.pointer() == nil && w.target("sib") == 0)
            } else {
                #expect(w.rt.state.log == ["up", "enter", "hover"])
                #expect(w.rt.state.sibling == [true] && w.target("sib") == 1)
            }
        }
    }

    @Test(arguments: [false, true])
    func unrelatedAloneAndSharedGroupPeersCannotChangeTheCapturedBand(native: Bool) {
        let w = Window(native) { _ in
            let instant = Anim<Float>.instant
            let band: El<Model> = row().key("band").size(200, 40).hover(.white)
                .hoverGroupShared("g").hoverMotion(instant, instant)
                .child(el().key("handle").size(40, 40).onDrag { _, _, _ in })
                .child(el().key("alone").size(40, 40).hover(.white).hoverAlone().hoverMotion(instant, instant))
            return col().size(260, 100).child(band)
                .child(el().key("peer").size(200, 40).hover(.white).hoverGroupShared("g").hoverMotion(instant, instant))
        }
        w.move(20, 20)
        #expect(w.target("band") == 1)
        w.down()
        w.move(60, 20)
        #expect(w.target("alone") == 0 && w.target("band") == 1)
        w.move(60, 60)
        #expect(w.target("peer") == 0 && w.target("band") == 0)
        w.up()
        #expect(w.target("peer") == 1 && w.target("band") == 1)
    }

    @Test(arguments: [false, true])
    func paintlessAloneChildKeepsShadowingUntilThePointerLeaves(native: Bool) {
        for sameFrame in [false, true] {
            let w = Window(native) { _ in
                row().key("parent").size(200, 40).hover(.white)
                    .hoverMotion(Anim<Float>.instant, Anim<Float>.instant).onPress { _ in }
                    .child(el().key("alone").size(40, 40).hoverAlone())
            }
            w.move(20, 20, paint: !sameFrame)
            w.down()
            #expect(w.target("parent") == 0)
            w.move(120, 20)
            #expect(w.target("parent") == 1)
            w.move(20, 20)
            #expect(w.target("parent") == 1)
            w.up()
            #expect(w.target("parent") == 0)
        }
    }

    @Test(arguments: [false, true])
    func sameLinkRemainsUnderSecondaryCaptureButChangingLinksWaitsForRelease(native: Bool) throws {
        let w = Window(native) { _ in
            col().key("parent").size(250, 60).onSecondaryPress { _, _, _ in }
                .child(text("Alpha then Beta").key("doc").size(246, 44).font(TextStyle(size: 18).lh(24))
                    .link(TextLink(0..<5, id: "one")).link(TextLink(11..<15, id: "two"))
                    .onLink { _, _, _ in }.onLinkHover { s, id, _, _ in s.links.append(id) })
        }
        let a = try w.center(0)
        let b = try w.center(1)
        w.move(a.x, a.y)
        #expect(w.rt.hoveredLink?.linkIndex == 0)
        w.down(secondary: true)
        #expect(w.rt.hoveredLink?.linkIndex == 0 && w.rt.state.links == ["one"])
        w.move(b.x, b.y)
        #expect(w.rt.hoveredLink == nil && w.rt.state.links == ["one", nil])
        w.up(secondary: true)
        #expect(w.rt.hoveredLink?.linkIndex == 1 && w.rt.state.links == ["one", nil, "two"])
        w.move((a.x + b.x) / 2, a.y)
        let prior = w.rt.state.links
        w.down(secondary: true)
        w.move(a.x, a.y)
        #expect(w.rt.state.links == prior && w.rt.hoveredLink == nil)
        w.up(secondary: true)
        #expect(w.rt.hoveredLink?.linkIndex == 0 && w.rt.state.links == prior + ["one"])
    }

    @Test(arguments: [false, true])
    func dividerOwnsTheCursorAndReleasesBeforeSendingHoverAndLinkEvents(native: Bool) throws {
        let w = Window(native, size: Vec2(360, 140)) { _ in
            let instant = Anim<Float>.instant
            let item: El<Model> = col().key("row").size(160, 40).hover(.white).hoverGroup().focusable()
                .hoverMotion(instant, instant).help("Row tooltip").onPress { _ in }
                .onHover { $0.log.append("row") }
                .onHoverChange { s, on, _ in s.log.append("row:\(on)") }
                .child(el().key("badge").size(12, 12).groupOpacity(0, 1).groupMotion(instant, instant))
            let link: El<Model> = text("Open docs now").key("doc").selectable().size(160, 40)
                .link(TextLink(5..<9, id: "docs")).onLink { _, _, _ in }
                .onLinkHover { s, id, _, tx in
                    s.links.append(id)
                    s.linkPressed.append(tx.pressing())
                }
            let divider: El<Model> = el().key("divider").size(6, 140).cursor(.resizeEw).hover(.white)
                .hoverMotion(instant, instant)
                .onHoverChange { s, on, _ in s.log.append("divider:\(on):\(s.resizing)") }
                .onDrag { s, drag, _ in
                    s.resizing = drag.phase != .up
                    if !s.resizing { s.log.append("up") }
                }
            let button: El<Model> = el().key("button").size(120, 40).cursor(.pointer)
                .hover(.white).hoverMotion(instant, instant).help("Button tooltip").onPress { _ in }
                .onHover { $0.sibling.append(true) }
                .onHoverChange { s, on, _ in s.log.append("button:\(on):\(s.resizing)") }
            return row().key("root").size(360, 140).onHover { $0.presses += 1 }
                .child(col().size(160, 140).child(item).child(link)).child(divider)
                .child(col().size(160, 140).child(button))
        }
        let link = try w.center(0)
        let rt = w.rt
        w.move(163, 20)
        #expect(rt.currentCursor() == .resizeEw && w.target("divider") == 1)
        #expect(rt.state.log == ["divider:true:false"])
        w.down()
        #expect(rt.state.resizing)
        w.move(40, 20)
        w.frame(1)
        #expect(rt.currentCursor() == .resizeEw && w.target("row") == 0 && w.group("badge") == 0)
        #expect(rt.helpTooltip() == nil && rt.hoveredPath == nil)
        w.move(link.x, link.y)
        #expect(rt.state.links.isEmpty && rt.hoveredLink == nil && rt.currentCursor() == .resizeEw)
        w.move(340, 20)
        #expect(rt.state.presses == 0)
        w.move(210, 20)
        w.frame(1)
        #expect(w.target("button") == 0 && rt.state.sibling.isEmpty && rt.helpTooltip() == nil)
        #expect(rt.state.log == ["divider:true:false"])
        w.up()
        #expect(!rt.state.resizing && w.target("button") == 1 && rt.currentCursor() == .pointer)
        #expect(rt.state.sibling == [true])
        #expect(rt.state.log == ["divider:true:false", "up", "divider:false:false", "button:true:false"])
        w.frame(2)
        #expect(rt.helpTooltip()?.text == "Button tooltip")
        w.move(163, 20)
        w.down()
        w.move(link.x, link.y)
        #expect(rt.state.links.isEmpty)
        w.up()
        #expect(rt.state.links == ["docs"] && rt.state.linkPressed == [false] && rt.hoveredLink != nil)
        rt.pointerDown(at: Vec2(163, 20), at: w.now)
        w.frame()
        #expect(rt.state.links == ["docs", nil] && rt.state.linkPressed == [false, true])
        rt.pointerUp(at: Vec2(163, 20), at: w.now)
    }
}

// crates/rune/src/runtime/hover_shared_capture_tests.rs
extension HoverCaptureTests {
    @Test(arguments: [false, true], [false, true])
    func sharedFooterDuringPressAndTextSelection(native: Bool, focusable: Bool) throws {
        let instant = Anim<Float>.instant
        func message(_ group: Int, _ index: Int, _ body: String) -> El<Model> {
            col().key("row\(group)-\(index)").size(300, 40).p(8)
                .hoverGroupShared("turn-\(group)").hoverMotion(instant, instant)
                .child(text(body).key("text\(group)-\(index)").selectable())
        }
        let w = Window(native, size: Vec2(300, 220)) { _ in
            let button: El<Model> = el().key("copy").size(60, 24).bg(.white).onPress { $0.presses += 1 }
            let footer: El<Model> = col().key("footer1").size(300, 40)
                .hoverGroupShared("turn-1").hoverMotion(instant, instant).hoverScale(1.02)
                .child(col().key("actions1").size(120, 32).bg(.white)
                    .groupOpacity(0, 1).groupMotion(instant, instant).groupScale(1.05).child(button))
            let next: El<Model> = col().key("footer2").size(300, 40)
                .hoverGroupShared("turn-2").hoverMotion(instant, instant)
                .child(el().key("actions2").size(120, 32).bg(.white).groupOpacity(0, 1))
            return col().key("list").size(300, 220).selectionGroup().focusable(focusable)
                .child(message(1, 1, "Alpha beta gamma")).child(message(1, 2, "Delta epsilon zeta"))
                .child(footer).child(message(2, 1, "Second message body")).child(next)
        }
        func point(_ key: String, dx: Float? = nil) throws -> Vec2 {
            let box = try #require(w.rt.elements().first { $0.key == key }?.rect)
            return Vec2(box[0] + (dx ?? box[2] * 0.5), box[1] + box[3] * 0.5)
        }
        func opacity(_ name: String) -> Float? { w.rt.elements().first { $0.key == name }?.opacity }
        func move(_ point: Vec2) { w.move(point.x, point.y) }
        let footer = try #require(w.rt.flatNodes.first { $0.key == "footer1" }?.nodeId)
        let actions = try #require(w.rt.flatNodes.first { $0.key == "actions1" }?.nodeId)
        func lit(sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(w.target("row1-1") == 1 && w.target("footer1") == 1, sourceLocation: sourceLocation)
            #expect(w.value("footer1") == 1 && w.group("actions1") == 1, sourceLocation: sourceLocation)
            #expect(opacity("actions1") == 1, sourceLocation: sourceLocation)
            #expect(w.rt.scene.store.target(footer, Props.HOVER_SCALE) == 1.02, sourceLocation: sourceLocation)
            #expect(w.rt.scene.store.target(actions, Props.GROUP_SCALE) == 1.05, sourceLocation: sourceLocation)
        }
        #expect(opacity("actions1") == 0)
        let first = try point("text1-1", dx: 10)
        let start = try point("text1-1", dx: 4)
        let second = try point("text1-2")
        let other = try point("text2-1", dx: 12)
        let copy = try point("copy")
        move(first)
        lit()
        for _ in 0..<3 {
            w.down()
            lit()
            for _ in 0..<2 { w.frame(); lit() }
            w.up()
            lit()
        }
        w.frame(1)
        for _ in 0..<2 {
            w.down()
            lit()
            w.up()
            lit()
        }
        w.frame(1)
        move(start)
        w.down()
        lit()
        move(second)
        lit()
        w.frame()
        lit()
        w.up()
        lit()
        #expect(w.rt.selectedText()?.contains("\n") == true)
        move(copy)
        lit()
        w.down()
        lit()
        w.up()
        #expect(w.rt.state.presses == 1)
        lit()
        w.frame(1)
        move(first)
        lit()
        w.down()
        move(other)
        #expect(w.target("footer1") == 0 && opacity("actions1") == 0)
        #expect(w.target("row2-1") == 0 && w.target("footer2") == 0)
        #expect(opacity("actions2") == 0)
        w.up()
        #expect(w.target("row2-1") == 1 && w.target("footer2") == 1)
        #expect(opacity("actions2") == 1)
    }

    @Test(arguments: [false, true])
    func unrelatedCapturedDragCannotLightSharedGroup(native: Bool) throws {
        let instant = Anim<Float>.instant
        let w = Window(native) { _ in
            let button: El<Model> = el().key("outside").size(260, 40).hover(.white)
                .hoverMotion(instant, instant).onPress { _ in }
            let message: El<Model> = col().key("msg").size(260, 40)
                .hoverGroupShared("turn").hoverMotion(instant, instant)
                .child(text("Assistant reply").selectable())
            let footer: El<Model> = col().key("footer").size(260, 40)
                .hoverGroupShared("turn").hoverMotion(instant, instant).hoverScale(1.03)
                .child(el().key("actions").size(100, 24).bg(.white)
                    .groupOpacity(0, 1).groupMotion(instant, instant).groupScale(1.05))
            return col().size(260, 140).child(button).child(message).child(footer)
        }
        let footer = try #require(w.rt.flatNodes.first { $0.key == "footer" }?.nodeId)
        let actions = try #require(w.rt.flatNodes.first { $0.key == "actions" }?.nodeId)
        func check(_ active: Bool) {
            let value: Float = active ? 1 : 0
            #expect(w.target("msg") == value && w.target("footer") == value)
            #expect(w.group("actions") == value)
            #expect(w.rt.elements().first { $0.key == "actions" }?.opacity == value)
            #expect((w.rt.scene.store.target(footer, Props.HOVER_SCALE) ?? 1) == (active ? 1.03 : 1))
            #expect((w.rt.scene.store.target(actions, Props.GROUP_SCALE) ?? 1) == (active ? 1.05 : 1))
        }
        w.move(40, 20)
        #expect(w.target("outside") == 1)
        w.down()
        w.move(40, 60)
        check(false)
        w.move(40, 100)
        check(false)
        w.point = Vec2(40, 60)
        w.up()
        check(true)
    }

    @Test func staleOrCyclicParentsCannotLeakHoverOwnership() throws {
        let w = Window(false) { _ in
            col().key("root").size(160, 100)
                .child(col().key("group").size(120, 60).hoverGroupShared("turn-1")
                    .child(col().key("branch").size(100, 40)
                        .child(el().key("leaf").size(80, 24))))
        }
        let rt = w.rt
        let leaf = try #require(rt.flatNodes.firstIndex { $0.key == "leaf" })
        let branch = try #require(rt.flatNodes.firstIndex { $0.key == "branch" })
        let group = try #require(rt.flatNodes.firstIndex { $0.key == "group" })
        let outside = rt.flatNodes.count + 10
        #expect(rt.ancestorHasHoverShare(leaf, key: "turn-1"))
        #expect(!rt.ancestorHasHoverShare(leaf, key: "turn-2"))
        #expect(!rt.ancestorHasHoverShare(outside, key: "turn-1"))
        rt.flatNodes[leaf].parentIndex = outside
        #expect(!rt.ancestorHasHoverShare(leaf, key: "turn-1"))
        #expect(rt.ancestorHasHoverShare(group, key: "turn-1"))
        rt.flatNodes[leaf].parentIndex = branch
        rt.flatNodes[branch].parentIndex = leaf
        #expect(!rt.ancestorHasHoverShare(leaf, key: "turn-1"))
        rt.flatNodes[branch].parentIndex = group
        rt.flatNodes[group].parentIndex = leaf
        #expect(rt.ancestorHasHoverShare(leaf, key: "turn-1"))
        #expect(!rt.ancestorHasHoverShare(leaf, key: "turn-2"))
    }
}
