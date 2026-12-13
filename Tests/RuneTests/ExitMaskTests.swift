import RuneMotion
import Testing
@testable import Rune

@Suite("Exiting subtree membership")
@MainActor
struct ExitMaskTests {
    private func makeRuntime(_ count: Int) -> Runtime<Bool> {
        let rt = Runtime(state: false, viewport: Vec2(320, 180), pixelScale: 1) { flipped, _ in
            var root: El<Bool> = col().sizeFull().key("root")
            for n in 0..<count {
                let i = flipped ? count - 1 - n : n
                root = root.child(el().key("panel-\(i)").size(30, 20)
                    .child(el().key("leaf-\(i)").size(20, 10).focusable()))
            }
            return root
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func sameTreeTracksNewExitsAndReleasesFinishedOnes() throws {
        let rt = makeRuntime(3)
        let panel = try #require(rt.flatNodes.first { $0.key == "panel-1" })
        let leaf = try #require(rt.flatNodes.first { $0.key == "leaf-1" })
        let other = try #require(rt.flatNodes.first { $0.key == "leaf-2" })
        #expect(!rt.subtreeExiting(leaf.index))
        rt.scene.setTransition(panel.nodeId, .opacity)
        rt.scene.remove(panel.nodeId)
        #expect(rt.subtreeExiting(panel.index))
        #expect(rt.subtreeExiting(leaf.index))
        #expect(!rt.scene.isExiting(leaf.nodeId))
        #expect(!rt.subtreeExiting(other.index))
        #expect(!rt.subtreeExiting(-1) && !rt.subtreeExiting(rt.flatNodes.count))
        #if DEBUG
        #expect(rt.paintMasks.exits.builds == 1)
        #endif

        // Replace a single exiting root with another between input
        // deliveries, without changing the layout generation or root count.
        rt.scene.settle(at: 1)
        rt.scene.setTransition(other.nodeId, .opacity)
        rt.scene.remove(other.nodeId)
        #expect(rt.scene.exiting == [other.nodeId])
        #expect(!rt.subtreeExiting(leaf.index))
        #expect(rt.subtreeExiting(other.index))
        #if DEBUG
        #expect(rt.paintMasks.exits.builds == 2)
        #endif
        rt.scene.settle(at: 2)
        #expect(!rt.subtreeExiting(other.index))
        rt.rest(at: 2)
        #expect(!rt.subtreeExiting(other.index))
    }

    @Test func mountedAndRemovedNodesMatchTheAncestorWalk() {
        let rt = makeRuntime(80)
        for node in rt.flatNodes where node.index % 13 == 1 {
            rt.scene.setTransition(node.nodeId, .opacity)
            rt.scene.remove(node.nodeId)
        }
        for node in rt.flatNodes {
            var i: Int? = node.index
            var expected = false
            while let idx = i {
                if rt.scene.isExiting(rt.flatNodes[idx].nodeId) {
                    expected = true
                    break
                }
                i = rt.flatNodes[idx].ancestorIndex
            }
            #expect(rt.subtreeExiting(node.index) == expected)
        }
        #if DEBUG
        #expect(rt.paintMasks.exits.builds == 1)
        #endif
    }

    @Test func reorderingSameSizeTreeInvalidatesMaskEvenWithSameRoots() throws {
        let rt = makeRuntime(5)
        let panel = try #require(rt.flatNodes.first { $0.key == "panel-0" })
        let leaf = try #require(rt.flatNodes.first { $0.key == "leaf-0" })
        let roots = [panel.nodeId, NodeId.hash("gone")]
        let generation = rt.layoutCommitGen
        let count = rt.flatNodes.count
        var mask = ExitMask()
        mask.rebuild(nodes: rt.flatNodes, byID: rt.nodeIndexById, generation: generation, exiting: roots)
        #expect(mask[leaf.index])
        #expect(!mask[-1] && !mask[count])
        #expect(!mask.matches(count: count - 1, generation: generation, exiting: roots))
        #expect(!mask.matches(count: count, generation: generation, exiting: Array(roots.reversed())))
        rt.update { state, _ in state = true }
        _ = rt.frame(at: 0.1)
        #expect(rt.flatNodes.count == count)
        #expect(!mask.matches(count: count, generation: rt.layoutCommitGen, exiting: roots))
        let newLeaf = try #require(rt.nodeIndexById[leaf.nodeId])
        mask.rebuild(nodes: rt.flatNodes, byID: rt.nodeIndexById, generation: rt.layoutCommitGen, exiting: roots)
        #expect(mask[newLeaf] && !mask[leaf.index])
        mask.trim(liveNodes: count)
        #expect(mask[newLeaf])
        mask.forget()
        mask.trim(liveNodes: 0)
        #expect(!mask.matches(count: count, generation: rt.layoutCommitGen, exiting: roots))
        #expect(!mask[newLeaf])
    }
}
