// crates/rune/src/runtime/motion/live_latch_tests.rs
import Foundation
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Live text in fixed boxes")
struct LiveTextSnapshotTests {
    @Test(arguments: [false, true])
    func fixedBoxesKeepFullAccessibilityAndBoundedCaches(native: Bool) throws {
        let plain = LiveText("00:00"), wrapped = LiveText("hi")
        let ticker = LiveText("ok"), clamped = LiveText("one"), zero = LiveText("z")
        var views = 0
        let rt = Runtime(state: (), viewport: Vec2(300, 400)) { _, _ in
            views += 1
            let labels: [El<Void>] = [
                text("00:00").key("plain").size(100, 20).liveText(plain),
                text("init").key("wrapped").size(90, 60).wrap(.wrap).liveText(wrapped),
                text("init").key("trunc").size(70, 20).truncate().liveText(ticker),
                text("init").key("mid").size(70, 20).truncateMiddle().liveText(ticker),
                text("init").key("head").size(70, 20).truncateHead().liveText(ticker),
                text("init").key("clamped").size(90, 44).maxLines(2).liveText(clamped),
                text("init").key("zero").size(0, 20).truncate().liveText(zero),
                text("sibling").key("sibling").size(80, 20)
            ]
            return col().size(300, 400).children(labels)
        }
        func paint(_ tick: Int) {
            let t = Double(tick) / 120
            if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
        }
        func lines(_ key: String) -> Int? {
            guard let node = rt.flatNodes.first(where: { $0.key == key }) else { return nil }
            return rt.nodeTextLayouts[node.nodeId]?.box.shaped.lineCount
        }
        func elided(_ key: String) -> Bool {
            rt.flatNodes.first(where: { $0.key == key })?.elided != nil
        }
        func rects() -> [[Float]?] {
            ["wrapped", "trunc", "mid", "head", "clamped", "sibling"].map { rt.element(byKey: $0)?.rect }
        }
        paint(0)
        let initial = rects(), commits = rt.stats.commits, startViews = views
        let layouts = rt.textSystem.cachedLayoutCount, elisions = rt.textSystem.cachedElisionCount
        let caption = "A long live caption that wraps across several lines inside its fixed box"
        let overflow = "A very long single-line live ticker that overflows seventy points"
        wrapped.set(caption)
        ticker.set(overflow)
        clamped.set("Line one and line two and line three and line four overflowing the clamp")
        zero.set(overflow)
        paint(1)
        #expect(rects() == initial)
        #expect((lines("wrapped") ?? 0) > 1)
        #expect(lines("clamped") == 2)
        for key in ["trunc", "mid", "head", "clamped"] { #expect(elided(key), "Missing elision for \(key)") }
        let tree = rt.accessibilitySnapshot()
        func includes(_ node: AccessibilityNode, _ text: String) -> Bool {
            node.value == text || node.label == text || node.children.contains { includes($0, text) }
        }
        #expect(includes(tree, caption))
        #expect(includes(tree, overflow))
        let web = AccessibilityDump.dictionary(from: tree, isRoot: true, forBrowser: true)
        let json = String(decoding: try JSONSerialization.data(withJSONObject: web), as: UTF8.self)
        #expect(json.contains(caption))
        #expect(json.contains(overflow))
        for (i, short) in ["fit", ""].enumerated() {
            wrapped.set(short)
            ticker.set(short)
            clamped.set(short)
            paint(i + 2)
            if !short.isEmpty { #expect(lines("wrapped") == 1) }
            for key in ["trunc", "mid", "head", "clamped"] { #expect(!elided(key)) }
        }
        wrapped.set("مرحبا بالعالم هذا نص عربي طويل يلتف داخل الصندوق الثابت")
        ticker.set("مرحبا بالعالم هذا نص عربي طويل جدا يتجاوز العرض")
        paint(4)
        #expect((lines("wrapped") ?? 0) > 1)
        #expect(elided("trunc"))
        for i in 0..<30 {
            plain.set("00:\(i)")
            wrapped.set("Wrapped live counter tick \(i) with plenty of words to wrap")
            ticker.set("Truncated live counter tick \(i) overflowing seventy points")
            clamped.set("Clamped live counter tick \(i) with many words spanning three lines or more")
            paint(5 + i)
        }
        #expect(rt.stats.commits == commits)
        #expect(views == startViews)
        #expect(rects() == initial)
        #expect(rt.textSystem.cachedLayoutCount == layouts)
        #expect(rt.textSystem.cachedElisionCount == elisions)
    }

    @Test(arguments: [false, true])
    func incompatibleTextKeepsTheAuthoredSource(native: Bool) {
        let live = LiveText("from live")
        let rt = Runtime(state: TextEdit("editor authored"), viewport: Vec2(300, 300)) { _, _ in
            let labels: [El<TextEdit>] = [
                rich([TextSpan("spanned authored")]).key("spanned").liveText(live),
                text("reveal authored").key("reveal").reveal(wordFade: 0.2).liveText(live),
                text("secret authored").key("secret").secure().liveText(live),
                text("link authored").key("link").link(TextLink(0..<4, id: "go")).liveText(live),
                textInput(key: "editor", \TextEdit.self).liveText(live),
                el().key("box").size(20, 20).liveText(live)
            ]
            return col().sizeFull().children(labels)
        }
        for tick in 0...1 {
            if tick == 1 {
                #expect(live.set("later update"))
                #expect(!rt.livePending)
            }
            if native { _ = rt.renderFrame(at: Double(tick)) } else { _ = rt.frame(at: Double(tick)) }
            #expect(rt.liveSubscriptions.isEmpty)
            for key in ["spanned", "reveal", "link", "editor"] {
                #expect(rt.element(byKey: key)?.text == "\(key) authored")
            }
            #expect(rt.element(byKey: "secret")?.text == nil)
            #expect(rt.element(byKey: "box")?.text == nil)
        }
    }
}
