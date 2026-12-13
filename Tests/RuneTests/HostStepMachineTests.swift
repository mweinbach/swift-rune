import Testing
@testable import Rune

@Suite("Host frame sequencing")
struct HostStepMachineTests {
    private typealias Step = WebHostStep

    private final class Surface {
        var live = 0
        var events: [String] = []
    }
    private final class Drawable {
        let surface: Surface
        init(_ surface: Surface) { self.surface = surface; surface.live += 1 }
        deinit { surface.live -= 1 }
    }
    private struct Host: Step.Host {
        let surface = Surface()
        var gateValue = WebMath.WebFrameGate.draw
        var quietUnchanged = false
        var blend: Bool?
        var acquireMissAt: Int?
        var reconfigure = true
        var checks: [Step.PostStepCheck] = []
        var abort = false
        var count = 0
        var presented: Step.StepInfo?
        var events: [String] { surface.events }

        func log(_ event: String) { surface.events.append(event) }
        func gate() -> WebMath.WebFrameGate { log("gate"); return gateValue }
        func beforeAcquire() { log("move") }
        func needsReblend() -> Bool { blend != nil }
        func reblend() -> Bool { log("blend"); return blend == true }
        func stepQuiet() -> Step.StepInfo {
            log("quiet")
            return .init(runtimeAnimating: false, animating: false, dt: 0.5)
        }
        func isUnchanged(_ info: Step.StepInfo) -> Bool { log("compare"); return quietUnchanged }
        func onUnchanged(_ info: Step.StepInfo) { log("unchanged") }
        func onQuietWillDraw() { log("wake") }
        mutating func acquire() -> Step.Acquire<Drawable> {
            log("acquire")
            count += 1
            if count == acquireMissAt { return .missed(.timeout) }
            return .ready(Drawable(surface))
        }
        func stepRuntime() -> Step.StepInfo {
            log("step")
            return .init(runtimeAnimating: true, animating: true, dt: 1 / 60, presentsAt: 2)
        }
        mutating func postStepCheck(_ info: inout Step.StepInfo) -> Step.PostStepCheck {
            log("check")
            info.updateMs += 1
            return checks.isEmpty ? .keep : checks.removeFirst()
        }
        func onDrawableDropped() { log("drop:\(surface.live)") }
        func prepareReacquire(_ reason: Step.ReacquireReason, _ info: inout Step.StepInfo) -> Bool {
            log("\(reason):\(surface.live)")
            return reconfigure
        }
        func onMissed(_ missed: WebMath.WebMissed, stepped: Bool) { log("\(missed):\(stepped)") }
        func syncAfterStep(_ info: inout Step.StepInfo) { log("sync") }
        func prepareRender(_ drawable: Drawable, _ info: inout Step.StepInfo) -> Step.RenderPrep<Drawable> {
            log("prepare")
            return abort ? .abort : .ready(drawable)
        }
        func render(_ prepared: inout Drawable, _ info: Step.StepInfo) -> Bool {
            log("render")
            return true
        }
        func submitAndPresent(_ prepared: Drawable, _ info: Step.StepInfo) -> Double {
            log("present")
            return 3
        }
        mutating func recordPresentation(submitted: Double, info: Step.StepInfo) {
            log("record")
            presented = info
        }
        func settle(submitted: Double, info: Step.StepInfo) { log("settle:\(submitted)") }
    }

    private let tail = ["sync", "prepare", "render", "present", "record", "settle:3.0"]

    @Test func drawAndSkip() {
        var host = Host(blend: true)
        #expect(Step.run(&host) == .presented)
        #expect(host.events == ["gate", "move", "blend", "acquire", "step", "check"] + tail)
        #expect(host.presented?.presentsAt == 2)
        #expect(host.presented?.runtimeAnimating == true)
        #expect(host.surface.live == 0)

        var skipped = Host(gateValue: .skip)
        #expect(Step.run(&skipped) == .skipped)
        #expect(skipped.events == ["gate"])
    }

