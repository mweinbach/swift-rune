#if !os(WASI)
import Foundation
import Testing
@testable import Rune

@Suite("AppKit display targeting and hidden-window coordinates")
struct MacWindowGeometryTests {
    @Test func topRowOfSecondaryDisplayAndCommonSeamsBelongToOneScreen() {
        let upper = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let lower = CGRect(x: -1920, y: -1080, width: 1920, height: 1080)
        #expect(MacWindowGeometry.contains(upper, point: CGPoint(x: -100, y: 1080)))
        #expect(!MacWindowGeometry.contains(upper, point: CGPoint(x: -100, y: 0)))
        #expect(MacWindowGeometry.contains(lower, point: CGPoint(x: -100, y: 0)))
        #expect(!MacWindowGeometry.contains(upper, point: CGPoint(x: 0, y: 500)))
        #expect(MacWindowGeometry.contains(upper, point: CGPoint(x: -1920, y: 500)))
    }

    @Test func hiddenWindowUsesDominantScreenAndRetainsNativeScaleOffscreen() {
        let screens: [(frame: CGRect, scale: CGFloat)] = [
            (CGRect(x: 0, y: 0, width: 1440, height: 900), 2),
            (CGRect(x: -1600, y: 0, width: 1600, height: 900), 1),
        ]
        func scale(_ x: CGFloat) -> CGFloat {
            MacWindowGeometry.displayScale(for: CGRect(x: x, y: 50, width: 400, height: 300),
                                           fallback: 1.5, screens: screens)
        }
        #expect(scale(-201) == 1 && scale(-200) == 2)
        #expect(scale(-199) == 2 && scale(-2000) == 1.5)
        #expect(scale(1440) == 1.5)
    }

    @Test func physicalCoordinatesRoundSymmetricallyAndSaturate() {
        #expect(MacWindowGeometry.physical(-5, scale: 1.5) == -8)
        #expect(MacWindowGeometry.physical(5, scale: 1.5) == 8)
        #expect(MacWindowGeometry.physical(.greatestFiniteMagnitude, scale: 2) == .max)
        #expect(MacWindowGeometry.physical(-.greatestFiniteMagnitude, scale: 2) == .min)
        #expect(MacWindowGeometry.physical(.nan, scale: 2) == 0)
    }
}
#endif
