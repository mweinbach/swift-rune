import Testing
@testable import Rune

@Suite("Android and overlay wall clocks") @MainActor
struct MobileAndOverlayClockTests {
    @Test func androidDispatchAcceptsOnlyKnownActionsAndStopsAtDestroy() {
        var state = AndroidMachineState()
        func step(_ event: AndroidMachineEvent) -> [AndroidMachineEffect] {
            AndroidMachine.step(&state, event: event).array
        }
        _ = step(.started)
        _ = step(.resumed)
        for (code, kind) in [ClockChangeKind.timeZoneChanged, .systemClockAdjusted, .significantTimeChange].enumerated() {
            #expect(AndroidMachine.clockChangeKind(Int32(code)) == kind)
            #expect(step(.clockChanged(kind)) == [.clockChanged(kind)])
        }
        #expect(AndroidMachine.clockChangeKind(-1) == nil)
        #expect(AndroidMachine.clockChangeKind(3) == nil)
        _ = step(.destroy)
        #expect(step(.clockChanged(.timeZoneChanged)).isEmpty)
    }

    @Test func androidHourCycleSurvivesReattachmentAndSeedsFreshPages() throws {
        var state = AndroidMachineState()
        func step(_ event: AndroidMachineEvent) -> [AndroidMachineEffect] {
            AndroidMachine.step(&state, event: event).array
        }
        #expect(step(.hourCycleChanged(.h24)).contains(.setHourCycle(.h24)))
        #expect(step(.hourCycleChanged(.h24)).isEmpty)
        let surface = AndroidMachineEvent.surfaceCreated(widthPx: 500, heightPx: 700, scale: 2, dark: false)
        #expect(step(surface).contains(.setHourCycle(.h24)))
        _ = step(.resumed)
        let replaced = step(surface)
        #expect(replaced.prefix(2).elementsEqual([.cancelFrame, .detachSurface]))
        #expect(replaced.contains(.setHourCycle(.h24)))
        _ = step(.surfaceDestroyed)
        #expect(step(.surfaceDestroyed).isEmpty)
        let pages = AndroidPageStack()
        defer { pages.shutdown() }
        #expect(pages.setHourCycle(.h24))
        #expect(!pages.setHourCycle(.h24))
        let app = App(title: "time", size: Vec2(200, 120), state: ()) { _, _ in el() }
        pages.openPage(.fromApp("time", app))
        let runtime = try #require((pages.topPage as? AndroidTypedPage<Void>)?.underlyingRuntime)
        #expect(runtime.cxSettings.systemHourCycle == .h24)
        #expect(pages.setHourCycle(.h12))
        #expect(runtime.cxSettings.systemHourCycle == .h12)
    }

    @Test func coveredPagesReceiveChangesAndDormantPagesStayDormant() throws {
        let pages = AndroidPageStack()
        defer { pages.shutdown() }
        func page(_ key: String) -> AppWindowSpec<[ClockChangeKind]> {
            let app = App(title: key, size: Vec2(200, 120), state: [ClockChangeKind]()) { _, _ in el() }
            return AppWindowSpec.fromApp(key, app)
                .onClockChange { state, kind, _ in state.append(kind) }
        }
        let cold = AndroidTypedPage(spec: page("cold"), handle: WindowHandle(key: "cold"), secondary: true)
        cold.notifyClockChange(.timeZoneChanged)
        #expect(cold.underlyingRuntime == nil)
        pages.openPage(page("one"))
        let covered = try #require(pages.topPage as? AndroidTypedPage<[ClockChangeKind]>)
        pages.openPage(page("two"))
        let front = try #require(pages.topPage as? AndroidTypedPage<[ClockChangeKind]>)
        pages.notifyClockChange(.timeZoneChanged)
        pages.notifyClockChange(.systemClockAdjusted)
        for page in [covered, front] {
            #expect(page.underlyingRuntime?.state == [.timeZoneChanged, .systemClockAdjusted])
            #expect(page.underlyingRuntime?.clockGeneration() == 2)
        }
    }

    @Test func nativePanelsReceiveWhileHiddenButExcludeCanvasAndClosedHandles() {
        let configured = OverlaySpec(name: "clock", size: Vec2(180, 90), makeState: { [ClockChangeKind]() }) {
            _, _ in el()
        }.onClockChange { state, kind, _ in state.append(kind) }
        let panel = configured.makeHandle()
        let canvas = OverlayHandle(configured: configured, inCanvas: true)
        defer { canvas.close() }
        #expect(!panel.isVisible)
        NativeOverlayClock.notify(.significantTimeChange)
        #expect(panel.runtime.state == [.significantTimeChange])
        #expect(canvas.runtime.state.isEmpty)
        panel.close()
        NativeOverlayClock.notify(.systemClockAdjusted)
        #expect(panel.runtime.state == [.significantTimeChange])
        #expect(canvas.runtime.state.isEmpty)
    }
}
