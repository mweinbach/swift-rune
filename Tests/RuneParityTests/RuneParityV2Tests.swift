import Foundation
import Testing
@testable import RuneParityCLI

@Suite("UpstreamMap v2 Schema & Parity Tests")
struct RuneParityV2Tests {
    @Test("upstream-map.json decodes as v2 with optional null crate paths, crateExamples, and extraBins")
    func v2UpstreamMapSchema() throws {
        let mapURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // RuneParityTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent(".agents/skills/upstream-rune-sync/references/upstream-map.json")

        let data = try Data(contentsOf: mapURL)
        let decoded = try JSONDecoder().decode(UpstreamMap.self, from: data)

        #expect(decoded.version == 2)
        #expect(decoded.upstreamBranch == "dev")
        #expect(decoded.crates.count == 36)
        let justify = try #require(decoded.crates.first(where: { $0.upstreamPath == "crates/rune-justify" }))
        #expect(justify.swiftTarget == "RuneJustify")
        for target in ["RunePsychoScript", "RuneRender", "RuneKitCore"] {
            #expect(decoded.crates.contains { $0.swiftTarget == target })
        }
        #expect((decoded.themes ?? []).count == 1)
        #expect(decoded.examples.count == 40)
        #expect(decoded.examples.contains { $0.swiftTarget == "RuneIOSHello" })
        #expect((decoded.crateExamples ?? []).count == 84)
        #expect((decoded.extraBins ?? []).count == 10)
        #expect(decoded.swiftOnlyExecutables == [
            "RuneEmbedHost", "RuneGpuSprings", "RuneHotCLI", "RuneLuauBench", "RuneLuauPanel", "RuneParityCLI"
        ])

        let staging = try #require(decoded.crates.first(where: { $0.upstreamPath == "crates/rune-staging" }))
        #expect(staging.swiftTarget == "RuneStaging")
        #expect(staging.swiftPath == "Sources/RuneStaging")
        #expect(staging.status == "done")

        let devGuard = try #require(decoded.extraBins?.first(where: { $0.upstreamPath == "tools/rune-dev-guard" }))
        #expect(devGuard.swiftTarget == "RuneCLI")
        #expect(devGuard.status == "ported")

        let index = ParityIndex(decoded)
        let app = index.resolve("examples/ios-hello/src/lib.rs")
        #expect(app.mapped && app.target == "RuneIOSHello")
        #expect(app.tests == "RuneExamplesTests")
        #expect(app.files.contains("Sources/Examples/RuneIOSHello/IOSHello.swift"))
        let input = index.resolve("crates/rune/src/runtime/input/hit_tests.rs")
        #expect(input.mapped && input.tests == "RuneTests")
        #expect(input.files.contains("Tests/RuneTests/HitOpacityTests.swift"))
        let future = index.resolve("crates/rune/src/runtime/input/new_module.rs")
        #expect(!future.mapped && future.target == "Rune")
    }
}
