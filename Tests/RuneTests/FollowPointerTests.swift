// crates/rune/src/overlay/follow_pointer_tests.rs (#6548)
import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("Continuous overlay pointer placement")
struct FollowPointerTests {
    private final class Wakes: @unchecked Sendable {
        private let lock = NSLock()
        private var total = 0
        func increment() { lock.withLock { total += 1 } }
        var count: Int { lock.withLock { total } }
    }

    @Test func aBurstOfFiveHundredMovementsCoalescesToOneWake() {
        var options = OverlayOptions(placement: .atPointer(offset: .zero))
        #expect(FollowMode(options) == .none)
        options.followPointer = true
        #expect(FollowMode(options) == .displayChange)
        options.placement = .followPointer(offset: Vec2(8, 8))
        #expect(FollowMode(options) == .continuous)
        options.followPointer = false
        #expect(FollowMode(options) == .continuous)
        let wakes = Wakes()
        let observer = PointerObserver { wakes.increment() }
        observer.configure(canvas: PointerIntRect(0, 0, 0, 0), displays: [], follow: .continuous)
        for i in Int32(1)...500 { observer.observe((100 + i, 200 + i)) }
        #expect(wakes.count == 1)
        let latest = observer.take()
        #expect(latest?.0 == 600 && latest?.1 == 700)
        observer.observe((600, 700))
        #expect(wakes.count == 1 && observer.take() == nil)
        observer.observe((605, 705))
        #expect(wakes.count == 2)
        let next = observer.take()
        #expect(next?.0 == 605 && next?.1 == 705)
    }

    @Test func projectedCoordinatesStayInsideTheSelectedDisplayAndItsTaskbar() {
        let display: ((Int32, Int32), (UInt32, UInt32)) = ((-1600, 0), (1600, 900))
        let work: ((Int32, Int32), (UInt32, UInt32)) = ((-1540, 0), (1540, 840))
        let placement = OverlayGeometry.Placement(size: Vec2(100, 40))
        let pointer: (Int32, Int32) = (140, 880)
        let frame = OverlayGeometry.physicalFrame(display: display, workArea: work, scale: 1.5,
            at: placement, placement: .followPointer(offset: Vec2(10, 12)), pointer: pointer)
        #expect(frame.x == -150 && frame.y == 780)
        #expect(frame.width == 150 && frame.height == 60)
        let once = OverlayGeometry.physicalFrame(display: display, workArea: work, scale: 1.5,
            at: placement, placement: .atPointer(offset: Vec2(10, 12)), pointer: pointer)
        #expect(once.x == -845 && once.y == 390)
        let appKit = OverlayGeometry.followAppKitOrigin(screenOrigin: (-1400, -120),
            screenSize: (1400, 820), size: (120.5, 36.25), offset: Vec2(10, 8), pointer: (20, 600))
        #expect(appKit.x == -120.5 && appKit.y == 555.75)
        let below = OverlayGeometry.followAppKitOrigin(screenOrigin: (-1400, -120),
            screenSize: (1400, 820), size: (120.5, 36.25), offset: .zero, pointer: (-1600, -500))
        #expect(below.x == -1400 && below.y == -120)
    }

    private func desktop() -> VirtualDesktop {
        VirtualDesktop(displays: [
            VirtualDisplay(id: 1, frame: [0, 0, 1000, 600], scale: 1, primary: true),
            VirtualDisplay(id: 2, frame: [1000, 0, 1000, 600], scale: 1),
        ], pointer: (200, 150))
    }

    private func badge(display: DisplayTarget = .primary, migrate: Bool = false,
                       fit: Bool = false, input: OverlayInput = .none) -> HeadlessOverlay<Bool> {
        let handle = OverlayHandle<Bool>(pending: ())
        var options = OverlayOptions(placement: .followPointer(offset: Vec2(10, 12)))
        options.display = display
        options.followPointer = migrate
        options.input = input
        options.contentSizing = fit ? .fit : .fixed
        let spec = OverlaySpec(name: "badge", size: Vec2(100, 40), makeState: { false }) { wide, _ in
            el().key("badge-content").size(wide ? 240 : 120, 40)
        }
        handle.connect(spec.configured(options), to: .headlessPool)
        let host = HeadlessOverlay(handle)
        host.prepare(selected: true, area: nil, wake: Waker {})
        return host
    }

