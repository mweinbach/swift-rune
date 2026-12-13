import Foundation
import Testing
@testable import Rune

struct GpuReadyInstantTests {
    @Test func ignoresHeadlessAndCPUOnlyThenRecordsExactlyOnce() {
        let slot = GpuReadyInstant()
        var clockCalls = 0
        func now() -> Double {
            clockCalls += 1
            return 11.025
        }
        #expect(slot.value == nil)
        for backend: GpuBackend in [.gl, .vulkan, .metal, .dx12, .webGpu] {
            #expect(!slot.record(drawsSurfaces: false, backend: backend, now: now))
        }
        #expect(!slot.record(drawsSurfaces: true, backend: .software, now: now))
        #expect(!slot.record(drawsSurfaces: true, backend: .auto, now: now))
        #expect(clockCalls == 0)
        #expect(slot.value == nil)
        #expect(slot.record(drawsSurfaces: true, backend: .metal, now: now))
        #expect(!slot.record(drawsSurfaces: true, backend: .dx12, now: now))
        #expect(clockCalls == 1)
        #expect(slot.value == 11.025)
    }

    @Test func publicInstantIsStableAcrossDeviceRecreation() {
        GpuEvents.recordReady(backend: .dx12)
        let first = gpuReadyInstant()
        #expect(first != nil)
        #expect((first ?? .infinity) <= RuneExecutionContext.hostUptime)
        GpuEvents.recordReady(backend: .metal)
        #expect(gpuReadyInstant() == first)
    }

    #if canImport(Dispatch)
    @Test func concurrentWindowsPublishOnlyOnce() {
        let slot = GpuReadyInstant()
        final class Winners: @unchecked Sendable {
            let lock = NSLock()
            var winners: [Int] = []
        }
        let recorded = Winners()
        DispatchQueue.concurrentPerform(iterations: 64) { i in
            if slot.record(drawsSurfaces: true, backend: .gl, now: { Double(i) }) {
                recorded.lock.withLock { recorded.winners.append(i) }
            }
        }
        #expect(recorded.winners.count == 1)
        #expect(slot.value == recorded.winners.first.map(Double.init))
    }
    #endif
}
