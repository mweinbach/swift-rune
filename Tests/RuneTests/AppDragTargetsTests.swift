import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("Desktop payload target routing")
struct AppDragTargetsTests {
    private func candidate(
        _ slot: Int, visible: Bool = true, floating: Bool = false, contains: Bool = true
    ) -> AppDragTargetCandidate {
        AppDragTargetCandidate(slot: slot, nativeId: UInt64(slot + 100), visible: visible,
                               alwaysOnTop: floating, containsPoint: contains)
    }

    @Test func nativeWindowOrderBeatsFocusAndDistinguishesChrome() {
        var order = AppDragFocusOrder()
        order.promote(1)
        let hosts = [candidate(1, floating: true), candidate(2), candidate(3, contains: false),
                     candidate(4, visible: false)]
        #expect(AppDragTarget.resolve(hosts, top: .window(102), focus: order) == .window(2))
        #expect(AppDragTarget.resolve(hosts, top: .window(103), focus: order) == .ownChrome)
        for top in [AppDragTopWindow.window(104), .window(105), .desktop] {
            #expect(AppDragTarget.resolve(hosts, top: top, focus: order) == .outside)
        }
    }

    @Test func fallbackUsesMostRecentEligibleFocusThenReverseSlotOrderInEachBand() {
        var order = AppDragFocusOrder()
        let hosts = [candidate(0), candidate(1), candidate(2, floating: true), candidate(3, floating: true),
                     candidate(4, visible: false, floating: true), candidate(5, floating: true, contains: false)]
        #expect(AppDragTarget.resolve(hosts, top: .unsupported, focus: order) == .window(3))
        for slot in [1, 2, 0, 2, 0, 4, 5] { order.promote(slot) }
        #expect(order.slots == [5, 4, 0, 2, 1])
        #expect(AppDragTarget.resolve(hosts, top: .unsupported, focus: order) == .window(2))
        order.retain { $0 != 2 }
        #expect(order.slots == [5, 4, 0, 1])
        #expect(AppDragTarget.resolve(hosts, top: .unsupported, focus: order) == .window(3))
        #expect(AppDragTarget.resolve(Array(hosts.prefix(2)), top: .unsupported, focus: order) == .window(0))
        #expect(AppDragTarget.resolve(Array(hosts.suffix(2)), top: .unsupported, focus: order) == .outside)
    }

    @Test func onlyShownInteractiveWindowsCanReceiveDrops() {
        for flags in 0..<16 {
            let eligible = AppDragTargetCandidate.isVisible(
                shown: flags & 1 == 1, minimized: flags & 2 == 2, clickThrough: flags & 4 == 4,
                concealed: flags & 8 == 8
            )
            #expect(eligible == (flags == 1))
        }
    }

