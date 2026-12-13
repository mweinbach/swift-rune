import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Tracked values and pull-based selectors")
struct SelectorTests {
    @Test func dynamicCutoffsReplaceEdges() {
        let route = Tracked(true)
        let left = Tracked(10)
        let right = Tracked(10)
        let branch = RuneSelector.computed { route.value ? left.value : right.value }
        let leaf = RuneSelector.computed { branch.read() * 10 }
        let (initial, observer) = trackedReads { leaf.read() }
        #expect(initial == 100)
        #expect(observer.count == 1)
        #expect(branch.depCount == 2)
        #expect(branch.ptrEq(branch))
        #expect(!branch.ptrEq(leaf))
        #expect(!route.set(true))
        #expect(route.set(false))
        #expect(!observer.changed())
        #expect(branch.evaluations == 2)
        #expect(branch.cutoffs == 1)
        #expect(leaf.evaluations == 1)
        left.value = 30
        #expect(!branch.isDirty())
        right.value = 25
        #expect(branch.isDirty())
        #expect(observer.changed())
        #expect(leaf.read() == 250)
        #expect(branch.revision == 2)
        #expect(leaf.evaluations == 2)
        #expect(leaf.revision == 2)
    }

    @Test func firstReadOrderSurvivesNestedRegionHitsAndMisses() {
        let cache = MemoCache()
        let data = Tracked([42])
        let i = Tracked(0)
        let count = Tracked(1)
        let item = RuneSelector.computedNamed("item") { data.value[i.value] }
        let valid = RuneSelector.computedNamed("valid") { data.value.indices.contains(i.value) }
        let after = RuneSelector.computed { count.value }
        #expect(item.id < valid.id)
        func run() -> El<Int> {
            region("guard", cache: cache) {
                var root: El<Int> = col()
                if valid.read() {
                    let inner: El<Int> = region("guarded", cache: cache) { text(String(item.read())) }
                    root = root.child(inner)
                }
                return root.h(Float(after.read()))
            }
        }
        #expect(run().children.count == 1)
        #expect(cache.cacheCounts.misses == 2)
        count.value = 2
        #expect(run().children.count == 1)
        #expect(cache.cacheCounts.misses == 3)
        #expect(cache.cacheCounts.hits == 1)
        i.value = 1
        #expect(run().children.isEmpty)
        #expect(item.evaluations == 1)
        data.modify { $0.append(37) }
        #expect(run().children.count == 1)
        #expect(item.peek() == 37)
        #expect(item.evaluations == 2)
    }

    @Test func cleanMemoAndUnrelatedWritesNeverInvokeAPullProducer() {
        let cache = MemoCache()
        let source = Tracked(10)
        let noise = Tracked(1)
        let leaf = RuneSelector.computed { source.value / 2 }
        let mid = RuneSelector.computed { leaf.read() + 1 }
        func run() -> El<Int> {
            region("outer", cache: cache) {
                let child: El<Int> = region("inner", cache: cache) { text(String(mid.read())) }
                return col().child(child)
            }
        }
        _ = run()
        for _ in 0..<5 { _ = run() }
        for _ in 0..<5 { noise.touch(); _ = run() }
        #expect(cache.builds == 2)
        #expect(cache.depPullValidations == 0)
        #expect(leaf.evaluations == 1)
        #expect(mid.evaluations == 1)
        source.value = 11
        _ = run()
        #expect(cache.builds == 2)
        #expect(cache.depPullValidations == 1)
        #expect(leaf.evaluations == 2)
        #expect(mid.evaluations == 1)
        source.value = 12
        _ = run()
        #expect(cache.builds == 4)
        #expect(mid.evaluations == 2)
    }

    @Test func memoUnlocksWhilePullingAndRechecksReentrantChanges() {
        let cache = MemoCache()
        let source = Tracked(1)
        let selector = RuneSelector.computed {
            if source.value != 1 { cache.invalidateAll() }
            return source.value & 1
        }
        func run() -> Bool {
            cache.getOrBuildRegion(rawId: "selector", inputs: true) { () -> El<Int> in
                text(String(selector.read()))
            }.hit
        }
        #expect(!run())
        #expect(run())
        source.value = 3
        #expect(!run())
        #expect(selector.cutoffs == 1)
    }

