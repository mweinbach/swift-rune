import Testing
import Foundation
@testable import Rune
import RuneFX
@testable import RuneLight
#if canImport(Metal)
@preconcurrency import Metal
#endif

@Suite("RuneLight Metallib Parity Tests", .serialized)
struct RuneLightMetallibTests {
    @Test("Dumps RuneLight shaders when RUNE_DUMP_METALLIB_DIR is set")
    func dumpBuiltinShadersForPrecompile() throws {
        #if canImport(Metal)
        guard let dir = ProcessInfo.processInfo.environment["RUNE_DUMP_METALLIB_DIR"], !dir.isEmpty else {
            return
        }
        let targetDir = URL(fileURLWithPath: dir).appendingPathComponent("runelight")
        try PrecompiledMetallib.dumpShaders(RuneLightShaders.precompileEntries, to: targetDir)
        #endif
    }

    @Test func blurAtlasPipelineSourcesMatchBuiltinTable() throws {
        let filter = try #require(RenderShaderVariants.blurAtlas)
        let composite = try #require(RenderShaderVariants.blurAtlasComposite)
        #expect(MetalShaderSourceID(filter).builtinName == "webgpu-blur-atlas")
        #expect(MetalShaderSourceID(composite).builtinName == "webgpu-blur-atlas-composite")
        #expect(RenderShaders.blurAtlasMSL.contains("fragment float4 atlas_filter("))
        #expect(RenderShaders.blurAtlasMSL.contains("fragment float4 atlas_composite("))
        #if canImport(Metal)
        let atlas = try #require(PrecompiledMetallib.builtinEntries.first { $0.name == "blur_atlas" })
        #expect(atlas.source == RenderShaders.blurAtlasMSL)
        #endif
    }

    @Test func companionLibrariesMatchTheShaderSourceAndSdk() throws {
        for (bundle, entries) in [
            (RuneFXShaders.resourceBundle, RuneFXShaders.builtinShaderSources),
            (RuneLightShaders.resourceBundle, RuneLightShaders.builtinShaderSources),
        ] {
            let root = try #require(bundle.resourceURL).appendingPathComponent("Metal")
            func rows(_ file: String) throws -> [String: UInt64] {
                let url = root.appendingPathComponent(file)
                return MetallibManifest.parse(try String(contentsOf: url, encoding: .utf8))
            }
            let sources = try rows("manifest.tsv")
            let checksums = try rows("binaries.tsv")
            #expect(entries.count == sources.count)
            #expect(checksums.count == entries.count * MetallibManifest.platforms.count)
            for entry in entries {
                let hash = MetallibManifest.sourceHash(entry.source)
                #expect(sources[entry.name] == hash)
                for platform in MetallibManifest.platforms {
                    let key = "\(platform)/\(entry.name)"
                    let bytes = try Data(contentsOf: root.appendingPathComponent("\(key).metallib"))
                    let checksum = try #require(checksums[key])
                    #expect(MetallibManifest.checksum(bytes, source: hash, platform: platform) == checksum)
                }
            }
        }
    }

    @Test("Cross-platform, GPU-free freshness guard: bundled metallib headers and manifest hashes match live MSL")
    func everyBuiltinRuneLightShaderSourceMatchesPrecompiledTable() throws {
        let env = ProcessInfo.processInfo.environment
        if env["RUNE_METAL_CAPTURE"] != nil || env["RUNE_DUMP_METALLIB_DIR"] != nil {
            return
        }

        let bundle = RuneLightShaders.resourceBundle
        let manifestURL = bundle.url(forResource: "manifest", withExtension: "tsv", subdirectory: "Metal")
            ?? bundle.url(forResource: "manifest", withExtension: "tsv")
            ?? bundle.resourceURL?.appendingPathComponent("Metal/manifest.tsv")
        let resolvedManifestURL = try #require(manifestURL, "Missing RuneLight Resources/Metal/manifest.tsv")
        let manifestText = try String(contentsOf: resolvedManifestURL, encoding: .utf8)
        var recorded: [String: String] = [:]
        for line in manifestText.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let parts = trimmed.split(separator: "\t", omittingEmptySubsequences: true)
            if parts.count >= 2 {
                recorded[String(parts[0])] = String(parts[1]).lowercased()
            }
        }
        #expect(!recorded.isEmpty, "RuneLight Metal/manifest.tsv must not be empty")

