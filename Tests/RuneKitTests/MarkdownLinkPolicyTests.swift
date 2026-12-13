import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Markdown link target policies and inline pills")
struct MarkdownLinkPolicyTests {
    private struct App {
        var allow = false
        var primary: [String] = []
        var secondary: [String] = []
        var hover: String?
        var revision = 0
    }

    private func textLeaves<S>(_ root: El<S>) -> [El<S>] {
        (root.richSpans == nil ? [] : [root]) + root.children.flatMap(textLeaves)
    }

    private func destinations<S>(_ rt: Runtime<S>) -> [String] {
        rt.elements().filter { $0.role == .link }.compactMap(\.key)
    }

    @Test func filteredGeneratedLinksKeepLabelsHelpTabStopsAndDynamicPermission() throws {
        let rt = Runtime(state: App(), viewport: Vec2(520, 200)) { state, _ in
            let allow = state.allow
            return Markdown("Check @410/8 and @secret/9.")
                .textLinks(1) { _ in [
                    .init(6..<12, "parcel:410/8").text("Block 410, parcel 8"),
                    .init(17..<26, "secret:9"),
                ] }
                .linkTargets { $0.hasPrefix("parcel:") || (allow && $0.hasPrefix("secret:")) }
                .linkStyle { _ in MarkdownLinkStyle(bg: .black) }
                .linkRing { _ in (.white, 1) }
                .linkHelp { "Jump to \($0)" }
                .onLink { (state: inout App, url: String) in state.primary.append(url) }
                .onLinkKey(1)
                .build(Kit.neutral(dark: false))
        }
        _ = rt.frame(at: 0)
        #expect(destinations(rt) == ["parcel:410/8"])
        let link = try #require(rt.elements().first { $0.role == .link })
        #expect(link.help == "Jump to parcel:410/8")
        let body = try #require(rt.elements().first { $0.role == .text }?.text)
        let visible = body.filter { $0 != "\u{2066}" && $0 != "\u{2069}" }
        #expect(visible == "Check Block 410, parcel 8 and @secret/9.")
        let point = Vec2(link.rect[0] + link.rect[2] * 0.5, link.rect[1] + link.rect[3] * 0.5)
        rt.pointerMove(to: point, at: 0.01)
        rt.pointerDown(at: point, at: 0.02)
        rt.pointerUp(at: point, at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.primary == ["parcel:410/8"])
        _ = rt.keyDown(KeyEvent(key: .tab), at: 0.05)
        _ = rt.frame(at: 0.06)
        #expect(rt.elements().first { $0.focused }?.key == "parcel:410/8")
        rt.update(at: 0.07) { state, _ in state.allow = true }
        _ = rt.frame(at: 0.08)
        #expect(destinations(rt) == ["parcel:410/8", "secret:9"])
    }

    @Test func refusedTargetsCannotReenterThroughCode() throws {
        let source = "[**strong** `inside.rs`](deny:x), `yes.rs`, `bad.rs`, "
            + "[written](deny:y), [label][ref], <https://ref.test>.\n\n[ref]: allow:z"
        let doc: MarkdownView<Void> = Markdown(source)
            .codeLink(.white) { $0 == "bad.rs" ? "deny:code" : "allow:\($0)" }
            .linkTargets { $0.hasPrefix("allow:") }
            .onLinkTx { _, _, _ in }
        let root = doc.render(.neutral(dark: true))
        let para = try #require(textLeaves(root).first)
        #expect(para.textLinks.map(\.id) == ["allow:yes.rs", "allow:z"])
        let spans = try #require(para.richSpans)
        #expect(spans.first { $0.text == "strong" }?.weight != nil)
        for value in ["inside.rs", "bad.rs"] {
            let span = try #require(spans.first { $0.text == value })
            #expect(span.monospace)
            #expect(!span.underline)
            #expect(span.background != nil)
        }
        #expect(spans.first { $0.text.contains("written") }?.underline == false)
        #expect(spans.first { $0.text == "label" }?.underline == true)
    }

