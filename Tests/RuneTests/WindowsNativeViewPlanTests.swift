import Testing
@testable import Rune
import RuneMotion

@Suite("Win32 native child placement")
struct WindowsNativeViewPlanTests {
    @Test func roundsOpposingEdgesAndPreservesClippedChildSize() throws {
        let slot = NativeView()
        var draw = NativeViewDraw(id: NodeId(1), view: slot, rect: [10.4, 20.6, 99.6, 50.4])
        var state = try #require(WindowsNativeViewState(draw))
        #expect(state.clip == NativePhysicalRect(10, 21, 100, 50))
        #expect(state.inner == NativePhysicalRect(0, 0, 100, 50))
        draw.rect = [10, -25, 200, 120]
        draw.clip = [10, 0, 200, 95]
        state = try #require(WindowsNativeViewState(draw))
        #expect(state.clip == NativePhysicalRect(10, 0, 200, 95))
        #expect(state.inner == NativePhysicalRect(0, -25, 200, 120))
        draw.rect = [5, 10, 100, 80]
        draw.clip = [20, 20, 85, 50]
        state = try #require(WindowsNativeViewState(draw))
        #expect(state.clip == NativePhysicalRect(20, 20, 85, 50))
        #expect(state.inner == NativePhysicalRect(-15, -10, 100, 80))
    }

    @Test func constrainsInvalidCoordinatesAndRoundRegions() {
        #expect(NativePhysicalRect([.nan, .infinity, -10, -.infinity]).isEmpty)
        #expect(NativePhysicalRect([1e12, -1e12, 1e12, 500]) == NativePhysicalRect(1_000_000, -1_000_000, 0, 500))
        for radius: Float in [0, -8, .nan, .infinity, 0.1] {
            #expect(NativePhysicalRect(1, 2, 100, 60).region(radius: radius) == nil)
        }
        #expect(NativePhysicalRect(0, 0, 0, 60).region(radius: 12) == nil)
        #expect(NativePhysicalRect(0, 0, 100, -1).region(radius: 12) == nil)
        #expect(NativePhysicalRect(0, 0, 320, 200).region(radius: 12) ==
                NativeRoundRegion(right: 321, bottom: 201, ellipse: 24))
        #expect(NativePhysicalRect(0, 0, 41, 200).region(radius: 50) ==
                NativeRoundRegion(right: 42, bottom: 201, ellipse: 41))
        #expect(NativePhysicalRect(0, 0, .max, 100).region(radius: 20) ==
                NativeRoundRegion(right: .max, bottom: 101, ellipse: 40))
        #expect(NativePhysicalRect(0, 0, .max, .max).region(radius: .greatestFiniteMagnitude)?.ellipse == .max)
    }

    @Test func changesAndDuplicateWithdrawal() throws {
        let slot = NativeView(), second = NativeView()
        var a = NativeViewDraw(id: NodeId(1), view: slot, rect: [0, 0, 100, 80])
        let b = NativeViewDraw(id: NodeId(2), view: second, rect: [100, 0, 100, 80])
        let placed = try #require(WindowsNativeViewState(a))
        #expect(placed.changes(since: nil).show)
        #expect(placed.changes(since: nil).region)
        a.rect.y = 0.2
        #expect(WindowsNativeViewPlan(previous: [placed], draws: [a]).matches([placed]))
        a.radius = 12
        a.inert = true
        let inactive = try #require(WindowsNativeViewState(a))
        let changes = inactive.changes(since: placed)
        #expect(changes.wentInert && changes.hit && changes.region)
        #expect(!changes.show && !changes.inner && !changes.clip)
        var withdrawn = a
        withdrawn.clip = [0, 0, 0, 0]
        let next = WindowsNativeViewPlan(previous: [inactive], draws: [a, b, withdrawn])
        #expect(next.placements.map { $0.state.viewId } == [second.id])
        #expect(next.hidden == [slot.id])
        let reordered = WindowsNativeViewPlan(previous: [inactive], draws: [a, b, a])
        #expect(reordered.placements.map { $0.index } == [1, 2])
        #expect(reordered.hidden.isEmpty)
    }

    @Test func ignoresUnrelatedHWNDsWithoutSkippingReversals() {
        let painter: [UInt] = [1, 2, 3]
        #expect(!WindowsNativeViewPlan.needsReorder(topToBottom: [3, 2, 1], bottomToTop: painter))
        #expect(!WindowsNativeViewPlan.needsReorder(topToBottom: [8, 3, 9, 2, 1, 5], bottomToTop: painter))
        #expect(WindowsNativeViewPlan.needsReorder(topToBottom: [3, 1, 2], bottomToTop: painter))
        #expect(WindowsNativeViewPlan.needsReorder(topToBottom: [3, 2], bottomToTop: painter))
    }
}
