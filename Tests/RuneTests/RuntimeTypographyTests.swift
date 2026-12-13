import Testing
@testable import Rune

@Suite("Text style projection through runtime layout")
struct RuntimeTypographyTests {
    @Test func tabColumnsMoveTheHighlightAndPreserveDocumentBytes() throws {
        let raw = "\tlet\tx = 1;"
        let font = TextStyle(size: 14).family(.monospace)
        let rt = Runtime(state: 4, viewport: Vec2(640, 400)) { columns, _ in
            var root: El<Int> = col().wFull().itemsStart()
            for tabs in [1, 2, 4, 8] {
                root = root.child(text(raw).key("t\(tabs)").font(font)
                    .monoTabColumns(tabs).selectable()
                    .textHighlight(TextHighlight(5..<6, bg: .white, key: "x\(tabs)")))
            }
            return root.child(text("  let x = 1;").key("two").font(font))
                .child(text("    let x = 1;").key("four").font(font))
                .child(text("        let     x = 1;").key("eight").font(font))
                .child(text(raw).key("dynamic").font(font).monoTabColumns(columns))
        }
        _ = rt.frame(at: 0)
        func width(_ key: String) throws -> Float {
            let info = try #require(rt.element(byKey: key))
            return info.target[2]
        }
        let w1 = try width("t1"), w2 = try width("t2")
        let w4 = try width("t4"), w8 = try width("t8")
        #expect(w1 < w2 && w2 < w4 && w4 < w8)
        #expect(abs(try width("two") - w2) < 0.75)
        #expect(abs(try width("four") - w4) < 0.75)
        #expect(abs(try width("eight") - w8) < 0.75)
        let marks = try [2, 4, 8].map { column -> Float in
            let hit = try #require(rt.elements().first { $0.key == "x\(column)" })
            return hit.rect[0]
        }
        #expect(marks[0] < marks[1] && marks[1] < marks[2])
        func labels(_ tree: AccessibilityNode) -> [String] {
            [tree.label, tree.value].compactMap { $0 } + tree.children.flatMap(labels)
        }
        let reading = labels(rt.accessibilitySnapshot())
        #expect(reading.filter { $0 == raw }.count >= 5)
        for tabs in [1, 2, 4, 8] {
            let key = "t\(tabs)"
            #expect(rt.element(byKey: key)?.text == raw)
            rt.update { _, tx in tx.selectAllText(key) }
            _ = rt.frame(at: Double(tabs) / 100)
            #expect(rt.copySelectionText() == raw)
        }
        let before = try #require(rt.element(byKey: "dynamic")?.shapeKey)
        #expect(abs(try width("dynamic") - w4) < 0.25)
        rt.update { value, _ in value = 2 }
        _ = rt.frame(at: 0.1)
        let after = try #require(rt.element(byKey: "dynamic")?.shapeKey)
        #expect(before != after)
        #expect(abs(try width("dynamic") - w2) < 0.25)
    }

    @Test func diagnosticKeysReflectResolvedTextLayoutAndOmitSecrets() throws {
        func view(_ mode: LineHeightMode, _ context: inout Cx<LineHeightMode>) -> El<LineHeightMode> {
            col().wFull().itemsStart()
                .child(text("Plain words that wrap at the column width").key("plain").wrap())
                .child(text("cased").key("cased").textCase(.uppercase))
                .child(text("a-long-token-without-spaces").key("anywhere").wrap().wrapAnywhere())
                .child(text("small BIG").key("span").spanLineHeightMode(6..<9, mode))
                .child(text("private text").key("secret").secure())
        }
        let legacy = Runtime(state: LineHeightMode.relative, viewport: Vec2(240, 400), pixelScale: 2, view: view)
        let native = Runtime(state: LineHeightMode.relative, viewport: Vec2(240, 400), pixelScale: 2, view: view)
        _ = legacy.frame(at: 0)
        _ = native.renderFrame(at: 0)
        let old = try #require(native.element(byKey: "span")?.shapeKey)
        for key in ["plain", "cased", "anywhere", "span"] {
            let expected = try #require(legacy.element(byKey: key)?.shapeKey)
            let actual = try #require(native.element(byKey: key)?.shapeKey)
            #expect(actual == expected)
        }
        #expect(legacy.element(byKey: "secret")?.shapeKey == nil)
        #expect(native.element(byKey: "secret")?.shapeKey == nil)
        native.update { value, _ in value = .topAligned }
        _ = native.renderFrame(at: 0.1)
        let changed = try #require(native.element(byKey: "span")?.shapeKey)
        #expect(old != changed)
    }

    @Test func foregroundChangesDoNotAlterGeometryKeys() {
        func key(_ spans: [TextSpan]?, _ font: TextStyle = .body) -> UInt64 {
            TextShapeKey.compute(text: "hello", spans: spans, pills: [], style: font,
                                 pixelScale: 1, wrapAnywhere: false)
        }
        let plain = key(nil)
        #expect(key([TextSpan("he", color: .black), TextSpan("llo", color: .white)]) == plain)
        #expect(key(nil, TextStyle.body.letterSpacing(1)) != plain)
        #expect(key(nil, TextStyle.body.monoTabColumns(8)) != plain)
        #expect(key(nil, TextStyle.body.lineHeightMode(.topAligned)) != plain)
    }

    @Test func heightModesChangeTheMountedShapeAndLayoutTogether() throws {
        let mixed = TextStyle(size: 12).lh(20)
        func big(_ key: String) -> El<LineHeightMode> {
            rich("small BIG", [RichSpan(6..<9).size(24)]).key(key).font(mixed)
        }
        let rt = Runtime(state: LineHeightMode.relative, viewport: Vec2(420, 400)) { mode, _ in
            col().w(400).itemsStart()
                .child(big("relative"))
                .child(big("absolute").lineHeightMode(.absolute))
                .child(big("metrics").lineHeightMode(.fontMetrics))
                .child(big("top").lineHeightMode(.topAligned))
                .child(big("spanTop").spanLineHeightMode(6..<9, .topAligned))
                .child(text("compact").key("floor").font(TextStyle(size: 12).lh(48)).lineHeightMode(.fontMetrics))
                .child(big("dynamic").lineHeightMode(mode))
        }
        _ = rt.frame(at: 0)
        func height(_ key: String) throws -> Float {
            let info = try #require(rt.element(byKey: key))
            return info.target[3]
        }
        let relative = try height("relative"), absolute = try height("absolute")
        let metrics = try height("metrics"), top = try height("top")
        #expect(relative > absolute + 8 && absolute > top)
        #expect(abs(top - 20) <= 1)
        #expect(metrics > top && metrics < relative)
        #expect(abs(try height("spanTop") - 20) <= 1)
        let floor = try #require(rt.element(byKey: "floor"))
        let measured = try #require(floor.textSize)
        #expect(floor.rect[3] < 28)
        #expect(abs(measured[1] - floor.rect[3]) < 0.25)
        let before = try #require(rt.element(byKey: "dynamic")?.shapeKey)
        rt.update { state, _ in state = .topAligned }
        _ = rt.frame(at: 0.016)
        let after = try #require(rt.element(byKey: "dynamic")?.shapeKey)
        #expect(before != after)
        #expect(abs(try height("dynamic") - top) < 0.25)
    }
}
