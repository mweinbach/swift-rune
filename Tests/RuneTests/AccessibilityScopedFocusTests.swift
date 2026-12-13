import Testing
import RuneMotion
@testable import Rune

@Suite("Accessibility focus across unrelated fields and live geometry")
@MainActor
struct AccessibilityScopedFocusTests {
    private struct Form {
        var draft = TextEdit("abc")
        var computed: TextEdit {
            get { draft }
            set { draft = newValue }
        }
    }

    private func draw(_ rt: Runtime<Form>, native: Bool) {
        if native { _ = rt.renderFrame(at: 0) }
        else { _ = rt.frame(at: 0) }
    }

    /// A focus ring only repaints the view. A simultaneous change to a
    /// tooltip, a field, or a live transform still has to reach the reader.
    @Test(arguments: [false, true])
    func focusRingRepaintsCanReuseTheMountedView(_ native: Bool) throws {
        let offset = Live<Vec2>(.zero)
        let zoom = Live<Float>(1)
        let rt = Runtime(state: Form(), viewport: Vec2(360, 560)) { _, _ in
            let tab: El<Form> = row().key("tab").role(.tab).label("Tab")
                .focusable().hoverGroupPointer().size(120, 44)
                .helpWhenDescendantTruncated("title", "Full tab tooltip")
                .child(col().key("title").size(40, 40)
                    .child(text("Ok").key("rest").truncate().size(40, 18)
                        .groupOpacity(1, 0).groupFocusWithin("tab"))
                    .child(text("A very long truncated title string").key("focus").truncate().size(40, 18)
                        .groupOpacity(0, 1).groupFocusWithin("tab")))
            return col().key("root").sizeFull()
                .child(row().key("a").role(.button).label("A").focusable().size(60, 20))
                .child(row().key("b").role(.button).label("B").focusable().size(60, 20))
                .child(textInput(key: "field", \Form.draft).size(200, 24).readOnly().label("Title"))
                .child(tab)
                .child(row().key("mover").role(.button).label("Mover").size(80, 20).liveOffset(offset.binding))
                .child(el().key("zoom").size(120, 40).origin(0, 0).liveScale(zoom.binding)
                    .child(row().key("zoomed").role(.button).label("Zoomed").size(60, 20)))
        }
        draw(rt, native: native)
        let link = AccessibilityLink(), fresh = AccessibilityTreeState()
        link.activate()
        func publish() throws -> AccessibilityTreeUpdate {
            let result = try #require(link.service(runtime: rt, windowTitle: "Reader", now: 1))
            let saved = rt.accessibilityProjectionCache
            rt.accessibilityProjectionCache = nil
            let root = rt.nativeAccessibilitySnapshot()
            rt.accessibilityProjectionCache = saved
            #expect(result == fresh.diff(root: root, windowTitle: "Reader", announcement: rt.a11yAnnouncement, now: 1))
            return result
        }
        let first = try publish()
        let commits = rt.commitCount
        let cache = try #require(rt.accessibilityProjectionCache)
        let mover = try #require(first.updatedNodes.first { $0.id == "mover" })
        let zoomed = try #require(first.updatedNodes.first { $0.id == "zoomed" })
        #expect(first.updatedNodes.first { $0.id == "tab" }?.help == nil)
        #expect(rt.accessibilityFrameStamp(title: "Reader", announcement: rt.a11yAnnouncement) != nil)
        func focus(_ key: String, fast: Bool) throws -> AccessibilityTreeUpdate {
            let before = cache.completedRead
            let path = try #require(rt.flatNodes.first { $0.key == key }?.path)
            rt.setFocus(path: path, keyboard: key == "tab", at: 0)
            draw(rt, native: native)
            let result = try publish()
            #expect(rt.commitCount == commits)
            #expect((cache.completedRead == before) == fast, "moving to \(key)")
            #expect(result.updatedNodes.filter(\.isFocused).map(\.id) == [key])
            return result
        }
        _ = try focus("a", fast: true)
        let buttons = try focus("b", fast: true)
        #expect(buttons.updatedNodes.map(\.id) == ["a", "b"])
        _ = try focus("field", fast: false)
        _ = try focus("a", fast: false)
        _ = try focus("b", fast: true)
        let tab = try focus("tab", fast: false)
        #expect(tab.updatedNodes.first { $0.id == "tab" }?.help == "Full tab tooltip")
        let blurred = try focus("a", fast: false)
        #expect(blurred.updatedNodes.first { $0.id == "tab" }?.help == nil)
        offset.set(Vec2(24, 8))
        let moved = try focus("b", fast: false)
        let after = try #require(moved.updatedNodes.first { $0.id == "mover" })
        #expect(after.frame.left == mover.frame.left + 24)
        #expect(after.frame.top == mover.frame.top + 8)
        _ = try focus("a", fast: true)
        zoom.set(1.5)
        let scaled = try focus("b", fast: false)
        let expanded = try #require(scaled.updatedNodes.first { $0.id == "zoomed" })
        #expect(expanded.frame.width == zoomed.frame.width * 1.5)
        _ = try focus("a", fast: true)
    }

