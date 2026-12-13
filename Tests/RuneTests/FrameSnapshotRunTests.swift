// crates/rune/src/runtime/paint/build/snapshot/crop_and_run_tests.rs
import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Styled text in pre-raster snapshots")
struct FrameSnapshotRunTests {
    private let accent = Color.srgb(0.1, 0.5, 1)

    private func parts(_ runs: [PaintTextRun]) -> [String] {
        runs.map { String(decoding: $0.display.utf8.dropFirst($0.bytes.lowerBound).prefix($0.bytes.count), as: UTF8.self) }
    }

    private func checkCoverage(_ runs: [PaintTextRun], _ text: String) {
        let bytes = Array(0..<text.utf8.count)
        #expect(runs.flatMap { Array($0.bytes) }.sorted() == bytes)
        for run in runs {
            #expect(run.clusters.flatMap { Array($0.bytes) }.sorted() == Array(run.bytes))
            #expect(run.clusters.map(\.x) == run.clusters.map(\.x).sorted())
        }
    }

    @Test func splitRunsUseDisjointSourceBytesAndTheOwningInk() throws {
        let accent = accent
        let style = TextStyle(size: 14, weight: 400)
        let rt = Runtime(state: (), viewport: Vec2(420, 260), pixelScale: 1) { _, _ in
            func split(_ key: String, _ label: String, _ offset: Int) -> El<Void> {
                text(label).key(key).font(style).color(.white)
                    .spans([RichSpan(offset..<label.utf8.count).color(accent).underline()])
            }
            let nested: El<Void> = text("hello world").key("nested").font(style)
                .spans([RichSpan(0..<11).color(accent), RichSpan(6..<11).underline()])
            let many: El<Void> = text("alpha beta gamma delta").key("many").font(style)
                .spans([RichSpan(6..<10).color(accent).underline(), RichSpan(11..<16).bg(.black)])
            return col().sizeFull()
                .child(nested)
                .child(many)
                .child(split("lig", "office workflow", 7))
                .child(split("heb", "שלוםעולם", "שלום".utf8.count).dir(.rtl))
                .child(split("arb", "لامرحبا", "لا".utf8.count).dir(.rtl))
                .child(el().absolute(x: 100, y: 160).size(240, 32).clipX()
                    .child(split("clip", "hello abcdefghijklmnopqrstuvwxyz0123456789", 6)
                        .absolute(x: -80, y: 0)))
        }
        let snap = rt.frameSnapshot(at: 0).snapshot
        snap.checkBalanced()
        #expect(snap.diagnostics.isEmpty)
        #expect(rt.textSystem.glyphAtlas.rasterized == 0)
        let nested = snap.textRuns("nested")
        #expect(parts(nested) == ["hello ", "world"])
        #expect(nested.allSatisfy { $0.color == accent })
        #expect(nested.map(\.underline) == [nil, .solid])
        checkCoverage(nested, "hello world")
        let many = snap.textRuns("many")
        #expect(parts(many) == ["alpha ", "beta", " ", "gamma", " delta"])
        checkCoverage(many, "alpha beta gamma delta")
        for (key, head, tail) in [("lig", "office ", "workflow"), ("heb", "שלום", "עולם"), ("arb", "لا", "مرحبا")] {
            let runs = snap.textRuns(key).sorted { $0.bytes.lowerBound < $1.bytes.lowerBound }
            checkCoverage(runs, head + tail)
            #expect(parts(runs) == [head, tail])
            #expect(runs.map(\.color) == [.white, accent])
            #expect(runs.map(\.underline) == [nil, .solid])
        }
        let clipped = snap.textRuns("clip")
        #expect(parts(clipped) == ["abcdefghijklmnopqrstuvwxyz0123456789"])
        #expect(clipped.first?.color == accent)
        #expect(clipped.first?.underline == .solid)
    }

    #if canImport(CoreText) || os(Linux) || os(Windows)
    private func checkLigature(_ source: String, style: TextStyle, disable: String, edge: Int,
                               joined: [String], separate: [String]) {
        let accent = accent
        let tail = edge..<source.utf8.count
        let rt = Runtime(state: (), viewport: Vec2(400, 180), pixelScale: 1) { _, _ in
            let label: El<Void> = text(source).font(style).color(.white)
            return col().sizeFull()
                .child(label.key("tail").spans([RichSpan(tail).color(accent)]))
                .child(label.key("head").spans([RichSpan(0..<edge).color(accent)]))
                .child(label.key("underline").spans([RichSpan(tail).color(accent).underline()]))
                .child(label.key("separate").font(style.features(disable)).spans([RichSpan(tail).color(accent)]))
        }
        let snap = rt.frameSnapshot(at: 0).snapshot
        snap.checkBalanced()
        #expect(snap.diagnostics.isEmpty)
        #expect(rt.textSystem.glyphAtlas.rasterized == 0)
        for key in ["tail", "head", "underline", "separate"] {
            let runs = snap.textRuns(key)
            checkCoverage(runs, source)
            #expect(parts(runs) == (key == "separate" ? separate : joined))
            #expect(runs.map(\.color) == (key == "head" ? [accent, .white] : [.white, accent]))
            if key == "underline" { #expect(runs.map(\.underline) == [nil, .solid]) }
        }
    }

    @Test func interArrowKeepsItsLogicalInkAcrossBrushAndColorBoundaries() throws {
        try #require(DefaultFonts.registerIfNeeded())
        let style = TextStyle(size: 14, weight: 400, family: .custom("Inter"))
        checkLigature("a->b", style: style, disable: "calt=0", edge: 2,
                      joined: ["a->", "b"], separate: ["a-", ">b"])
    }
    #endif

    #if os(Linux)
    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf")))
    func threeCellLigatureUsesTheLeadingBytesInk() {
        let style = TextStyle(size: 24, family: .custom("DejaVu Sans")).features("liga=1")
        for edge in 1...2 {
            checkLigature("ffiX", style: style, disable: "liga=0", edge: edge,
                          joined: ["ffi", "X"], separate: edge == 1 ? ["f", "fiX"] : ["ff", "iX"])
        }
    }
    #endif
}
