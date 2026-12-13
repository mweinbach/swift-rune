import Foundation
import Rune

// MARK: - Top-Level Mermaid Parsing & Rendering API

#if !os(WASI) || !RUNE_BROWSER_ASSETS
enum ParsedDiagram {
    case flowchart(FlowchartDiagram)
    case sequence(SequenceDiagram)
    case state(StateDiagram)
    case classDiagram(ClassDiagram)
    case er(ErDiagram)
    case gantt(GanttDiagram)
    case pie(PieDiagram)
    case mindmap(MindmapDiagram)
    case timeline(TimelineDiagram)
    case journey(JourneyDiagram)
    case git(GitGraphDiagram)
    case quadrant(QuadrantDiagram)
    case xyChart(XYChartDiagram)
    case sankey(SankeyDiagram)
    case block(BlockDiagram)
    case requirement(RequirementDiagram)
    case c4(C4Diagram)

    var title: String? {
        switch self {
        case let .flowchart(d): d.title
        case let .sequence(d): d.title
        case let .state(d): d.title
        case let .classDiagram(d): d.title
        case let .er(d): d.title
        case let .gantt(d): d.title
        case let .pie(d): d.title
        case let .mindmap(d): d.title
        case let .timeline(d): d.title
        case let .journey(d): d.title
        case let .git(d): d.title
        case let .quadrant(d): d.title
        case let .xyChart(d): d.title
        case let .sankey(d): d.title
        case let .block(d): d.title
        case let .requirement(d): d.title
        case let .c4(d): d.title
        }
    }

    var isLayered: Bool {
        switch self {
        case .flowchart, .state, .classDiagram, .er, .requirement, .c4:
            return true
        default:
            return false
        }
    }

    func withFrontTitle(_ frontTitle: String?) -> ParsedDiagram {
        guard let ft = frontTitle, title == nil else { return self }
        switch self {
        case var .flowchart(d): d.title = ft; return .flowchart(d)
        case var .sequence(d): d.title = ft; return .sequence(d)
        case var .state(d): d.title = ft; return .state(d)
        case var .classDiagram(d): d.title = ft; return .classDiagram(d)
        case var .er(d): d.title = ft; return .er(d)
        case var .gantt(d): d.title = ft; return .gantt(d)
        case var .pie(d): d.title = ft; return .pie(d)
        case var .mindmap(d): d.title = ft; return .mindmap(d)
        case var .timeline(d): d.title = ft; return .timeline(d)
        case var .journey(d): d.title = ft; return .journey(d)
        case var .git(d): d.title = ft; return .git(d)
        case var .quadrant(d): d.title = ft; return .quadrant(d)
        case var .xyChart(d): d.title = ft; return .xyChart(d)
        case var .sankey(d): d.title = ft; return .sankey(d)
        case var .block(d): d.title = ft; return .block(d)
        case var .requirement(d): d.title = ft; return .requirement(d)
        case var .c4(d): d.title = ft; return .c4(d)
        }
    }
}

struct ParsedMermaid {
    var kind: String
    var title: String?
    var diagram: ParsedDiagram
}

#endif

enum MermaidParser {
    private static let supportedKinds: Set<String> = [
        "graph", "flowchart",
        "sequenceDiagram",
        "stateDiagram", "stateDiagram-v2",
        "classDiagram", "classDiagram-v2",
        "erDiagram",
        "gantt",
        "pie",
        "mindmap",
        "timeline",
        "journey",
        "gitGraph", "gitGraph:",
        "quadrantChart",
        "xychart-beta", "xychart",
        "sankey-beta", "sankey",
        "block-beta", "block",
        "requirementDiagram",
        "C4Context", "C4Container", "C4Component", "C4Dynamic", "C4Deployment",
    ]

    static func splitHeader(_ header: String) -> (String, String) {
        if let idx = header.firstIndex(where: { $0.isWhitespace || $0 == ";" }) {
            let kind = String(header[..<idx])
            let rest = String(header[header.index(after: idx)...])
            return (kind, rest)
        }
        return (header, "")
    }

    static func isSupportedKind(_ kind: String) -> Bool {
        supportedKinds.contains(kind)
    }

