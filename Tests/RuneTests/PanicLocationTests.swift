import Testing
@testable import Rune

@Suite("Panic location and receiver metadata")
struct PanicLocationTests {
    @Test func failedOpenFilesAnswerDoesNotPublishStateOrRetainTheRequest() throws {
        let rt = Runtime(state: 1, viewport: Vec2(200, 90)) { _, _ in el() }
        rt.windowKey = "import"
        rt.configurePanicRecovery(.init().capturePanicLocation(true).recoverPanics(true))
        _ = rt.frame(at: 0)
        rt.update(at: 0.1) { _, tx in
            tx.openFiles { (state: inout Int, _, tx) in
                state = 42
                tx.setDocumentEdited(true)
                tx.reportPanic("picker failed", file: "Picker.swift", line: 22, column: 5)
            }
        }
        let id = try #require(rt.takeOpenFiles().first?.id)
        #expect(rt.resolveOpenFiles(id, result: .success(["/tmp/a"]), at: 0.2))
        #expect(!rt.resolveOpenFiles(id, result: .success(nil), at: 0.3))
        #expect(rt.state == 1)
        #expect(!rt.hasOpenFilesDialog())
        #expect(rt.takeDocumentEdited() == nil)
        #expect(rt.panicReport?.location == "Picker.swift:22:5")
        #expect(rt.panicReport?.context == "window=import")
        #expect(!runePanicIsRecoverable)
    }

    @Test func scopeCaptureIsOptInAndIndependentOfRecovery() {
        let rt = Runtime(state: (), viewport: Vec2(200, 90), pixelScale: 1) { _, cx in
            cx.reportPanic("view error", file: "Pane.swift", line: 17, column: 4)
            return el()
        }
        rt.windowKey = "editor"
        rt.recoverPanics(true)
        _ = rt.frame(at: 0)
        #expect(rt.panicReport?.location == nil)
        #expect(rt.panicReport?.context == "window=editor")
        #expect(rt.panicReport?.details == "[view] view error (window=editor)")
        rt.capturePanicLocation(true)
        rt.recoverPanic(at: 1)
        _ = rt.frame(at: 1)
        #expect(rt.panicReport?.location == "Pane.swift:17:4")
        #expect(rt.panicReport?.details == "[view] view error (window=editor) at Pane.swift:17:4 (repeated 2x)")
        #expect(!runePanicIsRecoverable)
    }

    @Test func nestedWindowsKeepTheirOwnSources() {
        let inner = Runtime(state: (), viewport: Vec2(100, 70), pixelScale: 1) { _, _ in
            runePanic("child", file: "Child.swift", line: 1, column: 2)
            return el()
        }
        inner.recoverPanics(true)
        let outer = Runtime(state: (), viewport: Vec2(100, 70), pixelScale: 1) { _, _ in
            runePanic("outer", file: "Outer.swift", line: 3, column: 4)
            _ = inner.frame(at: 0)
            return el()
        }
        outer.capturePanicLocation(true)
        #expect(!outer.recoversPanics)
        outer.recoverPanics(true)
        _ = outer.frame(at: 0)
        #expect(outer.panicReport?.location == "Outer.swift:3:4")
        #expect(inner.panicReport?.message == "child")
        #expect(inner.panicReport?.location == nil)
    }

    @Test func receiverContextAndSourceSurviveStageCleanup() throws {
        let rt = Runtime(state: (), viewport: Vec2(200, 90), pixelScale: 1) { _, _ in
            col().sizeFull().child(el().key("save-btn").size(100, 48).onPress { _, tx in
                tx.reportPanic("write failed", file: "Save.swift", line: 7, column: 9)
                tx.reportPanic("secondary", file: "Discard.swift", line: 8, column: 10)
            })
        }
        rt.windowKey = "editor"
        rt.configurePanicRecovery(.init().capturePanicLocation(true).recoverPanics(true))
        _ = rt.frame(at: 0)
        let path = try #require(rt.element(byKey: "save-btn")?.path)
        rt.pointerDown(at: Vec2(10, 10), at: 0.1)
        rt.pointerUp(at: Vec2(10, 10), at: 0.2)
        _ = rt.frame(at: 0.2)
        let report = try #require(rt.panicReport)
        #expect(report.message == "write failed")
        #expect(report.context == "window=editor, element=\(path)")
        #expect(report.location == "Save.swift:7:9")
        #expect(report.details == "[handler] write failed (window=editor, element=\(path)) at Save.swift:7:9")
    }

    @Test func thrownErrorDoesNotAttributeTheLibraryCatchSite() throws {
        enum Problem: Error { case failed }
        let rt = Runtime(state: (), viewport: Vec2(200, 90), pixelScale: 1) { _, _ in el() }
        rt.capturePanicLocation(true)
        rt.recoverPanics(true)
        try rt.tryUpdate { _, _ in throw Problem.failed }
        #expect(rt.panicReport?.message == "failed")
        #expect(rt.panicReport?.location == nil)
    }

    @Test func sourceAndContextNormalization() {
        #expect(formatPanicContext(windowKey: "main", element: nil) == nil)
        #expect(formatPanicContext(windowKey: "", element: "save") == "element=save")
        #expect(formatPanicContext(windowKey: "dialog", element: "save") == "window=dialog, element=save")
        let empty = PanicReport(phase: .poll, message: "err", count: 1, isRepeat: false, clock: 1,
                                location: "", context: "")
        #expect(empty.details == "[poll] err")
        #expect(empty.location == nil && empty.context == nil)
        #expect(MemoryLayout<PanicReport>.stride <= 32)
    }
}
