// crates/rune/examples/gradient_triangle_parity/main.rs
import Foundation
import Rune

/// Research gate only. Compare a separately compiled banded pipeline to
/// production, including a continuous ramp which must differ from the reference.
@main
enum GradientTriangleParity {
    static let formats = [OFFSCREEN_FORMAT, OFFSCREEN_FORMAT_LINEAR, OFFSCREEN_FORMAT_WIDE_COLOR]

    static func name(_ format: GpuTextureFormat) -> String {
        switch format {
        case .rgba8Unorm: "Rgba8Unorm(srgb)"
        case .rgba8UnormSrgb: "Rgba8UnormSrgb(lin)"
        case .rgba16Float: "Rgba16Float(hdr)"
        default: format.rawValue
        }
    }

    struct Run {
        let gated: EmitStats
        let gatedCount: Int
        let gatedDiff: PixelDiff
        let ungatedCount: Int
        let ungatedDiff: PixelDiff
        let continuousDiff: PixelDiff?

        func report(_ label: String) -> String {
            func ratio(_ n: Int, _ d: Int) -> Double { d == 0 ? 0 : Double(n) / Double(d) }
            func reduction(_ n: Int, _ d: Int) -> String {
                String(format: "%.2fx, %+d B", ratio(n, d), (n - d) * MemoryLayout<RenderInstance>.stride)
            }
            let considered = gated.eligible + gated.fallback
            let percent = String(format: "%.1f", 100 * ratio(gated.eligible, considered))
            var line = "[\(label)] T_legacy=\(gated.legacy) -> T_hybrid=\(gatedCount) (\(reduction(gated.legacy, gatedCount)))"
            line += " | eligible=\(gated.eligible)/\(considered) (\(percent)%, eligible_only="
            line += "\(reduction(gated.legacyEligible, gated.eligible))) | GATED \(gatedDiff)"
            line += "\n    ears: total=\(gated.total) eligible=\(gated.eligible) solid_outer=\(gated.solid)"
            line += " fallback=\(gated.fallback) (fallback_tris=\(gated.fallbackTriangles)) | rejects: \(gated.reasons)"
            line += "\n    ungated probe: T_legacy=\(gated.legacy) -> E_all=\(ungatedCount) "
            line += "(\(reduction(gated.legacy, ungatedCount))) | \(ungatedDiff)"
            if let continuousDiff { line += "\n    continuous control (8 px ramp): \(continuousDiff)" }
            return line
        }
    }

    struct Summary: CustomStringConvertible {
        var checks = 0, failures = 0, eligible = 0, controls = 0, divergent = 0
        var passed: Bool { failures == 0 && eligible > 0 && controls > 0 && divergent == controls }
        var description: String {
            "SUMMARY: checks=\(checks), gated_exact_zero_byte_diff=\(checks - failures)/\(checks), "
                + "gated_failures=\(failures), total_eligible_ears=\(eligible), "
                + "continuous_control_diverged=\(divergent)/\(controls)"
        }

        mutating func add(_ run: Run, format: GpuTextureFormat) {
            checks += 1
            if run.gatedDiff.bytes > 0 { failures += 1 }
            if format == OFFSCREEN_FORMAT { eligible += run.gated.eligible }
            if let diff = run.continuousDiff {
                controls += 1
                if diff.bytes > 0 { divergent += 1 }
            }
        }
    }

    #if canImport(Metal) || os(Linux) || os(Windows)
    static func compare(_ fixture: Fixture, renderer: OffscreenGPURenderer,
                        device: GpuFrameDevice, pipeline: BandedPipeline) throws -> Run {
        let srgb = renderer.srgbBlend, format = renderer.format
        let runtime = Runtime(state: fixture, viewport: fixture.viewport, pixelScale: fixture.scale,
                              systemDark: true, view: Fixture.view)
        runtime.setSrgbBlend(srgb)
        let frame = try renderer.frame(runtime, at: 0)
        let instances = frame.instances
        guard !instances.contains(where: { $0.params.y == KIND_LAYER }) else {
            throw ProbeFailure("\(fixture.name) unexpectedly opened a layer")
        }
        let count = instances.count { $0.params.y == KIND_TRIANGLE }
        guard let first = instances.first(where: { $0.params.y == KIND_TRIANGLE }) else {
            throw ProbeFailure("\(fixture.name) emitted no triangles")
        }
        let target = try Offscreen(device: device, width: frame.width, height: frame.height, format: format)
        try renderer.renderRuntimeToOffscreen(runtime, target: target)
        let reference = try target.read()
        let candidate = try device.makeTexture(width: frame.width, height: frame.height, format: format,
                                               usage: [.renderAttachment, .copySrc])
        func run(_ mode: EmitMode) throws -> (stats: EmitStats, count: Int, diff: PixelDiff) {
            let packing = Packing(fixture, srgb: srgb, clip: first.clip, fade: first.fade, mode: mode)
            guard packing.stats.legacy == count else {
                throw ProbeFailure("\(fixture.name) replay emitted \(packing.stats.legacy) triangles, production emitted \(count)")
            }
            let packed = packing.stream.instances
            let pixels = try pipeline.render(packed, into: candidate, clear: frame.clearColor, stops: frame.fadeStops)
            return (packing.stats, packed.count, try PixelDiff(reference, pixels, width: frame.width, format: format))
        }
        let gated = try run(.gated)
        let ungated = try run(.ungated)
        let control = fixture.continuousControl ? try run(.continuous).diff : nil
        return Run(gated: gated.stats, gatedCount: gated.count, gatedDiff: gated.diff,
                   ungatedCount: ungated.count, ungatedDiff: ungated.diff, continuousDiff: control)
    }
    #endif

    static func execute() throws -> Summary {
        #if canImport(Metal) || os(Linux) || os(Windows)
        let renderer = try OffscreenGPURenderer()
        let device = try GpuFrameDevice(renderer)
        let fixtures = Fixture.all()
        var summary = Summary()
        print("=== Banded 2-Stop Gradient Triangle Parity Probe ===\nadapter: \(renderer.adapter)\n")
        for format in formats {
            try renderer.setFormat(format)
            let pipeline = try BandedPipeline(device: device, format: format)
            print("--- Target Format: \(name(format)) ---")
            for fixture in fixtures where format == OFFSCREEN_FORMAT || fixture.multiFormat {
                if format == OFFSCREEN_FORMAT { print("fixture \(fixture.name): \(fixture.description)") }
                let run = try compare(fixture, renderer: renderer, device: device, pipeline: pipeline)
                print(run.report("\(fixture.name) | \(name(format))"))
                summary.add(run, format: format)
            }
        }
        return summary
        #else
        throw ProbeFailure("The parity probe requires a Metal or desktop GL device")
        #endif
    }

    static func main() {
        do {
            let summary = try execute()
            print(summary)
            if CommandLine.arguments.contains("--strict"), !summary.passed {
                throw ProbeFailure("Strict comparison requires exact gated pixels, eligible triangles and divergent controls")
            }
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }
}
