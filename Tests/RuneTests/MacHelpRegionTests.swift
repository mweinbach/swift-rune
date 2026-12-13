import Testing
import RuneMotion
@testable import Rune

@Suite("Native tooltip diffs")
struct MacHelpRegionTests {
    typealias Item = MacHelpRegions.Item

    @Test func onlyChangedTagsAreReplacedAndDuplicatesMatchByOccurrence() {
        let copy = Item(rect: [0, 0, 24, 32], text: "Copy")
        let paste = Item(rect: [-0.0, 0, 24, 32], text: "Paste")
        let neg = Item(rect: [-0.0, 0, 24, 32], text: "Copy")
        let invalid = Item(rect: [0, 0, .nan, 8], text: "Invalid")
        let matches = MacHelpRegions.match(
            have: [copy, paste, copy, copy, invalid], want: [neg, copy, invalid, paste])
        #expect(matches == [0, 3, 1, nil, nil])
        #expect(MacHelpRegions.match(have: [copy], want: [paste]) == [nil])
        #expect(MacHelpRegions.match(have: [copy], want: []) == [nil])
    }

    @Test func handlesLargeListsAndKeepsALinearNumberOfTagRegistrations() {
        let old: [Item] = (0..<4096).map { i in
            let top = Float(i * 20)
            return Item(rect: [0, top, 100, top + 18], text: "Row")
        }
        var new = old
        new[250] = Item(rect: [0, 9999, 100, 10017], text: "Moved")
        let matches = MacHelpRegions.match(have: old, want: new)
        #expect(matches[250] == nil)
        #expect(matches.compactMap { $0 }.count == 4095)
        #expect(matches[251] == 251 && matches.last! == 4095)
    }

    @Test func fastPathChecksZoomedOrderAndSkipsCollapsedRects() throws {
        let raw: [(MotionRect, String)] = [
            (MotionRect(left: 10, top: 4, right: 30, bottom: 24), "Copy"),
            (MotionRect(left: 0, top: 0, right: 0.01, bottom: 10), "Empty")
        ]
        let current = Item(rect: [15, 6, 45, 36], text: "Copy")
        func matches(_ zoom: Float, _ item: Item) -> Bool {
            MacHelpRegions.matchesInOrder(count: 1, current: { _ in item }, raw: raw, zoom: zoom, scale: 2)
        }
        #expect(matches(1.5, current))
        #expect(!matches(1, current))
        #expect(!matches(1.5, Item(rect: current.rect, text: "Paste")))
        let edge = MotionRect(left: 10.3, top: 4.74, right: 30, bottom: 24.2)
        let item = try #require(MacHelpRegions.snapped(edge, text: "Copy", zoom: 1, scale: 2))
        #expect(item.rect == [10.5, 4.5, 30, 24])
    }
}