    @Test func eachLayerOfADiamondValidatesOncePerEpoch() {
        let source = Tracked(1)
        let root = RuneSelector.computed { source.value & 1 }
        var nodes = [root]
        var current = root
        for _ in 0..<32 {
            let parent = current
            let a = RuneSelector.computed { parent.read() + 1 }
            let b = RuneSelector.computed { parent.read() + 2 }
            current = RuneSelector.computed { a.read() + b.read() }
            nodes.append(contentsOf: [a, b, current])
        }
        let initial = current.read()
        let previous = nodes.map(\.validations)
        source.value = 3
        #expect(current.read() == initial)
        #expect(root.evaluations == 2)
        #expect(root.cutoffs == 1)
        for (node, prior) in zip(nodes, previous) { #expect(node.validations - prior <= 1) }
        source.value = 4
        #expect(current.read() != initial)
        for node in nodes.dropFirst() { #expect(node.evaluations == 2) }
    }

    @Test func invalidatorIsWeakAndClearReleasesTheOutput() {
        var source = 5
        var selector: RuneSelector<Int>? = .computed { source }
        let invalidator = selector!.invalidator()
        let (_, observer) = trackedReads { selector!.read() }
        #expect(invalidator.invalidate())
        #expect(selector!.isDirty())
        #expect(!selector!.revalidate())
        #expect(!observer.changed())
        source = 9
        selector!.invalidate()
        #expect(selector!.revalidate())
        #expect(observer.changed())
        #expect(selector!.peek() == 9)
        let (_, next) = trackedReads { selector!.read() }
        selector!.clear()
        #expect(selector!.revision == 3)
        #expect(selector!.peek() == nil)
        #expect(next.changed())
        selector = nil
        #expect(!invalidator.isAlive)
        #expect(!invalidator.invalidate())
        #expect(next.changed())
    }

    @Test func cyclesFailuresAndRecovery() throws {
        let enabled = Tracked(true)
        var a: RuneSelector<Int>!
        var b: RuneSelector<Int>!
        defer { a = nil; b = nil }
        a = .computedThrowing("a", { enabled.value ? try b.checkedRead() : 7 })
        b = .computedThrowing("b", { try a.checkedRead() })
        #expect(throws: SelectorError.cycle(["a", "b", "a"])) { try a.checkedRead() }
        #expect(a.isDirty())
        enabled.value = false
        #expect(try b.checkedRead() == 7)
        #expect(throws: SelectorError.requiresAdHoc) { try a.checkedGet(1) { 0 } }
        let borrowed = RuneSelector<Int>()
        #expect(throws: SelectorError.requiresComputation) { try borrowed.checkedRead() }
        #expect(throws: SelectorError.cycle(["a", "a"])) {
            a = .computedThrowing("a", { try a.checkedRead() })
            _ = try a.checkedRead()
        }
    }

    @Test func computeAndComparatorFailurePreservePreviousValue() throws {
        enum Fault: Error { case computation, comparison }
        let source = Tracked(1)
        let selector = RuneSelector.computedThrowing("fallible", {
            if source.value == 2 { throw Fault.computation }
            return source.value
        }, eq: { lhs, rhs in
            if rhs == 3 { throw Fault.comparison }
            return lhs == rhs
        })
        #expect(try selector.checkedRead() == 1)
        source.value = 2
        #expect(throws: Fault.computation) { try selector.checkedRead() }
        #expect(selector.isDirty())
        #expect(selector.peek() == 1)
        source.value = 3
        #expect(throws: Fault.comparison) { try selector.checkedRead() }
        #expect(selector.isDirty())
        #expect(selector.peek() == 1)
        source.value = 4
        #expect(try selector.checkedRead() == 4)
    }

    @Test func comparisonReadsAreIsolatedAndDiscardedValuesCanReenter() {
        final class Output {
            let value: Int
            let release: () -> Void
            init(_ value: Int, _ release: @escaping () -> Void) {
                self.value = value
                self.release = release
            }
            deinit { release() }
        }
        let source = Tracked(1)
        let unrelated = Tracked(true)
        var seen: [Int] = []
        weak var borrowed: RuneSelector<Output>?
        let selector = RuneSelector.computedWithEq({
            Output(source.value) {
                if let current = borrowed?.peek() { seen.append(current.value) }
            }
        }, eq: { lhs, rhs in unrelated.value && lhs.value % 2 == rhs.value % 2 })
        borrowed = selector
        #expect(selector.read().value == 1)
        source.value = 3
        let (_, reads) = trackedReads { selector.read().value }
        #expect(seen == [1])
        #expect(reads.count == 1)
        unrelated.value = false
        #expect(!reads.changed())
        source.value = 4
        #expect(selector.read().value == 4)
        #expect(seen == [1, 4])
        #expect(selector.depCount == 1)
    }

    @Test func adHocKeySwitchAndEarlyCutoff() {
        let key = Tracked(1)
        let borrowed = RuneSelector<Int>()
        let parent = RuneSelector.computed {
            borrowed.getOrComputeEq("a") { key.value % 2 }
        }
        #expect(parent.read() == 1)
        key.value = 3
        #expect(borrowed.getOrComputeEq("a") { key.value % 2 } == 1)
        #expect(!parent.isDirty())
        #expect(parent.evaluations == 1)
        #expect(borrowed.getOrComputeEq("b") { 1 } == 1)
        #expect(parent.isDirty())
        #expect(parent.read() == 1)
        #expect(parent.evaluations == 2)
        #expect(borrowed.revision == 3)

        let always = RuneSelector.computedAlways { [key.value] }
        _ = always.read()
        key.touch()
        #expect(always.revalidate())
    }

    @Test func generationalTokensAndIndependentClone() async {
        var source: Tracked<Int>? = Tracked(4)
        let token = source!.token()
        let (copy, reads) = trackedReads { source!.clone() }
        #expect(copy.id != token.id)
        copy.value = 9
        #expect(!reads.changed())
        await Task.detached { copy.modify { $0 += 1 } }.value
        #expect(copy.untracked == 10)
        #expect(source?.value == 4)
        source = nil
        #expect(reads.changed())
        #expect(token.version == .max)
        let replacement = Tracked(4)
        #expect(replacement.id != token.id)
        let sel = RuneSelector.computed { token.record(); return 12 }
        #expect(sel.read() == 12)
        #expect(sel.isDirty())
        #expect(sel.read() == 12)
        #expect(sel.evaluations == 2)
        #expect(replacement.version == 0)
    }
}
