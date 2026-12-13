import Foundation
import Rune
import RuneKit
import Testing

@MainActor
@Suite("Adaptive sheet rendering and interactions")
struct SheetRuntimeTests {
    private struct App {
        var sheet = SheetState()
        var desktop = SheetDesktopPresentation.dialog
        var withTrigger = false
        var showClose: Bool?
        var reduced = false
        var closes = 0
        var detents: [SheetDetent] = []
        var popoverEscape = false
        var outside = true
        var grabber = true
    }

    private final class Driver {
        let rt: Runtime<App>
        var now = 0.0
        let grabber = sheetGrabberKey("details")
        let panel = sheetKey("details")

        init(_ detent: SheetDetent = .medium, wide: Bool = false, configure: (inout App) -> Void = { _ in }) {
            var app = App()
            app.sheet.openAt(detent)
            configure(&app)
            let viewport = wide ? Vec2(1024, 768) : Vec2(390, 844)
            rt = Runtime(state: app, viewport: viewport, pixelScale: 1, systemDark: true) { s, cx in
                var kit = Kit.neutral(dark: true)
                kit.popoverEscape = s.popoverEscape
                var layer: [El<App>] = []
                var sheet = Sheet("details", s.sheet).title("Share document")
                    .description("Choose who can view this file").desktopPresentation(s.desktop)
                    .child(text("Sheet body content").key("body-copy"))
                    .footer(row().child(Button<App>(key: "done-btn", "Done")
                        .onPress { app in app.sheet.close() }.build(kit)))
                    .bind(\App.sheet).onClose { $0.closes += 1 }
                    .onDetent { app, stop, _ in app.detents.append(stop) }
                    .reducedMotion(s.reduced).outsideDismiss(s.outside).grabber(s.grabber)
                if let show = s.showClose { sheet = sheet.closeButton(show) }
                let base: El<App>
                if s.withTrigger {
                    let trigger = Button<App>(key: "open-trigger", "Open")
                        .onPress { app in app.sheet.open() }.build(kit)
                    base = col().p(24).child(sheet.trigger(trigger).buildWithTrigger(kit, cx, &layer))
                } else {
                    sheet.build(kit: kit, cx: cx, layer: &layer)
                    base = col().p(24).child(text("Background"))
                }
                return root(base, layer)
            }
            if !wide { rt.setSafeArea(top: 59, bottom: 34) }
            rt.checkLiveOnly(false)
            settle()
        }

        func settle() {
            rt.frame(at: now)
            rt.settleAll()
            step()
        }
        func step(_ amount: Double = 1.0 / 60) {
            now += amount
            rt.frame(at: now)
        }
        func center(_ key: String) throws -> Vec2 {
            let rect = try #require(rt.presented(key)).rect
            return Vec2(rect[0] + rect[2] / 2, rect[1] + rect[3] / 2)
        }
        func click(_ point: Vec2) {
            rt.pointerDown(at: point, at: now)
            rt.pointerUp(at: point, at: now)
            settle()
        }
        func escape() {
            _ = rt.keyDown(.init(key: .escape), at: now)
            settle()
        }
        func move(_ point: Vec2, after dt: Double) {
            now += dt
            rt.touchMove(id: 1, at: point, time: now)
            rt.frame(at: now)
        }
        func end(_ point: Vec2, after dt: Double, cancel: Bool = false) {
            now += dt
            rt.touchUp(id: 1, at: point, time: now, cancelled: cancel)
            settle()
        }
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

    @Test func narrowViewportRespectsKeyboardAndSafeInsets() throws {
        let d = Driver(.large)
        let panel = try #require(try d.a11y(d.panel))
        #expect(panel["role"] as? String == "dialog")
        #expect(panel["name"] as? String == "Share document")
        #expect(panel["description"] as? String == "Choose who can view this file")
        #expect(try d.a11y(d.grabber)?["role"] as? String == "button")
        let open = try #require(d.rt.presented(d.panel)).rect
        #expect(abs(open[2] - 390) < 1 && abs(open[3] - 773) < 1.5)
        #expect(abs(open[1] + open[3] - 844) < 1.5)
        d.rt.setKeyboardInset(320)
        d.settle()
        let shifted = try #require(d.rt.presented(d.panel)).rect
        #expect(abs(shifted[3] - 453) < 1.5)
        #expect(shifted[1] >= 70 && abs(shifted[1] + shifted[3] - 524) < 1.5)
    }

