import Testing
@testable import Rune

@Suite("CPU frame ownership at Linux GPU handover")
struct LinuxCPUHandoverTests {
    typealias Handover = LinuxCpuHandover
    typealias Phase = LinuxCpuHandover.JobPhase

    enum Event: CaseIterable {
        case redraw, resize, scale, expose, unchanged
    }

    /// Model the display side only. The production phase owns the transition.
    private struct TestDisplay {
        var sent = 0
        var target: CpuBootTarget?
        var painted = false

        mutating func draw(_ event: Event, phase: Phase) -> Bool {
            guard phase.cpuDraws else { return false }
            let scale = event == .scale || event == .resize ? 2 : 1
            let width = 16 * scale, height = 10 * scale
            if target?.width != width || target?.height != height {
                target = CpuBootTarget(width: width, height: height)
                painted = false
            }
            if event == .scale || event == .expose { painted = false }
            if !painted { target?.pixels[0] = 0x80 }
            if event != .unchanged { sent += 1 }
            painted = true
            return true
        }
    }

    @Test func everyEventOrderingBeforeAndAfterTheSwitch() {
        var sequences = 0
        func exercise(_ events: [Event], remaining: [Event]) {
            if !remaining.isEmpty {
                for event in remaining {
                    exercise(events + [event], remaining: remaining.filter { $0 != event })
                }
                return
            }
            for cut in 0...events.count {
                var phase = Phase.building(tries: 1, since: 20, slowLogged: false)
                var display = TestDisplay()
                for event in events[..<cut] {
                    let drew = display.draw(event, phase: phase)
                    #expect(drew)
                }
                let expected = events[..<cut].filter { $0 != .unchanged }.count
                #expect(display.sent == expected)
                let attempt = phase.switchToGPU()
                #expect(attempt == 1)
                #expect(phase == .handing(tries: 1))
                let twice = phase.switchToGPU()
                #expect(twice == nil)
                for event in events[cut...] {
                    let drew = display.draw(event, phase: phase)
                    #expect(!drew)
                }
                phase = .gpu
                for event in events {
                    let drew = display.draw(event, phase: phase)
                    #expect(!drew)
                }
                #expect(display.sent == expected)
                sequences += 1
            }
        }
        exercise([], remaining: Event.allCases)
        #expect(sequences == 720)
    }

    @Test func slowAndRetryDeadlinesDoNotSpin() {
        var phase = Phase.building(tries: 1, since: 100, slowLogged: false)
        let slow = 100 + Handover.buildSlowTimeout
        #expect(Handover.handoverDeadline(phase: phase, now: 100) == slow)
        #expect(Handover.handoverDeadline(phase: phase, now: slow - 0.001) == slow)
        #expect(Handover.handoverDeadline(phase: phase, now: slow) == nil)
        func watch(_ now: Double, ready: Bool = true, lost: Bool = false) -> Handover.WatchAction {
            Handover.watchStep(phase: &phase, now: now, firstFrameDrawn: ready, gpuLost: lost)
        }
        #expect(watch(slow - 0.001) == .none)
        #expect(watch(slow) == .markBuildSlow)
        #expect(watch(slow + 30) == .none)
        #expect(Handover.handoverDeadline(phase: phase, now: 100) == nil)

        phase = .waiting(tries: 1, retryAt: 130)
        #expect(Handover.handoverDeadline(phase: phase, now: 100) == 130)
        #expect(watch(100) == .none)
        #expect(Handover.handoverDeadline(phase: phase, now: 130) == nil)
        #expect(watch(130, ready: false) == .none)
        #expect(watch(130) == .startRetry)

        for job in [Phase.waiting(tries: 0, retryAt: nil), .softwareDeferred, .failed, .gpu] {
            phase = job
            let attempt = phase.switchToGPU()
            #expect(attempt == nil)
            #expect(phase == job)
            #expect(watch(100, lost: true) == .none)
            #expect(Handover.handoverDeadline(phase: phase, now: 100) == nil)
        }
        phase = .handing(tries: 2)
        #expect(watch(100) == .none)
        #expect(watch(100, lost: true) == .failLostHanding(tries: 2))
        #expect(!Handover.RetiredFrames(explicitSync: true).canRevive)
        #expect(Handover.RetiredFrames(explicitSync: false).canRevive)
        #expect(Handover.checkAttachedGpu(gpuLost: false, terminal: false) == .healthy)
        #expect(Handover.checkAttachedGpu(gpuLost: false, terminal: true) == .healthy)
        #expect(Handover.checkAttachedGpu(gpuLost: true, terminal: false) == .lostRecover)
        #expect(Handover.checkAttachedGpu(gpuLost: true, terminal: true) == .lostTerminal)
    }

