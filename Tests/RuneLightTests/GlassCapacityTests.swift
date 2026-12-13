import Foundation
import Rune
import Testing
@testable import RuneLight
#if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
import CRuneGL
#endif

@Suite("RuneLight glass storage and pyramid", .serialized)
struct GlassCapacityTests {
    @Test func boundedByStorageBindingSizeAndExactShaderCount() {
        let slab = MemoryLayout<Glass>.stride
        let lamp = MemoryLayout<GlassLight>.stride
        for stride in [slab, lamp] {
            let capacity = maxStorageItems(bufferSize: 256 << 20, bindingSize: 128 << 20, stride: stride)
            #expect(capacity == (128 << 20) / stride)
            #expect(maxStorageItems(bufferSize: .max, bindingSize: .max, stride: stride) == 1 << 24)
        }
        #expect(maxStorageItems(bufferSize: 1000, bindingSize: 4096, stride: slab) == 10)
        #expect(maxStorageItems(bufferSize: 4096, bindingSize: 1000, stride: slab) == 10)
        #expect(maxStorageItems(bufferSize: 4096, bindingSize: 1000, stride: lamp) == 31)
        #expect(maxStorageItems(bufferSize: 95, bindingSize: 95, stride: slab) == 0)
        #expect(maxStorageItems(bufferSize: 1024, bindingSize: 1024, stride: 0) == 0)
        #expect(maxStorageItems(bufferSize: 0, bindingSize: 0, stride: slab) == 0)
        #expect(Int(Float(maxShaderCount)) == maxShaderCount)
        #if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
        let records = GLRecordTexture(words: 6)
        #expect(records.maximum(dimension: 5) == 0)
        #expect(records.maximum(dimension: 16) == 32)
        #expect(records.maximum(dimension: 16384) == maxShaderCount)
        #endif
    }

