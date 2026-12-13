import Foundation
import Testing
@testable import Rune

@Suite("Foreground launch and relaunch")
struct MacLaunchPromotionTests {
    typealias QoS = MacOSLaunchPromotion.QoS

    @Test func promotionDoesNotRequireParallelLaunch() {
        for bundled in [false, true] {
            for activating in [false, true] {
                #expect(MacOSLaunchPolicy.shouldPromoteForeground(
                    isBundled: bundled, takesActivation: activating
                ) == (bundled && activating))
                for graphic in [false, true] {
                    for plain in [false, true] {
                        var probes = 0
                        let schedule = MacOSLaunchSchedule(
                            isBundled: bundled, takesActivation: activating, graphic: graphic,
                            warmLaunch: true, plainEnv: plain, parallelEnv: false,
                            checkSession: { probes += 1; return true }
                        )
                        #expect(schedule?.parallel == false)
                        #expect(schedule?.promote == (bundled && activating && graphic))
                        #expect(probes == (graphic ? 0 : 1))
                    }
                }
            }
        }
        #expect(MacOSLaunchSchedule(isBundled: true, takesActivation: true, graphic: false,
            warmLaunch: true, plainEnv: false, parallelEnv: false, checkSession: { false }) == nil)
        #expect(MacOSLaunchSchedule(isBundled: true, takesActivation: true, graphic: true,
            warmLaunch: true, plainEnv: true, parallelEnv: false, checkSession: {
                Issue.record("Graphical audit flags already established access")
                return false
            })?.promote == true)
        let schedule = MacOSLaunchSchedule(isBundled: true, takesActivation: true, graphic: true,
            warmLaunch: true, plainEnv: false, parallelEnv: true, checkSession: {
                Issue.record("The parallel path already has a session probe")
                return false
            })
        #expect(schedule?.parallel == true)
        #expect(schedule?.promote == true)
    }

    @Test func launchingOnceIncludesEarlyPromotionAndIgnoresOffMainRequests() {
        var gate = MacOSLaunchPromotionGate()
        var raised = 0
        func promote() -> MacOSLaunchPromotion {
            raised += 1
            return MacOSLaunchPromotion.promote(currentQoS: .standard, setQoS: { _ in true },
                currentRole: { 7 }, setRole: { _ in true })
        }
        gate.request(eligible: false, mainThread: true, promote: promote)
        gate.request(eligible: true, mainThread: false, promote: promote)
        #expect(!gate.attempted && raised == 0)
        gate.request(eligible: true, mainThread: true, promote: promote)
        gate.request(eligible: true, mainThread: true, promote: promote)
        #expect(gate.takeForSettlement()?.raised == true)
        #expect(gate.takeForSettlement() == nil)
        gate.request(eligible: true, mainThread: true, promote: promote)
        #expect(raised == 1)
        #if !os(macOS)
        promoteLaunchQoS()
        promoteLaunchQos()
        #endif
    }

    @Test func firstSubmissionFlushesOnceBeforeDeferredServices() {
        var setup = MacOSWindowSetup()
        let first = setup.advance(presented: true)
        #expect(first.flush && first.install)
        #expect(!setup.awaitsPresentation && !setup.needsServices)
        for presented in [true, false, true] {
            let later = setup.advance(presented: presented)
            #expect(!later.flush && !later.install)
        }
    }

    @Test func retainedWindowGetsServicesEvenWhenTheInitialDrawIsSkippedOrLost() {
        var setup = MacOSWindowSetup()
        let skipped = setup.advance(presented: false)
        #expect(!skipped.flush && skipped.install)
        #expect(setup.awaitsPresentation && !setup.needsServices)
        let presented = setup.advance(presented: true)
        #expect(presented.flush && !presented.install)
    }

    @Test func inactiveLaunchRestoresItsTaskAndThreadOnce() {
        var role: Int32 = 7
        var qos = QoS(level: 0x15, relative: -3)
        var changes: [String] = []
        func setQoS(_ new: QoS) -> Bool { changes.append("qos"); qos = new; return true }
        func setRole(_ new: Int32) -> Bool { changes.append("role"); role = new; return true }
        let prior = MacOSLaunchPromotion.promote(currentQoS: qos, setQoS: setQoS,
            currentRole: { role }, setRole: setRole)
        #expect(changes == ["qos", "role"])
        #expect(role == 1)
        #expect(qos == .interactive)
        #expect(prior.raised)
        func settle(active: Bool) {
            prior.restore(active: active, currentRole: { role }, setRole: setRole,
                currentQoS: { qos }, setQoS: setQoS)
        }
        settle(active: true)
        #expect(changes.count == 2)
        settle(active: false)
        #expect(role == 7)
        #expect(qos == QoS(level: 0x15, relative: -3))
        settle(active: false)
        #expect(changes == ["qos", "role", "role", "qos"])
    }

    @Test func preserveExternalChangesAndIgnoreDeniedOrExistingPromotion() {
        #expect(QoS(level: 0, relative: -8) == .standard)
        #expect(QoS(level: 0x15, relative: -32).relative == -15)
        #expect(QoS(level: 0x15, relative: 1) == .standard)
        let existing = MacOSLaunchPromotion.promote(currentQoS: .interactive,
            setQoS: { _ in Issue.record("Already interactive"); return true },
            currentRole: { 1 }, setRole: { _ in Issue.record("Already foreground"); return true })
        #expect(!existing.raised)
        let denied = MacOSLaunchPromotion.promote(currentQoS: .standard, setQoS: { _ in false },
            currentRole: { 7 }, setRole: { _ in false })
        #expect(!denied.raised)
        let prior = MacOSLaunchPromotion.promote(currentQoS: .standard, setQoS: { _ in true },
            currentRole: { 7 }, setRole: { _ in true })
        prior.restore(active: false, currentRole: { 4 },
            setRole: { _ in Issue.record("System changed task role"); return true },
            currentQoS: { QoS(level: 0x11, relative: 0) },
            setQoS: { _ in Issue.record("System changed QoS"); return true })
    }

    #if os(macOS)
    @Test func parentExitWakesBeforeDeadline() throws {
        let parent = Process()
        parent.executableURL = URL(fileURLWithPath: "/bin/sleep")
        parent.arguments = ["0.075"]
        try parent.run()
        defer { parent.waitUntilExit() }
        let start = ProcessInfo.processInfo.systemUptime
        let pid = UInt32(parent.processIdentifier)
        #expect(RelaunchController.waitForRelaunchParent(pid, timeoutMilliseconds: 1_500))
        #expect(ProcessInfo.processInfo.systemUptime - start < 1)
        parent.waitUntilExit()
        let ended = ProcessInfo.processInfo.systemUptime
        #expect(RelaunchController.waitForRelaunchParent(pid, timeoutMilliseconds: 1_500))
        #expect(ProcessInfo.processInfo.systemUptime - ended < 0.25)
    }

    @Test func timeoutAndInvalidPIDsDoNotBlockRelaunch() throws {
        let parent = Process()
        parent.executableURL = URL(fileURLWithPath: "/bin/sleep")
        parent.arguments = ["3"]
        try parent.run()
        defer { if parent.isRunning { parent.terminate() }; parent.waitUntilExit() }
        let start = ProcessInfo.processInfo.systemUptime
        #expect(RelaunchController.waitForRelaunchParent(UInt32(parent.processIdentifier),
            timeoutMilliseconds: 20))
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        #expect(elapsed >= 0.015 && elapsed < 1)
        #expect(parent.isRunning)
        #expect(RelaunchController.waitForRelaunchParent(0, timeoutMilliseconds: 1_500))
        #expect(RelaunchController.waitForRelaunchParent(.max, timeoutMilliseconds: 1_500))
    }
    #endif
}
