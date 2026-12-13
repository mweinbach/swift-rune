import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Host selection of in-place frames")
struct HostCycleFrameTests {
    private let dt = 1.0 / 60

    private final class Driver: PoseRenderer {
        let gpuPose = PoseGpuState()
        func poseResourcesMatch(_ layout: ArmedGpuLayout) -> Bool { false }
        func preparePoseResources(_ input: PoseArmInput) -> UInt64? { nil }
        func releasePoseResources() {}
    }

    private func spec() -> AppSpec<Int> {
        let alpha = Tween<Float>.linear(from: 0.2, to: 0.85, duration: 1)
        return AppSpec(size: Vec2(240, 100), state: 0) { state, _ in
            col().sizeFull().child(el().key("fade").size(50 + Float(state), 28)
                .bg(Color(r: 0.6, g: 0.4, b: 0.3)).liveOpacity(alpha.binding))
        }
    }

    @Test func cpuLoopPatchesMatchFullFramesAndFailClosedBeforeMovingTime() throws {
        final class CPUWindow {}
        let owner = CPUWindow(), replacement = CPUWindow()
        let rt = WebAppHost(spec: spec()).runtime
        let reference = WebAppHost(spec: spec()).runtime
        rt.setRendererKind(.cpu)
        reference.setRendererKind(.cpu)
        var builds = 0
        var tick = 0
        func draw(_ host: CPUWindow, gate: LoopGate = LoopGate(), ready: Bool = true,
                  repaint: Bool = false, virtual: Bool = false, own: Bool = false) -> RenderFrame {
            let now = Double(tick) * dt
            tick += 1
            let before = rt.currentTime
            return rt.cpuHostFrame(host, at: now, firstFrameReady: ready, fullRepaint: repaint,
                                   gate: gate, virtualClock: virtual, compositorDrawsOwn: own) {
                #expect(rt.currentTime == before)
                builds += 1
                return rt.renderFrame(at: now)
            }
        }
        let painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 240, height: 100)
        for i in 0..<12 {
            let frame = draw(owner, ready: i > 0)
            let ordinary = reference.renderFrame(at: Double(i) * dt)
            var baseline = CpuBootTarget(width: 240, height: 100)
            _ = try painter.paint(CpuBootScene(frame: frame), into: &target)
            _ = try CpuPainter(threads: 1).paint(CpuBootScene(frame: ordinary), into: &baseline)
            let same = target.pixels == baseline.pixels
            #expect(same, "CPU pixels differ at tick \(i)")
            if i > 0 { #expect(frame.instanceStream?.patched == [0]) }
        }
        #expect(builds == 1)
        _ = draw(replacement)
        #expect(builds == 2)
        for gate in [LoopGate(appWakePending: true), LoopGate(hidden: true),
                     LoopGate(liveResize: true), LoopGate(tracing: true),
                     LoopGate(windowFramePending: true), LoopGate(frameMoving: true),
                     LoopGate(compositorAnimating: true), LoopGate(nativeBlocking: true)] {
            let previous = builds
            _ = draw(replacement, gate: gate)
            #expect(builds == previous + 1)
        }
        let before = builds
        _ = draw(replacement, ready: false)
        _ = draw(replacement, repaint: true)
        _ = draw(replacement, virtual: true)
        rt.retainedHostTouch.touchedWheel()
        _ = draw(replacement)
        rt.retainedHostTouch.touched()
        _ = draw(replacement)
        _ = draw(replacement, own: true)
        #expect(builds == before + 6)
    }

    @Test func desktopKeepsOnlyTheMostRecentOrdinaryFrame() throws {
        let rt = WebAppHost(spec: spec()).runtime
        let driver = Driver()
        let replacement = Driver()
        var builds = 0
        func draw(_ device: Driver, _ tick: Int, _ gate: LoopGate = LoopGate()) -> RenderFrame {
            let now = Double(tick) * dt
            return rt.retainedHostFrame(device, at: now, refreshHz: 60, gate: gate) {
                builds += 1
                return rt.renderFrame(at: now)
            }
        }
        let first = draw(driver, 0)
        let second = draw(driver, 1)
        let third = draw(driver, 2)
        #expect(builds == 1)
        #expect(second.instanceStream?.patchBase == first.instanceStream?.generation)
        #expect(third.instanceStream?.patchBase == second.instanceStream?.generation)
        #expect(third.instanceStream?.patched == [0])
        #expect(first.instances[0].fill.w < second.instances[0].fill.w)
        #expect(second.instances[0].fill.w < third.instances[0].fill.w)

        _ = draw(replacement, 3)
        #expect(builds == 2)
        _ = draw(replacement, 4)
        #expect(builds == 2)
        rt.retainedHostTouch.touchedWheel()
        _ = draw(replacement, 5)
        #expect(builds == 3)
        _ = draw(replacement, 6, LoopGate(appWakePending: true))
        _ = draw(replacement, 7, LoopGate(liveResize: true))
        _ = draw(replacement, 8, LoopGate(nativeBlocking: true))
        #expect(builds == 6)
        rt.update(at: 8 * dt) { state, _ in state += 1 }
        _ = draw(replacement, 9)
        #expect(builds == 7)
        #expect(rt.state == 1)
        rt.retainedPresentDeviceLost(replacement)
        _ = draw(replacement, 10)
        #expect(builds == 8)
    }

