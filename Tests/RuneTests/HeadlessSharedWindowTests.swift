// crates/rune/src/runtime/shared_state/headless_{tests,focus_tests,handle_tests}.rs
import Foundation
#if canImport(Dispatch)
import Dispatch
#endif
import Testing
@testable import Rune

@Suite("Shared windows without a native event loop")
struct HeadlessSharedWindowTests {
    private struct Model {
        var count = 0
        var events: [String] = []
        var deferClose = false
        var explicitClose = false
    }

    private static func view(_ state: Model, _ cx: inout Cx<Model>) -> El<Model> {
        text("\(state.count)").key("\(cx.windowKey ?? "unknown")-\(state.count)")
    }
    private static func recordFocus(_ s: inout Model, _ focused: Bool, _ tx: inout Tx) {
        s.events.append("\(tx.windowKey ?? "?") \(focused ? "focused" : "blurred")")
    }
    private func app() -> App<Model> {
        App(title: "Main", size: Vec2(200, 120), state: Model(), view: Self.view)
            .srgbBlend(false).onFocus(Self.recordFocus)
    }
    private func peer(_ name: String) -> SharedWindowSpec<Model> {
        SharedWindowSpec(name, title: "Window \(name)", size: Vec2(140, 100), view: Self.view)
            .onFocus(Self.recordFocus)
            .onCloseRequest { s, tx in
                s.events.append("request")
                if s.explicitClose { tx.closeWindow() }
                return s.deferClose ? .defer : .close
            }
            .onClose { s, tx in s.events.append("closed \(tx.windowKey ?? "?")") }
    }

    @Test func byteDistinctKeysRouteSeparateHandlesFocusAndCloseRequests() throws {
        var base = app()
        let primary = "caf\u{e9}"
        let peerName = "cafe\u{301}"
        let first = base.sharedWindow(peer(primary))
        let second = base.sharedWindow(peer(peerName))
        let rt = base.headlessRuntime()
        _ = rt.frame(at: 0)
        #expect(rt.sharedWindowKeys().map { Array($0.utf8) } == [Array(primary.utf8), Array(peerName.utf8)])
        let a = try #require(rt.withWindow(primary) { $0.runtimeId })
        let b = try #require(rt.withWindow(peerName) { $0.runtimeId })
        #expect(a != b)
        rt.update { _, tx in tx.focusWindow(peerName) }
        #expect(rt.focusedWindowKey().map { Array($0.utf8) } == Array(peerName.utf8))
        first.hide()
        _ = rt.frame(at: 0.016)
        #expect(rt.withWindow(primary) { $0.runtimeId } == nil)
        #expect(rt.withWindow(peerName) { $0.runtimeId } == b)
        #expect(rt.requestCloseWindow(peerName))
        #expect(second.isClosed)
        #expect(!first.isClosed)
    }

    @Test func startupKeysPhysicalViewportAndIndependentFrames() throws {
        var base = app()
        var options = WindowOptions.default
        options.physicalSize = (300, 160)
        options.position = (20, 60)
        let first = base.sharedWindow(peer("inspect").options(options))
        base.sharedWindow(peer("main"))
        base.sharedWindow(peer(""))
        base.sharedWindow(peer("inspect"))
        let rt = base.headlessRuntime(env: Env(scale: 2))
        #expect(first.isVisible)
        #expect(rt.windowKey == "main")
        #expect(rt.sharedWindowKeys() == ["inspect"])
        _ = rt.frame(at: 0)
        #expect(rt.find("main-0") != nil)
        let inspected = rt.withWindow("inspect") { win in
            #expect(win.windowKey == "inspect")
            #expect(!win.srgbBlend && win.viewport == Vec2(150, 80))
            #expect(win.screenPixels(at: .zero)?.0 == 20 && win.screenPixels(at: .zero)?.1 == 60)
            #expect(win.requestClose() == .defer)
            #expect(win.requestQuit() == .defer)
            _ = win.frame(at: 3)
            #expect(win.find("inspect-0") != nil)
            win.update { state, _ in state.count = 5 }
            return true
        }
        try #require(inspected == true)
        #expect(rt.currentTime == 0 && rt.state.count == 5)
        _ = rt.frame(at: 0.02)
        #expect(rt.find("main-5") != nil)
        rt.update { s, _ in s.count = 9 }
        #expect(rt.withWindow("inspect") { $0.state.count } == 9)
        #expect(rt.withWindow("missing") { _ in false } == nil)
        first.setPosition((31, 17))
        first.resizeInstant((220, 90))
        #expect(rt.withWindow("inspect") { $0.viewport } == Vec2(220, 90))
        #expect(rt.withWindow("inspect") { $0.screenPixels(at: .zero)?.0 ?? -1 } == 31)
    }

