import Foundation
import Rune
@testable import RuneKit
import Testing

@MainActor
@Suite("Popover anchors, arrows and dismissal")
struct PopoverSplitTests {
    private struct App {
        var open = true
        var split = false
        var point: Vec2?
        var external: String?
        var pointLast = true
        var trigger = Vec2(240, 180)
        var placement = Placement.bottomStart
        var gap: Float = 4
        var arrow: Bool?
        var arrowSize: Float?
        var sizeFirst = false
        var fill: Color?
        var passThrough = false
        var passFirst = false
        var escape = true
        var explicitFocus = false
        var allowClose = true
        var withTitle = false
        var width: Float? = 180
        var minWidth: Float?
        var maxWidth: Float?
        var closes = 0
        var outsideClicks = 0
        var insideClicks = 0
        var anyPresses = 0
        var secondary = 0
        var wheels = 0
    }

    private final class Driver {
        let rt: Runtime<App>
        var now = 0.0

        init(_ configure: (inout App) -> Void = { _ in }) {
            var app = App()
            configure(&app)
            rt = Runtime(state: app, viewport: Vec2(640, 420), pixelScale: 1, systemDark: true) { s, cx in
                var kit = Kit.neutral(dark: true)
                kit.popoverEscape = s.escape
                var layer: [El<App>] = []
                let trigger = Headless.Button<App>(text("Share").size(68, 24)).label("Share")
                    .onPress { $0.open.toggle() }.build().key("share-btn")
                let inside = Headless.Button<App>(text("Copy").size(68, 24)).label("Copy")
                    .onPress { $0.insideClicks += 1 }.build().key("copy-btn")
                var popover = Popover<App>("share").label("Share details").open(s.open)
                    .placement(s.placement).gutter(s.gap).padding(0)
                    .child(col().wFull().h(60).child(inside))
                if let width = s.width { popover = popover.width(width) }
                if let width = s.minWidth { popover = popover.minWidth(width) }
                if let width = s.maxWidth { popover = popover.maxWidth(width) }
                if s.withTitle { popover = popover.title("Share document") }
                if !s.pointLast, let point = s.point { popover = popover.at(point.x, point.y) }
                if let external = s.external { popover = popover.anchorKey(external) }
                if s.pointLast, let point = s.point { popover = popover.at(point.x, point.y) }
                if s.sizeFirst, let size = s.arrowSize { popover = popover.arrowSize(size) }
                if let enabled = s.arrow { popover = popover.arrow(enabled) }
                if !s.sizeFirst, let size = s.arrowSize { popover = popover.arrowSize(size) }
                if let fill = s.fill { popover = popover.surfaceFill(fill) }
                if s.passFirst { popover = popover.nonBlockingDismiss(s.passThrough) }
                if s.allowClose {
                    popover = popover.onCloseTx { state, tx in
                        state.open = false
                        state.closes += 1
                        if state.explicitFocus { tx.focus("after-btn") }
                    }
                }
                if !s.passFirst { popover = popover.nonBlockingDismiss(s.passThrough) }
                var base: El<App> = el().key("bg").wFull().hFull()
                    .onWheel { state, _, _ in state.wheels += 1; return true }
                    .onSecondaryClick { state, _, _ in state.secondary += 1 }
                    .child(Headless.Button<App>(text("Outside").size(96, 28)).label("Outside")
                        .onPress { $0.outsideClicks += 1 }.build().key("toolbar-btn")
                        .absolute(x: 24, y: 40).size(96, 28))
                    .child(Headless.Button<App>(text("Next").size(60, 28)).label("Next")
                        .build().key("after-btn").absolute(x: 480, y: 24).size(60, 28))
                    .child(Headless.Button<App>(text("Status").size(88, 28)).label("Status")
                        .onPress { $0.open = true }.build().key("external")
                        .absolute(x: 240, y: 92).size(88, 28))
                if s.split {
                    let open = s.open
                    let bar: El<App> = memo("clipped", open) {
                        let share = Popover<App>("share").open(open).trigger(trigger).buildTrigger(kit)
                        return col().size(96, 28).clipSoft(0).child(share)
                    }
                    base = base.child(bar.absolute(x: s.trigger.x, y: s.trigger.y))
                    popover.buildOverlay(kit, &layer)
                } else {
                    let button = popover.trigger(trigger).build(kit: kit, layer: &layer, cx: cx)
                    let bar: El<App> = col().key("clipped").size(96, 28).clipSoft(0).child(button)
                    base = base.child(bar.absolute(x: s.trigger.x, y: s.trigger.y))
                }
                if let last = layer.indices.last {
                    layer[last] = layer[last].onAnyPress { app, _, _, _ in app.anyPresses += 1 }
                }
                return root(base, layer)
            }
            settle()
        }

