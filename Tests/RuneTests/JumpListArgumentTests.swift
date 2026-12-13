import Testing
@testable import Rune

@Suite struct JumpListArgumentTests {
    @Test func unchangedListsCoalesceWithoutAliasingDistinctPaths() {
        let composed = "résumé", decomposed = "re\u{301}sume\u{301}"
        let raw = JumpItem(title: "Open", argument: composed)
        let item = raw.description("Open this document")
        #expect(raw.description.isEmpty && item.description == "Open this document")
        let other = JumpItem(title: "Open", argument: decomposed).description(item.description)
        let first = JumpList().task(item).category("Recent", items: [item]).lead("--open")
        let second = JumpList().task(item).category("Recent", items: [other]).lead("--open")
        #expect(Set([first, second]).count == 2)
        #expect(first.lead(composed) != first.lead(decomposed))
        #expect(first.category(composed, items: [item]) != first.category(decomposed, items: [item]))
        let store = JumpListStore()
        var queued: [JumpList] = []
        for list in [first, first, second, second] {
            store.submit(list, headless: false) { queued.append($0) }
        }
        #expect(queued == [first, second])
    }
}
