#if canImport(Metal) && canImport(QuartzCore)
import Dispatch
import Foundation
import Metal
import Testing
@testable import Rune

@Suite("Prewarmed Metal windows", .serialized)
struct MetalWindowPrewarmTests {
    @Test func compiledRendererTransfersOnceWithTheSameLeaseAndDeviceKey() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let slot = PrewarmSlot()
        defer { _ = slot.shutdown(timeout: 15) }
        slot.start(device: device)
        let ready = try #require(slot.take())
        let handle = ready.gpuHandle()
        let renderer = try #require(ready.takeRenderer())
        #expect(renderer.hasCompiledExtendedShaders)
        #expect(renderer.commandQueue === ready.commandQueue)
        #expect(renderer.deviceKey == handle.key)
        #expect(renderer.gpuHandle()?.key == handle.key)
        #expect(ready.takeRenderer() == nil)
        #expect(!handle.isLost)
    }

    @Test func childSharesDeviceQueueAndLifetimeButHasIndependentRenderState() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let parent = try MetalRenderer(device: device)
        let child = try parent.makeSurfaceRenderer()
        #expect(parent !== child)
        #expect(parent.commandQueue === child.commandQueue)
        #expect(parent.gpuTracker === child.gpuTracker)
        #expect(parent.deviceKey == child.deviceKey)
        #expect(parent.renderEngine !== child.renderEngine)
        parent.detachGpu()
        #expect(parent.gpuHandle() == nil)
        #expect(child.gpuHandle()?.isLost == false)
        #expect(throws: MetalRenderer.RendererError.self) { _ = try parent.makeSurfaceRenderer() }
    }

    @Test func boundedShutdownRefusesEarlyReopenWhileCallbacksDrain() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let coordinator = WarmGpuCoordinator()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        defer {
            release.signal()
            _ = coordinator.shutdownPrewarm(timeout: 15)
        }
        coordinator.warmGpuWith(device: device, emitEvents: false) { ready in
            #expect(ready?.isAlive == true)
            entered.signal()
            #expect(release.wait(timeout: .now() + 30) == .success)
        }
        try #require(entered.wait(timeout: .now() + 30) == .success)
        #expect(coordinator.shutdownPrewarm(timeout: 0) == .timedOut(remaining: 1))
        #expect(coordinator.surfaceGpu() == nil)
        coordinator.reopenPrewarm()
        #expect(coordinator.slot.isShutDown)
        release.signal()
        #expect(coordinator.shutdownPrewarm(timeout: 15) == .drained)
        coordinator.reopenPrewarm()
        #expect(!coordinator.slot.isShutDown)
    }

    @Test func parkedPayloadIsExclusiveAndExpiresEvenWithoutAConsumer() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let queue = try #require(device.makeCommandQueue())
        let coordinator = WarmGpuCoordinator()
        defer { _ = coordinator.shutdownPrewarm(timeout: 5) }
        func make() -> WarmedGpuHandle {
            WarmedGpuHandle(device: device, commandQueue: queue, tracker: GpuDeviceTracker(device: device))
        }
        let first = make()
        let replacement = make()
        coordinator.parkGpu(first)
        coordinator.parkGpu(replacement)
        #expect(coordinator.surfaceGpu() === first)
        func lendBriefly() -> GpuHandle {
            let entry = make()
            coordinator.parkGpu(entry, linger: 0.01)
            return entry.gpuHandle()
        }
        let loan = lendBriefly()
        let end = ProcessInfo.processInfo.systemUptime + 3
        while !loan.isLost && ProcessInfo.processInfo.systemUptime < end {
            Thread.sleep(forTimeInterval: 0.005)
        }
        #expect(loan.isLost)
    }
}
#endif
