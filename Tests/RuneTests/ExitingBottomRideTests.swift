import RuneMotion
import Testing
@testable import Rune

@Suite("Exiting growth row riders")
struct ExitingBottomRideTests {
    private struct State {
        var height: Float
        var live = true
    }

    @Test(arguments: [false, true], [false, true])
    func preserveDirectAndNestedRideThroughExit(midRide: Bool, native: Bool) throws {
        let rt = Runtime(state: State(height: midRide ? 59 : 39), viewport: Vec2(300, 220)) { state, _ in
            var lane: El<State> = col().key("tail").wFull().h(state.height)
                .pt(state.live ? 10 : 6).childExit(.opacity)
            if state.live {
                lane = lane.child(el().key("status").w(40).h(10).bg(.white).rideBottom(.greatestFiniteMagnitude))
                    .child(col().key("wrapper").w(40).h(10).child(
                        el().key("nested").w(40).h(10).bg(.white).rideBottom(7)
                    ))
            }
            let rows: El<State> = col().key("rows").wFull().growth()
                .child(el().key("earlier").wFull().h(60)).child(lane)
            return col().sizeFull().child(col().key("viewport").sizeFull().scrollY(stickBottom: true).child(rows))
        }
        func tick(_ dt: Double = 1.0 / 60) {
            let now = rt.currentTime + dt
            if native { _ = rt.renderFrame(at: now) } else { _ = rt.frame(at: now) }
        }
        tick(0)
        tick()
        if midRide {
            rt.update { state, tx in state.height = 39; tx.animated() }
            tick()
            tick()
        }
        let keys = ["status", "nested"]
        let riders = try keys.map { key -> (String, Float, Float) in
            let node = try #require(rt.flatNodes.first { $0.key == key })
            let rect = try #require(rt.presentedRectByPath[node.path])
            if midRide { #expect(node.growthContentShiftY > 3) }
            else { #expect(abs(node.growthContentShiftY) < 1e-4) }
            return (key, node.growthContentShiftY, rect.top)
        }
        rt.update { state, tx in state.live = false; state.height = 31; tx.animated() }
        tick()
        let tail = try #require(rt.flatNodes.first { $0.key == "tail" })
        let height = try #require(rt.growthRows["growth:" + tail.path]?.track.h)
        #expect(height > 31.5)
        var exiting = Set<String>()
        for _ in 0..<8 {
            for (key, shift, top) in riders {
                guard let rider = rt.exitingSnapshots.values.first(where: { $0.key == key }) else { continue }
                #expect(rt.scene.isExiting(rider.nodeId) ||
                        rt.exitingSnapshots.values.contains { key == "nested" && $0.key == "wrapper" &&
                            rt.scene.isExiting($0.nodeId) })
                #expect(abs(rider.growthContentShiftY - shift) < 1e-4)
                let rect = try #require(rt.presentedRectByPath[rider.path])
                #expect(abs(rect.top - top) < 1e-3)
                exiting.insert(key)
            }
            tick()
        }
        #expect(exiting == Set(keys))
    }
}
