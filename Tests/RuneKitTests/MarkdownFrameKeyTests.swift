import Foundation
import Rune
@testable import RuneKit
import Testing

@MainActor
@Suite("Markdown frame and block key identity")
struct MarkdownFrameKeyTests {
    private func image() throws -> CachedImage {
        let picture = ImageCache().rgba(width: 120, height: 60, data: Array(repeating: 255, count: 120 * 60 * 4))
        _ = try picture.wait().get()
        return picture
    }

    private func find<S>(_ rt: Runtime<S>, _ suffix: String) throws -> ElementInfo {
        try #require(rt.elements().first { !$0.exiting && $0.path.hasSuffix(suffix) }, "Missing \(suffix)")
    }

    private func findPicture(_ node: AccessibilityNode) -> AccessibilityNode? {
        if node.id == "open-diagram" { return node }
        for child in node.children {
            if let image = findPicture(child) { return image }
        }
        return nil
    }

    private struct PictureState {
        var revision = 0
        var clicks = 0
    }

    @Test(arguments: [true, false])
    func keyedPictureRemainsAddressableInsideItsBlock(custom: Bool) throws {
        let picture = try image()
        let intro = custom ? "Intro paragraph.\n\n" : ""
        let rt = Runtime(state: PictureState(), viewport: Vec2(480, 300)) { s, _ in
            let md = Markdown(intro + "![Diagram](diagram.svg)")
                .blockKeys(custom ? [(intro.utf8.count, "hero-block")] : [])
                .images { _ in picture }
                .imageFrame { (node: El<PictureState>, _) in
                    node.key("open-diagram").focusable().onPress { $0.clicks += 1 }
                }.build(.neutral(dark: true)).key("md")
            return col().w(480).child(text("rev \(s.revision)").key("rev")).child(md)
        }
        _ = rt.frame(at: 0)
        let block = custom ? "@md/@hero-block" : "@md/@b0"
        let frame = try find(rt, block + "/@open-diagram")
        #expect(frame.role == .image && frame.label == "Diagram")
        #expect(rt.duplicateKeys.isEmpty)
        let before = try #require(findPicture(rt.accessibilitySnapshot()))
        #expect(before.actions.contains(.press))
        rt.update(at: 0.01) { _, tx in tx.focus("open-diagram") }
        _ = rt.frame(at: 0.01)
        #expect(rt.element(byKey: "open-diagram")?.focused == true)
        let p = Vec2(frame.rect[0] + frame.rect[2] / 2, frame.rect[1] + frame.rect[3] / 2)
        rt.pointerDown(at: p, at: 0.02)
        rt.pointerUp(at: p, at: 0.03)
        _ = rt.frame(at: 0.03)
        #expect(rt.state.clicks == 1)
        rt.update(at: 0.04) { _, tx in tx.focus("open-diagram") }
        _ = rt.frame(at: 0.04)
        rt.update(at: 0.05) { s, _ in s.revision += 1 }
        _ = rt.frame(at: 0.05)
        let now = try #require(findPicture(rt.accessibilitySnapshot()))
        #expect(now.id == before.id && now.isFocused)
        let current = try find(rt, block + "/@open-diagram")
        #expect(current.focused && current.path == frame.path)
    }

    @Test(arguments: [true, false])
    func noExtraWrapperForUnkeyedPictures(framed: Bool) throws {
        let picture = try image()
        let rt = Runtime<Void>(state: (), viewport: Vec2(480, 300)) { _, _ in
            var md = Markdown("![Diagram](diagram.svg)").images { _ in picture }.view(for: Void.self)
            if framed { md = md.imageFrame { image, _ in image } }
            return col().w(480).child(md.build(.neutral(dark: true)).key("md"))
        }
        _ = rt.frame(at: 0)
        let block = try find(rt, "@md/@b0")
        #expect(block.role == .image)
        #expect(!rt.elements().contains { $0.path.hasPrefix(block.path + "/") })
    }

