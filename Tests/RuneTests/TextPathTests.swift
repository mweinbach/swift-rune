import Foundation
import Testing
@testable import Rune

@Suite("Text on a path")
struct TextPathTests {
    private let straight = TextPath(Path().moveTo(0, 60).lineTo(240, 60))

    private func runtime(_ path: TextPath, _ string: String = "ABCDE", scale: Float = 1) -> Runtime<TextPath> {
        Runtime(state: path, viewport: Vec2(280, 280), pixelScale: scale) { path, _ in
            col().child(text(string).key("arc")
                .font(TextStyle(size: 18, weight: 600)).color(.white)
                .size(280, 280).textPath(path))
        }
    }

    private func glyphs(_ frame: RenderFrame) -> [RenderInstance] {
        frame.instances.filter { $0.params.y == KIND_GLYPH }
    }

    private func mid(_ glyphs: [RenderInstance]) throws -> Float {
        let start = try #require(glyphs.first).rect
        let end = try #require(glyphs.last).rect
        return ((start.x + start.z * 0.5) + (end.x + end.z * 0.5)) * 0.5
    }

    private func pixels(_ frame: RenderFrame) throws -> [UInt8] {
        var scene = CpuBootScene(frame: frame)
        scene.clear = .zero
        var target = CpuBootTarget(width: 280, height: 280)
        _ = try CpuBoot.paint(scene, into: &target, threads: 1)
        return target.pixels
    }

    @Test func plainLabelsAndFieldsStayPlainAndSelectionCannotBeReenabled() {
        let label: El<Int> = text("plain")
        #expect(!label.hasTextPath)
        let tp = straight.anchor(.middle)
        #expect(tp.textAnchor == .middle && tp.viewBoxSize == nil)
        let before = label.selectable().textPath(tp)
        var after = label.textPath(tp).selectable()
        #expect(before.hasTextPath && !before.isSelectable)
        #expect(after.hasTextPath && !after.isSelectable)
        after.setTextPath(nil)
        #expect(!after.hasTextPath)
        let box: El<Int> = col().textPath(tp)
        #expect(!box.hasTextPath)
        let field = textInput(key: "field", \TextEdit.self).textPath(tp)
        #expect(!field.hasTextPath)
        let guarded = straight.startOffset(.nan).baselineOffset(.infinity).viewBox(0, 1)
        #expect(guarded.viewBoxSize == nil && guarded.resolveStartPx(100, 20, 1) == 0)
        #expect(guarded == straight)
    }

    @Test(arguments: [Float(1), 2]) func anchorAndBaselineInLogicalPoints(_ scale: Float) throws {
        func shape(_ anchor: TextAnchor, _ offset: Float, _ baseline: Float) throws -> [RenderInstance] {
            let tp = straight.anchor(anchor).startOffsetFrac(offset).baselineOffset(baseline)
            let frame = runtime(tp, scale: scale).renderFrame(at: 0)
            #expect(!frame.instances.contains { $0.params.y == KIND_LAYER })
            let gs = glyphs(frame)
            try #require(gs.count == 5)
            #expect(zip(gs, gs.dropFirst()).allSatisfy { $0.rect.x < $1.rect.x })
            #expect(gs.allSatisfy { $0.params.x == 0 })
            return gs
        }
        let start = try shape(.start, 0, 0)
        let middle = try shape(.middle, 0.5, 0)
        let end = try shape(.end, 1, 0)
        let down = try shape(.start, 0, 12)
        let up = try shape(.start, 0, -12)
        #expect(try mid(start) / scale < 60)
        #expect(abs(try mid(middle) / scale - 120) < 6)
        #expect(try mid(end) / scale > 180)
        #expect(abs((down[0].rect.y - start[0].rect.y) / scale - 12) < 0.25)
        #expect(abs((start[0].rect.y - up[0].rect.y) / scale - 12) < 0.25)
    }

