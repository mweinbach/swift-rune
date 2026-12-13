import Foundation
import Testing
@testable import Rune

@Suite("Element wrapping and authored Swift styles")
struct ElementWrapStyleTests {
    @Test func elementInfoMatchesSingleLineAndMultilineGeometry() throws {
        let rt = Runtime(state: (), viewport: Vec2(240, 360)) { _, _ in
            let label: El<Void> = text("A wrapped label spanning several lines of text").w(92).wrap(.wrap)
            return col().sizeFull()
                .child(label.key("one").truncate())
                .child(label.key("many"))
        }
        _ = rt.frame(at: 0)
        func mounted(_ key: String) throws -> (ElementInfo, ShapedText) {
            let node = try #require(rt.flatNodes.first { $0.key == key })
            let info = try #require(rt.element(byKey: key))
            let shaped = try #require(rt.nodeTextLayouts[node.nodeId]?.box.shaped)
            return (info, shaped)
        }
        let (one, singleLine) = try mounted("one")
        #expect(!one.wrap && one.truncate && one.textCut)
        #expect(singleLine.lineCount == 1)
        let (many, multipleLines) = try mounted("many")
        #expect(many.wrap && !many.truncate && !many.textCut)
        #expect(multipleLines.lineCount > 1)
        #expect(many.rect[3] > one.rect[3])
    }

    @Test func elementLevelWrapSurvivesAnUnrelatedFontChange() throws {
        let value: El<Void> = text("Several words linked to the same paragraph.")
        let wrapped = value.wrap(.wrap).font(TextStyle(size: 16))
        #expect(wrapped.textStyle.wrap == .wrap)
        #expect(wrapped.textStyle.size == 16)
        #expect(wrapped.wraps())
        let any = value.wrap(.wrap).wrapAnywhere().font(.body)
        #expect(any.textStyle.wrapAnywhere && any.textStyle.wrap == .wrap)
        let lines = value.maxLines(4).font(TextStyle(size: 11))
        #expect(lines.textStyle.wrap == .wrap)
        #expect(lines.textStyle.maxLines == 4)
        let ellipsis = value.ellipsis().font(TextStyle(size: 14, family: .monospace))
        #expect(ellipsis.textStyle.wrap == .ellipsis)
        #expect(ellipsis.textStyle.family == .monospace)
        #expect(value.textStyle.wrap == .noWrap)
    }

    @Test func inPlaceTypographyMatchesChainedTypography() {
        let base: El<Void> = text("Wrap and align this text")
        let chained = base.wrap().align(.end).lineHeightMode(.fontMetrics).monoTabColumns(7)
            .font(TextStyle(size: 17)).color(.white)
        var assigned = base
        assigned.setWrap()
        assigned.setAlign(.end)
        assigned.setLineHeightMode(.fontMetrics)
        assigned.setMonoTabColumns(7)
        assigned.setFont(TextStyle(size: 17))
        assigned.setColor(.white)
        #expect(assigned.textStyle == chained.textStyle)
        #expect(assigned.textStyle.align == .trailing)
        #expect(assigned.textStyle.wrap == .wrap)
        #expect(assigned.textStyle.monoTabColumns == 7)
        #expect(assigned.textStyle.lineHeightMode == .fontMetrics)
        #expect(assigned.font(TextStyle(size: 15, align: .leading)).textStyle.align == .leading)
        #expect(base.textStyle.align == .leading && base.textStyle.wrap == .noWrap)
    }

    @Test func explicitSwiftWrapStillResetsTheElement() throws {
        let wrapped: El<Void> = text("Test").wrap(.wrap)
        let reset = TextStyle(size: 14, wrap: .noWrap)
        #expect(!wrapped.font(reset).wraps())
        #expect(!wrapped.font(TextStyle(size: 14).noWrap()).wraps())
        var assigned = TextStyle(size: 14)
        assigned.wrap = .noWrap
        #expect(!wrapped.font(assigned).wraps())
        #expect(wrapped.font(TextStyle(size: 14, wrap: .ellipsis)).textStyle.wrap == .ellipsis)
        let explicitClamp = TextStyle(size: 14, wrap: .wrap, maxLines: 2)
        #expect(wrapped.maxLines(4).font(explicitClamp).textStyle.maxLines == 2)
        #expect(wrapped.font(reset).wrap(.wrap).wraps())
    }

    @Test func resolvedStyleKeepsTheWireFormatAndShapeKey() throws {
        let omitted = TextStyle(size: 16, family: .monospace)
        let explicit = TextStyle(size: 16, family: .monospace, wrap: .noWrap)
        #expect(explicit == omitted)
        #expect(Set([omitted, explicit]).count == 1)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(omitted)
        let reset = try encoder.encode(explicit)
        #expect(data == reset)
        let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(fields["wrap"] != nil)
        #expect(fields["wrapChoice"] == nil)
        #expect(try JSONDecoder().decode(TextStyle.self, from: data) == explicit)
        #expect(MemoryLayout<TextStyle>.stride <= 152)
        #expect(MemoryLayout<El<Void>>.stride <= 608)
    }
}
