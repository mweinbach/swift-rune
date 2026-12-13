// crates/rune/src/tooling/virtual_desktop/tests.rs
import Testing
@testable import Rune

@Suite("Virtual desktop member input and live limits", .serialized)
struct VirtualDesktopMemberTests {
    @Test func zoomedInputAndPhysicalFocusLossOnHide() throws {
        struct Model {
            var wheel: [Float] = []
            var focusLosses = 0
        }
        let app = App<Model>(title: "Zoom", size: Vec2(200, 100), state: Model()) { _, cx in
            cx.zoom(2)
            return el().key("root").size(200, 100).focusable(true)
                .child(el().key("button").absolute(x: 20, y: 10).size(40, 20).hit()
                    .onWheel { model, event, _ in model.wheel.append(event.dy); return true })
                .onPhysicalInput { model, event, _ in
                    if case .focusLost = event { model.focusLosses += 1 }
                    return true
                }
        }.keepRunning()
        let desktop = VirtualDesktop.single(scale: 1)
        let window = DesktopWindow(app: app, scale: 1)
        window.start(desktop: desktop)
        window.advance(dt: 0)
        window.runtime.update { _, tx in tx.focus("root", ring: false) }
        window.advance(dt: 0)
        let center = try #require(window.find(key: "button"))
        #expect(center.0 == 80 && center.1 == 40)
        window.input(.move, at: (80, 40))
        #expect(window.runtime.pointerPosition == Vec2(40, 20))
        let reported = try #require(window.pointer())
        #expect(reported.0 == 80 && reported.1 == 40)
        window.input(.wheel(dx: 0, dy: -40), at: (80, 40))
        window.advance(dt: 0)
        #expect(window.runtime.state.wheel == [-20])
        window.setFocused(true)
        window.advance(dt: 0)
        window.runtime.update { _, tx in tx.closeWindow() }
        _ = window.drain(desktop: desktop, t: 0)
        window.advance(dt: 0)
        #expect(!window.visible)
        #expect(window.runtime.state.focusLosses == 1)
    }

    @Test func liveLimitsApplyBeforeTheResizeAndSurviveReopen() {
        let app = App<Void>(title: "device", size: Vec2(420, 560), minSize: Vec2(420, 560), state: ()) { _, _ in
            el().size(100, 100)
        }.keepRunning().windowOptions(WindowOptions(position: (100, 100)))
        let desktop = VirtualDesktop.single(scale: 1)
        let handle = WindowHandle(key: "device")
        let window = DesktopWindow(app: app, scale: 1)
        window.hostHandle = handle
        window.start(desktop: desktop)
        window.advance(dt: 0)
        func check(_ width: Float, _ height: Float) {
            window.advance(dt: 1.0 / 60)
            window.advance(dt: 1.0 / 60)
            #expect(Array(window.frame.suffix(2)) == [width, height])
        }
        check(420, 560)
        window.runtime.update { _, tx in tx.resizeWindowInstant((200, 240)) }
        check(420, 560)
        window.runtime.update { _, tx in
            tx.setWindowSizeLimits(min: (200, 240), max: nil)
            tx.resizeWindowInstant((200, 240))
        }
        check(200, 240)
        window.runtime.update { _, tx in
            tx.setWindowSizeLimits(min: (300, 320), max: (500, 600))
            tx.resizeWindowInstant((800, 900))
        }
        check(500, 600)
        window.runtime.update { _, tx in
            tx.setWindowSizeLimits(min: nil, max: nil)
            tx.resizeWindowInstant((120, 140))
        }
        check(120, 140)
        handle.setSizeLimits(min: (260, 280), max: (400, 420))
        handle.resizeInstant((100, 100))
        _ = window.drain(desktop: desktop, t: 0.1)
        check(260, 280)
        handle.close()
        _ = window.drain(desktop: desktop, t: 0.2)
        #expect(!window.visible)
        handle.open()
        handle.resizeInstant((100, 100))
        _ = window.drain(desktop: desktop, t: 0.3)
        check(260, 280)
        #expect(window.visible)
    }

    @Test func keycapLayerRoutesKeysChordsPhysicalPressAndClick() throws {
        let overlay = HeadlessInputOverlay()
        let args = try ToolingArgs.parseChecked(["--keys", "bottom-left", "--pointer", "--scale", "1"])
        func feed(_ time: Double, _ action: ScriptStep.Action) {
            overlay.note(ScriptStep(t: time, position: .xy(120, 80), action: action),
                         point: Vec2(120, 80), time: time)
        }
        feed(0, .keyDown(KeyEvent(key: .enter)))
        feed(0.1, .shortcut(try #require(Chord(parsing: "cmd+s"))))
        feed(0.2, .physical(.key(key: .keyK, mods: Mods(cmd: true), pressed: true, repeat: false)))
        feed(0.22, .physical(.key(key: .keyK, mods: Mods(cmd: true), pressed: false, repeat: false)))
        feed(0.25, .down(.primary, .none))
        overlay.advance(viewport: Vec2(400, 300), args: args, at: 0.26, dark: true, srgbBlend: true)
        for key in ["cap-0", "cap-1", "cap-2", "ripple-0"] {
            #expect(overlay.presented(key) != nil)
        }
        #expect(overlay.presented("cap-3") == nil)
        let image = try #require(try overlay.texture())
        #expect(image.pixel(x: 120, y: 80).w > 0)
    }
}
