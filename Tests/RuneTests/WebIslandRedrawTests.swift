import Testing
@testable import Rune

@MainActor
@Suite("Shared web canvas invalidation (#6756)")
struct WebIslandRedrawTests {
    private struct Model: Sendable {
        let a = Tracked(0)
        let b = Tracked(0)
        let c = Tracked(0)
    }

    private final class Reads: @unchecked Sendable {
        var a = 0
        var b = 0
    }

    @Test func untouchedTrackedFieldsBypassBothSharedViews() throws {
        let reads = Reads()
        var app = App(title: "Root", size: Vec2(120, 80), state: Model()) { state, _ in
            reads.a += 1
            return text(String(state.a.value))
        }.canvasId("root")
        let handle = app.webIslandWith(WebIsland<Model>("counter") { state, _ in
            reads.b += 1
            return text(String(state.b.value))
        }.size(Vec2(120, 80)))
        let host = WebAppHost(app: app)
        let primary = WebBrowserSession(host)
        let page = WebIslandPage(primary)
        defer { page.dispose(); primary.closeCanvas() }
        let slot = try #require(page.commands().first?.slot)
        let child = try #require(page.session(slot))
        _ = try primary.renderFrame(at: 0, force: true)
        _ = try child.renderFrame(at: 0, force: true)
        page.didMount(slot)
        #expect(handle.isMounted)
        func paint(at time: Double) throws -> [Bool] {
            _ = primary.pollVisible(at: time)
            let p = try primary.renderFrame(at: time)
            _ = child.pollVisible(at: time)
            let c = try child.renderFrame(at: time)
            return [p != nil, c != nil]
        }
        _ = try paint(at: 0.04)
        let baseline = [reads.a, reads.b]
        #expect(baseline.allSatisfy { $0 > 0 })
        app.handle().update { s, _ in s.c.value += 1 }
        let unrelated = try paint(at: 0.1)
        #expect(host.runtime.state.c.untracked == 1)
        #expect([reads.a, reads.b] == baseline)
        #expect(unrelated == [false, false])
        app.handle().update { s, _ in s.b.value += 1 }
        let sibling = try paint(at: 0.2)
        #expect(host.runtime.state.b.untracked == 1)
        #expect([reads.a, reads.b] == [baseline[0], baseline[1] + 1])
        #expect(sibling == [false, true])
    }
}

extension WebIslandRedrawTests {
    private struct Plain: Sendable {
        var first = 0
        var second = 0
        var unrelated = 0
        var activeCanvas: String?
    }

    @Test func manualSelectorsPreserveLocalTransactionsAndExplicitRedraws() throws {
        let reads = Reads()
        var app = App(title: "Root", size: Vec2(120, 80), state: Plain()) { model, _ in
            reads.a += 1
            return text(String(model.first))
        }.canvasId("root").redrawWhen { $0.first }
        let handle = app.webIslandWith(WebIsland<Plain>("counter") { model, _ in
            reads.b += 1
            return text(String(model.second))
        }.size(Vec2(120, 80)).redrawWhen { $0.second })
        let host = WebAppHost(app: app)
        let primary = WebBrowserSession(host)
        let page = WebIslandPage(primary)
        defer { page.dispose(); primary.closeCanvas() }
        let slot = try #require(page.commands().first?.slot)
        let child = try #require(page.session(slot))
        _ = try primary.renderFrame(at: 0, force: true)
        _ = try child.renderFrame(at: 0, force: true)
        page.didMount(slot)
        func paint(_ now: Double) throws -> [Bool] {
            _ = primary.pollVisible(at: now)
            let first = try primary.renderFrame(at: now)
            _ = child.pollVisible(at: now)
            let second = try child.renderFrame(at: now)
            return [first != nil, second != nil]
        }
        _ = try paint(0.06)
        let initial = [reads.a, reads.b]
        #expect(initial.allSatisfy { $0 > 0 })
        for i in 1...20 {
            app.handle().update { state, _ in state.unrelated += 1 }
            let drawn = try paint(0.06 + Double(i) * 0.06)
            #expect(drawn == [false, false])
        }
        #expect([reads.a, reads.b] == initial)
        #expect(host.runtime.state.unrelated == 20)
        app.handle().update { state, _ in state.second += 1 }
        let second = try paint(1.4)
        #expect(second == [false, true])
        #expect([reads.a, reads.b] == [initial[0], initial[1] + 1])
        app.handle().update { state, _ in state.first += 1 }
        let first = try paint(1.5)
        #expect(first == [true, false])
        app.handle().update { state, tx in
            state.second += 1
            tx.localOnly()
        }
        let local = try paint(1.6)
        #expect(local == [true, false])
        handle.requestRedraw()
        #expect(page.commands().contains { $0.kind == .redraw && $0.slot == slot })
        let explicit = try child.renderFrame(at: 1.7, force: true)
        #expect(explicit != nil)
        let previous = reads.a
        app.handle().update { _, tx in tx.commit() }
        _ = try paint(1.8)
        #expect(reads.a > previous)
    }

    @Test func siblingSelectorRunsWithWindowScopeAndDoesNotLeakIt() throws {
        let reads = Reads()
        var app = App(title: "Root", size: Vec2(120, 80), state: Plain()) { _, _ in
            el().sizeFull()
        }.canvasId("root").turnScopeWithKey(enter: { state, canvas in
            state.activeCanvas = canvas
        }, leave: { state, _ in
            state.activeCanvas = nil
        }).redrawWhen { $0.first }
        let handle = app.webIslandWith(WebIsland<Plain>("counter") { state, _ in
            reads.b += 1
            return text(String(state.second))
        }.redrawWhen { state in
            #expect(state.activeCanvas == "counter")
            return state.second
        })
        let host = WebAppHost(app: app)
        let primary = WebBrowserSession(host)
        let page = WebIslandPage(primary)
        defer { page.dispose(); primary.closeCanvas() }
        let slot = try #require(page.commands().first?.slot)
        let child = try #require(page.session(slot))
        _ = try primary.renderFrame(at: 0, force: true)
        _ = try child.renderFrame(at: 0, force: true)
        page.didMount(slot)
        #expect(handle.isMounted)
        let count = reads.b
        app.handle().update { model, _ in model.second += 1 }
        _ = primary.pollVisible(at: 0.1)
        _ = try primary.renderFrame(at: 0.1)
        _ = child.pollVisible(at: 0.1)
        _ = try child.renderFrame(at: 0.1)
        #expect(reads.b > count)
        #expect(host.runtime.state.second == 1)
        #expect(host.runtime.state.activeCanvas == nil)
    }
}
