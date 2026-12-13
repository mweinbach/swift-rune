// crates/rune/src/tooling/headless/shared_window_local_tests.rs
import Testing
@testable import Rune

@Suite("Local transactions in shared windows")
struct SharedWindowLocalScopeTests {
    private struct Model {
        var local = 0
        var shared = 0
        var changeLocal = false
        var localField = TextEdit("")
        var nestedField = TextEdit("")
        var sharedField = TextEdit("")
        var hovers = 0
        var poll = 0
        var mounts = 0
    }

    private final class Counts: @unchecked Sendable {
        var views = 0
        var wakes = 0
    }

    private func pair(_ view: @escaping (Model, inout Cx<Model>) -> El<Model>)
        -> (Runtime<Model>, Runtime<Model>, Counts) {
        let slot = SharedState<Model>()
        let counts = Counts()
        let a = Runtime(state: Model(), viewport: Vec2(320, 240), pixelScale: 1, view: view)
        let b = Runtime(state: Model(), viewport: Vec2(320, 240), pixelScale: 1) { model, _ in
            counts.views += 1
            return text("\(model.shared)").key("peer-\(model.shared)")
        }
        a.linkSharedState(slot, waker: Waker())
        b.linkSharedState(slot, waker: Waker { counts.wakes += 1 })
        _ = a.frame(at: 0)
        _ = b.frame(at: 0)
        return (a, b, counts)
    }

    private func tap(_ key: String, _ runtime: Runtime<Model>, at now: Double) throws {
        let point = try #require(runtime.find(key))
        runtime.pointerDown(at: point, at: now)
        runtime.pointerUp(at: point, at: now + 0.005)
        _ = runtime.frame(at: now + 0.01)
    }

    @Test func declinedKeyCannotSuppressAnOuterSharedHandler() {
        let (main, peer, counts) = pair { model, _ in
            let local = model.changeLocal
            return col().key("outer").size(200, 100)
                .onKey { state, event, tx in
                    guard event.key == .text("k") else { return false }
                    if local { state.local += 1; tx.localOnly() }
                    else { state.shared += 1 }
                    return true
                }
                .child(el().key("inner").focusable().size(100, 40).onKey { _, _, tx in
                    tx.localOnly()
                    return false
                })
        }
        main.update { _, tx in tx.focus("inner", ring: false); tx.localOnly() }
        _ = main.frame(at: 0.01)
        #expect(main.focusedKey == "inner")
        _ = main.keyDown(KeyEvent(key: .text("k")), at: 0.02)
        _ = main.frame(at: 0.03)
        #expect(main.state.shared == 1 && counts.wakes == 1)
        #expect(peer.isSharedStale)
        _ = peer.frame(at: 0.03)
        main.update { state, tx in state.changeLocal = true; tx.localOnly() }
        _ = main.frame(at: 0.04)
        _ = main.keyDown(KeyEvent(key: .text("k")), at: 0.05)
        _ = main.frame(at: 0.06)
        #expect(main.state.local == 1 && counts.wakes == 1)
        #expect(!peer.isSharedStale)
    }

