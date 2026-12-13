import Foundation
import RuneRef
import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite("Inline code link interaction and paint")
struct MarkdownCodeAutolinkInteractionTests {
    private let pill = Color(r: 0.14, g: 0.52, b: 0.36)
    private let ink = Color(r: 0.86, g: 0.90, b: 0.94)
    private let accent = Color(r: 0.25, g: 0.58, b: 0.96)
    private let hover = Color(r: 0.95, g: 0.42, b: 0.18)
    private let file = Color(r: 0.72, g: 0.34, b: 0.92)

    private var style: MarkdownStyle {
        MarkdownStyle.neutral(dark: true).inlineCodeBg(pill).inlineCodeText(ink)
            .link(accent).linkHover(hover).linkIcons(14, 4)
    }

    private struct App {
        var enabled = true
        var opened: [String] = []
        var secondary: [String] = []
        var hovered: String?
    }

    private final class Icons: @unchecked Sendable {
        private let lock = NSLock()
        private var urls = Set<String>()
        func record(_ url: String) { _ = lock.withLock { urls.insert(url) } }
        var values: Set<String> { lock.withLock { urls } }
    }

    private func paints(_ scene: RefScene, _ color: Color) -> [SIMD4<Float>] {
        scene.primitives.compactMap { p in
            if p.kind == .roundedRect && p.fill == color.simd4(srgb: scene.srgbBlend) {
                return p.rect
            }
            return nil
        }
    }

    private func hasGlyph(_ scene: RefScene, _ color: Color, inside rect: [Float]) -> Bool {
        scene.primitives.contains { p in
            guard p.kind == .glyph, p.fill == color.simd4(srgb: scene.srgbBlend) else { return false }
            let x = p.rect.x + p.rect.z / 2, y = p.rect.y + p.rect.w / 2
            return x >= rect[0] - 2 && x <= rect[0] + rect[2] + 2
                && y >= rect[1] - 2 && y <= rect[1] + rect[3] + 2
        }
    }

    private func hasUnderline(_ scene: RefScene) -> Bool {
        paints(scene, hover).contains { $0.w >= 0.5 && $0.w <= 2.5 && $0.z > 10 }
    }

