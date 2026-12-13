import RuneMotion
import Testing
@testable import Rune

@Suite("Launch landing gates and source slots", .serialized)
struct LaunchGateTests {
    private let source = NodeId(1)
    private let destination = NodeId(2)
    private let sibling = NodeId(3)
    private let field = MotionRect.fromXYWH(10, 140, 180, 52)

    private var slot: LaunchSlot { LaunchSlot(source: source, visible: field, clip: field) }

    @Test func mergedRequestsKeepGateOwnershipAndOrder() {
        let a = Live<Float>(1), b = Live<Float>(1)
        var first = Tx(), second = Tx()
        first.launch("first", to: "row-a")
        first.launchGated("second", to: "row-b", gate: a)
        second.launchGated("third", to: "row-c", gate: b)
        second.launch("fourth", to: "row-d")
        first.merge(second)
        #expect(first.launches.map(\.destination) == ["row-a", "row-b", "row-c", "row-d"])
        #expect(first.launchGates.count == 2)
        #expect(first.launchGates[1]?.source === a.source)
        #expect(first.launchGates[2]?.source === b.source)
        #expect(a.get() == 1 && b.get() == 1)
    }

    @Test func waitingAndFlyingPeersReleaseASharedGateOnlyOnce() {
        let gate = Live<Float>(1)
        let launches = FlightLaunches()
        let first = launches.wait(slot: slot, target: "A", gate: gate)
        let second = launches.wait(slot: slot, target: "B", gate: gate)
        let missing = launches.wait(slot: slot, target: "C", gate: gate)
        #expect(gate.get() == 0)
        launches.takeOff(first, id: destination, slot: slot, now: 0)
        launches.miss(missing, reason: "target_not_found")
        #expect(gate.get() == 0)
        #expect(!launches.releaseLanded([], reduced: false) { _ in false })
        #expect(gate.get() == 0)
        launches.takeOff(second, id: sibling, slot: slot, now: 0.1)
        #expect(!launches.releaseLanded([sibling], reduced: false) { _ in true })
        launches.painted(at: 0.11, visible: { _ in .visible(field) }, mounted: { _ in true })
        #expect(launches.releaseLanded([sibling], reduced: false) { _ in true })
        #expect(gate.get() == 1)
        #expect(!launches.releaseLanded([], reduced: false) { _ in false })
    }

    @Test func supersessionAndTeardownReturnBothGates() {
        let a = Live<Float>(1), b = Live<Float>(1)
        do {
            let launches = FlightLaunches()
            let first = launches.wait(slot: slot, target: "A", gate: a)
            let next = launches.wait(slot: slot, target: "A", gate: b)
            launches.takeOff(first, id: destination, slot: slot, now: 0)
            launches.takeOff(next, id: destination, slot: slot, now: 0)
            #expect(a.get() == 1)
            #expect(b.get() == 0)
        }
        #expect(b.get() == 1)
    }

    @Test func placeholderWaitsForTheLastOverlapThenFadesMonotonically() {
        let launches = FlightLaunches()
        for id in [destination, sibling] {
            let ticket = launches.wait(slot: slot, target: "row", gate: nil)
            launches.takeOff(ticket, id: id, slot: slot, now: 1)
        }
        func alpha(_ now: Double) -> Float {
            launches.placeholderAlpha(source, now: now, reduced: false)
        }
        let outside = MotionRect.fromXYWH(10, 20, 80, 30)
        launches.painted(at: 1.1, visible: { id in
            .visible(id == destination ? outside : field)
        }, mounted: { _ in true })
        #expect(alpha(1.2) == 0)
        func paintCleared(at now: Double) {
            launches.painted(at: now, visible: { id in
                .visible(id == source ? field : outside)
            }, mounted: { _ in true })
        }
        paintCleared(at: 1.25)
        #expect(alpha(1.25) == 0)
        #expect(abs(alpha(1.31) - 0.5) < 1e-5)
        paintCleared(at: 1.32)
        #expect(alpha(1.33) > 0.5)
        #expect(launches.placeholderAlpha(source, now: 1, reduced: true) == 1)
        #expect(launches.placeholderFading(now: 1.35, reduced: false))
        paintCleared(at: 1.38)
        #expect(alpha(1.38) == 1)
        #expect(!launches.placeholderFading(now: 1.38, reduced: false))
    }

