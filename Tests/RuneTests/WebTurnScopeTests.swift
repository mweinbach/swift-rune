// crates/rune/src/platform/web_math_tests.rs
import Testing
@testable import Rune

@MainActor
@Suite("Web model ownership across turns")
struct WebTurnScopeTests {
    private final class Vault {
        var projects: [Int] = []
        var active = false
        var entries = 0
        var exits = 0
        var views: [[Int]] = []
        var polls: [[Int]] = []
        var quits: [[Int]] = []

        func checkHome(_ expected: [Int], sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(!active, sourceLocation: sourceLocation)
            #expect(entries == exits, sourceLocation: sourceLocation)
            #expect(projects == expected, sourceLocation: sourceLocation)
        }
    }

    private struct Model {
        let vault: Vault
        var projects: [Int] = []

        mutating func enter() {
            #expect(!vault.active)
            #expect(projects.isEmpty)
            swap(&projects, &vault.projects)
            vault.active = true
            vault.entries += 1
        }

        mutating func leave() {
            #expect(vault.active)
            #expect(vault.projects.isEmpty)
            swap(&projects, &vault.projects)
            vault.active = false
            vault.exits += 1
        }

        mutating func load() -> Bool {
            #expect(vault.active)
            let firstLoad = projects.isEmpty
            if firstLoad { projects = [1, 2, 3] }
            vault.polls.append(projects)
            return firstLoad
        }

        func view() -> El<Self> {
            #expect(vault.active)
            vault.views.append(projects)
            return el().sizeFull().child(text("n=\(projects.count)"))
        }
    }

    private func application(_ vault: Vault) -> App<Model> {
        App(title: "Projects", size: Vec2(240, 160), state: Model(vault: vault)) { state, _ in
            state.view()
        }
        .turnScope(enter: { $0.enter() }, leave: { $0.leave() })
        .poll { state, _, _ in state.load() }
        .onQuit { state, _ in
            #expect(state.vault.active)
            state.vault.quits.append(state.projects)
        }
    }

    @Test func typedWebAppSetupAndHandleUpdatesSwapBackBetweenFrames() {
        let vault = Vault()
        let app = application(vault).setup { state, _ in
            #expect(state.vault.active)
            state.projects.append(0)
        }
        let host = WebAppHost(app: app)
        vault.checkHome([0])
        _ = host.renderScene(at: 0)
        vault.checkHome([0])
        #expect(host.runtime.state.projects.isEmpty)
        app.handle().updateIf { state, _ in
            #expect(state.vault.active && state.projects == [0])
            state.projects.append(4)
            return true
        }
        #expect(host.drainStartupUpdates())
        vault.checkHome([0, 4])
        _ = host.renderScene(at: 1.0 / 60)
        vault.checkHome([0, 4])
        #expect(vault.polls == [[0], [0, 4]])
        #expect(vault.views == [[0], [0, 4]])
    }

    #if DEBUG
    @Test(arguments: [true, false])
    func reloadCannotBorrowTheModelInsideAnotherTurn(scoped: Bool) throws {
        weak var current: WebAppHost<Int>?
        var refused = 0
        var snapshots = 0
        let payload = try #require(WebDevState.encodePayload([9]))
        func tryWhileBorrowed() {
            guard let current else { return }
            #expect(current.saveDevState() == nil)
            #expect(!current.restoreDevState(encoded: payload))
            refused += 1
        }
        var app = App(title: "Reload", size: Vec2(32, 32), state: 1) { _, _ in
            el().sizeFull()
        }.devState(save: { model in
            snapshots += 1
            tryWhileBorrowed()
            return [UInt8(model)]
        }, restore: { model, bytes in
            tryWhileBorrowed()
            model = Int(bytes[0])
        })
        if scoped {
            app = app.turnScope(enter: { _ in tryWhileBorrowed() }, leave: { _ in tryWhileBorrowed() })
        }
        let host = WebAppHost(app: app)
        current = host
        app.handle().update { model, _ in
            tryWhileBorrowed()
            model += 1
        }
        #expect(host.drainStartupUpdates())
        #expect(snapshots == 0)
        #expect(refused == (scoped ? 3 : 1))
        #expect(host.saveDevState() == WebDevState.encodePayload([2]))
        #expect(host.restoreDevState(encoded: payload))
        #expect(host.saveDevState() == payload)
        #expect(snapshots == 2)
        #expect(refused == (scoped ? 12 : 4))
    }

    @Test func reloadSeesNoSnapshotWhileSiblingIsDrawing() throws {
        weak var current: WebAppHost<Int>?
        var draws = 0
        var app = App(title: "Shared", size: Vec2(32, 32), state: 4) { _, _ in
            el().sizeFull()
        }.canvasId("home").devState(save: { [UInt8($0)] }, restore: { _, _ in })
        _ = app.webIslandWith(WebIsland<Int>("peer") { _, _ in
            #expect(current != nil)
            #expect(current?.saveDevState() == nil)
            draws += 1
            return el().sizeFull()
        }.size(Vec2(32, 32)))
        let host = WebAppHost(app: app)
        current = host
        let main = WebBrowserSession(host)
        let page = WebIslandPage(main)
        defer { page.dispose(); main.closeCanvas() }
        let id = try #require(page.commands().first?.slot)
        let other = try #require(page.session(id))
        page.didMount(id)
        _ = try other.renderFrame(at: 0, force: true)
        #expect(draws > 0)
        #expect(host.saveDevState() == WebDevState.encodePayload([4]))
    }
    #endif