    /// Read only the header, even for a long streamed diagram. The web host
    /// can reject unknown kinds without loading the optional parser.
    private static func headerToken(_ source: String) -> Substring? {
        var scanning = source[...]
        var directive = false
        var first = true
        var frontMatter = false
        while !scanning.isEmpty {
            let end = scanning.firstIndex { $0 == "\n" || $0 == "\r" || $0 == "\r\n" } ?? scanning.endIndex
            var line = scanning[..<end].drop(while: \.isWhitespace)
            scanning = scanning[end...].dropFirst()
            if directive || line.hasPrefix("%%{") {
                guard let close = line.range(of: "}%%") else {
                    directive = true
                    continue
                }
                line = line[close.upperBound...].drop(while: \.isWhitespace)
                directive = false
            }
            if line.isEmpty || line.hasPrefix("%%") { continue }
            if first || frontMatter {
                first = false
                if line.hasPrefix("---") && line.dropFirst(3).allSatisfy(\.isWhitespace) {
                    frontMatter.toggle()
                    continue
                }
                if frontMatter { continue }
            }
            return line.prefix { !$0.isWhitespace && $0 != ";" }
        }
        return nil
    }

    static func headerError(_ source: String) -> MermaidError? {
        guard let header = headerToken(source) else { return .empty }
        let kind = String(header)
        return isSupportedKind(kind) ? nil : .unsupportedDiagram(header: kind)
    }

    /// The Swift parser has always accepted classDiagram-v2. Preserve that
    /// alias when using the upstream parser without changing label text,
    /// source byte counts or line numbers.
    static func guestSource(_ source: String) -> String {
        guard let header = headerToken(source), header == "classDiagram-v2" else { return source }
        var guest = source
        guest.replaceSubrange(header.startIndex..<header.endIndex, with: "classDiagram   ")
        return guest
    }

