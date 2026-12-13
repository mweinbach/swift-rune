import Testing
@testable import Rune
import RuneMotion

@Suite("Mounted node heap accounting")
struct MountedNodeMemoryTests {
    private func make(_ count: Int) -> Runtime<Int> {
        Runtime(state: count, viewport: Vec2(240, 180), pixelScale: 1) { count, _ in
            var children: [El<Int>] = []
            for i in 0..<count {
                let child: El<Int> = el().size(50, 2).key("child-\(i)")
                children.append(i.isMultiple(of: 8) ? child.onAnyPress { _, _, _, _ in } : child)
            }
            return col().children(children)
        }
    }

    @Test func siblingBuffersAreChargedOnceAndIndicesAreIncluded() {
        let runtime = make(64)
        _ = runtime.frame(at: 0)
        runtime.syncCommitGauges()
        let bytes = runtime.nodesEstimatedBytes
        #expect(runtime.commitGauges.nodes.bytes == Int64(bytes))
        #expect(runtime.flatNodes.count == 65)
        #expect(runtime.layoutObservers.input.anyPress.count == 8)
        #expect(runtime.layoutObservers.input.retainedBytes >= 8 * MemoryLayout<Int>.stride)
        #expect(runtime.layoutObservers.retainedBytes > runtime.layoutObservers.input.retainedBytes)
        let elements = 64 * MemoryLayout<El<Int>>.stride
        let mounted = 65 * MemoryLayout<Runtime<Int>.FlatNode>.stride
        #expect(bytes >= elements + mounted)
        #expect(bytes < elements * 16)
    }

    @Test func sparseGeometryFreesItsStorageAndRetiredBuffersAreReleasedAtRest() {
        let runtime = make(64)
        _ = runtime.frame(at: 0)
        let bytes = runtime.nodesEstimatedBytes
        runtime.flatNodes[2].scrollShift = Vec2(10, 20)
        let shifted = runtime.nodesEstimatedBytes
        #expect(shifted >= bytes + MemoryLayout<FlatNodeProjection>.stride)
        runtime.flatNodes[2].scrollShift = .zero
        #expect(runtime.nodesEstimatedBytes == bytes)
        runtime.update(at: 0.01) { state, tx in
            state = 1
            tx.instant()
        }
        _ = runtime.frame(at: 0.01)
        runtime.settleAll()
        _ = runtime.frame(at: 1)
        runtime.rest(at: 1)
        // A second commit may have replaced the old high-water allocation
        // with a small, reusable spare. Idle trimming keeps up to 64 slots.
        #expect(runtime.spareFlatNodes.capacity <= 64)
        #expect(runtime.nodesEstimatedBytes < bytes)
        #expect(runtime.commitGauges.nodes.bytes == Int64(runtime.nodesEstimatedBytes))

        // Also test the release itself independent of how many passes ran.
        runtime.spareFlatNodes.reserveCapacity(512)
        #expect(runtime.spareFlatNodes.capacity >= 512)
        runtime.rest(at: 2)
        #expect(runtime.spareFlatNodes.capacity == 0)
        #expect(runtime.commitGauges.nodes.bytes == Int64(runtime.nodesEstimatedBytes))
    }
}
