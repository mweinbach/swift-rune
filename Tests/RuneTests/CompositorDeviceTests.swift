import Foundation
import Testing
@testable import Rune

#if canImport(Metal)
import Metal
#endif

@Suite("Frame-scoped compositor device access")
@MainActor
struct CompositorDeviceTests {
    @Test func standaloneFramesHaveNoInventedAdapterAndExpire() {
        let runtime = Runtime<Void>(state: (), viewport: Vec2(20, 16), pixelScale: 1) { _, _ in el() }
        let frame = CompositorFrame(deviceKey: .next(), pixelSize: (20, 16), dt: 0, updateMilliseconds: 0,
                                    srgbBlend: false, runtime: runtime)
        #expect(frame.adapter() == nil)
        #expect(frame.instance() == nil)
        #expect(frame.pipelineCache() == nil)
        #expect(throws: CompositorError.effectPassUnavailable) { try frame.surfaceTexture(for: NativeSurface()) }
        frame.notePipelineCompiled()
        frame.endFrame()
        #expect(throws: CompositorError.expiredFrame) { try frame.surfaceTexture(for: NativeSurface()) }
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    private final class StageProbe: Compositor {
        typealias State = Void
        var window: [Bool] = []
        var stage: [Env?] = []
        func render(frame: CompositorFrame<Void>) {
            window.append(frame.runtime.systemDark)
            stage.append(frame.runtime.playgroundEnv())
            frame.drawUI()
        }
    }

    @Test func playgroundAppearanceIsLocalToTheStageDuringComposition() throws {
        guard let gpu = try? OffscreenGPURenderer() else { return }
        let size = Vec2(640, 240)
        let light = Env(systemDark: false, scale: 1)
        let dark = Env(systemDark: true, scale: 1)
        let stage = Playground<Void>().enabled(true)
            .story(Story(path: "Cards/Dot", { 0 }) { _, cx in
                text(cx.env().systemDark ? "Dark" : "Light").key("dot").mark(1)
            })
        let rt = App<Void>("Stage appearance", size: size, init: { () }) { _, _ in el() }
            .playground(stage).headlessRuntime(size: size, env: light)
        let probe = StageProbe()
        let compositor = AnyCompositor(probe)
        func draw() throws {
            let now = rt.currentTime + 1.0 / 60
            let frame = rt.renderFrame(at: now)
            _ = try gpu.renderOffscreen(frame, compositor: compositor, runtime: rt, at: now, dt: 1.0 / 60)
        }
        try draw()
        try rt.openPlayground(at: "Cards/Dot")
        #expect(rt.playgroundElement("dot")?.text == "Light")
        try draw()
        for expected in ["Dark", "Light"] {
            let r = try #require(rt.element(byKey: "playground-theme")).rect
            let point = Vec2(r[0] + r[2] / 2, r[1] + r[3] / 2)
            rt.pointerDown(at: point, at: rt.currentTime)
            rt.pointerUp(at: point, at: rt.currentTime)
            try draw()
            #expect(rt.playgroundElement("dot")?.text == expected)
        }
        rt.update { _, tx in tx.closePlayground() }
        try draw()
        #expect(probe.window == [false, false, false, false, false])
        #expect(probe.stage == [nil, light, dark, light, nil])
    }

    private final class Consumer: Compositor {
        typealias State = Void
        var retained: CompositorFrame<Void>?
        var error: (any Error)?
        let surface = NativeSurface()
        var uses = 0

        func render(frame: CompositorFrame<Void>) {
            do {
                retained = frame
                let adapter = try #require(frame.adapter())
                #expect(!adapter.device.isEmpty)
                let instance = try #require(frame.instance())
                switch instance {
                case .openGL(let target):
                    #expect(adapter.backend == .openGL || adapter.backend == .openGLES)
                    #expect(target.framebuffer == frame.openGL?.framebuffer)
                    #if os(Linux) && canImport(CRuneGL)
                    try checkWrite(frame, resolve: target.resolve)
                    #endif
                #if canImport(Metal)
                case let .metal(device, queue):
                    #expect(adapter.backend == .metal && adapter.device == device.name)
                    #expect(queue.device.registryID == device.registryID)
                #endif
                }
                if uses == 0 {
                    let empty = try frame.surfaceTexture(for: surface)
                    #expect(empty == nil)
                }
                try surface.pushBytes(.synthetic(width: 16, height: 8, index: 1), frameId: UInt64(uses + 1))
                let imported = try #require(try frame.surfaceTexture(for: surface))
                let same = try #require(try frame.surfaceTexture(for: surface))
                #expect(imported.frameId == UInt64(uses + 1))
                #expect(imported.revision == same.revision)
                #if canImport(Metal)
                #expect(!imported.planes.isEmpty)
                #expect(imported.texture === same.texture)
                #elseif canImport(CRuneGL)
                #expect(imported.glTextures?.texture != nil)
                #expect(imported.glTextures?.names == same.glTextures?.names)
                #endif
                uses += 1
                let scaled = try frame.paintAtScale(1).get()
                #expect(scaled.instances == frame.renderFrame?.instances)
                frame.drawUI()
            } catch { self.error = error }
        }

        #if os(Linux) && canImport(CRuneGL)
        private func checkWrite(_ frame: CompositorFrame<Void>, resolve: OpenGLCompositorTarget.ProcResolver) throws {
            typealias Names = @convention(c) (Int32, UnsafeMutablePointer<UInt32>) -> Void
            typealias Bind = @convention(c) (UInt32, UInt32) -> Void
            typealias Alloc = @convention(c) (UInt32, Int, UnsafeRawPointer?, UInt32) -> Void
            typealias Get = @convention(c) (UInt32, UnsafeMutablePointer<Int32>) -> Void
            typealias Map = @convention(c) (UInt32, Int, Int, UInt32) -> UnsafeMutableRawPointer?
            typealias Unmap = @convention(c) (UInt32) -> UInt8
            let gen = unsafeBitCast(try #require(resolve("glGenBuffers")), to: Names.self)
            let bind = unsafeBitCast(try #require(resolve("glBindBuffer")), to: Bind.self)
            let delete = unsafeBitCast(try #require(resolve("glDeleteBuffers")), to: Names.self)
            let alloc = unsafeBitCast(try #require(resolve("glBufferData")), to: Alloc.self)
            let get = unsafeBitCast(try #require(resolve("glGetIntegerv")), to: Get.self)
            let map = unsafeBitCast(try #require(resolve("glMapBufferRange")), to: Map.self)
            let unmap = unsafeBitCast(try #require(resolve("glUnmapBuffer")), to: Unmap.self)
            let target: UInt32 = 0x8f37
            var buffer: UInt32 = 0, initial: Int32 = 0, after: Int32 = 0
            get(target, &initial)
            gen(1, &buffer)
            defer {
                bind(target, UInt32(bitPattern: initial))
                delete(1, &buffer)
            }
            bind(target, buffer)
            var contents: UInt64 = 0
            alloc(target, 8, &contents, 0x88e8)
            bind(target, 0)
            var pattern: UInt32 = 0x3c43bfd2
            let ok = frame.writeBuffer(buffer, offset: 4, bytes: &pattern, length: 4)
            #expect(ok)
            let outside = frame.writeBuffer(buffer, offset: 5, bytes: &pattern, length: 4)
            #expect(!outside)
            get(target, &after)
            #expect(after == 0)
            bind(target, buffer)
            let bytes = try #require(map(target, 0, 8, 1))
            defer { _ = unmap(target) }
            #expect(bytes.load(as: UInt32.self) == 0)
            #expect(bytes.load(fromByteOffset: 4, as: UInt32.self) == pattern)
        }
        #endif
    }

    @Test func surfacePlanesAndWritesUseTheBorrowedDevice() throws {
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let consumer = Consumer()
        let runtime = Runtime<Void>(state: (), viewport: Vec2(32, 24), pixelScale: 1) { _, _ in el().sizeFull().bg(.white) }
        let compositor = AnyCompositor(consumer)
        for step in 0..<2 {
            let time = Double(step) / 60
            let frame = runtime.renderFrame(at: time)
            let (_, draws) = try renderer.renderOffscreen(frame, compositor: compositor, runtime: runtime, at: time, dt: 0)
            if let error = consumer.error { throw error }
            #expect(draws == 1)
            let ended = try #require(consumer.retained)
            #expect(ended.instance() == nil && ended.adapter() == nil)
            #expect(throws: CompositorError.expiredFrame) { try ended.surfaceTexture(for: consumer.surface) }
        }
        #expect(consumer.uses == 2)
    }
    #endif

    #if canImport(CRuneGL) && (os(Linux) || os(Android))
    @Test func compositorBinariesSurviveReopenAndCanBeInvalidatedIndependently() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let device = GLDeviceProgramCache(directory: root, key: Array(repeating: 2, count: 32), policy: .private)
        defer { device.coordinator.shutdownAndJoin() }
        let cache = CompositorPipelineCache(device)
        let code: [UInt8] = [9, 0, 5]
        let first = CompositorPipelineCache.Binary(format: 31, bytes: [1, 2])
        let second = CompositorPipelineCache.Binary(format: 32, bytes: [3])
        #expect(cache.binary(for: code) == nil)
        cache.store(first, for: code)
        cache.store(second, for: code + [1])
        cache.notePipelineCompiled()
        #expect(device.coordinator.waitForDrain(until: Date(timeIntervalSinceNow: 10)))
        device.requestRelease()
        #expect(!device.isOpen)
        #expect(cache.binary(for: code) == first)
        cache.store(nil, for: code)
        #expect(cache.binary(for: code) == nil)
        #expect(cache.binary(for: code + [1]) == second)
    }
    #endif
}
