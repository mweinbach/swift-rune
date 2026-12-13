import Foundation
import Testing
@testable import Rune

@Suite(.serialized)
struct WebViewportKeyboardTests {
    private func sample(_ height: Float, width: Float = 390, large: Float? = nil,
                        touch: Bool = true, focused: Bool = true) -> WebViewportSample {
        WebViewportSample(layout: Vec2(width, height), largeHeight: large ?? height,
                          visual: (0, height, height), embedded: false, hoverNone: touch, textFocused: focused)
    }

    @Test func desktopBrowserChromeAndSplitScreenDoNotLatch() {
        var keyboard = WebViewportKeyboard.unset
        let normal = WebViewportResolution()
        #expect(keyboard.step(sample(900, width: 1280, touch: false, focused: false)) == normal)
        #expect(keyboard.step(sample(480, width: 1280, touch: false)) == normal)
        #expect(keyboard == .baseline(Vec2(1280, 480)))
        #expect(keyboard.step(sample(844, focused: false)) == normal)
        #expect(keyboard.step(sample(780, large: 844, focused: false)) == normal)
        #expect(keyboard.step(sample(422, focused: false)) == normal)
        #expect(keyboard == .baseline(Vec2(390, 422)))
        _ = keyboard.step(sample(844, focused: false))
        let early = keyboard.step(sample(460, large: 844, focused: false))
        #expect(early.keyboardResizes && early.keyboardInset == 0)
        #expect(early.unoccluded == Vec2(390, 844))
    }

    @Test func animationKeepsOriginalBaselineAndPinchKeepsZeroInset() {
        var keyboard = WebViewportKeyboard.unset
        _ = keyboard.step(sample(780, large: 844, focused: false))
        #expect(keyboard.step(sample(720)) == WebViewportResolution())
        #expect(keyboard == .opening(Vec2(390, 780), lastHeight: 720))
        for height: Float in [660, 460, 410, 520] {
            let resolution = keyboard.step(sample(height))
            #expect(resolution.unoccluded == Vec2(390, 780))
            #expect(resolution.keyboardResizes && resolution.keyboardInset == 0)
            #expect(resolution.visualViewportY == nil)
        }
        var pinch = sample(460)
        pinch.visual = nil
        let zoomed = keyboard.step(pinch)
        #expect(zoomed.unoccluded == Vec2(390, 780))
        #expect(zoomed.keyboardResizes && zoomed.keyboardInset == 0)
        #expect(keyboard.step(sample(720, large: 844)) == WebViewportResolution())
        #expect(keyboard == .baseline(Vec2(390, 720)))
    }

    @Test func aLateLargeHeightSampleReleasesAnUnfocusedSplitScreenResize() {
        var keyboard = WebViewportKeyboard.unset
        _ = keyboard.step(sample(800, focused: false))
        let early = keyboard.step(sample(490, large: 800, focused: false))
        #expect(early.keyboardResizes)
        let split = keyboard.step(sample(490, large: 490, focused: false))
        #expect(!split.keyboardResizes && split.unoccluded == nil)
        #expect(keyboard == .baseline(Vec2(390, 490)))

        _ = keyboard.step(sample(800, focused: false))
        _ = keyboard.step(sample(490, large: 800, focused: false))
        _ = keyboard.step(sample(490, large: 490, focused: true))
        let focusedResize = keyboard.step(sample(480, large: 480, focused: false))
        #expect(focusedResize.unoccluded == Vec2(390, 800))
    }

    @Test func caretFollowsActualMobileShrinkAndIgnoresDuplicateFramesAndDismissal() {
        var keyboard = WebViewportKeyboard.unset
        var inset: Float = 0
        func follow(_ value: WebViewportSample) -> Bool {
            let before = keyboard
            let resolution = keyboard.step(value)
            defer { inset = resolution.keyboardInset }
            return keyboard.followCaret(after: before, sample: value, inset: resolution.keyboardInset, previousInset: inset)
        }
        #expect(!follow(sample(800)))
        #expect(follow(sample(760)))
        #expect(!follow(sample(760)))
        #expect(follow(sample(700)))
        #expect(!follow(sample(700)))
        #expect(follow(sample(500)))
        #expect(!follow(sample(640)))
        #expect(keyboard.followCaretOnResize(from: 700, to: 500, embedded: false, hoverNone: true, textFocused: true))
        #expect(!keyboard.followCaretOnResize(from: 700, to: 500, embedded: true, hoverNone: true, textFocused: true))
        #expect(!follow(sample(800)))
        var overlay = sample(800)
        overlay.visual = (0, 500, 800)
        #expect(follow(overlay))
        overlay.visual = (10, 500, 800)
        #expect(!follow(overlay))
        overlay.visual = (10, 610, 800)
        #expect(!follow(overlay))
        overlay.visual = (0, 300, 800)
        overlay.hoverNone = false
        #expect(!follow(overlay))
        overlay.hoverNone = true
        overlay.textFocused = false
        overlay.visual = (0, 200, 800)
        #expect(!follow(overlay))
    }

