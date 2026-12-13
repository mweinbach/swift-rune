import Testing
@testable import Rune

@Suite
struct CursorOriginTests {
    @Test(arguments: [false, true])
    func decorationCanOverrideAnExistingHitWithoutBecomingATarget(_ native: Bool) {
        let rt = Runtime(state: (), viewport: Vec2(300, 260)) { _, _ in
            let wrapped: El<Void> = el().key("wrapped").size(300, 40).cursor(.crosshair)
                .child(el().key("wrapped-hover").size(150, 40).onHoverChange { _, _, _ in })
            let observer: El<Void> = el().key("row").size(300, 40)
                .child(el().key("btn").size(100, 40).cursor(.pointer).onClick { _ in })
                .child(el().key("observer").absolute(x: 0, y: 0).size(100, 40).onPointerMove { _, _, _ in })
            let page: El<Void> = col().key("page").size(300, 200).cursor(.grab).onDrag { _, _, _ in }
                .child(el().key("text-band").size(300, 40).cursor(.text).onHoverChange { _, _, _ in })
                .child(el().key("default-band").size(300, 40).cursor(.default).onHoverChange { _, _, _ in })
                .child(wrapped).child(observer)
            let handle: El<Void> = el().key("handle").size(300, 60).cursor(.move)
                .child(el().key("hover-only").size(100, 60).onHoverChange { _, _, _ in })
            return col().sizeFull().child(page).child(handle)
        }
        func frame(_ t: Double) {
            if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
        }
        frame(0)
        let text = Vec2(100, 20)
        rt.pointerMove(to: text, at: 0.01)
        frame(0.016)
        #expect(rt.currentCursor() == .text)
        rt.pointerDown(at: text, at: 0.02)
        #expect(rt.currentCursor() == .grab)
        rt.pointerUp(at: text, at: 0.03)
        #expect(rt.currentCursor() == .text)
        let cases: [(Float, Float, Cursor)] = [
            (100, 60, .default), (50, 100, .crosshair), (200, 100, .crosshair),
            (50, 140, .pointer), (100, 180, .grab), (50, 230, .move), (200, 230, .default),
        ]
        for (i, test) in cases.enumerated() {
            let (x, y, cursor) = test
            rt.pointerMove(to: Vec2(x, y), at: Double(i + 4) / 100)
            #expect(rt.currentCursor() == cursor, "At \(x), \(y)")
        }
    }
}

extension CursorOriginTests {
    private struct Model {
        var grip = true
        var rowPresses = 0
        var buttonPresses = 0
        var dragging = false
    }

    private static func view(_ state: Model, _ cx: inout Cx<Model>) -> El<Model> {
        cx.pressCursor(.pointer)
        var grip: El<Model> = el().key("grip").absolute(x: 0, y: 0).size(40, 40)
            .child(el().key("icon").absolute(x: 12, y: 12).size(16, 16))
        if state.grip { grip = grip.cursor(.grab) }
        let row: El<Model> = el().key("row").absolute(x: 0, y: 0).size(300, 40)
            .cursor(state.dragging ? .grabbing : .crosshair)
            .onClick { $0.rowPresses += 1 }
            .onDrag { state, drag, _ in state.dragging = drag.phase != .up }
            .child(grip)
            .child(el().key("obs").absolute(x: 28, y: 0).size(12, 40).onPointerMove { _, _, _ in })
            .child(el().key("btn").absolute(x: 36, y: 0).size(44, 40).onClick { $0.buttonPresses += 1 })
            .child(el().key("reset").absolute(x: 90, y: 0).size(40, 40).cursor(.default))
            .child(el().key("outer").absolute(x: 140, y: 0).size(60, 40).cursor(.alias)
                .child(el().key("inner").absolute(x: 0, y: 0).size(24, 40).cursor(.help)))
        let press: El<Model> = el().key("press-row").absolute(x: 0, y: 50).size(200, 30)
            .onClick { _ in }
            .child(el().key("press-grip").size(30, 30).cursor(.grab))
        let panel: El<Model> = el().key("hit-panel").absolute(x: 0, y: 90).size(120, 30).hit()
            .child(el().key("panel-copy").absolute(x: 0, y: 0).size(40, 30).cursor(.copy))
        return el().sizeFull().child(row).child(press).child(panel)
            .child(el().key("behind").absolute(x: 140, y: 90).size(60, 30).cursor(.wait))
            .child(el().key("front").absolute(x: 140, y: 90).size(60, 30).hit())
            .child(el().key("alone").absolute(x: 0, y: 140).size(80, 30).cursor(.move))
    }

