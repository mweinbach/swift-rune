import Testing
@testable import Rune

@Suite("Window geometry transactions")
struct WindowGeometryHookTests {
    private struct State {
        var observed: [WindowGeometry] = []
        var maximized: [Bool] = []
    }

    private func make() -> App<State> {
        App(title: "Geometry", size: Vec2(300, 200), state: State()) { _, _ in el() }
    }

    @Test func deliveryIsOptInAndStateOnlyChangesUpdateTxBeforeTheCallback() {
        var legacy: [WindowGeometry] = []
        let app = make()
        let runtime = Runtime(state: State(), viewport: app.size) { _, _ in el() }
        let delivery = WindowPlacementDelivery()
        var nativeReads = 0
        var value = WindowPlacement(position: (1, 2), contentSize: (600, 400), scale: 2)
        func sample() -> WindowPlacement? {
            nativeReads += 1
            return value
        }
        delivery.announce(app: app, runtime: runtime, sample: sample)
        delivery.flush(app: app, runtime: runtime, sample: sample)
        #expect(nativeReads == 0)
        let observing = app.onWindowGeometry { legacy.append($0) }
            .onWindowGeometry { state, geometry, tx in
                state.observed.append(geometry)
                state.maximized.append(tx.windowMaximized())
                return false
            }
        let forwarded = AppWindowSpec(app: observing).windowApp()
        delivery.announce(app: forwarded, runtime: runtime, sample: sample)
        #expect(runtime.state.observed.count == 1 && legacy.count == 1)
        delivery.flush(app: forwarded, runtime: runtime, sample: sample)
        #expect(runtime.state.observed.count == 1)
        for flags in [(true, false), (true, true), (true, true), (false, false)] {
            value.maximized = flags.0
            value.fullScreen = flags.1
            delivery.markDirty()
            delivery.flush(app: forwarded, runtime: runtime, sample: sample)
            #expect(runtime.isMaximized() == flags.0)
            #expect(runtime.isFullScreen() == flags.1)
        }
        #expect(runtime.state.maximized == [false, true, true, false])
        #expect(legacy == runtime.state.observed)
        delivery.announce(app: forwarded, runtime: runtime, sample: sample)
        #expect(runtime.state.maximized == [false, true, true, false, false])
    }

    @Test func outputChangesWithoutPlacementAreDeliveredEvenAtScaleOne() {
        let spec = AppWindowSpec(app: make()).onWindowGeometry { state, geometry, _ in
            state.observed.append(geometry)
            return true
        }
        let app = spec.windowApp()
        let runtime = Runtime(state: State(), viewport: app.size) { _, _ in el() }
        let delivery = WindowPlacementDelivery()
        var value = WindowGeometry(physicalSize: (300, 200), hasOutput: false)
        delivery.announce(app: app, runtime: runtime, fallbackGeometry: { value }, sample: { nil })
        for present in [false, true, true, false, true] {
            value.hasOutput = present
            delivery.markDirty()
            delivery.flush(app: app, runtime: runtime, fallbackGeometry: { value }, sample: { nil })
        }
        #expect(runtime.state.observed.map(\.hasOutput) == [false, true, false, true])
        #expect(runtime.state.observed.allSatisfy { $0.scaleFactor == 1 && $0.physicalSize.width == 300 })
    }

    @Test func reopeningPreservesNormalBoundsAcrossMinimizeMaximizeAndFullScreen() {
        var state = ReopenState(initial: .maximized)
        state.seedInitial(position: .physical(8, 12), size: .logical(300, 200))
        #expect(state.createPlan(resizable: true, panel: false).openAs == .maximized)
        state.recordLive(.init(maximized: true, restoreFrame: ((-131, 20), (600, 500))),
                         usePhysicalSize: true, allowPosition: true, trackSize: true)
        state.recordLive(.init(fullScreen: true),
                         usePhysicalSize: true, allowPosition: true, trackSize: true)
        state.recordLive(.init(minimized: true, physicalSize: (0, 0), position: .physical(-32000, -32000)),
                         usePhysicalSize: true, allowPosition: true, trackSize: true)
        let plan = state.createPlan(resizable: true, panel: false)
        #expect(plan.openAs == .fullScreen(maximized: true))
        #expect(plan.position == .physical(-131, 20) && plan.size == .physical(600, 500))
        #expect(state.createPlan(resizable: true, panel: true).openAs == .normal)
        #expect(state.createPlan(resizable: false, panel: false).openAs == .normal)
        state.recordLive(.init(logicalSize: (240, 160), physicalSize: (480, 320), position: .physical(-66, 4)),
                         usePhysicalSize: false, allowPosition: true, trackSize: true)
        #expect(state.openAs == .normal && state.restoredSize == .logical(240, 160))
        #expect(state.restoredPosition == .physical(-66, 4))
    }

    @Test func waylandReopenPreservesLogicalSizeWithoutInventingAnOrigin() {
        var state = ReopenState()
        state.recordLive(.init(logicalSize: (450, 320), physicalSize: (900, 640), position: .physical(0, 0)),
                         usePhysicalSize: false, allowPosition: false, trackSize: true)
        #expect(state.restoredPosition == nil && state.restoredSize == .logical(450, 320))
        state.recordLive(.init(logicalSize: (.infinity, 30)),
                         usePhysicalSize: false, allowPosition: false, trackSize: true)
        #expect(state.restoredSize == .logical(450, 320))
        state.clearSize()
        state.clearPosition()
        state.recordLive(.init(logicalSize: (640, 120), restoreFrame: ((0, 0), (48, 120))),
                         usePhysicalSize: false, allowPosition: false, trackSize: false)
        #expect(state.restoredPosition == nil && state.restoredSize == nil)
    }
}