    @Test func movedBranchKeepsItsLeafRecordsWhenTheNextUpdateOnlyChangesFocus() throws {
        let rt = Runtime(state: 0, viewport: Vec2(340, 280)) { step, _ in
            let panel: El<Int> = col().key("tools").role(.region).label("Tools").size(240, 90)
                .child(el().key("copy").role(.button).label("Copy").focusable().size(100, 30))
                .child(el().key("paste").role(.button).label("Paste").focusable().size(100, 30))
            return col().key("root").sizeFull()
                .child(el().key("header").size(200, step == 0 ? 30 : 60))
                .child(panel)
                .child(text(step == 2 ? "Other change" : "Stable").key("outside").size(180, 26))
        }
        let link = AccessibilityLink()
        link.activate()
        _ = rt.renderFrame(at: 0)
        let initial = try #require(link.service(runtime: rt, windowTitle: "Reader"))
        let first = try #require(initial.updatedNodes.first { $0.id == "copy" })
        rt.update(at: 1) { state, tx in state = 1; tx.instant() }
        _ = rt.renderFrame(at: 1)
        let moved = try #require(link.service(runtime: rt, windowTitle: "Reader"))
        let after = try #require(moved.updatedNodes.first { $0.id == "copy" })
        #expect(after.frame.top == first.frame.top + 30)
        let cache = try #require(rt.accessibilityProjectionCache)
        #expect(cache.stats.subtreesReused >= 1)
        #expect(cache.stats.fingerprintsReused >= 2)
        let before = cache.completedRead
        for key in ["copy", "paste"] {
            let path = try #require(rt.flatNodes.first { $0.key == key }?.path)
            rt.setFocus(path: path, keyboard: true, at: 1)
            _ = rt.renderFrame(at: 1)
            let update = try #require(link.service(runtime: rt, windowTitle: "Reader"))
            #expect(update.updatedNodes.filter(\.isFocused).map(\.id) == [key])
            #expect(cache.completedRead == before)
        }
        rt.update(at: 2) { state, tx in state = 2; tx.instant() }
        _ = rt.renderFrame(at: 2)
        let latest = try #require(link.service(runtime: rt, windowTitle: "Reader"))
        #expect(!latest.updatedNodes.contains { $0.id == "copy" || $0.id == "paste" })
        #expect(latest.updatedNodes.contains { $0.id == "outside" })
    }

    @Test func equalLengthReplacementAndSelectionRemainObservableWithoutCommit() throws {
        let rt = Runtime(state: Form(), viewport: Vec2(220, 80)) { _, _ in
            col().child(textInput(key: "field", \Form.draft).size(200, 32))
        }
        draw(rt, native: true)
        let link = AccessibilityLink()
        link.activate()
        func field() throws -> AccessibilityNode {
            let update = try #require(link.service(runtime: rt, windowTitle: "Reader"))
            return try #require(update.updatedNodes.first { $0.id == "field" })
        }
        #expect(try field().value == "abc")
        let before = try #require(rt.accessibilityProjectionCache).completedRead
        #expect(link.service(runtime: rt, windowTitle: "Reader") == nil)
        #expect(rt.accessibilityProjectionCache?.completedRead == before)
        rt.state.draft = TextEdit("xyz")
        #expect(try field().value == "xyz")
        rt.state.draft.setSelection(anchor: 1, focus: 3)
        #expect(try field().textSelection == [0, 1, 0, 3])
        rt.state.draft.isSecure = true
        let secure = try field()
        #expect(secure.isSecure && secure.value == nil && secure.textSelection == nil)
        #expect(link.service(runtime: rt, windowTitle: "Reader") == nil)
    }

    @Test func customAndComputedReadsStayInsideTheSnapshot() throws {
        final class Counter { var reads = 0 }
        let counter = Counter()
        let stored = textInput(key: "stored", \Form.draft)
        let rebound = stored.onEdit(get: { form in
            counter.reads += 1
            return form.draft
        }, set: { $0.draft = $1 })
        let computed = textInput(key: "computed", \Form.computed)
        #expect(stored.handlers.editReadsStoredValue)
        for field in [rebound, computed] {
            #expect(!field.handlers.editReadsStoredValue)
            let rt = Runtime(state: Form(), viewport: Vec2(220, 80)) { _, _ in
                col().child(field.size(200, 32))
            }
            draw(rt, native: true)
            let before = counter.reads
            #expect(rt.accessibilityFrameStamp(title: "Reader", announcement: rt.a11yAnnouncement) == nil)
            #expect(counter.reads == before)
            let link = AccessibilityLink()
            link.activate()
            _ = try #require(link.service(runtime: rt, windowTitle: "Reader"))
            rt.state.draft = TextEdit("xyz")
            let next = try #require(link.service(runtime: rt, windowTitle: "Reader"))
            #expect(next.updatedNodes.contains { $0.value == "xyz" })
        }
    }
}
