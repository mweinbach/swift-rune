import Foundation
@testable import Rune
@testable import RuneKit
import Testing

@MainActor
struct PreviewFrameTests {
    private struct App {
        var zoom = ImageZoom()
        var open = true
        var percentage = 125
        var actions = [String]()
        var swallowed = false
    }

    private enum Kind { case image, document, page }
    private static let viewport = Vec2(1000, 700)

    private func make(
        _ kind: Kind, leading: Bool = true, trailing: Bool = true, fill: Color? = nil,
        animate: Bool = false, scale: Float = 1
    ) -> Runtime<App> {
        let k = Kit.neutral(dark: true).withTextScale(scale)
        let size = Self.viewport
        let transition = Transition.offset(y: 40).combined(with: .opacity)
        let rt = Runtime(state: App(open: !animate), viewport: size) { app, _ in
            let root: El<App> = el().size(size.x, size.y)
            if !app.open {
                return root.child(el().key("open").size(80, 32).onPress { $0.open = true })
            }
            let counter: El<App> = row().key("counter").size(72, 28).bg(k.c.layer01).child(text("3 of 12"))
            let badge: El<App> = row().key("badge").size(48, 20).bg(k.c.layer01).child(text("HD"))
            if kind == .image {
                var preview = Preview(\App.zoom, natural: Vec2(600, 400), image: el().key("pic"))
                    .onClose { state, _ in state.open = false }
                if leading { preview = preview.leading(counter) }
                if trailing { preview = preview.trailing(badge) }
                if let fill { preview = preview.barFill(fill) }
                if animate { preview = preview.controlsTransition(transition) }
                return root.child(preview.build(app.zoom, kit: k, window: size, reducedMotion: true))
            }
            let content: El<App> = col().key("sheet").wFull().maxW(600).hFull().p(16).bg(k.c.bgBase)
                .child(text("Selectable preview body").key("body-text").selectable(true))
                .child(el().key("inner").size(90, 28).onPress { $0.actions.append("inner") })
            var frame = PreviewFrame(content)
                .closeLabel("Dismiss")
                .onClose { state, _ in state.open = false }
                .onKey { state, event, _ in
                    if event.key == .arrowRight { state.actions.append("next"); return true }
                    if event.key == .escape && !state.swallowed { state.swallowed = true; return true }
                    return false
                }
            if leading { frame = frame.leading(counter) }
            if trailing { frame = frame.trailing(badge) }
            if let fill { frame = frame.barFill(fill) }
            if animate { frame = frame.controlsTransition(transition) }
            if kind == .page {
                frame = frame.zoom("\(app.percentage)%",
                    onZoomOut: { state, _ in state.actions.append("out"); state.percentage -= 25 },
                    onFit: { state, _ in state.actions.append("fit"); state.percentage = 100 },
                    onZoomIn: { state, _ in state.actions.append("in"); state.percentage += 25 })
                    .icons(minus: k.glyph.dash, plus: KitIcons.plus)
                    .labels(zoomOut: "Smaller", fit: "Fit page", zoomIn: "Larger", close: "Exit")
            }
            return root.child(frame.build(k))
        }
        _ = rt.frame(at: 0)
        return rt
    }

    private func info(_ rt: Runtime<App>, _ key: String) throws -> ElementInfo {
        try #require(rt.elements().first { !$0.exiting && $0.key == key }, "Missing \(key)")
    }

    private func click(_ rt: Runtime<App>, point: Vec2, time: Double) {
        rt.pointerMove(to: point, at: time)
        rt.pointerDown(at: point, at: time)
        _ = rt.frame(at: time)
        rt.pointerUp(at: point, at: time + 0.01)
        _ = rt.frame(at: time + 0.01)
    }

    private func click(_ rt: Runtime<App>, _ key: String, _ time: Double) throws {
        let r = try info(rt, key).rect
        click(rt, point: Vec2(r[0] + r[2] * 0.5, r[1] + r[3] * 0.5), time: time)
    }

