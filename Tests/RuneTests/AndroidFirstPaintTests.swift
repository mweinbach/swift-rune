import Testing
@testable import Rune

@Suite("Android first paint and native surface recovery")
struct AndroidFirstPaintTests {
    private let create = AndroidMachineEvent.surfaceCreated(widthPx: 1080, heightPx: 2400, scale: 3, dark: true)

    @discardableResult
    private func step(_ state: inout AndroidMachineState, _ event: AndroidMachineEvent) -> [AndroidMachineEffect] {
        AndroidMachine.step(&state, event: event).array
    }

    @Test(arguments: [false, true])
    func missedFirstFramesAreBoundedEvenWithPendingWork(animating: Bool) {
        var state = AndroidMachineState(resumed: true)
        let created = step(&state, create)
        #expect(created.contains(.scheduleFrame))
        for delay in [0.05, 0.1, 0.2, 0.4, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5] {
            let frame = step(&state, .frame)
            #expect(frame == [.drawFrame])
            state.pendingWake = true
            let effects = step(&state, .frameDone(drew: false, animating: animating, wakeAfterSeconds: 0))
            #expect(effects == [.scheduleWakeAfter(delay)])
            #expect(!state.pendingWake && state.needsFirstFrame)
            step(&state, .wake)
        }
        step(&state, .frame)
        let exhausted = step(&state, .frameDone(drew: false, animating: true))
        #expect(exhausted.isEmpty && state.firstFrameMisses == 10)

        // The next real resume can recover without injecting a pointer event.
        let resumed = step(&state, .resumed)
        #expect(resumed == [.scheduleFrame] && state.firstFrameMisses == 0)
        step(&state, .frame)
        let first = step(&state, .frameDone(drew: true, animating: false, wakeAfterSeconds: 1))
        #expect(first == [.scheduleWakeAfter(1)])
        #expect(!state.needsFirstFrame && state.presented)
        let later = step(&state, .frameDone(drew: false, animating: true))
        #expect(later == [.scheduleFrame])
        #expect(state.firstFrameMisses == 0)
    }

    @Test func pauseZeroExtentAndAttachmentChangesKeepFirstPaintPending() {
        var state = AndroidMachineState()
        step(&state, create)
        #expect(state.pendingWake && state.needsFirstFrame)
        let early = step(&state, .frame)
        #expect(early.isEmpty && state.pendingWake)
        let resume = step(&state, .resumed)
        #expect(resume.contains(.scheduleFrame))
        step(&state, .frame)
        step(&state, .paused)
        let paused = step(&state, .frameDone(drew: false, animating: false))
        #expect(paused.isEmpty && state.pendingWake)
        step(&state, .resumed)
        step(&state, .frame)
        step(&state, .frameDone(drew: true, animating: false))
        step(&state, .surfaceChanged(widthPx: 1080, heightPx: 2400, scale: 3))
        #expect(state.presented)
        step(&state, .surfaceChanged(widthPx: 1080, heightPx: 2400, scale: 2))
        #expect(state.needsFirstFrame)
        step(&state, .frame)
        step(&state, .frameDone(drew: false, animating: false))
        #expect(state.firstFrameMisses == 1)
        step(&state, .surfaceChanged(widthPx: 0, heightPx: 0, scale: 2))
        #expect(!state.canDraw && state.pendingWake && state.firstFrameMisses == 0)
        let nonzero = step(&state, .surfaceChanged(widthPx: 360, heightPx: 800, scale: 2))
        #expect(nonzero.contains(.scheduleFrame))
        step(&state, .frame)
        step(&state, .frameDone(drew: true, animating: false))
        step(&state, .surfaceDestroyed)
        #expect(!state.presented && !state.needsFirstFrame)
        step(&state, create)
        #expect(state.needsFirstFrame)
    }

    #if !os(WASI)
    @Test func firstVulkanFrameStaysInlineForEachNewWindow() throws {
        let surface = AndroidSharedSurface()
        func canOffload(_ backend: GpuBackend, plain: Bool = true, lost: Bool = false) -> Bool {
            AndroidSurfaceGuard.canOffloadSurfacePresent(backend: backend, submitsPlainly: plain,
                gpuLost: lost, surfacePresented: surface.surfacePresented)
        }
        for _ in 0..<2 {
            _ = try surface.attach(viewport: Vec2(200, 100), scale: 2, srgbBlend: true).get()
            #expect(!canOffload(.vulkan))
            surface.markPresented()
            #expect(canOffload(.vulkan))
            #expect(!canOffload(.gl))
            #expect(!canOffload(.vulkan, plain: false))
            #expect(!canOffload(.vulkan, lost: true))
            surface.detach()
            #expect(!canOffload(.vulkan))
        }
    }

    #endif

    @Test func canonicalSurfaceAttachReportsSuccess() {
        let method = AndroidBridgeContracts.runeViewNativeMethods.first { $0.methodName == "nativeSurfaceCreated" }
        #expect(method?.signature == "(Landroid/view/Surface;IIFZ)Z")
    }
}
