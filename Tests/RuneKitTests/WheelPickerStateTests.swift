#if !RuneKitCoreOnly || RuneKitWheelPicker
import Rune
@testable import RuneKit
import Testing

@Suite("Wheel selection, projection and spring motion")
struct WheelPickerStateTests {
    @Test func snapRespectsEdgesDisabledRowsAndLowerIndexTies() {
        #expect(snapNearestIndex(0, len: 0, looping: false) == nil)
        #expect(snapNearestIndex(1.2, len: 4, looping: false) { _ in true } == nil)
        for (offset, expected) in [(-3.5, 0), (0.49, 0), (0.51, 1), (99, 4), (2.5, 2), (.nan, 0)] {
            #expect(snapNearestIndex(offset, len: 5, looping: false) == expected)
        }
        #expect(snapNearestIndex(2, len: 5, looping: false) { $0 == 2 } == 1)
        #expect(snapNearestIndex(2.1, len: 5, looping: false) { $0 == 2 } == 3)
        #expect(snapNearestIndex(0, len: 4, looping: false) { $0 < 3 } == 3)
    }

    @Test func shortestArcAndLoopingSnap() {
        #expect(wrapOffset(-0.25, len: 12) == 11.75)
        #expect(wrapOffset(12.5, len: 12) == 0.5)
        #expect(wrapOffset(.infinity, len: 12) == 0)
        #expect(circularDelta(from: 11, to: 0, len: 12) == 1)
        #expect(circularDelta(from: 0, to: 11, len: 12) == -1)
        #expect(circularDelta(from: 5, to: 5, len: 12) == 0)
        #expect(circularDelta(from: 6, to: 0, len: 12) == 6)
        #expect(snapNearestIndex(-0.2, len: 12, looping: true) == 0)
        #expect(snapNearestIndex(-0.7, len: 12, looping: true) == 11)
        #expect(snapNearestIndex(11.8, len: 12, looping: true) == 0)
        #expect(snapNearestIndex(11.8, len: 12, looping: true) { $0 == 0 } == 11)
    }

    @Test func directionalSteppingSkipsDisabledRows() {
        func disabled(_ i: Int) -> Bool { i == 2 || i == 4 }
        func step(_ current: Int?, _ delta: Int, loop: Bool = false) -> Int? {
            stepEnabledIndex(current, delta: delta, len: 5, looping: loop, isDisabled: disabled)
        }
        #expect(step(0, -1) == 0)
        #expect(step(1, 1) == 3)
        #expect(step(3, 1) == 3)
        #expect(step(3, -1) == 1)
        #expect(step(2, 0) == 1)
        #expect(edgeEnabledIndex(last: false, len: 5) { $0 == 0 } == 1)
        #expect(edgeEnabledIndex(last: true, len: 5, isDisabled: disabled) == 3)
        #expect(step(0, -1, loop: true) == 3)
        #expect(step(3, 1, loop: true) == 0)
        #expect(step(1, 1, loop: true) == 3)
        #expect(step(nil, -1, loop: true) == 3)
        #expect(step(0, Int.min, loop: true) == step(0, Int.min % 5, loop: true))
        #expect(step(3, Int.max, loop: true) == step(3, Int.max % 5, loop: true))
        #expect(stepEnabledIndex(0, delta: -1, len: 5, looping: true) { _ in true } == nil)
    }