    @Test func balancedSlotsAndColor() throws {
        for kind: Kind in [.image, .page, .document] {
            for (leading, trailing) in [(true, false), (false, true), (true, true), (false, false)] {
                let fill: Color? = leading ? .white : nil
                let rt = make(kind, leading: leading, trailing: trailing, fill: fill)
                let info = try info(rt, ImageZoomKeys.controls)
                let b = info.rect
                #expect(abs(b[0] + b[2] * 0.5 - 500) < 0.5)
                #expect(info.fill == (fill ?? Kit.neutral(dark: true).c.layer01))
                if leading {
                    let r = try self.info(rt, "counter").rect
                    #expect(abs(b[0] - r[0] - r[2] - 8) < 0.5)
                    #expect(abs(r[1] + r[3] * 0.5 - b[1] - b[3] * 0.5) < 0.5)
                }
                if trailing {
                    let r = try self.info(rt, "badge").rect
                    #expect(abs(r[0] - b[0] - b[2] - 8) < 0.5)
                    #expect(abs(r[1] + r[3] * 0.5 - b[1] - b[3] * 0.5) < 0.5)
                }
            }
        }
    }

    @Test func sharedEntranceAnimation() throws {
        for kind: Kind in [.image, .page] {
            let rt = make(kind, animate: true)
            try click(rt, "open", 0.05)
            _ = rt.frame(at: 0.09)
            let bar = try info(rt, ImageZoomKeys.controls)
            let offset = bar.rect[1] - bar.target[1]
            #expect(offset > 0 && offset < 40)
            #expect(bar.opacity > 0 && bar.opacity < 1)
            for key in ["counter", "badge"] {
                let accessory = try info(rt, key)
                #expect(abs(accessory.rect[1] - accessory.target[1] - offset) < 0.5)
                #expect(abs(accessory.opacity - bar.opacity) < 0.02)
            }
        }
    }

