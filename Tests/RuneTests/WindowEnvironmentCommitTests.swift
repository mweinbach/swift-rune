import Testing
@testable import Rune

@MainActor
@Suite("Host state carried through window and memo passes")
struct WindowEnvironmentCommitTests {
    struct Sample: Equatable {
        var fullscreen: Bool
        var maximized: Bool
        var top: Float
        var keyboard: Float
        var backdrop: WindowBackdrop
        var blur: Bool
        var renderer: RendererKind
        var wm: WindowManagerState
        var touch: Bool
        var increased: Bool

        init(_ cx: Cx<Int>) {
            fullscreen = cx.isFullScreen()
            maximized = cx.isMaximized()
            top = cx.fullScreenTopInset()
            keyboard = cx.keyboardInset()
            backdrop = cx.windowBackdrop()
            blur = cx.windowBackdropSupported(.blur)
            renderer = cx.rendererKind()
            wm = WindowManagerState(decorationMode: cx.decorationMode(), tiledEdges: cx.tiledEdges(),
                                    actions: cx.windowActions())
            touch = cx.touchControls()
            increased = cx.systemIncreasedContrast()
        }
    }

    @Test func windowFactsReachFreshAndMemoizedViews() throws {
        let cache = MemoCache()
        var built: [Sample] = []
        var observed: [Sample] = []
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(260, 190)) { _, cx in
            observed.append(Sample(cx))
            let sample = Sample(cx)
            return memo("chrome", deps: "stable", cache: cache) {
                built.append(sample)
                return el().key("result")
            }
        }
        _ = runtime.frame(at: 0)
        #expect(built.count == 1)
        runtime.setFullScreen(true)
        runtime.setMaximized(true)
        runtime.setFullScreenTopInset(21)
        runtime.setWindowBackdrop(.blur)
        runtime.setWindowBackdropSupported(.blur, true)
        runtime.setRendererKind(.cpu)
        let wm = WindowManagerState(decorationMode: .server, tiledEdges: TiledEdges(top: true),
                                    actions: WindowActions(maximize: false, fullscreen: true))
        #expect(runtime.syncWindowManagerState(wm))
        #expect(runtime.syncPrimaryPointer(.touch))
        _ = runtime.frame(at: 0.1)
        let sample = try #require(built.last)
        #expect(built.count == 2)
        #expect(sample == observed.last)
        #expect(sample.fullscreen && sample.maximized && sample.top == 21)
        #expect(sample.blur && sample.backdrop == .blur && sample.renderer == .cpu)
        #expect(sample.wm == wm && sample.touch)
        #expect(!runtime.syncWindowManagerState(wm))
        #expect(!runtime.syncPrimaryPointer(.touch))
        runtime.setSystemIncreasedContrast(true)
        _ = runtime.frame(at: 0.2)
        #expect(built.count == 3 && built.last?.increased == true)
        runtime.setKeyboardInset(84)
        _ = runtime.frame(at: 0.3)
        #expect(built.count == 4 && built.last?.keyboard == 84)
        runtime.setKeyboardInset(.nan)
        _ = runtime.frame(at: 0.4)
        #expect(built.count == 5 && built.last?.keyboard == 0)
        runtime.setKeyboardInset(-1)
        runtime.setWindowBackdropSupported(.blur, true)
        _ = runtime.frame(at: 0.5)
        #expect(built.count == 5)
        runtime.setWindowBackdropSupported(.blur, false)
        _ = runtime.frame(at: 0.6)
        #expect(built.count == 6 && built.last?.blur == false)
    }

    @Test func passiveHostFactsDoNotWakeUnreadViews() {
        var calls = 0
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(200, 140)) { _, _ in
            calls += 1
            return el().size(10, 10)
        }
        _ = runtime.frame(at: 0)
        let first = calls
        #expect(!runtime.syncPrimaryPointer(.touch))
        #expect(!runtime.syncWindowManagerState(.init(decorationMode: .client)))
        _ = runtime.frame(at: 0.1)
        #expect(calls == first)
        #expect(runtime.touchControls())
        #expect(runtime.windowManagerState().decorationMode == .client)
        #expect(runtime.setTouchControls(false))
        _ = runtime.frame(at: 0.2)
        #expect(calls > first)
    }

    @Test(arguments: [false, true])
    func caretMovesIntoUnobstructedBand(nested: Bool) throws {
        struct Model { var edit = TextEdit("typing") }
        let runtime = Runtime(state: Model(), viewport: Vec2(240, 200)) { _, _ in
            let field = textInput(key: "field", \Model.edit).font(TextStyle(size: 14).lh(20))
                .w(180).h(24).shrink(0).focused(true)
            let inner: El<Model> = col().key("inner").wFull().h(74).shrink(0).scrollY()
                .child(el().w(20).h(32).shrink(0)).child(field)
            return col().key("viewport").wFull().hFull().scrollY()
                .child(el().w(20).h(nested ? 112 : 144).shrink(0))
                .child(nested ? inner : field)
                .child(el().w(20).h(260).shrink(0))
        }
        _ = runtime.frame(at: 0)
        let before = try #require(runtime.element(byKey: "field")?.caret)
        #expect(before[1] > 120 && runtime.scrollOffset(forKey: "viewport").y == 0)
        runtime.setKeyboardInset(100)
        _ = runtime.frame(at: 0.1)
        let after = try #require(runtime.element(byKey: "field")?.caret)
        #expect(runtime.scrollOffset(forKey: "viewport").y > 50)
        #expect(after[1] >= 0 && after[1] + after[3] <= 101)
        runtime.setVisualViewportY(10...72)
        _ = runtime.frame(at: 0.2)
        let panned = try #require(runtime.element(byKey: "field")?.caret)
        #expect(panned[1] >= 10 && panned[1] + panned[3] <= 73)
    }
}
