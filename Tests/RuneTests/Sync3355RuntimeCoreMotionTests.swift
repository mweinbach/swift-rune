import Foundation
import Testing
import RuneMotion
@testable import Rune

/// Entrance motion under clipping ancestors (core gaps reported by the S5 RollingText port of 0fe180b4b).
@Suite("Sync3355 runtime core: delayed entrances")
struct Sync3355RuntimeCoreMotionTests {
    struct S { var shown = false }

    private func runtime(clip: Bool) -> Runtime<S> {
        Runtime<S>(state: S(), viewport: Vec2(200, 120)) { s, _ in
            var kids: [El<S>] = [el().key("a").size(10, 18)]
            if s.shown {
                var c: El<S> = el().key("c").h(18).w(10)
                if clip { c = c.clip() }
                kids.append(c.child(
                    el().key("s").transition(.identity).child(
                        el().key("r").h(18).w(10)
                            .transition(.asymmetric(insertion: .offset(x: 0, y: 18), removal: .identity))
                            .enterDelay(0.02)
                    )
                ))
            }
            return row().key("row").children(kids)
        }
    }

    private func offsets(clip: Bool) -> [Float] {
        let rt = runtime(clip: clip)
        _ = rt.frame(at: 0.0)
        _ = rt.frame(at: 0.016)
        rt.update(at: 0.032) { s, _ in s.shown = true }
        var ys: [Float] = []
        var t = 0.032
        for _ in 0..<30 {
            _ = rt.frame(at: t)
            if let r = rt.element(byKey: "r"), let c = rt.element(byKey: "c") {
                ys.append(r.rect[1] - c.rect[1])
            }
            t += 0.016
        }
        return ys
    }

    @Test("an enterDelay'd entrance rises the same with or without a clipping ancestor")
    func delayedEntranceUnderClipAnimates() {
        let plain = offsets(clip: false)
        let clipped = offsets(clip: true)
        // Without a clip the row rises through intermediate offsets.
        #expect(plain.contains { $0 > 0.5 && $0 < 17.5 })
        // With a clip it must animate too, not land when its delay ends. Pre-existing Swift gap
        // (reported by the S5 RollingText port of 0fe180b4b); upstream lets it rise.
        withKnownIssue("enterDelay'd entrance under a clipping ancestor lands at its delay end") {
            #expect(clipped.contains { $0 > 0.5 && $0 < 17.5 }, "clipped offsets: \(clipped)")
        }
    }
}
