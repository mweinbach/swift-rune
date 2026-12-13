import RuneMotion
import Testing
@testable import Rune

@Suite("Growth row bottom alignment")
struct GrowthRideBottomTests {
    @Test(arguments: [false, true])
    func ridesNearestGrowthRowClampsAtMinTopAndSkipsStack(native: Bool) throws {
        let rt = Runtime<Bool>(state: false, viewport: Vec2(300, 220), pixelScale: 1) { open, _ in
            let lane: El<Bool> = col().key("arrival").wFull().arrivesWhole()
                .child(el().key("spacer").wFull().h(50))
                .child(el().key("status").w(40).h(10).rideBottom(45))
            let rows: El<Bool> = col().key("rows").wFull().growth().virtualize(40)
                .child(el().key("earlier").wFull().h(320))
                .children(open ? [lane] : [])
                .child(el().key("working").w(40).h(20))
                .child(el().key("tail").w(40).h(10).rideBottom(0))
            return col().wFull().hFull().child(
                col().key("viewport").wFull().hFull().scrollY(stickBottom: true).child(rows)
            )
        }
        rt.motionNeedsCause = true
        rt.poll = { open, t, tx in
            guard t >= 0.5, !open else { return false }
            open = true
            tx.growVisibleTailWithInk("rows")
            return true
        }
        var clamped = false
        var landed = false
        var issues: [String] = []
        for frame in 0..<180 {
            if native { _ = rt.renderFrame(at: Double(frame) / 120) }
            else { _ = rt.frame(at: Double(frame) / 120) }
            guard frame >= 60 else { continue }
            let lane = try #require(rt.flatNodes.first { $0.key == "arrival" })
            let row = try #require(rt.growthRows["growth:\(lane.path)"])
            let h = row.track.h
            let status = try #require(rt.flatNodes.first { $0.key == "status" })
            let tail = try #require(rt.flatNodes.first { $0.key == "tail" })
            let working = try #require(rt.flatNodes.first { $0.key == "working" })
            clamped = clamped || h < 55
            landed = landed || h == 60
            let expected = max(h - 60, -5)
            let dy = status.growthContentShiftY
            let projected = status.targetRect.top - lane.targetRect.top
            if abs(dy - expected) >= 1e-3 || abs(projected - (50 + expected)) >= 1e-3 {
                issues.append("frame \(frame), row \(h) shift \(dy) projected \(projected)")
            }
            let difference = rt.growthSnapOffsetY(for: tail) - rt.growthSnapOffsetY(for: working)
            if abs(difference) >= 1e-3 {
                issues.append("frame \(frame), extra tail shift \(difference)")
            }
        }
        #expect(clamped)
        #expect(landed)
        #expect(issues.isEmpty, "\(issues.prefix(4))")
    }
}