    @Test(arguments: [false, true])
    func observerAndHitPanelRespectPaintOrder(_ native: Bool) {
        let rt = Runtime(state: Model(), viewport: Vec2(320, 200)) { state, cx in Self.view(state, &cx) }
        func paint(_ t: Double) {
            if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
        }
        paint(0)
        let cases: [(Float, Float, Cursor)] = [
            (20, 155, .default), (8, 20, .grab), (20, 20, .grab), (32, 20, .grab),
            (38, 20, .pointer), (110, 20, .default), (152, 20, .help), (180, 20, .alias),
            (250, 20, .crosshair), (10, 65, .grab), (100, 65, .pointer),
            (20, 105, .copy), (80, 105, .default), (160, 105, .default),
        ]
        for (i, sample) in cases.enumerated() {
            let (x, y, expected) = sample
            rt.pointerMove(to: Vec2(x, y), at: Double(i + 1) / 100)
            let actual = rt.currentCursor()
            #expect(actual == expected, "At \(x), \(y)")
        }
        let point = Vec2(20, 20)
        rt.pointerMove(to: point, at: 0.2)
        rt.update(at: 0.21) { value, _ in value.grip = false }
        paint(0.22)
        #expect(rt.currentCursor() == .crosshair)
        rt.update(at: 0.23) { value, _ in value.grip = true }
        paint(0.24)
        #expect(rt.currentCursor() == .grab)
        rt.pointerDown(at: point, at: 0.25)
        paint(0.26)
        #expect(rt.currentCursor() == .grabbing)
        rt.pointerUp(at: point, at: 0.27)
        paint(0.28)
        #expect(rt.currentCursor() == .grab)
        #expect(rt.state.rowPresses == 1)
        #expect(rt.state.buttonPresses == 0)
    }

    @Test func bareRootStillSuppliesTheWindowCursor() {
        let rt = Runtime(state: (), viewport: Vec2(60, 40)) { _, _ in el().sizeFull().cursor(.help) }
        _ = rt.frame(at: 0)
        rt.pointerMove(to: Vec2(10, 10), at: 0.01)
        #expect(rt.currentCursor() == .help)
        rt.pointerMove(to: Vec2(100, 10), at: 0.02)
        #expect(rt.currentCursor() == .default)
    }
}

extension CursorOriginTests {
    private struct Layers {
        var disabled = false
        var order: Int16 = 0
        var rtl = false
        var modal = false
    }

    private static func layers(_ state: Layers, _ cx: inout Cx<Layers>) -> El<Layers> {
        cx.pressCursor(.pointer)
        if state.disabled { cx.disabledCursor(.notAllowed) }
        let controls: El<Layers> = el().key("grab-wrap").absolute(x: 80, y: 10).size(90, 30).cursor(.grab)
            .child(el().key("inner-disabled").role(.button).absolute(x: 0, y: 0).size(30, 30).disabled())
            .child(el().key("inner-out").role(.button).absolute(x: 30, y: 0).size(30, 30)
                .disabled().noDisabledCursor())
        let list: El<Layers> = col().key("scroller").absolute(x: 10, y: 60).size(100, 40).scrollY()
            .child(el().size(100, 60))
            .child(el().key("clipped-grip").size(100, 30).cursor(.grab))
        var root: El<Layers> = el().sizeFull()
            .child(el().key("canvas").absolute(x: 0, y: 0).size(320, 240).cursor(.crosshair).onClick { _ in })
            .child(el().key("disabled").role(.button).absolute(x: 10, y: 10).size(60, 30).disabled()
                .child(el().key("disabled-grip").size(30, 30).cursor(.grab)))
            .child(controls)
            .child(el().key("inert").absolute(x: 180, y: 10).size(40, 30).inert().cursor(.grab))
            .child(el().key("hidden").absolute(x: 230, y: 10).size(40, 30).opacity(0).cursor(.grab))
            .child(list)
        root = root
            .child(el().key("lifted").absolute(x: 130, y: 60).size(50, 30)
                .paintOrder(state.order).cursor(.grab))
            .child(el().key("button").absolute(x: 130, y: 60).size(50, 30).onClick { _ in })
            .child(el().key("rtl-grip").absolute(x: 200, y: 60).size(40, 30)
                .cursor(.resizeNwse).mirrorInRtl())
        if state.modal {
            root = root.child(el().key("modal").absolute(x: 120, y: 120).size(160, 80)
                .modal(clickOutside: true) { $0.modal = false }
                .child(el().key("modal-grip").absolute(x: 10, y: 10).size(40, 30).cursor(.grab)))
        }
        return root.dir(state.rtl ? .rtl : .ltr)
    }