    private func launch(to receiver: NodeId) -> FlightLaunches {
        let launches = FlightLaunches()
        let ticket = launches.wait(slot: slot, target: "card", gate: nil)
        launches.rebindReceivers(isMounted: { _ in true }, receiver: { _ in receiver })
        launches.takeOff(ticket, id: destination, slot: slot, now: 0)
        return launches
    }

    @Test func receiverWaitsForFourPointsAndRetargetCanRestartTheFade() {
        let launches = launch(to: sibling)
        func alpha(_ time: Double) -> Float {
            launches.placeholderAlpha(sibling, now: time, reduced: false)
        }
        func paint(_ time: Double, editorY: Float) {
            launches.painted(at: time, visible: { id in
                .visible(.fromXYWH(0, id == sibling ? editorY : 0, 100, 40))
            }, mounted: { _ in true })
        }
        #expect(launches.placeholderBound(to: sibling) == source)
        #expect(launches.placeholderAlpha(source, now: 0.05, reduced: false) == 1)
        #expect(alpha(0.05) == 0)
        paint(0.10, editorY: 30)
        #expect(alpha(0.20) == 0)
        paint(0.11, editorY: 43)
        #expect(alpha(0.20) == 0)
        paint(0.12, editorY: 44)
        #expect(alpha(0.12) == 0)
        #expect(abs(alpha(0.18) - 0.5) < 0.00001)
        #expect(alpha(0.24) == 1)
        paint(0.17, editorY: 42)
        #expect(alpha(0.17) == 0)
        paint(0.20, editorY: 44)
        #expect(alpha(0.20) == 0)
        #expect(alpha(0.33) == 1)
    }

    @Test func missingGeometryHoldsUntilLandingAndRollbackDropsItsBinding() {
        for editorMounted in [false, true] {
            let launches = launch(to: sibling)
            launches.painted(at: 0.2, visible: { _ in .missing }, mounted: { _ in editorMounted })
            #expect(launches.placeholderAlpha(sibling, now: 5, reduced: false) == 0)
            #expect(launches.placeholderFading(now: 5, reduced: false))
            _ = launches.releaseLanded([], reduced: false) { _ in true }
            launches.painted(at: 5.1, visible: { _ in .missing }, mounted: { _ in editorMounted })
            #expect(launches.holdsPlaceholder == editorMounted)
            if editorMounted {
                #expect(launches.placeholderAlpha(sibling, now: 5.1, reduced: false) == 0)
                #expect(launches.placeholderAlpha(sibling, now: 5.23, reduced: false) == 1)
            }
        }
    }

    @Test func clippedGeometryIsDisjointAndKeepsTheMinimumDelay() {
        for clipped in [sibling, destination] {
            let launches = launch(to: sibling)
            launches.painted(at: 0, visible: { id in
                id == clipped ? .clippedOut : .visible(field)
            }, mounted: { _ in true })
            #expect(launches.placeholderAlpha(sibling, now: 0.08, reduced: false) == 0)
            #expect(abs(launches.placeholderAlpha(sibling, now: 0.14, reduced: false) - 0.5) < 0.00001)
            #expect(launches.placeholderAlpha(sibling, now: 0.20, reduced: false) == 1)
        }
    }

    @Test func replacementAndRapidRematchesKeepOneReceiver() {
        let next = NodeId(4)
        let launches = launch(to: sibling)
        launches.rebindReceivers(isMounted: { $0 == destination }, receiver: { _ in next })
        #expect(launches.placeholderBound(to: next) == source)
        #expect(launches.placeholderBound(to: sibling) == nil)
        launches.rebindReceivers(isMounted: { _ in false }, receiver: { _ in source })
        #expect(launches.placeholderBound(to: next) == source)
        let ticket = launches.wait(slot: slot, target: "card", gate: nil)
        launches.takeOff(ticket, id: destination, slot: slot, now: 0.01)
        #expect(launches.placeholderBound(to: next) == nil)
        #expect(launches.placeholderBound(to: source) == source)
        _ = launches.releaseLanded([destination], reduced: true) { _ in true }
        #expect(!launches.holdsPlaceholder)
    }