    @Test func nestedAndNarrowPicturesKeepTheirGeometry() throws {
        let picture = try image()
        let text = "Before ![Split](split.png) After\n\n- item\n\n  ![ListPic](list.png)\n\n> ![QuotePic](quote.png)\n"
        let nested = Runtime<Void>(state: (), viewport: Vec2(520, 800)) { _, _ in
            let md = Markdown(text).images { _ in picture }
                .imageFrame { (image: El<Void>, f) in image.key("img-\(f.alt.lowercased())") }
                .quoteFrame { quote, _ in quote.key("quoted") }
            return col().w(520).child(md.build(.neutral(dark: true)).key("md"))
        }
        _ = nested.frame(at: 0)
        for key in ["@md/@b1/@img-split", "@md/@b3/@i0/1/@b1/@img-listpic", "@md/@b4/@quoted/1/@b0/@img-quotepic"] {
            let item = try find(nested, key)
            #expect(item.role == .image)
        }
        #expect(nested.duplicateKeys.isEmpty)

        let rt = Runtime<Void>(state: (), viewport: Vec2(800, 600)) { _, _ in
            let style = MarkdownStyle.neutral(dark: true).proseWidth(480).proseCenter(true)
                .imageMargin(top: 18, bottom: 22)
            let md = Markdown("Before.\n\n![Narrow](narrow.png)\n\nAfter.\n").images { _ in picture }
                .imageFrame { (image: El<Void>, _) in image.key("open-narrow") }
            return col().w(800).child(md.render(style).key("md"))
        }
        _ = rt.frame(at: 0)
        let before = try find(rt, "@md/@b0").rect
        let frame = try find(rt, "@md/@b1").rect
        let image = try find(rt, "@md/@b1/@open-narrow").rect
        let after = try find(rt, "@md/@b2").rect
        #expect(abs(frame[0] - 160) < 0.5 && abs(frame[2] - 480) < 0.5)
        #expect(abs(image[0] - 160) < 0.5 && abs(image[2] - 120) < 0.5)
        #expect(abs(frame[1] - before[1] - before[3] - 18) < 0.5)
        #expect(abs(after[1] - frame[1] - frame[3] - 22) < 0.5)
    }

    @Test func memoizedFenceOrdinalFollowsPrecedingEdits() throws {
        let intro = "ordinary\n\n"
        let fence = "```swift\nlet n = 1\n```\n\n"
        let rest = "paragraph\n\n" + fence + "streaming "
        let rt = Runtime(state: intro + rest, viewport: Vec2(680, 600)) { s, _ in
            let md = Markdown(s).streaming(true)
                .codeFrame { (card: El<String>, context) in
                    col().wFull().key("code-\(context.index)").child(card)
                }
                .codeFrameKey(11)
            return col().w(680).child(md.render(.neutral(dark: true)).key("md"))
        }
        _ = rt.frame(at: 0)
        _ = try find(rt, "@md/@b2/@code-0/@card")
        for step in 1...3 {
            Markdown.resetBlockBuilds()
            let now = Double(step) / 60
            rt.update(at: now) { s, _ in
                if step == 2 { s = fence + rest + "a" } else { s += "b" }
            }
            _ = rt.frame(at: now)
            if step != 2 { #expect(Markdown.blockBuilds == 0) }
            if step == 1 {
                _ = try find(rt, "@md/@b2/@code-0/@card")
            } else {
                _ = try find(rt, "@md/@b0/@code-0/@card")
                _ = try find(rt, "@md/@b2/@code-1/@card")
                #expect(!rt.elements().contains { !$0.exiting && $0.path.hasSuffix("@md/@b2/@code-0") })
            }
            #expect(rt.duplicateKeys.isEmpty)
        }
    }

    @Test func diffFramesKeepIndependentOrdinalsInContainers() throws {
        let diff = "```diff\n-old\n+new\n```"
        let text = diff + "\n\n> " + diff.replacingOccurrences(of: "\n", with: "\n> ")
            + "\n\n- item\n\n  " + diff.replacingOccurrences(of: "\n", with: "\n  ")
        let rt = Runtime<Void>(state: (), viewport: Vec2(680, 900)) { _, _ in
            let md = Markdown(text).diffFrame { (card: El<Void>, f) in
                col().wFull().key("diff-\(f.index)").child(card)
            }
            return col().w(680).child(md.build(.neutral(dark: true)).key("md"))
        }
        _ = rt.frame(at: 0)
        _ = try find(rt, "@md/@b0/@diff-0/@card")
        _ = try find(rt, "@md/@b1/1/@b0/@diff-1/@card")
        _ = try find(rt, "@md/@b2/@i0/1/@b1/@diff-2/@card")
        #expect(rt.duplicateKeys.isEmpty)
    }
}
