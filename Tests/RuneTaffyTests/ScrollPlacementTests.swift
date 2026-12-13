import Testing
@testable import RuneTaffy

@Suite("Scroll wrapper sizing and intrinsic heights")
struct ScrollPlacementTests {
    @Test func inlineAndColdPlacements() {
        let cases: [(Dimension, Dimension, Overflow, Bool)] = [
            (.auto, .length(0), .scroll, true),
            (.auto, .length(0), .hidden, false),
            (.auto, .percent(0.5), .scroll, true),
            (.length(240), .auto, .hidden, true),
            (.percent(1), .auto, .hidden, true),
            (.auto, .auto, .scroll, false),
            (.fitContentPx(100), .auto, .scroll, false),
            (.length(.infinity), .auto, .scroll, false),
            (.auto, .length(.infinity), .scroll, false),
        ]
        for (height, basis, overflow, zero) in cases {
            for tier in 0...2 {
                var inner = CompactStyle.runeBase(.column)
                inner.setHeight(height)
                inner.setMaxHeight(.length(300))
                inner.setFlexBasis(basis)
                inner.setFlexGrow(basis == .zero ? 1 : 0)
                inner.setOverflow(overflow == .scroll ? .hidden : .scroll, overflow)
                if tier == 1 { inner.setMarginX(8) }
                if tier == 2 { inner.setEqualColumns(2) }
                let inline = inner.heapBytes() == 0
                let wrapper = inner.takeBoxPlacement()
                #expect(wrapper.flexBasis == basis && wrapper.size.height == height)
                #expect(wrapper.maxSize.height == .length(300))
                #expect(wrapper.overflow.y == overflow && inner.overflow.y == overflow)
                #expect(inner.size == Size(width: .auto, height: .auto))
                #expect(inner.flexShrink == 1 && inner.flexGrow == 1)
                #expect(inner.flexBasis == (zero ? .zero : .auto))
                if inline { #expect(inner.heapBytes() == 0) }
                if tier == 2 { #expect(inner.gridTemplateColumns.count > 0) }
            }
        }
    }
}
