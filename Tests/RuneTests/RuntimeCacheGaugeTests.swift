import Testing
import RunePerf
@testable import Rune

@MainActor
@Suite("Runtime cache memory")
struct RuntimeCacheGaugeTests {
    // The process can contain other runtimes. Check each lease precisely and
    // only use a lower bound for the sum published to the process monitor.
    private func expectHeap(_ name: String, charged: Int64) {
        #expect(charged > 0)
        #expect(Procwatch.gauges().contains { $0.name == name && $0.bytes >= charged })
        #expect(!Procwatch.externalGauges().contains { $0.name == name })
    }

    private func retainedRuntime(_ owner: RetainedRegion) -> Runtime<Int> {
        Runtime(state: 0, viewport: Vec2(300, 80)) { _, _ in
            let region = owner.view("a retained counter") { (count: Int, _: inout Cx<Int>) in
                text("Count \(count)").size(80, 20)
            }
            return col().sizeFull().child(region.size(100, 32))
        }
    }

    @Test func retainedGaugeTracksMountsSubscriptionsAndPendingWork() {
        let owner = RetainedRegion()
        weak var lease: MemoryLease?
        do {
            let rt = retainedRuntime(owner)
            let registry = rt.retainedRegions
            #expect(registry.memory.lease == nil)
            _ = rt.frame(at: 0)
            #expect(owner.isMounted)
            let mounted = registry.memory.bytes
            #expect(mounted == Int64(registry.estimatedBytes))
            expectHeap("rune.runtime.retained", charged: mounted)
            lease = registry.memory.lease

            if let saved = registry.memory.lease {
                _ = owner.onUnmount { #expect(saved.bytes == 0) }
            }
            for _ in 0..<48 { _ = owner.onUnmount {} }
            #expect(owner.invalidate())
            rt.trimUnused()
            #expect(registry.pending)
            #expect(registry.memory.bytes > mounted)
            #expect(registry.memory.bytes == Int64(registry.estimatedBytes))

            registry.mounted.reserveCapacity(1024)
            rt.trimUnused()
            let highWater = registry.memory.bytes
            rt.rest()
            #expect(registry.memory.bytes < highWater)
            #expect(registry.memory.bytes == Int64(registry.estimatedBytes))
            #expect(registry.pending)
            #expect(registry.memory.lease === lease)
            _ = rt.frame(at: 0.02)
            #expect(!registry.pending)
            #expect(owner.isMounted)
        }
        #expect(lease == nil)
        #expect(!owner.isMounted)
    }

    @Test func staleMountLosesItsChargeWithoutForgettingTheIngressQueue() {
        let owner = RetainedRegion()
        let rt = retainedRuntime(owner)
        _ = rt.frame(at: 0)
        let registry = rt.retainedRegions
        let live = registry.memory.bytes
        owner.disconnect()
        rt.trimUnused()
        #expect(registry.mounted.isEmpty)
        #expect(registry.previousGeometry == nil)
        #expect(registry.memory.bytes < live)
        #expect(registry.memory.bytes >= Int64(registry.queue.estimatedBytes))
        #expect(registry.memory.bytes == Int64(registry.estimatedBytes))
    }

    @Test func sentTreeShrinksItsHighWaterTableAndPreservesDiffIdentity() throws {
        let tree = AccessibilityTreeState()
        #expect(tree.memory.lease == nil)
        let many = AccessibilityNode(id: "root", role: .group, children: (0..<192).map {
            AccessibilityNode(id: "a long accessible identity \($0)", role: .button)
        })
        let few = AccessibilityNode(id: "root", role: .group, children: [many.children[0]])
        _ = try #require(tree.diff(root: many, windowTitle: "Reader"))
        let peak = tree.memory.bytes
        #expect(peak == Int64(tree.estimatedBytes))
        expectHeap("rune.runtime.a11y", charged: peak)
        weak let lease = tree.memory.lease

        _ = try #require(tree.diff(root: few, windowTitle: "Reader"))
        let sparse = tree.memory.bytes
        #expect(sparse < peak)
        tree.rest()
        #expect(tree.memory.bytes < sparse)
        #expect(tree.memory.bytes == Int64(tree.estimatedBytes))
        #expect(tree.diff(root: few, windowTitle: "Reader") == nil)
        #expect(tree.memory.lease === lease)
        tree.reset()
        #expect(tree.memory.bytes == 0)
        #expect(lease == nil)
        #expect(tree.diff(root: few, windowTitle: "Reader")?.isFullTree == true)
    }

    @Test func publishedTextDoesNotChargeTheSameCharactersTwice() throws {
        func charge(_ length: Int) throws -> Int64 {
            let rt = Runtime(state: String(repeating: "x", count: length), viewport: Vec2(600, 600)) { word, _ in
                var root: El<String> = col().key("root").sizeFull()
                for i in 0..<16 {
                    root = root.child(text("r\(i):\(word)").key("row-\(i)").size(580, 20))
                }
                return root
            }
            _ = rt.frame(at: 0)
            let link = AccessibilityLink()
            link.activate()
            _ = try #require(link.service(runtime: rt, windowTitle: "Window"))
            let sent = try #require(rt.accessibilityActivity.session?.tree.memory.bytes)
            let projection = try #require(rt.accessibilityProjectionCache?.memory.bytes)
            return sent + projection
        }

        let short = try charge(4)
        let long = try charge(4096)
        #expect(short > 0)
        #expect(long == short)
    }

    @Test func readerAndSharedProjectionReleaseTheirOwnStorageOnDisconnect() throws {
        let rt = Runtime(state: (), viewport: Vec2(330, 70)) { _, _ in
            text("Accessible characters").key("selectable").sizeFull().selectable()
        }
        _ = rt.frame(at: 0)
        rt.trimUnused()
        #expect(rt.accessibilityActivity.session == nil)
        #expect(rt.accessibilityProjectionCache == nil)
        #expect(rt.retainedRegions.memory.lease == nil)

        let link = AccessibilityLink()
        link.activate()
        _ = try #require(link.service(runtime: rt, windowTitle: "Reader"))
        weak let sent = rt.accessibilityActivity.session?.tree.memory.lease
        weak let projection = rt.accessibilityProjectionCache?.memory.lease
        let stamp = try #require(rt.accessibilityProjectionCache?.completedRead)
        let sentBytes = try #require(sent?.bytes)
        let projectionBytes = try #require(projection?.bytes)
        #expect(sentBytes > 0)
        #expect(projectionBytes > 0)
        #expect(sent !== projection)
        expectHeap("rune.runtime.a11y", charged: sentBytes + projectionBytes)
        rt.rest()
        #expect(rt.accessibilityActivity.session?.tree.estimatedBytes == Int(sent?.bytes ?? -1))
        #expect(rt.accessibilityProjectionCache?.estimatedBytes == Int(projection?.bytes ?? -1))
        #expect(link.service(runtime: rt, windowTitle: "Reader") == nil)

        link.deactivate()
        _ = link.receive(runtime: rt)
        // A mirror can keep its last identity stamp beyond the reader's lifetime.
        withExtendedLifetime(stamp) {
            #expect(rt.accessibilityActivity.session == nil)
            #expect(rt.accessibilityProjectionCache == nil)
            #expect(sent == nil)
            #expect(projection == nil)
        }
        link.activate()
        #expect(link.service(runtime: rt, windowTitle: "Reader")?.isFullTree == true)
    }
}