    @Test func upwardLaunchUnrollsBelowStickyChromeAndAboveTheToolbar() {
        var sourceSlot = slot
        var origin = Vec2(10, 96)
        sourceSlot.adjustTakeoff(origin: &origin, inset: 4, height: 120, zoom: 1)
        #expect(sourceSlot.hiddenTop == 48)
        let launch = sourceSlot.paint(
            currentTop: 92, destinationTop: 30, height: 120, travel: Vec2(0, 0),
            pixels: 2, zoom: 1, destination: SIMD4(0, 80, 400, 300), topWidth: 12, topOrigin: 80
        )
        #expect(launch.clip.y == 280 && launch.clip.w == 384)
        #expect(launch.width.y == -32 && launch.width.w == -32)
        #expect(launch.origin.y == 280 && launch.origin.w == 384)
        let settled = sourceSlot.paint(
            currentTop: 30, destinationTop: 30, height: 120, travel: Vec2(1, 1),
            pixels: 2, zoom: 1, destination: SIMD4(0, 80, 400, 300), topWidth: 12, topOrigin: 80
        )
        #expect(settled.clip.y == 80 && settled.width.y == 12 && settled.width.w == 0)
        sourceSlot = slot
        origin = Vec2(10, -90)
        sourceSlot.adjustTakeoff(origin: &origin, inset: 4, height: 84, zoom: 1.5)
        #expect(origin.y == 146 && sourceSlot.hiddenTop == 0)
    }

    private func scene(_ gate: Live<Float>) -> Runtime<Bool> {
        Runtime(state: false, viewport: Vec2(400, 300)) { show, _ in
            var pane: El<Bool> = col().key("pane").size(160, 300).clip(true)
            if show {
                pane = pane.child(row().key("bubble").size(100, 32).absolute(x: 20, y: 40)
                    .bg(.white).child(text("hello")))
            }
            return col().size(400, 300)
                .child(pane)
                .child(text("hello").key("source").absolute(x: 240, y: 220).size(80, 24))
                .child(el().key("caption").absolute(x: 10, y: 230).size(16, 16).bg(.white)
                    .liveOpacity(gate.binding))
        }
    }

    @Test(arguments: [false, true])
    func firstDrawAndGateReleaseShareTheSameFrame(native: Bool) throws {
        let gate = Live<Float>(1)
        let rt = scene(gate)
        func draw(_ t: Double) {
            if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
        }
        draw(0)
        rt.update(at: 0.1) { state, tx in
            state = true
            tx.launchGated("source", to: "bubble", gate: gate)
        }
        draw(0.12)
        #expect(gate.get() == 0)
        try #require(rt.launchedFlightIds.count == 1)
        let airborne = try #require(rt.element(byKey: "bubble"))
        #expect(airborne.rect[0] > 160)
        #expect(airborne.visible[2] > 90)
        var released = false
        for i in 1...120 {
            draw(0.12 + Double(i) / 60)
            if gate.get() == 1 {
                let caption = try #require(rt.element(byKey: "caption"))
                #expect(caption.opacity == 1)
                released = true
                break
            }
        }
        #expect(released)
        draw(3)
        #expect(rt.launchedFlightIds.isEmpty)
    }

    @Test(arguments: ["reduce", "instant", "missing", "existing", "no source"])
    func abortedRequestsCannotLeaveAGateClosed(mode: String) {
        let gate = Live<Float>(1)
        let rt = scene(gate)
        _ = rt.renderFrame(at: 0)
        if mode == "reduce" { rt.setSystemReducedMotion(true) }
        rt.update(at: 0.1) { state, tx in
            state = mode != "missing"
            if mode == "instant" { tx.instant() }
            tx.launchGated(mode == "no source" ? "unknown" : "source",
                           to: mode == "existing" ? "caption" : "bubble", gate: gate)
        }
        _ = rt.renderFrame(at: 0.12)
        #expect(gate.get() == 1)
        #expect(rt.launchedFlightIds.isEmpty)
    }
}