    @Test func browserKeepsActiveOpacityAndRefusesTouch() throws {
        let host = WebAppHost(spec: spec())
        let reference = WebAppHost(spec: spec())
        _ = try host.renderGPUFrame(at: 0, allowCycle: true)
        _ = try reference.renderGPUFrame(at: 0)
        let paints = host.runtime.paintCount
        for tick in 1...4 {
            let now = dt * Double(tick)
            let fast = try host.renderGPUFrame(at: now, allowCycle: true)
            let full = try reference.renderGPUFrame(at: now)
            let equal = fast.instances == full.instances
            #expect(equal)
            #expect(host.sampledCycleFrame)
            #expect(host.runtime.paintCount == paints)
        }
        host.runtime.retainedHostTouch.touched()
        _ = try host.renderGPUFrame(at: 5 * dt, allowCycle: true)
        #expect(!host.sampledCycleFrame)
        #expect(host.runtime.paintCount > paints)
    }

    @Test func lateHostAndStaleFrameRefuseWithoutAdvancing() throws {
        let rt = WebAppHost(spec: spec()).runtime
        var frame = rt.renderFrame(at: 0)
        let serial = rt.cyclePaintInfo().paint
        let commit = rt.viewCommitCount
        #expect(!rt.paintCycleTick(frame: &frame, serial: serial, commit: commit, at: 0.26))
        #expect(rt.currentTime == 0)
        _ = rt.renderFrame(at: dt)
        #expect(!rt.paintCycleTick(frame: &frame, serial: serial, commit: commit, at: dt * 2))
        #expect(rt.currentTime == dt)
    }

    @Test func simulatedTimeoutCountsOnlyPatchedFrames() {
        let runtime = WebAppHost(spec: spec()).runtime
        let driver = Driver()
        let alternate = WindowLoopMiss("2")
        let all = WindowLoopMiss("1")
        let disabled = [nil, "", "-1", "0", "2.5", " 2", "18446744073709551616"].map(WindowLoopMiss.init)
        var misses: [Int] = []
        var loops: [Int] = []
        for tick in 0...8 {
            let now = Double(tick) * dt
            let frame = runtime.retainedHostFrame(driver, at: now, refreshHz: 60,
                                                   gate: LoopGate(liveResize: tick == 4)) {
                runtime.renderFrame(at: now)
            }
            if alternate.forced(frame) { misses.append(tick) }
            if all.forced(frame) { loops.append(tick) }
            #expect(!disabled.contains { $0.forced(frame) })
        }
        #expect(loops == [1, 2, 3, 5, 6, 7, 8])
        #expect(misses == [2, 5, 7])
    }

    #if canImport(CRuneOffscreenGL) || canImport(Metal)
    @Test func displayedPixelsRecoverAfterSimulatedDrawableTimeouts() throws {
        let renderer = try OffscreenGPURenderer()
        #if canImport(Metal)
        let driver = renderer.metal
        #else
        let driver = renderer.gl
        #endif
        let expected = try OffscreenGPURenderer()
        let runtime = WebAppHost(spec: spec()).runtime
        let reference = WebAppHost(spec: spec()).runtime
        let miss = WindowLoopMiss("3")
        var previousGeneration: UInt64?
        var dropped: [Int] = []
        var caughtUp: [Int] = []
        for tick in 0...13 {
            let now = Double(tick) * dt
            let frame = runtime.retainedHostFrame(driver, at: now, refreshHz: 60) {
                runtime.renderFrame(at: now)
            }
            let ordinary = reference.renderFrame(at: now)
            if miss.forced(frame) {
                dropped.append(tick)
                continue
            }
            if let prior = previousGeneration, frame.instanceStream?.patchBase != prior {
                caughtUp.append(tick)
            }
            let actual = try renderer.renderOffscreen(frame)
            let baseline = try expected.renderOffscreen(ordinary)
            let same = actual.rgba == baseline.rgba
            #expect(same, "at tick \(tick)")
            previousGeneration = frame.instanceStream?.generation
        }
        #expect(dropped == [3, 6, 9, 12])
        #expect(caughtUp == [4, 7, 10, 13])
    }

    @Test func actualHostPatchesMatchEveryDisplayedByte() throws {
        let gpu = try OffscreenGPURenderer()
        #if canImport(Metal)
        let driver = gpu.metal
        #else
        let driver = gpu.gl
        #endif
        let referenceGPU = try OffscreenGPURenderer()
        for blend in [true, false] {
            let rt = WebAppHost(spec: spec()).runtime
            let reference = WebAppHost(spec: spec()).runtime
            rt.srgbBlend = blend
            reference.srgbBlend = blend
            var builds = 0
            var misses = 0
            for tick in 0...12 {
                let now = Double(tick) * dt
                let frame = rt.retainedHostFrame(driver, at: now, refreshHz: 60) {
                    builds += 1
                    return rt.renderFrame(at: now)
                }
                let before = gpu.uploadFastPathSnapshot()
                let next = try gpu.renderOffscreen(frame)
                let after = try #require(gpu.uploadFastPathSnapshot())
                if tick > 0, let before, let delta = after.checkedDelta(since: before),
                   delta.patchedCalls != 1 || delta.uploadedInstances != 1 {
                    misses += 1
                }
                let expected = try referenceGPU.renderOffscreen(reference.renderFrame(at: now))
                let equal = next.rgba == expected.rgba
                #expect(equal, "tick \(tick), sRGB \(blend)")
            }
            #expect(builds == 1)
            #expect(misses == 0)
        }
    }
    #endif
}