    @Test func circularGlyphsRotateWithTheTangentWithoutIntermediateLayers() throws {
        let top = TextPath.arc(Vec2(140, 140), 90, -3 * .pi / 4, -.pi / 4).anchor(.middle).startOffsetFrac(0.5)
        let bottom = TextPath.arc(Vec2(140, 140), 90, 3 * .pi / 4, .pi / 4).anchor(.middle).startOffsetFrac(0.5)
        let rt = runtime(top, "2026-12-10")
        let frame = rt.renderFrame(at: 0)
        #expect(!frame.instances.contains { $0.params.y == KIND_LAYER })
        let gs = glyphs(frame)
        try #require(gs.count == 10)
        #expect(gs[0].params.x < -0.1 && gs[9].params.x > 0.1)
        #expect(zip(gs, gs.dropFirst()).allSatisfy { $0.params.x <= $1.params.x })
        #expect(gs.allSatisfy { $0.radii == .zero && $0.uv.z > 0 && $0.uv.w > 0 })
        let cpu = try pixels(frame)
        var referenceScene = runtime(top, "2026-12-10").frame(at: 0)
        referenceScene.clearColor = .zero
        let reference = try RuneRef.render(referenceScene)
        for bytes in [cpu, Array(reference.rgba)] {
            var left = 0, right = 0, corner = 0
            for y in 0..<280 {
                for x in 0..<280 where bytes[4 * (280 * y + x) + 3] > 0 {
                    if x < 140 { left += 1 } else { right += 1 }
                    if (x < 30 || x >= 250) && (y < 30 || y >= 250) { corner += 1 }
                }
            }
            #expect(corner == 0)
            #expect(left > 30 && right > 30)
        }
        let other = glyphs(runtime(bottom, "BOTTOM").renderFrame(at: 0))
        try #require(other.count == 6)
        #expect(zip(other, other.dropFirst()).allSatisfy { $0.params.x >= $1.params.x })
        #expect(other[0].params.x > 0.1 && other[5].params.x < -0.1)
    }

    @Test func shortAndMalformedPathsClipCleanly() {
        func count(_ tp: TextPath) -> Int {
            let gs = glyphs(runtime(tp, "ABCDEFGHIJ").renderFrame(at: 0))
            for g in gs {
                #expect((0..<4).allSatisfy { g.rect[$0].isFinite && g.params[$0].isFinite })
            }
            return gs.count
        }
        let short = TextPath(Path().moveTo(0, 40).lineTo(24, 40))
        #expect((1..<10).contains(count(short)))
        #expect((1..<10).contains(count(straight.startOffset(-40))))
        #expect(count(straight.startOffsetFrac(2)) == 0)
        #expect(count(TextPath(Path())) == 0)
        #expect(count(TextPath(Path().moveTo(10, 10).lineTo(10, 10))) == 0)
        #expect(count(.arc(Vec2(50, 50), 0, 0, .pi)) == 0)
        #expect(count(.arc(Vec2(50, 50), 50, 1, 1)) == 0)
        #expect(count(.arc(Vec2(.nan, 50), 50, 0, .pi)) == 0)
    }

    @Test func richViewBoxScalesThePathAndPreservesSpanInk() throws {
        func shape(_ w: Float) -> [RenderInstance] {
            let path = TextPath(Path().moveTo(0, 50).lineTo(100, 50))
                .anchor(.middle).startOffsetFrac(0.5).viewBox(100, 100)
            let rt = Runtime(state: w, viewport: Vec2(300, 120), pixelScale: 1) { width, _ in
                col().child(rich("RED BLUE", [
                    RichSpan(0..<3).color(.rgba8(255, 0, 0)), RichSpan(4..<8).color(.rgba8(0, 0, 255)),
                ]).key("rich").font(TextStyle(size: 16, weight: 600))
                    .size(width, 100).textPath(path))
            }
            return glyphs(rt.renderFrame(at: 0))
        }
        let g100 = shape(100)
        let g200 = shape(200)
        #expect(abs(try mid(g100) - 50) < 6)
        #expect(abs(try mid(g200) - 100) < 6)
        #expect(g200.count == 7)
        #expect(g200.prefix(3).allSatisfy { $0.fill.x > 0.9 && $0.fill.z < 0.1 })
        #expect(g200.dropFirst(3).allSatisfy { $0.fill.z > 0.9 && $0.fill.x < 0.1 })
    }