        let entries = RuneLightShaders.builtinShaderSources
        var stale: [String] = []
        var expected: [String: String] = [:]
        for entry in entries {
            for platform in ["macos", "ios", "ios_sim"] {
                let libURL = bundle.url(forResource: entry.name, withExtension: "metallib", subdirectory: "Metal/\(platform)")
                    ?? bundle.resourceURL?.appendingPathComponent("Metal/\(platform)/\(entry.name).metallib")
                let url = try #require(libURL, "Missing \(platform)/\(entry.name).metallib")
                let data = try Data(contentsOf: url)
                let magic = data.prefix(4)
                #expect(
                    magic == Data("MTLB".utf8) && data.count > 1024,
                    "Sources/RuneLight/Resources/Metal/\(platform)/\(entry.name).metallib must be a valid Metal library binary"
                )
            }
            let hash = RuneLightTestSupport.fnv64Hex(entry.source)
            expected[entry.name] = hash
            if recorded[entry.name] != hash {
                stale.append("\(entry.name) (recorded=\(recorded[entry.name] ?? "missing"), live=\(hash))")
            }
        }
        #expect(
            stale.isEmpty,
            "Precompiled RuneLight Metal manifest is stale for: \(stale.joined(separator: ", ")); run scripts/precompile-metal-shaders.sh on a Mac"
        )
        #expect(
            recorded == expected,
            "Sources/RuneLight/Resources/Metal/manifest.tsv differs from RuneLightShaders.builtinShaderSources; run scripts/precompile-metal-shaders.sh on a Mac"
        )
    }

    @Test("RuneLight bundled metallibs match live MSL hashes and compile")
    func bundledRuneLightMetallibsAreFresh() throws {
        #if canImport(Metal)
        guard let (device, _) = RuneLightTestSupport.requireMetalDevice() else { return }

        for entry in RuneLightShaders.precompileEntries {
            let result = try PrecompiledMetallib.loadLibraryWithOrigin(
                named: entry.name,
                source: entry.source,
                requiredFunction: entry.requiredFunction,
                bundle: RuneLightShaders.resourceBundle,
                allowPrecompiled: true,
                on: device
            )
            #expect(result.library.functionNames.contains(entry.requiredFunction))
            #expect(result.usedPrecompiled, "Expected precompiled metallib hit for \(entry.name)")

            let cached = try ShaderLibraryCache.load(
                named: entry.name,
                source: entry.source,
                requiredFunction: entry.requiredFunction,
                bundle: RuneLightShaders.resourceBundle,
                on: device
            )
            #expect(cached.functionNames.contains(entry.requiredFunction))
        }

        let expectedFunctions: [String: [String]] = [
            "light_gbuffer": ["gbuffer_vertex", "gbuffer_fragment"],
            "light_field": ["field_kernel"],
            "light_shadow": ["shadow_kernel"],
            "light_gi_scene": ["gi_scene_kernel"],
            "light_gi_cascade": ["gi_cascade_kernel"],
            "light_gi_fluence": ["gi_fluence_kernel"],
            "light_composite": ["composite_vertex", "composite_fragment"],
            "light_glass": ["glass_vertex", "glass_fragment", "glass_pyramid_fragment"],
        ]
        for (libName, fns) in expectedFunctions {
            let entry = try #require(RuneLightShaders.precompileEntries.first { $0.name == libName })
            let lib = try ShaderLibraryCache.load(
                named: entry.name,
                source: entry.source,
                requiredFunction: entry.requiredFunction,
                bundle: RuneLightShaders.resourceBundle,
                on: device
            )
            for fn in fns {
                #expect(lib.functionNames.contains(fn), "Missing \(fn) in \(libName)")
            }
        }
        #endif
    }

    @Test("Every builtin pipeline in RuneFX and RuneLight loads from precompiled metallibs with zero misses")
    func everyBuiltinPipelineIsPrecompiled() throws {
        #if canImport(Metal)
        if ProcessInfo.processInfo.environment["RUNE_METAL_CAPTURE"] != nil {
            return
        }
        guard let (device, _) = RuneLightTestSupport.requireMetalDevice() else { return }
        let actual = try ShaderLibraryCache.loadsForTesting {
            let fx = try FxRenderer(device: device, pixelFormat: .bgra8Unorm_srgb)
            fx.addFormat(.rgba16Float)
            try fx.buildEveryPipeline()
            fx.setFireSim(true)
            _ = try LightRenderer(device: device, width: 64, height: 64, outputFormat: .bgra8Unorm_srgb)
            _ = try GlassRenderer(device: device, width: 64, height: 64, pixelFormat: .bgra8Unorm_srgb)
        }

        let catalogs = [(RuneFXShaders.resourceBundle, RuneFXShaders.precompileEntries),
                        (RuneLightShaders.resourceBundle, RuneLightShaders.precompileEntries)]
        let expected = Set(catalogs.flatMap { bundle, entries in
            entries.map { ShaderLibraryCache.Load(bundleURL: bundle.bundleURL, name: $0.name, usedPrecompiled: true) }
        })
        #expect(actual == expected)
        #endif
    }
}
