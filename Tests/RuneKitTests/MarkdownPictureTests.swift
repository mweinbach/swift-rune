import Foundation
import Testing
import Rune
@testable import RuneKit

@Suite("Markdown picture resolution and fallback modes")
struct MarkdownPictureTests {
    private func image() throws -> CachedImage {
        let cache = ImageCache()
        let pixel: [UInt8] = [40, 80, 120, 255]
        let data = Array(repeating: pixel, count: 64 * 32).flatMap { $0 }
        let picture = cache.rgba(width: 64, height: 32, data: data)
        _ = try picture.wait().get()
        return picture
    }

    @Test func missingGlyphUsesTheEmbeddedPixelsAndSixPointGap() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(400, 200)) { _, _ in
            Markdown("![Drawn diagram](missing.png)").build(.neutral(dark: true))
        }
        _ = rt.frame(at: 0)
        let image = try #require(rt.elements().first { $0.role == .image && $0.label == "Drawn diagram" })
        let label = try #require(rt.elements().first { $0.text == "Drawn diagram" })
        #expect(label.rect[0] - image.rect[0] == 22)
        let glyph: El<Void> = markdownBrokenImageGlyph()
        let icon = try #require(glyph.pixelsPayload)
        let bytes = icon.rgbaBytes()
        #expect(icon.size.width == 16 && icon.size.height == 16)
        #expect(bytes.count == 1024)
        #expect(bytes.prefix(4).elementsEqual([163, 163, 163, 255]))
    }

    @Test(arguments: [MissingImage.hidden, .altText, .glyph])
    func readyImagesIgnoreFallbackMode(_ mode: MissingImage) throws {
        let picture = try image()
        let rt = Runtime<Void>(state: (), viewport: Vec2(400, 200)) { _, _ in
            Markdown("![Hidden alt](x.png \"Detailed drawing\")").missingImage(mode)
                .images { $0 == "x.png" ? picture : nil }.build(.neutral(dark: true))
        }
        _ = rt.frame(at: 0)
        let image = try #require(rt.elements().first { $0.role == .image })
        #expect(image.label == "Hidden alt")
        #expect(image.help == "Detailed drawing")
        #expect(image.radius == 4)
        #expect(abs(image.rect[2] - 64) < 0.5 && abs(image.rect[3] - 32) < 0.5)
        rt.pointerMove(to: Vec2(image.rect[0] + 8, image.rect[1] + 8), at: 0.01)
        _ = rt.frame(at: 0.02)
        let cursor = rt.currentCursor()
        #expect(cursor == .zoomIn)
    }

    @Test func frameReceivesTheReadyHandleAndTitleWhenAltIsEmpty() throws {
        let picture = try image()
        let rt = Runtime(state: false, viewport: Vec2(240, 120)) { _, _ in
            Markdown("![](a.png \"Chart\")").view(for: Bool.self)
                .images { _ in picture }.imageFrame { el, frame in
                    guard frame.image === picture, frame.alt == "", frame.title == "Chart" else { return el }
                    return el.key("picture-\(frame.src)").onPress { pressed in pressed = true }
                }.render(.neutral(dark: true))
        }
        _ = rt.frame(at: 0)
        let ready = rt.element(byKey: "picture-a.png")
        let image = try #require(ready)
        #expect(image.label == "Image preview")
        let point = Vec2(image.rect[0] + 8, image.rect[1] + 8)
        rt.pointerDown(at: point, at: 0.02)
        rt.pointerUp(at: point, at: 0.03)
        let pressed = rt.state
        #expect(pressed)
    }

    @Test(arguments: [false, true])
    func changingResolverReplacesMissingAndReadyImages(streaming: Bool) throws {
        let picture = try image()
        let failed = ImageCache().rgba(width: 10, height: 10, data: [255])
        let rt = Runtime(state: 0, viewport: Vec2(480, 200)) { stage, _ in
            Markdown("![Alt](x.png)\n\nTail").streaming(streaming)
                .images { _ in stage == 0 ? nil : (stage == 1 ? picture : failed) }
                .imageFrame { (node: El<Int>, _) in col().key("frame").child(node) }
                .build(.neutral(dark: true))
        }
        for stage in 0...2 {
            let time = Double(stage) / 60
            rt.update(at: time) { state, tx in state = stage; tx.instant() }
            _ = rt.frame(at: time)
            let elements = rt.elements().filter { !$0.exiting }
            let framed = elements.contains { $0.key == "frame" }
            let fallback = elements.contains { $0.text == "Alt" }
            #expect(framed == (stage == 1))
            #expect(fallback == (stage != 1))
        }
    }
}