    @Test func touchDragStaysLiveThroughSnapAndEmitsOneImpact() throws {
        let d = Driver()
        _ = d.rt.takeHaptics()
        let p = try d.center(d.grabber)
        let before = d.rt.commitCount
        d.rt.touchDown(id: 1, at: p, time: d.now)
        d.move(Vec2(p.x, p.y - 80), after: 0.2)
        d.move(Vec2(p.x, p.y - 220), after: 0.3)
        #expect(d.rt.state.sheet.isDragging)
        #expect(d.rt.commitCount == before)
        let rect = try #require(d.rt.presented(d.panel)).rect
        #expect(abs(rect[1] - 202) < 1)
        d.end(Vec2(p.x, p.y - 220), after: 0.4)
        #expect(d.rt.state.sheet.detent == .large)
        #expect(d.rt.state.detents == [.large])
        #expect(d.rt.takeHaptics() == [.impact(.light)])
        #expect(d.rt.state.closes == 0)
    }

    @Test func touchDismissAndCancellationUseSeparatePaths() throws {
        for cancelled in [false, true] {
            let d = Driver()
            let p = try d.center(d.grabber)
            d.rt.touchDown(id: 1, at: p, time: d.now)
            d.move(Vec2(p.x, p.y + 200), after: 0.3)
            d.end(Vec2(p.x, p.y + 200), after: 0.3, cancel: cancelled)
            #expect(d.rt.state.sheet.isOpen == cancelled)
            #expect(d.rt.state.closes == (cancelled ? 0 : 1))
            #expect(d.rt.state.detents.isEmpty)
            #expect(try (d.a11y(d.panel) != nil) == cancelled)
        }
    }

    @Test func grabberClickAndAccessibilityActionsResizeAndDismiss() throws {
        let d = Driver()
        _ = d.rt.takeHaptics()
        d.click(try d.center(d.grabber))
        #expect(d.rt.state.sheet.detent == .large)
        #expect(d.rt.takeHaptics() == [.selection])
        let actions = try #require(try d.a11y(d.grabber)?["customActions"] as? [[String: Any]])
        try #require(actions.count == 2)
        #expect(actions[0]["description"] as? String == "Collapse sheet")
        let id = try #require(actions[0]["id"] as? Int)
        #expect(d.rt.accessibilityCustomAction(d.grabber, actionID: Int32(id), at: d.now))
        d.settle()
        #expect(d.rt.state.sheet.detent == .medium)
        #expect(d.rt.accessibilityCustomAction(d.grabber, name: "expand", at: d.now))
        d.settle()
        #expect(d.rt.state.detents == [.large, .medium, .large])
        #expect(d.rt.accessibilityCustomAction(d.grabber, name: "dismiss", at: d.now))
        d.settle()
        #expect(!d.rt.state.sheet.isOpen && d.rt.state.closes == 1)
    }

    @Test func escapeAndOutsideDismissalRespectConfig() {
        let d = Driver { $0.sheet.config.dismissible = false }
        d.escape()
        d.click(Vec2(18, 44))
        #expect(d.rt.state.sheet.isOpen && d.rt.state.closes == 0)
        d.rt.update(at: d.now) { app, _ in
            app.sheet.config.dismissible = true
            app.outside = false
        }
        d.settle()
        d.click(Vec2(18, 44))
        #expect(d.rt.state.sheet.isOpen && d.rt.state.closes == 0)
        d.escape()
        #expect(!d.rt.state.sheet.isOpen && d.rt.state.closes == 1)
    }

