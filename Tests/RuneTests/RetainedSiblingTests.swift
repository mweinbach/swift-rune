import Testing
@testable import Rune

@MainActor
@Suite("Flattened siblings around a fixed retained host")
struct RetainedSiblingTests {
    private final class Counts {
        var pages = 0
        var bodies = 0
    }

    private struct Model {
        let retained = RetainedRegion()
        let counts = Counts()
        let cached: Bool
        let theme = Provided("dark")
        var epoch = 0
        var step = 0
        var badges = 0
        var moved = false
        var focused = false
        var nestedInvalidation = false
        var includesList = false
    }

    private static func view(_ state: Model, _ cx: inout Cx<Model>) -> El<Model> {
        let page = cx.provide(state.theme) { _ in
            func buildPage() -> El<Model> {
                state.counts.pages += 1
                let status = state.retained.view("status") { (model: Model, _: inout Cx<Model>) in
                    model.counts.bodies += 1
                    let mode = provided(String.self)?.value ?? "unprovided"
                    var bar: El<Model> = row().key("status-inner").wFull().h(32)
                        .child(text("\(mode):step=\(model.step)").key("status-label").focusable())
                    for i in 0..<model.badges {
                        bar = bar.child(el().key("badge-\(i)").size(28, 20).bg(.white)
                            .child(text("B\(i)")))
                    }
                    if model.nestedInvalidation { model.retained.invalidate() }
                    return bar
                }.wFull().h(32)
                let header: El<Model> = row().key("header").wFull().h(40)
                    .child(text("Workspace Header").key("hdr-title"))
                    .child(el().key("hdr-pill").size(44, 20).bg(.white).child(text("PRO")))
                let body: El<Model>
                if state.includesList {
                    body = col().key("body").wFull().h(120).scroll().child(
                        col().key("rows").wFull().virtualOverscan(0, 0)
                            .virtualRows(32, 20, key: { _, index in "v\(index)" }) { _, index in
                                text("Item \(index)").h(20)
                            })
                } else {
                    body = col().key("body").wFull().h(120)
                        .child(text("Line 1").key("b1"))
                        .child(text("Line 2").key("b2"))
                        .child(text("Line 3").key("b3"))
                }
                let first: El<Model> = row().key("footer-a").wFull().h(28)
                    .child(text("Footer A").key("fa-txt"))
                let second: El<Model> = row().key("footer-b").wFull().h(28)
                    .child(text("Footer B").key("fb-txt"))
                return col().wFull().h(248).child(header).child(body).child(status).child(first).child(second)
            }
            if state.cached { return memo("page", state.epoch, build: buildPage) }
            return buildPage().key("page")
        }
        var root: El<Model> = col().size(480, 320)
            .child(text("outer \(state.step)").key("outer").size(480, 24))
        if state.moved { root = root.child(col().key("moved-wrap").wFull().h(248).child(page)) }
        else { root = root.child(page) }
        return root
    }

    private func runtime(_ cached: Bool, list: Bool = false) -> Runtime<Model> {
        var model = Model(cached: cached)
        model.includesList = list
        return Runtime(state: model, viewport: Vec2(480, 320), pixelScale: 1, view: Self.view)
    }

    private func compare(_ a: Runtime<Model>, _ b: Runtime<Model>) {
        #expect(a.flatNodes.count == b.flatNodes.count)
        for (node, expected) in zip(a.flatNodes, b.flatNodes) {
            #expect(node.index == expected.index)
            #expect(node.nodeId == expected.nodeId)
            #expect(node.path == expected.path)
            #expect(node.parentIndex == expected.parentIndex)
            #expect(node.targetRect == expected.targetRect)
            #expect(node.clipRect == expected.clipRect)
            #expect(node.el.plainText == expected.el.plainText)
            #expect(a.nodeByPath[node.path] == node.index)
            #expect(a.nodeIndexById[node.nodeId] == node.index)
        }
        #expect(a.retainedStats().mounted == b.retainedStats().mounted)
        #expect(a.verifyRetainedRegions().isEmpty)
    }

