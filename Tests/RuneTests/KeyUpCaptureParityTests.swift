import Testing
@testable import Rune
import RuneMotion

@Suite("Key release confinement and window capture")
struct KeyUpCaptureParityTests {
    private struct Event: Equatable {
        var target: String
        var key: Key
        var window: String?
        init(_ target: String, _ key: Key, _ window: String? = nil) {
            self.target = target
            self.key = key
            self.window = window
        }
    }

    private struct Model {
        var mountControl = false
        var firstModal = false
        var secondModal = false
        var modalHandles = false
        var rootHandles = true
        var consume = false
        var log: [Event] = []
    }

    private static func view(_ state: Model, _: inout Cx<Model>) -> El<Model> {
        var root: El<Model> = el().key("root").wFull().hFull()
        if state.rootHandles {
            root = root.onKeyUp { s, ev, tx in
                s.log.append(Event("root", ev.key, tx.windowKey))
                return true
            }
        }
        if state.mountControl {
            root = root.child(el().key("talk").size(40, 40).focusable(true)
                .onKeyUp { s, ev, tx in
                    s.log.append(Event("talk", ev.key, tx.windowKey))
                    return true
                })
        }
        if state.firstModal {
            var button: El<Model> = el().key("inside").size(20, 20).focusable(true)
            if state.modalHandles {
                button = button.onKeyUp { s, ev, tx in
                    s.log.append(Event("modal", ev.key, tx.windowKey))
                    return true
                }
            }
            root = root.child(el().key("first").absolute(x: 50, y: 50).size(40, 40)
                .modal(clickOutside: true) { _ in }.child(button))
        }
        if state.secondModal {
            root = root.child(el().key("second").absolute(x: 60, y: 60).size(30, 30)
                .modal(clickOutside: true) { _ in }
                .child(el().key("other").size(15, 15).focusable(true)))
        }
        return root
    }

    private func runtime(_ model: Model, focus: String? = nil) -> Runtime<Model> {
        let rt = Runtime<Model>(state: model, viewport: Vec2(120, 120), pixelScale: 1, view: Self.view)
        _ = rt.frame(at: 0)
        if let focus {
            rt.update { _, tx in tx.focus(focus) }
            _ = rt.frame(at: 0.001)
        }
        return rt
    }

    private func press(_ rt: Runtime<Model>, _ key: Key) {
        _ = rt.keyDown(KeyEvent(key: key), at: 0.01)
        _ = rt.frame(at: 0.01)
    }

    private func openModal(_ rt: Runtime<Model>) {
        rt.update { state, tx in
            state.firstModal = true
            tx.focus("inside")
        }
        _ = rt.frame(at: 0.01)
        #expect(rt.hasReleaseModal)
    }

    @Test func rootReceivesUnfocusedReleaseFromBeforeModal() {
        let rt = runtime(Model())
        press(rt, .f(9))
        openModal(rt)
        #expect(rt.keyUp(KeyEvent(key: .f(9)), at: 0.02))
        #expect(rt.state.log == [Event("root", .f(9))])
    }

    @Test func overlappingModalAndEarlierPressKeepSeparateScopes() {
        let rt = runtime(Model(mountControl: true), focus: "talk")
        press(rt, .f(9))
        openModal(rt)
        press(rt, .text("x"))
        #expect(!rt.keyUp(KeyEvent(key: .text("x")), at: 0.02))
        #expect(rt.state.log.isEmpty)
        #expect(rt.keyUp(KeyEvent(key: .f(9)), at: 0.03))
        #expect(rt.state.log == [Event("talk", .f(9))])
    }

    @Test func earlierControlReceivesReleaseBeforeCurrentHandler() {
        let rt = runtime(Model(mountControl: true, modalHandles: true), focus: "talk")
        press(rt, .f(9))
        openModal(rt)
        press(rt, .enter)
        #expect(rt.keyUp(KeyEvent(key: .f(9)), at: 0.02))
        #expect(rt.keyUp(KeyEvent(key: .enter), at: 0.03))
        #expect(rt.state.log == [Event("talk", .f(9)), Event("modal", .enter)])
    }

