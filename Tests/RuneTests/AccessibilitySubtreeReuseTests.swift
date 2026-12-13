import Testing
@testable import Rune

@Suite("Incremental reader tree parity")
struct AccessibilitySubtreeReuseTests {
    private struct Model {
        var step = 0
        var edit = TextEdit("before")
    }

    private func find(_ id: String, _ node: AccessibilityNode) -> AccessibilityNode? {
        if node.id == id { return node }
        for child in node.children {
            if let match = find(id, child) { return match }
        }
        return nil
    }

    private func checked(_ rt: Runtime<Model>) -> AccessibilityNode {
        let actual = rt.accessibilitySnapshot()
        let saved = rt.accessibilityProjectionCache
        rt.accessibilityProjectionCache = nil
        let expected = rt.accessibilitySnapshot()
        rt.accessibilityProjectionCache = saved
        #expect(actual == expected)
        return actual
    }

    private func card(_ i: Int, body: String) -> El<Model> {
        var card: El<Model> = col().key("card-\(i)").role("region").label("Card \(i)").size(280, 40)
        for line in 0..<6 {
            card = card.child(text("Card \(i) line \(line): \(body)").key("line-\(i)-\(line)").size(260, 14))
        }
        return card.child(row().key("btn-\(i)").role("button").focusable().size(100, 20)
            .child(text("Open \(i)").key("btn-text-\(i)")))
    }

    @Test(arguments: [true, false])
    func oneDirtyCardAndThenAPrependedBanner(reuseMemo: Bool) throws {
        let rt = Runtime(state: Model(), viewport: Vec2(320, 1200)) { state, _ in
            var root: El<Model> = col().key("root").sizeFull()
            if state.step == 2 { root = root.child(text("Banner").key("banner").size(300, 30)) }
            for i in 0..<24 {
                let changed = i == 23 && state.step > 0
                func item() -> El<Model> {
                    self.card(i, body: changed ? "edited" : "unchanged static text")
                }
                root = root.child(reuseMemo ? memo("card-memo-\(i)", deps: changed) { item() } : item())
            }
            return root
        }
        _ = rt.frame(at: 0)
        let initial = checked(rt)
        let cache = try #require(rt.accessibilityProjectionCache)
        #expect(cache.stats.nodesBuilt >= 24 * 9)
        #expect(cache.stats.nodesReused == 0)
        for step in 1...2 {
            let time = Double(step) / 60
            rt.update(at: time) { state, tx in state.step = step; tx.instant() }
            _ = rt.frame(at: time)
            let next = checked(rt)
            #expect(cache.stats.subtreesReused >= (step == 1 ? 23 : 24))
            #expect(cache.stats.nodesReused >= 23 * 9)
            #expect(cache.stats.nodesBuilt <= (step == 1 ? 12 : 3))
            #expect(find("line-23-0", next)?.value?.hasSuffix("edited") == true)
            #expect(find("line-23-0", initial)?.value?.hasSuffix("unchanged static text") == true)
            if step == 2 {
                #expect(find("line-0-0", initial)?.frame != find("line-0-0", next)?.frame)
            }
        }
    }

    @Test func memoUnderChangingAncestorsNeverRetainsInheritedActionsOrState() throws {
        let rt = Runtime(state: Model(), viewport: Vec2(280, 180)) { state, _ in
            let part: El<Model> = memo("tools", deps: 0) {
                col().key("panel").size(160, 80)
                    .child(el().key("item").role(.tab).label("Open").size(120, 30).focusable())
            }
            return col().key("root").sizeFull()
                .disabled(state.step == 1).readOnly(state.step == 2).inert(state.step == 3)
                .focusGroup(state.step == 4)
                .child(part)
        }
        for i in 0...5 {
            rt.update { state, _ in state.step = i }
            _ = rt.frame(at: Double(i) / 60)
            let item = try #require(find("item", checked(rt)))
            #expect(item.isDisabled == (i == 1 || i == 3))
            #expect(item.isReadOnly == (i == 2))
            #expect(item.actions.contains(.press) == !item.isDisabled)
            #expect(item.selectedState == (i == 4 ? false : nil))
        }
    }

    @Test func editorsAndLiveLabelsDoNotInvalidateUnrelatedBranches() throws {
        let words = LiveText("first")
        let rt = Runtime(state: Model(), viewport: Vec2(320, 700)) { _, _ in
            var root: El<Model> = col().key("root").sizeFull()
            for i in 0..<10 { root = root.child(self.card(i, body: "same")) }
            var label: El<Model> = text("first").key("legend").size(140, 24)
            label.liveText = words
            return root.child(label)
                .child(textInput(key: "field", \Model.edit).size(140, 30).labelledBy("legend"))
        }
        _ = rt.frame(at: 0)
        let initial = checked(rt)
        let cache = try #require(rt.accessibilityProjectionCache)
        let before = rt.commitCount
        words.set("second")
        _ = rt.frame(at: 0.01)
        #expect(rt.commitCount == before)
        let updated = checked(rt)
        #expect(find("field", initial)?.label == "first")
        #expect(find("field", updated)?.label == "second")
        #expect(cache.stats.subtreesReused >= 10)
        #expect(cache.stats.nodesBuilt <= 3)
        rt.update { state, tx in state.edit = TextEdit("after"); tx.focus("field") }
        _ = rt.frame(at: 0.1)
        let edited = checked(rt)
        #expect(find("field", edited)?.value == "after")
        #expect(find("field", edited)?.isFocused == true)
        #expect(cache.stats.subtreesReused >= 10)
    }

    @Test func changedTailAndEquivalentUnicodeCannotUseOldChildArrays() throws {
        let rt = Runtime(state: Model(), viewport: Vec2(280, 180)) { state, _ in
            let label = state.step == 0 ? "caf\u{e9}" : "cafe\u{301}"
            var title: El<Model> = col().key("panel").sizeFull()
                .child(text(label).key("name").size(120, 22))
            if state.step != 2 {
                title = title.child(text("detail").key("tail").size(120, 20))
            }
            return col().key("root").child(title)
        }
        for i in 0...3 {
            rt.update { state, tx in state.step = i; tx.instant() }
            _ = rt.frame(at: Double(i) / 60)
            let root = checked(rt)
            let words = try #require(find("name", root)?.value)
            #expect(words.utf8.count == (i == 0 ? 5 : 6))
            #expect((find("tail", root) != nil) == (i != 2))
        }
    }
}
