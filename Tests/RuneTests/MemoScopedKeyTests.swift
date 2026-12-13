import Testing
@testable import Rune

@Suite("Numeric subtree keys, scope and retention")
struct MemoScopedKeyTests {
    @Test func customEqualityCanReadAndInvalidateTheCache() {
        final class Input: Equatable {
            weak var cache: MemoCache?
            var invalidate = false
            static func == (left: Input, right: Input) -> Bool {
                if left.invalidate {
                    left.invalidate = false
                    left.cache?.invalidateAll()
                }
                return left === right && left.cache?.len != nil
            }
        }
        let cache = MemoCache()
        let input = Input()
        input.cache = cache
        func draw(_ title: String) -> String? {
            let view: El<Void> = MemoScope.enter(cache: cache, envHash: 0) {
                memo("view", deps: input) { text(title) }
            }
            return view.plainText
        }
        #expect(draw("old") == "old")
        #expect(draw("ignored") == "old")
        input.invalidate = true
        #expect(draw("new") == "new")
        #expect(cache.len == 1)
    }

    @Test func borrowedKeysMaterializeOnlyWhenAssigningKeys() {
        final class Key: IntoMemoKey {
            let name: String
            var converted = 0
            init(_ name: String) { self.name = name }
            func memoKeyString() -> String { name }
            func intoMemoKey() -> String { converted += 1; return name }
        }
        let ids = ["memo", "hash", "region", "inputs", "element"].map(Key.init)
        let cache = MemoCache()
        func draw() -> [El<Void>] {
            MemoScope.enter(cache: cache, envHash: 0) {
                [
                    memo(ids[0], 1) { el() },
                    memoWithHash(ids[1], 2) { el() },
                    region(ids[2]) { el() },
                    regionWith(ids[3], inputs: 3) { el() },
                    el().key(ids[4]),
                    memo("text.abc".suffix(3), deps: 1) { el() }
                ]
            }
        }
        for _ in 0..<3 {
            #expect(draw().map(\.keyId) == ["memo", "hash", "region", "inputs", "element", "abc"])
        }
        #expect(ids.map(\.converted) == [1, 1, 1, 1, 3])
        #expect(cache.cacheCounts.hits == 10)
    }

    @Test func cacheOccurrencesBelongToTheirParentAndRow() {
        let cache = MemoCache()
        var builds = 0
        func leaf(_ name: String) -> El<Void> {
            cached((11, 13)) {
                builds += 1
                return text(name)
            }
        }
        func render(_ version: Int, reverse: Bool) -> [String?] {
            MemoScope.enter(cache: cache, envHash: 7) {
                let a: El<Void> = memo("a", deps: 0) { leaf("a") }
                let b: El<Void> = memo("b", deps: version) { leaf("b") }
                let c: El<Void> = cached((11, 13)) { leaf("c") }
                let d = leaf("d")
                return [a, b, c, d].map(\.plainText) + (reverse ? ["f", "e"] : ["e", "f"]).map { key in
                    let scope = MemoScope.current!
                    scope.virtualRow = ("list", key)
                    defer { scope.virtualRow = nil }
                    return leaf(key).plainText
                }
            }
        }
        #expect(render(0, reverse: false) == ["a", "b", "c", "d", "e", "f"])
        #expect(builds == 6)
        #expect(render(1, reverse: true) == ["a", "b", "c", "d", "f", "e"])
        #expect(builds == 6)
        #expect(cache.len == 9)
    }

    @Test func userKeyCannotAliasNumericEntryOrLoseItsKey() {
        let cache = MemoCache()
        func render() -> [El<Void>] {
            MemoScope.enter(cache: cache, envHash: 2) {
                [
                    cached(10) { text("number") },
                    memo("cached:a:0", deps: UInt64(10)) { text("named") },
                    cached((10, 11)) { text("pair").key("user key") },
                    memo("cached:128:a-b:0", deps: 7) { text("named pair") },
                    region("cached:entry") { text("region") }
                ]
            }
        }
        for _ in 0..<2 {
            let views = render()
            #expect(views.map(\.plainText) == ["number", "named", "pair", "named pair", "region"])
            #expect(views.map(\.keyId) == [nil, "cached:a:0", "user key", "cached:128:a-b:0", "cached:entry"])
        }
        #expect(cache.builds == 5)
        #expect(cache.len == 5)
        cache.invalidate(id: "cached:a:0")
        #expect(cache.len == 4)
        _ = render()
        #expect(cache.builds == 6)
    }

    @Test func trailingSlashEvictsDescendantDigestsButNotTheirParent() {
        let cache = MemoCache()
        MemoScope.enter(cache: cache, envHash: 3) {
            let _: El<Void> = memo("tab", deps: 0) {
                col().child(cached((1, 1)) { col().child(cached((2, 2)) { text("deep") }) })
            }
            let _: El<Void> = memo("tab-other", deps: 0) { cached((3, 3)) { text("other") } }
            let _: El<Void> = cached((4, 4)) { text("top") }
        }
        #expect(cache.len == 6)
        cache.evictPrefix("ab/")
        #expect(cache.len == 6)
        cache.evictPrefix("tab/")
        #expect(cache.len == 4)
        cache.evictPrefix("tab")
        #expect(cache.len == 1)
        cache.keepSince(cache.advancePass(), now: 0)
        #expect(cache.coldCount == 1)
        #expect(cache.trimUnused(now: MemoRetention.ageLimit) == 1)
        #expect(cache.len == 0)
        #expect(cache.coldCount == 0)
    }

    @Test func internalDigestSegmentsStayOutOfInspectorPaths() {
        let cache = MemoCache()
        func render() -> [El<Void>] {
            MemoScope.enter(cache: cache, envHash: 0) {
                let first: El<Void> = cached(17) { memo("inner", deps: 0) { text("one") } }
                let second: El<Void> = cached(18) { memo("inner", deps: 0) { text("two") } }
                func branch(_ id: String) -> El<Void> {
                    memo(id, deps: 0) {
                        col().child(cached(19) { memo("leaf", deps: 0) { text(id) } })
                    }
                }
                return [first, second, branch("tab").children[0], branch("tab/").children[0]]
            }
        }
        for _ in 0..<2 {
            let views = render()
            #expect(views.map(\.plainText) == ["one", "two", "tab", "tab/"])
            #expect(views.map { $0._cold?.memoInspection?.path } == ["inner", "inner", "tab/leaf", "tab//leaf"])
        }
        #expect(cache.len == 10)
    }
}
