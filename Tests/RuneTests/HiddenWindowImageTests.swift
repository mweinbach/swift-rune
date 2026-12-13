import Testing
@testable import Rune

@Suite("Explicit window hide and media references")
struct HiddenWindowImageTests {
    private final class Observations {
        weak var last: Pixels?
        var builds = 0
        func pixel() -> Pixels {
            let image = Pixels.fromRGBA(width: 1, height: 1, rgba: [1, 150, 190, 255])
            builds += 1
            last = image
            return image
        }
    }

    @Test func siblingAndImageMenuReferencesAreReleasedBeforeTheNextBuild() throws {
        let observed = Observations()
        let runtime = Runtime(state: 0, viewport: Vec2(160, 140)) { _, _ in
            let image = observed.pixel()
            return col().sizeFull()
                .child(text("Sibling").key("title").size(140, 32))
                .child(el().pixels(image).key("pixel").size(40, 40))
                .child(el().imageMenu(ImageMenu(pixels: image)).key("menu").size(40, 40))
        }
        _ = runtime.frame(at: 0)
        #expect(observed.last != nil && runtime.imagePacker.pageCount > 0)
        let title = try #require(runtime.element(byKey: "title"))
        let prior = observed.builds
        runtime.dropImages()
        #expect(runtime.hasPendingCommit)
        #expect(runtime.imagePacker.pageCount == 0)
        #expect(observed.last == nil)
        #expect(runtime.element(byKey: "title")?.text == title.text)
        #expect(!runtime.flatNodes.contains { $0.el.pixelsPayload != nil || $0.el._cold?.imageMenu != nil })
        runtime.dropImages()
        _ = runtime.frame(at: 1)
        #expect(observed.builds > prior)
        #expect(runtime.imagePacker.pageCount > 0 && observed.last != nil)
        #expect(runtime.element(byKey: "title")?.path == title.path)
    }

    @Test func pillMetadataAndFrozenSelectionOutliveTheTransientBitmap() throws {
        let observed = Observations()
        let runtime = Runtime(state: 0, viewport: Vec2(160, 140)) { _, _ in
            let pixel = observed.pixel()
            let inline = InlineImage(pixels: pixel, width: 14, ascent: 12, descent: 2, label: "Icon")
            return col().sizeFull()
                .child(text("§ label").key("inline").inlineImage(0..<2, inline).size(140, 42))
                .child(text("Item").key("lookup").pillImage { _ in pixel }.size(140, 32))
        }
        _ = runtime.frame(at: 0)
        let item = try #require(runtime.element(byKey: "inline"))
        let index = try #require(runtime.nodeByPath[item.path])
        runtime.frozenSelectionTexts[item.path] = FrozenSelectionText(runtime.flatNodes[index].el)
        #expect(observed.last != nil)
        runtime.releaseHidden()
        #expect(observed.last == nil)
        #expect(runtime.flatNodes[index].el.pillChips.first?.range == 0..<2)
        #expect(runtime.flatNodes[index].el.pillChips.first?.inlineImage == nil)
        let frozen = try #require(runtime.frozenSelectionTexts[item.path])
        let chips = try #require(frozen.extra["pillChips"] as? [PillChip])
        #expect(chips.first?.label == "Icon" && chips.first?.inlineImage == nil)
        #expect(!runtime.flatNodes.contains { $0.el._cold?.pillImageLookup != nil })
    }
}
