import Testing
@testable import Rune
import RuneKit

@Suite("Container type scale and shared disclosure behavior")
struct ContainerScaleTests {
    private let kit = Kit.neutral(dark: true)

    @Test func returnCanBelongToAnIndividualSection() throws {
        let rt = Runtime(state: false, viewport: Vec2(320, 220)) { open, _ in
            let section = AccordionSection<Bool>("Files").expanded(open)
                .pressOnReturn().onToggleTx { state, _ in state.toggle() }
                .child(text("Two files").key("files"))
            return Accordion<Bool>().item(section).build(Kit.neutral(dark: true))
        }
        _ = rt.frame(at: 0)
        _ = rt.keyDown(KeyEvent(key: .tab), at: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.elements().first(where: \.focused)?.key == "trigger")
        _ = rt.keyDown(KeyEvent(key: .enter), at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state)
        #expect(rt.elements().first { $0.key == "trigger" }?.expanded == true)
        let region = try #require(rt.elements().first { $0.key == "content" })
        #expect(region.role == .region && region.label == "Files")
        #expect(rt.elements().contains { $0.key == "files" })
        _ = rt.keyDown(KeyEvent(key: .space), at: 0.05)
        _ = rt.frame(at: 0.06)
        #expect(!rt.state)
    }

    @Test func disclosureRejectsBlankPartKeysAndBuildsContentOnlyWhenOpen() {
        var calls = 0
        let disclosure = Headless.Disclosure<Int>("files", open: true)
            .triggerKey(" ").contentKey("\t")
        let open = disclosure.contentWith { calls += 1; return text("inside") }.buildParts()
        #expect(open.trigger.keyId == "files-trigger")
        #expect(open.content?.keyId == "files-content")
        let closed = disclosure.open(false).contentWith { calls += 1; return text("hidden") }.buildParts()
        #expect(calls == 1 && closed.content == nil)
    }

    @Test func onlyTheFocusedSearchClosureMutatesItsPanel() {
        struct Panels {
            var search = [TextEdit(), TextEdit()]
        }
        var model = Panels()
        model.search[1].focused = true
        let rt = Runtime(state: model, viewport: Vec2(300, 400)) { state, _ in
            let kit = Kit.neutral(dark: true)
            var root: El<Panels> = col().w(300)
            for index in state.search.indices {
                let list = List<Panels>().search(state.search[index], placeholder: "Search")
                    .onSearchEdit(get: { $0.search[index] }, set: { $0.search[index] = $1 })
                    .item(ListItem("Row"))
                root = root.child(col().key("panel-\(index)").child(list.build(kit: kit)))
            }
            return root
        }
        _ = rt.frame(at: 0)
        _ = rt.ime(.commit("hi"))
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(rt.state.search.map(\.text) == ["", "hi"])
    }

    @Test func listRowsSearchAndCardIconsFollowTextScale() throws {
        let scaled = kit.withTextScale(1.5)
        let list = List<Int>().search(TextEdit(), placeholder: "Search")
            .item(ListItem("One").selected().group("Group"))
            .active(0).activeIcon(scaled.glyph.search).build(kit: scaled)
        func find(_ node: El<Int>, _ key: String) -> El<Int>? {
            if node.keyId == key { return node }
            for child in node.children {
                if let match = find(child, key) { return match }
            }
            return nil
        }
        let input = try #require(find(list, "input"))
        #expect(input.textStyle.size == 21 && input.textStyle.lineHeight == 30)
        let item = try #require(find(list, "item0"))
        let label = try #require(item.children.first)
        #expect(label.textStyle.size == 21 && label.textStyle.lineHeight == 31.5)
        let empty = List<Int>().emptyMessage("No results").build(kit: scaled)
        let emptyText = try #require(find(empty, "empty")?.children.first)
        #expect(emptyText.textStyle == scaled.text(TextStyle(size: 14, weight: 400).lh(21)))
        let rt = Runtime(state: 0, viewport: Vec2(520, 400)) { _, _ in
            col().child(list).child(Card<Int>().title("Inbox", icon: scaled.glyph.search).build(scaled))
        }
        _ = rt.frame(at: 0)
        let widths = rt.elements().filter { $0.role == .icon }.map { $0.rect[2] }
        #expect(widths.filter { $0 == 24 }.count == 3)
        #expect(widths.filter { $0 == 21 }.count == 1)
    }
}