    @Test @MainActor func dismissOnDragDropsTheFieldImmediatelyAndUsesBrowserInsets() {
        struct Model { var text = TextEdit("Hello") }
        let spec = AppSpec<Model>(title: "Form", size: Vec2(390, 800), state: Model()) { _, _ in
            let list: El<Model> = col().key("list").size(390, 430).scrollY().keyboardDismissMode(.onDrag)
                .child(el().size(390, 1200))
            return col().sizeFull().child(list).child(textInput(key: "field", \.text).size(390, 50))
        }
        let host = WebAppHost(spec: spec)
        let runtime = host.runtime
        _ = runtime.frame(at: 0)
        runtime.update { _, tx in tx.focus("field") }
        _ = host.setVisualViewport([0, 500, 800])
        _ = runtime.frame(at: 0.01)
        host.syncField(activate: true)
        #expect(host.fieldMirror != nil)
        var dismissals = 0
        host.onFieldChange = { field, activate in
            if field == nil && !activate { dismissals += 1 }
        }
        runtime.touchDown(id: 1, at: Vec2(100, 200), time: 0.02)
        runtime.touchMove(id: 1, at: Vec2(100, 230), time: 0.04)
        host.syncField(activate: false)
        #expect(dismissals == 1 && host.fieldMirror == nil)
        #expect(!runtime.keyboardDismissRequested() && !runtime.keyboardInsetAnimating())
        #expect(runtime.keyboardInset() == 300)
        _ = runtime.frame(at: 0.06)
        _ = host.setVisualViewport([0, 690, 800])
        #expect(runtime.keyboardInset() == 110)
        runtime.touchUp(id: 1, at: Vec2(100, 230), time: 0.08)
        _ = host.setVisualViewport([0, 800, 800])
        #expect(runtime.keyboardInset() == 0 && runtime.focusedKey == nil)
    }

    @Test func rotationPointerChangesAndEmbeddedViewsClearResizedState() {
        var keyboard = WebViewportKeyboard.unset
        _ = keyboard.step(sample(780))
        _ = keyboard.step(sample(460))
        let stillOpen = keyboard.onSurfaceResize(Vec2(390, 410))
        let invalid = keyboard.onSurfaceResize(Vec2(.nan, 390))
        let rotation = keyboard.onSurfaceResize(Vec2(780, 390))
        let repeated = keyboard.onSurfaceResize(Vec2(780, 390))
        #expect(!stillOpen && !invalid && rotation && !repeated)
        #expect(keyboard.step(sample(220, width: 780)).keyboardResizes)
        #expect(keyboard.step(sample(780)) == WebViewportResolution())
        _ = keyboard.step(sample(460))
        let reset = keyboard.resetForHover()
        let again = keyboard.resetForHover()
        #expect(reset && !again)
        var embedded = sample(699)
        embedded.visual = (0, 362, 699)
        embedded.embedded = true
        #expect(keyboard.step(embedded) == WebViewportResolution())
        #expect(keyboard == .unset)
        #expect(keyboard.step(sample(699, width: .nan)) == WebViewportResolution())
        #expect(keyboard == .unset)
        #expect(WebMath.parseVisualViewport([0, .infinity, 699]) == nil)
        #expect(WebMath.parseVisualViewport([20, 10, 699]) == nil)
    }

