import Testing
@testable import Rune

@Suite("Scroll builder defaults and overrides")
struct ScrollBuilderTests {
    @Test func anchorControlsAreMutuallyExclusiveAndCopiesIndependent() {
        let plain: El<()> = el()
        #expect(!plain.scrollAnchorEnabled && !plain.excludesScrollAnchor)
        let anchored = plain.scrollAnchor()
        let excluded = anchored.noScrollAnchor()
        #expect(!excluded.scrollAnchorEnabled && excluded.excludesScrollAnchor)
        #expect(anchored.scrollAnchorEnabled && !anchored.excludesScrollAnchor)
        let restored = excluded.scrollAnchor()
        #expect(restored.scrollAnchorEnabled && !restored.excludesScrollAnchor)
        var inPlace = anchored
        inPlace.setNoScrollAnchor()
        #expect(!inPlace.scrollAnchorEnabled && inPlace.excludesScrollAnchor)
        inPlace.scrollAnchorEnabled = true
        #expect(inPlace.scrollAnchorEnabled && !inPlace.excludesScrollAnchor)
        #expect(anchored.scrollAnchorEnabled && !anchored.excludesScrollAnchor)
        #expect(!plain.scrollAnchorEnabled && !plain.excludesScrollAnchor)
    }

    @Test func defaultsAndBothWheelAndResizeOptInsAreReversible() {
        #expect(ScrollSpec() == .default)
        #expect(!ScrollSpec.default.stickBottom)
        #expect(ScrollSpec.stickBottom() == ScrollSpec(stickBottom: true))
        let viewport: El<()> = el().scrollX()
        #expect(!viewport.scrollXWheelEnabled && !viewport.scrollResizeProportionEnabled)
        var optedIn = viewport.scrollXWheel().scrollResizeProportion()
        #expect(optedIn.scrollXWheelEnabled && optedIn.scrollResizeProportionEnabled)
        optedIn.setScrollXWheel(false)
        optedIn.setScrollResizeProportion(false)
        #expect(!optedIn.scrollXWheelEnabled && !optedIn.scrollResizeProportionEnabled)
    }
}