    @Test func accessibilityIsOneLabelAndChangingPathsInvalidatesPaint() throws {
        let rt = runtime(straight, "2026-12-10")
        let first = glyphs(rt.renderFrame(at: 0))
        func labels(_ node: AccessibilityNode) -> [AccessibilityNode] {
            (node.id == "arc" ? [node] : []) + node.children.flatMap(labels)
        }
        let matches = labels(rt.accessibilityTree())
        try #require(matches.count == 1)
        #expect(matches[0].children.isEmpty)
        #expect(matches[0].value == "2026-12-10" || matches[0].label == "2026-12-10")
        rt.update(at: 1) { path, tx in
            path = TextPath.arc(Vec2(140, 140), 90, -3 * .pi / 4, -.pi / 4).anchor(.middle).startOffsetFrac(0.5)
            tx.instant()
        }
        let second = glyphs(rt.renderFrame(at: 1))
        #expect(first.allSatisfy { $0.params.x == 0 })
        #expect(second.count == first.count)
        #expect(second.contains { abs($0.params.x) > 0.1 })
    }
}

extension TextPathTests {
    @Test func lcdIsSuppressedOnlyOnThePath() throws {
        let rt = runtime(straight, "LCD")
        rt.setFontSmoothing(.windfoilRgb)
        let wanted = rt.textSystem.fontSmoothing()
        let drawn = rt.textSystem.smoothing
        let gs = glyphs(rt.renderFrame(at: 0))
        #expect(gs.count == 3)
        #expect(gs.allSatisfy { $0.radii.x == 0 })
        #expect(wanted == .windfoilRgb)
        #expect(rt.textSystem.fontSmoothing() == wanted && rt.textSystem.smoothing == drawn)
    }

    @Test func firstLineClustersRetainTheSameVisualMidpoint() throws {
        let system = TextSystem()
        var gs: [PathGlyph] = []
        let first = system.shape(text: "a\u{301} b\nC", style: TextStyle(size: 26), maxWidth: nil, pixelScale: 2)
        let advance = system.pathGlyphsForLayout(first, 2, &gs)
        #expect(advance > 0)
        #expect(!gs.isEmpty)
        #expect(gs.allSatisfy { $0.quad.utf8Offset < 5 && $0.clusterMid < advance })
        let marks = gs.filter { $0.quad.utf8Offset < 3 }
        let mid = try #require(marks.first).clusterMid
        #expect(marks.allSatisfy { $0.clusterMid == mid })
        #expect(system.pathGlyphsForLayout(first, .nan, &gs) == 0)
        #expect(gs.isEmpty)
    }

