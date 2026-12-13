import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Built-in shader source and binding identities")
struct RenderShaderVariantTests {
    @Test func compiledInSourcesMatchTheWebRendererAndAllSpecializations() throws {
        let web = try #require(DefaultFonts.resourceBundle.resourceURL).appendingPathComponent("Web")
        func load(_ name: String) throws -> String {
            MetalShaderSourceID.normalized(try String(contentsOf: web.appendingPathComponent(name), encoding: .utf8))
        }
        let clip = try load("rune-clip.wgsl")
        let frame = try load("rune-frame.wgsl")
        let outline = try load("rune-outline.wgsl")
        let js = try load("rune-webgpu.mjs")
        #expect(CLIP_WGSL == clip)
        #expect(js.contains("const branch = '\(RenderShaderIDs.glyphBranch)'"))
        let classic = try #require(RenderShaderVariants.classic)
        #expect(classic == clip + "\n" + frame)
        #expect(Blake3.hashHex(Array(classic.utf8)) == RenderShaderIDs.classic)
        let identity = try #require(uberShaderIdentity())
        let specialized = frame.replacingOccurrences(of: "/* RUNE_OUTLINE_BRANCH */", with: RenderShaderIDs.glyphBranch)
        #expect(identity.wgsl == clip + "\n" + outline + "\n" + specialized)
        #expect(Blake3.hashHex(Array(identity.wgsl.utf8)) == identity.blake3)
        #expect(RenderShaderIDs.pinned.keys.sorted() == DXBC_PINNED.filter { !$0.classic }.map(\.kind))
        #expect(DXBC_PINNED.map(\.slot) == [0, 1, 2, 7, 5, 3, 6])
        #expect(DXBC_PINNED.map(\.tag) == ["k0", "k1", "k2", "k6", "k2-atlas", "k7", "k8"])
        #expect(DXBC_PINNED_KINDS == [0, 1, 2, 6, 2, 7, 8])
        for spec in DXBC_PINNED {
            let kind = spec.kind
            let source = try #require(RenderShaderVariants.pinned(kind, outlines: !spec.classic))
            #expect(pinnedSpecWgslBlake3(spec) == Blake3.hashHex(Array(source.utf8)))
            let pinned = try #require(RenderShaderVariants.pinned(kind))
            let marker = "const PINNED_KIND: f32 = \(kind).0;"
            #expect(pinned.components(separatedBy: marker).count == 2)
            #expect(!pinned.contains(RenderShaderVariants.pin))
            #expect(Blake3.hashHex(Array(pinned.utf8)) == pinnedWgslBlake3(kind))
            let glyphAtlas = try #require(RenderShaderVariants.pinned(kind, outlines: false))
            #expect(glyphAtlas.contains(marker) && !glyphAtlas.contains("@binding(5) var outlines"))
        }
    }

    @Test func wgpuAbiIncludesTextureFilteringSamplerSlotsAndTheActualVertexStride() {
        // Rune's Classic and Windfoil descriptors bind the filtering sampler
        // at 4, the optional outline stream at 5, and a plain image view at 6.
        #expect(RenderShaderVariants.abiHash(outlines: false) == 0xe610ff357ae2a8b1)
        #expect(RenderShaderVariants.abiHash(outlines: true) == 0xbc5bf311530ef8f0)
        // Preserve the old texture-load-only layout's fingerprint to guard
        // against reusing an incompatible binary cache.
        #expect(RenderShaderVariants.layoutHash(outlines: false, sampler: false, stride: 128)
            == 0x2bb7f46315b3ce91)
        #expect(RenderShaderVariants.layoutHash(outlines: true, sampler: false, stride: 128)
            == 0xbcfd68c8690169d0)
        #expect(RenderShaderVariants.layoutHash(outlines: true, sampler: true, stride: 144)
            != RenderShaderVariants.abiHash(outlines: true))
    }

    @Test func everyBundledProgramParticipatesInCacheRotation() throws {
        let root = try #require(DefaultFonts.resourceBundle.resourceURL)
        func sources(_ directory: String, extensions: Set<String>) throws -> [String: String] {
            let files = try FileManager.default.contentsOfDirectory(
                at: root.appendingPathComponent(directory), includingPropertiesForKeys: nil
            )
            var result: [String: String] = [:]
            for file in files where extensions.contains(file.pathExtension) {
                let text = try String(contentsOf: file, encoding: .utf8)
                result[file.lastPathComponent] = MetalShaderSourceID.normalized(text)
            }
            return result
        }
        func fingerprint(_ programs: [String: String]) -> String {
            var bytes: [UInt8] = []
            for name in programs.keys.sorted() {
                bytes.append(contentsOf: name.utf8)
                bytes.append(0)
                bytes.append(contentsOf: programs[name]!.utf8)
                bytes.append(0)
            }
            return Blake3.hashHex(bytes)
        }
        var gl = try sources("GL", extensions: ["vert", "frag"])
        #expect(fingerprint(gl) == RenderShaderIDs.gl)
        gl["layer.frag", default: ""] += " "
        #expect(fingerprint(gl) != RenderShaderIDs.gl)
        let classic = try #require(RenderShaderVariants.classic)
        let windfoil = try #require(RenderShaderVariants.windfoil)
        var programs: [String: String] = [:]
        for (name, code) in try sources("Web", extensions: ["wgsl"]) where name.hasPrefix("rune-") {
            let key = String(name.dropFirst(5).dropLast(5))
            switch key {
            case "clip": continue
            case "frame": programs[key] = classic
            case "outline": programs[key] = windfoil
            case "webgpu-composite", "webgpu-blur-atlas-composite", "webgpu-shadow", "webgpu-surface": programs[key] = CLIP_WGSL + "\n" + code
            default: programs[key] = code
            }
        }
        #expect(fingerprint(programs) == RenderShaderVariants.shaderFingerprint)
        programs["webgpu-gaussian", default: ""] += " "
        #expect(fingerprint(programs) != RenderShaderVariants.shaderFingerprint)
    }
}
