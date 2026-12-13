import Testing
@testable import Rune

@Suite("Memo pressure releases whole unmounted rows")
struct MemoRetentionCascadeTests {
    private final class Probe {
        weak var storage: AnyObject?
        init(_ node: El<Void>) { storage = node._cold }
    }

    @Test(arguments: [false, true])
    func parentFirstEvictionKeepsOtherRowsIntact(byteBudget: Bool) {
        let cache = MemoCache()
        let count = byteBudget ? 6 : 4
        var parents: [Probe] = []
        var children: [[Probe]] = []
        MemoScope.enter(cache: cache, envHash: 0) {
            for row in 0..<count {
                let root: El<Void> = memo("row-\(row)", deps: 0) {
                    let leaves: [El<Void>] = (0..<3).map { column in
                        cached((UInt64(row + 1), UInt64(column + 100))) {
                            text("leaf \(row):\(column)")
                        }
                    }
                    children.append(leaves.map(Probe.init))
                    return col().children(leaves)
                }
                parents.append(Probe(root))
            }
        }
        cache.keepSince(cache.currentPass, now: 0)
        let retained = cache.liveBytes
        #expect(retained > 0)
        #expect(cache.liveLen == count * 4)
        #expect((parents + children.flatMap { $0 }).allSatisfy { $0.storage != nil })

        MemoScope.enter(cache: cache, envHash: 0) {
            let _: El<Void> = memo("other-tab", deps: 0) { el() }
        }
        cache.keepSince(cache.currentPass, now: 1, grace: 32,
                        countLimit: byteBudget ? 64 : 8,
                        byteLimit: byteBudget ? retained / 2 : .max)
        #expect(cache.liveLen == 1)
        #expect(cache.coldCount == count * 2)
        #expect(cache.coldBytes == retained / 2)
        #expect(parents.filter { $0.storage != nil }.count == count / 2)
        for (root, leaves) in zip(parents, children) {
            for leaf in leaves {
                #expect((leaf.storage == nil) == (root.storage == nil))
            }
        }
        cache.flushCold()
        #expect(cache.coldBytes == 0)
        #expect((parents + children.flatMap { $0 }).allSatisfy { $0.storage == nil })
    }

    @Test func titleStorageParticipatesInTheBudgetButSharedArtworkDoesNot() {
        let title = String(repeating: "あ", count: 1_024)
        let icon = IconSource(OwnedIcon(name: "large", view: 16, body: String(repeating: " ", count: 65_536)))
        func charge(_ node: El<Void>) -> Int {
            let cache = MemoCache()
            _ = cache.getOrBuild(id: "same", deps: 0) { node }
            return cache.liveBytes
        }
        let base: El<Void> = el()
        #expect(charge(base) == charge(base.largeContent("")))
        let expected = charge(base) + MemoryLayout<LargeContentSpec>.stride + title.utf8.count
        #expect(charge(base.largeContent(title)) == expected)
        #expect(charge(base.largeContent(title, icon)) == expected)
        let cache = MemoCache()
        _ = cache.getOrBuild(id: "same", deps: 0) { base.largeContent(title) }
        cache.keepSince(cache.advancePass(), now: 0, byteLimit: expected - 1)
        #expect(cache.coldCount == 0)
    }

    #if DEBUG
    @Test func verificationDetectsAccessibilityMetadataAndInheritedInvertOverrides() {
        let plain: El<Void> = el()
        let title = plain.largeContent("é")
        let composedDifferently = plain.largeContent("e\u{301}")
        #expect(MemoDifference.first(title, title, state: nil) == nil)
        #expect(MemoDifference.first(title, composedDifferently, state: nil)?.kind == "a11y")
        #expect(MemoDifference.first(plain, plain.ignoresInvertColors(false), state: nil)?.kind == "visuals")
        #expect(MemoDifference.first(plain.ignoresInvertColors(true),
                                     plain.ignoresInvertColors(false), state: nil)?.kind == "visuals")
    }
    #endif

    @Test func digestReusedByValueRemainsPinnedByTheYoungerParent() {
        let cache = MemoCache()
        var shared: El<Void>?
        var oldLeaf: Probe?
        MemoScope.enter(cache: cache, envHash: 0) {
            let _: El<Void> = memo("p1", deps: 0) {
                let single: El<Void> = cached((100, 1)) { text(String(repeating: "u", count: 2048)) }
                oldLeaf = Probe(single)
                let leaf: El<Void> = cached((999, 999)) { text(String(repeating: "s", count: 2048)) }
                shared = leaf
                return col().children([single, leaf])
            }
        }
        cache.keepSince(cache.currentPass, now: 0)
        #expect(oldLeaf?.storage != nil)
        MemoScope.enter(cache: cache, envHash: 0) {
            let _: El<Void> = memo("p2", deps: 0) {
                col().children([cached((200, 2)) { text(String(repeating: "v", count: 2048)) }, shared!])
            }
        }
        shared = nil
        cache.keepSince(cache.currentPass, now: 1)
        #expect(cache.coldCount == 3 && cache.liveLen == 2)
        MemoScope.enter(cache: cache, envHash: 0) {
            let _: El<Void> = memo("live", deps: 0) { el() }
        }
        cache.keepSince(cache.currentPass, now: 2, grace: 32, countLimit: 3)
        #expect(cache.coldCount == 3)
        #expect(oldLeaf?.storage == nil)
        var parentRebuilt = false
        var digestRebuilt = false
        MemoScope.enter(cache: cache, envHash: 0) {
            let _: El<Void> = memo("p1", deps: 0) {
                parentRebuilt = true
                return cached((999, 999)) {
                    digestRebuilt = true
                    return text(String(repeating: "s", count: 2048))
                }
            }
        }
        #expect(parentRebuilt && !digestRebuilt)
    }
}