    @Test func quietDrawOnlyAcquiresWhenChanged() {
        var resting = Host(gateValue: .quietTimer, quietUnchanged: true, blend: false)
        #expect(Step.run(&resting) == .unchanged)
        #expect(resting.events == ["gate", "quiet", "compare", "unchanged"])
        var changed = Host(gateValue: .quietTimer, blend: false)
        #expect(Step.run(&changed) == .presented)
        #expect(changed.events == ["gate", "quiet", "compare", "wake", "acquire", "check"] + tail)
        #expect(changed.presented?.runtimeAnimating == false)
        #expect(changed.presented?.animating == true)
        #expect(changed.presented?.dt == 0.5)
        var missed = Host(gateValue: .quietTimer, acquireMissAt: 1)
        #expect(Step.run(&missed) == .missed)
        #expect(missed.events == ["gate", "quiet", "compare", "wake", "acquire", "timeout:true"])
    }

    @Test func preSteppedAndEarlyMisses() {
        let info = Step.StepInfo(runtimeAnimating: false, animating: false, dt: 0.3, presentsAt: 4)
        var prior = Host(gateValue: .preStepped(info), blend: true)
        #expect(Step.run(&prior) == .presented)
        #expect(prior.events == ["gate", "blend", "acquire", "check"] + tail)
        #expect(prior.presented?.presentsAt == 4)
        for gate in [WebMath.WebFrameGate.draw, .preStepped(info)] {
            let stepped = gate != .draw
            let prefix = stepped ? ["gate"] : ["gate", "move"]
            var failure = Host(gateValue: gate, blend: false)
            #expect(Step.run(&failure) == .missed)
            #expect(failure.events == prefix + ["blend", "unconfigured:\(stepped)"])
            var late = Host(gateValue: gate, acquireMissAt: 1)
            #expect(Step.run(&late) == .missed)
            #expect(late.events == prefix + ["acquire", "timeout:\(stepped)"])
        }
    }

    @Test func independentReconfigurationsReleaseBeforeEachAttemptAndStopAtFour() {
        var host = Host(checks: [.reacquire(.nativeMaterials), .reacquire(.reblend),
                                 .reacquire(.contentResize), .reacquire(.surfaceUsage), .reacquire(.reblend)])
        #expect(Step.run(&host) == .presented)
        let events = [
            "gate", "move", "acquire", "step", "check",
            "drop:0", "nativeMaterials:0", "acquire", "check",
            "drop:0", "reblend:0", "acquire", "check",
            "drop:0", "contentResize:0", "acquire", "check",
            "drop:0", "surfaceUsage:0", "acquire", "check",
        ]
        #expect(host.events == events + tail)
        #expect(host.presented?.updateMs == 5)
        #expect(host.surface.live == 0)
    }

    @Test func dropPathsAndAbortedPreparation() {
        let start = ["gate", "move", "acquire", "step", "check"]
        var lost = Host(reconfigure: false, checks: [.reacquire(.reblend)])
        #expect(Step.run(&lost) == .missed)
        #expect(lost.events == start + ["drop:0", "reblend:0", "unconfigured:true"])
        var late = Host(acquireMissAt: 2, checks: [.reacquire(.reblend)])
        #expect(Step.run(&late) == .missed)
        #expect(late.events == start + ["drop:0", "reblend:0", "acquire", "timeout:true"])
        var missed = Host(checks: [.missed(.outdated)])
        #expect(Step.run(&missed) == .missed)
        #expect(missed.events == start + ["drop:0", "outdated:true"])
        var held = Host(checks: [.hold])
        #expect(Step.run(&held) == .skipped)
        #expect(held.events == start + ["drop:0"])
        var aborted = Host(abort: true)
        #expect(Step.run(&aborted) == .aborted)
        #expect(aborted.events == start + ["sync", "prepare"])
        #expect(aborted.surface.live == 0)
    }
}