        func settle() {
            for _ in 0..<3 {
                rt.frame(at: now)
                rt.settleAll()
                now += 1.0 / 60
            }
            rt.frame(at: now)
        }

        func update(_ body: (inout App) -> Void) {
            rt.update(at: now) { state, _ in body(&state) }
            settle()
        }

        func rect(_ key: String) throws -> [Float] {
            try #require(rt.elements().first { !$0.exiting && $0.key == key }, "Missing \(key)").target
        }

        func click(_ key: String, button: PointerButton = .primary) throws {
            let rect = try rect(key)
            click(Vec2(rect[0] + rect[2] / 2, rect[1] + rect[3] / 2), button: button)
        }

        func click(_ point: Vec2, button: PointerButton = .primary) {
            rt.pointerDown(at: point, button: button, at: now)
            rt.pointerUp(at: point, button: button, at: now)
            settle()
        }

        func escape() {
            _ = rt.keyDown(.init(key: .escape), at: now)
            settle()
        }
        func focus(_ key: String) {
            rt.update(at: now) { _, tx in tx.focus(key) }
            settle()
        }
        var focus: String? { rt.elements().first { !$0.exiting && $0.focused }?.key }
        func a11y(_ key: String) throws -> [String: Any]? {
            let data = Data(rt.accessibilityJSON(pretty: false).utf8)
            let node = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            func find(_ current: [String: Any]) -> [String: Any]? {
                if current["key"] as? String == key { return current }
                for child in current["children"] as? [[String: Any]] ?? [] {
                    if let found = find(child) { return found }
                }
                return nil
            }
            return find(node)
        }
    }

    @Test func splitTriggerMatchesCombinedAcrossClippedMemoAndReturnsFocus() throws {
        for open in [true, false] {
            let full = Driver { $0.open = open }
            let split = Driver { $0.open = open; $0.split = true }
            for key in ["share-trigger", "share-btn"] + (open ? ["share-content", "share-scrim", "copy-btn"] : []) {
                let a = try full.rect(key)
                let b = try split.rect(key)
                #expect(zip(a, b).allSatisfy { abs($0 - $1) < 0.5 }, "Different geometry for \(key), \(a) vs \(b)")
            }
            let splitJSON = split.rt.accessibilityJSON(pretty: false)
            let combinedJSON = full.rt.accessibilityJSON(pretty: false)
            #expect(splitJSON == combinedJSON)
            if !open { try split.click("share-btn") }
            let button = try #require(try split.a11y("share-btn"))
            #expect((button["states"] as? [String])?.contains("expanded") == true)
            let trigger = try split.rect("share-trigger")
            let panel = try split.rect("share-content")
            #expect(abs(panel[0] - trigger[0]) < 0.5)
            #expect(abs(panel[1] - trigger[1] - trigger[3] - 4) < 0.5)
            #expect(try split.a11y("share-content")?["name"] as? String == "Share details")
            split.focus("copy-btn")
            #expect(split.focus == "copy-btn")
            split.escape()
            #expect(!split.rt.state.open && split.rt.state.closes == 1)
            #expect(split.focus == "share-btn")
        }
    }

    @Test func externalAnchorRestoresFocusAndEmptyKeyReturnsToTrigger() throws {
        let d = Driver { $0.external = "external"; $0.gap = 6 }
        let external = try d.rect("external")
        let panel = try d.rect("share-content")
        #expect(abs(panel[0] - external[0]) < 0.5 && abs(panel[1] - external[1] - external[3] - 6) < 0.5)
        d.focus("copy-btn")
        d.escape()
        #expect(d.focus == "external")
        d.update { $0.external = ""; $0.open = true }
        let trigger = try d.rect("share-trigger")
        let reset = try d.rect("share-content")
        #expect(abs(reset[0] - trigger[0]) < 0.5 && abs(reset[1] - trigger[1] - trigger[3] - 6) < 0.5)
    }

