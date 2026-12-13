import XCTest
@testable import Rune

/// Paint side of upstream 0fe180b4b: `El::growth_card` clamp (`paint/build.rs`), which rows hand
/// down `growth_bottom` (`paint/inh.rs`), and the `soft_edges::inherit_fade` take-over rule.
final class Sync3355GraphicsGrowthCardPaintTests: XCTestCase {
    func testCardBottomClampsToGrowthRowBottomLessInset() {
        // Row presented to 300 px; a card 100...420 px with a 6 pt inset at 2x stops at 288.
        XCTAssertEqual(GrowthCardPaint.clampedBottom(top: 100, bottom: 420, growthBottom: 300, insetBottom: 6, minH: 0, scale: 2), 288)
        // Already inside the row (within half a pixel): untouched.
        XCTAssertNil(GrowthCardPaint.clampedBottom(top: 100, bottom: 288.4, growthBottom: 300, insetBottom: 6, minH: 0, scale: 2))
        XCTAssertNil(GrowthCardPaint.clampedBottom(top: 100, bottom: 250, growthBottom: 300, insetBottom: 0, minH: 0, scale: 2))
    }

    func testCardKeepsItsMinimumHeight() {
        // A card that just opened keeps at least `minH`: 40 pt at 2x = 80 px below its top.
        XCTAssertEqual(GrowthCardPaint.clampedBottom(top: 280, bottom: 500, growthBottom: 300, insetBottom: 0, minH: 40, scale: 2), 360)
        // A card the row hasn't reached yet collapses onto its own top (its minimum, here 0).
        XCTAssertEqual(GrowthCardPaint.clampedBottom(top: 400, bottom: 500, growthBottom: 300, insetBottom: 0, minH: 0, scale: 2), 400)
    }

    func testOnlyClippingLiveRowsSetGrowthBottom() {
        XCTAssertTrue(GrowthCardPaint.rowSetsGrowthBottom(clip: true, overflow: false, streaming: true, paced: true))
        XCTAssertTrue(GrowthCardPaint.rowSetsGrowthBottom(clip: true, overflow: false, streaming: false, paced: true), "a row still landing on its pace")
        XCTAssertFalse(GrowthCardPaint.rowSetsGrowthBottom(clip: true, overflow: false, streaming: false, paced: false), "a settled row")
        XCTAssertFalse(GrowthCardPaint.rowSetsGrowthBottom(clip: false, overflow: false, streaming: true, paced: true), "an unclipped edge")
        XCTAssertFalse(GrowthCardPaint.rowSetsGrowthBottom(clip: true, overflow: true, streaming: true, paced: true), "an overflowing stream")
    }

    func testInheritFadeTakesOverWhenInsetReachesTheOuterOpaqueEnd() {
        XCTAssertFalse(GrowthCardPaint.ownFadeTakesOver(own: 4, inherited: 10, outerDistance: 2, innerDistance: 0))
        XCTAssertFalse(GrowthCardPaint.ownFadeTakesOver(own: 4, inherited: 10, outerDistance: 5.99, innerDistance: 0))
        XCTAssertTrue(GrowthCardPaint.ownFadeTakesOver(own: 4, inherited: 10, outerDistance: 6, innerDistance: 0))
        XCTAssertTrue(GrowthCardPaint.ownFadeTakesOver(own: 4, inherited: 10, outerDistance: 10, innerDistance: 4))
        XCTAssertTrue(GrowthCardPaint.ownFadeTakesOver(own: 12, inherited: 10, outerDistance: 0, innerDistance: 0))
        XCTAssertFalse(GrowthCardPaint.ownFadeTakesOver(own: 4, inherited: 10, outerDistance: 0, innerDistance: 0))
        XCTAssertFalse(GrowthCardPaint.ownFadeTakesOver(own: 0, inherited: 10, outerDistance: 20, innerDistance: 0))
    }

    func testPaintReadsGrowthCardStorage() {
        var card: El<Int> = el()
        XCTAssertNil(card.paintGrowthCard)
        card.runtimeExtras[GrowthCardPaint.storageKey] = [Float(6), Float(40)]
        XCTAssertEqual(card.paintGrowthCard?.insetBottom, 6)
        XCTAssertEqual(card.paintGrowthCard?.minH, 40)
        card.runtimeExtras[GrowthCardPaint.storageKey] = [Float(6)]
        XCTAssertNil(card.paintGrowthCard, "malformed storage is ignored")
    }
}
