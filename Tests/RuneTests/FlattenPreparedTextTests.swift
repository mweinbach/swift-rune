import Testing
@testable import Rune
import RuneMotion

@Suite("Text and motion preparation during flattening")
struct FlattenPreparedTextTests {
    @Test func clearSecureRangesEvenWhenSecurityComesFromTheLens() throws {
        var secret = TextEdit("abcdef")
        secret.isSecure = true
        let rt = Runtime(state: secret, viewport: Vec2(240, 80)) { _, _ in
            memo("editor", deps: 0) { () -> El<TextEdit> in
                let field = textInput(key: "field", \TextEdit.self)
                    .textHighlight(TextHighlight(0..<4, bg: .white))
                    .strike(0..<4).doubleStrike(1..<4).doubleUnderline(0..<6)
                    .textIndent(12).isolate(1..<5, .rtl)
                return col().child(field)
            }
        }
        _ = rt.frame(at: 0)
        let field = try #require(rt.flatNodes.first { $0.key == "field" }?.el)
        #expect(field.isSecure)
        #expect(field.textHighlights?.isEmpty != false)
        #expect(field.elStrikes.isEmpty)
        #expect(field.textDecorations.isEmpty)
        #expect(field.isolatesSpec.isEmpty)
        #expect(field.textStyle.textIndent == 0)
        rt.update { s, _ in s.isSecure = false }
        _ = rt.frame(at: 0.1)
        let visible = try #require(rt.flatNodes.first { $0.key == "field" }?.el)
        #expect(!visible.isSecure)
        #expect(visible.textHighlights?.count == 1)
        #expect(visible.textDecorations.count == 2)
        #expect(visible.textStyle.textIndent == 12)
    }

    @Test func revealedLabelRetainsOnlySafeDecorationsWhileMounted() throws {
        let rt = Runtime(state: true, viewport: Vec2(240, 80)) { open, _ in
            var root: El<Bool> = col().sizeFull()
            if open {
                let label: El<Bool> = text("abcdef").key("label")
                    .textHighlight(TextHighlight(1..<4, bg: .white))
                    .strike(0..<4).doubleUnderline(0..<6)
                    .secure().revealed().selectable()
                    .textCase(.uppercase).textIndent(12)
                    .trailingOnLastLine(5, text("private").key("tail"))
                    .transition(.blurReplace())
                root = root.child(label)
            }
            return root
        }
        _ = rt.frame(at: 0)
        let node = try #require(rt.flatNodes.first { $0.key == "label" })
        #expect(node.el.textHighlights?.count == 1)
        #expect(node.el.elStrikes.count == 1)
        #expect(node.el.textDecorations.isEmpty)
        #expect(node.el.textCaseValue == nil)
        #expect(node.el.textStyle.textIndent == 0)
        #expect(node.el.children.isEmpty)
        #expect(!rt.flatNodes.contains { $0.key == "tail" })
        rt.update { open, _ in open = false }
        _ = rt.frame(at: 1.0 / 60)
        let exiting = try #require(rt.exitingSnapshots[node.nodeId]?.el)
        #expect(exiting.textHighlights?.isEmpty != false)
        #expect(exiting.elStrikes.isEmpty)
        #expect(exiting.isRevealed == false)
    }

    @Test func lateSpanModifiersClearLiveSourcesInsideSharedChildren() throws {
        let value = LiveText("01234")
        let rt = Runtime(state: 0, viewport: Vec2(220, 120)) { _, _ in
            memo("labels", deps: 0) { () -> El<Int> in
                col()
                    .child(text("first").liveText(value).spanFamily(0..<3, .mono).key("a"))
                    .child(text("other").liveTextReflow(value).spanFeature(2..<4, "tnum").key("b"))
                    .child(text("watch").liveText(value).key("c"))
            }
        }
        for step in 0..<2 {
            _ = rt.frame(at: Double(step))
            for (key, content) in [("a", "first"), ("b", "other")] {
                let label = try #require(rt.flatNodes.first { $0.key == key }?.el)
                #expect(label.liveText == nil)
                #expect(label._cold?.liveTextLayout == nil)
                #expect(label.plainText == content)
            }
            let live = try #require(rt.flatNodes.first { $0.key == "c" }?.el.liveText)
            #expect(live.get() == value.get())
            value.setInstant("updated")
            rt.update { state, _ in state += 1 }
        }
    }

    @Test func anchorWithoutACurveFallsBackToParent() throws {
        let curve = Anim<Float>(curve: .tween(duration: 0.33, easing: .linear))
        let rt = Runtime(state: 0, viewport: Vec2(200, 120)) { _, _ in
            col().sizeFull()
                .child(el().key("anchor").size(40, 20))
                .child(col().hoverMotionWithin(curve, .instant)
                    .child(el().anchored("anchor", side: .bottom).key("panel").size(120, 20)))
        }
        _ = rt.frame(at: 0)
        let panel = try #require(rt.flatNodes.first { $0.key == "panel" })
        #expect(rt.inheritedHoverCurvesByPath[panel.path]?.enter == curve)
    }
}
