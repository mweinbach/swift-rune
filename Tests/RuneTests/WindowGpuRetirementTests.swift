import Foundation
import Testing
@testable import Rune

#if canImport(Metal) && canImport(QuartzCore)
@preconcurrency import Metal
#endif

@Suite("GPU resources retire after nonblocking host release")
struct WindowGpuRetirementTests {
    private final class Reader {
        var done = false
        var lost = false
    }

    private func finished(_ value: AnyObject) -> Bool {
        guard let reader = value as? Reader else { return true }
        return reader.done || reader.lost
    }

    @Test func backoffIsPerDeviceAndDuplicateBatchesShareOnePoll() throws {
        let a = Reader(), b = Reader()
        var set = WindowGpuRetireSet<Int>()
        set.retire(a, payload: 1, at: 0, completed: finished)
        set.retire(a, payload: 2, at: 0.010, completed: finished)
        set.retire(b, payload: 3, at: 0.020, completed: finished)
        #expect(set.payloads.sorted() == [1, 2, 3])
        #expect(set.deadline == 0.016)
        var polls = 0
        set.pollDue(at: 0.015) { _ in polls += 1; return false }
        #expect(polls == 0)
        set.pollDue(at: 0.016) { reader in
            polls += 1
            #expect(reader === a)
            return false
        }
        #expect(polls == 1)
        #expect(set.deadline == 0.020 + 0.016)
        b.done = true
        set.pollDue(at: 0.017) { _ in Issue.record("unexpected early poll"); return false }
        #expect(set.payloads == [1, 2])
        var deadline = try #require(set.deadline)
        #expect(deadline == 0.016 + 0.032)
        for delay in [0.064, 0.128, 0.250, 0.250] {
            set.pollDue(at: deadline) { _ in polls += 1; return false }
            deadline += delay
            #expect(set.deadline == deadline)
        }
        set.pollDue(at: deadline) { _ in true }
        #expect(set.isEmpty && set.deadline == nil)
    }

    @Test func lossOrReaderDropDoesNotPinSiblingSubmissions() {
        var first: Reader? = Reader()
        let lost = Reader(), busy = Reader()
        var set = WindowGpuRetireSet<Int>()
        set.retire(first!, payload: 1, at: 0, completed: finished)
        set.retire(lost, payload: 2, at: 0, completed: finished)
        set.retire(busy, payload: 3, at: 1, completed: finished)
        struct WeakReader { weak var value: Reader? }
        let released = WeakReader(value: first)
        first = nil
        #expect(released.value == nil)
        lost.lost = true
        set.pruneInactive()
        #expect(set.payloads == [3])
        #expect(set.deadline == 1.016)
        set.pollDue(at: 1.016) { _ in busy.done = true; return false }
        #expect(set.isEmpty)
        #expect(!GpuRetireState.shouldPollDroppedGpu(strongCount: 1, lost: false))
        #expect(!GpuRetireState.shouldPollDroppedGpu(strongCount: 3, lost: true))
        #expect(GpuRetireState.shouldPollDroppedGpu(strongCount: 2, lost: false))
    }

    #if canImport(Dispatch)
    private final class Submission: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var completed: Bool { lock.withLock { value } }
        func finish() { lock.withLock { value = true } }
    }
    private final class Lease: @unchecked Sendable {
        let released: DispatchSemaphore
        init(_ released: DispatchSemaphore) { self.released = released }
        deinit { released.signal() }
    }

    @Test func pendingResourcesOutliveTheRendererUntilCompletion() {
        let reader = Submission()
        let released = DispatchSemaphore(value: 0)
        var queue: WindowGpuRetirement<Lease>? = WindowGpuRetirement { object in
            (object as? Submission)?.completed != false
        }
        queue?.retire(reader, payload: Lease(released))
        queue = nil
        #expect(released.wait(timeout: .now()) == .timedOut)
        reader.finish()
        withExtendedLifetime(reader) {
            #expect(released.wait(timeout: .now() + 2) == .success)
        }
    }
    #endif

    #if canImport(Metal) && canImport(QuartzCore)
    @MainActor @Test func fullRestDoesNotWaitForAnInFlightSharedMetalQueue() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let gate = device.makeSharedEvent() else { return }
        let renderer = try MetalRenderer(device: device)
        let command = try #require(renderer.commandQueue.makeCommandBuffer())
        let box = RenderInstance(rect: SIMD4(0, 0, 12, 8), fill: SIMD4(0, 1, 0, 1))
        let first = try #require(renderer.uploader.ensureInstanceBuffer(device: device, instances: [box], readBy: command))
        command.encodeWaitForEvent(gate, value: 1)
        command.commit()
        let watchdog = DispatchWorkItem { gate.signaledValue = 1 }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: watchdog)
        defer { watchdog.cancel(); gate.signaledValue = 1 }
        renderer.giveBackForWindowRest(all: true)
        #expect(gate.signaledValue == 0)
        #expect(renderer.uploader.pendingRetirementCount == 1)
        let next = try #require(renderer.uploader.ensureInstanceBuffer(device: device, instances: [box]))
        #expect(first !== next)
        gate.signaledValue = 1
        command.waitUntilCompleted()
        #expect(renderer.uploader.pendingRetirementCount == 0)
    }
    #endif
}
