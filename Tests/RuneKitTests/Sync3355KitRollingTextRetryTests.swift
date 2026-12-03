import Foundation
import Testing
@testable import RuneKit
@testable import Rune
@testable import RuneMotion

/// Port of upstream `crates/rune-kit/tests/integration/rolling_text_retry.rs` as changed by
/// 0fe180b4b: a layout read that retries the view keeps the wheel's roll and its direction.
@Suite("Sync3355 Kit RollingText: layout-read retries (rolling_text_retry.rs)")
struct Sync3355KitRollingTextRetryTests {
    typealias P = RollingTextProbe

    final class Counter: @unchecked Sendable { var count = 0 }

    struct RetryState: Sendable {
        var value: Int = 9
        var reads: Bool
        var views = Counter()
    }

    private static func runtime(reads: Bool) -> Runtime<RetryState> {
        let kit = Kit.neutral(dark: true)
        let store = RollingTextStore()
        return Runtime(state: RetryState(reads: reads), viewport: Vec2(400, 120), pixelScale: 2.0, systemDark: true) { s, cx in
            s.views.count += 1
            if s.reads {
                _ = cx.layoutSize("probe")
            } else {
                _ = cx.layoutWith("probe") { $0[2] }
            }
            return col()
                .p(20)
                .child(el().key("probe").size(Float(s.value) * 10.0, 10.0))
                .child(RollingText<RetryState>(key: "retry-count", value: "\(s.value)", kit: kit, store: store).build())
        }
    }

    @Test("layout read retries keep the roll and its direction")
    func layoutReadRetriesKeepTheRollAndItsDirection() throws {
        for reads in [true, false] {
            let rt = Self.runtime(reads: reads)
            let c = RollingTextClock(rt)
            for value in [8, 9] {
                let start = P.roll(rt, try #require(P.columns(rt, "retry-count").first))
                let before = rt.state.views.count
                rt.update { s, _ in s.value = value }
                c.frame(1.0 / 60.0)
                #expect(rt.state.views.count >= before + 2, "the layout read retried the view")
                let moved = P.roll(rt, try #require(P.columns(rt, "retry-count").first)) - start
                #expect(value == 8 ? moved < -0.02 : moved > 0.02, "the wheel rolls the value's way, even after a retry: \(moved)")
                #expect(abs(moved) < 0.9, "and doesn't jump: \(moved)")
                for _ in 0..<120 { c.frame(1.0 / 120.0) }
            }
        }
    }

    @Test("rolling text retry motion gate")
    func rollingTextRetryMotionGate() {
        let cells = MotionGateGate.run([(
            "rolling-text/layout-read-retry",
            {
                let rt = Self.runtime(reads: true)
                let run = MotionGateRun(rt, hz: 120.0)
                run.idle(0.5)
                run.step()
                run.act("down") { rt in rt.update { s, _ in s.value = 8 } }
                run.play(0.8)
                run.act("up") { rt in rt.update { s, _ in s.value = 9 } }
                run.play(1.0)
                return run.rec
            }
        )])
        let report = MotionGateGate.reportRows(cells, rows: [
            // Same fixture allowance as FeedbackAndInputsTests' retry gate: the unpainted probe
            // resizes synchronously on input; RollingText itself must have no findings.
            MotionGateAllowRow(
                "jump",
                "0/@probe",
                "rolling-text/layout-read-retry",
                "Test fixture unpainted layout probe resizes synchronously on input; RollingText itself must have 0 findings.",
                max: 2
            ),
        ])
        #expect(report.failing == 0, "\(report.text)")
    }
}
