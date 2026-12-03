import Foundation
import Testing
@testable import Rune

/// Relayout after a text epoch change re-shapes retained text layouts (upstream 36b387414,
/// `runtime/tests/relayout/text_epoch.rs`). Swift keys every retained `TextLayoutBox` by a
/// `TextShapeKey` carrying the font epoch and language tag, so a resize relayout that follows a
/// family or language switch must never reuse a layout shaped in the old fonts. PaintKeep epochs
/// and the `text_fill` side of that commit are S2's (Runtime/PaintKeep.swift, Runtime/TextFill.swift).
@Suite(.serialized)
struct Sync3355RuntimeA11yTextEpochTests {

    struct St {
        var live = LiveText("\u{6F22}")
    }

    private static func makeRuntime() -> Runtime<St> {
        Runtime<St>(state: St(), viewport: Vec2(400, 300), pixelScale: 1.0) { s, _ in
            col()
                .wFull()
                .hFull()
                .child(text(s.live).key("live_han"))
                .child(text("\u{6F22}").key("static_cjk"))
                .child(text("\u{6F22} \u{6F22}\u{5B57}").key("wrapped").w(120).wrap(.wrap))
                .child(text("\u{6F22}\u{6F22}\u{5B57}\u{5B57}\u{6F22}\u{5B57}").key("trunc").w(36).truncate())
                .child(text("\u{6F22}\n\u{5B57}").key("para_cjk").w(120).wrap(.wrap).selectable(true))
        }
    }

    // `trunc` stays in the view (upstream's live_trunc) but has no retained `nodeTextLayouts` box in
    // Swift: truncated single-line labels shape through the elision cache, which TextSystem
    // already clears on a font-epoch change.
    private static let keys = ["live_han", "static_cjk", "wrapped", "para_cjk"]

    private static func shapeKey(_ rt: Runtime<St>, _ key: String) -> TextShapeKey? {
        guard let node = rt.flatNodes.first(where: { $0.key == key }) else { return nil }
        return rt.nodeTextLayouts[node.nodeId]?.box.shapeKey
    }

    @Test func relayoutAfterFontFamilyChangeReshapesCJKTextInTheNewEpoch() throws {
        let rt = Self.makeRuntime()
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 1.0 / 60.0)
        let epoch0 = rt.textSystem.currentFontEpoch
        let missing0 = Self.keys.filter { Self.shapeKey(rt, $0) == nil }
        #expect(missing0.isEmpty, "laid out: missing \(missing0)")
        for k in Self.keys {
            guard let key = Self.shapeKey(rt, k) else { continue }
            #expect(key.fontEpoch == epoch0, "\(k) must record the initial font epoch")
        }

        let (origSans, origMono) = rt.textSystem.families()
        defer { _ = rt.textSystem.setFamilies(sans: origSans, mono: origMono) }
        let nextSans = origSans == "monospace" ? "sans-serif" : "monospace"
        #expect(rt.textSystem.setFamilies(sans: nextSans, mono: origMono))
        let epoch1 = rt.textSystem.currentFontEpoch
        #expect(epoch1 != epoch0, "setFamilies must advance the font epoch")

        // A resize-only relayout right after the switch.
        rt.viewport = Vec2(380, 300)
        _ = rt.frame(at: 2.0 / 60.0)
        let missing = Self.keys.filter { !missing0.contains($0) && Self.shapeKey(rt, $0) == nil }
        #expect(missing.isEmpty, "re-laid out: missing \(missing)")
        let stale = Self.keys.filter { Self.shapeKey(rt, $0).map { $0.fontEpoch != epoch1 } ?? false }
        #expect(stale.isEmpty, "must re-shape instead of reusing a stale-epoch layout: \(stale)")

        // A subsequent resize in the same epoch keeps the epoch.
        rt.viewport = Vec2(360, 300)
        _ = rt.frame(at: 3.0 / 60.0)
        for k in Self.keys where !missing0.contains(k) {
            #expect(Self.shapeKey(rt, k)?.fontEpoch == epoch1, "\(k) keeps its epoch when unchanged")
        }
    }

    @Test func relayoutAfterLanguageChangeReshapesStaleLeaves() throws {
        let rt = Self.makeRuntime()
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 1.0 / 60.0)
        defer { _ = rt.textSystem.setLanguage(nil) }
        #expect(rt.textSystem.setLanguage("ja"))
        rt.viewport = Vec2(390, 300)
        _ = rt.frame(at: 2.0 / 60.0)
        for k in ["live_han", "static_cjk"] {
            let key = try #require(Self.shapeKey(rt, k))
            #expect(key.languageTag == rt.textSystem.language, "\(k) must re-shape in the new language")
            #expect(key.fontEpoch == rt.textSystem.currentFontEpoch)
        }
    }
}