    private final class Wakes: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func wake() { lock.lock(); count += 1; lock.unlock() }
        var ticks: Int { lock.lock(); defer { lock.unlock() }; return count }
    }

    private struct Row {
        var hover: [String] = []
        var ends: [PayloadDragOutcome] = []
        var drops: [Int] = []
        var wake = Wakes()
        var accepts = true
        var export = false
    }

    private func sheet(_ state: Row = Row(), x: Int32 = 0) -> Runtime<Row> {
        let runtime = Runtime(state: state, viewport: Vec2(240, 160), pixelScale: 1) { value, cx in
            _ = cx.isAppDragging()
            let handle: El<Row> = el().key("handle").size(60, 30).bg(.white).dragPayload(42)
                .dragOut { row in row.export ? DragItem().text("export") : nil }
                .onPayloadDragEnd { row, result, _ in row.ends.append(result) }
            let folder: El<Row> = el().key("folder").absolute(x: 80, y: 0).size(160, 160)
                .acceptsPayload { row, _ in row.accepts }
                .onPayloadHover { row, event, _ in
                    if event.entered() { row.hover.append("enter") }
                    if event.left() { row.hover.append("leave") }
                }
                .onPayloadDropAs(Int.self) { row, item, _, _ in row.drops.append(item) }
            return el().sizeFull().children([handle, folder])
        }
        runtime.setWindowPixels((x, -20))
        runtime.setOsDrag(true)
        runtime.waker.setCallback { [wake = state.wake] in
            // This lookup re-enters the session store. It must never run
            // under the lock held by publish, take or remote completion.
            _ = AppDragSessionStore.current.isGloballyActive
            wake.wake()
        }
        _ = runtime.frame(at: 0)
        return runtime
    }

    private func lift(_ source: Runtime<Row>) {
        source.pointerDown(at: Vec2(10, 10), at: 0.01)
        source.pointerMove(to: Vec2(110, 50), at: 0.02)
        _ = source.frame(at: 0.03)
        #expect(source.ownsActiveAppDrag)
        #expect(source.appDragHovered() == "folder")
    }

    @MainActor
    private func route(
        _ source: Runtime<Row>, peers: [Runtime<Row>], top: AppDragTopWindow,
        at now: Double, release: Bool = false, point: Vec2 = Vec2(110, 50),
        projectedScreen: (Int32, Int32)? = nil
    ) -> CrossWindowAppDragRouting.Outcome {
        let src = AppDragDestination(slot: 0, runtime: source, nativeId: 100, visible: true,
                                     alwaysOnTop: false, now: now)
        let targets = peers.enumerated().map { index, peer in
            AppDragDestination(slot: index + 1, runtime: peer, nativeId: UInt64(index + 101), visible: true,
                               alwaysOnTop: false, now: now, projectedScreen: projectedScreen)
        }
        return CrossWindowAppDragRouting.route(source: src, point: point, release: release,
                                               top: top, peers: targets, focus: AppDragFocusOrder())
    }

    @MainActor @Test
    func aCoveredSourceCannotDropThroughTheFrontWindowAndWakesAfterRemoteCompletion() {
        let a = sheet(Row(export: true))
        let b = sheet()
        let c = sheet()
        let before = c.state.wake.ticks
        lift(a)
        #expect(c.state.wake.ticks > before)
        let first = route(a, peers: [b, c], top: .window(101), at: 0.04)
        #expect(!first.sourceHandlesEvent && first.deliveredRemote)
        for window in [a, b, c] { _ = window.frame(at: 0.05) }
        #expect(a.appDragHovered() == nil)
        #expect(a.appDragPreviewRect() == nil)
        #expect(a.activeAppDrag()?.pointer() == nil)
        #expect(a.pointer() == Vec2(110, 50))
        #expect(b.appDragHovered() == "folder")
        #expect(b.appDragPreviewRect() != nil)
        #expect(c.appDragHovered() == nil)
        let second = route(a, peers: [b, c], top: .window(102), at: 0.06)
        #expect(second.deliveredRemote)
        for window in [a, b, c] { _ = window.frame(at: 0.07) }
        #expect(b.appDragHovered() == nil)
        #expect(b.state.hover == ["enter", "leave"])
        #expect(b.appDragPreviewRect() == nil)
        #expect(c.appDragHovered() == "folder")
        let end = route(a, peers: [b, c], top: .window(102), at: 0.08, release: true)
        #expect(!end.sourceHandlesEvent && end.deliveredRemote)
        #expect(a.takeDragOutStart() == nil)
        #expect(!a.pointerCaptured)
        _ = a.frame(at: 0.09)
        #expect(a.state.ends.isEmpty)
        let waiting = a.state.wake.ticks
        _ = c.frame(at: 0.10)
        #expect(a.state.wake.ticks > waiting)
        #expect(a.hasAppDragPending)
        _ = a.frame(at: 0.11)
        #expect(a.state.ends == [.dropped])
        #expect(a.state.drops.isEmpty && b.state.drops.isEmpty)
        #expect(c.state.drops == [42])
        #expect(!a.hasAppDragPending)
    }

    @MainActor @Test
    func aRejectedRemoteDropCannotFallThroughToAQualifiedSource() {
        let a = sheet()
        let b = sheet(Row(accepts: false))
        lift(a)
        let end = route(a, peers: [b], top: .window(101), at: 0.04, release: true)
        #expect(end.deliveredRemote && !end.sourceHandlesEvent)
        _ = b.frame(at: 0.05)
        _ = a.frame(at: 0.06)
        #expect(a.state.drops.isEmpty && b.state.drops.isEmpty)
        #expect(a.state.ends == [.cancelled])
    }

    @MainActor @Test
    func theSourceResumesAfterReentryAndASeparateScaleCanProjectThePeerPosition() {
        let a = sheet(Row(export: true))
        let b = sheet(x: 300)
        lift(a)
        let moved = route(a, peers: [b], top: .window(101), at: 0.04, projectedScreen: (421, 60))
        #expect(moved.deliveredRemote)
        _ = b.frame(at: 0.05)
        #expect(b.activeAppDrag()?.pointer() == Vec2(121, 80))
        let back = route(a, peers: [b], top: .window(100), at: 0.06)
        #expect(back.sourceHandlesEvent)
        a.pointerMove(to: Vec2(110, 50), at: 0.06)
        _ = b.frame(at: 0.07)
        _ = a.frame(at: 0.07)
        #expect(a.appDragHovered() == "folder")
        #expect(b.appDragHovered() == nil)
        #expect(a.takeDragOutStart() == nil)
        a.pointerUp(at: Vec2(110, 50), at: 0.08)
        _ = a.frame(at: 0.09)
        #expect(a.state.ends == [.dropped])
    }

    @MainActor @Test
    func ownChromeCancelsAndAReleaseOverAnotherAppReportsDesktopPixels() {
        for chrome in [true, false] {
            let a = sheet()
            let b = sheet(x: 300)
            lift(a)
            let top: AppDragTopWindow = chrome ? .window(101) : .window(999)
            let end = route(a, peers: [b], top: top, at: 0.04, release: true)
            #expect(!end.sourceHandlesEvent && !end.deliveredRemote)
            _ = a.frame(at: 0.05)
            #expect(a.state.ends == [chrome ? .cancelled : .releasedOutside(screen: (110, 30))])
            #expect(a.state.drops.isEmpty && b.state.drops.isEmpty)
            #expect(!a.pointerCaptured)
        }
    }

    @MainActor @Test
    func passingOverAPeerOrItsTitleNeverStartsTheNativeDrag() {
        let a = sheet(Row(export: true))
        let b = sheet(x: 300)
        lift(a)
        let chrome = route(a, peers: [b], top: .window(101), at: 0.04)
        #expect(!chrome.sourceHandlesEvent && !chrome.deliveredRemote)
        let remote = route(a, peers: [b], top: .window(101), at: 0.05, point: Vec2(450, 50))
        #expect(remote.deliveredRemote)
        #expect(a.takeDragOutStart() == nil)
        let external = route(a, peers: [b], top: .desktop, at: 0.06, point: Vec2(600, 50))
        #expect(!external.sourceHandlesEvent && !external.deliveredRemote)
        #expect(a.takeDragOutStart() != nil)
        #expect(a.state.ends == [.handedOff])
        #expect(!b.isAppDragging())
    }
}
