import Testing
@testable import Rune

@Suite("GPU resource transactions")
struct GpuResourceReadsTests {
    struct Model {
        var samples: [GpuResourceUsage?] = []
        var count = 0
    }

    private func request(_ tx: inout Tx) {
        tx.readGpuResources { (state: inout Model, sample, _) in
            state.samples.append(sample)
        }
        tx.readGpuResourcesErased { state, sample, _ in
            guard var model = state as? Model else { return }
            model.samples.append(sample)
            state = model
        }
        tx.releaseDamageCopy()
    }

    @Test func headlessAndHostedReadsLatchOnceAndUseCurrentSnapshot() {
        let runtime = Runtime(state: Model(), viewport: .init(100, 100)) { _, _ in el() }
        runtime.frame(at: 0)
        #expect(runtime.gpuResourceUsage == nil)
        runtime.update { _, tx in request(&tx) }
        #expect(runtime.state.samples == [nil, nil])
        #expect(runtime.takeReleaseDamageCopy())
        #expect(!runtime.takeReleaseDamageCopy())
        var seeded = GpuResourceUsage(deviceEpoch: 3, windowID: runtime.runtimeId)
        seeded[.damageCopy].add(bytes: 4096)
        runtime.setGpuResourceUsage(seeded)
        runtime.update { s, tx in s.samples.removeAll(); request(&tx) }
        #expect(runtime.state.samples == [seeded, seeded])
        runtime.setGpuResourcesHosted(true)
        runtime.update { s, tx in s.samples.removeAll(); request(&tx) }
        #expect(runtime.state.samples.isEmpty)
        #expect(runtime.hasPendingGpuResourceReads)
        let current = GpuResourceUsage(deviceEpoch: 4, windowID: runtime.runtimeId)
        #expect(runtime.deliverGpuResourceReads(current))
        #expect(!runtime.hasPendingGpuResourceReads)
        #expect(!runtime.deliverGpuResourceReads(seeded))
        #expect(runtime.state.samples == [current, current])
    }

    @Test func mergePreservesCallbacksAndNestedReadsWaitForTheNextFrame() {
        let runtime = Runtime(state: Model(), viewport: .init(100, 100)) { _, _ in el() }
        runtime.frame(at: 0)
        var first = Tx()
        first.readGpuResources { (state: inout Model, _, tx) in
            state.count += 1
            tx.readGpuResources { (state: inout Model, _, _) in state.count += 10 }
        }
        var second = Tx()
        second.readGpuResources { (state: inout Model, _, _) in state.count += 2 }
        first.merge(second)
        first.merge(second)
        runtime.update { _, tx in tx.merge(first) }
        #expect(runtime.state.count == 3)
        #expect(runtime.hasPendingGpuResourceReads)
        runtime.frame(at: 0.1)
        #expect(runtime.state.count == 13)
        #expect(!runtime.hasPendingGpuResourceReads)
    }

    @MainActor @Test func webResourceReadsDoNotWaitForANativeHost() {
        let spec = AppSpec(title: "Web", size: .init(80, 50), state: Model()) { _, _ in el() }
        let host = WebAppHost(spec: spec)
        host.runtime.update { _, tx in request(&tx) }
        #expect(host.runtime.state.samples == [nil, nil])
        #expect(!host.runtime.hasPendingGpuResourceReads)
    }
}