    @Test func siblingCanvasSeesPrimaryChangesAndQuitRunsOnce() throws {
        let vault = Vault()
        var app = application(vault).canvasId("home")
        let handle = app.webIslandWith(WebIsland<Model>("sibling") { state, _ in
            state.view()
        }.size(Vec2(200, 100)))
        let host = WebAppHost(app: app)
        let main = WebBrowserSession(host)
        let page = WebIslandPage(main)
        defer { page.dispose(); main.closeCanvas() }
        let id = try #require(page.commands().first?.slot)
        let other = try #require(page.session(id))
        page.didMount(id)
        #expect(handle.isMounted)
        _ = try main.renderFrame(at: 0, force: true)
        vault.checkHome([1, 2, 3])
        app.handle().updateIf { state, _ in
            #expect(state.vault.active && state.projects == [1, 2, 3])
            state.projects.append(4)
            return true
        }
        _ = try main.renderFrame(at: 1.0 / 60, force: true)
        vault.checkHome([1, 2, 3, 4])
        _ = try other.renderFrame(at: 0, force: true)
        vault.checkHome([1, 2, 3, 4])
        #expect(vault.polls == [[1, 2, 3], [1, 2, 3, 4]])
        #expect(vault.views == [[1, 2, 3], [1, 2, 3, 4], [1, 2, 3, 4]])
        page.dispose()
        main.closeCanvas()
        main.closeCanvas()
        vault.checkHome([1, 2, 3, 4])
        #expect(vault.quits == [[1, 2, 3, 4]])
    }

    @Test func inCanvasWindowAndOverlayKeepTheirModelsSeparate() throws {
        let main = Vault(), hud = Vault()
        let canvas = InCanvasManager(size: Vec2(800, 600), scale: 1, dark: true, waker: Waker())
        defer { canvas.shutdown() }
        let app = application(main)
        let spec = AppWindowSpec.fromApp("sub", app)
        _ = try #require(canvas.open(spec.boxed()))
        let overlay = OverlaySpec(name: "hud", size: Vec2(200, 80), makeState: { Model(vault: hud) }) { state, cx in
            #expect(cx.windowKey == "hud")
            return state.view()
        }
        .turnScope(enter: { $0.enter() }, leave: { $0.leave() })
        .setup { state, _ in
            #expect(state.vault.active)
            state.projects.append(99)
        }
        let handle = OverlayHandle(configured: overlay, inCanvas: true)
        _ = canvas.addOverlay(handle)
        hud.checkHome([99])
        handle.show()
        handle.updateTx { state, tx in
            #expect(state.vault.active && state.projects == [99])
            #expect(tx.windowKey == "hud")
            state.projects.append(100)
        }
        hud.checkHome([99, 100])
        canvas.drainAll()
        try canvas.stepAll(at: 0, srgbBlend: true, gpu: false)
        canvas.markPresented()
        main.checkHome([1, 2, 3])
        app.handle().updateIf { state, _ in
            #expect(state.vault.active && state.projects == [1, 2, 3])
            state.projects.append(4)
            return true
        }
        canvas.drainAll()
        try canvas.stepAll(at: 1.0 / 60, srgbBlend: true, gpu: false)
        canvas.markPresented()
        main.checkHome([1, 2, 3, 4])
        #expect(main.polls == [[1, 2, 3], [1, 2, 3, 4]])
        #expect(main.views == [[1, 2, 3], [1, 2, 3, 4]])
        hud.checkHome([99, 100])
        #expect(!hud.views.isEmpty)
        #expect(hud.views.allSatisfy { $0 == [99, 100] })
    }

    @Test func overlayCallbacksAndNestedUpdatesLeaveBeforeTheNextTurn() throws {
        let vault = Vault()
        let overlay = OverlaySpec(name: "status", size: Vec2(160, 48), makeState: { Model(vault: vault) }) { state, _ in
            state.view()
        }
        .setup { state, _ in state.projects = [1] }
        .poll { state, _, _ in state.load() }
        .turnScopeWithKey(enter: { model, key in
            #expect(key == "status")
            model.enter()
        }, leave: { model, key in
            #expect(key == "status")
            model.leave()
        })
        .onFocus { state, focused, _ in
            #expect(state.vault.active)
            if focused { state.projects.append(2) }
        }
        .outside("status") { state, _, _ in
            #expect(state.vault.active)
            state.projects.append(3)
        }
        let handle = OverlayHandle(configured: overlay, inCanvas: true)
        vault.checkHome([1])
        handle.deliverFocus(true)
        #expect(handle.deliverOutsidePress(.primary))
        vault.checkHome([1, 2, 3])
        handle.update { state in
            #expect(state.vault.active)
            state.projects.append(4)
            handle.update { next in next.projects.append(5) }
            #expect(handle.readStateIfReady { $0.projects } == nil)
        }
        vault.checkHome([1, 2, 3, 4, 5])
        #expect(handle.readState { $0.projects } == [1, 2, 3, 4, 5])
        #expect(handle.readStateIfReady { $0.projects } == [1, 2, 3, 4, 5])
        #expect(handle.runtime.state.projects.isEmpty)
        enum Stop: Error { case draw }
        let initial = vault.entries
        do {
            _ = try handle.canvasFrame(at: 0) {
                #expect(vault.active)
                throw Stop.draw
            }
            Issue.record("The failed draw returned a frame")
        } catch Stop.draw {}
        #expect(vault.entries == initial + 1)
        #expect(vault.polls == [[1, 2, 3, 4, 5]])
        vault.checkHome([1, 2, 3, 4, 5])
    }
}
