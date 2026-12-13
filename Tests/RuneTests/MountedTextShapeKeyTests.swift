import Testing
@testable import Rune

@Suite("Resolved text layout keys")
@MainActor
struct MountedTextShapeKeyTests {
    @Test func mountedKeysNameTheSameCacheEntryAsDirectShaping() throws {
        let rt = Runtime(state: false, viewport: Vec2(240, 400), pixelScale: 2) { changed, _ in
            let line: El<Bool> = text("Plain words that wrap at the column width").wrap().key("plain")
            return col().wFull().itemsStart()
                .child(changed ? line.setContent("Other words") : line)
                .child(text("cased").key("cased").textCase(.uppercase))
                .child(text("a-long-token-without-spaces").key("anywhere").wrap().wrapAnywhere())
                .child(text("private").key("secret").secure())
        }
        _ = rt.frame(at: 0)

        func mounted(_ key: String) throws -> TextLayoutBox {
            let node = try #require(rt.flatNodes.first { $0.key == key })
            return try #require(rt.nodeTextLayouts[node.nodeId]?.box)
        }

        for name in ["plain", "cased", "anywhere"] {
            let box = try mounted(name)
            let key = box.shapeKey
            let style = box.style
            let text = box.authText
            if name == "cased" { #expect(text == "CASED") }
            let system = rt.textSystem
            let keyed = system.layoutKeyed(retaining: key, text: text, style: style,
                                           maxWidth: 150, pixelScale: 2, emitGlyphs: false)
            let direct = system.layoutKeyed(text: text, style: style,
                                            maxWidth: 150, pixelScale: 2, emitGlyphs: false)
            #expect(keyed === direct)
            #expect(keyed.shapeKey == key)
            let scaled = system.layoutKeyed(retaining: key, text: text, style: style,
                                            maxWidth: 150, pixelScale: 1, emitGlyphs: false)
            #expect(scaled !== direct)
            #expect(scaled.shapeKey != key)
            #expect(scaled.pixelScale == 1)
        }
        let secret = try #require(rt.flatNodes.first { $0.key == "secret" })
        #expect(rt.nodeTextLayouts[secret.nodeId] == nil)
        let old = try mounted("plain").shapeKey
        rt.update { value, _ in value = true }
        _ = rt.frame(at: 0.2)
        let changed = try mounted("plain")
        #expect(changed.authText == "Other words")
        #expect(changed.shapeKey != old)
        let fresh = rt.textSystem.layoutKeyed(text: "Other words", style: changed.style,
                                             maxWidth: nil, pixelScale: 2, emitGlyphs: false)
        #expect(changed.shapeKey == fresh.shapeKey)
    }

    @Test func invalidWidthAndScaleAreNotConvertedToUnrepresentableIntegers() {
        let style = TextStyle(size: 12, wrap: .ellipsis)
        for value in [Float.infinity, -.infinity, .nan, .greatestFiniteMagnitude] {
            let key = TextShapeKey(authText: "cut", spans: nil, pills: [], style: style,
                                   pixelScale: value, fontEpoch: 1, languageTag: nil, maxWidth: value)
            #expect(key.ellipsisMaxWKey == -1)
            #expect(key.scale100 == 100)
        }
    }
}