    @Test(arguments: [false, true])
    func disabledClippedRaisedAndModalCursors(_ native: Bool) throws {
        let rt = Runtime(state: Layers(), viewport: Vec2(320, 240)) { state, cx in Self.layers(state, &cx) }
        var t = 0.0
        func draw() {
            if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
        }
        func cursor(_ x: Float, _ y: Float) -> Cursor {
            t += 0.01
            rt.pointerMove(to: Vec2(x, y), at: t)
            return rt.currentCursor()
        }
        draw()
        #expect(cursor(20, 25) == .crosshair)
        rt.update(at: t) { value, _ in value.disabled = true }
        draw()
        #expect(cursor(20, 25) == .notAllowed)
        #expect(cursor(95, 25) == .notAllowed)
        #expect(cursor(125, 25) == .grab)
        #expect(cursor(155, 25) == .grab)
        #expect(cursor(200, 25) == .crosshair)
        #expect(cursor(250, 25) == .crosshair)
        #expect(cursor(40, 130) == .crosshair)
        rt.wheel(WheelEvent(dy: -200), at: Vec2(40, 75), now: t)
        draw()
        #expect(cursor(40, 85) == .grab)
        #expect(cursor(155, 75) == .pointer)
        rt.update(at: t) { value, _ in value.order = 5 }
        draw()
        #expect(cursor(155, 75) == .grab)
        let before = try #require(rt.find("rtl-grip"))
        #expect(cursor(before.x, before.y) == .resizeNwse)
        rt.update(at: t) { value, _ in value.rtl = true }
        draw()
        let after = try #require(rt.find("rtl-grip"))
        #expect(cursor(after.x, after.y) == .resizeNesw)
        rt.update(at: t) { value, _ in
            value.rtl = false
            value.modal = true
        }
        draw()
        #expect(cursor(155, 25) == .default)
        // The modal blocks its background immediately, but the new grip
        // is hittable only after the entrance has advanced beyond zero.
        t += 1.0 / 60
        draw()
        #expect(cursor(145, 145) == .grab)
    }

    @Test(arguments: [false, true])
    func linkedTextOutsideTheLinkNeedsAnUnderlyingTarget(_ native: Bool) throws {
        let rt = Runtime(state: true, viewport: Vec2(240, 60)) { hit, _ in
            let item: El<Bool> = text("Plain text and docs").key("linked")
                .font(TextStyle(size: 14, weight: 400).lh(20)).w(220)
                .link(TextLink(15..<19, id: "docs")).cursor(.help)
            let box: El<Bool> = el().size(240, 40).child(item)
            return hit ? box.onClick { _ in } : box
        }
        for i in 0...1 {
            let t = Double(i) / 60
            if i > 0 { rt.update(at: t) { hit, _ in hit = false } }
            if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
            rt.pointerMove(to: Vec2(8, 10), at: t)
            #expect(rt.currentCursor() == (i == 0 ? .help : .default))
        }
    }

    @Test func selectableCursorHonorsInheritedSelectionSuppression() throws {
        let rt = Runtime(state: true, viewport: Vec2(220, 120)) { enabled, _ in
            col().sizeFull().selectionEnabled(enabled)
                .child(el().size(120, 30).cursor(.pointer).onClick { _ in })
                .child(el().size(120, 30).hit().cursor(.wait))
                .child(text("Selectable text").key("text").w(200).selectable())
        }
        _ = rt.renderFrame(at: 0)
        rt.pointerMove(to: Vec2(20, 15), at: 0.01)
        #expect(rt.currentCursor() == .pointer)
        let point = try #require(rt.find("text"))
        rt.pointerMove(to: point, at: 0.02)
        #expect(rt.currentCursor() == .text)
        rt.update(at: 0.03) { value, _ in value = false }
        _ = rt.renderFrame(at: 0.04)
        rt.pointerMove(to: point, at: 0.05)
        #expect(rt.currentCursor() == .default)
    }
}

extension CursorOriginTests {
    @Test(arguments: [false, true])
    func standalonePreviewAndDecorationHaveDistinctCursorPolicies(_ native: Bool) {
        let rt = Runtime(state: (), viewport: Vec2(200, 100)) { _, _ in
            col().sizeFull()
                .child(el().role(.image).label("Picture").size(140, 30).cursor(.zoomIn)
                    .child(text("Loading…").size(90, 30)))
                .child(el().size(140, 30).cursor(.zoomIn))
                .child(el().role(.image).label("Inert").size(140, 30).inert().cursor(.zoomIn))
        }
        if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
        let points: [(Vec2, Cursor)] = [
            (Vec2(20, 15), .zoomIn), (Vec2(120, 15), .zoomIn), (Vec2(150, 15), .default),
            (Vec2(20, 45), .default), (Vec2(20, 75), .default),
        ]
        for (i, pair) in points.enumerated() {
            rt.pointerMove(to: pair.0, at: Double(i + 1) / 100)
            #expect(rt.currentCursor() == pair.1, "at \(pair.0)")
        }
    }
}
