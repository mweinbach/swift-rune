import Foundation
import Testing
@testable import Rune

@Suite("Playground HTML export", .serialized)
struct PlaygroundHTMLTests {
    private func demo() -> App<String> {
        let badge = Story(path: "Cards/Badge", { "" }, { name, _ in
            el().key("badge-root").wFull().hFull().child(text(name).key("badge-label"))
        })
        .variant("Solid") { s, _ in s = "badge solid" }
        .variant("Outline") { s, _ in s = "badge outline" }
        let triggered = Story(path: "Cards/Trigger", { "before trigger" }, { name, _ in
            el().key("trig-root").wFull().hFull().child(text(name).key("trig-label"))
        }).trigger("r", "Ready") { s, _ in s = "triggered ready" }
        let size = Story(path: "Layout/Box", { () }, { _, cx in
            let (width, height) = cx.windowSize()
            return el().key("size-root").wFull().hFull().child(text("\(Int(width.rounded()))x\(Int(height.rounded()))").key("size-label"))
        }).stage(.fill)
        let pg = PlaygroundHost<String>().enabled(true).bar(true)
            .variant("Banner", name: "Compact") { s, _ in s = "banner compact" }
            .variant("Banner", name: "Wide") { s, _ in s = "banner wide" }
            .story(badge).story(triggered).story(size)
            .page("Pages/Live") { state, _ in
                el().key("page-root").wFull().hFull().child(text("live:\(state)").key("page-label"))
            }
        return App<String>("demo", size: Vec2(240, 120), init: { "default main view" }) { name, cx in
            let width: Float = cx.windowSize().0 >= 640 ? 200 : 100
            return el().key("root").wFull().hFull()
                .child(el().key("box").w(width).h(20))
                .child(text(name).key("label").testId("title"))
        }.scene("Scenes/Banner") { s, _ in s = "banner base" }.playground(pg)
    }

    private func export<S>(_ app: App<S>, _ flags: [String]) throws -> String {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rune-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("page.html")
        let args = try ToolingArgs.parseChecked(["--html", url.path] + flags)
        _ = try HeadlessRunner.run(app, args: args)
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test func onlyTheStageIsExported() throws {
        let app = demo()
        let plain = try export(app, [])
        #expect(plain.contains("default main view") && !plain.contains("Playground") && !plain.contains("banner"))
        let scene = try export(app, ["--playground", "Scenes/Banner"])
        #expect(scene.contains("banner compact") && !scene.contains("banner wide") && !scene.contains("default main view"))
        #expect(!scene.contains("Badge") && !scene.contains("Wide"))
        for variant in ["Wide", "2"] {
            let html = try export(app, ["--playground", "Banner", "--variant", variant])
            #expect(html.contains("banner wide") && !html.contains("banner compact"))
        }
        let own = try export(app, ["--playground", "Cards/Badge", "--variant", "Outline"])
        #expect(own.contains("badge outline") && !own.contains("badge solid") && !own.contains("default main view"))
        let bare = try export(app, ["--playground"])
        #expect(bare.contains("banner compact") && !bare.contains("default main view"))
        let trigger = try export(app, ["--playground", "Cards/Trigger"])
        #expect(trigger.contains("triggered ready") && !trigger.contains("before trigger"))
        let live = try export(app, ["--scene", "Scenes/Banner", "--playground", "Pages/Live"])
        #expect(live.contains("live:banner base"))
    }

    @Test func stageWindowSizeReadSettlesAgainstItsOwnViewport() throws {
        let app = demo()
        let spec = app.intoSpec()
        let runtime = Runtime<String>(state: spec.makeState(), viewport: spec.size, pixelScale: 2, view: spec.view)
        try PlaygroundAttach.attach(runtime: runtime, host: app.playgroundHost, scenes: spec.scenes,
                                    sceneOrder: spec.sceneOrder, makeState: spec.makePlaygroundState,
                                    open: "Scenes/Banner", openRequested: true, variant: nil, stageSize: spec.size)
        for size in [Vec2(240, 120), Vec2(720, 120)] {
            let viewport = try #require(runtime.windowSizeForStage(size))
            runtime.setViewport(viewport, pixelScale: 2)
            runtime.markNeedsCommit(settle: true)
            _ = runtime.frame(at: 0)
            runtime.markNeedsCommit(settle: true)
            _ = runtime.frame(at: 0)
            #expect(!runtime.hasPendingCommit)
            let rect = try #require(runtime.element(byKey: "box")?.rect)
            #expect(rect[2] == (size.x >= 640 ? 200 : 100))
        }
    }

    @Test func responsiveBreakpointsUseStageWidth() throws {
        let app = demo()
        let page = try export(app, ["--playground", "Banner", "--html-widths", "640,320,640"])
        #expect(page.contains("width:100px"))
        #expect(page.contains("@media (min-width:640px)") && page.contains("width:200px"))
        for (flag, size) in [("--stage", "420x310"), ("--size", "120x90")] {
            let html = try export(app, ["--playground", "Layout/Box", flag, size])
            #expect(html.contains(size))
        }
    }

    @Test func missingPlaygroundsStoriesAndVariantsFail() throws {
        let app = demo()
        #expect(throws: (any Error).self) { try export(app, ["--playground", "Missing"]) }
        #expect(throws: (any Error).self) { try export(app, ["--playground", "Banner", "--variant", "Missing"]) }
        let disabled = app.playground(PlaygroundHost<String>().enabled(false))
        #expect(throws: (any Error).self) { try export(disabled, ["--playground", "Banner"]) }
    }

    @Test func scrollHeightAndFillSpacers() throws {
        let scroll = Story(path: "Pages/Scroll", { () }, { _, _ in
            col().key("scroll-root").wFull().child(text("Long page").key("scroll-txt"))
        }).stage(.scroll)
        let fill = Story(path: "Pages/Fill", { () }, { _, _ in
            row().key("fill-root").wFull().hFull()
                .child(el().key("slot").w(180).hFull().inert())
                .child(col().key("main").grow(1).hFull().child(text("Filled stage")))
        }).stage(.fill)
        let pg = PlaygroundHost<Void>().enabled(true).story(scroll).story(fill)
        let app = App<Void>("pg", size: Vec2(640, 480), init: { () }, view: { _, _ in el() }).playground(pg)
        let filled = try export(app, ["--playground", "Pages/Fill", "--stage", "640x480"])
        #expect(filled.contains("height:480px") && filled.contains("width:180px"))
        let scrolling = try export(app, ["--playground", "Pages/Scroll", "--stage", "640x480"])
        #expect(scrolling.contains("Long page") && !scrolling.contains("height:480px"))
    }
}