    @Test func focusHoverAndBlurOnlyWakeForSharedCallbacks() throws {
        let (main, peer, counts) = pair { _, _ in
            col().size(320, 240).children([
                el().key("control").focusable().size(100, 30),
                el().key("hover").focusable().focusHighlight(Color(r: 0.2, g: 0.4, b: 0.8, a: 0.3)).size(100, 30),
                el().key("local").focusable().size(100, 30).onFocusChange { state, _, tx in
                    state.local += 1
                    tx.localOnly()
                },
                el().key("shared").focusable().size(100, 30).onFocusChange { state, _, _ in state.shared += 1 },
                el().key("empty").size(100, 60)
            ])
        }
        let views = counts.views
        try tap("control", main, at: 0.1)
        #expect(main.focusedKey == "control")
        #expect(counts.wakes == 0 && !peer.isSharedStale)
        main.pointerMove(to: try #require(main.find("hover")), at: 0.2)
        _ = main.frame(at: 0.21)
        main.pointerMove(to: try #require(main.find("empty")), at: 0.3)
        _ = main.frame(at: 0.31)
        #expect(counts.wakes == 0 && !peer.isSharedStale)
        try tap("empty", main, at: 0.4)
        #expect(main.focusedPath == nil && counts.wakes == 0)
        try tap("local", main, at: 0.5)
        #expect(main.state.local == 1 && counts.wakes == 0)
        _ = peer.frame(at: 0.51)
        #expect(counts.views == views)
        try tap("shared", main, at: 0.6)
        #expect(main.state.shared == 1 && counts.wakes == 1 && peer.isSharedStale)
    }

    @Test func localEditsHoverAndPressInheritUntilAnExplicitOverride() throws {
        let (main, peer, counts) = pair { _, _ in
            col().size(320, 240).children([
                textInput(key: "local", \Model.localField).size(200, 30).localOnly(),
                el().key("press").size(100, 30).onPress { $0.local += 1 }.localOnly(),
                el().key("hover").size(100, 30).onHover { $0.hovers += 1 }.localOnly(),
                col().key("panel").localOnly().size(200, 70).children([
                    textInput(key: "nested", \Model.nestedField).size(200, 30),
                    el().key("override").size(100, 30).onPress { $0.shared += 1 }.localOnly(false)
                ]),
                textInput(key: "shared", \Model.sharedField).size(200, 30)
            ])
        }
        let views = counts.views
        try tap("local", main, at: 0.1)
        _ = main.keyDown(KeyEvent(key: .text("a")), at: 0.12)
        _ = main.frame(at: 0.13)
        _ = main.keyDown(KeyEvent(key: .text("b")), at: 0.14)
        _ = main.frame(at: 0.15)
        #expect(main.state.localField.text == "ab" && counts.wakes == 0)
        try tap("press", main, at: 0.2)
        main.pointerMove(to: try #require(main.find("hover")), at: 0.3)
        _ = main.frame(at: 0.31)
        #expect(main.state.local == 1 && main.state.hovers == 1 && counts.wakes == 0)
        try tap("nested", main, at: 0.4)
        _ = main.keyDown(KeyEvent(key: .text("z")), at: 0.42)
        _ = main.frame(at: 0.43)
        #expect(main.state.nestedField.text == "z" && counts.wakes == 0 && !peer.isSharedStale)
        _ = peer.frame(at: 0.44)
        #expect(counts.views == views)
        try tap("override", main, at: 0.5)
        #expect(main.state.shared == 1 && counts.wakes == 1 && peer.isSharedStale)
        _ = peer.frame(at: 0.52)
        try tap("shared", main, at: 0.6)
        _ = main.keyDown(KeyEvent(key: .text("!")), at: 0.62)
        _ = main.frame(at: 0.63)
        #expect(main.state.sharedField.text == "!" && counts.wakes >= 2 && peer.isSharedStale)
    }

    @Test func mountAndPollEachDeclareTheirLocality() {
        let (main, peer, counts) = pair { model, _ in
            var root: El<Model> = col().size(200, 120).child(el().key("ticks-\(model.local)-\(model.shared)").size(80, 20))
            if model.changeLocal {
                root = root.child(el().key("mounted").size(50, 20).onMount { state, tx in
                    state.mounts += 1
                    tx.localOnly()
                })
            }
            return root
        }
        main.poll = { state, _, tx in
            switch state.poll {
            case 1: state.poll = 0; state.local += 1; tx.localOnly(); return true
            case 2: state.poll = 0; state.shared += 1; return true
            default: return false
            }
        }
        main.update { state, tx in state.changeLocal = true; tx.localOnly() }
        #expect(counts.wakes == 0 && !peer.isSharedStale)
        _ = main.frame(at: 0.1)
        #expect(main.state.mounts == 1 && counts.wakes == 0 && !peer.isSharedStale)
        main.update { state, tx in state.poll = 1; tx.localOnly() }
        _ = main.frame(at: 0.2)
        #expect(main.find("ticks-1-0") != nil && counts.wakes == 0 && !peer.isSharedStale)
        main.update { state, tx in state.poll = 2; tx.localOnly() }
        _ = main.frame(at: 0.3)
        #expect(main.find("ticks-1-1") != nil && counts.wakes == 1 && peer.isSharedStale)
    }

    @Test(arguments: [false, true])
    func picksAreIndependentOfTheEnclosingUpdate(_ recovery: Bool) {
        let (main, peer, counts) = pair { _, _ in el().key("target").size(100, 30) }
        main.recoverPanics(recovery)
        main.update { _, tx in
            tx.localOnly()
            tx.elementAt(10, 10) { (state: inout Model, _, tx) in state.local += 1; tx.localOnly() }
        }
        #expect(main.state.local == 1 && counts.wakes == 0 && !peer.isSharedStale)
        main.update { _, tx in
            tx.localOnly()
            tx.elementAt(10, 10) { (state: inout Model, _, _) in state.shared += 1 }
        }
        #expect(main.state.shared == 1 && counts.wakes == 1 && peer.isSharedStale)
        _ = peer.frame(at: 0.1)
        main.update { state, tx in
            state.shared += 1
            tx.elementAt(10, 10) { (state: inout Model, _, tx) in state.local += 1; tx.localOnly() }
        }
        #expect(main.state.local == 2 && main.state.shared == 2)
        #expect(counts.wakes == 2 && peer.isSharedStale)
    }

    @Test func failedPickRestoresTheEnclosingTransactionAndStopsTheBatch() {
        let (main, peer, counts) = pair { _, _ in el().key("target").size(100, 30) }
        main.recoverPanics(true)
        main.update { _, tx in
            tx.localOnly()
            tx.setTitle("outer-title")
            tx.elementAt(10, 10) { (_: inout Model, _, tx) in
                tx.localOnly()
                tx.setTitle("panicked-title")
                tx.reportPanic("pick callback boom")
            }
            tx.elementAt(10, 10) { (state: inout Model, _, tx) in
                state.local += 1
                tx.localOnly()
            }
        }
        #expect(main.isPanicked && main.windowTitle == "outer-title")
        #expect(main.state.local == 0)
        #expect(counts.wakes >= 1 && peer.isSharedStale)
    }
}
