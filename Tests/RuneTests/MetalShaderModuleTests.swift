import Foundation
import Testing
@testable import Rune
#if canImport(Metal)
@preconcurrency import Metal
#endif

@Suite("Shader source, lazy reflection and Metal passthrough")
struct MetalShaderModuleTests {
    @Test func sourceIdentityNormalizesOnlyLinePairs() {
        #expect(MetalShaderSourceID("").short == "af1349b9f5f9a1a6a0404dea36dcc949")
        #expect(MetalShaderSourceID("a\nb\n") == MetalShaderSourceID("a\r\nb\r\n"))
        #expect(MetalShaderSourceID("a\r\nb\r") != MetalShaderSourceID("a\nb\n"))
        #expect(MetalShaderSourceID("a\r\rb") != MetalShaderSourceID("a\rb"))
    }

    @Test func allShippedProgramsResolveAndShareDeferredResults() throws {
        func source(_ name: String) throws -> String {
            let root = try #require(DefaultFonts.resourceBundle.resourceURL)
            let url = root.appendingPathComponent("Web/rune-\(name).wgsl")
            return MetalShaderSourceID.normalized(try String(contentsOf: url, encoding: .utf8))
        }
        let clip = try source("clip"), frame = try source("frame"), outline = try source("outline")
        let branch = "if i.radii.w > 0.0 { cov = outline_glyph(i, select(screen, i.p, rotated)); } else"
        let withGlyphs = frame.replacingOccurrences(of: "/* RUNE_OUTLINE_BRANCH */", with: branch)
        var programs = [
            "frame": clip + "\n" + frame,
            "outline": clip + "\n" + outline + "\n" + withGlyphs,
        ]
        for name in ["grade-dual", "grade-external", "grade-lut", "grade-single",
                     "webgpu-backdrop", "webgpu-blur-atlas", "webgpu-blur-atlas-composite",
                     "webgpu-composite", "webgpu-gaussian", "webgpu-shadow",
                     "webgpu-shadow-alpha", "webgpu-surface"] {
            let prefix = ["webgpu-composite", "webgpu-blur-atlas-composite", "webgpu-shadow", "webgpu-surface"].contains(name) ? clip + "\n" : ""
            programs[name] = try prefix + source(name)
        }
        #expect(programs.count == MetalShaderSourceID.builtins.count)
        for (name, code) in programs {
            let module = MetalShaderIR(label: name, wgsl: code)
            #expect(module.ready && !module.wasParsed)
            #expect(module.sourceID?.builtinName == name)
            let copy = module
            let entries = try module.parsed.get()
            #expect(entries.contains(where: { $0.stage == .vertex }))
            #expect(entries.contains(where: { $0.stage == .fragment }))
            #expect(copy.wasParsed)
            for point in entries {
                #expect(try copy.resolveEntry(stage: point.stage, named: point.name).get() == point)
            }
        }
    }

    @Test func invalidShaderAndMissingStageGoThroughValidationScopes() throws {
        let scopes = GpuErrorScopeStack()
        let checked = scopes.withErrorScopes {
            MetalShaderIR(label: "bad", wgsl: """
            @vertex fn vs() -> @builtin(position) vec4<f32> { return missing_symbol; }
            """, constants: nil, scopes: scopes)
        }
        #expect(checked.result.wasParsed && !checked.result.ready)
        #expect(checked.errors.validation != nil && checked.errors.internal == nil)
        let pipeline = scopes.withErrorScopes {
            MetalPipelineFactory().createRenderPipeline(vertex: checked.result, scopes: scopes)
        }
        #expect(pipeline.errors.validation != nil)
        let good = MetalShaderIR(label: "compute", wgsl: "@compute @workgroup_size(1) fn main() {}")
        #expect(good.ready && good.wasParsed)
        #expect(throws: MetalShaderError.self) { try good.resolveEntry(stage: .compute, named: "nope").get() }
        #expect(throws: MetalShaderError.self) { try good.resolveEntry(stage: .fragment, named: nil).get() }
    }

    @Test func activeThreadgroupArgumentsFollowDeclarationOrder() throws {
        let source = """
        @id(4) override width: u32 = 8u;
        const H = 4;
        var<workgroup> z: array<vec3<f32>, 32>;
        var<workgroup> a: atomic<u32>;
        var<workgroup> dead: array<f32, 64>;
        fn touch() { z[0] = vec3f(1.0); }
        @compute @workgroup_size(width, H) fn run() { atomicStore(&a, 1u); touch(); }
        """
        let module = MetalShaderIR(label: "tile", wgsl: source, constants: ["4": 16])
        let point = try module.resolveEntry(stage: .compute, named: nil).get()
        #expect(point.workgroupSize == SIMD3(16, 4, 1))
        #expect(point.workgroupMemory == [512, 4])
        let group = try MetalComputeWorkgroup(entry: point)
        #expect(group.invocationCount == 64)
        #expect(group.memoryLengths == [512, 16])
        #expect(!MetalShaderIR(label: "zero", wgsl: "@compute @workgroup_size(0) fn f() {}").ready)
        #expect(!MetalShaderIR(label: "missing", wgsl: "@compute fn f() {}").ready)
        #expect(!MetalShaderIR(label: "fragment", wgsl: "@fragment @workgroup_size(2) fn f() {}").ready)
    }

    #if !os(WASI)
    @Test func captureDeduplicatesSourcesAndSeparatesFunctions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let code = "kernel void a() {}\nkernel void b() {}\n"
        for entry in ["a", "b", "a"] {
            try MetalShaderSourceID.capture(source: code, name: "../ignored", entry: entry, directory: directory)
        }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(files.filter { $0.pathExtension == "source" }.count == 1)
        #expect(files.filter { $0.pathExtension == "row" }.count == 2)
        let shaders = files.filter { $0.pathExtension == "metal" }
        #expect(shaders.count == 1)
        let shader = try #require(shaders.first)
        #expect(try String(contentsOf: shader, encoding: .utf8) == code)
    }
    #endif

    #if canImport(Metal)
    @Test func passthroughRequiresAnActualLibraryAndMatchingFunctions() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let entry = MetalShaderEntryPoint(name: "damage_clear_vs", stage: .vertex)
        #expect(throws: MetalShaderError.self) {
            try MetalShaderBinary(on: device, bytes: [], entries: [entry])
        }
        let root = try #require(DefaultFonts.resourceBundle.resourceURL)
        let url = root.appendingPathComponent("Metal/\(PrecompiledMetallib.platformSubdirectory)/damage_clear.metallib")
        let bytes = try Data(contentsOf: url)
        let binary = try MetalShaderBinary(on: device, bytes: Array(bytes), entries: [entry])
        #expect(binary.ready)
        #expect(try binary.function(stage: .vertex).metadata == entry)
        #expect(throws: MetalShaderError.self) { try binary.function(stage: .compute) }
        let wrong = MetalShaderBinary(library: binary.library, entries: [.init(name: "bad", stage: .vertex)])
        #expect(!wrong.ready)
        #expect(throws: MetalShaderError.self) { try wrong.function(stage: .vertex) }
    }
    #endif
}
