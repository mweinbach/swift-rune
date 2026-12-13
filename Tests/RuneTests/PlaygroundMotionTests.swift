import Testing
@testable import Rune

@Suite("Playground speed, pause and single-frame controls")
struct PlaygroundMotionTests {
    private let dt = 1.0 / 60.0

    private struct State {
        var typed = ""
    }

    private struct Fader {
        var dim = false
    }

    private func makeRuntime() -> Runtime<State> {
        let fader = Story(path: "Motion/Fader", { Fader() }) { state, _ in
            col().wFull().hFull()
                .child(el().key("dot").size(40, 40).bg(.white).opacity(state.dim ? 0 : 1))
                .child(el().key("dim").label("Dim").size(40, 20).onPress { state in state.dim.toggle() })
        }
        let side = Story(path: "Motion/Side", { Fader() }) { _, _ in text("Plain") }
            .side { _, cx in
                cx.timeScale(0.5)
                return text("Half").key("side-half")
            }
        let host = PlaygroundHost<State>().enabled(true)
            .sizes([("Tall", Vec2(480, 720))])
            .story(fader)
            .story(side)
        let app = App<State>("Keys", size: Vec2(900, 640), init: { State() }, view: { _, _ in text("Scene") })
            .scene("Main") { _, _ in }
            .onKey { state, event, _ in
                guard case .text(let text) = event.key else { return false }
                state.typed += text
                return true
            }
            .playground(host)
        return app.headlessRuntime(size: Vec2(900, 640), env: Env(systemDark: false, scale: 1))
    }

    private func send(_ request: PlaygroundRequest, to rt: Runtime<State>) {
        rt.playgroundLive?.enqueue(request)
        rt.applyPlaygroundIfNeeded(at: rt.currentTime)
        _ = rt.frame(at: rt.currentTime)
    }

    private func tap(_ key: String, in rt: Runtime<State>) throws {
        let rect = try #require(rt.element(byKey: key)).rect
        let point = Vec2(rect[0] + rect[2] / 2, rect[1] + rect[3] / 2)
        rt.pointerMove(to: point, at: rt.currentTime)
        rt.pointerDown(at: point, at: rt.currentTime)
        rt.pointerUp(at: point, at: rt.currentTime)
        _ = rt.frame(at: rt.currentTime + dt)
    }

