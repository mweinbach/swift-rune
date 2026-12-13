import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("In-canvas window hosting and browser input")
struct InCanvasManagerTests {
    private final class Wakes: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func wake() { lock.withLock { count += 1 } }
    }

    private func window(_ key: String, size: Vec2 = Vec2(300, 200)) -> AppWindowSpec<Int> {
        AppWindowSpec(key: key, app: AppSpec(size: size, state: 7) { _, _ in
            el().sizeFull().bg(.white).onPress { s, _ in s += 1 }
        })
    }

    private func manager(_ wakes: Wakes = Wakes(), scale: Float = 1) -> InCanvasManager {
        InCanvasManager(size: Vec2(800, 600), scale: scale, dark: true, waker: Waker { wakes.wake() })
    }

    @Test func restoredGpuUpdatesGlyphGlidingInThePrimaryAndChildCanvas() throws {
        try RuneMultiWindow.withOpenedScope {
            let host = WebAppHost(spec: AppSpec(size: Vec2(800, 600), state: 0) { _, _ in el().sizeFull() })
            let session = WebBrowserSession(host)
            let canvas = manager()
            defer { canvas.shutdown() }
            host.inCanvas = canvas
            let override = GpuPresentPolicy.parseOutlineGlideOverride(
                ProcessInfo.processInfo.environment[GpuPresentPolicy.outlineGlideEnv])
            session.installGPUAdapter(Data(#"{"api":"WebGL 2","renderer":"ANGLE (Intel HD Graphics)","vendor":"Intel"}"#.utf8))
            #expect(host.runtime.outlineGliding() == (override ?? false))
            _ = RuneMultiWindow.openWindow(window("late"))
            _ = canvas.drainAll()
            let child = try #require(canvas.slots.values.first?.child as? InCanvasClient<Int>)
            _ = try host.renderGPUFrame(at: 0)
            #expect(child.host.runtime.outlineGliding() == (override ?? false))

            session.changeGPUDevice(restored: false)
            session.installGPUAdapter(Data(#"{"api":"WebGPU","renderer":"NVIDIA RTX","software":false}"#.utf8))
            session.changeGPUDevice(restored: true)
            _ = try host.renderGPUFrame(at: 0.1)
            let nvidia = GpuFallbackCandidate.forDriver(backend: "WebGPU", device: "NVIDIA RTX", vendor: nil)
            let enabled = GpuPresentPolicy.outlineGlidingForAdapter(nvidia)
            #expect(host.runtime.outlineGliding() == enabled)
            #expect(child.host.runtime.outlineGliding() == enabled)
            for info in [#"{"api":"WebGPU","renderer":"Unknown","software":true}"#,
                         #"{"api":"WebGL 2","renderer":"Adreno 740"}"#,
                         #"{"api":"WebGPU","renderer":"SwiftShader Device"}"#] {
                host.runtime.setOutlineGliding(!(override ?? false))
                session.installGPUAdapter(Data(info.utf8))
                #expect(host.runtime.outlineGliding() == (override ?? false))
            }
        }
    }

    @Test func placementCaptureFocusAndDynamicHandles() throws {
        try RuneMultiWindow.withOpenedScope {
            let wakes = Wakes()
            let canvas = manager(wakes, scale: 2)
            defer { canvas.shutdown() }
            let first = RuneMultiWindow.openWindow(window("first").logicalPosition((40, 60)))
            let second = RuneMultiWindow.openWindow(window("second").logicalPosition((120, 100)))
            let result = canvas.drainAll()
            #expect(result.changed && !result.primaryFocused)
            #expect(canvas.visibleWindowKeys == ["first", "second"])
            #expect(canvas.focusedKey == "second")
            #expect(!first.isReady)
            try canvas.stepAll(at: 0, srgbBlend: true, gpu: false)
            canvas.markPresented()
            #expect(first.isReady)
            #expect(first.scale() == 2)
            let placement = try #require(first.placement())
            #expect(placement.position == (80, 120))
            #expect(placement.contentPosition == (80, 176))
            #expect(placement.contentSize == (600, 400))
            #expect(first.outerSize()?.0 == 300)
            #expect(first.outerSize()?.1 == 228)
            #expect(canvas.pointer(.started, point: Vec2(50, 120)))
            #expect(canvas.visibleWindowKeys == ["second", "first"])
            #expect(canvas.focusedKey == "first")
            #expect(canvas.pointer(.moved, point: Vec2(700, 550)))
            #expect(canvas.pointer(.ended, point: Vec2(700, 550)))
            #expect(!canvas.pointer(.started, point: Vec2(700, 550)))
            #expect(canvas.primaryFocused)
            let count = wakes.value
            second.setLogicalPosition((250, 180))
            #expect(wakes.value > count)
            canvas.drainAll()
            let moved = try #require(second.placement())
            #expect(moved.position == (500, 360))
            first.close()
            canvas.drainAll()
            #expect(first.isClosed)
            #expect(first.placement() == nil && first.scale() == nil)
            #expect(canvas.visibleWindowKeys == ["second"])
        }
    }

    @Test func duplicateAndEmptyKeysHaveIndependentFailureAndLateRequestsAreRetired() {
        RuneMultiWindow.withOpenedScope {
            let canvas = manager()
            defer { canvas.shutdown() }
            let invalid = ["", "main"].map { RuneMultiWindow.openWindow(window($0)) }
            let live = RuneMultiWindow.openWindow(window("settings"))
            let duplicate = RuneMultiWindow.openWindow(window("settings"))
            canvas.drainAll()
            for handle in invalid + [duplicate] {
                #expect(handle.isClosed)
                #expect(handle.failure() != nil)
            }
            #expect(!live.isClosed && live.failure() == nil)
            live.close()
            canvas.drainAll()
            let replacement = RuneMultiWindow.openWindow(window("settings"))
            live.hide()
            live.close()
            canvas.drainAll()
            #expect(canvas.visibleWindowKeys == ["settings"] && replacement.isVisible)
        }
    }

    @Test func userCloseHonorsDeferAndProgrammaticCloseBypassesOnlyTheRequest() throws {
        let canvas = manager()
        var requests = 0, closes = 0
        var spec = window("confirm").logicalPosition((100, 100))
        spec.onCloseRequest = { _, _ in requests += 1; return .defer }
        spec.onClose = { _, _ in closes += 1; return true }
        let item = AnyWindowSpec(spec)
        let slot = try #require(canvas.open(item))
        let outer = try #require(canvas.windowFrame("confirm"))
        let close = try #require(canvas.slots[slot]?.metrics.closeButton(in: outer))
        let p = Vec2(close.x + close.width / 2, close.y + close.height / 2)
        canvas.pointer(.started, point: p)
        canvas.pointer(.ended, point: p)
        #expect(!item.handle.isClosed && requests == 1 && closes == 0)
        item.handle.close()
        canvas.drainAll()
        #expect(item.handle.isClosed && requests == 1 && closes == 1)
        canvas.shutdown()
    }

    @Test func secondaryCloseRetainsStateAndReadinessRequiresSuccessfulSubmission() throws {
        var main = App("Main", size: Vec2(700, 450), init: { 0 }, view: { _, _ in el().sizeFull().bg(.black) })
        var ready = 0
        let (app, handle) = main.window(window("inspector").onReady { _ in ready += 1 })
        try WebAppValidation.validate(main)
        let host = WebAppHost(app: main)
        defer { host.shutdownInCanvas() }
        let session = WebBrowserSession(host)
        session.enableGPUPose()
        app.update { state, _ in state = 42 }
        let first = try #require(try session.renderFrame(at: 0, force: true))
        #expect(first.residentTracker == nil && !handle.isReady)
        session.finishGPU(false)
        #expect(!handle.isReady)
        _ = try #require(try session.renderFrame(at: 0.05, force: true))
        session.finishGPU(true)
        #expect(handle.isReady)
        _ = MainQueueDispatcher.shared.drain()
        #expect(ready == 1)
        handle.close()
        let manager = try #require(host.inCanvas)
        manager.drainAll()
        #expect(!handle.isClosed && !handle.isVisible && !handle.isReady)
        #expect(manager.visibleWindowKeys.isEmpty)
        var value = 0
        app.update { state, _ in value = state }
        handle.open()
        manager.drainAll()
        #expect(manager.visibleWindowKeys == ["inspector"])
        #expect(value == 42)
        _ = try #require(try session.renderFrame(at: 0.1, force: true))
        session.finishGPU(true)
        _ = MainQueueDispatcher.shared.drain()
        #expect(ready == 1 && handle.isReady)
    }

    @Test func zBandsResizeAndLogicalDelivery() throws {
        let canvas = manager()
        defer { canvas.shutdown() }
        var pin = window("pinned")
        pin.options.alwaysOnTop = true
        let normal = AnyWindowSpec(window("normal").logicalPosition((80, 80)))
        let pinned = AnyWindowSpec(pin)
        let low = try #require(canvas.open(normal))
        let high = try #require(canvas.open(pinned))
        let spec = OverlaySpec(name: "hud", size: Vec2(120, 40), makeState: { 0 }) { _, _ in el() }
        let handle = OverlayHandle(configured: ConfiguredOverlay(spec: spec), inCanvas: true)
        let top = canvas.addOverlay(handle)
        handle.show()
        canvas.drainAll(primaryFocus: (1, "normal"))
        #expect(canvas.focusedKey == "normal")
        #expect(canvas.zOrder == [low, high, top])
        normal.handle.setResizeAnchor(.bottomRight)
        normal.handle.resizeInstant((200, 140))
        canvas.drainAll()
        let resized = try #require(canvas.windowFrame("normal"))
        #expect(resized == .fromXYWH(180, 140, 200, 168))
        try pinned.handle.setClickThrough(true)
        canvas.drainAll()
        #expect(canvas.hitTest(Vec2(230, 182))?.id == low)
        canvas.setCanvasSize(Vec2(170, 120), scale: 2)
        let kept = try #require(canvas.windowFrame("normal"))
        #expect(kept.x <= 122 && kept.y <= 92)
        #expect(normal.handle.scale() == 2)
    }

    private struct HUD {
        var availability: OverlayAvailability?
        var outside = 0
        var presented = 0
        var keyPresses = 0
    }

    @Test func pointerOverlayHonorsEdgePolicyOnMountChangeAndCanvasResize() throws {
        let canvas = manager(scale: 2)
        defer { canvas.shutdown() }
        canvas.lastPointer = Vec2(790, 590)
        var options = OverlayOptions()
        options.placement = .atPointer(offset: Vec2(5, 5))
        let spec = OverlaySpec(name: "tip", size: Vec2(100, 50), options: options,
                               makeState: { 0 }) { _, _ in el().sizeFull() }.pointerEdge(.flip)
        let handle = OverlayHandle(configured: ConfiguredOverlay(spec: spec), inCanvas: true)
        let id = canvas.addOverlay(handle)
        handle.show()
        canvas.drainAll()
        let slot = try #require(canvas.slots[id])
        #expect(slot.outer == .fromXYWH(685, 535, 100, 50))
        handle.setPointerEdge(.allowOverflow)
        canvas.drainAll()
        #expect(slot.outer == .fromXYWH(795, 595, 100, 50))
        canvas.setCanvasSize(Vec2(780, 580), scale: 1.25)
        canvas.drainAll()
        #expect(slot.outer == .fromXYWH(785, 585, 100, 50))
        handle.setPointerEdge(.clamp)
        canvas.drainAll()
        #expect(slot.outer == .fromXYWH(680, 530, 100, 50))
    }

    @Test func overlayPlacementRegionsOutsidePressKeyboardAndHiddenCallbacks() throws {
        var options = OverlayOptions()
        options.input = .regions
        options.keyPolicy = .onDemand
        var configured = ConfiguredOverlay(spec: OverlaySpec(name: "capsule", size: Vec2(200, 60),
            edge: .bottom, margin: 20, align: .center, options: options, makeState: { HUD() }) { _, _ in
            el().size(200, 60).child(el().size(50, 60).hit())
        })
        configured.onAvailability = { state, availability, _ in state.availability = availability }
        configured.onOutsidePress = { state, _, _ in state.outside += 1 }
        configured.onKey = { state, _, _ in state.keyPresses += 1; return true }
        let canvas = manager()
        let handle = OverlayHandle(configured: configured, inCanvas: true)
        let id = canvas.addOverlay(handle)
        #expect(handle.availability == .available && !canvas.hasVisible)
        handle.show()
        handle.afterPresented { state, outcome, _ in
            if case .presented = outcome { state.presented += 1 }
        }
        canvas.drainAll()
        try canvas.stepAll(at: 0, srgbBlend: true, gpu: false)
        canvas.markPresented()
        #expect(canvas.hitTest(Vec2(320, 540))?.id == id)
        #expect(canvas.hitTest(Vec2(420, 540)) == nil)
        canvas.pointer(.started, point: Vec2(10, 10))
        handle.requestKeys()
        canvas.drainAll()
        #expect(canvas.focused == id)
        #expect(canvas.key(code: "Enter", key: "Enter", at: 0.1) == true)
        let value = handle.readState { $0 }
        #expect(value.availability == .available && value.outside == 1)
        #expect(value.presented == 1 && value.keyPresses == 1)
        handle.releaseKeys()
        canvas.drainAll()
        #expect(canvas.primaryFocused)
        let wake = Wakes()
        handle.afterHidden { wake.wake() }
        handle.hide()
        canvas.drainAll()
        #expect(!canvas.hasVisible && wake.value == 1)
        handle.close()
        canvas.drainAll()
        #expect(canvas.slots[id] == nil)
        canvas.shutdown()
    }

    @Test func CPUAndReferenceCompositeOpaqueChildOverPrimaryAtItsOwnOrigin() throws {
        var main = App("CPU", size: Vec2(160, 120), init: { 0 }, view: { _, _ in el().sizeFull().bg(.black) })
        var spec = window("small", size: Vec2(64, 32)).logicalPosition((40, 32))
        spec.options.minSize = Vec2(1, 1)
        spec.options.borderless = true
        spec.options.hasShadow = false
        let (_, handle) = main.window(spec)
        let host = WebAppHost(app: main)
        defer { host.shutdownInCanvas() }
        let session = WebBrowserSession(host)
        let cpu = try #require(try session.cpuFrame(at: 0, force: true))
        #expect(handle.isReady && !cpu.blockedOnGPU)
        #expect(cpu.rects == [[0, 0, 160, 120]])
        let line = UnsafeMutableRawPointer.allocate(byteCount: 640, alignment: 16)
        defer { line.deallocate() }
        let count = cpu.copyRGBA(rect: 0, row: 50, count: 1) { _ in line }
        #expect(count == 640)
        #expect(line.load(fromByteOffset: 5 * 4, as: UInt32.self) == 0xff00_0000)
        #expect(line.load(fromByteOffset: 70 * 4, as: UInt32.self) == 0xffff_ffff)
        let ref = try host.renderFrame(at: 0.1)
        let offset = (50 * ref.width + 70) * 4
        #expect(Array(ref.rgba[offset..<(offset + 4)]) == [255, 255, 255, 255])
    }
}
