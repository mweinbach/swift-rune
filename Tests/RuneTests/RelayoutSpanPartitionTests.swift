import Testing
@testable import Rune

@Suite("Relayout spans and authored registrations")
struct RelayoutSpanPartitionTests {
    private let parents: [Int?] = [nil, 0, 1, 2, 3, 4, 3, 2, 7, 8, 8, 0, 11, 12, 13, 14]

    @Test func fixedColumnsSplitFromVirtualAndReplacedDescendants() {
        let result = RelayoutPartition.ranges(count: parents.count, lists: [8], parent: { parents[$0] },
                                               shared: { $0 != 5 && $0 != 11 })
        let expected = [0..<1, 1..<2, 2..<3, 3..<4, 4..<5, 6..<7, 7..<8, 8..<9, 9..<10, 10..<11, 12..<13, 13..<16]
        #expect(result.map(\.current) == expected)
        #expect(result.map(\.previous) == expected)
        let invalid = RelayoutPartition.ranges(count: 3, lists: [], parent: { $0 == 2 ? 2 : nil }, shared: { _ in true })
        #expect(invalid.isEmpty)
    }

    @Test func partitionCoversExactlyTheSharedSlotsForEveryReplacementPattern() {
        for mask in 0..<(1 << 10) {
            let shared: (Int) -> Bool = { mask & (1 << ($0 % 10)) == 0 }
            let result = RelayoutPartition.ranges(count: parents.count, lists: [mask % parents.count],
                                                   parent: { parents[$0] }, shared: shared)
            let expected = parents.indices.filter(shared)
            guard result.flatMap(\.current) == expected, result.flatMap(\.previous) == expected else {
                Issue.record("A moved or replaced slot was counted incorrectly with mask \(mask)")
                return
            }
        }
    }

    @Test func resizingPreservesKeyAndPressDeliveryBesideChangingText() {
        let app = Runtime(state: [Int](), viewport: Vec2(640, 320), pixelScale: 1) { _, _ in
            let fixed: [El<[Int]>] = (0..<32).map { i in
                el().size(80, 8).key("slot\(i)")
                    .onKeyUp { _, _, _ in false }
                    .onAnyPress { state, _, _, _ in state.append(i) }
            }
            return row().sizeFull().child(col().w(80).children(fixed))
                .child(text(String(repeating: "something that wraps ", count: 9)).grow(1))
        }
        _ = app.frame(at: 0)
        let calls = app.viewCallCount
        let expected = Array(0..<32)
        for (i, width) in [Float(420), 560, 296, 890].enumerated() {
            app.setViewport(Vec2(width, 320), pixelScale: 1)
            _ = app.frame(at: Double(i + 1) / 60)
            #expect(app.viewCallCount == calls)
            #expect(app.layoutObservers.input.carried >= 32)
            #expect(app.layoutObservers.input.keyUps.count == 32)
            #expect(app.wantsKeyUp)
        }
        app.pressDownDispatchAnyPressObservers(at: .zero, button: .primary, mods: .none, at: 1)
        #expect(app.state == expected)
    }
}
