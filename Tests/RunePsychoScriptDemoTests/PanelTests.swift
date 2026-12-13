import Testing
@testable import Rune
import RunePsychoScript
import RunePsychoScriptDemo

@Suite("PsychoScript panel")
struct PanelTests {
    private func runtime(props: Bool = false, sources: Sources = PanelState.sources()) throws -> Runtime<PanelState> {
        let script = Script("panel", sources)
        if let error = script.error { throw error }
        if props { _ = try script.query("setTab", ["props"]) }
        let rt = Runtime(state: PanelState(script: script), viewport: Vec2(720, 640), pixelScale: 1,
                         systemDark: true, view: PanelState.view)
        rt.poll = { s, now, tx in s.script.poll(now: now, tx: &tx) }
        _ = rt.frame(at: 0)
        #expect(script.log.isEmpty)
        return rt
    }

    private func checkIdle(_ rt: Runtime<PanelState>, startingAt time: Double, maxFrames: Int = 180) {
        var now = time
        for _ in 0..<maxFrames {
            now += 1 / 60.0
            _ = rt.frame(at: now)
            if !rt.needsCommit && !rt.isAnimating { break }
        }
        let calls = rt.state.script.metrics.vmCalls
        for _ in 0..<30 {
            now += 1 / 60.0
            _ = rt.frame(at: now)
            #expect(!rt.needsCommit && !rt.isAnimating)
        }
        #expect(rt.state.script.metrics.vmCalls == calls)
        #expect(rt.state.script.log.isEmpty)
    }

    @Test func defaultList() throws {
        let rt = try runtime()
        for key in ["pulse", "ping", "tab-toggle"] { #expect(rt.find(key) != nil) }
        checkIdle(rt, startingAt: 0, maxFrames: 10)
    }

    #if !RunePsychoScriptRuntimeOnly
    @Test func compileAndRunSourceFreePanel() throws {
        let source = PanelState.sources()
        var packaged = Sources()
        for path in source.paths {
            let text = try #require(source.get(path))
            packaged.insertPSBC(path, try precompileModuleStripped(path, text))
        }
        let rt = try runtime(props: true, sources: packaged)
        for key in ["props-grid", "flying-card", "scroll-demo"] {
            #expect(rt.presented(key) != nil)
        }
        checkIdle(rt, startingAt: 0)
    }
    #endif

    @Test func propertiesAndMatchedHandover() throws {
        let rt = try runtime(props: true)
        for key in ["props-grid", "clamped-copy", "tilted-tile", "clipped-box", "raised-badge",
                    "demo-tablist", "flying-card", "pct-fill", "role-slider", "card-scroll-motion",
                    "reduced-motion-readout", "scroll-readout", "scroll-progress", "scroll-demo"] {
            #expect(rt.presented(key) != nil, "showcase missing \(key)")
        }
        let point = try #require(rt.find("flying-card"))
        rt.pointerDown(at: point, at: 0.001)
        rt.pointerUp(at: point, at: 0.002)
        _ = rt.frame(at: 0.016)
        #expect(!rt.matchedHandovers().isEmpty)
        checkIdle(rt, startingAt: 0.016)
    }

    @Test func scrollAndReducedMotionReadouts() throws {
        let rt = try runtime(props: true)
        _ = rt.frame(at: 0.016)
        func label() -> String? { rt.elements().first { $0.key == "reduced-motion-readout" }?.label }
        #expect(label() == "reducedMotion off")
        rt.update(at: 0.032) { _, tx in tx.scrollToY("scroll-demo", 40) }
        _ = rt.frame(at: 0.032)
        _ = rt.frame(at: 0.048)
        let readout = try #require(rt.elements().first { $0.key == "scroll-readout" }?.text)
        #expect(readout.hasPrefix("40 / "))
        rt.setSystemReducedMotion(true)
        _ = rt.frame(at: 0.064)
        #expect(label() == "reducedMotion on")
        checkIdle(rt, startingAt: 0.064)
    }

    @Test func benchmarkChecks() {
        // The VM meters thread CPU. Leave room for other test workers inside the
        // 500 ms wall-clock check. The benchmark uses the default 250 ms budget.
        let checks = PanelCheck.run(watchdogLimit: .milliseconds(25))
        #expect(checks.count == 6)
        for check in checks { #expect(check.ok, "\(check.name) failed (\(check.detail))") }
    }
}
