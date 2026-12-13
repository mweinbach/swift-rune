import Testing
@testable import Rune
import RuneMotion

@Suite("Scoped focus asks")
@MainActor
struct ScopedFocusRequestTests {
    @Test func scopedRequestsSurviveMergeAndUnscopedRequestsClearScope() {
        var tx = Tx()
        tx.blur()
        tx.returnFocus("trigger", ring: true)
        #expect(tx.requested().focus() == nil)
        tx.focus("edit", ring: true)
        #expect(tx.requested().blur())
        #expect(tx.requested().focus() == .init(key: "edit", ring: true, kind: .focus))
        tx.focusIn("row-2", "grip", ring: true)
        #expect(tx.requested().focus() == .init(scope: "row-2", key: "grip", ring: true, kind: .focus))
        var later = Tx()
        later.focusWhenShownIn("row-3", "grip", ring: false)
        tx.merge(later)
        #expect(tx.requested().focus() == .init(scope: "row-3", key: "grip", ring: false, kind: .whenShown))
        tx.focus("plain")
        #expect(tx.requested().focus()?.scope == nil)
        tx.focusIn("row-2", "grip", ring: false)
        tx.focusWhenShown("plain", ring: true)
        #expect(tx.requested().focus()?.scope == nil)
    }

    private static func repeated() -> Runtime<Bool> {
        let rt = Runtime<Bool>(state: false, viewport: Vec2(260, 260), pixelScale: 1) { loaded, _ in
            func row(_ key: String, _ target: String) -> El<Bool> {
                col().key(key).size(180, 48)
                    .child(el().key("grip").size(140, 24).child(el().key(target).size(40, 24).focusable()))
                    .child(text("Docs").size(160, 24).key("links").link(TextLink(0..<4, id: "docs")))
            }
            var root: El<Bool> = col().sizeFull().child(row("one", "first")).child(row("two", "second"))
            if loaded { root = root.child(row("three", "last")) }
            return root
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func scopedDescendantsAndDeferredControlsIgnoreEarlierSiblings() {
        let rt = Self.repeated()
        rt.update(at: 0.01) { _, tx in
            tx.blur()
            tx.focusIn("two", "grip", ring: true)
        }
        _ = rt.frame(at: 0.02)
        #expect(rt.focusedKey == "second")
        #expect(rt.focusVisible)
        rt.update(at: 0.03) { _, tx in tx.focusWhenShownIn("three", "grip", ring: false) }
        _ = rt.frame(at: 0.04)
        #expect(rt.focusedKey == "second")
        #expect(rt.focusWhenShownPending)
        rt.update(at: 0.05) { loaded, _ in loaded = true }
        _ = rt.frame(at: 0.06)
        #expect(rt.focusedKey == "last")
        #expect(!rt.focusWhenShownPending && !rt.focusVisible)
    }

    @Test func scopeMustBeAnAncestorExceptForInlineLinks() {
        let rt = Self.repeated()
        #expect(rt.focusWhenShownTarget("grip", scope: "grip") == nil)
        #expect(rt.focusWhenShownTarget("docs", scope: "") == nil)
        #expect(rt.focusWhenShownTarget("grip", scope: "missing") == nil)
        #expect(rt.focusWhenShownTarget("docs", scope: "links")?.link == 0)
        rt.update(at: 0.01) { _, tx in tx.focusIn("two", "docs", ring: true) }
        _ = rt.frame(at: 0.02)
        #expect(rt.focusedKey == "docs")
        #expect(rt.focusedPath?.contains("@two/") == true)
    }
}