    private func press(_ key: Key, mods: Mods = .none, in rt: Runtime<State>) {
        _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: rt.currentTime)
        _ = rt.frame(at: rt.currentTime + dt)
    }

    @Test func everyPresetScalesWithoutCompoundingOnCommit() throws {
        let rt = makeRuntime()
        try rt.openPlayground(at: "Fader")
        #expect(rt.timeScale == 1)
        #expect(rt.element(byKey: "playground-time-scale-label")?.text == "1×")
        #expect(rt.element(byKey: "playground-time-pause")?.label == "Pause animations")
        #expect(rt.element(byKey: "playground-time-step") == nil)
        let presets: [(Int, String, Float)] = [(1, "½×", 0.5), (2, "¼×", 0.25), (3, "⅒×", 0.1), (0, "1×", 1)]
        for (index, label, scale) in presets {
            send(.timeScale(index), to: rt)
            #expect(rt.timeScale == scale)
            #expect(rt.element(byKey: "playground-time-scale-label")?.text == label)
            try tap("dim", in: rt)
            #expect(rt.timeScale == scale)
            let t = rt.t
            for _ in 0..<4 { _ = rt.frame(at: rt.currentTime + dt) }
            #expect(abs(rt.t - t - 4 * dt * Double(scale)) < 1e-9)
        }
        send(.timeScale(2), to: rt)
        send(.timeScale(99), to: rt)
        #expect(rt.timeScale == 0.25)
        #expect(rt.element(byKey: "playground-time-scale-label")?.text == "¼×")
    }

    @Test func pauseFreezesOpacityAndSteppingAdvancesTheSelectedTime() throws {
        let rt = makeRuntime()
        try rt.openPlayground(at: "Fader")
        _ = rt.frame(at: dt)
        try tap("dim", in: rt)
        _ = rt.frame(at: rt.currentTime + dt)
        let mid = try #require(rt.playgroundElement("dot")).opacity
        #expect(0 < mid && mid < 1)
        try tap("playground-time-pause", in: rt)
        #expect(rt.timeScale == 0 && !rt.isAnimating)
        #expect(rt.element(byKey: "playground-time-pause")?.label == "Resume animations")
        let stepButton = try #require(rt.element(byKey: "playground-time-step")).rect
        let resumeButton = try #require(rt.element(byKey: "playground-time-pause")).rect
        #expect(resumeButton[0] + resumeButton[2] <= stepButton[0])
        let frozen = rt.t
        let opacity = try #require(rt.playgroundElement("dot")).opacity
        for _ in 0..<10 {
            _ = rt.frame(at: rt.currentTime + dt)
            #expect(!rt.isAnimating)
        }
        #expect(rt.t == frozen)
        #expect(rt.playgroundElement("dot")?.opacity == opacity)
        try tap("playground-time-step", in: rt)
        #expect(abs(rt.t - frozen - dt) < 1e-9)
        #expect(rt.timeScale == 0 && !rt.isAnimating)
        #expect(try #require(rt.playgroundElement("dot")).opacity < opacity)
        let stepped = rt.t
        _ = rt.frame(at: rt.currentTime + dt)
        _ = rt.frame(at: rt.currentTime + dt)
        #expect(rt.t == stepped)

        #expect(rt.playgroundLive?.region == .list)
        press(.text("."), in: rt)
        #expect(abs(rt.t - stepped - dt) < 1e-9)
        press(.arrowRight, in: rt)
        #expect(rt.playgroundLive?.region == .side)
        let side = rt.t
        press(.text("."), in: rt)
        #expect(abs(rt.t - side - dt) < 1e-9)
        send(.timeScale(2), to: rt)
        #expect(rt.timeScale == 0)
        let slow = rt.t
        press(.text("."), in: rt)
        #expect(abs(rt.t - slow - dt * 0.25) < 1e-9)
        let queued = rt.t
        rt.playgroundLive?.enqueue([.stepFrame, .stepFrame])
        _ = rt.frame(at: rt.currentTime)
        #expect(abs(rt.t - queued - 2 * dt * 0.25) < 1e-9)
        try tap("playground-time-pause", in: rt)
        #expect(rt.timeScale == 0.25)
        #expect(rt.element(byKey: "playground-time-step") == nil)
        let playing = rt.t
        send(.stepFrame, to: rt)
        #expect(rt.t == playing)
    }

    @Test func stageKeepsTypingPeriodWhilePaused() throws {
        let rt = makeRuntime()
        try rt.openPlayground(at: "Main")
        press(.text("."), in: rt)
        #expect(rt.playgroundState(as: State.self)?.typed == ".")
        send(.paused(true), to: rt)
        press(.tab, mods: Mods(shift: true), in: rt)
        #expect(rt.playgroundLive?.region == .stage)
        let frozen = rt.t
        press(.text("."), in: rt)
        #expect(rt.t == frozen)
        #expect(rt.playgroundState(as: State.self)?.typed == "..")
        #expect(rt.state.typed.isEmpty)
    }

    @Test func sideScaleComposesWithThePresetAndClosingRestoresAppSpeed() throws {
        let rt = makeRuntime()
        _ = rt.frame(at: 0)
        rt.cxSettings.setTimeScale(0.8, at: 0)
        try rt.openPlayground(at: "Side")
        #expect(rt.timeScale == 0.5)
        send(.timeScale(2), to: rt)
        #expect(rt.timeScale == 0.125)
        try rt.playgroundTrigger("r")
        #expect(rt.timeScale == 0.125)
        send(.paused(true), to: rt)
        let frozen = rt.t
        press(.text("."), in: rt)
        #expect(abs(rt.t - frozen - dt * 0.125) < 1e-9)
        send(.paused(false), to: rt)
        #expect(rt.timeScale == 0.125)
        try rt.openPlayground(at: "Fader")
        #expect(abs(rt.timeScale - 0.2) < 1e-6)
        rt.closePlayground()
        #expect(rt.timeScale == 0.8)
        try rt.openPlayground(at: "Side")
        #expect(rt.timeScale == 0.125)
    }

    @Test func speedAndSizeMenusUseChromeEvenWithIndependentStoryState() throws {
        let rt = makeRuntime()
        try rt.openPlayground(at: "Fader")
        send(.timeScale(3), to: rt)
        send(.paused(true), to: rt)
        #expect(rt.timeScale == 0)
        try tap("playground-time-scale", in: rt)
        if popupMenuSupported() {
            let menu = try #require(rt.popupMenu)
            for id in ["0", "1", "2", "3", "reset"] { #expect(menu.findItem(id: id) != nil) }
            try rt.resolvePopup("2")
            _ = rt.frame(at: rt.currentTime)
            #expect(rt.popupMenu == nil)
            #expect(rt.element(byKey: "playground-time-scale-label")?.text == "¼×")
            #expect(rt.timeScale == 0)
            try tap("playground-time-scale", in: rt)
            try rt.resolvePopup("reset")
            _ = rt.frame(at: rt.currentTime)
            #expect(rt.popupMenu == nil)
        } else {
            #expect(rt.element(byKey: "playground-time-scale-label")?.text == "1×")
            send(.resetTime, to: rt)
        }
        #expect(rt.timeScale == 1)
        #expect(rt.element(byKey: "playground-time-step") == nil)
        try tap("playground-size", in: rt)
        if popupMenuSupported() {
            try rt.resolvePopup("1")
            _ = rt.frame(at: rt.currentTime)
        }
        #expect(rt.playgroundLive?.sizeIndex == 1)
        #expect(rt.playgroundState(as: Fader.self)?.dim == false)
    }
}