    @Test func pointPlacementAndPrecedenceHandleFlipsAndInvalidInputs() throws {
        let d = Driver { $0.point = Vec2(200, 150); $0.external = "external"; $0.gap = 8 }
        let point = try d.rect("share-point")
        let panel = try d.rect("share-content")
        #expect(point == [200, 150, 0, 0])
        #expect(abs(panel[0] - 200) < 0.5 && abs(panel[1] - 158) < 0.5)
        #expect(try d.a11y("share-point") == nil)
        d.update { $0.pointLast = false }
        #expect(d.rt.presented("share-point") == nil)
        let external = try d.rect("external")
        let keyed = try d.rect("share-content")
        #expect(abs(keyed[1] - external[1] - external[3] - 8) < 0.5)
        d.update { $0.pointLast = true; $0.point = Vec2(220, 415) }
        let flipped = try d.rect("share-content")
        #expect(abs(flipped[1] + flipped[3] + 8 - 415) < 0.5)
        d.update { $0.point = Vec2(.nan, -.infinity) }
        #expect(try d.rect("share-point") == [0, 0, 0, 0])
        let clamped = try d.rect("share-content")
        #expect(clamped[0] >= 7.5 && clamped[1] >= 7.5)
    }

    @Test func arrowSpanRejectsDegenerateCornersAndClampsAnchor() {
        for value: Float in [0, -3, .nan, .infinity] {
            #expect(arrowSpan(edgeLength: 100, radius: 6, size: value, align: .center, anchorCenter: nil) == nil)
        }
        #expect(arrowSpan(edgeLength: 20, radius: 20, size: 6, align: .center, anchorCenter: nil) == nil)
        let a = arrowSpan(edgeLength: 100, radius: 6, size: 6, align: .center, anchorCenter: 2)
        let b = arrowSpan(edgeLength: 100, radius: 6, size: 6, align: .center, anchorCenter: 99)
        #expect(a?.center == 12 && a?.halfBase == 6)
        #expect(b?.center == 88 && b?.halfBase == 6)
    }

