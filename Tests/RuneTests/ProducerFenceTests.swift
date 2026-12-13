import Foundation
import Testing
@testable import Rune

#if canImport(Dispatch)
import Dispatch
#endif
#if os(Linux)
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
#endif

@Suite("Deferred producer fences")
struct ProducerFenceTests {
    @Test func strategyTable() {
        for hasFence in [true, false] {
            for signaled in [true, false] {
                for mode in [FenceWaitMode.gpuOrDefer, .deferUntilSignaled] {
                    for nativeWait in [true, false] {
                        let choice = FenceWaitStrategy.resolve(hasFence: hasFence, signaled: signaled,
                                                                mode: mode, supportsGPUWait: nativeWait)
                        if !hasFence || signaled { #expect(choice == .readyNow) }
                        else if mode == .gpuOrDefer && nativeWait { #expect(choice == .gpuWait) }
                        else { #expect(choice == .deferOffThread) }
                    }
                }
            }
        }
    }

    #if canImport(Dispatch)
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var status: Result<Bool, FrameError> = .success(false)
        private var counts = (wakes: 0, releases: 0)
        var wakes: Int { lock.withLock { counts.wakes } }
        var releases: Int { lock.withLock { counts.releases } }
        let signaled = DispatchSemaphore(value: 0)

        func probe() throws -> Bool { try lock.withLock { try status.get() } }
        func open() { lock.withLock { status = .success(true) } }
        func fail() { lock.withLock { status = .failure(.handleInspectionFailed("fence probe failed")) } }
        func wake() {
            lock.withLock { counts.wakes += 1 }
            signaled.signal()
        }
        func release() { lock.withLock { counts.releases += 1 } }
        func fence() -> ProducerFence { ProducerFence(value: 42) { try self.probe() } }
    }

    private func sample() throws -> Dmabuf {
        try Dmabuf(width: 2, height: 2, plane: DmabufPlane(fd: 0, stride: 8))
    }

    @Test func defersAndWakesExactlyOnceOutsideSurfaceLock() throws {
        let gate = Gate()
        let surface = NativeSurface()
        try surface.pushBytes(.synthetic(width: 2, height: 2, index: 0), frameId: 1)
        let previous = try #require(surface.renderSnapshot())
        let fence = gate.fence().withWaitMode(.deferUntilSignaled)
        try surface.pushGPUFrame(.fromDmabuf(sample()).withProducerFence(fence), frameId: 2)
        let before = surface.revision
        surface.setWaker { [weak surface] in
            _ = surface?.currentFrame()
            gate.wake()
        }
        #expect(surface.currentFrame()?.id == 2)
        for _ in 0..<10 {
            let fallback = surface.renderSnapshot { _ in
                Issue.record("deferred fences must not stall a GPU queue")
                return true
            }
            #expect(fallback?.revision == previous.revision)
            #expect(fallback?.frame.id == 1)
        }
        #expect(before == surface.revision)
        #expect(gate.wakes == 0)
        gate.open()
        #expect(gate.signaled.wait(timeout: .now() + 2) == .success)
        #expect(surface.revision > before)
        #expect(surface.renderSnapshot()?.frame.id == 2)
        #expect(gate.wakes == 1)
    }

    @Test func pendingProducerDoesNotBlockGPUWaitPath() throws {
        let surface = NativeSurface()
        let gate = Gate()
        try surface.pushGPUFrame(.fromDmabuf(sample()).withProducerFence(gate.fence()), frameId: 7)
        var waits: [UInt64] = []
        let snapshot = surface.renderSnapshot { fence in
            if let value = fence.value { waits.append(value) }
            return true
        }
        #expect(waits == [42])
        #expect(snapshot?.frame.id == 7)
        #expect(throws: NativeSurfaceError.self) { try snapshot?.frame.bytePlanes() }
        #expect(surface.renderSnapshot() == nil)
        surface.clear()
    }

    @Test func supersededFenceCannotPublishOrRetainSkippedFrame() throws {
        let gate = Gate()
        let surface = NativeSurface()
        try surface.pushGPUFrame(.fromDmabuf(sample()).withProducerFence(gate.fence())
            .onRelease { gate.release() }, frameId: 11)
        #expect(surface.renderSnapshot() == nil)
        try surface.pushBytes(.synthetic(width: 2, height: 2, index: 0), frameId: 11)
        #expect(gate.releases == 1)
        surface.setWaker { gate.wake() }
        let before = surface.revision
        gate.open()
        #expect(gate.signaled.wait(timeout: .now() + 0.03) == .timedOut)
        #expect(surface.revision == before)
        #expect(surface.renderSnapshot()?.frame.producerFence == nil)
    }

    @Test func aPollingFailureRecordsOneErrorAndWake() throws {
        let gate = Gate()
        let surface = NativeSurface()
        try surface.pushGPUFrame(.fromDmabuf(sample()).withProducerFence(gate.fence()), frameId: 1)
        surface.setWaker { gate.wake() }
        #expect(surface.renderSnapshot() == nil)
        gate.fail()
        #expect(gate.signaled.wait(timeout: .now() + 2) == .success)
        #expect(surface.lastError == "fence probe failed")
        #expect(surface.renderSnapshot() == nil)
        #expect(gate.wakes == 1)
    }

    @Test func shutdownCancelsNeverSignaledWatch() throws {
        let gate = Gate()
        weak var reference: NativeSurface?
        func run() throws {
            let surface = NativeSurface()
            reference = surface
            try surface.pushGPUFrame(.fromDmabuf(sample()).withProducerFence(gate.fence())
                .onRelease { gate.release() }, frameId: 1)
            #expect(surface.renderSnapshot() == nil)
        }
        try run()
        #expect(reference == nil)
        #expect(gate.releases == 1)
    }

    #if os(Linux)
    @Test func syncFilePollAndDescriptorOwnership() throws {
        var descriptors = [Int32](repeating: -1, count: 2)
        try #require(pipe(&descriptors) == 0)
        let (readFD, writeFD) = (descriptors[0], descriptors[1])
        defer { _ = close(writeFD) }
        let borrowed = try ProducerFence.fromSyncFile(borrowing: readFD)
        let gate = Gate()
        func run() throws {
            let fence = ProducerFence.fromSyncFile(readFD)
            #expect(fence.waitMode == .gpuOrDefer)
            #expect(fence.value == nil)
            #expect(fence.tryIsSignaled() == false)
            let gpu = try GPUFrame.fromDmabuf(sample()).withProducerFence(fence)
            guard case .dmabuf(let platform) = gpu.intoHandle() else {
                Issue.record("lost dmabuf handle")
                return
            }
            #expect(platform.hasProducerFence)
            let surface = NativeSurface()
            try surface.pushDmabuf(platform, frameId: 8)
            surface.setWaker { gate.wake() }
            #expect(surface.renderSnapshot() == nil)
            var byte: UInt8 = 1
            #expect(write(writeFD, &byte, 1) == 1)
            #expect(gate.signaled.wait(timeout: .now() + 2) == .success)
            #expect(fence.tryIsSignaled() == true)
            #expect(surface.renderSnapshot()?.frame.id == 8)
        }
        try run()
        #expect(fcntl(readFD, F_GETFD) == -1)
        #expect(borrowed.tryIsSignaled() == true)
        #expect(ProducerFence.fromSyncFile(-1).tryIsSignaled() == nil)
    }
    #endif
    #endif
}
