import Testing
import Foundation
@testable import Rune
#if canImport(Metal)
@preconcurrency import Metal
#endif

@Suite("Precompiled Metallib Parity Tests", .serialized)
struct PrecompiledMetallibTests {
    @Test("Dumps built-in Rune shaders when RUNE_DUMP_METALLIB_DIR is set")
    func dumpBuiltinShadersForPrecompile() throws {
        #if canImport(Metal)
        guard let dir = ProcessInfo.processInfo.environment["RUNE_DUMP_METALLIB_DIR"], !dir.isEmpty else {
            return
        }
        let targetDir = URL(fileURLWithPath: dir).appendingPathComponent("rune")
        try PrecompiledMetallib.dumpShaders(PrecompiledMetallib.builtinEntries, to: targetDir)
        #endif
    }

    @Test("Bundled Rune metallibs exist, match live MSL hashes, and load via ShaderLibraryCache")
    func bundledMetallibsAreFreshAndLoad() throws {
        #if canImport(Metal)
        guard let device = MTLCreateSystemDefaultDevice() else { return }

        let manifest = PrecompiledMetallib.loadManifest(in: PrecompiledMetallib.runeResourceBundle)
        #expect(manifest != nil)

        for entry in PrecompiledMetallib.builtinEntries {
            let expectedHash = PrecompiledMetallib.fnv64(entry.source)
            #expect(manifest?[entry.name] == expectedHash, "Stale or missing manifest hash for \(entry.name)")

            let result = try PrecompiledMetallib.loadLibraryWithOrigin(
                named: entry.name,
                source: entry.source,
                requiredFunction: entry.requiredFunction,
                bundle: PrecompiledMetallib.runeResourceBundle,
                allowPrecompiled: true,
                on: device
            )
            #expect(result.library.functionNames.contains(entry.requiredFunction))
            #expect(result.usedPrecompiled, "Expected precompiled metallib hit for \(entry.name)")

            let cached = try ShaderLibraryCache.load(
                named: entry.name,
                source: entry.source,
                requiredFunction: entry.requiredFunction,
                bundle: PrecompiledMetallib.runeResourceBundle,
                on: device
            )
            #expect(cached.functionNames.contains(entry.requiredFunction))
        }
        #endif
    }

    @Test("ShaderLibraryCache falls back to runtime MSL when disabled or source hash diverges")
    func runtimeMSLFallbackWorks() throws {
        #if canImport(Metal)
        guard let device = MTLCreateSystemDefaultDevice() else { return }

        // 1. Disabled precompiled loading falls back cleanly to runtime MSL compilation.
        let disabledResult = try PrecompiledMetallib.loadLibraryWithOrigin(
            named: "backdrop_composite",
            source: RenderShaders.backdropCompositeMSL,
            requiredFunction: "backdrop_composite_vs",
            bundle: PrecompiledMetallib.runeResourceBundle,
            allowPrecompiled: false,
            on: device
        )
        #expect(disabledResult.library.functionNames.contains("backdrop_composite_vs"))
        #expect(!disabledResult.usedPrecompiled)

        // 2. Modified source string (hash mismatch vs manifest) bypasses stale metallib and compiles MSL.
        let tweakedSource = RenderShaders.backdropCompositeMSL + "\n// fresh-msl-override\n"
        let tweakedResult = try PrecompiledMetallib.loadLibraryWithOrigin(
            named: "backdrop_composite",
            source: tweakedSource,
            requiredFunction: "backdrop_composite_vs",
            bundle: PrecompiledMetallib.runeResourceBundle,
            allowPrecompiled: true,
            on: device
        )
        #expect(tweakedResult.library.functionNames.contains("backdrop_composite_vs"))
        #expect(!tweakedResult.usedPrecompiled)
        #endif
    }
}