    @Test func dragResistanceCancellationAndAnimatedLanding() throws {
        var state = WheelPickerState.at(0)
        state.beginDrag(currentOffset: 0, currentSelected: 0)
        #expect(state.isDragging)
        let first = state.updateDrag(dyPx: 88, itemHeight: 44, len: 5, looping: false)
        #expect(first.nearest == 0)
        #expect(state.offset < 0 && state.offset > -1)
        let crossed = state.updateDrag(dyPx: -88, itemHeight: 44, len: 5, looping: false)
        #expect(crossed.nearest == 2 && crossed.crossed)
        state.cancelDrag()
        #expect(state.phase == .idle)
        #expect(state.selectedIndex == 0)
        #expect(state.offset == 0)
        #expect(projectLandingOffset(1, velocityRowsPerSec: 11) == 3)
        #expect(projectLandingOffset(1, velocityRowsPerSec: -1000) == -39)
        #expect(projectLandingOffset(1, velocityRowsPerSec: .nan) == 1)
        state.beginDrag(currentOffset: 1, currentSelected: 1)
        state.updateDrag(dyPx: -44, itemHeight: 44, len: 10, looping: false)
        let landing = state.finishDrag(
            velocityYPx: -660, itemHeight: 44, len: 10, looping: false, animatePoll: true, now: 0
        )
        let target = try #require(landing.landing)
        #expect(target > 2)
        #expect(state.isSettling)
        var tx = Tx()
        var settled: Int?
        for i in 1...180 {
            settled = state.poll(Double(i) / 60, &tx)
            if settled != nil { break }
        }
        #expect(settled == target)
        #expect(tx.hapticRequests.contains(.selection))
        #expect(state.phase == .idle)
        #expect(state.offset == Double(target))
        #expect(state.velocity == 0)
    }

    @Test func pixelOffsetAndProgrammaticScrollTakeShortestArc() {
        let options = (0..<12).map { WheelOption($0, String($0)) }
        var state = WheelPickerState()
        state.setOffsetPx(66, itemHeight: 44)
        #expect(state.offset == 1.5)
        #expect(state.offsetPx(44) == 66)
        state.snapToIndex(11)
        #expect(state.scrollToValue(options, value: 0, looping: true, animated: true) == 0)
        #expect(state.isSettling)
        let first = state.stepMotion(1 / 60)
        #expect(first.moving)
        #expect(state.offset > 11)
        var settled: Int?
        for i in 2...180 {
            settled = state.stepMotion(Double(i) / 60).settled
            if settled != nil { break }
        }
        #expect(settled == 0)
        #expect(state.offset == 0)
        state.setOffset(.nan)
        state.setOffsetPx(66, itemHeight: .infinity)
        #expect(state.offset == 0)
    }

    @Test func tiltAndContrastLiftEdges() {
        func look(_ distance: Float, tilt: Bool = false, hc: Bool = false, forced: Bool = false) -> (RowLook, Float) {
            computeRowLook(distance: distance, halfVisible: 2, selected: distance == 0, disabled: false,
                           minOpacity: 0.5, minScale: 0.85, tilt: tilt, highContrast: hc, forcedColors: forced)
        }
        let (center, y) = look(0)
        #expect(center.opacity == 1)
        #expect(center.scale == 1)
        #expect(center.verticalScale == 1)
        #expect(y == 0)
        #expect(abs(look(2).0.opacity - 0.5) < 1e-5)
        #expect(abs(look(2).0.scale - 0.85) < 1e-5)
        #expect(look(2, hc: true).0.opacity >= 0.85)
        #expect(look(2, forced: true).0.opacity == 1)
        #expect(look(2, tilt: true).0.verticalScale < 1)
        #expect(look(2, tilt: true).1 == -look(-2, tilt: true).1)
    }

    @Test func typeaheadFiltersWhitespaceAndFallsBackToFreshFragment() {
        var state = WheelPickerState.at(0)
        let labels = ["Apricot", "Apple", "Avocado", "Berry", "ΜΈΣΟΣ", "東京"]
        let disabled = [false, true]
        func search(_ fragment: String, _ now: Double) -> Int? {
            state.applyTypeahead(fragment, now: now, labels: labels, disabled: disabled)
        }
        #expect(search(" A ", 0) == 2)
        #expect(search("p", 0.1) == 0)
        #expect(search("b", 0.2) == 3)
        #expect(search("ΜΈΣΟΣ", 1.3) == 4)
        #expect(search("東", 3) == 5)
        #expect(search(" ", 4) == nil)
        #expect(search("", 4) == nil)
    }
}
#endif
