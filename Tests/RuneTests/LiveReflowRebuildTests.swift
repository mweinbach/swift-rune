import Testing
@testable import Rune

@Suite("Live text reflow across a view rebuild", .serialized)
struct LiveReflowRebuildTests {
    private final class App {
        let status = LiveText("Idle")
        var expanded = false
        var calls = 0
    }

    private func fixture(fixedBar: Bool, reflow: Bool = true, reference: String? = nil) -> Runtime<App> {
        let rt = Runtime(state: App(), viewport: Vec2(800, 120), pixelScale: 1) { app, _ in
            app.calls += 1
            var label: El<App> = text(reference ?? "Idle").key("lbl").font(TextStyle(size: 13))
            if reference == nil {
                label = reflow ? label.liveTextReflow(app.status) : label.liveText(app.status)
            }
            var bar: El<App> = row().key("bar").px(10).gap(8).child(label)
            if fixedBar { bar = bar.w(app.expanded ? 588 : 120).h(36).child(el().grow(1)) }
            bar = bar.child(el().key("badge").size(16, 16))
            if fixedBar { return col().sizeFull().child(bar) }
            return row().sizeFull().child(bar)
        }
        rt.setSystemReducedMotion(false)
        _ = rt.frame(at: 0)
        return rt
    }

    private func coordinate(_ runtime: Runtime<App>, _ key: String, _ axis: Int) throws -> Float {
        let box = try #require(runtime.element(byKey: key))
        return box.rect[axis]
    }

    @Test func unchangedLabelDoesNotLandUnrelatedFrameMotion() throws {
        let reflow = fixture(fixedBar: true)
        let plain = fixture(fixedBar: true, reflow: false)
        for rt in [reflow, plain] {
            #expect(try coordinate(rt, "bar", 2) == 120)
            rt.update(at: 0.001) { s, tx in s.expanded = true; tx.animated() }
        }
        var moving = 0
        for i in 1...120 {
            let t = Double(i) / 60
            _ = reflow.frame(at: t)
            _ = plain.frame(at: t)
            #expect(reflow.isAnimating == plain.isAnimating)
            for (key, lane) in [("bar", 2), ("badge", 0)] {
                let a = try coordinate(reflow, key, lane)
                let b = try coordinate(plain, key, lane)
                #expect(abs(a - b) < 0.01)
            }
            if !reflow.isAnimating { break }
            moving += 1
        }
        #expect(moving > 2)
        #expect(try abs(coordinate(reflow, "bar", 2) - 588) < 0.5)
        #expect(reflow.state.status.setInstant("Ready"))
        _ = reflow.frame(at: 2.01)
        #expect(!reflow.isAnimating)
        reflow.update(at: 2.02) { s, tx in s.expanded = false; tx.animated() }
        _ = reflow.frame(at: 2.04)
        #expect(reflow.isAnimating)
        #expect(try coordinate(reflow, "bar", 2) > 120)
    }

    @Test(arguments: [false, true])
    func setDuringRebuildThenCutSameOrDifferentText(_ sameText: Bool) throws {
        let rt = fixture(fixedBar: false)
        let firstWidth = try coordinate(rt, "bar", 2)
        let next = "Agent inspecting"
        let end = sameText ? next : "Ready"
        let target = fixture(fixedBar: false, reference: next)
        let final = fixture(fixedBar: false, reference: end)
        let targetWidth = try coordinate(target, "bar", 2)
        #expect(targetWidth > firstWidth + 20)
        rt.update(at: 0.001) { app, tx in
            #expect(app.status.set(next))
            tx.animated()
        }
        _ = rt.frame(at: 1.0 / 60)
        let inFlight = try coordinate(rt, "bar", 2)
        #expect(rt.isAnimating)
        #expect(firstWidth + 1 < inFlight && inFlight < targetWidth - 1)
        let calls = rt.state.calls
        let commits = rt.commitCount
        #expect(rt.state.status.setInstant(end))
        _ = rt.frame(at: 2.0 / 60)
        #expect(!rt.isAnimating)
        #expect(rt.state.calls == calls)
        #expect(rt.commitCount == commits)
        for (key, lane) in [("bar", 2), ("badge", 0)] {
            let measured = try coordinate(rt, key, lane)
            let expected = try coordinate(final, key, lane)
            #expect(abs(measured - expected) < 0.5)
        }
    }
}
