import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Markdown roles, find paint, and marker columns")
struct MarkdownStyleRolesTests {
    private func render(_ source: String, _ style: MarkdownStyle) -> Runtime<String> {
        let runtime = Runtime(state: source, viewport: Vec2(680, 920), pixelScale: 2) { source, _ in
            col().wFull().child(Markdown(source).render(style))
        }
        _ = runtime.frame(at: 0)
        return runtime
    }

    @Test func defaultRolesStillFollowPaletteAndCustomRolesReachInlineSpans() throws {
        for dark in [true, false] {
            let kit = Kit.neutral(dark: dark)
            let s = MarkdownStyle.fromKit(kit)
            #expect(s.accent == kit.c.textAccent)
            #expect(s.linkUnderline == kit.alpha(kit.c.textAccent, 0.4))
            #expect(s.inlineCodeText == nil)
            #expect(s.diffHues == [kit.c.success.icon, kit.c.danger.icon])
            #expect(s.diffHunk == kit.c.textMuted)
            #expect(s.findHighlightColors() == kit.findHighlightColors())
        }
        var kit = Kit.neutral(dark: true)
        let link = Color.oklch(0.80, 0.10, 260)
        let code = Color.oklch(0.81, 0.14, 100)
        let meta = Color.oklch(0.76, 0.06, 320)
        let added = Color.oklch(0.77, 0.15, 155)
        let removed = Color.oklch(0.70, 0.16, 30)
        kit.roles = TextRoles(meta: meta, link: link, code: code, added: added, removed: removed)
        let s = MarkdownStyle.fromKit(kit)
        #expect(s != .neutral(dark: true))
        #expect(s.diffHues == [added, removed])
        #expect(s.diffAdd == kit.changeTint(kit.c.layer01, added, 0.11))
        #expect(s.diffRemove == kit.changeTint(kit.c.layer01, removed, 0.11))
        #expect(s.diffHunk == meta)
        #expect(s.muted == kit.c.textMuted)
        #expect(s.syntax.color(for: .inserted) == added)
        #expect(s.syntax.color(for: .deleted) == removed)
        let tinted = s.diffTextTint(0.5)
        for (ink, hue) in [(tinted.diffAddText, added), (tinted.diffRemoveText, removed)] {
            let a = s.text.toOKLab(), b = hue.toOKLab()
            let expected = Color.fromOKLab([a[0] + (b[0] - a[0]) / 2, a[1] + (b[1] - a[1]) / 2,
                                            a[2] + (b[2] - a[2]) / 2, a[3]])
            #expect(ink == expected)
        }
        let source = "See [docs](https://example.com) and run `cargo test` or [`linked`](https://example.com)."
        let runtime = render(source, s)
        let runs = runtime.flatNodes.flatMap { $0.el.richSpans ?? [] }
        let docs = try #require(runs.first { $0.text == "docs" })
        #expect(docs.color == link)
        #expect(docs.underlineColor == kit.alpha(link, 0.4))
        #expect(runs.first { $0.text == "cargo test" }?.color == code)
        let linked = try #require(runs.first { $0.text == "linked" })
        #expect(linked.monospace && linked.color == link && linked.background == nil)
        let override = s.link(.white).inlineCodeText(.black).diff(added: code, removed: meta)
        #expect(override.accent == .white && override.inlineCodeText == .black)
        #expect(override.diffHues == [added, removed] && override.diffAdd == code && override.diffRemove == meta)
        #expect(s.accent == link && s.inlineCodeText == code)
    }

    @Test func contrastUsesCompositedDiffRows() throws {
        for kit in [Kit.neutral(dark: true), Kit.neutral(dark: false).increasedContrast()] {
            let s = MarkdownStyle.fromKit(kit)
            let ink = s.codeBlockFill
            let style = s.diff(added: s.diffAdd.alpha(0.35), removed: s.diffRemove.alpha(0.56))
                .diffText(added: ink, removed: ink).diffHunk(ink).text(ink)
            let elements = render("```diff\n@@ section\n-old\n+new\n keep\n```", style).elements()
            for (label, tint) in [("@@ section", Color?.none), ("-old", style.diffRemove),
                                  ("+new", style.diffAdd), (" keep", nil)] {
                let paint = try #require(elements.first { $0.text == label }?.textColor)
                let fill = tint.map { opaqueOver($0, ink.alpha(1)) } ?? ink.alpha(1)
                #expect(paint == legible(ink, fill, min: kit.textFloor()))
                #expect(paint.contrastRatio(with: fill) >= kit.textFloor() - 0.01)
                if tint != nil {
                    let key = label.hasPrefix("-") ? "l1" : "l2"
                    let row = try #require(elements.first { $0.key == key })
                    #expect(row.fill == fill)
                    #expect(row.fill.a == 1)
                }
            }
        }
    }