    #if os(Linux) || os(macOS) || os(Windows)
    @Test func onlyATurnedColorGlyphRequiresALayer() async throws {
        // Keep registration and the changed process font epoch local to this test.
        await #expect(processExitsWith: .success) {
            try TextPathTests().checkColorPath()
        }
    }

    private func checkColorPath() throws {
        HeadlessRunner.registerFonts([try Self.makeColorXFont()])
        func paint(_ path: TextPath) -> RenderFrame {
            let rt = Runtime(state: path, viewport: Vec2(280, 280), pixelScale: 1) { path, _ in
                col().child(text("AXB").key("color")
                    .font(TextStyle(size: 22, weight: 500)).color(.white)
                    .spanFamily(1..<2, "RuneTextPathColr")
                    .size(240, 240).textPath(path.anchor(.middle).startOffsetFrac(0.5)))
            }
            return rt.renderFrame(at: 0)
        }
        let horizontal = paint(TextPath(Path().moveTo(20, 100).lineTo(220, 100)))
        try #require(glyphs(horizontal).count == 2)
        try #require(horizontal.instances.filter { $0.params.y == KIND_IMAGE }.count == 1)
        try #require(!horizontal.instances.contains { $0.params.y == KIND_LAYER })
        let vertical = paint(TextPath(Path().moveTo(120, 20).lineTo(120, 220)))
        try #require(glyphs(vertical).count == 2)
        let i = try #require(vertical.instances.firstIndex { $0.params.y == KIND_LAYER })
        try #require(i + 2 < vertical.instances.count)
        let layer = vertical.instances[i]
        let image = vertical.instances[i + 1]
        try #require(image.params.y == KIND_IMAGE && image.clip == NO_CLIP)
        try #require(vertical.instances[i + 2].params.y == KIND_LAYER_END)
        try #require(abs(layer.border.y - .pi / 2) < 1e-4)
        try #require(abs(layer.border.z - (image.rect.x + image.rect.z * 0.5)) < 1e-3)
        try #require(abs(layer.border.w - (image.rect.y + image.rect.w * 0.5)) < 1e-3)
        let bytes = try pixels(vertical)
        var colored = 0
        for n in stride(from: 0, to: bytes.count, by: 4) where bytes[n + 3] > 128 {
            if abs(Int(bytes[n]) - Int(bytes[n + 2])) > 40 && bytes[n + 1] < 200 { colored += 1 }
        }
        try #require(colored > 10)
        let quarter = paint(TextPath.arc(Vec2(120, 120), 80, -.pi / 2, 0))
        let curved = try #require(quarter.instances.first { $0.params.y == KIND_LAYER })
        try #require(abs(curved.border.y - .pi / 4) < 0.08)
    }

    /// COLRv0 test face with a single orange X, independent of installed emoji fonts.
    private static func makeColorXFont() throws -> Data {
        let url = try #require(DefaultFonts.fontURL(named: "IBMPlexMono-Regular"))
        let source = try Data(contentsOf: url)
        func be16(_ n: Int) -> Data { Data([UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)]) }
        func be32(_ n: Int) -> Data { be16(n >> 16) + be16(n) }
        func read(_ data: Data, _ offset: Int, _ size: Int = 4) -> Int {
            data[offset..<(offset + size)].reduce(0) { $0 << 8 | Int($1) }
        }
        func checksum(_ data: Data) -> Int {
            var sum = 0
            for i in stride(from: 0, to: data.count, by: 4) {
                sum = (sum + read(data, i)) & 0xffff_ffff
            }
            return sum
        }
        var tables: [String: Data] = [:]
        for i in 0..<read(source, 4, 2) {
            let p = 12 + 16 * i
            let tag = String(decoding: source[p..<(p + 4)], as: UTF8.self)
            let off = read(source, p + 8)
            tables[tag] = source.subdata(in: off..<(off + read(source, p + 12)))
        }
        tables["head"]?.replaceSubrange(8..<12, with: be32(0))
        var name = be16(0) + be16(4) + be16(54), strings = Data()
        for (key, value) in [(1, "RuneTextPathColr"), (2, "Regular"),
                             (4, "RuneTextPathColr Regular"), (6, "RuneTextPathColr-Regular")] {
            let encoded = Data(value.utf16.flatMap { be16(Int($0)) })
            for n in [3, 1, 0x0409, key, encoded.count, strings.count] { name += be16(n) }
            strings += encoded
        }
        tables["name"] = name + strings
        tables["CPAL"] = Data([0,0, 0,1, 0,1, 0,1, 0,0,0,14, 0,0, 0x30,0x90,0xff,0xff])
        tables["COLR"] = Data([0,0, 0,1, 0,0,0,14, 0,0,0,20, 0,1, 0,56, 0,0, 0,1, 0,56, 0,0])
        let count = tables.count
        let selector = Int.bitWidth - count.leadingZeroBitCount - 1
        let search = 16 << selector
        var directory = be32(0x10000), payload = Data(), head = 0
        for n in [count, search, selector, 16 * count - search] { directory += be16(n) }
        for (tag, var table) in tables.sorted(by: { $0.key < $1.key }) {
            let offset = 12 + count * 16 + payload.count
            if tag == "head" { head = offset }
            let length = table.count
            while !table.count.isMultiple(of: 4) { table.append(0) }
            directory += Data(tag.utf8)
            for n in [checksum(table), offset, length] { directory += be32(n) }
            payload += table
        }
        var result = directory + payload
        result.replaceSubrange((head + 8)..<(head + 12), with: be32(0xb1b0afba - checksum(result)))
        return result
    }
    #endif
}