@Suite("Default opacity motion")
struct DefaultOpacityMotionTests {
    @Test func ordinaryOpacityInterpolatesButInstantCommitsAndOverridesLand() throws {
        let rt = Runtime<Bool>(state: false, viewport: Vec2(120, 80), pixelScale: 1) { dim, _ in
            row().wFull().hFull()
                .child(el().key("normal").size(30, 30).bg(.white).opacity(dim ? 0 : 1))
                .child(el().key("instant").size(30, 30).bg(.white).opacity(dim ? 0 : 1).instantChanges())
        }
        _ = rt.frame(at: 0)
        rt.update(at: 0) { dim, _ in dim = true }
        _ = rt.frame(at: 0.015)
        _ = rt.frame(at: 0.050)
        let normal = try #require(rt.element(byKey: "normal")).opacity
        #expect(normal > 0 && normal < 1)
        #expect(rt.element(byKey: "instant")?.opacity == 0)
        rt.update(at: 0.050) { dim, tx in dim = false; tx.instant() }
        _ = rt.frame(at: 0.06)
        #expect(rt.element(byKey: "normal")?.opacity == 1)
    }

    @Test func reducedAndLiveOpacityKeepTheirOwnRules() throws {
        let alpha = Live<Float>(1)
        let rt = Runtime<Bool>(state: false, viewport: Vec2(120, 80), pixelScale: 1, reducedMotion: true) { dim, _ in
            row().wFull().hFull()
                .child(el().key("reduced").size(30, 30).bg(.white).opacity(dim ? 0 : 1))
                .child(el().key("live").size(30, 30).bg(.white).liveOpacity(alpha.binding))
        }
        _ = rt.frame(at: 0)
        rt.update(at: 0) { dim, _ in dim = true }
        alpha.set(0.4)
        _ = rt.frame(at: 0.01)
        #expect(rt.element(byKey: "reduced")?.opacity == 0)
        #expect(abs(try #require(rt.element(byKey: "live")).opacity - 0.4) < 1e-5)
        rt.reducedMotion = false
        alpha.set(0.7)
        _ = rt.frame(at: 0.02)
        #expect(abs(try #require(rt.element(byKey: "live")).opacity - 0.7) < 1e-5)
    }
}
