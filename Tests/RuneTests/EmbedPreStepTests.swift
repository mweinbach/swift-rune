import Foundation
import Testing
@testable import Rune

@Suite("Embedded drawable acquisition", .serialized)
struct EmbedPreStepTests {
    private final class Probe {
        var usage = MetalCopySrc.framebufferOnly
        var needsRead = false
        var blend = false
        var configuredBlend = false
        var failure: EmbedSurfaceMissed?
        var log: [String] = []
        var received: [Int] = []
        var wait: TimeInterval = 0
        var valid = true
        var unchanged = false
        var events: [FrameStageEvent] = []

        func host() -> LayerHost<Int> {
            let app = App(title: "Layer", size: Vec2(40, 40), state: 0) { _, _ in
                el().sizeFull()
            }.poll { value, _, _ in value += 1; return false }
            .onFrameStage { [weak self] event in self?.events.append(event) }
            return LayerHost(app: app, scale: 1)
        }

        func draw(_ host: LayerHost<Int>, at now: Double) -> EmbedFrame {
            log.removeAll()
            return host.evaluateFrame(at: now, presenter: host, forceRedraw: true, submittedAt: now) { _ in
                host.frameTiming.presentLayer(health: host.surfaceHealth, step: {
                    self.log.append("step")
                    _ = host.runtime.frame(at: now)
                    host.frameTiming.didUpdate(host.runtime, at: now)
                    return host.runtime.state
                }, unchanged: { _ in
                    self.unchanged && self.blend == self.configuredBlend && !self.needsRead
                }, configure: { frame, release in
                    self.log.append(frame == nil ? "probe" : "configure")
                    if let frame {
                        self.received.append(frame)
                        if self.configuredBlend != self.blend {
                            release()
                            self.log.append("blend")
                            self.configuredBlend = self.blend
                        }
                        if self.usage.step(.preAcquire(needed: self.needsRead)) != nil {
                            release()
                            self.log.append("copy")
                        }
                    }
                    return self.valid
                }, acquire: { () -> AndroidSurfaceAcquire<Int> in
                    self.log.append("acquire")
                    if self.wait > 0 { Thread.sleep(forTimeInterval: self.wait) }
                    if let reason = self.failure { return .missed(reason) }
                    return .ready(42)
                }, present: { frame, drawable in
                    #expect(drawable == 42 && frame == host.runtime.state)
                    self.log.append("present")
                    self.usage.notePresented(used: self.needsRead)
                    return .presented
                })
            }
        }
    }

    @Test func unchangedStepsOnceAndKeepsBlendChangesAndRecoveryLive() {
        let probe = Probe()
        let host = probe.host()
        #expect(probe.draw(host, at: 0).drew)
        let before = host.runtime.state
        probe.unchanged = true
        let skipped = probe.draw(host, at: 1)
        #expect(!skipped.drew && probe.log == ["step"])
        #expect(host.runtime.state == before + 1)
        #expect(host.surfaceHealth == .ready)
        probe.blend.toggle()
        #expect(probe.draw(host, at: 2).drew)
        #expect(probe.log == ["step", "configure", "blend", "acquire", "present"])
        probe.unchanged = false
        probe.failure = .timeout
        for i in 0..<Int(EmbedSurfaceHealth.maxLostRetries) {
            _ = probe.draw(host, at: Double(i) + 3)
        }
        probe.unchanged = true
        probe.failure = nil
        #expect(probe.draw(host, at: 20).drew)
        #expect(probe.log == ["probe", "acquire", "step", "configure", "present"])
    }

    @Test func blendAndCopyChangesLandBeforeOneAcquisition() {
        let probe = Probe()
        let host = probe.host()
        probe.blend = true
        probe.needsRead = true
        #expect(probe.draw(host, at: 1).drew)
        #expect(probe.log == ["step", "configure", "blend", "copy", "acquire", "present"])
        #expect(probe.usage == .active)
        probe.usage = .pendingDowngrade
        #expect(probe.draw(host, at: 2).drew)
        #expect(probe.log == ["step", "configure", "acquire", "present"])
        #expect(probe.usage == .active)
        probe.usage = .pendingDowngrade
        probe.needsRead = false
        #expect(probe.draw(host, at: 3).drew)
        #expect(probe.log == ["step", "configure", "copy", "acquire", "present"])
        #expect(probe.usage == .framebufferOnly)
        #expect(probe.received == [1, 2, 3])
    }

