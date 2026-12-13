import Testing
@testable import Rune

@Suite("Scoped shared values")
struct ProvidedScopeTests {
    @Test func nestedScopesShadowOnlyTheirOwnTypeAndRestoreOnThrow() {
        enum Failure: Error { case expected }
        let outer = Provided(21)
        let other = Provided("detail")
        let inner = Provided(42)
        var cx = Cx<Void>(viewport: .zero)
        #expect(outer.id < other.id)
        #expect(outer.ptrEq(outer))
        #expect(!outer.ptrEq(Provided(21)))
        #expect(captureProvided() == nil)
        cx.provide(outer) { cx in
            #expect(cx.provided(Int.self) === outer)
            cx.provide(other) { cx in
                let number: Provided<Int>? = provided()
                #expect(number === outer)
                #expect(provided(String.self) === other)
                var nested: Cx<Int> = cx.retype()
                #expect(nested.provided(String.self) === other)
                do {
                    try nested.provide(inner) { child in
                        #expect(child.provided(Int.self) === inner)
                        #expect(provided(Int.self) === inner)
                        #expect(provided(String.self) === other)
                        throw Failure.expected
                    }
                    Issue.record("A thrown error must escape the provider")
                } catch { #expect(error is Failure) }
                #expect(nested.provided(Int.self) === outer)
                cx.absorb(nested)
                #expect(cx.provided(Int.self) === outer)
                #expect(provided(Int.self) === outer)
            }
            #expect(provided(String.self) == nil)
        }
        #expect(cx.provided(Int.self) == nil)
        #expect(captureProvided() == nil)
    }

    @Test func memoRegionAndCachedTrackExactOrderedIdentityAcrossABA() {
        let cache = MemoCache()
        var cx = Cx<Void>(viewport: .zero)
        let a = Provided("equal")
        let b = Provided("equal")
        let n = Provided(11)
        // Debug regions may rebuild once to verify a cache hit. Their diagnostic
        // rebuilds do not install a new entry, so inspect actual cache misses.
        func read() -> El<Void> {
            return text(provided(String.self)?.value ?? "none")
        }
        func draw() -> [String?] {
            let views = [memo("value", 0, cache: cache, build: read),
                         region("pane", cache: cache, build: read),
                         cached(34, cache: cache, build: read)]
            return views.map(\.plainText)
        }
        for handle in [a, a, b, a] {
            let labels = cx.provide(handle) { _ in draw() }
            #expect(labels == ["equal", "equal", "equal"])
        }
        #expect(cache.cacheCounts.hits == 3)
        #expect(cache.cacheCounts.misses == 9)
        cx.provide(a) { cx in cx.provide(n) { _ in _ = draw() } }
        cx.provide(n) { cx in cx.provide(a) { _ in _ = draw() } }
        #expect(cache.cacheCounts.misses == 15)
        #expect(draw() == ["none", "none", "none"])
        #expect(cache.cacheCounts.misses == 18)
    }

    @Test func deferredRowsColumnsAndGridsCapturePerSiblingScope() throws {
        var cx = Cx<Void>(viewport: .zero)
        let cache = MemoCache()
        var builds = 0
        func key(_: Void, _ index: Int) -> String { "\(provided(Int.self)?.value ?? -1):\(index)" }
        func build(_: Void, _ index: Int) -> El<Void> {
            memo("nested-\(index)", 0, cache: cache) {
                builds += 1
                return text(String(provided(Int.self)?.value ?? -1))
            }
        }
        func subtree(_ cx: inout Cx<Void>) -> [El<Void>] {
            [col().virtualRows(2, 20, key: key, build: build),
             row().virtualCols(2, 20, key: key, build: build),
             col().virtualGrid(2, (40, 30), key: key, build: build)]
        }
        let one = cx.provide(Provided(1), subtree)
        let two = cx.provide(Provided(2), subtree)
        for (views, expected) in [(one, 1), (two, 2), (one, 1)] {
            for element in views {
                let source = try #require(element.virtualRowsSource)
                #expect(source.key((), 0) == "\(expected):0")
                #expect(source.build((), 0).plainText == String(expected))
                #expect(provided(Int.self) == nil)
            }
        }
        #expect(builds == 3)
    }

    @Test func cachedIdentitiesDoNotRetainOldValues() {
        final class Probe { let text = "value" }
        weak var reference: Probe?
        var cx = Cx<Void>(viewport: .zero)
        let cache = MemoCache()
        do {
            let value = Probe()
            reference = value
            let rendered: El<Void> = cx.provide(Provided(value)) { _ in
                memo("lifetime", 1, cache: cache) { text(provided(Probe.self)?.text ?? "") }
            }
            #expect(rendered.plainText == "value")
        }
        withExtendedLifetime(cache) { #expect(reference == nil) }
    }
}
