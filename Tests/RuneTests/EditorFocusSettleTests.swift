// crates/rune/src/runtime/commit.rs::settle_reads_and_focus
import Testing
@testable import Rune

@Suite("Commit-time editor focus settlement")
struct EditorFocusSettleTests {
    struct Model {
        var draft = TextEdit("before")
    }

    @Test func focusAndBlurExposeUpdatedEditorFlagsInTheSameFrame() {
        let rt = Runtime(state: Model(), viewport: Vec2(240, 120), pixelScale: 1) { state, _ in
            col().sizeFull()
                .child(textInput(key: "field", \Model.draft).size(120, 24))
                .child(text(state.draft.focused ? "typing" : "resting").key("status"))
                .child(el().key("button").focusable(true).size(20, 24))
        }
        _ = rt.frame(at: 0)
        // A mounted target updates its lens before the first view pass.
        for (key, expected) in [("field", true), ("field", true), ("button", false), ("button", false)] {
            let before = rt.viewCommitCount
            rt.update { _, tx in tx.focus(key) }
            _ = rt.frame(at: rt.currentTime + 0.1)
            #expect(rt.focusedKey == key)
            #expect(rt.state.draft.focused == expected)
            #expect(rt.element(byKey: "status")?.text == (expected ? "typing" : "resting"))
            #expect(rt.viewCommitCount == before + 1)
            #expect(!rt.needsCommit)
        }
    }

    @Test func newlyMountedFocusRefreshesEditorDependentContentBeforePresentation() {
        struct Page {
            var show = false
            var edit = TextEdit("draft")
        }
        let rt = Runtime(state: Page(), viewport: Vec2(240, 120)) { page, _ in
            var form: El<Page> = col().sizeFull()
            if page.show {
                form = form.child(textInput(key: "field", \Page.edit).size(120, 24))
            }
            return form.child(text(page.edit.focused ? "typing" : "resting").key("status"))
        }
        _ = rt.frame(at: 0)
        let before = rt.viewCommitCount
        rt.update { page, tx in
            page.show = true
            tx.focus("field")
        }
        _ = rt.frame(at: 0.1)
        #expect(rt.focusedKey == "field" && rt.state.edit.focused)
        #expect(rt.element(byKey: "status")?.text == "typing")
        #expect(rt.viewCommitCount == before + 2)
        #expect(!rt.needsCommit)
    }

    @Test func missingFocusAndUnboundControlsDoNotRefreshTheView() {
        let rt = Runtime(state: (), viewport: Vec2(240, 120), pixelScale: 1) { _, _ in
            el().key("button").focusable(true).size(20, 24)
        }
        _ = rt.frame(at: 0)
        for key in ["button", "missing", "button"] {
            let before = rt.viewCommitCount
            rt.update { _, tx in tx.focus(key) }
            _ = rt.frame(at: rt.currentTime + 0.1)
            #expect(rt.viewCommitCount == before + 1)
            #expect(!rt.needsCommit)
        }
    }
}