    #if !os(WASI) || !RUNE_BROWSER_ASSETS
    /// `source`'s front-matter title, and its lines with their 1-based line numbers and indents,
    /// without comments, directives and front matter (`rune_mermaid::cleaned`).
    static func cleaned(_ source: String) -> (frontTitle: String?, lines: [SourceLine]) {
        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        var inDirective = false
        var filtered: [SourceLine] = []
        filtered.reserveCapacity(rawLines.count)

        for (idx, rawSub) in rawLines.enumerated() {
            let raw = String(rawSub)
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let indent: Int
            let text: String
            if inDirective || line.hasPrefix("%%{") {
                if let close = line.range(of: "}%%") {
                    inDirective = false
                    indent = 0
                    text = String(line[close.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    inDirective = true
                    continue
                }
            } else {
                let trimmedStart = raw.drop(while: { $0.isWhitespace })
                indent = raw.utf8.count - trimmedStart.utf8.count
                text = line
            }
            if !text.isEmpty && !text.hasPrefix("%%") {
                filtered.append(SourceLine(line: idx + 1, indent: indent, text: text))
            }
        }

        var fmTitle: String? = nil
        var startIndex = 0
        if filtered.first?.text == "---" {
            startIndex = 1
            while startIndex < filtered.count {
                let l = filtered[startIndex]
                startIndex += 1
                if l.text == "---" {
                    break
                }
                if l.text.hasPrefix("title:") {
                    let rest = String(l.text.dropFirst("title:".count))
                    let t = cleanQuoted(rest)
                    if !t.isEmpty {
                        fmTitle = t
                    }
                }
            }
        }
        let remaining = startIndex < filtered.count ? Array(filtered[startIndex...]) : []
        return (fmTitle, remaining)
    }

    /// Legacy helper retained for callers/tests inspecting stripped text + front-matter title.
    static func stripFrontMatterAndDirectives(_ source: String) -> (String, String?) {
        let (fmTitle, lines) = cleaned(source)
        let rejoined = lines.map { String(repeating: " ", count: $0.indent) + $0.text }.joined(separator: "\n")
        return (rejoined, fmTitle)
    }

    static func parse(_ source: String) -> ParsedDiagram? {
        guard let parsed = parseWith(source, maxItems: MermaidLimits.maxItems) else { return nil }
        return parsed.diagram.withFrontTitle(parsed.title)
    }

    static func parseWith(_ source: String, maxItems: Int) -> ParsedMermaid? {
        try? tryParseWith(source, maxItems: maxItems).get()
    }

    /// Runs `body`, turning any unexpected thrown error into `MermaidError.internalError`.
    internal static func guarded<T>(_ body: () throws -> T) -> Result<T, MermaidError> {
        do {
            return .success(try body())
        } catch {
            return .failure(.internalError)
        }
    }

    static func tryParseWith(_ source: String, maxItems: Int) -> Result<ParsedMermaid, MermaidError> {
        // Defensive: a bug in a parser must cost a diagram, not the app. Search asks whether a
        // fence draws without laying it out, outside the layout's own guard.
        switch guarded({ parseInner(source, maxItems: maxItems) }) {
        case let .success(result):
            return result
        case let .failure(error):
            return .failure(error)
        }
    }

    private static func parseInner(_ source: String, maxItems: Int) -> Result<ParsedMermaid, MermaidError> {
        let cap = min(max(maxItems, 1), MermaidLimits.maxItemsCeiling)
        let (fmTitle, lines) = cleaned(source)
        guard let headerLine = lines.first else {
            return .failure(.empty)
        }
        let (kind, rest) = splitHeader(headerLine.text)
        let header = SourceLine(line: headerLine.line, indent: 0, text: rest)
        let body = Array(lines.dropFirst())

        let res: Result<(String?, ParsedDiagram), ParseFail>
        switch kind {
        case "flowchart", "graph":
            res = FlowchartParser.parse(header: header, body: body, maxItems: cap).map { ($0.title, .flowchart($0)) }
        case "sequenceDiagram":
            res = SequenceParser.parse(header: header, body: body, maxItems: cap).map { ($0.title, .sequence($0)) }
        case "stateDiagram", "stateDiagram-v2":
            res = StateParser.parse(header, body, maxItems: cap).map { ($0.title, .state($0)) }
        case "classDiagram", "classDiagram-v2":
            res = ClassParser.parse(header, body, maxItems: cap).map { ($0.title, .classDiagram($0)) }
        case "erDiagram":
            res = ErParser.parse(header, body, maxItems: cap).map { ($0.title, .er($0)) }
        case "gantt":
            res = GanttParser.parse(header: header, body: body, maxItems: cap).map { ($0.title, .gantt($0)) }
        case "pie":
            res = PieParser.parse(header: header, body: body, maxItems: cap).map { ($0.title, .pie($0)) }
        case "mindmap":
            res = MindmapParser.parse(body: body, maxItems: cap).map { (nil, .mindmap($0)) }
        case "timeline":
            res = TimelineParser.parse(header: rest, body: body, maxItems: cap).map { ($0.title, .timeline($0)) }
        case "journey":
            res = JourneyParser.parse(body, maxItems: cap).map { ($0.title, .journey($0)) }
        case "gitGraph", "gitGraph:":
            res = GitParser.parse(header: rest, body: body, maxItems: cap).map { (nil, .git($0)) }
        case "quadrantChart":
            res = QuadrantParser.parse(body, maxItems: cap).map { ($0.title, .quadrant($0)) }
        case "xychart-beta", "xychart":
            res = XYChartParser.parse(header: rest, body: body, maxItems: cap).map { ($0.title, .xyChart($0)) }
        case "sankey-beta", "sankey":
            res = SankeyParser.parse(body, maxItems: cap).map { (nil, .sankey($0)) }
        case "block-beta", "block":
            res = BlockParser.parse(body, maxItems: cap).map { (nil, .block($0)) }
        case "requirementDiagram":
            res = RequirementParser.parse(body, maxItems: cap).map { (nil, .requirement($0)) }
        case "C4Context", "C4Container", "C4Component", "C4Dynamic", "C4Deployment":
            res = C4Parser.parse(header: kind, body: body, maxItems: cap).map { ($0.title, .c4($0)) }
        default:
            return .failure(.unsupportedDiagram(header: kind))
        }

        switch res {
        case let .success((bodyTitle, diagram)):
            return .success(ParsedMermaid(kind: kind, title: bodyTitle ?? fmTitle, diagram: diagram))
        case let .failure(fail):
            return .failure(fail.intoError(diagram: kind))
        }
    }
    #endif
}

/// Whether `source` parses as a supported diagram under the default item limit (400)
/// (`rune_mermaid::supported`).
public func supportedMermaid(_ source: String) -> Bool {
    #if os(WASI) && RUNE_BROWSER_ASSETS
    MermaidParser.headerError(source) == nil && MermaidBrowser.supported(source, maxItems: MermaidLimits.maxItems)
    #else
    MermaidParser.parseWith(source, maxItems: MermaidLimits.maxItems) != nil
    #endif
}

/// Whether `source` parses as a supported diagram under `style`'s settings (such as
/// `MermaidTheme.maxItems`) (`rune_mermaid::supported_with`).
public func supportedWith(_ source: String, style: MermaidTheme) -> Bool {
    #if os(WASI) && RUNE_BROWSER_ASSETS
    MermaidParser.headerError(source) == nil && MermaidBrowser.supported(source, maxItems: style.maxItems)
    #else
    MermaidParser.parseWith(source, maxItems: style.maxItems) != nil
    #endif
}

/// Whether `source`, the complete lines of a diagram still arriving, may draw once more arrive.
public func mayDrawMermaid(_ source: String) -> Bool {
    #if os(WASI) && RUNE_BROWSER_ASSETS
    if MermaidBrowser.isFailed { return false }
    #endif
    if case .unsupportedDiagram = MermaidParser.headerError(source) { return false }
    return true
}

/// Whether this prefix can grow into a diagram, even if the header has not arrived yet.
public func mayDraw(_ source: String) -> Bool {
    mayDrawMermaid(source)
}

/// Whether the complete diagram parses under the default item limit.
public func supported(_ source: String) -> Bool {
    supportedMermaid(source)
}

/// Whether `source` parses cleanly as a supported Mermaid diagram.
public func canRenderMermaid(_ source: String) -> Bool {
    supportedMermaid(source)
}

func resolvedHover(_ hover: (MermaidHover, Color)?, theme: MermaidTheme) -> (MermaidHover, Color)? {
    let pair = hover ?? (.edges, theme.text.alpha(0.9))
    return pair.0 == .off ? nil : pair
}

/// Render a Mermaid diagram into a card `El<State>`, or `nil` if unsupported/invalid.
public func renderMermaid<State>(
    _ source: String,
    theme: MermaidTheme = .neutral(dark: false),
    hover: (MermaidHover, Color)? = nil
) -> El<State>? {
    try? tryRenderMermaid(source, theme: theme, hover: hover).get()
}

/// Like ``renderMermaid(_:theme:hover:)``, returning a ``MermaidError`` explaining why `source`
/// produced no diagram.
public func tryRenderMermaid<State>(
    _ source: String,
    theme: MermaidTheme = .neutral(dark: false),
    hover: (MermaidHover, Color)? = nil
) -> Result<El<State>, MermaidError> {
    let resolved = resolvedHover(hover, theme: theme)
    return MermaidScenes.built(source, theme: theme, hover: resolved, prev: nil).result.map { shared in
        shared.scene.el(paint: theme, streaming: false)
    }
}

/// Upstream-named `render`: renders `source` in `style` with default edge hover, or `nil` on error.
public func render<State>(
    _ source: String,
    style: MermaidTheme = .neutral(dark: false)
) -> El<State>? {
    try? tryRender(source, style: style).get()
}

/// Upstream-named `try_render`: renders `source` in `style` with default edge hover, returning a
/// ``MermaidError`` on failure.
public func tryRender<State>(
    _ source: String,
    style: MermaidTheme = .neutral(dark: false)
) -> Result<El<State>, MermaidError> {
    tryRenderWithHover(source, style: style, hover: .edges, color: style.text.alpha(0.9))
}

/// Upstream-named `render_with_hover`: renders `source` with explicit hover mode and highlight
/// color, or `nil` on failure.
public func renderWithHover<State>(
    _ source: String,
    style: MermaidTheme,
    hover: MermaidHover,
    color: Color
) -> El<State>? {
    try? tryRenderWithHover(source, style: style, hover: hover, color: color).get()
}

/// Upstream-named `try_render_with_hover`: renders `source` with explicit hover mode and highlight
/// color, returning a ``MermaidError`` on failure.
public func tryRenderWithHover<State>(
    _ source: String,
    style: MermaidTheme,
    hover: MermaidHover,
    color: Color
) -> Result<El<State>, MermaidError> {
    let pair: (MermaidHover, Color)? = hover != .off ? (hover, color) : nil
    return MermaidScenes.built(source, theme: style, hover: pair, prev: nil).result.map { shared in
        shared.scene.el(paint: style, streaming: false)
    }
}

/// Render a growing diagram, keeping the existing layout stable as lines arrive.
public func renderStreaming<State>(
    _ source: String,
    style: MermaidTheme,
    hover: MermaidHover,
    color: Color
) -> El<State>? {
    renderMermaidStreaming(source, theme: style, hover: (hover, color))
}

/// Settle the final streamed diagram into the same layout as a complete diagram.
public func renderStreamed<State>(
    _ source: String,
    style: MermaidTheme,
    hover: MermaidHover,
    color: Color
) -> El<State>? {
    renderMermaidStreamed(source, theme: style, hover: (hover, color))
}

/// Render a Mermaid diagram while streaming in (`steady` layout holding).
public func renderMermaidStreaming<State>(
    _ source: String,
    theme: MermaidTheme = .neutral(dark: false),
    hover: (MermaidHover, Color)? = nil
) -> El<State>? {
    let resolved = resolvedHover(hover, theme: theme)
    guard let scene = MermaidScenes.growing(source, theme: theme, hover: resolved) else {
        return nil
    }
    return scene.el(paint: theme, streaming: true)
}

/// Render a finished streamed Mermaid diagram settled to its final layout.
public func renderMermaidStreamed<State>(
    _ source: String,
    theme: MermaidTheme = .neutral(dark: false),
    hover: (MermaidHover, Color)? = nil
) -> El<State>? {
    let resolved = resolvedHover(hover, theme: theme)
    guard let scene = MermaidScenes.built(source, theme: theme, hover: resolved, prev: nil).scene else {
        return nil
    }
    return scene.el(paint: theme, streaming: true)
}

/// Render a Mermaid diagram into a frameless `MermaidDrawing<State>`, or `nil` if unsupported/invalid.
public func renderMermaidDrawing<State>(
    _ source: String,
    theme: MermaidTheme = .neutral(dark: false),
    hover: (MermaidHover, Color)? = nil
) -> MermaidDrawing<State>? {
    try? tryRenderMermaidDrawing(source, theme: theme, hover: hover).get()
}

/// Like ``renderMermaidDrawing(_:theme:hover:)``, returning a ``MermaidError`` on failure.
public func tryRenderMermaidDrawing<State>(
    _ source: String,
    theme: MermaidTheme = .neutral(dark: false),
    hover: (MermaidHover, Color)? = nil
) -> Result<MermaidDrawing<State>, MermaidError> {
    let resolved = resolvedHover(hover, theme: theme)
    return MermaidScenes.built(source, theme: theme, hover: resolved, prev: nil).result.map { shared in
        let (drawingEl, sz): (El<State>, Vec2) = shared.scene.drawing(paint: theme)
        return MermaidDrawing(el: drawingEl, size: sz, shared: shared, style: theme)
    }
}

/// Upstream-named `render_drawing`: frameless drawing with explicit hover mode and color,
/// or `nil` on failure.
public func renderDrawing<State>(
    _ source: String,
    style: MermaidTheme,
    hover: MermaidHover,
    color: Color
) -> MermaidDrawing<State>? {
    try? tryRenderDrawing(source, style: style, hover: hover, color: color).get()
}

/// Upstream-named `try_render_drawing`: frameless drawing with explicit hover mode and color,
/// returning a ``MermaidError`` on failure.
public func tryRenderDrawing<State>(
    _ source: String,
    style: MermaidTheme,
    hover: MermaidHover,
    color: Color
) -> Result<MermaidDrawing<State>, MermaidError> {
    let pair: (MermaidHover, Color)? = hover != .off ? (hover, color) : nil
    return MermaidScenes.built(source, theme: style, hover: pair, prev: nil).result.map { shared in
        let (drawingEl, sz): (El<State>, Vec2) = shared.scene.drawing(paint: style)
        return MermaidDrawing(el: drawingEl, size: sz, shared: shared, style: style)
    }
}

/// Renders `source` in `style` as a static, self-contained framed-card SVG document (surface fill,
/// border, padding, title, fitted scale/viewBox, paths, and measured `<text>` labels, with no
/// scripts, images, external fonts, or `url()` references), or `nil` when `source` is outside the
/// supported subset (`rune_mermaid::render_svg`).
public func renderSvg(
    _ source: String,
    style: MermaidTheme = .neutral(dark: false)
) -> String? {
    try? tryRenderSvg(source, style: style).get()
}

/// Like ``renderSvg(_:style:)``, returning a ``MermaidError`` explaining why `source` produced
/// no diagram (`rune_mermaid::try_render_svg`).
public func tryRenderSvg(
    _ source: String,
    style: MermaidTheme = .neutral(dark: false)
) -> Result<String, MermaidError> {
    #if os(WASI) && RUNE_BROWSER_ASSETS
    MermaidBrowser.svg(source, style: style, framed: true)
    #else
    MermaidScenes.built(source, theme: style, hover: nil, prev: nil).result.map { shared in
        MermaidSVG.render(shared.scene, paint: style, framed: true)
    }
    #endif
}

/// Like ``renderSvg(_:style:)``, emitting only the title and fitted diagram without the card frame
/// or card padding (`rune_mermaid::render_svg_bare`).
public func renderSvgBare(
    _ source: String,
    style: MermaidTheme = .neutral(dark: false)
) -> String? {
    try? tryRenderSvgBare(source, style: style).get()
}

/// Like ``renderSvgBare(_:style:)``, returning a ``MermaidError`` explaining why `source` produced
/// no diagram (`rune_mermaid::try_render_svg_bare`).
public func tryRenderSvgBare(
    _ source: String,
    style: MermaidTheme = .neutral(dark: false)
) -> Result<String, MermaidError> {
    #if os(WASI) && RUNE_BROWSER_ASSETS
    MermaidBrowser.svg(source, style: style, framed: false)
    #else
    MermaidScenes.built(source, theme: style, hover: nil, prev: nil).result.map { shared in
        MermaidSVG.render(shared.scene, paint: style, framed: false)
    }
    #endif
}

#if !os(WASI) || !RUNE_BROWSER_ASSETS
func tryRenderScene(
    _ source: String,
    theme: MermaidTheme,
    hover: (MermaidHover, Color)? = nil
) -> Result<MermaidScene, MermaidError> {
    switch MermaidParser.tryParseWith(source, maxItems: theme.maxItems) {
    case let .failure(err):
        return .failure(err)
    case let .success(parsed):
        guard let scene = renderScene(parsed.diagram, theme: theme, hover: hover) else {
            if parsed.diagram.isLayered {
                return .failure(.layoutLimitExceeded(diagram: parsed.kind))
            } else {
                return .failure(.noItems(diagram: parsed.kind, line: nil, statement: nil))
            }
        }
        return .success(scene.withTitle(parsed.title))
    }
}

func renderScene(
    _ parsed: ParsedDiagram,
    theme: MermaidTheme,
    hover: (MermaidHover, Color)? = nil
) -> MermaidScene? {
    switch parsed {
    case let .flowchart(d):
        return FlowchartParser.draw(d, paint: theme, hover: hover)
    case let .sequence(d):
        return SequenceDrawer.draw(d, paint: theme)
    case let .state(d):
        return StateDrawer.draw(d, paint: theme, hover: hover)
    case let .classDiagram(d):
        return ClassDrawer.draw(d, paint: theme, hover: hover)
    case let .er(d):
        return ErDrawer.draw(d, paint: theme, hover: hover)
    case let .gantt(d):
        return GanttParser.draw(d, paint: theme)
    case let .pie(d):
        return PieParser.draw(d, paint: theme)
    case let .mindmap(d):
        return MindmapParser.draw(d, paint: theme)
    case let .timeline(d):
        return TimelineParser.draw(d, paint: theme)
    case let .journey(d):
        return JourneyParser.draw(d, paint: theme)
    case let .git(d):
        return GitParser.draw(d, paint: theme)
    case let .quadrant(d):
        return QuadrantParser.draw(d, paint: theme)
    case let .xyChart(d):
        return XYChartParser.draw(d, paint: theme)
    case let .sankey(d):
        return SankeyParser.draw(d, paint: theme)
    case let .block(d):
        return BlockParser.draw(d, paint: theme)
    case let .requirement(d):
        return RequirementParser.draw(d, paint: theme, hover: hover)
    case let .c4(d):
        return C4Parser.draw(d, paint: theme, hover: hover)
    }
}
#endif
