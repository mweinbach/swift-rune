import Testing
@testable import Rune

@Suite("Initial state supplied by an application or window")
struct AppInitialStateTests {
    private final class Handle {
        var events: [String] = []
    }
    private struct State {
        let handle: Handle
        var value: Int
    }

    private func spec() -> AppSpec<State> {
        var spec = AppSpec<State>.withoutInit(title: "Panel", size: Vec2(100, 50)) { state, _ in
            el().key("row-\(state.value)").sizeFull()
        }.scene("double") { $0.value *= 2 }
        spec.setupState = { state, _ in
            state.handle.events.append("setup \(state.value)")
            state.value += 1
        }
        return spec
    }

    @Test func factoryIsLazyAndPrecedesTheSceneAndSetup() {
        let handle = Handle()
        let app = spec().withInit {
            handle.events.append("init")
            return State(handle: handle, value: 7)
        }
        #expect(handle.events.isEmpty)
        let rt = app.makeRuntime(sceneName: "double")
        _ = rt.frame(at: 0)
        #expect(handle.events == ["init", "setup 14"])
        #expect(rt.state.handle === handle)
        #expect(rt.find("row-15") != nil)
        #expect(rt.viewport == Vec2(100, 50))
        #expect(app.intoSpec().makePlaygroundState().handle === handle)
    }

    @Test func windowsAndBuildersKeepTheSuppliedHandleAcrossPromotion() {
        let handle = Handle()
        let seed = State(handle: handle, value: 11)
        let window = AppWindowSpec(key: "child", app: spec()).initState { seed }
        let builders = [App.newWith(spec()) { seed }, spec().withState(seed),
                        App(spec()).withState(seed), window.windowApp(), window.state(seed).windowApp()]
        #expect(handle.events.isEmpty)
        for app in builders {
            let rt = app.makeRuntime(sceneName: "double")
            #expect(rt.state.value == 23)
            #expect(rt.state.handle === handle)
        }
        #expect(handle.events == Array(repeating: "setup 22", count: builders.count))
    }

    @Test func specDefaultRemainsThePlaygroundResetValue() throws {
        let initial = AppSpec(state: 1) { _, _ in el() }
        let seeded = initial.withInit { 2 }.withState(3)
        #expect(seeded.makeRuntime().state == 3)
        #expect(seeded.intoSpec().makePlaygroundState() == 1)
        #expect(try initialState(initial) == 1)
    }
}
