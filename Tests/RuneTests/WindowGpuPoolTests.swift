import Testing
@testable import Rune
#if os(Linux) && canImport(CRuneLinux)
import Foundation
import CRuneLinux
#endif

@Suite("Window renderer parking")
struct WindowGpuPoolTests {
    private let gpu = DisplayGpuAdapter(backend: .openGL, device: "display renderer")
    private let second = DisplayGpuAdapter(backend: .openGL, device: "another adapter")

    @Test func parkRequiresHealthySiblingAndMatchingPool() throws {
        var pool = WindowGpuPool()
        let key = DeviceKey.next(), other = DeviceKey.next()
        let tracker = GpuDeviceTracker(), sibling = GpuDeviceTracker()
        pool.attach(key, adapter: gpu, tracker: tracker)
        #expect(pool.mayPark(key, allow: true, supported: true, terminal: false) == nil)
        pool.attach(other, adapter: gpu, tracker: sibling)
        #expect(pool.mayPark(key, allow: false, supported: true, terminal: false) == nil)
        #expect(pool.mayPark(key, allow: true, supported: false, terminal: false) == nil)
        #expect(pool.mayPark(key, allow: true, supported: true, terminal: true) == nil)
        let ticket = try #require(pool.mayPark(key, allow: true, supported: true, terminal: false))
        pool.detach(key)
        #expect(pool.canResume(ticket, tracker: tracker))
        #expect(pool.mayPark(other, allow: true, supported: true, terminal: false) == nil)
        sibling.markLost(reason: "removal")
        #expect(!pool.canResume(ticket, tracker: tracker))
        pool.detach(other)
        #expect(pool.current == nil)
    }

    @Test func lossAndRotationInvalidateStaleTicketsWithoutEvictingTheReplacement() throws {
        var pool = WindowGpuPool()
        let one = GpuDeviceTracker(), two = GpuDeviceTracker(), three = GpuDeviceTracker()
        let a = DeviceKey.next(), b = DeviceKey.next(), c = DeviceKey.next()
        pool.attach(a, adapter: gpu, tracker: one)
        pool.attach(b, adapter: gpu, tracker: two)
        let old = try #require(pool.mayPark(a, allow: true, supported: true, terminal: false))
        one.markLost(reason: "window loss")
        #expect(pool.mayPark(a, allow: true, supported: true, terminal: false) == nil)
        #expect(!pool.canResume(old, tracker: one))
        pool.attach(c, adapter: second, tracker: three)
        #expect(pool.mayPark(b, allow: true, supported: true, terminal: false) == nil)
        let active = try #require(pool.current)
        #expect(active !== old)
        pool.detach(a)
        pool.detach(b)
        #expect(pool.current === active)
        #expect(!pool.canResume(old, tracker: two))
        pool.invalidate()
        #expect(!pool.canResume(active, tracker: three))
        pool.attach(c, adapter: second, tracker: three)
        #expect(pool.current !== active)
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @MainActor @Test func parkedRendererReuploadsTexturesWithoutChangingDevice() throws {
        let color = [UInt8](arrayLiteral: 20, 180, 90, 255)
        let pixels = Pixels.fromRGBA(width: 4, height: 4, rgba: Array(repeating: color, count: 16).flatMap { $0 })
        let runtime = Runtime(state: pixels, viewport: Vec2(16, 16), pixelScale: 1) { value, _ in
            el().size(16, 16).pixels(value)
        }
        let first = runtime.renderFrame(at: 0)
        try withTestGLTarget { gl, draw in
            let key = gl.compositorDeviceKey
            let before = try draw(16, 16) { try gl.draw(first) }
            _ = try draw(16, 16) { try gl.draw(first) }
            #expect(gl.gpuResourceUsage()[.imageAtlas].bytes > 0)
            gl.clearForPark()
            #expect(gl.retainedDamageResidency() == nil)
            #expect(gl.gpuResourceUsage()[.imageAtlas].bytes == 0)
            #expect(gl.compositorDeviceKey == key)
            runtime.clearGpuLoss(gl, handle: nil, lostEpoch: nil)
            let next = runtime.renderFrame(at: 0.01)
            let after = try draw(16, 16) { try gl.draw(next) }
            #expect(gl.gpuResourceUsage()[.imageAtlas].bytes > 0)
            #expect(after.rgba == before.rgba)
        }
    }
    #endif

    #if os(Linux) && canImport(CRuneLinux)
    private static var native: Bool { ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1" }

    @MainActor @Test(.enabled(if: Self.native))
    func hiddenRendererReopensOnlyWhileItsSiblingIsAlive() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        func session() throws -> LinuxWindowSession<Int> {
            let app = App(title: "Renderer parking", size: Vec2(128, 80), state: 0) { _, _ in
                el().sizeFull().bg(.black)
            }.cpuFirst(.off).releaseGpuWhenClosed().keepRunning()
            return try LinuxWindowSession(app: app, parsed: ToolingArgs())
        }
        let front = try session()
        defer { front.finish() }
        let sibling = try session()
        defer { sibling.finish() }
        front.start()
        sibling.start()

        func pump(sourceLocation: SourceLocation = #_sourceLocation, _ until: () -> Bool) throws {
            let deadline = ProcessInfo.processInfo.systemUptime + 6
            repeat {
                var event = RuneLinuxEvent()
                let result = rune_linux_next_event(5, &event)
                defer { if result == 1 { rune_linux_free(event.text) } }
                for session in [front, sibling] {
                    let redraw = result == 1 && event.windowID == rune_linux_id(session.window)
                        && session.handleNativeEvent(event)
                    _ = try session.turn(redraw: redraw)
                    session.reconcileParkedGpu()
                }
            } while !until() && ProcessInfo.processInfo.systemUptime < deadline
            try #require(until(), sourceLocation: sourceLocation)
        }

        try pump { !front.firstFrame && !sibling.firstFrame }
        let original = try #require(front.renderer).compositorDeviceKey
        front.applyHandle(.hide)
        try pump { front.renderer == nil }
        front.applyHandle(.show)
        try pump { front.renderer != nil }
        #expect(front.renderer?.compositorDeviceKey == original)
        front.applyHandle(.hide)
        sibling.applyHandle(.hide)
        try #require(front.renderer == nil && sibling.renderer == nil)
        try #require(!rune_linux_is_shown(front.window) && !rune_linux_is_shown(sibling.window))
        try pump { front.renderer == nil && sibling.renderer == nil }
        front.applyHandle(.show)
        try pump { front.renderer != nil }
        #expect(front.renderer?.compositorDeviceKey != original)
    }
    #endif
}