    @Test func aHardwareOnlyProbeRestartsForRacingDemandInEitherOrder() {
        for requestAt in [0, 1, 2] {
            var state = Handover.PickState.pending(deferSoftware: true)
            func step(_ event: Handover.PickEvent) -> [Handover.PickEffect] {
                Handover.stepPick(state: &state, event: event).array
            }
            if requestAt == 0 { #expect(step(.needsGpu).isEmpty) }
            #expect(step(.noHardwareAdapter).isEmpty)
            if requestAt == 1 { #expect(step(.needsGpu).isEmpty) }
            #expect(step(.noHardwareAdapter).isEmpty)
            #expect(step(.ready) == (requestAt == 2 ? [.deferSoftware] : [.restartForWarmFrame]))
            state = .pending(deferSoftware: false)
            #expect(step(.adapterFound(software: true)) == [.runWarmFrame])
            #expect(step(.noHardwareAdapter).isEmpty)
            #expect(step(.ready) == [.switchToGpu])
        }
    }

    @Test func staleExposeDoesNotOverrideMinimizeOrHide() {
        let seen = WindowLife.shown(sight: .seen)
        let covered = WindowLife.shown(sight: .covered(WindowCover.system.rawValue))
        for owed in [true, false] {
            for life in [WindowLife.unopened, .hidden(at: 4), .finished, seen, covered] {
                #expect(Handover.frameCovered(life, minimized: true, owed: owed))
                if !life.isShown {
                    #expect(Handover.frameCovered(life, minimized: false, owed: owed))
                }
            }
            #expect(!Handover.frameCovered(seen, minimized: false, owed: owed))
            #expect(Handover.frameCovered(covered, minimized: false, owed: owed) == !owed)
        }
    }

    @Test func softwareChoiceCannotRaceAFrameThatRequiresTheGPU() {
        for mode in [CpuFirst.auto, .off, .only] {
            #expect(Handover.defersSoftware(mode: mode, policy: .automatic) == (mode == .auto))
            #expect(!Handover.defersSoftware(mode: mode, policy: .pinned))
        }
        for software in [true, false] {
            for needed in [0, 1, 2] {
                var choice = Handover.PickState.pending(deferSoftware: true)
                func step(_ event: Handover.PickEvent) -> [Handover.PickEffect] {
                    Handover.stepPick(state: &choice, event: event).array
                }
                if needed == 0 { #expect(step(.needsGpu).isEmpty) }
                let skipped = software && needed != 0
                #expect(step(.adapterFound(software: software)) == [skipped ? .skipWarmFrame : .runWarmFrame])
                if needed == 1 { #expect(step(.needsGpu).isEmpty) }
                if skipped {
                    #expect(step(.ready) == [needed == 1 ? .restartForWarmFrame : .deferSoftware])
                    choice = .pending(deferSoftware: false)
                    #expect(step(.adapterFound(software: software)) == [.runWarmFrame])
                }
                #expect(step(.ready) == [.switchToGpu])
            }
        }
    }

    @Test func paceUsesTheCommittedBufferOnlyWhileAnimating() {
        #expect(Handover.nextCpuFrame(idle: true, paced: true) == .idle)
        #expect(Handover.nextCpuFrame(idle: true, paced: false) == .idle)
        #expect(Handover.nextCpuFrame(idle: false, paced: true) == .requestRedraw)
        #expect(Handover.nextCpuFrame(idle: false, paced: false) == .backoff)
    }

    @Test func subpixelCornerMasksMatchAcrossBothArcsAndOverlappingDamage() {
        let width = 40, height = 28, stride = 176
        let original = CpuBootTarget(width: width, height: height, stride: stride,
                                     pixels: [UInt8](repeating: 200, count: stride * height))
        let whole: [[UInt32]] = [[0, 0, 40, 28]]
        var target = original
        WindowCornerMask.apply(&target, radius: 7.5, rects: whole)
        var twice = original
        WindowCornerMask.apply(&twice, radius: 7.5, rects: whole + whole)
        #expect(twice.pixels == target.pixels)
        var fractional = false
        for y in 0..<height {
            for x in 0..<width / 2 {
                let a = y * stride + x * 4, b = y * stride + (width - 1 - x) * 4
                let pixel = target.pixels[a]
                #expect(target.pixels[a..<a + 4].elementsEqual(target.pixels[b..<b + 4]))
                #expect(target.pixels[a..<a + 4].allSatisfy { $0 == pixel })
                if x >= 7 || height - 1 - y >= 7 { #expect(pixel == 200) }
                if pixel > 0 && pixel < 200 { fractional = true }
            }
        }
        #expect(target.pixels[(height - 1) * stride] == 0)
        #expect(fractional)
    }
}