    @Test func prefixAndSuffixStayContiguousAfterSplicingAMoreComplexStatus() throws {
        let memoized = runtime(true), fresh = runtime(false)
        for client in [memoized, fresh] {
            _ = client.frame(at: 0)
            client.update { state, _ in state.step = 42 }
            _ = client.frame(at: 0.02)
        }
        compare(memoized, fresh)
        #expect(memoized.state.counts.pages == 1)
        #expect(memoized.replayedFlatMemoNodes == 12)
        #expect(fresh.replayedFlatMemoNodes == 0)
        #expect(memoized.element(byKey: "status-label")?.text == "dark:step=42")
        let previous = try #require(memoized.flatNodes.first { $0.key == "footer-a" }?.index)

        for client in [memoized, fresh] {
            client.updateRetained { state, _ in
                state.step = 77
                state.badges = 3
                state.retained.invalidate()
            }
            _ = client.frame(at: 0.04)
        }
        compare(memoized, fresh)
        #expect(memoized.retainedStats().splices == 1)
        #expect(memoized.flatNodes.first { $0.key == "footer-a" }?.index == previous + 6)
        for client in [memoized, fresh] {
            client.update { state, _ in state.step = 78 }
            _ = client.frame(at: 0.06)
        }
        compare(memoized, fresh)
        #expect(memoized.replayedFlatMemoNodes == 12)
        for client in [memoized, fresh] {
            client.update { state, _ in state.moved = true }
            _ = client.frame(at: 0.08)
        }
        compare(memoized, fresh)
        #expect(memoized.replayedFlatMemoNodes == 0)
        for client in [memoized, fresh] {
            client.update { state, _ in state.epoch = 1 }
            _ = client.frame(at: 0.10)
        }
        compare(memoized, fresh)
        #expect(memoized.replayedFlatMemoNodes == 0)
    }

    @Test func virtualSiblingKeepsItsOwnMountWindow() {
        let memoized = runtime(true, list: true), fresh = runtime(false, list: true)
        for client in [memoized, fresh] {
            _ = client.frame(at: 0)
            client.update { state, _ in state.step = 1 }
            _ = client.frame(at: 0.02)
            client.update { state, _ in state.step = 2 }
            _ = client.frame(at: 0.04)
        }
        compare(memoized, fresh)
        #expect(memoized.replayedFlatMemoNodes >= 8)
        #expect(memoized.element(byKey: "v0")?.text == "Item 0")
        #expect(memoized.element(byKey: "v31") == nil)
    }

    @Test func midBuildInvalidationAndFocusedHostUseSafePaths() {
        let rt = runtime(true)
        _ = rt.frame(at: 0)
        rt.update { state, _ in state.nestedInvalidation = true }
        _ = rt.frame(at: 0.02)
        #expect(rt.hasPendingCommit)
        rt.update { state, tx in
            state.nestedInvalidation = false
            tx.focus("status-label")
        }
        _ = rt.frame(at: 0.04)
        rt.update { state, _ in state.step = 4 }
        _ = rt.frame(at: 0.06)
        #expect(rt.focusedPath?.hasSuffix("/@status-label") == true)
        #expect(rt.replayedFlatMemoNodes == 0)
    }

    @Test func instantUpdateReusesBothSiblingSpansAndPreservesTheirCurves() {
        let memoized = runtime(true), fresh = runtime(false)
        for client in [memoized, fresh] { _ = client.frame(at: 0) }
        compare(memoized, fresh)
        for step in [1, 2, 3, 4] {
            for client in [memoized, fresh] {
                client.update { state, tx in
                    state.step = step
                    state.badges = step % 3
                    if step % 2 == 1 { tx.instant() }
                }
                _ = client.frame(at: Double(step) * 0.02)
            }
            compare(memoized, fresh)
            #expect(memoized.replayedFlatMemoNodes == 12)
            #expect(fresh.replayedFlatMemoNodes == 0)
        }
    }

    @Test func ineligibleHostsAndUnstableChildrenDoNotGetPlans() {
        let owner = RetainedRegion()
        let host = owner.view("status") { (_: Model, _: inout Cx<Model>) in text("ok") }
        func plan(_ children: [El<Model>]) -> RetainedSiblingPlan? {
            var root: El<Model> = col()
            root.children = children
            root.sealMemo()
            return root.memoLayoutChildren?.retainedSiblings
        }
        let fixed = host.wFull().h(30)
        #expect(plan([el(), fixed, el()])?.ranges == [0..<1, 2..<3])
        #expect(plan([el(), host.wFull(), el()]) == nil)
        #expect(plan([fixed, el(), fixed]) == nil)
        #expect(plan([fixed, text("secret").secure()]) == nil)
        #expect(plan([fixed, el().key("duplicate"), el().key("duplicate")]) == nil)
        #expect(plan([fixed, el().bindPath { _, _ in }]) == nil)
    }
}
