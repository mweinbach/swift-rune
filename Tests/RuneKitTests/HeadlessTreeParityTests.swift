import Testing
import Rune
@testable import RuneKit

@Suite("Headless tree selection")
struct HeadlessTreeParityTests {
    @Test func commandTogglesSelectionWithoutActivatingBranches() {
        var tree = TreeModel<Int>(multiSelect: true)
        tree.insertBranch(parent: nil, id: "open", data: 1)
        tree.insertBranch(parent: nil, id: "closed", data: 2)
        tree.select("open")
        let plain = tree.click("closed", mods: Mods(cmd: true))
        #expect(!plain)
        #expect(tree.selectedIDs == ["open", "closed"])
        #expect(tree.cursorID == "closed")
        #if os(Linux) || os(Windows) || os(Android)
        let physical = tree.click("open", mods: Mods(ctrl: true))
        #expect(!physical)
        #expect(tree.selectedIDs == ["closed"])
        #expect(tree.cursorID == "open")
        #endif
        #expect(!tree.isExpanded("open"))
        #expect(!tree.isExpanded("closed"))
    }
}
