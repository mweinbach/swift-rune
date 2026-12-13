import Testing
@testable import Rune

@Suite("Shared-window local changes")
struct SharedLocalOnlyTests {
    private final class Counts: @unchecked Sendable {
        var views = 0
        var wakes = 0
    }

    private struct Model {
        var local = 0
        var count = 0
        var text = TextEdit("")
    }

    private func window(_ shared: SharedState<Model>, _ counts: Counts) -> Runtime<Model> {
        let runtime = Runtime(state: Model(), viewport: Vec2(240, 270), pixelScale: 1) { state, _ in
            counts.views += 1
            return col().wFull().children([
                el().key("local-tx").size(150, 30).onPress { model, tx in
                    model.local += 1
                    tx.localOnly()
                },
                col().key("scope").localOnly().wFull().children([
                    el().key("inherited").size(150, 30).onPress { $0.local += 2 },
                    el().key("override").localOnly(false).size(150, 30).onPress { $0.count += 1 },
                    textInput(key: "editor", \Model.text).size(180, 30),
                ]),
                el().key("focus").size(150, 30).focusable(),
                el().key("shared").size(150, 30).onPress { $0.count += 10 },
                text("\(state.local)").key("local-\(state.local)"),
                text("\(state.count)").key("count-\(state.count)"),
            ])
        }
        runtime.linkSharedState(shared, waker: Waker { counts.wakes += 1 })
        _ = runtime.frame(at: 0)
        return runtime
    }

    private func tap(_ key: String, in runtime: Runtime<Model>, at time: Double) throws {
        let point = try #require(runtime.find(key))
        runtime.pointerDown(at: point, at: time)
        runtime.pointerUp(at: point, at: time + 0.005)
        _ = runtime.frame(at: time + 0.01)
    }

    @Test func peersShareValuesWithoutWakingOrRebuildingForLocalChanges() throws {
        let shared = SharedState<Model>()
        let a = Counts(), b = Counts(), c = Counts()
        let main = window(shared, a), secondary = window(shared, b), observer = window(shared, c)
        let revision = shared.revision
        let firstB = b.views, firstC = c.views
        try tap("local-tx", in: main, at: 0.1)
        try tap("inherited", in: main, at: 0.2)
        try tap("focus", in: main, at: 0.3)
        main.update(at: 0.4) { model, tx in
            model.local += 4
            tx.localOnly()
        }
        _ = main.frame(at: 0.4)
        _ = secondary.frame(at: 0.4)
        _ = observer.frame(at: 0.4)
        #expect(main.find("local-7") != nil)
        #expect(shared.revision == revision)
        #expect(secondary.state.local == 7 && observer.state.local == 7)
        #expect(b.wakes == 0 && c.wakes == 0)
        #expect(b.views == firstB && c.views == firstC)

        let beforeA = a.views
        try tap("inherited", in: secondary, at: 0.5)
        try tap("local-tx", in: secondary, at: 0.6)
        _ = main.frame(at: 0.65)
        _ = observer.frame(at: 0.65)
        #expect(secondary.find("local-10") != nil)
        #expect(shared.revision == revision)
        #expect(a.wakes == 0 && c.wakes == 0)
        #expect(a.views == beforeA && c.views == firstC)

        try tap("override", in: secondary, at: 0.7)
        #expect(a.wakes == 1 && c.wakes == 1)
        #expect(main.isSharedStale && observer.isSharedStale)
        _ = main.frame(at: 0.8)
        _ = observer.frame(at: 0.8)
        #expect(main.find("count-1") != nil && observer.find("count-1") != nil)
        try tap("shared", in: main, at: 0.9)
        #expect(secondary.state.count == 11 && observer.state.count == 11)
        #expect(b.wakes == 1 && c.wakes == 2)
    }

    @Test func localFieldsAndConditionalUpdatesDoNotWakePeers() throws {
        let shared = SharedState<Model>()
        let a = Counts(), b = Counts()
        let main = window(shared, a), peer = window(shared, b)
        let revision = shared.revision
        try tap("editor", in: main, at: 0.1)
        _ = main.keyDown(KeyEvent(key: .text("a")), at: 0.2)
        _ = main.frame(at: 0.21)
        #expect(main.state.text.text == "a")
        #expect(peer.state.text.text == "a")
        #expect(!peer.isSharedStale)
        #expect(b.wakes == 0)

        _ = main.updateIf(at: 0.3) { state, tx in
            state.local = 3
            tx.localOnly()
            return true
        }
        _ = main.updateIf(at: 0.4) { state, _ in
            state.local = 4
            return false
        }
        main.update(at: 0.5) { _, tx in tx.liveOnly() }
        #expect(peer.state.local == 4)
        #expect(b.wakes == 0)
        #expect(shared.revision == revision)

        main.state.count += 1
        #expect(shared.revision == revision + 1)
        #expect(peer.state.count == 1)
        #expect(b.wakes == 1)
    }
}
