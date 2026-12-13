import Testing
@testable import Rune
import RuneMotion

@Suite("Commit span traversal and observer reuse")
struct CommitReuseTests {
    @Test func orderedReorderedOverlappingAndInvalidSpansMatchAFullScan() {
        let ordered: [FlatReuseRange] = [
            (1..<5, 2..<6), (6..<9, 7..<10), (10..<13, 11..<14),
            (15..<19, 16..<20), (24..<29, 22..<27),
        ]
        let reordered: [FlatReuseRange] = [(1..<5, 14..<18), (6..<11, 3..<8), (12..<14, 9..<11)]
        var scratch: [Range<Int>] = []
        for spans in [ordered, reordered, [], [(0..<1, 0..<1)], [(0..<22, 0..<22)],
                      [(1..<8, 0..<7), (8..<12, 3..<7), (12..<21, 6..<15)],
                      [(-3..<1, 0..<4), (0..<0, 3..<3), (3..<4, 3..<7), (5..<7, -1..<1), (6..<8, 21..<23)]] {
            var expected = Set(0..<22)
            for span in spans {
                if span.previous.lowerBound >= 0, span.previous.upperBound <= 22,
                   span.current.lowerBound >= 0, span.current.upperBound <= 24,
                   span.current.count == span.previous.count {
                    expected.subtract(span.previous)
                }
            }
            var walk = UncarriedNodes(previous: 22, current: 24, spans: spans, scratch: &scratch)
            var actual: [Int] = []
            while let index = walk.next() { actual.append(index) }
            #expect(actual == expected.sorted())
            walk.recycle(into: &scratch)
            #expect(scratch.isEmpty)
            if spans.first?.previous == 2..<6 { #expect(scratch.capacity == 0) }
        }
        var walk = UncarriedNodes(previous: 22, current: 24, spans: reordered, scratch: &scratch)
        var prefix: [Int] = []
        while let index = walk.next() {
            prefix.append(index)
            if index == 8 { break }
        }
        #expect(prefix == [0, 1, 2, 8])
        walk.recycle(into: &scratch)
        #expect(scratch.capacity >= reordered.count)
    }

    @Test func repeatedRemovalAndRevivalNeverRetainsAnUnrelatedObserver() {
        let rt = Runtime(state: 0, viewport: Vec2(360, 220)) { step, _ in
            let order = [[0, 1, 2], [2, 0, 1], [1, 2], [1], [], [0, 2, 1]][step % 6]
            var root: El<Int> = col().sizeFull()
            for key in order {
                let section = memo("section-\(key)", deps: 0) { () -> El<Int> in
                    var result: El<Int> = col().key("panel-\(key)").size(160, 36)
                    for i in 0..<8 {
                        var item: El<Int> = el().key("item-\(key)-\(i)").size(90, 4)
                        if i.isMultiple(of: 2) { item = item.onHoverChange { _, _, _ in } }
                        if key == 0 { item = item.onAnyPress { _, _, _, _ in } }
                        if key == 1 { item = item.hoverMotionWithin(.instant, .instant) }
                        result = result.child(item)
                    }
                    return result
                }
                root = root.child(section)
            }
            return root
        }
        for step in 0..<18 {
            rt.update(at: Double(step)) { next, tx in next = step; tx.instant() }
            _ = rt.frame(at: Double(step))
            let roles = rt.flatNodes.map { LayoutObserverTraits($0.el) }
            let fresh = roles.indices.filter { roles[$0].contains(.hoverChange) }
            #expect(rt.layoutObservers.hoverChanges == fresh)
            #expect(rt.layoutObservers.hasHoverCurves == roles.contains { $0.contains(.hoverCurve) })
            #expect(rt.layoutObservers.authored.map(\.bits) == roles.map(\.bits))
            let presses = rt.flatNodes.indices.filter { rt.flatNodes[$0].el.handlers.onAnyPress != nil }
            #expect(Array(rt.inputCandidates(\.anyPress)) == presses)
            if step % 6 == 4 {
                rt.trimCompanionScratch(idleRest: true)
                #expect(rt.spareLayoutObservers.retainedBytes == 0)
                #expect(rt.layoutObservers.input.retainedBytes == 0)
                #expect(rt.previousRangeScratch.capacity == 0)
            }
        }
    }

    @Test func hiddenMemoizedMountsSurviveReorderButRemovalDropsTheirHooks() {
        struct Model {
            var order = [1, 2]
            var hidden = true
            var mounted: [Int] = []
        }
        let app = Runtime(state: Model(), viewport: Vec2(240, 100)) { state, _ in
            var root: El<Model> = col().sizeFull()
            for id in state.order {
                let child = memo("row-\(id)", deps: 0) { () -> El<Model> in
                    let bar: El<Model> = el().size(80, 16).key("bar-\(id)")
                        .looping(.slide(period: 1, from: .zero, to: Vec2(1, 0))).loopTimes(2)
                        .keyContext("Row").onMount { model, _ in model.mounted.append(id) }
                    return col().key("row-\(id)").child(bar).child(el().size(20, 4).stickyTop())
                }
                root = root.child(child)
            }
            return col().sizeFull().child(root.hidden(state.hidden))
        }
        func check(_ time: Double, _ order: [Int], _ hidden: Bool, _ mounted: [Int]) {
            app.update(at: time) { model, tx in
                model.order = order
                model.hidden = hidden
                tx.instant()
            }
            _ = app.frame(at: time)
            #expect(app.state.mounted == mounted)
            let nodes = app.flatNodes
            let mounts = nodes.indices.filter { nodes[$0].el.handlers.onMount != nil }
            let loops = nodes.indices.filter { nodes[$0].el._cold?.loopTimesCount != nil }
            #expect(app.layoutObservers.mounts == mounts)
            #expect(app.layoutObservers.countedLoops == loops)
            #expect(app.layoutObservers.hasStickyNodes == nodes.contains { $0.isSticky })
            #expect(app.layoutObservers.hasTreeKeymap == nodes.contains { $0.el.handlers.keymap != nil })
            #expect(app.keymapState.treeHasKeymap == !order.isEmpty)
            if hidden { #expect(app.layoutObservers.sticky.isEmpty) }
        }
        check(0, [1, 2], true, [1, 2])
        check(1, [2, 1], false, [1, 2])
        check(2, [2], false, [1, 2])
        check(3, [], false, [1, 2])
        check(4, [2, 1], true, [1, 2, 2, 1])
        check(5, [1, 2], false, [1, 2, 2, 1])
    }
}
