import Testing
@testable import Rune
import RuneMotion

@Suite("Applying a new tree over surviving memo ranges")
struct CommitApplyParityTests {
    private struct Model {
        var token = 0
        var badge = true
        var pinned = true
    }

    private func make(cached: Bool) -> Runtime<Model> {
        Runtime(state: Model(), viewport: Vec2(400, 400), pixelScale: 1) { state, _ in
            var root: El<Model> = col().sizeFull()
            for i in 0..<8 {
                let row = memo("past-\(i)", deps: i, cache: cached ? nil : MemoCache()) { () -> El<Model> in
                    col().key("past-\(i)").size(200, 24)
                        .child(text("row-\(i)"))
                        .child(el().key("mark-\(i)").size(12, 8).bg(.white))
                }
                root = root.child(row)
            }
            if state.badge {
                root = root.child(el().key("badge").size(40, 20).bg(.black).transition(.opacity))
            }
            let scroll = memo("memo-scroll", deps: state.pinned, cache: cached ? nil : MemoCache()) { () -> El<Model> in
                let cells: [El<Model>] = (0..<10).map { el().key("item-\($0)").size(180, 24).shrink(0) }
                return col().key("memo-scroll").size(200, 80).scroll(stickBottom: state.pinned).children(cells)
            }
            return root.child(scroll).child(text("stream-\(state.token)").key("stream"))
        }
    }

    private func frame(_ app: Runtime<Model>, native: Bool, time: Double) {
        if native { _ = app.renderFrame(at: time) }
        else { _ = app.frame(at: time) }
    }

    @Test(arguments: [false, true])
    func streamedViewportRemovalAndRevivalMatchFreshTrees(_ native: Bool) throws {
        let cached = make(cached: true)
        let fresh = make(cached: false)
        var carried = 0
        for tick in 0..<8 {
            let time = Double(tick) / 60
            for app in [cached, fresh] {
                if tick > 0 {
                    app.update(at: time) { s, tx in
                        s.token += 1
                        s.badge = !(2...3).contains(tick)
                        if tick == 1 { tx.followEdge() }
                        s.pinned = tick < 5
                    }
                }
                frame(app, native: native, time: time)
            }
            carried += cached.replayedFlatMemoNodes
            #expect(cached.flatNodes.map(\.nodeId) == fresh.flatNodes.map(\.nodeId))
            #expect(cached.flatNodes.map(\.localRect) == fresh.flatNodes.map(\.localRect))
            #expect(cached.flatNodes.map(\.parentIndex) == fresh.flatNodes.map(\.parentIndex))
            #expect(cached.exitingSnapshots.keys == fresh.exitingSnapshots.keys)
            #expect(cached.exitingSnapshots.count == ((2...3).contains(tick) ? 1 : 0))
            #expect(cached.scrollViewportSizes == fresh.scrollViewportSizes)
            #expect(cached.scrollContentSizes == fresh.scrollContentSizes)
            #expect(cached.scrollOffsets == fresh.scrollOffsets)
            #expect(cached.wasPinnedToBottom == fresh.wasPinnedToBottom)
            let path = try #require(cached.flatNodes.first { $0.key == "memo-scroll" }?.path)
            #expect(cached.wasPinnedToBottom.contains(path) == (tick < 5))
        }
        #expect(carried > 0)
    }

    @Test func externallyReplacedSceneSlotCannotHideAMissingChild() throws {
        let app = make(cached: true)
        _ = app.frame(at: 0)
        let victim = try #require(app.flatNodes.first { $0.key == "mark-3" }?.nodeId)
        #expect(app.scene.contains(victim))
        let prior = app.scene.mutationGen
        app.scene.unmount(victim)
        app.scene.insert(NodeId(999_999), NodeSpec(.fromXYWH(0, 0, 10, 10)), .initial)
        #expect(app.scene.mutationGen != prior)
        #expect(!app.scene.contains(victim))
        app.update(at: 0.02) { s, _ in s.token += 1 }
        _ = app.frame(at: 0.02)
        #expect(app.scene.contains(victim))
    }

    @Test func pruningACompletedExitAndRestingKeepTheRemainingObservers() throws {
        let app = make(cached: true)
        _ = app.frame(at: 0)
        let badge = try #require(app.flatNodes.first { $0.key == "badge" }?.nodeId)
        app.update(at: 0.02) { s, _ in s.badge = false }
        _ = app.frame(at: 0.02)
        #expect(app.exitingSnapshots[badge] != nil)
        _ = app.frame(at: 2)
        #expect(app.exitingSnapshots[badge] == nil)
        #expect(!app.scene.contains(badge))
        app.rest(at: 2)
        app.update(at: 2.02) { s, _ in s.token += 1 }
        _ = app.frame(at: 2.02)
        let viewport = try #require(app.flatNodes.firstIndex { $0.key == "memo-scroll" })
        #expect(app.layoutObservers.bottomViewports == [viewport])
        #expect(app.layoutObservers.bottomChildren[viewport] == Array((viewport + 1)...(viewport + 10)))
        #expect(app.layoutObservers.authored.map(\.bits) == app.flatNodes.map { LayoutObserverTraits($0.el).bits })
    }
}