    @Test(arguments: [false, true])
    func nestedAndReplacedModals(_ replace: Bool) {
        let rt = runtime(Model(firstModal: true, modalHandles: true), focus: "inside")
        press(rt, .f(9))
        rt.update { s, tx in
            s.secondModal = true
            s.firstModal = !replace
            tx.focus("other")
        }
        _ = rt.frame(at: 0.02)
        #expect(rt.find("second") != nil)
        let handled = rt.keyUp(KeyEvent(key: .f(9)), at: 0.03)
        #expect(handled == !replace)
        let events = replace ? [] : [Event("modal", .f(9))]
        #expect(rt.state.log == events)
    }

    @Test(arguments: [false, true])
    func unmountedPressOwnerFallsBackOnlyToPermittedAncestors(_ root: Bool) {
        let rt = runtime(Model(mountControl: true, rootHandles: root), focus: "talk")
        press(rt, .f(9))
        rt.update { state, _ in state.mountControl = false }
        openModal(rt)
        #expect(rt.find("talk") == nil)
        let handled = rt.keyUp(KeyEvent(key: .f(9)), at: 0.03)
        #expect(handled == root)
        let expected = root ? [Event("root", .f(9))] : []
        #expect(rt.state.log == expected)
    }

    @Test(arguments: [false, true])
    func physicalIdentitySurvivesLogicalCaseUntilWindowLosesFocus(_ lost: Bool) {
        let rt = runtime(Model(mountControl: true), focus: "talk")
        _ = rt.physicalWithFallback(.key(key: .keyA, mods: .none, pressed: true, repeat: false),
                                    fallbackKey: KeyEvent(key: .text("a")), at: 0.01)
        if lost { _ = rt.physicalWithFallback(.focusLost, fallbackKey: nil, at: 0.01) }
        openModal(rt)
        _ = rt.physicalWithFallback(.key(key: .keyA, mods: .none, pressed: false, repeat: false),
                                    fallbackKey: KeyEvent(key: .text("A")), at: 0.02)
        let expected = lost ? [] : [Event("talk", .text("A"))]
        #expect(rt.state.log == expected)
    }

    @Test @MainActor func windowCaptureObservesAndInterceptsModalRelease() {
        let app = App(title: "Capture", size: Vec2(120, 120),
                      state: Model(modalHandles: true, rootHandles: false), view: Self.view)
            .onKeyUpCapture { s, ev, tx in
                s.log.append(Event("capture", ev.key, tx.windowKey))
                if s.consume { tx.liveOnly() }
                return s.consume
            }
        let rt = app.headlessRuntime()
        _ = rt.frame(at: 0)
        #expect(rt.wantsKeyUp)
        openModal(rt)
        #expect(rt.keyUp(KeyEvent(key: .f(9)), at: 0.02))
        _ = rt.frame(at: 0.02)
        #expect(rt.state.log == [Event("capture", .f(9), "main"), Event("modal", .f(9), "main")])
        rt.update { state, _ in
            state.log.removeAll()
            state.consume = true
        }
        _ = rt.frame(at: 0.03)
        let commits = rt.stats.commits
        #expect(rt.keyUp(KeyEvent(key: .f(10)), at: 0.04))
        _ = rt.frame(at: 0.04)
        #expect(rt.state.log == [Event("capture", .f(10), "main")])
        #expect(rt.stats.commits == commits)
    }

    @Test @MainActor func sharedWindowCaptureUsesItsOwnIdentity() throws {
        var app = App(title: "Main", size: Vec2(120, 120),
                      state: Model(firstModal: true, rootHandles: false), view: Self.view)
        app.sharedWindow(SharedWindowSpec<Model>("aux", title: "Aux", size: Vec2(120, 120), view: Self.view)
            .onKeyUpCapture { state, event, tx in
                state.log.append(Event("auxiliary", event.key, tx.windowKey))
                return true
            })
        let rt = app.headlessRuntime()
        let delivered = rt.withWindow("aux") { win in
            _ = win.frame(at: 0)
            #expect(win.wantsKeyUp)
            #expect(win.hasReleaseModal)
            return win.keyUp(KeyEvent(key: .f(9)), at: 0.01)
        }
        try #require(delivered == true)
        #expect(rt.state.log == [Event("auxiliary", .f(9), "aux")])
    }
}
