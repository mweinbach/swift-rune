import Rune

// Module-level names match the public Markdown surface in rune-kit-core.
public typealias Case = MarkdownCase
public typealias Highlight = MarkdownHighlight
public typealias ImageFrame = MarkdownImageFrameContext
public typealias DiagramPaint = MarkdownDiagramPaint

extension MarkdownStyle {
    public func diagramPaint() -> DiagramPaint { diagram }
    public func mathRasterScale() -> Float { mathScale }
    public func wideEdgeFade() -> Float { wideFade }
    public func bodyTextStyle() -> TextStyle { body }
    public func baseTextColor() -> Color { text }
}

/// The renderer receives the original info-string language and the space
/// remaining after the surrounding quote and list insets.
public struct FenceContext: Sendable {
    public let language: String
    public let style: MarkdownStyle
    public let ink: Color
    public let availableWidth: Float?
    public let streaming: Bool
    public let streamingMotion: Bool
    public let open: Bool
    public let scrollWide: Bool
    public let index: Int

    public init(
        language: String, style: MarkdownStyle, ink: Color, availableWidth: Float? = nil,
        streaming: Bool = false, streamingMotion: Bool = false, open: Bool = false,
        scrollWide: Bool = false, index: Int = 0
    ) {
        self.language = language
        self.style = style
        self.ink = ink
        self.availableWidth = availableWidth
        self.streaming = streaming
        self.streamingMotion = streamingMotion
        self.open = open
        self.scrollWide = scrollWide
        self.index = index
    }
}

public struct InlineMathContext: Sendable {
    public let style: MarkdownStyle
    public let font: TextStyle
    public let ink: Color
    public let scale: Float

    public init(style: MarkdownStyle, font: TextStyle, ink: Color, scale: Float) {
        self.style = style
        self.font = font
        self.ink = ink
        self.scale = scale
    }
}

public typealias FenceRenderer = @Sendable (_ source: String, _ context: FenceContext) -> El<Void>?
public typealias FenceRendererFn = FenceRenderer
public typealias SharedFenceRenderer = FenceRenderer
public typealias InlineMathRenderer = @Sendable (_ source: String, _ context: InlineMathContext) -> InlineImage?
public typealias InlineMathRendererFn = InlineMathRenderer
public typealias SharedInlineMathRenderer = InlineMathRenderer

/// Registry keys use ASCII case folding, matching fenced-code info strings.
func markdownFenceKey(_ language: String) -> String {
    if !language.utf8.contains(where: { $0 >= 65 && $0 <= 90 }) { return language }
    return String(decoding: language.utf8.map { $0 >= 65 && $0 <= 90 ? $0 + 32 : $0 }, as: UTF8.self)
}

/// Reusable overrides for one document. A renderer returning nil opts into a
/// literal source fallback. Placeholders run only while a renderer is absent.
public struct MarkdownRenderers: Sendable {
    public private(set) var id: UInt64 = 0
    var diagram: FenceRenderer?
    var math: FenceRenderer?
    var inlineMath: InlineMathRenderer?
    var fences: [String: FenceRenderer] = [:]
    var placeholders: [String: FenceRenderer] = [:]

    public init() {}

    public var isEmpty: Bool {
        diagram == nil && math == nil && inlineMath == nil && fences.isEmpty && placeholders.isEmpty
    }

    private func changing(_ update: (inout Self) -> Void) -> Self {
        var result = self
        update(&result)
        result.id = MarkdownRegistry.shared.nextID()
        return result
    }

    public func withDiagram(_ renderer: @escaping FenceRenderer) -> Self {
        changing { $0.diagram = renderer }
    }

    public func withMath(_ renderer: @escaping FenceRenderer) -> Self {
        changing { $0.math = renderer }
    }

    public func withInlineMath(_ renderer: @escaping InlineMathRenderer) -> Self {
        changing { $0.inlineMath = renderer }
    }

    public func withFence(_ language: String, _ renderer: @escaping FenceRenderer) -> Self {
        changing { $0.fences[markdownFenceKey(language)] = renderer }
    }

    public func withFencePlaceholder(_ language: String, _ renderer: @escaping FenceRenderer) -> Self {
        changing { $0.placeholders[markdownFenceKey(language)] = renderer }
    }

    var diagramRenderer: FenceRenderer? { diagram ?? fences["mermaid"] }
    var hasDiagram: Bool { diagramRenderer != nil || placeholders["mermaid"] != nil }
    var hasCodeOrMath: Bool { math != nil || !fences.isEmpty || !placeholders.isEmpty }

    func codeRenderer(_ language: String, open: Bool) -> FenceRenderer? {
        if !fences.isEmpty, let renderer = fences[markdownFenceKey(language)] { return renderer }
        return !open && KitMath.isMathFence(language) ? math : nil
    }

    func codePlaceholder(_ language: String) -> FenceRenderer? {
        guard !placeholders.isEmpty else { return nil }
        if let placeholder = placeholders[markdownFenceKey(language)] { return placeholder }
        return KitMath.isMathFence(language) ? (placeholders["math"] ?? placeholders["latex"]) : nil
    }

    func hasCodeHook(_ language: String?) -> Bool {
        guard hasCodeOrMath, let language else { return false }
        return codeRenderer(language, open: false) != nil || codePlaceholder(language) != nil
    }
}

extension Markdown {
    public func renderers(_ renderers: MarkdownRenderers) -> Self {
        var copy = self
        copy.rendererOverrides = renderers.isEmpty ? nil : renderers
        return copy
    }

    public func diagramRenderer(_ renderer: @escaping FenceRenderer) -> Self {
        renderers((rendererOverrides ?? .init()).withDiagram(renderer))
    }

    public func mathRenderer(_ renderer: @escaping FenceRenderer) -> Self {
        renderers((rendererOverrides ?? .init()).withMath(renderer))
    }

    public func inlineMathRenderer(_ renderer: @escaping InlineMathRenderer) -> Self {
        renderers((rendererOverrides ?? .init()).withInlineMath(renderer))
    }

    public func fenceRenderer(_ language: String, _ renderer: @escaping FenceRenderer) -> Self {
        renderers((rendererOverrides ?? .init()).withFence(language, renderer))
    }

    public func fencePlaceholder(_ language: String, _ renderer: @escaping FenceRenderer) -> Self {
        renderers((rendererOverrides ?? .init()).withFencePlaceholder(language, renderer))
    }
}

extension MarkdownView {
    public func renderers(_ renderers: MarkdownRenderers) -> Self {
        var copy = self
        copy.config = config.renderers(renderers)
        return copy
    }

    public func diagramRenderer(_ renderer: @escaping FenceRenderer) -> Self {
        var copy = self
        copy.config = config.diagramRenderer(renderer)
        return copy
    }

    public func mathRenderer(_ renderer: @escaping FenceRenderer) -> Self {
        var copy = self
        copy.config = config.mathRenderer(renderer)
        return copy
    }

    public func inlineMathRenderer(_ renderer: @escaping InlineMathRenderer) -> Self {
        var copy = self
        copy.config = config.inlineMathRenderer(renderer)
        return copy
    }

    public func fenceRenderer(_ language: String, _ renderer: @escaping FenceRenderer) -> Self {
        var copy = self
        copy.config = config.fenceRenderer(language, renderer)
        return copy
    }

    public func fencePlaceholder(_ language: String, _ renderer: @escaping FenceRenderer) -> Self {
        var copy = self
        copy.config = config.fencePlaceholder(language, renderer)
        return copy
    }
}
