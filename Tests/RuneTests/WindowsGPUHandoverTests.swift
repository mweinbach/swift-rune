import Testing
@testable import Rune

@Suite("Windows CPU to GPU promotion")
struct WindowsGPUHandoverTests {
    @Test func probeChoosesDirectWarpForSoftwareOnlyAndRetainsThePinnedDevice() {
        for hardware: Bool? in [nil, true, false] {
            var calls = 0
            func plan(_ mode: CpuFirst, _ policy: GpuFallbackPolicy,
                      due: Bool = true) -> Win32CpuHandover.IdlePlan {
                Win32CpuHandover.idlePlan(mode: mode, policy: policy, readyAndDue: due) {
                    calls += 1
                    return hardware
                }
            }
            #expect(plan(.gpu, .automatic, due: false).action == .skip)
            let pinned = plan(.gpu, .pinned)
            #expect(pinned.action == .start(deferSoftware: false) && !pinned.directWarpHwnd)
            #expect(calls == 0)
            let automatic = plan(.auto, .automatic)
            #expect(automatic.action == (hardware == false ? .deferSoftware : .start(deferSoftware: true)))
            #expect(!automatic.directWarpHwnd && calls == 1)
            let gpu = plan(.gpu, .automatic)
            #expect(gpu.action == .start(deferSoftware: false))
            #expect(gpu.directWarpHwnd == (hardware == false) && calls == 2)
        }
    }

    @Test("Only a ready idle build waits for moving CPU frames", arguments: 0..<8)
    func quietWait(flags: Int) {
        let ready = flags & 1 != 0, moving = flags & 2 != 0, urgent = flags & 4 != 0
        func deferred(_ now: Double) -> Bool {
            Win32CpuHandover.shouldDeferQuietWait(ready: ready, animating: moving, urgent: urgent,
                                                   now: now, readySince: 10)
        }
        let waits = ready && moving && !urgent
        #expect(deferred(10) == waits)
        #expect(deferred(10.999) == waits)
        #expect(!deferred(11))
        #expect(!deferred(12))
    }

    @Test("One NeedsGpu frame or an early rest ends the idle wait")
    func earlyPromotion() {
        func waiting(_ time: Double, urgent: Bool, moving: Bool) -> Bool {
            Win32CpuHandover.shouldDeferQuietWait(ready: true, animating: moving, urgent: urgent,
                                                   now: time, readySince: 0.25)
        }
        #expect(waiting(0.25, urgent: false, moving: true))
        #expect(!waiting(0.3, urgent: true, moving: true))
        #expect(!waiting(0.3, urgent: false, moving: false))
    }

    @Test("User input pauses the watchdog indefinitely and gives the GPU a fresh deadline")
    func handoverWatchdog() {
        var since = 0.0
        var nudged: Double?
        for ms in stride(from: 0, through: 10_000, by: 16) {
            since = Double(ms) / 1_000
            let decision = Win32CpuHandover.waitingTurn(now: since, since: since, nudged: nudged,
                                                       paused: true, inputPending: true)
            if decision == .nudge { nudged = since }
            else { #expect(decision == .wait) }
        }
        func action(_ elapsed: Double, nudged ago: Double?, paused: Bool,
                    pending: Bool = false) -> Win32CpuHandover.WaitingTurn {
            Win32CpuHandover.waitingTurn(now: since + elapsed, since: since,
                nudged: ago.map { since + elapsed - $0 }, paused: paused, inputPending: pending)
        }
        for elapsed in [0.0, 1, 5, 20] {
            let decision = action(elapsed, nudged: nil, paused: true, pending: true)
            #expect(decision == .wait || decision == .nudge)
        }
        #expect(action(0.999, nudged: 0.099, paused: true) == .wait)
        #expect(action(1, nudged: 0.01, paused: true) == .resume)
        #expect(action(0.099, nudged: nil, paused: false) == .wait)
        #expect(action(0.1, nudged: nil, paused: false) == .nudge)
        #expect(action(4.999, nudged: 0.201, paused: false) == .nudge)
        #expect(action(5, nudged: 0.001, paused: false) == .fail)
    }
}
