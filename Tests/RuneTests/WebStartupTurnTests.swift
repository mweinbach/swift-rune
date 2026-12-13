import Foundation
import Testing
@testable import Rune

@MainActor @Suite("Browser startup updates and shared-state turn scopes")
struct WebStartupTurnTests {
    @Test func startupUpdatesRunBeforeTheFirstViewAndArmWakesEvenWhenFalse() throws {
        struct Model {
            var count = 0
            var checked = false
        }
        var frames: [Int] = []
        let app = App(title: "Startup", size: Vec2(64, 48), state: Model()) { state, _ in
            frames.append(state.count)
            return el().sizeFull()
        }
        let handle = app.handle()
        handle.update { state, _ in state.count += 1 }
        handle.updateIf { state, tx in
            state.count *= 3
            state.checked = true
            tx.wakeAfter(0.25)
            return false
        }
        let host = WebAppHost(app: app)
        let rt = host.runtime
        #expect(frames.isEmpty)
        #expect(rt.state.count == 3 && rt.state.checked)
        let due = try #require(rt.wakeDeadline())
        #expect(abs(due - 0.25) < 0.000_001)
        #expect(!host.drainStartupUpdates())
        #expect(rt.wakeDeadline() == due)
        _ = rt.frame(at: 0)
        #expect(frames.last == 3)
    }

    @Test func startupDoesNotSwallowWindowRequests() {
        let app = App(title: "Retiring", state: 0) { _, _ in el() }
        let handle = app.handle()
        handle.update { state, _ in state += 1 }
        handle.quit()
        let host = WebAppHost(app: app)
        #expect(host.runtime.state == 1)
        #expect(host.takeWebAppUpdates(at: 0)?.quit == true)
        #expect(host.takeWebAppUpdates(at: 0)?.quit == false)
    }

    private final class Storage {
        var values: [Int] = []
        var borrowed = false
        var entered: [String?] = []
        var left: [String?] = []
    }

    private struct Model {
        let storage: Storage
        var active: [Int] = []

        mutating func enter(_ key: String?) {
            #expect(!storage.borrowed)
            #expect(active.isEmpty)
            storage.borrowed = true
            storage.entered.append(key)
            swap(&active, &storage.values)
        }

        mutating func leave(_ key: String?) {
            #expect(storage.borrowed)
            #expect(storage.values.isEmpty)
            storage.left.append(key)
            swap(&active, &storage.values)
            storage.borrowed = false
        }
    }

    private func scoped(_ storage: Storage) -> App<Model> {
        App(title: "Scoped", size: Vec2(110, 80), state: Model(storage: storage)) { model, _ in
            #expect(model.storage.borrowed && !model.active.isEmpty)
            return el().key("primary").sizeFull()
        }.turnScopeWithKey(enter: { $0.enter($1) }, leave: { $0.leave($1) })
            .setup { state, _ in
                #expect(state.storage.borrowed)
                state.active.append(0)
            }
            .poll { state, _, _ in
                #expect(state.storage.borrowed && !state.active.isEmpty)
                return false
            }
            .onQuit { state, _ in
                #expect(state.storage.borrowed)
                state.active.append(9)
            }
    }

    @Test func setupPollUpdateAndQuitAlwaysReturnStateToItsOwner() throws {
        let storage = Storage()
        let app = scoped(storage)
        let host = WebAppHost(app: app)
        #expect(storage.values == [0] && !storage.borrowed)
        let session = WebBrowserSession(host)
        _ = try session.renderFrame(at: 0, force: true)
        #expect(storage.values == [0] && !storage.borrowed)
        #expect(host.runtime.state.active.isEmpty)
        app.handle().updateIf { model, _ in
            #expect(model.active == [0])
            model.active.append(4)
            return true
        }
        _ = try session.renderFrame(at: 0.1, force: true)
        #expect(storage.values == [0, 4])
        #expect(host.runtime.state.active.isEmpty)
        session.closeCanvas()
        #expect(storage.values == [0, 4, 9])
        #expect(!storage.borrowed)
        #expect(storage.entered == storage.left)
    }

    @Test func sharedInspectorAndDriverUnwindAfterAThrownError() throws {
        enum Stop: Error { case now }
        let storage = Storage()
        let app = scoped(storage)
        let rt = app.makeRuntime(viewport: Vec2(120, 60), pixelScale: 1, systemDark: false)
        rt.setWindowKey("main")
        let primary = SharedIslandRuntime.fromPrimary(
            runtime: rt, shared: app.sharedHandle.shared, defaults: .init())
        let sibling = primary.spawnSibling(island: WebIsland<Model>("board") { state, cx in
            #expect(state.active == [0, 2] && cx.windowKey == "board")
            return el().key("card").sizeFull()
        }, viewport: Vec2(120, 60), env: Env(systemDark: false, scale: 1), liveWake: Waker())
        primary.withDriver { _ = $0.frame(at: 0) }
        app.handle().update { model, _ in model.active.append(2) }
        #expect(primary.drainUpdates(at: 0.1))
        #expect(sibling.syncFromShared())
        sibling.withDriver { _ = $0.frame(at: 0.1) }
        let before = primary.state.version
        #expect(throws: Stop.now) {
            try sibling.withRuntimeTemporarily { runtime in
                #expect(runtime.windowKey == "board")
                #expect(runtime.state.active == [0, 2])
                #expect(runtime.element(byKey: "card") != nil)
                throw Stop.now
            }
        }
        #expect(!storage.borrowed && sibling.runtime.state.active.isEmpty)
        #expect(throws: Stop.now) {
            try primary.withDriver { runtime in
                #expect(runtime.state.active == [0, 2])
                throw Stop.now
            }
        }
        #expect(!storage.borrowed && rt.state.active.isEmpty)
        #expect(primary.state.version == before)
        #expect(storage.values == [0, 2])
        #expect(storage.entered == storage.left)
    }

    #if DEBUG
    @Test func devSnapshotRestorePrecedesSetupAndSaveSeesScopedState() throws {
        let storage = Storage()
        let app = scoped(storage).devState(save: { model in
            #expect(model.storage.borrowed)
            return model.active.map { UInt8($0) }
        }, restore: { model, bytes in
            #expect(model.storage.borrowed)
            model.active = bytes.map(Int.init)
        })
        let payload = try #require(WebDevState.encodePayload([5]))
        let host = WebAppHost(app: app, devStatePayload: payload)
        #expect(storage.values == [5, 0])
        #expect(host.saveDevState() == WebDevState.encodePayload([5, 0]))
        #expect(host.restoreDevState(encoded: payload))
        #expect(storage.values == [5])
        #expect(host.runtime.state.active.isEmpty)
        #expect(!storage.borrowed && storage.entered == storage.left)
    }
    #endif
}