    @Test func arrowFollowsAllFourSidesAndPaintsTheCardColors() throws {
        let d = Driver()
        for (enabled, size) in [(nil as Bool?, nil as Float?), (false, 9), (nil, 4), (true, 0), (true, -3), (true, .nan)] {
            d.update { $0.arrow = enabled; $0.arrowSize = size }
            #expect(d.rt.presented("arrow") == nil)
            #expect(try abs(d.rect("share-content")[1] - 208) < 0.5)
        }
        for side in [Placement.bottom, .top, .left, .right] {
            d.update { $0.arrow = true; $0.arrowSize = nil; $0.placement = side }
            let t = try d.rect("share-trigger")
            let a = try d.rect("arrow")
            #expect(try d.a11y("arrow") == nil)
            switch side {
            case .bottom: #expect(abs(a[1] - t[1] - t[3] - 4) < 0.5)
            case .top: #expect(abs(a[1] + a[3] + 4 - t[1]) < 0.5)
            case .left: #expect(abs(a[0] + a[2] + 4 - t[0]) < 0.5)
            case .right: #expect(abs(a[0] - t[0] - t[2] - 4) < 0.5)
            default: break
            }
            let panel = try d.rect("share-content")
            let instances = d.rt.renderFrame(at: d.now).instances
            let card = try #require(instances.first {
                $0.params.y == KIND_RECT && abs($0.rect.z - panel[2]) < 0.5 && $0.border.w > 0
            })
            let tip = try #require(instances.first { $0.params.y == KIND_TRIANGLE })
            #expect(tip.fill == card.fill)
            // A translucent round join uses the Swift renderer’s expanded stroke mesh
            // to prevent double-blending. Check the source legs and resulting mesh.
            let legs = instances.filter { $0.params.y == KIND_TRIANGLE && $0.fill == card.border }
            #expect(legs.count >= 4)
            let border = Color(r: 0.8, g: 0.4, b: 0.2, a: 0.5)
            let arrow = PopoverArrow(side: side.split().0, align: .center, size: 6,
                                     radius: 4, fill: .white, border: border)
            guard case let .stroke(points, closed, width, cap, color) = arrow.shape(6, offset: 0).ops.last else {
                Issue.record("Missing arrow border")
                continue
            }
            #expect(points.count == 3 && !closed)
            #expect(width == 1 && cap == .round && color == border)
            #expect(abs(points[0].x - points[2].x) + abs(points[0].y - points[2].y) == 12)
        }
    }

    @Test func opaqueSeamAndTranslucentTriangleFollowSurfaceOverride() throws {
        let d = Driver { $0.point = Vec2(260, 180); $0.arrow = true; $0.placement = .bottom }
        for alpha: Float in [1, 0.6] {
            d.update { $0.fill = Color(r: 0.2, g: 0.4, b: 0.7, a: alpha) }
            let arrow = try d.rect("arrow")
            #expect(abs(arrow[0] + arrow[2] / 2 - 260) < 0.5)
            let instances = d.rt.renderFrame(at: d.now).instances
            let card = try #require(instances.first {
                $0.params.y == KIND_RECT && abs($0.rect.z - 180) < 0.5 && $0.border.w > 0
            })
            let tip = try #require(instances.first { $0.params.y == KIND_TRIANGLE })
            #expect(tip.fill == card.fill && abs(tip.fill.w - alpha) < 0.001)
            let seams = instances.filter { $0.params.y == KIND_RECT && $0.fill == card.fill && $0.rect.w <= 1.5 }
            #expect(seams.count == (alpha == 1 ? 1 : 0))
        }
    }

    @Test func explicitWidthWinsOverClampsAndMinimumWinsConflicts() throws {
        let d = Driver { $0.minWidth = 240; $0.maxWidth = 144 }
        #expect(try abs(d.rect("share-content")[2] - 180) < 0.5)
        d.update { $0.width = nil }
        #expect(try abs(d.rect("share-content")[2] - 240) < 0.5)
        d.update { $0.minWidth = nil; $0.maxWidth = 98 }
        #expect(try d.rect("share-content")[2] <= 98.5)
    }

    @Test func arrowSizeOrderAndFlippedPlacementRespectGutterAndRadius() throws {
        let d = Driver { $0.arrow = true; $0.arrowSize = 8; $0.trigger = Vec2(240, 390) }
        for first in [false, true] {
            d.update { $0.sizeFirst = first }
            let arrow = try d.rect("arrow")
            #expect(abs(arrow[2] - 16) < 0.5)
            #expect(abs(arrow[1] + arrow[3] + 4 - 390) < 0.5)
        }
        d.update { $0.point = Vec2(2, 180); $0.placement = .bottom }
        let nearEdge = try d.rect("arrow")
        let panel = try d.rect("share-content")
        #expect(nearEdge[0] >= panel[0] + Kit.neutral(dark: true).radius.md - 0.05)
    }

    @Test func nonBlockingDismissPreservesCallerObserverAndOutsideInteractions() throws {
        let d = Driver { $0.withTitle = true }
        #expect(d.rt.presented("share-scrim") != nil)
        try d.click("toolbar-btn")
        #expect(!d.rt.state.open && d.rt.state.outsideClicks == 0)
        for before in [true, false] {
            d.update { app in
                app.open = true
                app.passThrough = true
                app.passFirst = before
                app.closes = 0
                app.outsideClicks = 0
                app.insideClicks = 0
                app.anyPresses = 0
            }
            #expect(d.rt.presented("share-scrim") == nil)
            #expect(try d.a11y("dismiss-observer") == nil)
            try d.click("copy-btn")
            #expect(d.rt.state.open && d.rt.state.insideClicks == 1)
            #expect(d.rt.state.closes == 0 && d.rt.state.anyPresses == 1)
            try d.click("close")
            #expect(!d.rt.state.open && d.rt.state.closes == 1)
            d.update { $0.open = true }
            try d.click("toolbar-btn")
            #expect(!d.rt.state.open && d.rt.state.outsideClicks == 1)
            #expect(d.rt.state.closes == 2)
        }
        d.update { $0.open = true }
        d.rt.wheel(WheelEvent(dy: -30), at: Vec2(40, 250), now: d.now)
        d.settle()
        #expect(d.rt.state.wheels > 0)
        d.click(Vec2(40, 250), button: .secondary)
        #expect(!d.rt.state.open && d.rt.state.secondary == 1)
        d.update { $0.open = true; $0.escape = false; $0.explicitFocus = true }
        d.focus("copy-btn")
        d.escape()
        #expect(d.rt.state.open)
        d.update { $0.escape = true }
        d.escape()
        #expect(!d.rt.state.open && d.focus == "after-btn")
        d.update { $0.open = true; $0.allowClose = false }
        #expect(d.rt.presented("share-scrim") == nil)
        #expect(d.rt.presented("dismiss-observer") == nil)
    }
}

