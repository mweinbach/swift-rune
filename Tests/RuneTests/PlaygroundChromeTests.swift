import Testing
@testable import Rune

/// Exercises the stage through pointer and transaction input, including the environment
/// seen by the view. A saved appearance preference applies to the stage alone.
@Suite("Playground chrome and stage appearance")
struct PlaygroundChromeTests {
    private struct Card {}
    private let size = Vec2(800, 500)
    private let dt = 1.0 / 60

    private func probe<S>(_ env: Env) -> El<S> {
        text("\(env.systemDark) \(env.scale)").key("env-probe")
    }

    private func makeApp() -> App<Bool> {
        App<Bool>("Appearance", size: size, init: { false }) { _, cx in probe(cx.env()) }
            .scene("Scenes/Sample") { _, _ in }
    }

    private func runtime(_ dark: Bool, scale: Float, useAppDark: Bool = false) -> Runtime<Bool> {
        var host = Playground<Bool>().enabled(true)
            .story(Story(path: "Stories/Card", { Card() }) { _, cx in probe(cx.env()) })
            .page("Pages/Live") { _, cx in probe(cx.env()) }
        if useAppDark { host = host.dark { $0 } }
        let rt = makeApp().playground(host).headlessRuntime(size: size, env: Env(systemDark: dark, scale: scale))
        _ = rt.frame(at: 0)
        return rt
    }

    private func checkStage(_ rt: Runtime<Bool>, dark: Bool, scale: Float) {
        #expect(rt.playgroundEnv() == Env(systemDark: dark, scale: scale))
        #expect(rt.playgroundElement("env-probe")?.text == "\(dark) \(scale)")
        let label = dark ? "Dark appearance" : "Light appearance"
        #expect(rt.element(byKey: "playground-theme")?.label == label)
    }

    private func toggleStage(_ rt: Runtime<Bool>) throws {
        let r = try #require(rt.element(byKey: "playground-theme")).rect
        let p = Vec2(r[0] + r[2] / 2, r[1] + r[3] / 2)
        rt.pointerDown(at: p, at: rt.currentTime)
        rt.pointerUp(at: p, at: rt.currentTime)
        _ = rt.frame(at: rt.currentTime + dt)
    }

    @Test func stageEnvironmentRequiresAnAttachedEnabledOpenHost() {
        let env = Env(systemDark: true, scale: 2)
        let unattached = makeApp().headlessRuntime(size: size, env: env)
        let disabled = makeApp().playground(Playground<Bool>().enabled(false))
            .headlessRuntime(size: size, env: env)
        let closed = runtime(true, scale: 2)
        #expect(unattached.playgroundEnv() == nil)
        #expect(disabled.playgroundEnv() == nil)
        #expect(closed.playgroundEnv() == nil)
    }

    @Test func followSystemUntilTheSwitchOverridesEveryKindOfStage() throws {
        let rt = runtime(false, scale: 2)
        try rt.openPlayground(at: "Stories/Card")
        checkStage(rt, dark: false, scale: 2)
        for dark in [true, false] {
            rt.setSystemDark(dark)
            _ = rt.frame(at: rt.currentTime + dt)
            checkStage(rt, dark: dark, scale: 2)
        }
        try toggleStage(rt)
        #expect(!rt.systemDark)
        checkStage(rt, dark: true, scale: 2)
        for path in ["Scenes/Sample", "Pages/Live"] {
            try rt.openPlayground(at: path)
            checkStage(rt, dark: true, scale: 2)
        }
        try toggleStage(rt)
        checkStage(rt, dark: false, scale: 2)
        rt.setSystemDark(true)
        _ = rt.frame(at: rt.currentTime + dt)
        #expect(rt.systemDark)
        checkStage(rt, dark: false, scale: 2)
        rt.update { _, tx in tx.closePlayground() }
        _ = rt.frame(at: rt.currentTime + dt)
        #expect(rt.playgroundEnv() == nil)
        try rt.openPlayground(at: "Stories/Card")
        checkStage(rt, dark: false, scale: 2)
    }

    @Test func darkHostKeepsItsAppearanceAndFractionalScaleWhenStageSwitches() throws {
        let rt = runtime(true, scale: 1.5)
        try rt.openPlayground(at: "Stories/Card")
        checkStage(rt, dark: true, scale: 1.5)
        try toggleStage(rt)
        #expect(rt.systemDark)
        checkStage(rt, dark: false, scale: 1.5)
    }

    @Test(arguments: [true, false])
    func appSettingControlsTheChromeOnlyWhenSupplied(useAppDark: Bool) throws {
        let rt = runtime(false, scale: 1, useAppDark: useAppDark)
        try rt.openPlayground(at: "Stories/Card")
        checkStage(rt, dark: false, scale: 1)
        #expect(rt.element(byKey: "playground")?.fill == Tok.theme(dark: false).bg)
        rt.update { value, _ in value = true }
        for _ in 0..<60 { _ = rt.frame(at: rt.currentTime + dt) }
        #expect(!rt.systemDark)
        checkStage(rt, dark: useAppDark, scale: 1)
        #expect(rt.element(byKey: "playground")?.fill == Tok.theme(dark: useAppDark).bg)
        try toggleStage(rt)
        for dark in [false, true] {
            rt.update { value, _ in value = dark }
            _ = rt.frame(at: rt.currentTime + dt)
            checkStage(rt, dark: !useAppDark, scale: 1)
        }
    }
}
