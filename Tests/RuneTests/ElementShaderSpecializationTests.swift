import Foundation
import Testing
@testable import Rune

@Suite("Shader pipeline constant identity")
struct ElementShaderSpecializationTests {
    @Test func specializationsUseResolvedSourceAndPreserveCustomEntries() throws {
        let spec = ShaderSpec("""
        @id(7) override opacity: f32;
        @fragment fn fade(@builtin(position) p: vec4f) -> @location(0) vec4f {
            return vec4f(p.xy, 0.0, opacity);
        }
        """, entryPoint: "fade")
        let half = try spec.specializing(["7": 0.5])
        let same = try spec.specializing(["7": 0.5, "unreferenced": 3])
        let opaque = try spec.specializing(["7": 1])
        #expect(half == same)
        #expect(half.contentHash != opaque.contentHash)
        #expect(half.entryPoint == spec.entryPoint)
        #expect(half.language == .wgsl)
        #expect(try ElementShaderMSL.source(for: half).contains("constant float opacity = 0.5f;"))
        var gl = try WGSLToGLSL(opaque.source)
        #expect(try gl.translate(entryPoint: "fade").contains("wg_opacity"))
        #expect(throws: ElementShaderSourceError.self) { try spec.specializing(["opacity": 1]) }
        #expect(throws: ElementShaderSourceError.self) { try ShaderSpec.msl("").specializing(["7": 1]) }
    }

    @Test func everyBundledGaussianModeSpecializesWithoutChangingShaderBodies() throws {
        let bundle = DefaultFonts.resourceBundle
        let resource = try #require(bundle.url(
            forResource: "rune-webgpu-gaussian", withExtension: "wgsl", subdirectory: "Web"
        ) ?? bundle.resourceURL?.appendingPathComponent("Web/rune-webgpu-gaussian.wgsl"))
        let shader = try String(contentsOf: resource, encoding: .utf8)
        let vs = try #require(shader.range(of: "@vertex")?.lowerBound)
        var sources: Set<String> = []
        for (mode, additive) in [(0, false), (0, true), (2, false), (2, true), (3, false)] {
            let constant = try WGSLToMSL.resolvingOverrides(
                shader, constants: ["MODE": Double(mode), "ADDITIVE": additive ? 1 : 0]
            )
            #expect(constant.contains("const MODE: u32 = \(mode)u;"))
            #expect(constant.contains("const ADDITIVE: bool = \(additive);"))
            #expect(constant.hasSuffix(shader[vs...]))
            #expect(!constant.contains("override "))
            let module = MetalShaderIR(label: "gaussian", wgsl: constant)
            let uses: [MetalDerivedLayout.StageUse] = [
                .init(module: module, entry: "vs", stage: .vertex),
                .init(module: module, entry: "fs", stage: .fragment)
            ]
            let info = try MetalDerivedLayout.bindingLayout(uses: uses, features: [])
            #expect(info.groups.count == 1)
            #expect(info.groups.first?.map(\.type) == [.texture(), .sampler(), .buffer(type: .uniform)])
            #expect(info.groups.first?.allSatisfy { $0.visibility == .fragment } == true)
            sources.insert(constant)
        }
        #expect(sources.count == 5)
    }
}
