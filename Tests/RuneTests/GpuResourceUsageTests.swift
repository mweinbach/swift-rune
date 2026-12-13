import Testing
import RuneRef
@testable import Rune

@Suite("Renderer GPU resources")
struct GpuResourceUsageTests {
    @Test("Texture and buffer totals have stable names and independent counts")
    func totals() {
        var usage = GpuResourceUsage(deviceEpoch: 7, windowID: 5)
        usage[.layerTargetsLive].add(bytes: 40)
        usage[.layerTargetsRetained].add(bytes: 60, count: 2)
        usage[.layerTargetsSpare].add(bytes: 20)
        usage[.glyphAtlas].add(bytes: 9)
        usage[.uniformBuffers].add(bytes: 80)
        #expect(GpuResourceKind.allCases.count == 15)
        #expect(usage.layerTargetTotals.bytes == 120)
        #expect(usage.layerTargetTotals.count == 4)
        #expect(usage.textureTotals.bytes == 129)
        #expect(usage.bufferTotals.bytes == 80)
        #expect(usage.total.count == 6)
        #expect(usage.formatSummary() == "total=209B(6) textures=129B(5) buffers=80B(1) layer_targets_live=40B(1) layer_targets_retained=60B(2) layer_targets_spare=20B(1) glyph_atlas=9B(1) uniform_buffers=80B(1)")
    }

    @Test("Per-kind and aggregate counters saturate independently")
    func saturation() {
        var usage = GpuResourceUsage()
        usage[.imageAtlas].add(bytes: .max, count: .max)
        let previous = usage
        usage[.imageAtlas].add(bytes: 1)
        #expect(previous == usage)
        usage[.instanceBuffers].add(bytes: 1)
        #expect(previous != usage)
        #expect(usage.total.bytes == .max)
        #expect(usage.total.count == .max)
    }

    @Test("An offscreen draw reports actual atlas storage and reusable buffer capacities")
    func livePools() throws {
        let renderer: OffscreenGPURenderer
        do {
            renderer = try OffscreenGPURenderer()
        } catch OffscreenRenderError.unavailable {
            return
        }
        let frame = RenderFrame(width: 32, height: 24,
                                glyphs: R8Atlas(width: 7, height: 11),
                                images: RGBA8Atlas(width: 8, height: 9),
                                instances: [RenderInstance(rect: SIMD4(0, 0, 12, 12), fill: SIMD4(repeating: 1))])
        _ = try renderer.renderOffscreen(frame)
        let usage = renderer.gpuResourceUsage(windowID: 73)
        #expect(usage.windowID == 73)
        #expect(usage.deviceEpoch == renderer.deviceKey.rawValue)
        #expect(usage.bytes(.glyphAtlas) == 77)
        #expect(usage.count(.glyphAtlas) == 1)
        #expect(usage.bytes(.imageAtlas) >= 8 * 9 * 4)
        #expect(usage.bytes(.instanceBuffers) >= UInt64(MemoryLayout<RenderInstance>.stride))
        #expect(usage == renderer.gpuResourceUsage(windowID: 73))
        #if canImport(CRuneOffscreenGL) && !canImport(Metal)
        #expect(usage.bytes(.damageCopy) == 32 * 24 * 4)
        let before = renderer.windowResidency(windowID: 73)
        #expect(before.gpuLogicalTotals.allocatedBytes == usage.total.bytes)
        renderer.releaseDamageCopy()
        let released = renderer.gpuResourceUsage(windowID: 73)
        #expect(released[.damageCopy].isEmpty)
        #expect(released[.imageAtlas] == usage[.imageAtlas])
        #expect(released[.glyphAtlas] == usage[.glyphAtlas])
        _ = try renderer.renderOffscreen(frame)
        #expect(renderer.gpuResourceUsage()[.damageCopy] == usage[.damageCopy])
        renderer.gl.giveBackForWindowRest(all: true)
        #expect(renderer.gpuResourceUsage()[.instanceBuffers].isEmpty)
        #endif
    }
}
