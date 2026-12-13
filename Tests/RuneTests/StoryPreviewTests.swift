import Foundation
import Testing
@testable import Rune

struct StoryPreviewTests {
    private struct Form {
        var label = "before"
        var plain: TextEdit
        var secret: TextEdit
        init(_ value: String = "EDITED_PRIVATE") {
            plain = TextEdit(value)
            secret = TextEdit("SECRET_DRAFT")
            secret.isSecure = true
        }
    }

    private func form() -> App<Form> {
        App(title: "preview", size: Vec2(320, 200), state: Form()) { state, cx in
            let root: El<Form> = col().key("root").wFull()
                .child(text(state.label))
                .child(textInput(key: "plain", \Form.plain).singleLine().w(120))
                .child(textInput(key: "secret", \Form.secret).singleLine().w(120))
            return cx.viewport.x >= 900 ? root.child(text("desktop-only-sidebar")) : root
        }.scene("after") { state, _ in state.label = "after" }
    }

    @Test func captureAppUsesScenesDeduplicatesAndReportsOmissions() throws {
        let widths: [UInt32] = [320, 480, 640, 768, 960, 1120, 1280]
        let head = try StoryPreview.captureApp(form(), scene: "after", widths: Array(widths.reversed()) + [320])
        #expect(head.viewports.map(\.widthPx) == widths)
        for vp in head.viewports {
            #expect(vp.heightPx == 200)
            #expect(vp.html.contains("after"))
            #expect(!vp.html.contains("EDITED_PRIVATE") && !vp.html.contains("SECRET_DRAFT"))
            #expect(vp.css.contains("--rune-sans:") && vp.css.contains("body{margin:0}"))
            #expect(vp.omittedInputNodes == 1)
            #expect(vp.omittedSecureNodes == 1)
            #expect(vp.html.contains("desktop-only-sidebar") == (vp.widthPx >= 900))
        }
        let base = try StoryPreview.captureApp(form(), widths: [320])
        var options = StoryPreview.CaptureOptions(story: "layout/responsive-sidebar")
        options.widths = widths
        let bundle = try StoryPreview.buildStoryBundle(options: options, head: head, baseline: base)
        #expect(bundle.manifest.viewportWidths == widths)
        #expect(bundle.manifest.diff.changedViewports == 1)
        #expect(bundle.manifest.viewports.first?.omittedInputNodes == 1)
        #expect(bundle.manifest.viewports.first?.omittedSecureNodes == 1)
        #expect(bundle.manifest.scenario.fixtureID == "layout-responsive-sidebar")
    }

    @Test func fixedAndContentSizedWindowsRetainSpacers() throws {
        let app = App(title: "desktop", size: Vec2(960, 720), state: ()) { _, _ in
            row().key("root").sizeFull()
                .child(el().key("sidebar-slot").w(240).hFull().inert())
                .child(col().key("main-panel").grow().hFull().child(text("Desktop panel")))
        }
        let window = try StoryPreview.captureApp(app, widths: [960, 1280])
        for vp in window.viewports {
            #expect(vp.css.contains("height:720px"))
            #expect(vp.css.contains("width:240px"))
            #expect(vp.css.contains("pointer-events:none"))
            let spacer = try #require(vp.html.range(of: "aria-hidden=\"true\""))
            let panel = try #require(vp.html.range(of: "Desktop panel"))
            #expect(spacer.lowerBound < panel.lowerBound)
        }
        let fitted = try StoryPreview.captureApp(app.fitContentHeight())
        #expect(fitted.viewports[0].widthPx == 960)
        #expect(!fitted.viewports[0].css.contains("height:720px"))
        #expect(throws: ToolingHTML.ExportError.self) { try StoryPreview.captureApp(app, scene: "missing") }
        #expect(throws: (any Error).self) { try StoryPreview.captureApp(app, widths: [0]) }
        #expect(throws: (any Error).self) { try StoryPreview.captureApp(app, scale: .nan) }
    }

    @Test func ordinaryFieldKeepsOnlyPublicBoxAcrossSecretAndDraftChanges() throws {
        func snapshot(_ value: String) -> (nodes: [ExportNode], input: Int, secure: Int) {
            let runtime = Runtime<Form>(state: Form(value), viewport: Vec2(540, 300)) { _, _ in
                var root: El<Form> = col().key("root").wFull()
                let field = textInput(key: "field", \Form.plain).w(200).h(40).p(6).rounded(8)
                    .label("PRIVATE_LABEL").testId("PRIVATE_ID").placeholder("PRIVATE_HINT")
                root = root.child(text("above").key("above")).child(field).child(text("below").key("below"))
                root = root.child(textInput(key: "auto", \Form.plain).lineHeight(20).p(7))
                root = root.child(textInput(key: "cap", \Form.plain).lineHeight(20).maxH(12))
                root = root.child(textInput(key: "zero", \Form.plain).lineHeight(20).minH(0))
                root = root.child(textInput(key: "secret", \Form.secret))
                root = root.child(col().secure().child(text("PRIVATE_CHILD")).child(textInput(key: "nested", \Form.plain)))
                return root
            }
            ToolingHTML.settle(runtime)
            let result = runtime.exportHTMLSnapshot()
            return (result.nodes, result.omittedInputNodes, result.omittedSecureNodes)
        }
        let base = snapshot("")
        let filled = snapshot(String(repeating: "PRIVATE_VALUE", count: 40))
        #expect(base.nodes == filled.nodes)
        #expect(base.input == 4 && base.secure == 2)
        let field = try #require(base.nodes.first { $0.path.hasSuffix("/@field") })
        #expect(field.tag == "div" && field.attrs == " aria-hidden=\"true\"")
        #expect(field.width == 0 && !field.text && field.inner.isEmpty)
        #expect(field.decls.contains(.init("width", "200px")) && field.decls.contains(.init("height", "40px")))
        #expect(!field.decls.contains { $0.property == "min-height" })
        for (key, height) in [("auto", "34px"), ("cap", "12px"), ("zero", "0")] {
            let node = try #require(base.nodes.first { $0.path.hasSuffix("/@\(key)") })
            #expect(node.decls.filter { $0.property == "min-height" }.map(\.value) == [height])
        }
        let (body, css) = HTMLPageExporter.page([(540, filled.nodes)])
        #expect(!(body + css).contains("PRIVATE_"))
        #expect(!(body + css).contains("SECRET_DRAFT"))
    }
}
