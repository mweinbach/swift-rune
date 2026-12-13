import Foundation
import Rune
import Testing
@testable import RuneKit

@Suite("Markdown document and late-installed renderers")
struct MarkdownRendererTests {
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var fences: [FenceContext] = []
        private var values: [UInt64] = []

        func add(_ context: FenceContext) { lock.withLock { fences.append(context) } }
        func woke() { lock.withLock { values.append(rendererGeneration()) } }
        var seen: [FenceContext] { lock.withLock { fences } }
        var generations: [UInt64] { lock.withLock { values } }
    }

    private static func diagram(_ source: String, _ context: FenceContext) -> El<Void>? {
        let code = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if !code.hasPrefix("flowchart") { return nil }
        return col().key("custom-diagram").role(.figure)
            .label("diagram:\(context.language):\(code)").child(text("DIAG \(code)"))
    }

    private static func math(_ source: String, _ context: FenceContext) -> El<Void>? {
        if source.contains("ERR") { return nil }
        let code = source.trimmingCharacters(in: .whitespacesAndNewlines)
        return el().key("custom-math").role(.image)
            .label("math:\(context.language):\(code)").child(text("MATH \(code)"))
    }

    private static func inline(_ raw: String, _ context: InlineMathContext) -> InlineImage? {
        if raw.contains("ERR") { return nil }
        #expect(context.scale == context.style.mathRasterScale())
        #expect(context.font.size == context.style.bodyTextStyle().size)
        #expect(context.ink == context.style.baseTextColor())
        let pixels = Pixels()
        pixels.set(width: 4, height: 4, rgba: [UInt8](repeating: 255, count: 64))
        return InlineImage(pixels: pixels, width: 14, ascent: 10, descent: 2).label("inline:\(raw)")
    }

    private static func chart(_ source: String, _ context: FenceContext) -> El<Void>? {
        el().key("custom-chart").role(.figure).label(context.language).child(text("CHART \(source)"))
    }

    private static func placeholder(_ source: String, _ context: FenceContext) -> El<Void>? {
        el().key("chart-loading").role(.status).label("Loading chart").child(text("Loading chart..."))
    }

    private func build(
        _ document: String,
        _ configure: @escaping @Sendable (Markdown) -> Markdown = { $0 }
    ) -> Runtime<String> {
        let runtime = Runtime<String>(state: document, viewport: Vec2(680, 900)) { source, _ in
            let style = MarkdownStyle.neutral(dark: false).textWidth(675)
            return col().w(680).child(configure(Markdown(source)).render(style).key("md"))
        }
        _ = runtime.frame(at: 0)
        return runtime
    }

    @Test func customDiagramsHaveFrameAndLiteralFallback() {
        let doc = "```mermaid\nflowchart LR\n  A --> B\n```\n\n```mermaid\nunsupported\n```\n"
        let rt = Runtime<String>(state: doc, viewport: Vec2(680, 800)) { source, _ in
            let draw: FenceRendererFn = Self.diagram
            return col().w(680).child(
                Markdown(source).diagramRenderer(draw)
                    .diagramFrame { (card: El<String>, frame) in
                        col().key("framed-\(frame.index)").child(card)
                    }
                    .render(.neutral(dark: false)).key("md")
            )
        }
        _ = rt.frame(at: 0)
        let elements = rt.elements()
        let keys = elements.compactMap(\.key)
        #expect(keys.contains("framed-0"))
        #expect(!keys.contains("framed-1"))
        #expect(keys.contains("custom-diagram"))
        #expect(keys.contains("card"))
        #expect(keys.contains("source"))
        #expect(elements.contains { $0.role == .figure && $0.label?.hasPrefix("diagram:mermaid:flowchart") == true })
    }

    @Test func customDisplayAndInlineMathHandleLiteralFallback() {
        let doc = """
        Inline $x^2$ and broken $ERR$.

        ```math
        E = mc^2
        ```

        ```latex
        ERR
        ```

        $$
        a + b
        $$
        """
        let empty = MarkdownRenderers()
        let math: FenceRendererFn = Self.math
        let inline: InlineMathRendererFn = Self.inline
        let block = empty.withMath(math)
        let bundle = block.withInlineMath(inline)
        #expect(empty.isEmpty && empty.id == 0)
        #expect(!bundle.isEmpty && bundle.id > block.id && block.id > 0)
        #expect(block.inlineMath == nil)
        let rt = build(doc) { $0.renderers(bundle) }
        let elements = rt.elements()
        let labels = elements.filter { $0.key == "custom-math" }.compactMap(\.label)
        #expect(labels == ["math:math:E = mc^2", "math:math:a + b"])
        #expect(elements.contains { $0.role == .code })
        #expect(elements.contains { $0.text?.contains("$ERR$") == true })
        #expect(rt.accessibilityJSON().contains("inline:$x^2$"))
    }

    @Test func customFenceOutranksPlaceholderAndNilMeansSource() {
        let source = "```CHaRT stats\n1, 2, 3\n```\n"
        let empty = build(source)
        #expect(empty.elements().contains { $0.role == .code })
        let pending = build(source) { $0.fencePlaceholder("Chart", Self.placeholder) }
        #expect(pending.element(byKey: "chart-loading") != nil)
        let drawn = build(source) {
            $0.fencePlaceholder("chart", Self.placeholder).fenceRenderer("CHART", Self.chart)
        }
        #expect(drawn.element(byKey: "chart-loading") == nil)
        #expect(drawn.element(byKey: "custom-chart") != nil)
        let skipped = build(source) {
            $0.fencePlaceholder("chart", Self.placeholder).fenceRenderer("chart") { _, _ in nil }
        }
        #expect(skipped.element(byKey: "chart-loading") == nil)
        #expect(skipped.elements().contains { $0.role == .code })
        let reset = build(source) { $0.fenceRenderer("chart", Self.chart).renderers(.init()) }
        #expect(reset.element(byKey: "custom-chart") == nil)
    }

    @Test func openFencesReceiveMotionWidthAndIndexAndSkipDisplayMath() throws {
        let doc = "```rust\nfn demo() {}\n```\n\n```math\n1+2"
        let recorder = Recorder()
        let rt = build(doc) {
            $0.streaming().streamingMotion(false).scrollWide()
                .mathRenderer(Self.math).fencePlaceholder("LATEX") { code, context in
                    recorder.add(context)
                    return Self.placeholder(code, context)
                }
        }
        #expect(rt.element(byKey: "custom-math") == nil)
        #expect(rt.element(byKey: "chart-loading") != nil)
        let context = try #require(recorder.seen.first)
        #expect(context.streaming && context.open && context.scrollWide)
        #expect(!context.streamingMotion)
        #expect(context.availableWidth == 675)
        #expect(context.index == 1 && context.language == "math")
        #expect(context.ink == context.style.text)
        #expect(context.style.diagramPaint() == context.style.diagram)
        #expect(context.style.wideEdgeFade() == context.style.wideFade)
        let explicit = build(doc) { $0.streaming().mathRenderer(Self.math).fenceRenderer("math", Self.chart) }
        #expect(explicit.element(byKey: "custom-chart") != nil)
    }

    @Test func registryWakesClientsAndUpdatesOpenDocumentAfterInstallAndRemoval() {
        MarkdownRegistry.$shared.withValue(MarkdownRegistry()) {
            let recorder = Recorder()
            let client = RendererClient()
            let second = RendererClient()
            client.setWaker { recorder.woke() }
            #expect(!client.changed() && !second.changed())
            #expect(!uninstallFence("CHART"))
            #expect(recorder.generations.isEmpty)
            let doc = """
            Equation $e^x$ inline.

            ```mermaid
            flowchart TD
              A --> B
            ```

            ```mermaid
            unknown_kind
            ```

            ```math
            x^2 + y^2
            ```

            ```latex
            ERR
            ```

            ```chart
            10,20,30
            ```
            """
            installFencePlaceholder("chart", Self.placeholder)
            let runtime = build(doc)
            #expect(runtime.element(byKey: "chart-loading") != nil)
            #expect(runtime.element(byKey: "custom-diagram") == nil)
            let before = rendererGeneration()
            installDiagramRenderer(Self.diagram)
            installMathRenderer(Self.math)
            installInlineMathRenderer(Self.inline)
            installFence("Chart", Self.chart)
            #expect(rendererGeneration() == before + 4)
            #expect(hasDiagramRenderer() && hasMathRenderer())
            #expect(hasInlineMathRenderer() && hasFenceRenderer("CHART"))
            #expect(client.changed())
            #expect(!client.changed())
            #expect(second.changed())
            #expect(recorder.generations == [1, 2, 3, 4, 5])
            runtime.invalidate()
            _ = runtime.frame(at: 1.0 / 60)
            let elements = runtime.elements()
            // Swift includes transient exits in snapshots. A replacement
            // must be the only active card as soon as the registry changes.
            let keys = elements.filter { !$0.exiting }.compactMap(\.key)
            #expect(keys.contains("custom-diagram"))
            #expect(keys.contains("source"))
            #expect(keys.contains("custom-math"))
            #expect(keys.contains("custom-chart"))
            #expect(!keys.contains("chart-loading"))
            #expect(elements.contains { $0.role == .code })
            #expect(runtime.accessibilityJSON().contains("inline:$e^x$"))

            #expect(uninstallDiagramRenderer())
            #expect(uninstallMathRenderer())
            #expect(uninstallInlineMathRenderer())
            #expect(uninstallFence("chart"))
            #expect(uninstallFencePlaceholder("CHART"))
            #expect(!hasDiagramRenderer() && !hasMathRenderer())
            #expect(!hasInlineMathRenderer() && !hasFenceRenderer("chart"))
            #expect(client.changed() && second.changed())
            #expect(recorder.generations == Array(1...10))
            runtime.invalidate()
            _ = runtime.frame(at: 2.0 / 60)
            let transient = runtime.elements()
            let removed: Set<String> = ["custom-diagram", "custom-math", "custom-chart", "chart-loading"]
            #expect(transient.allSatisfy { $0.exiting || !removed.contains($0.key ?? "") })
            _ = runtime.frame(at: 1)
            let finalKeys = runtime.elements().compactMap(\.key)
            #expect(!finalKeys.contains("chart-loading"))
            #expect(!finalKeys.contains("custom-diagram"))
            #expect(!finalKeys.contains("custom-math"))
            #expect(!finalKeys.contains("custom-chart"))
        }
    }

    @Test func localRendererOutranksGlobalAndMemoReflectsEveryActiveRendererCall() {
        MarkdownRegistry.$shared.withValue(MarkdownRegistry()) {
            let source = "Paragraph\n\n```chart\n10,20,30\n```\n"
            let runtime = build(source)
            #expect(runtime.elements().contains { $0.role == .code })
            let recorder = Recorder()
            installFence("chart") { code, context in
                recorder.add(context)
                return Self.chart(code, context)
            }
            let local = build(source) { $0.fenceRenderer("chart") { _, _ in nil } }
            #expect(local.element(byKey: "custom-chart") == nil)
            #expect(recorder.seen.isEmpty)
            for index in 1...3 {
                runtime.invalidate()
                _ = runtime.frame(at: Double(index) / 60)
                #expect(runtime.element(byKey: "custom-chart") != nil)
                #expect(recorder.seen.count == index)
            }
            installFence("CHART", Self.placeholder)
            runtime.invalidate()
            _ = runtime.frame(at: 4.0 / 60)
            #expect(runtime.element(byKey: "chart-loading") != nil)
            #expect(uninstallFence("chart"))
            runtime.invalidate()
            _ = runtime.frame(at: 5.0 / 60)
            #expect(runtime.elements().contains { $0.role == .code })
        }
    }
}
