import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Retained view regions")
struct RetainedRegionTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var value: Int { lock.withLock { n } }
        func bump() { lock.withLock { n += 1 } }
    }
    private struct Model {
        let a: RetainedRegion
        let b = RetainedRegion()
        let theme = Provided("night")
        let roots = Counter()
        let builds = Counter()
        var show = true
        var tokenDuringBuild = false
        var alternate = false
        var tall = false
        var input = false
        var count = 0
        var edit = TextEdit("content")

        init(_ owner: RetainedRegion = RetainedRegion()) { a = owner }
    }

    private func make(_ owner: RetainedRegion = RetainedRegion()) -> Runtime<Model> {
        Runtime(state: Model(owner), viewport: Vec2(400, 240), pixelScale: 1) { model, cx in
            model.roots.bump()
            let status = cx.provide(model.theme) { _ in
                model.a.view("status") { (state: Model, _: inout Cx<Model>) in
                    state.builds.bump()
                    if state.tokenDuringBuild { state.a.invalidate() }
                    let label = (provided(String.self)?.value ?? "no-theme") + " \(state.count)"
                    let leaf: El<Model> = memo("shared", deps: label) {
                        text(label).size(100, 24)
                    }.key("label")
                    let extra: El<Model>? = state.count == 0 ? nil : el().key("extra").size(24, 24).bg(.white)
                    return row().key("content").size(220, 32)
                        .child(leaf).child(extra)
                        .child(el().key("increment").size(40, 30).onClick { state, tx in
                            state.count += 1
                            tx.retainedOnly(state.a.token())
                        })
                }.size(220, 32)
            }
            let second: El<Model> = model.b.viewFrom("sidebar", project: { (s: Model) in s.count }) { count, _ in
                memo("shared", deps: "night \(count)") { text("side \(count)").size(100, 24) }.key("other")
            }.size(200, 32)
            return col().key("root").sizeFull().itemsStart()
                .child(model.show ? col().key(model.alternate ? "new" : "old").size(220, 32).child(status) : nil)
                .child(second)
        }
    }

    @Test func isolatedShapeChangesAndMemoScopes() throws {
        let rt = make()
        let owner = rt.state.a
        #expect(!owner.isMounted)
        #expect(!owner.invalidate())
        _ = rt.frame(at: 0)
        #expect(owner.key?.generation == 1)
        #expect(rt.retainedStats().mounted == 2)
        #expect(rt.retainedStats().liveSubscriptions == 2)
        #expect(rt.element(byKey: "label")?.text == "night 0")
        #expect(rt.element(byKey: "other")?.text == "side 0")
        #expect(rt.element(byKey: "extra") == nil)
        let stale = rt.updateRetained { s, tx in
            s.count = 4
            tx.instant()
            s.a.invalidate()
        }
        #expect(stale)
        #expect(rt.hasPendingCommit)
        #expect(rt.nextCommitKind() == .retained)
        _ = rt.frame(at: 0.1)
        #expect(rt.state.roots.value == 1)
        #expect(rt.state.builds.value == 2)
        #expect(rt.element(byKey: "label")?.text == "night 4")
        #expect(rt.element(byKey: "extra")?.rect == [100, 0, 24, 24])
        #expect(rt.element(byKey: "other")?.text == "side 0")
        #expect(rt.retainedStats().splices == 1)
        #expect(rt.retainedStats().regionsRebuilt == 1)
        #expect(rt.retainedStats().fallbacks == 0)
        #expect(rt.stats.rebuilds == 1)
        #expect(rt.stats.remounts == 1)
        #expect(rt.commitWhy & CommitWhy.retained != 0)

        let oldCommits = rt.stats.commits
        #if DEBUG
        #expect(rt.verifyRetainedRegions().count == 1)
        #endif
        #expect(rt.stats.commits == oldCommits)
        rt.state.b.invalidate()
        _ = rt.frame(at: 0.2)
        #expect(rt.element(byKey: "other")?.text == "side 4")
        #expect(rt.verifyRetainedRegions().isEmpty)
    }

    @Test func ingressIsCoalescedOrderedAndReentrant() async throws {
        let rt = make()
        let a = rt.state.a, b = rt.state.b
        let wakes = Counter()
        rt.setLiveWaker { wakes.bump() }
        _ = rt.frame(at: 0)
        let before = wakes.value
        let token = try #require(b.mountToken())
        let sent = await Task.detached { token.invalidate() }.value
        #expect(sent)
        #expect(wakes.value > before)
        rt.updateRetained { s, tx in
            s.count = 1
            tx.invalidateRegion(a.token())
            tx.invalidateRegion(b.token())
            tx.invalidateRegion(a.token())
        }
        _ = rt.frame(at: 0.1)
        #expect(rt.lastRetainedSpliceOrder == [b.id, a.id])
        #expect(rt.retainedStats().regionsRebuilt == 2)
        #expect(rt.state.roots.value == 1)
        rt.updateRetained { s, _ in s.tokenDuringBuild = true; s.a.invalidate() }
        _ = rt.frame(at: 0.2)
        #expect(rt.hasPendingCommit)
        rt.state.tokenDuringBuild = false
        _ = rt.frame(at: 0.3)
        #expect(rt.retainedStats().splices == 3)
        #expect(!rt.hasPendingCommit)
        #expect(rt.state.roots.value == 1)
    }

    @Test func unmountFencesAndBoundsSubscriptions() throws {
        let rt = make()
        _ = rt.frame(at: 0)
        let owner = rt.state.a
        let floating = owner.token()
        let pinned = try #require(owner.mountToken())
        let fired = Counter()
        var subs: [RegionSubscription] = []
        for _ in 0..<RetainedRegion.maxCleanupsPerMount {
            let sub = try #require(owner.onUnmount { fired.bump() })
            subs.append(sub)
        }
        #expect(owner.onUnmount { fired.bump() } == nil)
        #expect(owner.liveSubscriptions == 257)
        #expect(subs[0].cancel())
        #expect(!subs[0].cancel())
        #expect(subs[1].isActive)
        #expect(owner.onUnmount { fired.bump() } != nil)
        rt.update { s, tx in s.show = false; tx.instant() }
        _ = rt.frame(at: 0.1)
        #expect(fired.value == 256)
        #expect(!subs[1].isActive)
        #expect(!pinned.isLive && !floating.isLive)
        #expect(pinned.runIfLive { 3 } == nil)
        #expect(!floating.invalidate())
        #expect(owner.generation == 2)
        #expect(owner.liveSubscriptions == 0)
        #expect(rt.retainedStats().mounted == 1)
        rt.update { s, tx in s.show = true; tx.instant() }
        _ = rt.frame(at: 0.2)
        #expect(owner.generation == 3)
        #expect(!pinned.invalidate())
        #expect(floating.runIfLive { 42 } == 42)
        rt.update { s, tx in s.alternate = true; tx.instant() }
        _ = rt.frame(at: 0.3)
        #expect(owner.generation == 5)
        #expect(fired.value == 256)
    }

    @Test func firstWindowOwnsTheGenerationAndOtherWindowsRebuild() {
        let shared = RetainedRegion()
        let second = make(shared)
        let fired = Counter()
        do {
            let first = make(shared)
            _ = first.frame(at: 0)
            shared.onUnmount { fired.bump() }
            _ = second.frame(at: 0)
            #expect(shared.generation == 1)
            #expect(first.retainedStats().mounted == 2)
            #expect(second.retainedStats().mounted == 1)
            second.updateRetained { s, tx in
                s.count = 5
                tx.retainedOnly(shared.token())
                tx.instant()
            }
            _ = second.frame(at: 0.1)
            #expect(second.element(byKey: "label")?.text == "night 5")
            #expect(second.state.roots.value == 2)
            first.update { s, tx in s.count = 2; tx.instant(); s.a.invalidate() }
            _ = first.frame(at: 0.1)
            #expect(first.retainedStats().fallbacks == 0)
        }
        #expect(fired.value == 1)
        second.invalidate()
        _ = second.frame(at: 0.2)
        #expect(second.retainedStats().mounted == 2)
        #expect(shared.generation == 3)
    }

    @Test func windowCapabilitiesInvalidateSpliceAndRelayoutTogether() {
        let rt = make()
        _ = rt.frame(at: 0)
        #expect(rt.retainedBlocker(.animate) == nil)
        let original = rt.currentResizeBuildEnv()
        rt.setHasNativeMenubar(true)
        #expect(rt.currentResizeBuildEnv() != original)
        #expect(rt.retainedBlocker(.animate) == .environmentChanged)
        _ = rt.frame(at: 0.1)
        let nativeMenu = rt.currentResizeBuildEnv()
        #expect(rt.retainedBlocker(.animate) == nil)
        rt.setPointerMode(.hidden(), at: 0.2)
        rt.reportAppliedPointerMode(.hidden(), at: 0.2)
        #expect(rt.pointerMode == .hidden())
        #expect(rt.currentResizeBuildEnv() != nativeMenu)
        #expect(rt.retainedBlocker(.animate) == .environmentChanged)
    }

    @Test func fallbackRestoresBoundsAndEnvironment() {
        let rt = Runtime(state: Model(), viewport: Vec2(400, 240), pixelScale: 1) { s, _ in
            s.roots.bump()
            let status: El<Model> = s.a.view("auto") { s, _ in
                if s.input { return textInput(key: "field", \Model.edit).size(200, 24) }
                return text("\(s.count)").key("label").size(200, s.tall ? 64 : 24)
            }
            return col().sizeFull().itemsStart().child(status.w(200))
                .child(el().key("below").size(32, 32))
        }
        _ = rt.frame(at: 0)
        rt.updateRetained { s, tx in s.count += 1; tx.instant(); s.a.invalidate() }
        _ = rt.frame(at: 0.1)
        #expect(rt.retainedStats().splices == 1)
        rt.updateRetained { s, tx in s.tall = true; tx.instant(); s.a.invalidate() }
        _ = rt.frame(at: 0.2)
        #expect(rt.element(byKey: "below")?.rect[1] == 64)
        #expect(rt.retainedStats().lastFallback == .layoutBoundsChanged)
        rt.systemDark.toggle()
        rt.updateRetained { s, tx in s.count += 1; tx.instant(); s.a.invalidate() }
        _ = rt.frame(at: 0.3)
        #expect(rt.retainedStats().lastFallback == .environmentChanged)
        rt.updateRetained { s, tx in s.input = true; tx.instant(); s.a.invalidate() }
        _ = rt.frame(at: 0.4)
        #expect(rt.element(byKey: "field") != nil)
        #expect(rt.retainedStats().lastFallback == .focusOrIme)
        #expect(rt.retainedStats().fallbacks == 3)
    }

    @Test func nestedAndDuplicateRegionsFallback() {
        let rt = Runtime(state: Model(), viewport: Vec2(300, 160), pixelScale: 1) { s, _ in
            let nested: El<Model> = s.a.view("one") { s, _ in
                s.b.view("two") { _, _ in text("hello").key("leaf") }
            }
            return col().sizeFull().child(nested).child(s.alternate ? nested.key("again") : nil)
        }
        _ = rt.frame(at: 0)
        #expect(rt.retainedStats().mounted == 2)
        #expect(rt.elements().filter { $0.key == "leaf" }.count == 1)
        rt.state.a.invalidate()
        _ = rt.frame(at: 0.1)
        #expect(rt.retainedStats().lastFallback == .nestedRetained)
        rt.update { state, _ in state.alternate = true }
        _ = rt.frame(at: 0.2)
        rt.state.a.invalidate()
        _ = rt.frame(at: 0.3)
        #expect(rt.retainedStats().lastFallback == .duplicateRegion)
    }
}
