import Foundation
import Testing
@testable import Rune

@Suite("Per-device shader module trimming")
struct ShaderCachePurgeTests {
    @Test func activeTrimWaitsForLastBuildAndPurgesOnce() {
        let start = ContinuousClock.now
        func at(_ seconds: Int) -> ContinuousClock.Instant { start + .seconds(seconds) }
        var state = ShaderCachePurge.clean
        #expect(state.step(.activeTrim(start)) == .dropLocal)
        #expect(state.step(.compiled(start)) == .keep)
        #expect(state.step(.activeTrim(at(4))) == .keep)
        #expect(state.step(.compiled(at(31))) == .keep)
        #expect(state.step(.activeTrim(start)) == .keep)
        #expect(state.step(.activeTrim(at(35))) == .keep)
        #expect(state.step(.activeTrim(at(36))) == .purge)
        #expect(state == .clean)
        #expect(state.step(.activeTrim(at(120))) == .dropLocal)
        #expect(state.step(.compiled(at(121))) == .keep)
        #expect(state.step(.release) == .purge)
        #expect(state.step(.activeTrim(at(200))) == .dropLocal)
    }

    @Test func activeTrimSkipsBuildsAndGuardsTheDriverClear() {
        let start = ContinuousClock.now
        let gate = ShaderBuildGate()
        gate.withBuild(at: start) {}
        gate.withBuild(at: start + .seconds(61)) {
            let skipped = !gate.trim(at: start + .seconds(60)) { _ in Issue.record("Trim interrupted a shader build") }
            #expect(skipped)
        }
        var effects: [ShaderCachePurge.Effect] = []
        gate.trim(at: start + .seconds(62)) { effects.append($0) }
        gate.trim(at: start + .seconds(121)) { effect in
            #expect(!gate.canStartBuild)
            let nested = gate.trim(at: start + .seconds(221)) { _ in Issue.record("Reentered a device purge") }
            #expect(!nested)
            effects.append(effect)
        }
        #expect(gate.canStartBuild)
        #expect(effects == [.keep, .purge])
    }

    @Test func siblingWindowsShareCooldownButKeepTheirCompiledPipelines() throws {
        final class Device {}
        let device = Device()
        let id = ObjectIdentifier(device)
        let registry = DevicePipelineRegistry()
        let first = registry.register(id)
        let second = registry.register(id)
        defer { withExtendedLifetime((device, first, second)) {} }
        let gate = try #require(registry.shaderBuilds(for: id))
        let result = registry.resolve(device: id, family: "blur_atlas", module: 1, variant: 0) {
            let trimmed = gate.trim(at: .now) { _ in Issue.record("Reclaimed a library before pipeline publication") }
            #expect(!trimmed)
            return 42
        }
        #expect(result == 42)
        var effects: [ShaderCachePurge.Effect] = []
        gate.trim(at: .now) { effects.append($0) }
        let later = ContinuousClock.now + .seconds(60)
        gate.trim(at: later) { effects.append($0) }
        let cached = registry.resolve(device: id, family: "blur_atlas", module: 1, variant: 0) { 0 }
        #expect(result == cached)
        registry.shaderBuilds(for: id)?.trim(at: later + .seconds(120)) { effects.append($0) }
        #expect(effects == [.keep, .purge, .dropLocal])
        first.evict()
        #expect(registry.shaderBuilds(for: id) == nil)
        let next = registry.register(id)
        defer { withExtendedLifetime(next) {} }
        #expect(registry.shaderBuilds(for: id) !== gate)
    }
}