    @Test func aStaticClickThroughBadgeMovesWithoutHoverOrCommit() throws {
        var desk = desktop()
        let host = badge()
        host.resolve(desk, at: 0, scale: 1)
        _ = host.runtime.renderFrame(at: 0)
        let commits = host.runtime.commitCount
        for i in 1...50 {
            desk.pointer = (200 + Double(i), 150 + Double(i))
            _ = host.drain(desk, at: Double(i) * 0.01, scale: 1)
            let expected: [Float] = [210 + Float(i), 162 + Float(i), 100, 40]
            #expect(host.frame == expected)
            #expect(!host.hitLocal(Vec2(1, 1)))
        }
        #expect(host.runtime.commitCount == commits)
        #expect(host.runtime.pointer() == nil)
        let other = badge(input: .all)
        other.resolve(desk, at: 0, scale: 1)
        _ = other.runtime.renderFrame(at: 0)
        #expect(other.hitLocal(Vec2(2, 2)))
        _ = other.runtime.overlayObserveWindowPointer(at: Vec2(2, 2), mods: .none, at: 1)
        #expect(other.runtime.pointer() == Vec2(2, 2))
    }

    @Test func liveFittingProjectsAdjacentOutputsAndCentersOnlyWithoutASample() {
        var desk = desktop()
        let host = badge(fit: true)
        host.resolve(desk, at: 0, scale: 1)
        #expect(host.frame == [210, 162, 120, 40])
        desk.pointer = (400, 300)
        _ = host.drain(desk, at: 0.016, scale: 1)
        #expect(host.frame == [410, 312, 120, 40])
        desk.pointer = (1500, 250)
        _ = host.drain(desk, at: 0.032, scale: 1)
        #expect(host.frame == [880, 262, 120, 40])
        host.handle.update { $0 = true }
        _ = host.drain(desk, at: 0.048, scale: 1)
        #expect(host.frame == [760, 262, 240, 40])
        desk.pointer = nil
        _ = host.drain(desk, at: 0.064, scale: 1)
        #expect(host.frame == [380, 280, 240, 40])
    }

    @Test func pinnedAndMigratingModesRespectManualPlacement() {
        var desk = desktop()
        let pinned = badge(display: .underPointer)
        let migrating = badge(display: .underPointer, migrate: true)
        for host in [pinned, migrating] { host.resolve(desk, at: 0, scale: 1) }
        desk.pointer = (1500, 210)
        for host in [pinned, migrating] { _ = host.drain(desk, at: 0.02, scale: 1) }
        #expect(pinned.frame == [900, 222, 100, 40])
        #expect(migrating.frame == [1510, 222, 100, 40])
        pinned.handle.refollowPointer()
        _ = pinned.drain(desk, at: 0.03, scale: 1)
        #expect(pinned.frame == [1510, 222, 100, 40])
        migrating.handle.updateOverlayPosition(.dragStarted)
        migrating.handle.updateOverlayPosition(.dragMoved)
        migrating.handle.updateOverlayPosition(.leftReleased)
        desk.pointer = (100, 100)
        _ = pinned.drain(desk, at: 0.04, scale: 1)
        #expect(pinned.frame == [1000, 112, 100, 40])
        _ = migrating.drain(desk, at: 0.04, scale: 1)
        #expect(migrating.frame == [1510, 222, 100, 40])
        migrating.handle.refollowPointer()
        _ = migrating.drain(desk, at: 0.06, scale: 1)
        #expect(migrating.frame == [110, 112, 100, 40])
        migrating.handle.updateOverlayPosition(.dragStarted)
        migrating.handle.updateOverlayPosition(.dragMoved)
        migrating.handle.setPlacement(.followPointer(offset: Vec2(4, 4)))
        _ = migrating.drain(desk, at: 0.08, scale: 1)
        #expect(migrating.frame == [104, 104, 100, 40])
    }
}
