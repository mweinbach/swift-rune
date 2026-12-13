import Testing
@testable import Rune

@MainActor
@Suite("Live text relayout without rebuilding the view")
struct LiveTextReflowTests {
    final class Probe: @unchecked Sendable {
        var calls = 0
        let value = LiveText("12:34")
    }

    private func width(_ rt: Runtime<Probe>, _ id: String) throws -> Float {
        try #require(rt.element(byKey: id)?.rect[2])
    }

    @Test func placeholderReservesItsOwnBoxAndTabularTicksOnlyPaint() throws {
        let p = Probe()
        let rt = Runtime(state: p, viewport: Vec2(620, 140), pixelScale: 1) { s, _ in
            s.calls += 1
            // Runtime's configurable mono slot may resolve to a proportional
            // fallback. Request tabular figures explicitly, as in Rune's clock.
            let clock = TextStyle(size: 13, weight: 400).mono().features("'tnum' 1")
            let cells = TextStyle(size: 13, weight: 400, family: .named("IBM Plex Mono"))
            return col().sizeFull().itemsStart()
                .child(text("M").key("fixed").font(cells).liveText(s.value))
                .child(text("M").key("hug").font(cells).liveTextReflow(s.value))
                .child(text("M").key("placeholder").font(cells))
                .child(text("00:00").key("tabular").font(clock).liveTextReflow(s.value))
                .child(text("12:34").key("reference").font(clock))
                .child(text("hi").key("box").size(120, 40).wrap(.wrap).liveTextReflow(s.value))
        }
        _ = rt.frame(at: 0)
        let one = try width(rt, "placeholder")
        #expect(one > 0)
        #expect(try width(rt, "fixed") == one)
        #expect(try width(rt, "hug") >= one * 4)
        let reference = try width(rt, "reference")
        #expect(try width(rt, "tabular") == reference)
        let count = rt.commitCount, gen = rt.liveLayoutGeneration
        for (i, tick) in ["00:01", "00:02", "12:34", "98:76"].enumerated() {
            #expect(p.value.set(tick))
            _ = rt.frame(at: Double(i + 1) * 0.02)
            #expect(rt.element(byKey: "fixed")?.text == tick)
            #expect(rt.element(byKey: "hug")?.text == tick)
            #expect(rt.element(byKey: "tabular")?.text == tick)
            #expect(try width(rt, "tabular") == reference)
            #expect(rt.commitCount == count)
            #expect(rt.liveLayoutGeneration == gen)
            #expect(p.calls == 1)
        }
    }

    @Test func reflowMovesSiblingWithSpringAndInstantCutsCurrentFlight() throws {
        let p = Probe()
        let rt = Runtime(state: p, viewport: Vec2(640, 80), pixelScale: 1) { s, _ in
            s.calls += 1
            return row().sizeFull().itemsStart().gap(8)
                .child(row().key("pill").px(8).child(text("M").key("text").mono().liveTextReflow(s.value)))
                .child(text("tail").key("tail").mono())
        }
        _ = rt.frame(at: 0)
        let x0 = try #require(rt.element(byKey: "tail")?.rect[0])
        let count = rt.commitCount
        #expect(p.value.set("many many more characters"))
        _ = rt.frame(at: 0.01)
        _ = rt.frame(at: 0.05)
        let x1 = try #require(rt.element(byKey: "tail")?.rect[0])
        _ = rt.frame(at: 0.2)
        let x2 = try #require(rt.element(byKey: "tail")?.rect[0])
        #expect(x0 < x1)
        #expect(x1 < x2)
        #expect(p.value.setInstant("X"))
        _ = rt.frame(at: 0.21)
        let x3 = try #require(rt.element(byKey: "tail")?.rect[0])
        #expect(x3 < x0)
        _ = rt.frame(at: 1)
        #expect(rt.element(byKey: "tail")?.rect[0] == x3)
        #expect(rt.commitCount == count)
        #expect(p.calls == 1)
        #expect(rt.liveLayoutGeneration == 2)
    }

    @Test func wrappedReflowChangesHeightWithoutExtraViewCalls() throws {
        let p = Probe()
        let rt = Runtime(state: p, viewport: Vec2(180, 380), pixelScale: 1) { s, _ in
            s.calls += 1
            return col().sizeFull()
                .child(text("a").key("body").wFull().wrap(.wrap).maxLines(3).liveTextReflow(s.value))
                .child(text("lower").key("lower").h(20))
        }
        _ = rt.frame(at: 0)
        let y0 = try #require(rt.element(byKey: "lower")?.rect[1])
        p.value.setInstant(String(repeating: "longer label ", count: 7))
        _ = rt.frame(at: 0.01)
        let y1 = try #require(rt.element(byKey: "lower")?.rect[1])
        #expect(y1 > 2 * y0)
        #expect(y1 < 4 * y0)
        p.value.setInstant("x")
        _ = rt.frame(at: 0.02)
        #expect(rt.element(byKey: "lower")?.rect[1] == y0)
        #expect(p.calls == 1)
    }

    @Test func conflictsRemainAuthoredAndWholeCaseProjects() {
        let live = LiveText("world")
        let rt = Runtime(state: 1, viewport: Vec2(320, 300), pixelScale: 1) { _, _ in
            col().sizeFull()
                .child(text("hello").key("case").textCase(.uppercase).liveTextReflow(live))
                .child(text("secret").key("secret").secure().liveTextReflow(live))
                .child(text("plain").key("copy").uncopied(0..<2).liveTextReflow(live))
                .child(text("plain").key("later").liveText(live).secure())
                .child(rich([TextSpan("rich")]).key("rich").liveText(live))
        }
        _ = rt.frame(at: 0)
        for key in ["secret", "copy", "later", "rich"] {
            let item = rt.flatNodes.first { $0.key == key }
            #expect(item != nil)
            #expect(item?.el.liveText == nil)
            #expect(item?.el._cold?.liveTextLayout == nil)
        }
        func display() -> String? {
            guard let el = rt.flatNodes.first(where: { $0.key == "case" })?.el else { return nil }
            return ElDisplayResolver.resolveText(el: el, rawText: el.plainText, isSecure: false).displayedText
        }
        #expect(display() == "WORLD")
        #expect(rt.element(byKey: "case")?.text == "world")
        #expect(rt.element(byKey: "rich")?.text == "rich")
        #expect(rt.element(byKey: "copy")?.text == "plain")
        live.setInstant("longer")
        _ = rt.frame(at: 0.02)
        #expect(display() == "LONGER")
        #expect(rt.element(byKey: "case")?.text == "longer")
    }
}