    @Test func nestedBlocksInvalidateSettledTargetsInEitherDirection() {
        let source = "# [Heading](parcel:h)\n\n- [list](parcel:l)\n\n> [quote](parcel:q)\n\n"
            + "| Name |\n|---|\n| [row](parcel:r) |\n\n[Stable](https://allowed.example)\n\nTail"
        let rt = Runtime(state: false, viewport: Vec2(680, 640)) { allow, _ in
            Markdown(source).streaming().linkTargets { allow || $0.hasPrefix("https:") }
                .onLink { (_: inout Bool, _: String) in }.onLinkKey(0).build(Kit.neutral(dark: true))
        }
        _ = rt.frame(at: 0)
        #expect(destinations(rt) == ["https://allowed.example"])
        rt.update(at: 1) { value, tx in tx.instant(); value = true }
        _ = rt.frame(at: 1)
        #expect(destinations(rt).sorted() == ["https://allowed.example", "parcel:h", "parcel:l", "parcel:q", "parcel:r"])
        rt.update(at: 2) { value, tx in tx.instant(); value = false }
        _ = rt.frame(at: 2)
        #expect(destinations(rt) == ["https://allowed.example"])
    }

    @Test func capsuleReplacesIconLookRingAndUnderlineOnlyForMatchingURLs() throws {
        let logo = Pixels.fromRGBA(width: 1, height: 1, rgba: [255, 30, 40, 255])
        let favicon = Markdown.UncachedRenderCounter()
        let doc = Markdown("[Mail](https://app.chip/plugin:mail) and [Docs](https://docs.example.com)")
            .linkPill { url in
                url.contains("plugin:") ? (PillStyle.default.bg(.white).radius(999), logo) : nil
            }
            .linkStyle { _ in MarkdownLinkStyle(bg: .black) }
            .linkRing { _ in (.white, 1) }
            .linkFavicon { url in
                if url.contains("plugin:") { favicon.increment() }
                return nil
            }
            .onLink { (_: inout Void, _: String) in }
        let node = doc.render(.neutral(dark: true).linkIcons(16, 3))
        let para = try #require(textLeaves(node).first)
        #expect(favicon.take() == 0)
        #expect(para.inlineIcons.count == 1)
        let chip = try #require(para.pillChips.first)
        #expect(chip.pillPixels === logo)
        #expect(chip.range == 0..<4)
        #expect(para.textLinks.count == 2)
        #expect(para.textLinks.first?.hover.isEmpty == true)
        #expect(para.textLinks.last?.hover.ring != nil)
        let spans = try #require(para.richSpans)
        #expect(spans.first { $0.text == "Mail" }?.underline == false)
        #expect(spans.first { $0.text == "Mail" }?.background == nil)
        #expect(spans.first { $0.text == "Docs" }?.background == .black)
        #expect(spans.first { $0.text == "Docs" }?.underline == true)
    }

    @Test func refusedDestinationsNeverRequestCapsulesOrFavicons() throws {
        let denied = Markdown.UncachedRenderCounter()
        let doc: MarkdownView<Void> = Markdown("[Bad](https://no.test/) and [Ok](https://yes.test/)")
            .view().linkTargets { $0.hasPrefix("https://yes.") }
            .linkPill { url -> PillStyle? in
                if url.contains("no.test") { denied.increment() }
                return .default
            }
            .linkFavicon { _ in denied.increment(); return nil }
            .onLink { _, _ in }
        let root = doc.render(.neutral(dark: true).linkIcons(14, 3))
        let leaf = try #require(textLeaves(root).first)
        #expect(denied.take() == 0)
        #expect(leaf.pillChips.map(\.range) == [8..<10])
        #expect(leaf.textLinks.map(\.id) == ["https://yes.test/"])
        #expect(leaf.inlineIcons.isEmpty)
    }