    @Test @MainActor func browserPanOverlayPinchAndLegacyResizeReachTheRuntime() {
        let spec = AppSpec<Void>(title: "Overlay", size: Vec2(390, 699), state: ()) { _, cx in
            let rect = cx.visibleViewport()
            return el().key("viewport").w(rect.z).h(rect.w)
        }
        let host = WebAppHost(spec: spec)
        let session = WebBrowserSession(host)
        let rt = host.runtime
        _ = rt.frame(at: 0)
        func send(_ json: String, at time: Double) {
            _ = session.send(Data(json.utf8), at: time)
            _ = rt.frame(at: time)
        }
        send(#"{"kind":"visualViewport","x":0,"y":389,"dy":699,"h":844}"#, at: 0.02)
        #expect(rt.keyboardInset() == 310)
        #expect(rt.cxViewportMetrics().visible == [0, 0, 390, 389])
        send(#"{"kind":"viewport","visual":[0,362,699],"h":844}"#, at: 0.04)
        #expect(rt.keyboardInset() == 337)
        #expect(rt.cxViewportMetrics().visible == [0, 0, 390, 362])
        send(#"{"kind":"visualViewport","x":24,"y":386,"dy":699,"h":844}"#, at: 0.06)
        #expect(rt.keyboardInset() == 313)
        #expect(rt.cxViewportMetrics().visible == [0, 24, 390, 362])
        send(#"{"kind":"resize","x":390,"y":699,"scale":2}"#, at: 0.08)
        #expect(rt.keyboardInset() == 313)
        send(#"{"kind":"visualViewport","x":40,"y":386,"dy":699,"h":844}"#, at: 0.10)
        #expect(rt.keyboardInset() == 313)
        #expect(rt.cxViewportMetrics().visible == [0, 40, 390, 346])
        #expect(rt.cxViewportMetrics().unoccluded == Vec2(390, 699))
        #expect(!rt.cxViewportMetrics().keyboardResizes)
        send(#"{"kind":"visualViewport","h":844}"#, at: 0.12)
        #expect(rt.keyboardInset() == 0)
        #expect(rt.cxViewportMetrics().visible == [0, 0, 390, 699])
        send(#"{"kind":"visualViewport","x":0,"y":362,"dy":699,"h":844}"#, at: 0.14)
        #expect(rt.keyboardInset() == 337)
        send(#"{"kind":"visualViewport","x":0,"y":699,"dy":699,"h":844}"#, at: 0.16)
        #expect(rt.keyboardInset() == 0)
        #expect(rt.visualViewportY == nil)
    }

    @Test @MainActor func resizedKeyboardDoesNotApplyPaddingTwiceAndHoverClearsIt() {
        let spec = AppSpec<Void>(title: "Resize", size: Vec2(390, 780), state: ()) { _, cx in
            el().key(cx.keyboardResizesViewport() ? "resized" : "overlay").w(1).h(1)
        }
        let host = WebAppHost(spec: spec)
        let session = WebBrowserSession(host)
        let rt = host.runtime
        _ = rt.frame(at: 0)
        _ = session.send(Data(#"{"kind":"init","hover":false,"coarse":true,"visual":[0,780,780],"h":844}"#.utf8), at: 0.02)
        _ = session.send(Data(#"{"kind":"resize","x":390,"y":460,"scale":2,"visual":[0,460,460],"h":844}"#.utf8), at: 0.04)
        _ = rt.frame(at: 0.04)
        #expect(rt.keyboardInset() == 0)
        #expect(rt.cxViewportMetrics().visible == [0, 0, 390, 460])
        #expect(rt.cxViewportMetrics().unoccluded == Vec2(390, 780))
        #expect(rt.cxViewportMetrics().keyboardResizes)
        #expect(rt.elements().contains { $0.key == "resized" })
        _ = host.handlePrimaryPointer(hover: true, coarse: false)
        _ = rt.frame(at: 0.06)
        #expect(!rt.cxViewportMetrics().keyboardResizes)
        #expect(rt.cxViewportMetrics().unoccluded == Vec2(390, 460))
        #expect(rt.elements().contains { $0.key == "overlay" })

        let embedded = WebAppHost(spec: spec, config: .init(canvasId: "form"))
        _ = embedded.setVisualViewport([10, 245, 780], largeHeight: 844)
        #expect(embedded.runtime.keyboardInset() == 0)
        #expect(embedded.runtime.visualViewportY == nil)
        #expect(embedded.visualViewport?.top == 10)
    }
}

extension WebViewportKeyboardTests {
    @Test func pinchScaleRemovesPanAndRubberBandWhileRetainingKeyboardHeight() {
        #expect(WebVisualViewport([30, 430, 800, 2]) == nil)
        #expect(WebVisualViewport([120, 519.75, 800, 2]) == nil)
        #expect(WebVisualViewport([0, 900, 800, 1.01])?.bottom == 800)
        #expect(WebVisualViewport([0, 300, 800, 1.01])?.zoomed == false)
        for top: Float in [0, 12, 190, 750] {
            let visible = WebVisualViewport([top, top + 260, 800, 2])
            #expect(visible?.zoomed == true)
            #expect(visible?.top == 0 && visible?.bottom == 520)
            var k = WebViewportKeyboard.unset
            let result = k.step(.init(layout: Vec2(390, 800), largeHeight: 800, visual: visible?.band,
                                      embedded: false, hoverNone: true, textFocused: true))
            #expect(result.keyboardInset == 280)
            #expect(result.visualViewportY == 0...520)
        }
        for invalid: Float in [0, -1, .nan, .infinity, .greatestFiniteMagnitude] {
            #expect(WebVisualViewport([0, 260, 800, invalid]) == nil)
        }
    }

    @Test @MainActor func handoverUpdatesKindButLeavesHostTierUnclassified() throws {
        let app = App(title: "Switch", state: 0) { _, _ in el() }.cpuFirst(.gpu)
        let host = WebAppHost(app: app, viewport: Vec2(120, 80))
        _ = try host.renderGPUFrame(at: 0, stagingCPU: true)
        #expect(host.runtime.rendererKind() == .cpu)
        _ = try host.renderGPUFrame(at: 0.1)
        #expect(host.runtime.rendererKind() == .gpu)
        #expect(host.runtime.renderTier() == nil)
        host.notifyGpuFallback(stage: .deviceLost, reason: "lost")
        #expect(host.runtime.rendererKind() == .cpu)
    }
}