    @Test func linksPreservePillsAndUseKeyboardPointerHelpAndCopy() throws {
        let pr = "https://github.com/anomalyco/rune/pull/6513"
        let install = "https://opencode.ai/install"
        let outer = "https://bar.example/outer"
        let prose = "https://docs.example.com/guide"
        let source = "See `src/lib.rs` and `\(pr)` here.\n\n"
            + "Run `curl -fsSL \(install) | bash`, [`https://foo.example`](\(outer)), or \(prose)."
        let icons = Icons()
        let file = self.file, style = self.style
        func app(_ enabled: Bool) -> Runtime<App> {
            let rt = Runtime(state: App(enabled: enabled), viewport: Vec2(760, 260), pixelScale: 1) { s, _ in
                let md = Markdown(source).autolinkCode(s.enabled).selectable(true)
                    .codeLink(match: { $0.hasSuffix(".rs") ? "file:///ws/\($0)" : nil }, color: file)
                    .linkFavicon { url in icons.record(url); return nil }
                    .linkHelp { "Visit \($0)" }
                    .onLink { (state: inout App, url) in state.opened.append(url) }
                    .onLinkSecondary { state, url, _ in state.secondary.append(url) }
                    .onLinkHover { state, url, _, _ in state.hovered = url }
                return col().w(720).p(12).child(md.render(style).key("md"))
            }
            rt.setSrgbBlend(false)
            return rt
        }
        let off = app(false)
        let plain = paints(off.frame(at: 0), pill)
        #expect(plain.count == 2)
        let rt = app(true)
        let board = Clipboard(kind: .memory)
        rt.useClipboard(board)
        let scene = rt.frame(at: 0)
        let links = rt.elements().filter { $0.role == .link }
        #expect(links.compactMap(\.key) == ["file:///ws/src/lib.rs", pr, install, outer, prose])
        let linked = paints(scene, pill)
        #expect(linked.count == 2)
        for (before, after) in zip(plain, linked) {
            #expect(abs(before.z - after.z) < 0.5)
        }
        #expect(icons.values.isDisjoint(with: [pr, install, "file:///ws/src/lib.rs"]))
        #expect(icons.values.contains(prose))
        let local = try #require(links.first { $0.key == "file:///ws/src/lib.rs" })
        let request = try #require(links.first { $0.key == pr })
        let endpoint = try #require(links.first { $0.key == install })
        let fileInk = hasGlyph(scene, file, inside: local.rect)
        #expect(fileInk)
        let codeInk = hasGlyph(scene, ink, inside: request.rect)
        #expect(codeInk)
        let linkAccent = hasGlyph(scene, accent, inside: request.rect)
        #expect(!linkAccent)
        let restingUnderline = hasUnderline(scene)
        #expect(!restingUnderline)
        #expect(request.help == "Visit \(pr)" && endpoint.help == "Visit \(install)")
        func center(_ e: ElementInfo) -> Vec2 {
            Vec2(e.rect[0] + e.rect[2] / 2, e.rect[1] + e.rect[3] / 2)
        }
        let point = center(request)
        rt.pointerMove(to: point, at: 0.01)
        let hot = rt.frame(at: 0.02)
        #expect(rt.currentCursor() == .pointer)
        let hoverUnderline = hasUnderline(hot)
        #expect(hoverUnderline)
        let hoverInk = hasGlyph(hot, hover, inside: request.rect)
        #expect(hoverInk)
        #expect(rt.state.hovered == pr)
        rt.pointerDown(at: point, at: 0.03)
        rt.pointerUp(at: point, at: 0.04)
        _ = rt.frame(at: 0.04)
        rt.secondaryDown(at: point, at: 0.05)
        rt.secondaryUp(at: point, at: 0.06)
        _ = rt.frame(at: 0.06)
        #expect(rt.state.opened == [pr] && rt.state.secondary == [pr])
        let next = center(endpoint)
        rt.pointerMove(to: next, at: 0.07)
        _ = rt.frame(at: 0.07)
        #expect(rt.currentCursor() == .pointer)
        rt.pointerDown(at: next, at: 0.08)
        rt.pointerUp(at: next, at: 0.09)
        _ = rt.frame(at: 0.09)
        #expect(rt.state.opened == [pr, install])
        rt.pointerLeave(at: 0.1)
        _ = rt.frame(at: 0.1)
        for t in [0.11, 0.12] {
            _ = rt.keyDown(KeyEvent(key: .tab), at: t)
            _ = rt.frame(at: t)
        }
        #expect(rt.elements().first { $0.focused }?.key == pr)
        _ = rt.keyDown(KeyEvent(key: .enter), at: 0.13)
        _ = rt.frame(at: 0.13)
        #expect(rt.state.opened == [pr, install, pr])

        let start = Vec2(request.rect[0] - 8, point.y)
        let end = Vec2(request.rect[0] + request.rect[2] + 8, point.y)
        rt.pointerMove(to: start, at: 0.2)
        rt.pointerDown(at: start, at: 0.201)
        for i in 1...8 {
            let x = start.x + (end.x - start.x) * Float(i) / 8
            rt.pointerMove(to: Vec2(x, point.y), at: 0.2 + Double(i) / 100)
        }
        rt.pointerUp(at: end, at: 0.3)
        _ = rt.frame(at: 0.3)
        _ = rt.keyDown(KeyEvent(key: .text("c"), mods: RuneKitTestKey.primaryMods()), at: 0.31)
        _ = rt.frame(at: 0.31)
        let copied = rt.copyRequest ?? board.readRich().content.text
        #expect(rt.state.opened.count == 3)
        #expect(copied.contains(pr))
        #expect(!copied.contains { "\u{202f}\u{2066}\u{2069}".contains($0) })
    }

    @Test func openStreamingTableCellRetainsInlineCodePadding() throws {
        let style = self.style
        let url = "https://api.example.com"
        let source = "| Resource | Endpoint |\n| --- | --- |\n| API | `" + url
        let rt = Runtime(state: false, viewport: Vec2(540, 180), pixelScale: 1) { enabled, _ in
            let md = Markdown(source).streaming().autolinkCode(enabled).onLink { (_: inout Bool, _) in }
            return col().w(520).p(8).child(md.render(style).key("md"))
        }
        rt.setSrgbBlend(false)
        let before = paints(rt.frame(at: 0), pill)
        #expect(rt.element(byKey: url) == nil)
        rt.update(at: 0.1) { state, tx in state = true; tx.instant() }
        let after = paints(rt.frame(at: 0.1), pill)
        #expect(rt.element(byKey: url) != nil)
        try #require(before.count == 1 && after.count == 1)
        #expect(abs(before[0].z - after[0].z) < 0.5)
    }

    @Test func codeMatcherDoesNotOverrideExistingLinksEvenWhenRefused() {
        let source = "Try `curl https://a.example/install` and `https://b.example` and `src/lib.rs`"
        let file = self.file
        let rt = Runtime<Void>(state: (), viewport: Vec2(760, 240), pixelScale: 1) { _, _ in
            Markdown(source).autolinkCode().codeLink(match: { "file:\($0)" }, color: file)
                .linkTargets { $0 != "https://a.example/install" }
                .onLink { (_: inout Void, _) in }.build(.neutral(dark: true))
        }
        _ = rt.frame(at: 0)
        #expect(rt.elements().filter { $0.role == .link }.compactMap(\.key) == ["https://b.example", "file:src/lib.rs"])
    }
}