    @Test func capacityGrowthIsBoundedAndPreflightIsAtomic() throws {
        let cases: [(Int, Int, Int, Int?)] = [
            (8, 0, 1024, 8), (8, 8, 1024, 8), (32, 32, 1024, 32),
            (8, 9, 1024, 16), (16, 16, 1024, 16), (16, 17, 1024, 32),
            (32, 33, 1024, 64), (64, 65, 1024, 128), (8, 9, 10, 10),
            (10, 10, 10, 10), (10, 11, 10, nil), (0, 0, 0, 0), (0, 1, 0, nil),
            (8, maxShaderCount, maxShaderCount, maxShaderCount), (8, .max, maxShaderCount, nil)
        ]
        for (current, count, limit, planned) in cases {
            #expect(nextStorageCapacity(current: current, needed: count, maxCapacity: limit) == planned)
        }
        let first = GlassCapacities(glass: 8, lights: 32)
        let maximum = GlassCapacities(glass: 64, lights: 128)
        let grown = try first.accommodating(glass: 12, lights: 40, maximum: maximum)
        #expect(grown == GlassCapacities(glass: 16, lights: 64))
        #expect(try grown.accommodating(glass: 4, lights: 10, maximum: maximum) == grown)
        for (glass, lights) in [(65, 10), (20, 129)] {
            let expected = GlassCapacityError(glass: glass, maxGlass: 64, lights: lights, maxLights: 128)
            #expect(throws: expected) {
                try grown.accommodating(glass: glass, lights: lights, maximum: maximum)
            }
            let message = "glass render input exceeds capacity: \(glass) slabs (max 64), \(lights) lights (max 128)"
            #expect(expected.description == message)
        }
    }

    @Test func baseMipRoundsUpThenHalvesAndClampsShortAxes() {
        let cases: [(UInt32, UInt32, UInt32, UInt32, UInt32)] = [
            (0, 0, 1, 1, 1), (1, 3, 1, 2, 2), (64, 64, 32, 32, 6),
            (101, 77, 51, 39, 6), (127, 95, 64, 48, 7), (160, 90, 80, 45, 7),
            (1, 4096, 1, 2048, 7), (.max, .max, 1 << 31, 1 << 31, 7)
        ]
        for (w, h, width, height, levels) in cases {
            let dims = glassPyramidDimensions(width: w, height: h)
            #expect(dims.width == width && dims.height == height && dims.levels == levels)
        }
    }

    #if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
    private static let unlit = GlassSettings(env: 0, shadow: 0, shadowOffset: .zero, shadowBlur: 1, caustic: 0)

    private func flat(_ x: Int, _ y: Int, _ w: Int, _ h: Int, rgb: SIMD3<Int>) -> Glass {
        func absorption(_ channel: Int) -> Float {
            channel == 0 ? 2 : -logf(Float(channel) / 255) / 10
        }
        let tint = SIMD3(absorption(rgb.x), absorption(rgb.y), absorption(rgb.z))
        return Glass.rounded(Float(x), Float(y), Float(w), Float(h), radius: 0)
            .thickness(10).bevel(1).gap(0).dome(0).ior(1).dispersion(0).frost(0).tint(tint).rimGlow(0)
    }

    @Test func slabAndLightGrowthPreservesOrderAndSkipsStaleTails() throws {
        let probe = try LightGLProbe(96, 80)
        let renderer = try GlassGLRenderer(resolve: OffscreenGLContext.resolve)
        defer { renderer.close() }
        let white = try probe.input { _, _ in SIMD4(repeating: 1) }
        let black = try probe.input { _, _ in SIMD4(0, 0, 0, 1) }
        let output = try probe.target(RuneGLPassRGBA8)
        #expect(renderer.maxGlass >= 12 && renderer.maxLights >= 40)
        #expect(renderer.glassCapacity == 8 && renderer.lightCapacity == 32)

        func draw(_ slabs: [Glass], _ lights: [GlassLight] = [], base: UInt32) throws -> (Int, Int) -> SIMD4<UInt8> {
            try renderer.render(glass: slabs, lights: lights, settings: Self.unlit, width: 96, height: 80,
                                backdrop: base, fluence: black, framebuffer: output.framebuffer)
            return try probe.read8(output)
        }

        var slabs = [Glass]()
        var probes = [(Int, Int, SIMD3<Int>)]()
        for k in 0..<12 {
            let x = 6 + k % 4 * 22, y = 10 + k / 4 * 22
            let color = SIMD3(255 - k * 18, 0, 20 + k * 18)
            slabs.append(flat(x, y, 16, 16, rgb: color))
            probes.append((x + 8, y + 8, color))
        }
        let forward = try draw(slabs, base: white)
        let textures = renderer.pyramidTargets.map(\.texture)
        #expect(renderer.glassCapacity == 16)
        for (x, y) in [(2, 2), (25, 18), (47, 40), (93, 77)] {
            let gap = forward(x, y)
            #expect(gap.x >= 254 && gap.y >= 254 && gap.z >= 254)
        }
        let reverse = try draw(slabs.reversed(), base: white)
        let shrunk = try draw(Array(slabs.prefix(2)), base: white)
        #expect(renderer.glassCapacity == 16)
        for (k, sample) in probes.enumerated() {
            let (x, y, color) = sample
            let original = forward(x, y)
            let after = shrunk(x, y)
            for i in 0..<3 {
                #expect(abs(Int(original[i]) - color[i]) <= 2)
                if k < 2 {
                    #expect(abs(Int(after[i]) - color[i]) <= 2)
                } else {
                    #expect(after[i] >= 254)
                }
            }
        }
        var drift = 0
        for y in 0..<80 {
            for x in 0..<96 {
                let a = forward(x, y), b = reverse(x, y)
                for i in 0..<4 { drift = max(drift, abs(Int(a[i]) - Int(b[i]))) }
            }
        }
        #expect(drift <= 1)
        var stacked = Array(slabs.prefix(8))
        stacked.append(flat(20, 54, 32, 16, rgb: SIMD3(255, 0, 0)))
        stacked.append(flat(20, 54, 32, 16, rgb: SIMD3(0, 0, 255)))
        let blue = try draw(stacked, base: white)(36, 62)
        #expect(blue.x <= 2 && blue.y <= 2 && blue.z >= 253)
        stacked.swapAt(8, 9)
        let red = try draw(stacked, base: white)(36, 62)
        #expect(red.x >= 253 && red.y <= 2 && red.z <= 2)

        let slab = flat(8, 8, 80, 64, rgb: SIMD3(repeating: 255)).ior(1.5).frost(0.5)
        let lamp = GlassLight(pos: SIMD4(48.5, 40.5, 20, 5), color: SIMD4(6, 0, 0, 0))
        var lights = [GlassLight](repeating: lamp, count: 40)
        lights[32].color.y = 250
        lights[39].color.z = 250
        let all = try draw([slab], lights, base: black)(48, 40)
        #expect(renderer.lightCapacity == 64)
        #expect((144...160).contains(all.x))
        #expect((150...166).contains(all.y) && (150...166).contains(all.z))
        let reordered = try draw([slab], lights.reversed(), base: black)(48, 40)
        for i in 0..<3 { #expect(abs(Int(all[i]) - Int(reordered[i])) <= 1) }
        let first = try draw([slab], Array(lights.prefix(32)), base: black)(48, 40)
        #expect((114...128).contains(first.x))
        #expect(Int(all.x) - Int(first.x) > 20 && first.y == 0 && first.z == 0)
        let none = try draw([slab], base: black)(48, 40)
        #expect(none.x == 0 && none.y == 0 && none.z == 0)
        #expect(renderer.lightCapacity == 64 && renderer.glassCapacity == 16)
        #expect(renderer.pyramidTargets.map(\.texture) == textures)
    }

    @Test func evenAndOddMipEdgesRemainSymmetric() throws {
        let cases: [(Int, Int, Int, Float, Float)] = [
            (64, 64, 8, 1, 40), (101, 77, 8, 1, 40), (101, 77, 8, 0.35, 0),
            (127, 95, 10, 1, 140), (127, 95, 8, 0.35, 0), (160, 90, 10, 1, 80)
        ]
        let probe = try LightGLProbe()
        let renderer = try GlassGLRenderer(resolve: OffscreenGLContext.resolve)
        defer { renderer.close() }
        for (w, h, stripe, frost, thickness) in cases {
            probe.width = w
            probe.height = h
            let output = try probe.target(RuneGLPassRGBA8)
            let black = try probe.input { _, _ in SIMD4(0, 0, 0, 1) }
            let slab = flat(-16, -16, w + 32, h + 32, rgb: SIMD3(repeating: 255))
                .frost(frost).thickness(thickness)
            func draw(horizontal: Bool) throws -> (Int, Int) -> SIMD4<UInt8> {
                let stripes = try probe.input { x, y in
                    let i = horizontal ? x : y
                    let extent = horizontal ? w : h
                    return SIMD4(i < stripe ? 1 : 0, i >= extent - stripe ? 1 : 0, y >= h - stripe ? 1 : 0, 1)
                }
                try renderer.render(glass: [slab], settings: Self.unlit, width: w, height: h,
                                    backdrop: stripes, fluence: black, framebuffer: output.framebuffer)
                return try probe.read8(output)
            }
            let horizontal = try draw(horizontal: true), vertical = try draw(horizontal: false)
            let levels = renderer.pyramidTargets
            for (i, level) in levels.enumerated() {
                #expect(level.width == max(1, ((w + 1) / 2) >> i))
                #expect(level.height == max(1, ((h + 1) / 2) >> i))
            }
            var drift = 0, transpose = 0
            var peaks = [Int](repeating: 0, count: 4)
            for y in 0..<h {
                for x in 0..<w {
                    let samples = [Int(horizontal(x, y).x), Int(horizontal(w - x - 1, y).y),
                                   Int(vertical(x, y).x), Int(vertical(x, h - y - 1).y)]
                    drift = max(drift, abs(samples[0] - samples[1]), abs(samples[2] - samples[3]))
                    for i in 0..<4 { peaks[i] = max(peaks[i], samples[i]) }
                    if w == h { transpose = max(transpose, abs(Int(horizontal(x, y).y) - Int(horizontal(y, x).z))) }
                }
            }
            #expect(peaks.allSatisfy { $0 >= 30 }, "Missing stripe \(w)×\(h), \(peaks)")
            #expect(drift <= (w == h ? 1 : 2), "Asymmetric pyramid \(w)×\(h), \(drift)")
            if w == h {
                #expect((88...98).contains(peaks[0]))
                #expect(transpose <= 1)
            }
        }
    }
    #endif
}