#if canImport(Metal)
extension PrecompiledMetallibTests {
    @Test func allCurrentProgramsCompileWithoutAnInstalledBinary() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        // Keep the real entry names and MSL. Only the catalog key is new.
        // This also covers an app whose default library has the same names.
        for entry in PrecompiledMetallib.builtinEntries {
            let result = try PrecompiledMetallib.loadLibraryWithOrigin(
                named: "\(entry.name)_source_validation", source: entry.source,
                requiredFunction: entry.requiredFunction, on: device)
            #expect(!result.usedPrecompiled)
            #expect(result.library.functionNames.contains(entry.requiredFunction))
        }
    }

    @Test func pipelineRejectionUsesSourceWithoutPoisoningAnotherBinary() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        enum Failure: Error { case rejected }
        let source = RenderShaders.damageClearMSL
        let loads = try ShaderLibraryCache.loadsForTesting {
            let linked = try ShaderLibraryCache.makeState(
                named: "damage_clear", source: source, requiredFunction: "damage_clear_vs", on: device
            ) { library, binary in
                if binary { throw Failure.rejected }
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = library.makeFunction(name: "damage_clear_vs")
                descriptor.fragmentFunction = library.makeFunction(name: "damage_clear_fs")
                descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
                return try device.makeRenderPipelineState(descriptor: descriptor)
            }
            #expect(linked.device === device)
            let cached = try ShaderLibraryCache.loadWithOrigin(
                named: "damage_clear", source: source, requiredFunction: "damage_clear_vs", on: device)
            #expect(!cached.usedPrecompiled)
            let fresh = try ShaderLibraryCache.loadWithOrigin(
                named: "damage_blit", source: RenderShaders.damageBlitMSL,
                requiredFunction: "damage_blit_vs", on: device)
            #expect(fresh.usedPrecompiled)
        }
        #expect(loads.contains { $0.name == "damage_clear" && $0.usedPrecompiled })
        #expect(loads.contains { $0.name == "damage_clear" && !$0.usedPrecompiled })
    }

    @Test func sourceIdentityParticipatesInLiveModuleLookup() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        _ = try ShaderLibraryCache.loadsForTesting {
            let initial = try ShaderLibraryCache.loadWithOrigin(
                named: "damage_clear", source: RenderShaders.damageClearMSL,
                requiredFunction: "damage_clear_vs", on: device)
            let changed = try ShaderLibraryCache.loadWithOrigin(
                named: "damage_clear", source: RenderShaders.damageClearMSL + "\n// local test edit",
                requiredFunction: "damage_clear_vs", on: device)
            #expect(initial.usedPrecompiled)
            #expect(!changed.usedPrecompiled)
            let other = try ShaderLibraryCache.loadWithOrigin(
                named: "damage_clear", source: RenderShaders.damageClearMSL,
                requiredFunction: "missing_marker", on: device)
            #expect(!other.usedPrecompiled)
        }
    }

    @Test func bundledAndFallbackShadersDrawTheSamePixels() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        struct State {}
        let runtime = Runtime<State>(state: State(), viewport: Vec2(32, 32), view: { _, _ in
            col().size(32, 32).fill(.black).child(
                el().size(20, 20).absolute(x: 6, y: 6).fill(.white).rounded(5))
        })
        let scene = runtime.renderFrame(at: 0)
        var binary: [UInt8] = [], compiled: [UInt8] = []
        let enabled = try ShaderLibraryCache.loadsForTesting {
            binary = try MetalRenderer().renderOffscreen(scene).rgba
        }
        let disabled = try ShaderLibraryCache.loadsForTesting(allowPrecompiled: false) {
            compiled = try MetalRenderer().renderOffscreen(scene).rgba
        }
        #expect(enabled.contains { $0.name == "shader" && $0.usedPrecompiled })
        #expect(disabled.contains { $0.name == "shader" && !$0.usedPrecompiled })
        #expect(!disabled.contains { $0.usedPrecompiled })
        #expect(binary.count == 32 * 32 * 4)
        #expect(binary[(16 * 32 + 16) * 4] > 240)
        #expect(binary[0] < 10)
        #expect(binary == compiled)
    }
}
#endif
