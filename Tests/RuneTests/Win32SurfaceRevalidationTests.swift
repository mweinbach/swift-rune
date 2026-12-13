import Testing
@testable import Rune

@Suite("Windows session and display reattachment")
struct Win32SurfaceRevalidationTests {
    typealias Gate = Win32SurfaceRevalidation
    typealias Target = Win32ReattachTarget

    @Test func attachDetachLockUnlockNotificationsCoalesce() {
        var gate = Gate()
        for event in [0, 2, 4, 5, 6, 7, 9, UInt32.max] {
            gate.sessionChanged(event)
            #expect(!gate.pending)
        }
        #expect(Win32SessionChange(2) == .detached && Win32SessionChange(4) == .detached)
        #expect(Win32SessionChange(7) == .locked)
        #expect(Win32SessionChange(8) == .unlocked)
        #expect(Win32SessionChange(0) == nil)
        for event in [UInt32(1), 3, 8] {
            gate.sessionChanged(event)
            gate.sessionChanged(event)
            #expect(gate.pending)
            #expect(gate.take(finished: false, hasWindow: true, cpuDraws: false, terminalLatched: false,
                              minimized: false, size: (1920,1080), gpuLost: false,
                              handoverValid: true, surfaceOK: true) == .keepHealthy)
            #expect(!gate.pending)
        }
        // WM_DISPLAYCHANGE must revalidate without an application display callback.
        gate.displayChanged()
        #expect(gate.take(finished: false, hasWindow: true, cpuDraws: false, terminalLatched: false,
                          minimized: false, size: (1920,1080), gpuLost: false,
                          handoverValid: false, surfaceOK: true) == .invalidateAndRedraw)
    }

    @Test func visibilityAndDeviceValidityAreIndependent() {
        for mask in 0..<512 {
            func bit(_ bit: Int) -> Bool { mask & (1 << bit) != 0 }
            let action = Gate.decideSessionRevalidate(finished: bit(0), hasWindow: !bit(1),
                cpuDraws: bit(2), terminalLatched: bit(3), minimized: bit(4),
                size: (bit(5) ? 0 : 1200, 810), gpuLost: bit(6), handoverValid: !bit(7), surfaceOK: !bit(8))
            let expected: Gate.Action = mask & 15 != 0 ? .ignore : mask & 48 != 0 ? .suspendUntilNonZero :
                mask & 448 != 0 ? .invalidateAndRedraw : .keepHealthy
            #expect(action == expected)
        }
        var gate = Gate()
        gate.sessionChanged(8)
        #expect(gate.take(finished: false, hasWindow: true, cpuDraws: false, terminalLatched: false,
                          minimized: false, size: (1920,0), gpuLost: true,
                          handoverValid: false, surfaceOK: false) == .suspendUntilNonZero)
        gate.resized(width: 0, height: 1080)
        #expect(!gate.pending && gate.suspended)
        gate.resized(width: 1920, height: 1080)
        #expect(gate.pending)
        gate.reset()
        #expect(!gate.pending && !gate.suspended)
    }

    @Test func repeatedAttachAndResizePreservesHealthyVisualAndRetiresLostGeneration() {
        var generation = WindowSurfaceGeneration()
        var slot: Target.Existing?
        var previous: UInt64 = 0
        for cycle in 1...20 {
            let top = cycle % 2 == 0
            for valid in [false, true] {
                let existing = slot.map { Target.Existing(generation: $0.generation, topmost: $0.topmost, valid: valid) }
                let result = Target.plan(mode: .hardware, transparent: true, policy: .pinned, override: nil,
                    kind: .dxgiFromVisual, existing: existing, lostTopmost: nil, desiredTopmost: top)
                if valid {
                    #expect(result == .reuseHandover)
                    let same = generation.stage(width: 1280 + cycle, height: 720, srgb: true, epoch: slot!.generation)
                    #expect(same == previous)
                } else {
                    #expect(result == .reconstructHandover(dropExisting: slot != nil, topmost: top))
                    slot = .init(generation: UInt64(cycle), topmost: top, valid: true)
                    let next = generation.stage(width: 1280 + cycle, height: 720, srgb: true,
                                                epoch: UInt64(cycle), recreated: true)
                    #expect(next != 0 && next != previous)
                    let changed = generation.presented()
                    #expect(changed)
                    previous = next
                }
            }
        }
        let missing = Target.Existing(generation: 0, topmost: false, valid: true)
        #expect(Target.plan(mode: .hardware, transparent: false, policy: .automatic, override: nil,
                            kind: .dxgiFromVisual, existing: missing, lostTopmost: nil, desiredTopmost: nil)
                == .reconstructHandover(dropExisting: true, topmost: false))
        #expect(Target.plan(mode: .hardware, transparent: false, policy: .automatic, override: nil,
                            kind: .dxgiFromVisual, existing: nil, lostTopmost: true, desiredTopmost: nil)
                == .reconstructHandover(dropExisting: false, topmost: true))
    }

    @Test func warpFallbackRequiresAutomaticOpaqueWindowAndNoExplicitVisual() {
        let old = Target.Existing(generation: 3, topmost: false, valid: true)
        for transparent in [true,false] {
            for policy in [GpuFallbackPolicy.pinned, .automatic] {
                for preference in [nil, Dx12SwapchainKind.dxgiFromHwnd, .dxgiFromVisual] {
                    let action = Target.plan(mode: .software, transparent: transparent, policy: policy,
                        override: preference, kind: .dxgiFromVisual, existing: old, lostTopmost: nil, desiredTopmost: nil)
                    let allowed = !transparent && policy == .automatic && preference != .dxgiFromVisual
                    #expect(action == (allowed ? .warpHwndFallback(dropExisting: true) : .reuseHandover))
                }
            }
        }
        #expect(Target.plan(mode: .hardware, transparent: false, policy: .automatic, override: nil,
                            kind: .dxgiFromHwnd, existing: old, lostTopmost: nil, desiredTopmost: nil)
                == .plainHwnd(dropExisting: true))
    }

    @Test func firstCommitFailuresUseBoundedRetriesAndNeverReplaceTerminalDevice() {
        var state = Win32RebindRecovery()
        var now = 3.0
        for _ in 1..<SurfaceRetries.tries {
            state.invalidate()
            let step = state.retry(at: now, policy: .terminal, fallback: .automatic, softwareAvailable: true)
            #expect(step == .replace(mode: .hardware, switchedToSoftware: false))
            let failure = state.commitFailed(at: now, policy: .terminal, fallback: .automatic, softwareAvailable: true)
            if case .retryAt(let when) = failure {
                #expect(when > now)
                #expect(state.retry(at: now, policy: .terminal, fallback: .automatic, softwareAvailable: true) == nil)
                now = when
            } else {
                #expect(failure == .latchTerminal)
                break
            }
        }
        #expect(state.retries.mode == nil)
        #expect(!state.pending)
    }
}