    @Test func openingBeforeSetupDuringAnUpdateAndFromWorker() throws {
        let base = app(), handle = base.handle()
        handle.openSharedWindow(peer("early"))
        handle.update { state, _ in state.count = 1 }
        let rt = base.headlessRuntime()
        #expect(rt.sharedWindowKeys() == ["early"])
        #expect(rt.state.count == 0)
        _ = rt.withWindow("early") { win in _ = win.frame(at: 0) }
        #expect(rt.state.count == 0)
        _ = rt.frame(at: 0)
        #expect(rt.state.count == 1)
        rt.update { _, tx in tx.openSharedWindow(peer("from-tx")) }
        #expect(rt.sharedWindowKeys() == ["early", "from-tx"])
        _ = rt.withWindow("early") { win in
            win.update { _, tx in tx.openSharedWindow(peer("from-peer")) }
        }
        #expect(rt.sharedWindowKeys() == ["early", "from-tx", "from-peer"])
        #if canImport(Dispatch) && !os(WASI)
        let specs = (0..<8).map { peer("worker-\($0)") }
        DispatchQueue.concurrentPerform(iterations: 8) { i in
            handle.openSharedWindow(specs[i])
            handle.update { state, _ in state.count += 1 }
        }
        #expect(rt.headlessHandleWoken)
        _ = rt.frame(at: 0.02)
        #expect(rt.sharedWindowKeys().count == 11)
        #expect(rt.state.count == 9)
        #endif
    }

    @Test func lateHandleAndTransactionUseTheSameModel() {
        let base = app()
        let rt = base.headlessRuntime()
        rt.update { _, tx in tx.openSharedWindow(peer("first")) }
        base.handle().openSharedWindow(peer("second"))
        _ = rt.frame(at: 0)
        #expect(rt.sharedWindowKeys() == ["first", "second"])
        _ = rt.withWindow("second") { win in win.update { s, _ in s.count += 1 } }
        #expect(rt.withWindow("first") { $0.state.count } == 1)
        #expect(rt.state.count == 1)
    }

    @Test func focusOrderingHiddenTargetsAndCloseForwarding() {
        var base = app()
        let first = base.sharedWindow(peer("a"))
        base.sharedWindow(peer("b"))
        let rt = base.headlessRuntime()
        #expect(rt.focusedWindowKey() == nil)
        _ = rt.frame(at: 0)
        rt.dispatchFocus(true)
        #expect(rt.focusedWindowKey() == "main")
        rt.update { _, tx in
            tx.focusWindow("b")
            tx.focusWindow("a")
        }
        #expect(rt.focusedWindowKey() == "a")
        #expect(!rt.windowFocused)
        _ = rt.withWindow("a") { win in win.update { _, tx in tx.focusWindow("b") } }
        #expect(rt.focusedWindowKey() == "b")
        #expect(rt.state.events == ["main focused", "main blurred", "a focused", "a blurred", "b focused"])
        first.hide()
        _ = rt.frame(at: 0.016)
        for target in ["missing", "", "a"] { rt.update { _, tx in tx.focusWindow(target) } }
        #expect(rt.focusedWindowKey() == "b")
        _ = rt.withWindow("b") { win in
            win.update { _, tx in tx.focusWindow("main"); tx.closeWindow() }
        }
        #expect(rt.focusedWindowKey() == "main")
        #expect(rt.sharedWindowKeys().isEmpty)
        first.show()
        first.focus()
        _ = rt.frame(at: 0.032)
        #expect(rt.focusedWindowKey() == "a")
    }

    @Test func deferredCloseKeepRunningAndReopen() {
        var base = app()
        let handle = base.sharedWindow(peer("keep").keepRunning())
        base.sharedWindow(peer("temporary"))
        let rt = base.headlessRuntime()
        rt.state.deferClose = true
        #expect(!rt.requestCloseWindow("keep"))
        #expect(rt.sharedWindowKeys() == ["keep", "temporary"])
        rt.state.explicitClose = true
        #expect(rt.requestCloseWindow("keep"))
        #expect(!rt.requestCloseWindow("keep"))
        #expect(!handle.isVisible)
        handle.open()
        _ = rt.frame(at: 0)
        #expect(rt.sharedWindowKeys() == ["keep", "temporary"])
        _ = rt.withWindow("temporary") { w in w.update { _, tx in tx.closeWindow() } }
        #expect(rt.state.events == ["request", "request", "closed keep", "closed temporary"])
        rt.update { _, tx in tx.openSharedWindow(peer("temporary")) }
        #expect(rt.sharedWindowKeys() == ["keep", "temporary"])
        _ = rt.requestQuit(.user)
        #expect(rt.sharedWindowKeys().isEmpty)
        #expect(rt.state.events.suffix(2) == ["closed keep", "closed temporary"])
    }

    @Test func localAndNoOpTransactionsSkipPeerRebuilds() throws {
        var base = app()
        base.sharedWindow(peer("p"))
        let handle = base.handle()
        let rt = base.headlessRuntime()
        _ = rt.frame(at: 0)
        func peerCommitCount() throws -> UInt64 {
            try #require(rt.withWindow("p") { win in
                _ = win.frame(at: win.currentTime + 0.01)
                return UInt64(win.commitCount)
            })
        }
        let before = try peerCommitCount()
        handle.updateIf { state, _ in state.count += 1; return false }
        _ = rt.frame(at: 0.01)
        #expect(try peerCommitCount() == before)
        handle.update { state, tx in state.count += 1; tx.localOnly() }
        _ = rt.frame(at: 0.02)
        #expect(try peerCommitCount() == before)
        handle.update { state, _ in state.count += 1 }
        _ = rt.frame(at: 0.03)
        #expect(try peerCommitCount() == before + 1)
        #expect(rt.withWindow("p") { $0.state.count } == 3)
    }
}
