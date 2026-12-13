// SPDX-License-Identifier: MIT
import Testing
@testable import Rune

@Suite("Overlay geometry ownership") @MainActor struct OverlayPositionTests {
    @Test func draggingPinsOnlyAfterTheFirstMovement() {
        var owner = OverlayPositionOwner.managed
        owner.step(.windowMoved)
        #expect(owner == .managed)
        owner.step(.dragStarted)
        #expect(owner == .dragging)
        owner.step(.leftReleased)
        #expect(owner == .managed)
        owner.step(.dragStarted)
        owner.step(.windowMoved)
        owner.step(.leftReleased)
        #expect(owner == .user)
        owner.step(.placementRequested)
        #expect(owner == .managed)
        owner.step(.dragMoved)
        #expect(owner == .user)
        owner.step(.windowReleased)
        #expect(owner == .managed)
    }

    @Test func refollowConfirmsTheSameDifferentMonitorTwice() {
        var follow = OverlayRefollow()
        func sample(_ target: Int?, _ enabled: Bool = true) -> Int? {
            follow.sample(current: 0, pointer: target, underPointer: enabled)
        }
        #expect(sample(1) == nil)
        #expect(sample(2) == nil)
        #expect(sample(2) == 2)
        #expect(sample(2) == nil)
        #expect(sample(0) == nil)
        #expect(sample(2) == nil)
        #expect(sample(nil) == nil)
        #expect(sample(2) == nil)
        #expect(sample(2, false) == nil)
        #expect(sample(2) == nil)
        #expect(sample(2) == 2)
    }

    #if os(Linux) || os(Windows)
    @Test func subframePollsPaceWithoutDelayingMotion() throws {
        var pace = OverlayPollPace()
        var sampled = 0
        func sample(_ previous: VSyncGrid?, _ anchor: Double) -> VSyncGrid? {
            sampled += 1
            return VSyncGrid(timebase: 1, interval: 0.01)
        }
        let next = pace.next(now: 1, due: 1, other: nil, active: true, sample: sample)
        let at = try #require(next)
        #expect(abs(at - 1.01) < 1e-8)
        #expect(pace.next(now: 1, due: 1, other: 1.004, active: true, sample: sample) == 1.004)
        #expect(sampled == 1)
        pace.reset()
        #expect(pace.next(now: 2, due: nil, other: 2.03, active: true, sample: sample) == 2.03)
        #expect(sampled == 1)
    }
    #endif

    @Test func resizePreservesDraggedOriginAndNewPlacementTakesOver() {
        let spec = OverlaySpec<Int>(name: "move", size: Vec2(80, 25), makeState: { 0 }) { _, _ in el() }
        let handle = OverlayHandle(configured: ConfiguredOverlay(spec: spec), inCanvas: true)
        handle.update { _, tx in tx.dragWindow() }
        #expect(!handle.takeOverlayDragRequest(canMove: false))
        #expect(handle.overlayPositionManaged)
        handle.update { _, tx in tx.dragWindow() }
        #expect(handle.takeOverlayDragRequest(canMove: true))
        handle.updateOverlayPosition(.windowMoved)
        handle.updateOverlayPosition(.leftReleased)
        handle.resize(Vec2(60, 30))
        handle.setFollowPointer(false)
        #expect(!handle.overlayPositionManaged)
        handle.setFollowPointer(true)
        #expect(handle.overlayPositionManaged)
        handle.updateOverlayPosition(.dragMoved)
        handle.setPlacement(nil)
        #expect(handle.overlayPositionManaged)
    }

    #if os(Linux) || os(Windows)
    @Test func hostAvailabilityOnlyPublishesTransitions() {
        let spec = OverlaySpec<[OverlayAvailability]>(name: "availability", size: Vec2(30, 20), makeState: { [] }) {
            _, _ in el()
        }
        let configured = spec.onAvailability { events, availability, _ in events.append(availability) }
        let handle = OverlayHandle(configured: configured, inCanvas: false)
        handle.desktopCreated(windowNumber: 4, capabilities: OverlayCapabilities(), description: "ready")
        handle.desktopCreated(windowNumber: 4, capabilities: OverlayCapabilities(), description: "ready")
        handle.desktopFailure("closed")
        handle.desktopFailure("closed")
        handle.desktopCreated(windowNumber: 5, capabilities: OverlayCapabilities(), description: "reopened")
        #expect(handle.runtime.state == [.available, .unavailable, .available])
        handle.close()
        #expect(handle.runtime.state == [.available, .unavailable, .available, .unavailable])
    }
    #endif
}
