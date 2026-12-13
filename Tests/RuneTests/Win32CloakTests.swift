import Testing
@testable import Rune

struct Win32CloakTests {
    private enum Call: Equatable {
        case cloak(Bool), disable(Bool), flush, activate
    }

    private struct Seam: Win32CloakSeam {
        var succeeds = true
        var calls: [Call] = []
        mutating func setCloaked(_ cloaked: Bool) -> Bool { calls.append(.cloak(cloaked)); return succeeds }
        mutating func setTransitionsDisabled(_ disabled: Bool) { calls.append(.disable(disabled)) }
        mutating func dwmFlush() { calls.append(.flush) }
        mutating func activate() { calls.append(.activate) }
    }

    @Test func fullScreenTransitionFlushesBeforeRestoringAndFailedCloakRollsBack() {
        var seam = Seam()
        var tracker = Win32Cloak.CloakTracker()
        tracker.applyWith(.hold(until: 1, activate: false, suppressTransitions: true), seam: &seam)
        #expect(seam.calls == [.disable(true), .cloak(true)])
        tracker.applyWith(.lift, seam: &seam)
        #expect(!tracker.isHeld)
        #expect(seam.calls == [.disable(true), .cloak(true), .cloak(false), .flush, .disable(false)])
        seam = Seam(succeeds: false)
        tracker.applyWith(.hold(until: 3, activate: true, suppressTransitions: true), seam: &seam)
        #expect(!tracker.isHeld)
        #expect(seam.calls == [.disable(true), .cloak(true), .disable(false), .activate])
    }

    @Test func ordinaryLaunchAndLateUpgradeRestoreExactlyOnce() {
        var seam = Seam()
        var tracker = Win32Cloak.CloakTracker()
        tracker.applyWith(.hold(until: 1, activate: true, suppressTransitions: false), seam: &seam)
        tracker.applyWith(.lift, seam: &seam)
        #expect(seam.calls == [.cloak(true), .cloak(false), .activate])
        for hidden in [false, true] {
            seam = Seam()
            tracker.applyWith(.hold(until: 1, activate: true, suppressTransitions: false), seam: &seam)
            tracker.applyWith(.hold(until: 2, activate: false, suppressTransitions: true), seam: &seam)
            tracker.applyWith(.extend(until: 3), seam: &seam)
            tracker.applyWith(.tick(now: 2), seam: &seam)
            #expect(tracker.deadline == 3)
            #expect(seam.calls == [.cloak(true), .disable(true)])
            seam.calls.removeAll()
            tracker.applyWith(hidden ? .hidden : .tick(now: 3), seam: &seam)
            tracker.applyWith(.tick(now: 4), seam: &seam)
            let expected: [Call] = [.cloak(false), .flush, .disable(false)]
            #expect(seam.calls == (hidden ? expected : expected + [.activate]))
            #expect(!tracker.isHeld)
        }
    }

    @Test func temporaryCloakAndExplicitConcealmentHaveIndependentLifetimes() {
        for event in [Win32Cloak.CloakEvent.lift, .tick(now: 3), .hidden] {
            var tracker = Win32Cloak.CloakTracker()
            var seam = Seam()
            tracker.applyWith(.hold(until: 2, activate: true, suppressTransitions: true), seam: &seam)
            seam.calls.removeAll()
            tracker.applyWithConcealed(event, concealed: true, seam: &seam)
            #expect(!tracker.isHeld)
            #expect(seam.calls == [.flush, .disable(false)])
        }
    }

    @Test func staleSwapRemainsCloakedUntilResizedOrClampedFrame() {
        #expect(!Win32Cloak.sizeMatches(surface: (900, 600), windowInner: (1920, 1080), maxDim: 4096))
        #expect(Win32Cloak.sizeMatches(surface: (1920, 1080), windowInner: (1920, 1080), maxDim: 4096))
        #expect(Win32Cloak.sizeMatches(surface: (4096, 1080), windowInner: (4097, 1080), maxDim: 4096))
        #expect(Win32Cloak.sizeMatches(surface: (120, 80), windowInner: (0, 80), maxDim: 4096))
    }
}
