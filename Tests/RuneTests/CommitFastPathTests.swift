import Testing
@testable import Rune

@Suite("Sparse commit work")
struct CommitFastPathTests {
    @Test func subscribedImagesDoNotEnterTheAnimationSampleList() {
        let pixels = Pixels()
        pixels.set(width: 1, height: 1, rgba: [255, 255, 255, 255])
        let alpha = Live<Float>(1)
        let label = LiveText("one")
        let rt = Runtime(state: 0, viewport: Vec2(200, 300)) { step, _ in
            var root: El<Int> = col()
            if step >= 2 { return root }
            for index in 0..<40 {
                root = root.child(el().size(10, 5).pixels(pixels).key("p-\(index)"))
            }
            if step == 0 {
                root = root.child(el().size(20, 20).key("both").pixels(pixels).liveOpacity(alpha.binding))
                    .child(text("one").key("text").liveText(label))
            }
            return root
        }
        _ = rt.frame(at: 0)
        #expect(rt.layoutObservers.liveSources.count == 42)
        #expect(rt.layoutObservers.liveSamples.compactMap { rt.flatNodes[$0].key } == ["both", "text"])
        #expect(rt.liveSubscriptions.count == 3)
        rt.update { state, tx in state = 1; tx.instant() }
        _ = rt.frame(at: 1)
        #expect(rt.layoutObservers.liveSources.count == 40)
        #expect(rt.layoutObservers.liveSamples.isEmpty)
        #expect(rt.liveSubscriptions.count == 1)
        rt.update { state, tx in state = 2; tx.instant() }
        _ = rt.frame(at: 2)
        #expect(rt.layoutObservers.liveSources.isEmpty)
        #expect(rt.layoutObservers.liveSamples.isEmpty)
        #expect(rt.liveSubscriptions.isEmpty)
    }

    @Test func releaseAndDiagnosticsSnapOnlyShiftedAbsoluteSiblings() {
        let rt = Runtime(state: 0, viewport: Vec2(400, 320)) { step, _ in
            var flow: El<Int> = col().key("flow").size(200, 120)
            if step > 0 { flow = flow.child(el().size(40, 16)) }
            flow = flow.child(el().size(40, 16)).child(el().size(40, 16))
            var positioned: El<Int> = el().key("abs").size(200, 120)
            if step == 2 {
                positioned = positioned.child(el().absolute(x: 0, y: 40).size(30, 20))
                    .child(el().absolute(x: 60, y: 40).size(30, 20))
            } else {
                positioned = positioned.child(el().absolute(x: 0, y: 0).size(30, 20))
            }
            let stable: El<Int> = el().key("stable").size(100, 60)
                .child(el().absolute(x: 5, y: 5).size(10, 10))
            return col().size(400, 320).child(flow).child(positioned).child(stable)
        }
        _ = rt.frame(at: 0)
        let scratch = UnkeyedSiblings()
        for step in 1...2 {
            let old = rt.flatNodes, oldIDs = rt.nodeIndexById
            rt.update { value, _ in value = step }
            _ = rt.frame(at: Double(step) / 60)
            func snaps(checking: Bool) -> [Int] {
                var indices: [Int] = []
                scratch.changes(old: old, byID: oldIDs, nodes: rt.flatNodes, currentByID: rt.nodeIndexById,
                                reused: [], checking: checking, snap: { indices.append($0) }, warn: { _, _ in })
                return indices
            }
            let expected = snaps(checking: true)
            #expect(expected.count == step - 1)
            #expect(snaps(checking: false) == expected)
            #expect(snaps(checking: false) == expected)
        }
    }

    #if !BaselineTaffy
    @Test func cleanBoxProofRequiresAnAppliedPredecessor() {
        let cache = MemoCache()
        let layout = RetainedLayoutCoordinator()
        let text = TextSystem()
        let panel = cache.getOrBuild(id: "panel", deps: 0) { () -> El<Int> in
            col().child(el().wFull().h(12)).child(el().wFull().h(6))
        }.element
        func solve(_ extent: Float, width: Float = 80) -> LayoutEngine.ResultNode {
            let root: El<Int> = col().child(panel.w(width)).child(el().wFull().h(extent))
            return layout.compute(root: root, state: 0, viewport: Vec2(192, 180),
                                  pixelScale: 1, textSystem: text).children[0]
        }
        let first = solve(3)
        #expect(layout.skippedBoxReads == 0)
        layout.commitLayout()
        let stable = solve(8)
        #expect(layout.skippedBoxReads == 2)
        #expect(stable.children[0].layout.localRect == first.children[0].layout.localRect)
        layout.commitLayout()
        _ = solve(15, width: 120) // A speculative solve discarded before apply.
        let restored = solve(24)
        #expect(layout.skippedBoxReads == 0)
        #expect(restored.children[0].layout.localRect == first.children[0].layout.localRect)
        layout.commitLayout()
        let resized = solve(30, width: 90)
        #expect(resized.children[0].layout.localSize.x == 90)
        #expect(layout.skippedBoxReads == 0)
    }
    #endif
}
