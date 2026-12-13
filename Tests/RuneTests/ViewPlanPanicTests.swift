import Testing
import RuneMotion
@testable import Rune

@Suite("Location and element attribution during partial view updates")
struct ViewPlanPanicTests {
    @Test(arguments: [false, true])
    func recoveredRemountReportsTheVirtualHost(capture: Bool) throws {
        let rt = Runtime(state: (), viewport: Vec2(240, 140), pixelScale: 1) { _, _ in
            col().sizeFull().key("scroll").scrollY().child(
                col().key("rows").wFull().growth()
                    .virtualRows(count: 500, estimatedRowHeight: 20, key: { _, i in "r\(i)" }) { _, i in
                        if i >= 80 {
                            runePanic("row", file: "Rows.swift", line: 81, column: 7)
                        }
                        return el().wFull().h(20)
                    })
        }
        rt.windowKey = "tasks"
        rt.configurePanicRecovery(.init().capturePanicLocation(capture).recoverPanics(true))
        _ = rt.frame(at: 0)
        let path = try #require(rt.element(byKey: "rows")?.path)
        rt.wheelXY(100, 80, dx: 0, dy: -3_000, at: 1)
        _ = rt.frame(at: 1)
        let report = try #require(rt.panicReport)
        #expect(report.phase == .view)
        #expect(report.message == "row")
        #expect(report.location == (capture ? "Rows.swift:81:7" : nil))
        #expect(report.context == "window=tasks, element=\(path)")
    }

    @Test func retainedFailureUsesTheSplicedRegionAndClearsOnRecovery() throws {
        struct Model {
            var bad = false
            let region = RetainedRegion()
        }
        let rt = Runtime(state: Model(), viewport: Vec2(240, 100), pixelScale: 1) { state, _ in
            col().key("root").sizeFull().child(
                state.region.view("status") { (s: Model, cx: inout Cx<Model>) in
                    if s.bad { cx.reportPanic("status", file: "Status.swift", line: 7, column: 1) }
                    return text("status").key("title").size(100, 24)
                }.size(140, 40))
        }
        rt.configurePanicRecovery(.init().capturePanicLocation(true).recoverPanics(true))
        _ = rt.frame(at: 0)
        let path = try #require(rt.element(byKey: "status")?.path)
        rt.updateRetained(at: 0.1) { state, tx in
            state.bad = true
            state.region.invalidate()
            tx.instant()
        }
        #expect(rt.nextCommitKind() == .retained)
        _ = rt.frame(at: 0.1)
        let report = try #require(rt.panicReport)
        #expect(report.message == "status")
        #expect(report.location == "Status.swift:7:1")
        #expect(report.context == "element=\(path)")
        rt.update(at: 0.2) { state, _ in state.bad = false }
        rt.recoverPanic(at: 0.2)
        _ = rt.frame(at: 0.2)
        #expect(rt.panicReport == nil)
        #expect(rt.element(byKey: "title")?.text == "status")
    }
}
