import Foundation
import Testing
@testable import Rune

@Suite("Playground stage dimensions")
struct PlaygroundStageSizingTests {
    @Test func stageDimensionsAcrossLayouts() throws {
        typealias C = PlaygroundConst
        let cases: [(Vec2?, PlaygroundStageLayout, Vec2, Vec2)] = [
            (nil, .fill, Vec2(840, 900), Vec2(C.sidebar, C.side)),
            (nil, .fill, Vec2(1340, 1520), Vec2(C.sidebar, C.side)),
            (Vec2(240, 310), .fill, Vec2(840, 900), Vec2(240, 310)),
            (Vec2(900, 999), .fill, Vec2(320, 240), Vec2(C.sidebarMax, C.sideMax)),
            (Vec2(50, 40), .fill, Vec2(320, 240), Vec2(C.sidebarMin, C.sideMin)),
            (Vec2(240, 310), .fill, Vec2(120, 160), Vec2(C.sidebarMin, C.sideMin)),
            (Vec2(220, 280), .center, Vec2(420, 310), Vec2(220, 280)),
            (Vec2(220, 280), .scroll, Vec2(500, 400), Vec2(220, 280)),
        ]
        for (saved, layout, stage, columns) in cases {
            var seen = Vec2.zero
            let story = Story(path: "Sheet/Pane", { () }, { _, cx in
                let size = cx.windowSize()
                seen = Vec2(size.0, size.1)
                return el().key("pane").wFull().hFull()
            }).stage(layout)
            let pg = PlaygroundHost<Void>().enabled(true).story(story)
            if let saved { _ = pg.widths(load: { (saved.x, saved.y) }, save: { _, _ in }) }
            let app = App<Void>("stage", size: Vec2(640, 480), init: { () }, view: { _, _ in el() }).playground(pg)
            let rt = app.headlessRuntime(size: Vec2(640, 480), env: Env(systemDark: false, scale: 1))
            let size = try #require(rt.windowSizeForStage(stage))
            #expect(size == Vec2(columns.x + columns.y + 2 + stage.x, stage.y))
            rt.setViewport(size, pixelScale: 1)
            try rt.openPlayground(at: "Sheet/Pane")
            _ = rt.frame(at: 1 / 60)
            let box = try #require(rt.elements().first { Runtime<Void>.isPlaygroundStageKey($0.key) })
            #expect(box.rect == [columns.x + 1, 0, stage.x, stage.y])
            let width = layout == .scroll ? max(0, stage.x - 2 * C.scrollMargin) : stage.x
            #expect(seen == Vec2(width, stage.y))
        }
    }

    @Test func absentAndDisabledPreserveWindowSize() {
        let app = App<Void>("off", size: Vec2(640, 480), init: { () }, view: { _, _ in el() })
        for builder in [app, app.playground(PlaygroundHost<Void>().enabled(false))] {
            let rt = builder.headlessRuntime(size: Vec2(640, 480), env: Env(systemDark: false, scale: 1))
            #expect(rt.windowSizeForStage(Vec2(840, 900)) == nil)
        }
    }
}