    @Test func aMissAfterSteppingConsumesTheClockAndNeverDoublePolls() {
        let probe = Probe()
        let host = probe.host()
        #expect(probe.draw(host, at: 0).drew)
        for (index, reason) in [EmbedSurfaceMissed.timeout, .outdated].enumerated() {
            probe.failure = reason
            let target = Double(index + 1) / 60
            host.update { counter, _ in counter += 10 }
            let before = host.runtime.state
            let missed = probe.draw(host, at: target)
            #expect(!missed.drew && missed.animating)
            #expect(probe.log == ["step", "configure", "acquire"])
            #expect(host.runtime.state == before + 1)
            #expect(host.frameTiming.clock.lastTarget == target)
        }
        probe.failure = nil
        #expect(probe.draw(host, at: 0.1).drew)
        #expect(host.surfaceHealth == .ready)
        #expect(host.runtime.state == 24)
    }

    @Test func exhaustedSurfaceProbesBeforeSteppingThenResumesNormalOrder() {
        let probe = Probe()
        let host = probe.host()
        probe.failure = .timeout
        for i in 0..<Int(EmbedSurfaceHealth.maxLostRetries) {
            _ = probe.draw(host, at: Double(i) / 60)
        }
        #expect(host.surfaceHealth == .gaveUp)
        let before = host.frameTiming.clock.lastTarget
        #expect(!probe.draw(host, at: 0.15).drew)
        #expect(probe.log == ["probe", "acquire"])
        #expect(host.frameTiming.clock.lastTarget == before)
        probe.failure = nil
        probe.needsRead = true
        #expect(probe.draw(host, at: 0.2).drew)
        #expect(probe.log == ["probe", "acquire", "step", "configure", "copy", "acquire", "present"])
        #expect(host.surfaceHealth == .ready)
        #expect(probe.draw(host, at: 0.3).drew)
        #expect(probe.log == ["step", "configure", "acquire", "present"])
    }

    @Test func suspendedAndFailedConfigurationsSkipAcquisition() {
        let probe = Probe()
        let host = probe.host()
        #expect(probe.draw(host, at: 0).drew)
        let before = host.frameTiming.clock.lastTarget
        host.resize(viewport: Vec2(0, 24))
        host.update { count, _ in count += 1 }
        let skip = probe.draw(host, at: 1)
        #expect(!skip.drew && skip.cpuUs == 0 && probe.log.isEmpty)
        #expect(host.frameTiming.clock.lastTarget == before)
        #expect(host.runtime.hasPendingCommit)
        host.resize(viewport: Vec2(24, 24))
        probe.valid = false
        #expect(!probe.draw(host, at: 2).drew)
        #expect(probe.log == ["step", "configure"])
        #expect(host.surfaceHealth == .gaveUp)
    }

    @Test func stageScopesExcludeWaitAndMaskOuterObserversOnSuccessAndMiss() {
        let probe = Probe()
        let host = probe.host()
        var outerEvents: [FrameStageEvent] = []
        let outer = HostObservability(WindowObservability(onFrameStage: { outerEvents.append($0) }))
        probe.wait = 0.018
        outer.withScopedStages(seq: 17) {
            for seq in 0...1 {
                if seq == 1 { probe.failure = .timeout }
                let start = RuneExecutionContext.uptimeNanoseconds
                let frame = probe.draw(host, at: Double(seq) / 60)
                let elapsedUs = (RuneExecutionContext.uptimeNanoseconds &- start) / 1000
                #expect(frame.drew == (seq == 0))
                #expect(host.frameTiming.acquisitionNanoseconds >= 15_000_000)
                #expect(elapsedUs >= frame.cpuUs + 15_000)
            }
        }
        #expect(outerEvents.isEmpty)
        let stages = probe.events.filter { $0.boundary == .begin && ($0.stage == .runtime || $0.stage == .acquire) }
        #expect(stages.map(\.seq) == [0, 0, 1, 1])
        #expect(stages.map(\.stage) == [.runtime, .acquire, .runtime, .acquire])
    }
}