extension PopoverSplitTests {
    @Test func modalChildDismissalStaysScopedRegardlessOfAnchorAndLayerOrder() throws {
        struct Model {
            var dialog = true
            var popover = true
            var background = true
            var nonblocking = false
            var wheels = 0
            var clicks = 0
        }
        for external in [false, true] {
            for before in [false, true] {
                let rt = Runtime(state: Model(), viewport: Vec2(800, 600)) { model, cx in
                    let kit = Kit.neutral(dark: true)
                    var layer: [El<Model>] = []
                    let background = Popover<Model>("outside").trigger(el().size(40, 20))
                        .open(model.background).nonBlockingDismiss(true).onClose { $0.background = false }
                        .child(el().size(80, 40)).build(kit: kit, layer: &layer, cx: cx)
                    let button = Headless.Button<Model>(text("Open").size(48, 28))
                        .onPress { $0.popover = true }.build().key("external")
                    var bubble = Popover<Model>("inside").label("Dialog popover").width(160)
                        .placement(.bottomStart).open(model.popover).modalWheelOutside(true)
                        .nonBlockingDismiss(model.nonblocking).onClose { $0.popover = false }
                        .child(el().key("plain").size(120, 40))
                    if external { bubble = bubble.anchorKey("external") }
                    let anchor = external ? button : Popover<Model>("inside")
                        .trigger(button).open(model.popover).buildTrigger(kit)
                    if before { bubble.buildOverlay(kit, &layer) }
                    let action = Headless.Button<Model>(text("Apply").size(70, 28))
                        .onPress { $0.clicks += 1 }.build().key("apply")
                    Dialog<Model>("settings", "Settings").open(model.dialog).width(420).height(300)
                        .onClose { $0.dialog = false }
                        .child(col().sizeFull().p(16).gap(16)
                            .onWheel { s, _, _ in s.wheels += 1; return true }
                            .child(anchor).child(el().wFull().h(120)).child(action))
                        .build(kit: kit, layer: &layer)
                    if !before { bubble.buildOverlay(kit, &layer) }
                    return root(col().sizeFull().p(16).child(background), layer)
                }
                var time = 0.0
                func settle() {
                    for _ in 0..<3 {
                        rt.frame(at: time)
                        rt.settleAll()
                        time += 1.0 / 60
                    }
                    rt.frame(at: time)
                }
                func center(_ key: String) throws -> Vec2 {
                    let rect = try #require(rt.elements().first { !$0.exiting && $0.key == key }).target
                    return Vec2(rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5)
                }
                func click(_ point: Vec2) {
                    rt.pointerDown(at: point, at: time)
                    rt.pointerUp(at: point, at: time)
                    settle()
                }
                func reopen(_ nonblocking: Bool = false) {
                    rt.update(at: time) { s, _ in
                        s.popover = true
                        s.nonblocking = nonblocking
                    }
                    settle()
                }
                settle()
                click(try center("plain"))
                #expect(rt.state.popover && rt.state.dialog)
                click(try center("apply"))
                #expect(!rt.state.popover && rt.state.dialog && rt.state.background)
                #expect(rt.state.clicks == 0)
                reopen()
                click(Vec2(10, 10))
                #expect(!rt.state.popover && rt.state.dialog && rt.state.background)
                reopen()
                rt.wheel(.init(dy: -40), at: try center("apply"), now: time)
                settle()
                #expect(!rt.state.popover && rt.state.dialog && rt.state.wheels >= 1)
                reopen(true)
                click(try center("apply"))
                #expect(!rt.state.popover && rt.state.dialog && rt.state.background)
                #expect(rt.state.clicks == 1)
                click(Vec2(10, 10))
                #expect(!rt.state.dialog && rt.state.background)
            }
        }
    }
}