    @Test func findOverridesRoundTripAcrossCachedStyleCopies() {
        let style = MarkdownStyle.neutral(dark: true)
            .highlightBg(.white).highlightFg(.black).highlightRing(.black, 2)
            .highlightCurrent(bg: .black, fg: .white, ring: (.white, 3))
        let paint = style.findHighlightColors()
        #expect(paint == FindHighlightColors(
            bg: .white, fg: .black, ring: TextRing(color: .black, width: 2),
            currentBg: .black, currentFg: .white, currentRing: TextRing(color: .white, width: 3)
        ))
        #expect(style.link(.black).findHighlightColors() == paint)
        let individual = MarkdownStyle.neutral(dark: true)
            .highlightBg(.white).highlightFg(.black).highlightRing((.black, 2))
            .highlightCurrentBg(.black).highlightCurrentFg(.white).highlightCurrentRing((.white, 3))
        #expect(individual == style && individual.hashValue == style.hashValue)
        let plain = individual.highlightRing(nil).highlightCurrentRing(nil).highlightCurrentFg(nil)
        #expect(plain.findHighlightColors().ring == nil && plain.findHighlightColors().currentRing == nil)
        #expect(plain.findHighlightColors().currentFg == nil && style.highlightCurrentFg == .white)
        #expect(style.diagramFont(style.body).diagram.font == style.body)
    }

    @Test func scaledTypographyAndCheckboxUseKitMetricsOnce() {
        for scale: Float in [1, 1.6] {
            let kit = Kit.neutral(dark: true).withTextScale(scale)
            let s = MarkdownStyle.fromKit(kit)
            #expect(s.body.size == kit.ty.body.size && s.body.lineHeight == kit.textSize(22.4))
            #expect(s.headings.map(\.size) == [17, 15, 13, 13].map { kit.textSize($0) })
            #expect(s.codeBlock.size == kit.textSize(13) && s.codeBlock.lineHeight == kit.textSize(20))
            #expect(s.diagram.font.size == kit.textSize(13) && s.diagram.font.lineHeight == kit.textSize(18))
            #expect(s.listIndent == kit.textSize(32) && s.task.size == kit.textSize(16))
        }
    }

    @Test func markerWidthIncludesRolloverSpacingAndHonorsIndependentNestedColumns() throws {
        for scale: Float in [1, 1.6] {
            let kit = Kit.neutral(dark: true).withTextScale(scale)
            let base = MarkdownStyle.fromKit(kit)
            let bullet = try #require(render("- Alpha\n- Beta\n", base).elements().first { $0.text == "Alpha" })
            #expect(abs(bullet.rect[0] - kit.textSize(32)) < 0.5)
            let source = (98...102).map { "\($0). Item \($0)\n" }.joined()
            for outside in [true, false] {
                let s = base.list(32, 8).listMarkersOutside(outside)
                let elements = render(source, s).elements()
                let col = s.listColumn(start: 98, count: 5, nested: false)
                let space = try #require(col.space)
                let width = TextMeasure.measure("102.", style: s.body.tabularNums(true)).x
                let margin: Float = outside ? space : 2 * space
                #expect(col.indent == max(32, ceil(width + margin)))
                #expect(col.indent > 32)
                for n in [98, 102] {
                    let marker = try #require(elements.first { $0.text == "\(n)." })
                    let item = try #require(elements.first { $0.text == "Item \(n)" })
                    #expect(abs(marker.rect[2] - col.indent) < 0.02)
                    #expect(item.rect[0] >= marker.rect[0] + width + space - 0.02)
                }
                let nest = s.listNestedIndent(bullets: 15, numbers: 90)
                #expect(nest.listColumn(start: nil, count: 3, nested: true).indent == 15)
                #expect(nest.listColumn(start: 1, count: 4, nested: true).indent == 90)
                #expect(nest.listColumn(start: 98, count: 5, nested: false).indent == col.indent)
                let last = nest.listColumn(start: UInt64.max - 1, count: 3, nested: true)
                #expect(last.indent >= TextMeasure.measure("\(UInt64.max).", style: s.body.tabularNums(true)).x)
            }
        }
        let malformed = MarkdownStyle.neutral(dark: false).list(.infinity, 0)
        #expect(malformed.listColumn(start: nil, count: 2, nested: false).indent == 0)
        #expect(malformed.listColumn(start: 1, count: 0, nested: false).space == nil)
    }
}
