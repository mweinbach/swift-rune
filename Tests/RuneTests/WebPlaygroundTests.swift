import Testing
@testable import Rune

@MainActor
@Suite("Browser Playground attachment", .serialized)
struct WebPlaygroundTests {
    private func app() -> App<Int> {
        App<Int>("Web gallery", size: Vec2(960, 660), init: { 0 }) { state, _ in
            text(String(state)).key("value")
        }
        .scene("Gallery/Counter") { state, _ in state = 41 }
    }

    @Test func windowedCanvasesOwnTheirStageAndRouteBrowserKeys() throws {
        let configured = app().playground(
            Playground<Int>().enabled(true).trigger("Counter", "b", "Bump") { value, _ in value += 1 }
        )
        let first = WebAppHost(app: configured)
        let second = WebAppHost(app: configured)
        if PlaygroundEnv.hiddenByEnv() {
            #expect(first.runtime.playgroundLive == nil && second.runtime.playgroundLive == nil)
            return
        }
        let firstGallery = try #require(first.runtime.playgroundLive)
        let secondGallery = try #require(second.runtime.playgroundLive)
        #expect(firstGallery !== secondGallery)
        #expect(!firstGallery.isOpen && !secondGallery.isOpen)

        first.runtime.update { _, tx in tx.openPlaygroundAt("gallery-counter") }
        _ = first.renderScene(at: 0)
        _ = second.renderScene(at: 0)
        #expect(first.runtime.playgroundElement("value")?.text == "41")
        #expect(first.handleKeyDown(code: "KeyB", key: "b", at: 0.01))
        _ = first.renderScene(at: 0.02)
        #expect(first.runtime.playgroundElement("value")?.text == "42")
        #expect(first.runtime.state == 0)
        #expect(!secondGallery.isOpen)
        #expect(second.runtime.element(byKey: "value")?.text == "0")
    }

    @Test func scenesAloneAndDisabledGalleriesLeaveTheCanvasUntouched() {
        for host in [WebAppHost(app: app()), WebAppHost(app: app().playground(Playground<Int>().enabled(false)))] {
            host.runtime.update { _, tx in tx.openPlaygroundAt("Counter") }
            _ = host.renderScene(at: 0)
            #expect(host.runtime.playgroundLive == nil)
            #expect(host.runtime.element(byKey: "value")?.text == "0")
        }
    }
}
