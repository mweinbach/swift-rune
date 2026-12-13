import RuneMotion
import Testing
@testable import Rune

@Suite("Native overlay pointer and cursor ownership")
struct MacOverlayPointerTests {
    private let box = MotionRect(left: 10, top: 10, right: 30, bottom: 30)
    private let hit = Vec2(20, 20)

    @Test func clickThroughAndFollowOnlyUseNoPeriodicWake() {
        let pointer = OverlayPointerState(input: .none)
        #expect(!pointer.isWanted)
        #expect(!pointer.needsMonitors)
        pointer.followPointer = true
        pointer.syncPoll(visible: true, now: 1)
        #expect(pointer.needsMonitors && pointer.isWanted)
        #expect(pointer.pollDeadline(occluded: false) == nil)
        pointer.input = .regions
        pointer.syncPoll(visible: true, now: 2)
        #expect(pointer.needsMonitors && !pointer.needsPoll)
        #expect(pointer.setRegions([box], visible: false, now: 3))
        #expect(!pointer.pollDue(4))
        pointer.syncPoll(visible: true, now: 5)
        #expect(pointer.pollDue(5))
        pointer.rearmPoll(now: 5)
        #expect(pointer.pollDeadline(occluded: false) == 5 + 1.0 / 120.0)
        #expect(pointer.pollDeadline(occluded: true) == nil)
        #expect(!pointer.setRegions([box], visible: true, now: 5))
        #expect(pointer.setRegions([], visible: true, now: 6))
        #expect(!pointer.pollDue(6))
        #expect(pointer.setRegions([box], visible: true, now: 7))
        #expect(pointer.pollDue(7))
        for mode: OverlayInput in [.none, .all] {
            pointer.input = mode
            pointer.syncPoll(visible: true, now: 8)
            #expect(pointer.pollDeadline(occluded: false) == nil)
        }
    }

    @Test func captureOutlivesTheHitAreaAndItsDeadlineSurvivesOcclusion() {
        let pointer = OverlayPointerState(input: .regions, regions: [box])
        pointer.syncPoll(visible: true, now: 0)
        pointer.recordClick(down: true, at: Vec2(0, 0))
        pointer.recordClick(down: true, at: hit)
        #expect(pointer.isCaptured)
        #expect(pointer.setRegions([], visible: true, now: 1))
        pointer.rearmPoll(now: 1)
        #expect(pointer.pollDeadline(occluded: false) == 1 + 1.0 / 120.0)
        let down = pointer.takeEdge(down: true)
        #expect(down.point == hit)
        pointer.observeRelease(buttons: 0, now: 1, at: Vec2(38, 16))
        #expect(pointer.pollDeadline(occluded: true) == 1.1)
        #expect(pointer.pollDeadline(occluded: false) == 1 + 1.0 / 120.0)
        pointer.observeRelease(buttons: 0, now: 1.1, at: Vec2(94, 16))
        #expect(!pointer.isCaptured)
        #expect(pointer.takeRecoveredRelease() == Vec2(38, 16))
        #expect(pointer.takeRecoveredRelease() == nil)
        pointer.rearmPoll(now: 1.1)
        #expect(pointer.pollDeadline(occluded: false) == nil)
    }

    @Test func queuedDownAndUpKeepTheirOwnCoordinatesUntilDispatched() {
        let pointer = OverlayPointerState(input: .regions, regions: [box])
        pointer.recordClick(down: true, at: hit)
        pointer.setRegions([], visible: true, now: 1)
        pointer.recordClick(down: false, at: Vec2(82, 42))
        #expect(pointer.hit(Vec2(82, 42)))
        #expect(pointer.takeEdge(down: true).point == hit)
        #expect(pointer.takeEdge(down: false).point == Vec2(82, 42))
        pointer.released()
        pointer.syncPoll(visible: true, now: 2)
        #expect(!pointer.isCaptured)
        #expect(!pointer.needsPoll)
        #expect(!pointer.pollDue(2))
    }

    @Test func reapplyOnlyWhileInsideAndNeverOverrideInjectedInput() {
        let pointer = OverlayPointerState(input: .regions, regions: [box])
        #expect(pointer.cursorForPointer(.grab, at: hit, inside: true, shown: true, injected: true) == nil)
        #expect(pointer.cursorForPointer(.grab, at: hit, inside: true, shown: true, injected: false) == .grab)
        #expect(pointer.reapplyCursor(at: hit, inside: true) == .grab)
        pointer.setRegions([], visible: true, now: 4)
        #expect(pointer.pollDue(4))
        #expect(pointer.reapplyCursor(at: hit, inside: true) == .default)
        #expect(pointer.reapplyCursor(at: hit, inside: true) == nil)
        pointer.syncPoll(visible: true, now: 5)
        #expect(pointer.pollDeadline(occluded: false) == nil)
        pointer.input = .all
        #expect(pointer.cursorForPointer(.text, at: hit, inside: true, shown: true, injected: false) == .text)
        #expect(pointer.needsMonitors)
        #expect(pointer.cursorForPointer(.text, at: hit, inside: false, shown: true, injected: false) == .default)
        #expect(!pointer.needsMonitors)
        pointer.stopped()
        #expect(pointer.cursor == nil)
    }

    @Test func noOutsideSampleIsRetainedUntilARealEntryOrDisplayChange() {
        let pointer = OverlayPointerState(input: .regions)
        #expect(!pointer.read(buttons: 0, now: 0, at: hit, inside: false))
        #expect(pointer.read(buttons: 0, now: 1, at: hit, inside: true))
        #expect(pointer.takePosition() == hit)
        #expect(!pointer.read(buttons: 0, now: 2, at: hit, inside: true))
        #expect(pointer.sampleDisplay(1))
        #expect(!pointer.sampleDisplay(1))
        #expect(!pointer.sampleDisplay(nil))
        #expect(pointer.sampleDisplay(2))
        pointer.stopped()
        #expect(pointer.displayId == nil && !pointer.inside && pointer.last == nil)
    }
}

#if canImport(AppKit) && os(macOS)
import AppKit

@Suite("Native AppKit cursor resources")
@MainActor
struct AppKitCursorTests {
    @Test func independentTableAndFrameHandlesResolveDistinctNativeCursors() {
        _ = NSApplication.shared
        let cache = MacOSCursorCache.shared
        for shapes: [Cursor] in [[.default, .resizeColumn, .resizeRow],
                                 [.resizeEw, .resizeNs, .resizeNwse, .resizeNesw]] {
            let cursors = shapes.map { cache.cursor(for: $0) }
            for (i, lhs) in cursors.enumerated() {
                for rhs in cursors.dropFirst(i + 1) { #expect(lhs != rhs) }
            }
        }
        #expect(cache.cursor(for: .allScroll) === cache.cursor(for: .move))
        #expect(cache.cursor(for: .hidden) === cache.cursor(for: .hidden))
        #expect(cache.cursor(for: .wait) == cache.cursor(for: .progress))
    }
}
#endif