    @Test func sizedContentAndDismissal() throws {
        let rt = make(.document)
        let doc = try info(rt, "sheet").rect
        #expect(doc == [200, 44, 600, 612])
        #expect(try info(rt, ImageZoomKeys.close).label == "Dismiss")
        #expect(!rt.elements().contains { $0.key == ImageZoomKeys.zoomLevel })
        try click(rt, "body-text", 0.1)
        try click(rt, "inner", 0.2)
        #expect(rt.state.open && rt.state.actions == ["inner"])
        click(rt, point: Vec2(770, 630), time: 0.3)
        #expect(rt.state.open && rt.focusedKey == ImageZoomKeys.preview)
        _ = rt.keyDown(KeyEvent(key: .arrowRight), at: 0.4)
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.5)
        _ = rt.frame(at: 0.51)
        #expect(rt.state.actions == ["inner", "next"])
        #expect(rt.state.open && rt.state.swallowed)
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.6)
        _ = rt.frame(at: 0.61)
        #expect(!rt.state.open)
        let fresh = make(.document)
        click(fresh, point: Vec2(180, 320), time: 0.1)
        #expect(!fresh.state.open)
    }

    @Test func zoomButtonsAndKeys() throws {
        let rt = make(.page)
        #expect(try info(rt, ImageZoomKeys.zoomOut).label == "Smaller")
        #expect(try info(rt, ImageZoomKeys.zoomLevel).label == "Fit page")
        #expect(try info(rt, ImageZoomKeys.zoomIn).label == "Larger")
        #expect(try info(rt, ImageZoomKeys.close).label == "Exit")
        #expect(rt.elements().contains { $0.text == "125%" })
        try click(rt, ImageZoomKeys.zoomIn, 0.1)
        #expect(rt.state.percentage == 150)
        try click(rt, ImageZoomKeys.zoomOut, 0.2)
        #expect(rt.state.percentage == 125)
        try click(rt, ImageZoomKeys.zoomLevel, 0.3)
        #expect(rt.state.percentage == 100)
        for (n, key) in ["+", "-", "0"].enumerated() {
            let time = Double(n) * 0.1 + 0.4
            _ = rt.keyDown(KeyEvent(key: .command(Character(key)), mods: RuneKitTestKey.primaryMods()), at: time)
            _ = rt.frame(at: time + 0.01)
        }
        #expect(rt.state.actions == ["in", "out", "fit", "in", "out", "fit"])
        try click(rt, ImageZoomKeys.close, 0.75)
        #expect(!rt.state.open)
    }

    @Test func controlsHaveNamesAndProtectBackdrop() throws {
        for kind: Kind in [.image, .page] {
            let rt = make(kind)
            let bar = try info(rt, ImageZoomKeys.controls)
            #expect(bar.role == .group)
            if kind == .page { #expect(try info(rt, ImageZoomKeys.backdrop).role == .group) }
            func nodes(_ object: [String: Any]) -> [[String: Any]] {
                [object] + ((object["children"] as? [[String: Any]]) ?? []).flatMap(nodes)
            }
            let raw = try JSONSerialization.jsonObject(with: Data(rt.accessibilityJSON().utf8))
            let tree = nodes(try #require(raw as? [String: Any]))
            let controls = try #require(tree.first { $0["key"] as? String == ImageZoomKeys.controls })
            #expect(controls["role"] as? String == "group")
            #expect(controls["actions"] == nil)
            let buttons = tree.filter { $0["role"] as? String == "button" && $0["key"] as? String != "inner" }
            #expect(buttons.count == 4)
            for button in buttons {
                let name = try #require(button["name"] as? String)
                #expect(!name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            let minus = try info(rt, ImageZoomKeys.zoomOut).rect
            let level = try info(rt, ImageZoomKeys.zoomLevel).rect
            click(rt, point: Vec2((minus[0] + minus[2] + level[0]) * 0.5, bar.rect[1] + bar.rect[3] * 0.5), time: 0.1)
            try click(rt, "counter", 0.2)
            try click(rt, "badge", 0.3)
            try click(rt, ImageZoomKeys.divider, 0.4)
            #expect(rt.state.open)
            let counter = try info(rt, "counter").rect
            click(rt, point: Vec2(counter[0] - 40, counter[1] + counter[3] * 0.5), time: 0.5)
            #expect(!rt.state.open)
        }
    }

    @Test func dynamicSizingAndContactWheel() throws {
        let scaled = make(.image, scale: 1.5)
        #expect(try info(scaled, ImageZoomKeys.body).rect[1] == 56)
        #expect(try info(scaled, ImageZoomKeys.divider).rect[3] == 24)
        #expect(try info(scaled, ImageZoomKeys.zoomLevel).rect[2] >= 102)
        var tx = Tx()
        var stage = StageZoom()
        stage.measure(size: Vec2(400, 300), natural: Vec2(1600, 1200), grows: false)
        #expect(!stage.handleWheel(WheelEvent(dy: 10), tx: &tx))
        #expect(stage.handleWheel(WheelEvent(dy: 10, touch: true), tx: &tx))
        #expect(tx.liveOnlyRequested)
        #expect(stage.zoom == 1 && stage.pan == .zero)
        var image = ImageZoom()
        image.reducedMotion = true
        _ = image.measure(window: Self.viewport, natural: Vec2(1600, 1200))
        _ = image.handleWheel(WheelEvent(dy: 100, mods: Mods(ctrl: true), x: 470, y: 306), tx: &tx)
        let scale = image.currentView.scale
        #expect(scale > 1)
        _ = image.handleWheel(WheelEvent(dx: 35, dy: 20, mods: Mods(ctrl: true, alt: true)), tx: &tx)
        #expect(image.currentView.scale == scale && image.currentView.x == 35)
    }
}
