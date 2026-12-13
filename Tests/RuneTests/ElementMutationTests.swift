import Testing
import Rune

/// Public builders in crates/rune/src/el.rs and el/{key_tests,a11y/properties}.rs.
@Suite("In-place element builders")
struct ElementMutationTests {
    @Test func identityAndLabelsUseTheAuthoredValue() {
        let plain: El<Int> = text("content")
        #expect(plain.keyRef() == nil)
        #expect(plain.labelRef() == nil)
        let original = plain.key("first").labelStatic("First")
        var item = original.key("second")
        item.setKey("third", file: "Example.swift", line: 30, column: 5)
        item.setLabel("Third")
        #expect(item.keyRef() == "third")
        #expect(item.keyLocation == "Example.swift:30:5")
        #expect(item.labelRef() == "Third")
        #expect(original.keyRef() == "first")
        #expect(original.labelRef() == "First")
        item.setKey("")
        item.setLabel("")
        #expect(item.keyRef() == "")
        #expect(item.labelRef() == "")
        let reserved = "\u{1f}key/cafe\u{301}"
        item.setKey(reserved)
        #expect(item.keyRef()?.utf8.elementsEqual(reserved.utf8) == true)
    }

    @Test func appendingToReusedChildrenUpdatesTheMountedTreeOnlyForThisView() {
        let app = Runtime(state: false, viewport: Vec2(220, 180)) { extended, _ -> El<Bool> in
            let shared = memo("body", deps: 1) { () -> El<Bool> in
                col().key("body").sizeFull().child(text("first").key("a").size(90, 20))
            }
            guard extended else { return shared }
            var extra = shared
            extra.pushChild(text("second").key("b").size(90, 20))
            extra.extendChildren(["c", "d"].lazy.map { text($0).key($0).size(90, 20) })
            #expect(shared.children.count == 1)
            #expect(extra.children.compactMap { $0.keyRef() } == ["a", "b", "c", "d"])
            return extra
        }
        for step in 0..<5 {
            let enabled = !step.isMultiple(of: 2)
            app.update(at: Double(step)) { state, tx in state = enabled; tx.instant() }
            _ = app.frame(at: Double(step))
            #expect(app.element(byKey: "a") != nil)
            for key in ["b", "c", "d"] {
                #expect((app.element(byKey: key) != nil) == enabled)
            }
        }
    }
}