    @Test func wideDefaultsToDialogAndExplicitPopoverFallsBackWhenTriggerMissing() throws {
        let d = Driver(wide: true) { $0.withTrigger = true }
        #expect(try d.a11y(d.panel) == nil)
        #expect(try d.a11y("details-dialog") != nil)
        d.escape()
        #expect(!d.rt.state.sheet.isOpen && d.rt.state.closes == 1)
        d.click(try d.center("open-trigger"))
        #expect(d.rt.state.sheet.isOpen)
        d.click(try d.center("close"))
        #expect(!d.rt.state.sheet.isOpen && d.rt.state.closes == 2)
        let popover = Sheet<App>("x", SheetState()).desktopPresentation(.popover)
        #expect(popover.resolvedPresentation(1024) == .dialog)
        #expect(popover.trigger(el()).resolvedPresentation(1024) == .popover)
        #expect(popover.trigger(el()).resolvedPresentation(320) == .sheet)
    }

    @Test func explicitDesktopPopoverAndSheetModes() throws {
        let pop = Driver(wide: true) { $0.withTrigger = true; $0.desktop = .popover }
        #expect(try pop.a11y(pop.panel) == nil)
        #expect(try pop.a11y("details-content") != nil)
        pop.escape()
        #expect(pop.rt.state.sheet.isOpen && pop.rt.state.closes == 0)
        pop.click(Vec2(900, 700))
        #expect(!pop.rt.state.sheet.isOpen && pop.rt.state.closes == 1)
        let escape = Driver(wide: true) { $0.withTrigger = true; $0.desktop = .popover; $0.popoverEscape = true }
        escape.escape()
        #expect(!escape.rt.state.sheet.isOpen && escape.rt.state.closes == 1)
        let sheet = Driver(wide: true) { $0.desktop = .sheet; $0.reduced = true; $0.showClose = true }
        #expect(try sheet.a11y(sheet.panel) != nil)
        sheet.click(try sheet.center("close"))
        #expect(!sheet.rt.state.sheet.isOpen && sheet.rt.state.closes == 1)
    }

    @Test func bodyPaddingKeepsDesktopHeaderFooterAndCustomValuesSeparate() throws {
        func build(_ width: Float, padding: Float, header: Bool, footer: Bool) -> Runtime<SheetState> {
            var state = SheetState()
            state.open()
            let rt = Runtime(state: state, viewport: Vec2(width, 780), pixelScale: 1) { sheet, cx in
                var layer: [El<SheetState>] = []
                var view = Sheet<SheetState>("pad", sheet).padding(padding)
                    .child(el().key("custom").wFull().h(40))
                if header { view = view.title("Title") }
                if footer { view = view.footer(text("Footer")) }
                view.build(Kit.neutral(dark: true), cx, &layer)
                return root(col(), layer)
            }
            rt.frame(at: 0)
            rt.settleAll()
            rt.frame(at: 1.0 / 60)
            return rt
        }
        let narrow = build(390, padding: 16, header: true, footer: false)
        let inset = try #require(narrow.elements().first { $0.key == "body" }).inset
        #expect(inset == [16, 4, 16, 16])
        for (padding, header, footer) in [
            (Float(16), true, false), (16, true, true), (16, false, false),
            (24, true, false), (24, false, false), (0, true, false), (0, false, false)
        ] {
            let rt = build(920, padding: padding, header: header, footer: footer)
            let panel = try #require(rt.presented("pad-dialog")).rect
            let body = try #require(rt.elements().first { $0.key == "body" })
            let content = try #require(rt.presented("custom")).rect
            #expect(body.inset == [padding, header ? 0 : padding, padding, padding])
            #expect(abs(content[0] - panel[0] - padding) < 0.5)
            #expect(abs(content[2] - panel[2] + 2 * padding) < 0.5)
            if header {
                let rect = try #require(rt.presented("header")).rect
                #expect(abs(content[1] - rect[1] - rect[3]) < 0.5)
            } else {
                #expect(rt.presented("header") == nil)
                #expect(abs(content[1] - panel[1] - padding) < 0.5)
                #expect(abs(panel[3] - 40 - 2 * padding) < 0.5)
            }
            let nextY = footer ? try #require(rt.presented("footer")).rect[1] : panel[1] + panel[3]
            #expect(abs(nextY - content[1] - content[3] - padding) < 0.5)
        }
    }
}
