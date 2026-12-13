import Foundation
import Testing
@testable import Rune
@testable import RuneFX

struct FxSamplesAndClipTests {
    private static func blurReference(_ input: [Float], radius: Float, wrap: Bool) -> [Float] {
        let n = input.count
        let r = min(Int((radius * 0.58).rounded()), n / 2 - 1)
        guard r > 0 else { return input }
        func index(_ i: Int) -> Int {
            if wrap { return ((i % n) + n) % n }
            return max(0, min(n - 1, i))
        }
        let weight = 1 / Float(r * 2 + 1)
        var source = input
        for _ in 0..<3 {
            var accumulator: Float = 0
            for k in -r...r { accumulator += source[index(k)] }
            source = (0..<n).map { i in
                let result = accumulator * weight
                accumulator += source[index(i + 1 + r)] - source[index(i - r)]
                return result
            }
        }
        return source
    }

    @Test func walkingWindowMatchesIndexedBlurForArcsAndLoops() {
        for n in [0, 1, 2, 3, 4, 5, 8, 15, 64, 129, 512, 1024] {
            let source = (0..<n).map { RuneFXCPU.u01(UInt32($0)) * 2 - 1 }
            for radius: Float in [-1, 0, 0.8, 1, 3.7, 64, 1000] {
                for wrap in [false, true] {
                    let actual = RuneFXCPU.blur3(source, radius: radius, wrap: wrap)
                    let expected = Self.blurReference(source, radius: radius, wrap: wrap)
                    #expect(actual.map(\.bitPattern) == expected.map(\.bitPattern))
                }
            }
        }
    }

    @Test func packedSamplesDoNotLeakPaddingAcrossRuns() {
        var packed: [SIMD4<Float>] = [SIMD4(1, 2, 3, 4)]
        var flat: [Float] = [1, 2, 3, 4]
        for n in 0..<36 {
            let source = (0..<n).map { RuneFXCPU.u01(UInt32($0)) }
            RuneFXCPU.pushSamples(&packed, source)
            flat.append(contentsOf: source)
            while !flat.count.isMultiple(of: 4) { flat.append(0) }
        }
        let unpacked = packed.flatMap { [$0.x, $0.y, $0.z, $0.w] }
        #expect(unpacked == flat)
    }

    @Test func inlineStopsKeepTheHeadOfThePaletteAndAlwaysProduceAColor() {
        let palette: [UInt32] = [0xff00ff, 0xcc33aa, 0xaaff00, 0x271a13, 0x000000, 0xffffff, 0x777777]
        for count in 0...palette.count {
            let source = Array(palette.prefix(count))
            let stops = Stops.hex(source)
            let expected = count == 0 ? [Rgb(0, 0, 0)] : source.prefix(6).map { rgb($0) }
            #expect(stops == Stops(source.map { rgb($0) }))
            #expect(stops.colors == expected)
            #expect(Array(stops) == expected)
            #expect(stops.count == expected.count)
            #expect(stops.last == expected.last)
        }
    }

    @Test func packagedShadersNeverIncludeFilesFromOtherTargets() throws {
        let root = try #require(RuneFXShaders.resourceBundle.resourceURL)
        let gl = root.appendingPathComponent("GL")
        let files = try FileManager.default.contentsOfDirectory(at: gl, includingPropertiesForKeys: nil)
        #expect(files.contains { $0.lastPathComponent == "common.glsl" })
        for file in files where ["frag", "vert", "glsl"].contains(file.pathExtension) {
            let source = try String(contentsOf: file, encoding: .utf8)
            #expect(!source.contains("#include"), "Unexpected external include in \(file.lastPathComponent)")
        }
        let includes = RuneFXShaders.commonPrelude.split(separator: "\n").filter { $0.hasPrefix("#include") }
        #expect(includes == ["#include <metal_stdlib>"])
    }

    #if canImport(CRuneGL)
    @Test func effectsUseTheRendererClipAndSlantHelpersByteForByte() throws {
        func clip(_ source: String) throws -> String {
            let s = source.replacingOccurrences(of: "\r\n", with: "\n")
            let begin = try #require(s.range(of: "// Rune clip begin."))
            let end = try #require(s.range(of: "// Rune clip end."))
            #expect(begin.upperBound < end.lowerBound)
            return String(s[begin.lowerBound..<end.upperBound])
        }
        let resource = try #require(RuneFXShaders.resourceBundle.url(
            forResource: "common.glsl", withExtension: nil, subdirectory: "GL"))
        let effects = try clip(String(contentsOf: resource, encoding: .utf8))
        let rune = try clip(PortableGLRenderer.bundledShader("frame.frag"))
        #expect(effects.contains("float sd_slanted("))
        #expect(effects.contains("float clip_alpha_stops("))
        #expect(effects == rune)
    }
    #endif
}
