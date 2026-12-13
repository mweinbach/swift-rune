import Foundation
import Testing
@testable import Rune

@Suite("Source-bound Metal libraries")
struct MetallibManifestTests {
    @Test func rejectsMalformedAndAmbiguousEntriesWithoutPoisoningFreshRows() {
        let rows = MetallibManifest.parse([
            "# name\tfnv64",
            "shader\t18debb6c4990ab0d",
            "missing\t",
            "short\tf",
            "corrupt\t+adebb6c4990ab0d",
            "duplicate\t18debb6c4990ab0d",
            "doubleTab\t\t0000000000000001",
            "extra\t0000000000000001\t0000000000000002",
            "duplicate\t0000000000000001",
            "duplicate\t0000000000000001",
            "damage_clear\t0DA147810623E05C",
        ].joined(separator: "\r\n"))
        #expect(rows == ["shader": 0x18debb6c4990ab0d, "damage_clear": 0x0da147810623e05c])
        #expect(MetallibManifest.sourceHash("a\r\nb") == MetallibManifest.sourceHash("a\nb"))
        #expect(MetallibManifest.sourceHash("a\rb") != MetallibManifest.sourceHash("a\nb"))
        #expect(MetallibManifest.fnv64("hello") == 0xa430d84680aabd0b)
    }

    @Test func eachBundleMustAuthorizeItsOwnLibrary() {
        let hash: UInt64 = 123
        let manifests: [[String: UInt64]?] = [
            nil, ["shader": hash - 1], ["other": hash], ["shader": hash], nil, ["shader": hash]
        ]
        var reads: [Int] = []
        let selected = MetallibManifest.verified(
            named: "shader", sourceHash: hash, in: Array(manifests.indices),
            manifest: { manifests[$0] }
        ) { index -> Int? in
            reads.append(index)
            return index == 3 ? nil : index
        }
        #expect(selected == 5)
        #expect(reads == [3, 5])
    }

    @Test func packagedLibrariesBindTheSdkSourceAndCompiledBytes() throws {
        let root = try #require(DefaultFonts.resourceBundle.resourceURL).appendingPathComponent("Metal")
        func rows(_ file: String) throws -> [String: UInt64] {
            MetallibManifest.parse(try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8))
        }
        let sources = try rows("manifest.tsv")
        let checksums = try rows("binaries.tsv")
        var files: Set<String> = []
        for platform in MetallibManifest.platforms {
            let directory = root.appendingPathComponent(platform)
            let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            for url in urls where url.pathExtension == "metallib" {
                let name = url.deletingPathExtension().lastPathComponent
                let key = "\(platform)/\(name)"
                let source = try #require(sources[name])
                let bytes = try Data(contentsOf: url)
                let expected = try #require(checksums[key])
                #expect(MetallibManifest.checksum(bytes, source: source, platform: platform) == expected)
                files.insert(key)
            }
        }
        #expect(!files.isEmpty && files == Set(checksums.keys))
    }

    @Test func mixedSdkFilesAndNewMetadataOnOldBinariesAreRefused() throws {
        let bytes = Data("MTLB-content".utf8)
        let current = try #require(MetallibManifest.checksum(bytes, source: 2, platform: "ios"))
        #expect(MetallibManifest.checksum(bytes, source: 2, platform: "ios_sim") != current)
        #expect(MetallibManifest.checksum(bytes, source: 3, platform: "ios") != current)
        #expect(MetallibManifest.checksum(bytes + [0], source: 2, platform: "ios") != current)
        #expect(MetallibManifest.checksum(Data(), source: 2, platform: "ios") == nil)
        #expect(MetallibManifest.checksum(bytes, source: 2, platform: "unknown") == nil)
    }

    @Test func sourceEditsAreCompiledOnceAndNeverBorrowOldEntryNames() throws {
        let root = try #require(DefaultFonts.resourceBundle.resourceURL)
        let url = root.appendingPathComponent("Metal/manifest.tsv")
        let manifest = MetallibManifest.parse(try String(contentsOf: url, encoding: .utf8))
        let source = RenderShaders.damageClearMSL
        let current = MetallibManifest.sourceHash(source)
        #expect(manifest["damage_clear"] == current)
        let cache = GpuShaderModuleCache<UInt64, String>()
        var binaryReads = 0, sourceCompiles = 0
        func resolve(_ msl: String) throws -> (library: String, usedPrecompiled: Bool) {
            let hash = MetallibManifest.sourceHash(msl)
            return try cache.resolve(for: hash) { allowed in
                if allowed, let binary = MetallibManifest.verified(
                    named: "damage_clear", sourceHash: hash, in: [manifest],
                    manifest: { $0 }, load: { _ in binaryReads += 1; return "binary" }) {
                    return (binary, true)
                }
                sourceCompiles += 1
                return (msl, false)
            }
        }
        let modified = source + "\n// retain the same entry names after an edit\n"
        let fresh = try resolve(source)
        let changed = try resolve(modified)
        let repeated = try resolve(modified)
        let initial = try resolve(source)
        #expect(fresh.usedPrecompiled && initial.usedPrecompiled)
        #expect(!changed.usedPrecompiled && changed.library == modified)
        #expect(!repeated.usedPrecompiled && repeated.library == modified)
        #expect(binaryReads == 1 && sourceCompiles == 1)
    }
}
