#if !os(WASI)
import Foundation
import Dispatch
import Testing
@testable import Rune

@Suite("Android GPU and renderer prewarm")
struct AndroidPrewarmTests {
    private typealias Slot = AndroidPrewarmSlot<Int, String>

    private final class Box<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T
        init(_ value: T) { self.value = value }
        func update(_ body: (inout T) -> Void) { lock.withLock { body(&value) } }
        func snapshot() -> T { lock.withLock { value } }
    }

    private enum Failure: Error { case failed }

    @Test func idleAndFailedSpawnDoNotBlockOrRestart() {
        let slot = Slot()
        slot.waitGPU()
        #expect(slot.take(format: .rgba8Unorm) { _ in true } == nil)
        #expect(slot.beginStart())
        #expect(!slot.beginStart())
        slot.spawnFailed()
        slot.waitGPU()
        #expect(slot.take(format: .rgba8Unorm) { _ in true } == nil)
        #expect(!slot.beginStart())
        let unused = Slot()
        unused.discard()
        #expect(!unused.beginStart())
    }

    @Test func concurrentStartHasOneWinner() {
        let slot = Slot()
        let wins = Box(0)
        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            if slot.beginStart() { wins.update { $0 += 1 } }
        }
        #expect(wins.snapshot() == 1)
        slot.discard()
    }

    private func ready() -> Slot {
        let slot = Slot()
        #expect(slot.beginStart())
        slot.runWorker(buildGPU: { 17 }) { gpu, format in
            #expect(gpu == 17)
            #expect(format == .rgba8Unorm)
            return "renderer"
        }
        return slot
    }

    @Test func transfersMatchingRendererExactlyOnce() {
        let slot = ready()
        #expect(slot.take(format: .rgba8Unorm) { $0 == 17 } == "renderer")
        #expect(slot.take(format: .rgba8Unorm) { _ in true } == nil)
    }

    @Test func readyMismatchesAndDeviceLossRetireRenderer() {
        let format = ready()
        #expect(format.take(format: .bgra8Unorm) { _ in true } == nil)
        #expect(format.take(format: .rgba8Unorm) { _ in true } == nil)
        let device = ready()
        #expect(device.take(format: .rgba8Unorm) { $0 == 18 } == nil)
        #expect(device.take(format: .rgba8Unorm) { _ in true } == nil)
        let lost = ready()
        lost.discard()
        #expect(lost.take(format: .rgba8Unorm) { _ in true } == nil)
    }

    @Test func takesInFlightRendererAfterGPUBecomesAvailable() {
        let slot = Slot()
        let checked = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let observed = Box<String?>(nil)
        #expect(slot.beginStart())
        Thread.detachNewThread {
            slot.waitGPU()
            let renderer = slot.take(format: .rgba8Unorm) { gpu in
                checked.signal()
                return gpu == 22
            }
            observed.update { $0 = renderer }
            finished.signal()
        }
        slot.runWorker(buildGPU: { 22 }) { _, _ in
            #expect(checked.wait(timeout: .now() + 5) == .success)
            #expect(finished.wait(timeout: .now()) == .timedOut)
            return "warm"
        }
        #expect(finished.wait(timeout: .now() + 5) == .success)
        #expect(observed.snapshot() == "warm")
    }

    @Test func mismatchDoesNotWaitForRendererAndLateResultsAreRetired() {
        for rejectDevice in [false, true] {
            let slot = Slot()
            let entered = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let done = DispatchSemaphore(value: 0)
            #expect(slot.beginStart())
            Thread.detachNewThread {
                slot.runWorker(buildGPU: { 1 }) { _, _ in
                    entered.signal()
                    #expect(release.wait(timeout: .now() + 5) == .success)
                    return "late"
                }
                done.signal()
            }
            #expect(entered.wait(timeout: .now() + 5) == .success)
            #expect(slot.take(format: rejectDevice ? .rgba8Unorm : .rgba16Float) { _ in !rejectDevice } == nil)
            release.signal()
            #expect(done.wait(timeout: .now() + 5) == .success)
            #expect(slot.take(format: .rgba8Unorm) { _ in true } == nil)
        }
    }

    @Test func discardOrWrongFormatDuringDeviceSetupSkipsShaderWork() {
        for discard in [false, true] {
            let slot = Slot()
            #expect(slot.beginStart())
            slot.runWorker(buildGPU: {
                if discard {
                    slot.discard()
                } else {
                    #expect(slot.take(format: .rgba16Float) { _ in true } == nil)
                }
                return 1
            }, buildRenderer: { _, _ in
                Issue.record("renderer started after cancellation")
                return nil
            })
            slot.waitGPU()
            #expect(slot.take(format: .rgba8Unorm) { _ in true } == nil)
        }
    }

    @Test func deviceAndRendererFailuresWakeBlockedConsumers() {
        for mode in 0..<5 {
            let slot = Slot()
            let done = DispatchSemaphore(value: 0)
            #expect(slot.beginStart())
            Thread.detachNewThread {
                slot.waitGPU()
                #expect(slot.take(format: .rgba8Unorm) { _ in true } == nil)
                done.signal()
            }
            if mode == 0 {
                slot.spawnFailed()
            } else {
                slot.runWorker(buildGPU: {
                    if mode == 1 { throw Failure.failed }
                    return mode == 2 ? nil : 9
                }, buildRenderer: { _, _ in
                    if mode == 3 { throw Failure.failed }
                    return nil
                })
            }
            #expect(done.wait(timeout: .now() + 5) == .success)
        }
    }

    @Test func selectsSingleMatchingBackendAndFallsBackAfterFailure() {
        var probes: [GpuBackend] = []
        let result = AndroidPrewarm.select(backends: [[], [.auto], [.vulkan, .gl], [.vulkan], [.gl]]) { backend in
            probes.append(backend)
            return (backend, GpuBackend.gl)
        }
        #expect(result == .gl)
        #expect(probes == [.vulkan, .gl])
        let fallback = AndroidPrewarm.select(backends: [[.vulkan], [.gl]]) { backend in
            if backend == .vulkan { throw Failure.failed }
            return (1, backend)
        }
        #expect(fallback == 1)
    }

    @Test func cpuOnlyAndSharedGPUPreventPrewarm() {
        #expect(AndroidPrewarm.shouldStart(cpuFirst: .auto, override: nil, hasGPU: false))
        #expect(AndroidPrewarm.shouldStart(cpuFirst: .gpu, override: nil, hasGPU: false))
        #expect(!AndroidPrewarm.shouldStart(cpuFirst: .gpu, override: "only", hasGPU: false))
        #expect(AndroidPrewarm.shouldStart(cpuFirst: .gpu, override: "unrecognized", hasGPU: false))
        #expect(!AndroidPrewarm.shouldStart(cpuFirst: .gpu, override: nil, hasGPU: true))
        for value in ["gpu", "prefer-gpu"] {
            #expect(AndroidPrewarm.shouldStart(cpuFirst: .only, override: value, hasGPU: false))
            #expect(!AndroidPrewarm.shouldStart(cpuFirst: .only, override: value, hasGPU: true))
        }
        #expect(AndroidPrewarm.shouldStart(cpuFirst: .only, override: "off", hasGPU: false))
        #expect(!AndroidPrewarm.shouldStart(cpuFirst: .off, override: "only", hasGPU: false))
        #expect(!AndroidPrewarm.shouldStart(cpuFirst: .only, override: "invalid", hasGPU: false))
        #expect(!AndroidPrewarm.shouldStart(cpuFirst: .auto, override: nil, hasGPU: true))
    }

    @MainActor @Test func multipleWindowPrewarmRequiresOneEligibleSpec() {
        func window(_ key: String, _ mode: CpuFirst) -> AnyWindowSpec {
            let spec = AppWindowSpec(key: key, app: AppSpec(size: Vec2(300, 200), state: 0) { _, _ in el() })
            return AnyWindowSpec(spec.cpuFirst(mode))
        }
        let only = window("cpu", .only)
        let auto = window("auto", .auto)
        let gpu = window("graphics", .gpu)
        #expect(!AndroidPrewarm.shouldStart(specs: [], override: nil))
        #expect(AndroidPrewarm.shouldStart(specs: [gpu], override: nil))
        #expect(AndroidPrewarm.shouldStart(specs: [only, only], override: "gpu"))
        #expect(!AndroidPrewarm.shouldStart(specs: [gpu], override: "only"))
        #expect(!AndroidPrewarm.shouldStart(specs: [only, only], override: nil))
        #expect(AndroidPrewarm.shouldStart(specs: [only, auto], override: nil))
        #expect(!AndroidPrewarm.shouldStart(specs: [only, auto], override: "only"))
        #expect(AndroidPrewarm.shouldStart(specs: [only], override: "auto"))
    }

    @Test func recoveryRetriesOnlyPreviouslyPresentedLostDevices() {
        let choices: [GpuBackend] = [.vulkan, .gl]
        for lost in [false, true] {
            for presented in [false, true] {
                let recovering = lost && presented
                #expect(AndroidPrewarm.recoveryBackends(
                    choices, current: .vulkan, alreadyLost: lost, hasPresented: presented
                ) == (recovering ? choices : [.gl]))
                #expect(AndroidPrewarm.recoveryBackends(
                    choices, current: .gl, alreadyLost: lost, hasPresented: presented
                ) == (recovering ? [.gl] : []))
            }
        }
        #expect(AndroidPrewarm.recoveryBackends(choices, current: .metal, alreadyLost: true, hasPresented: true).isEmpty)
    }
}
#endif
