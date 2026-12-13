import Testing
@testable import Rune

@Suite("Anchored popup placement")
struct PopupPlacementTests {
    let area = MotionRect.fromXYWH(0, 0, 300, 200)

    @Test func flipsPreserveGapAndOffset() {
        let anchor = MotionRect.fromXYWH(240, 172, 40, 20)
        var placement = PopupPlacement.below(anchor, size: Vec2(100, 60), gap: 5)
        placement.offset = Vec2(2, -1)
        let resolved = placement.resolveInBounds(area, scaleFactor: 1.5)
        #expect(resolved.rect == MotionRect.fromXYWH(182, 106, 100, 60))
        #expect(resolved.adjustments == [.flipX, .flipY])
        #expect(resolved.physicalSize == SIMD2<UInt32>(150, 90))
        #expect(!resolved.constrained)
    }

    @Test func nestedSubmenuUsesParentLocalCoordinates() {
        let placement = PopupPlacement.rightOf(.fromXYWH(4, 35, 160, 24), size: Vec2(90, 60), gap: 6)
        let resolved = placement.resolveInBounds(.fromXYWH(-220, -10, 400, 200))
        #expect(resolved.rect == MotionRect.fromXYWH(-92, 35, 90, 60))
        #expect(resolved.adjustments == [.flipX])
    }

    @Test func slideBeforeOptionalResizeAndRejectInvalidInputs() {
        var placement = PopupPlacement.atPoint(Vec2(125, 112), size: Vec2(310, 170))
        let overflow = placement.resolveInBounds(area, scaleFactor: .nan)
        #expect(overflow.scaleFactor == 1)
        #expect(overflow.constrained)
        #expect(overflow.rect == MotionRect.fromXYWH(0, 30, 310, 170))
        placement.constraints = .all
        let fit = placement.resolveInBounds(area)
        #expect(fit.rect == MotionRect.fromXYWH(0, 30, 300, 170))
        #expect(fit.adjustments == [.slideX, .slideY, .resizeX])
        #expect(!fit.constrained)
        placement.size.y = .infinity
        #expect(!placement.isValid)
    }

    @Test func monitorChoiceUsesIntersectionThenDistance() {
        let left = MotionRect.fromXYWH(-300, 0, 300, 200)
        let screens = [PopupScreen(frame: area, visible: area, scale: 1),
                       PopupScreen(frame: left, visible: left, scale: 2)]
        #expect(PopupScreen.best(for: .fromXYWH(-20, 30, 30, 5), screens: screens)?.scale == 2)
        #expect(PopupScreen.best(for: .zero, screens: screens)?.scale == 1)
        #expect(PopupScreen.best(for: .fromXYWH(-490, 20, 0, 0), screens: screens)?.scale == 2)
    }

    #if !os(macOS)
    @Test @MainActor func detachedParentReportsFallback() {
        let host = PopupHost(parent: WindowHandle(key: "parent"))
        let content = AppSpec(title: "popup", size: Vec2(80, 40), state: ()) { _, _ in el() }
        #if os(Windows) || os(Linux)
        let expected = PopupFallbackReason.parentWindowUnavailable
        #else
        let expected = PopupFallbackReason.unsupportedPlatform
        #endif
        #expect(!host.isNativeSupported)
        #expect(throws: expected) {
            try host.open(PopupSpec(.below(area, size: content.size)), content: content)
        }
        #expect(throws: PopupFallbackReason.invalidPlacement) {
            try host.open(PopupSpec(.below(area, size: .zero)), content: content)
        }
    }
    #endif
}