    @Test func wrappedImageAndLabelShareHoverClicksHelpKeyboardAndCopy() throws {
        let logo = Pixels.fromRGBA(width: 1, height: 1, rgba: [255, 90, 50, 255])
        let bg = Color(r: 0.1, g: 0.2, b: 0.3, a: 1)
        let pill = PillStyle.default.bg(bg).ring(.white).padX(8).radius(999)
        let rt = Runtime(state: App(), viewport: Vec2(140, 200), pixelScale: 2) { _, _ in
            col().w(125).child(
                Markdown("Please open [Mail](plugin:mail) right away.")
                    .selectable().linkPill { _ in (pill, logo) }
                    .linkHelp { "Jump to \($0)" }
                    .onLink { (state: inout App, url: String) in state.primary.append(url) }
                    .onLinkSecondary { state, url, _, _ in state.secondary.append(url) }
                    .onLinkHover { state, url, _, _ in state.hover = url }
                    .build(Kit.neutral(dark: true)).key("md"))
        }
        let frame = rt.frameSnapshot(at: 0).snapshot
        let chips = frame.commands.compactMap { command -> PaintFill? in
            if case .fill(let fill) = command, fill.role == "pill" { return fill }
            return nil
        }
        #expect(chips.count == 1)
        let chip = try #require(chips.first)
        let logoRect = try #require(frame.commands.compactMap { command -> SIMD4<Float>? in
            if case .image(let placed) = command { return placed.rect }
            return nil
        }.first)
        #expect(chip.color == bg)
        #expect(logoRect.x >= chip.shape.rect.x - 0.5)
        #expect(logoRect.x + logoRect.z <= chip.shape.rect.x + chip.shape.rect.z + 0.5)
        let point = Vec2(logoRect.x + logoRect.z * 0.5, logoRect.y + logoRect.w * 0.5)
        let label = Vec2(chip.shape.rect.x + chip.shape.rect.z - 10, point.y)
        #expect(destinations(rt) == ["plugin:mail"])
        #expect(rt.elements().first { $0.role == .link }?.help == "Jump to plugin:mail")
        rt.pointerMove(to: point, at: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.hover == "plugin:mail")
        rt.pointerDown(at: point, at: 0.03)
        rt.pointerUp(at: point, at: 0.04)
        rt.pointerDown(at: label, button: .secondary, at: 0.05)
        rt.pointerUp(at: label, button: .secondary, at: 0.06)
        _ = rt.frame(at: 0.07)
        #expect(rt.state.primary == ["plugin:mail"])
        #expect(rt.state.secondary == ["plugin:mail"])
        _ = rt.keyDown(KeyEvent(key: .tab), at: 0.08)
        _ = rt.keyDown(KeyEvent(key: .enter), at: 0.09)
        _ = rt.frame(at: 0.1)
        #expect(rt.state.primary == ["plugin:mail", "plugin:mail"])
        rt.update(at: 0.2) { _, tx in tx.selectAllText("md") }
        _ = rt.frame(at: 0.2)
        #expect(rt.selectedText() == "Please open Mail right away.")
    }

    @Test func columnFittingCountsTheFullCapsuleAndItsLeadingImage() {
        let style = PillStyle.default.marginX(3).padX(12)
        #expect(style.extraWidth(16) == 30)
        #expect(style.extraWidth(16, hasImage: true) > 45)
        let logo = Pixels.fromRGBA(width: 1, height: 1, rgba: [255, 40, 30, 255])
        let pill = MarkdownLinkPills(chips: [PillChip(4..<16, style: style, pillPixels: logo)])
        let font = TextStyle(size: 16)
        let rich = [TextSpan("Try the "), TextSpan("mail", weight: 720), TextSpan(" app today")]
        let raw = TextMeasure.contentWidths("Try the mail app today", spans: rich, style: font)
        let label = [TextSpan("the "), TextSpan("mail", weight: 720), TextSpan(" app")]
        let expected = TextMeasure.contentWidths("the mail app", spans: label, style: font).max
        let widths = pill.contentWidths(raw, spans: rich, font: font)
        #expect(widths.0 >= expected + style.extraWidth(16, hasImage: true) - 0.01)
        #expect(widths.1 >= raw.max + style.extraWidth(16, hasImage: true) - 0.01)
    }

    @Test func keyedPillsSkipUnchangedSettledBlocks() {
        let calls = Markdown.UncachedRenderCounter()
        let plain = Markdown.UncachedRenderCounter()
        let rt = Runtime(state: App(), viewport: Vec2(620, 400)) { state, _ in
            let revision = state.revision
            return Markdown("Go [Mail](plugin:mail).\n\nPlain settled text\n\nOpen \(state.primary.count)").streaming()
                .onLink { (state: inout App, url: String) in state.primary.append(url) }
                .onLinkKey(1)
                .linkPill { _ -> PillStyle? in
                    calls.increment()
                    return .default.padX(Float(revision + 1))
                }
                .linkPillKey(revision)
                .onInlineText { _, text in
                    if text == "Plain settled text" { plain.increment() }
                    return InlineDecorations<App>()
                }
                .onInlineTextKey(1)
                .build(Kit.neutral(dark: false))
        }
        _ = rt.frame(at: 0)
        #expect(calls.take() > 0)
        #expect(plain.take() > 0)
        rt.update(at: 1) { state, tx in tx.instant(); state.primary.append("update") }
        _ = rt.frame(at: 1)
        #expect(calls.take() == 0)
        #expect(plain.take() == 0)
        rt.update(at: 2) { state, tx in tx.instant(); state.revision += 1 }
        _ = rt.frame(at: 2)
        #expect(calls.take() > 0)
        #expect(plain.take() == 0)
    }
}
