import Foundation
import RuneMotion
import RunePreview
import RuneRef
import RuneTaffy

/// One element of an exported static HTML tree (`--html`), in document order.
public struct ExportNode: Sendable, Equatable {
    public struct Declaration: Sendable, Equatable {
        public var property: String
        public var value: String

        public init(_ property: String, _ value: String) {
            self.property = property
            self.value = value
        }
    }

    public var path: String
    public var depth: Int
    public var tag: String
    /// Attributes besides `class`, already escaped (e.g. ` id="views" href="..."`).
    public var attrs: String
    /// Inner HTML for text and shapes; children follow otherwise.
    public var inner: String
    /// CSS declarations, property then value.
    public var decls: [Declaration]
    /// Laid-out width in points, which an image's `sizes` follows across widths.
    public var width: Float
    /// A text element: its children are inline runs, not elements.
    public var text: Bool

    public init(
        path: String,
        depth: Int,
        tag: String,
        attrs: String = "",
        inner: String = "",
        decls: [Declaration] = [],
        width: Float,
        text: Bool
    ) {
        self.path = path
        self.depth = depth
        self.tag = tag
        self.attrs = attrs
        self.inner = inner
        self.decls = decls
        self.width = width
        self.text = text
    }
}

/// Inline hyperlink byte range within a text element (`[utf8Start, utf8End)` -> `url`).
public struct HTMLLink: Sendable, Equatable, Hashable {
    public var startUTF8: Int
    public var endUTF8: Int
    public var url: String

    public init(_ range: Range<Int>, url: String) {
        self.startUTF8 = range.lowerBound
        self.endUTF8 = range.upperBound
        self.url = url
    }
}

/// Proportional gradient specification for CSS radial/angled background export.
public struct HTMLGradientSpec: Sendable, Equatable {
    public enum Geometry: Sendable, Equatable {
        case radial(center: Vec2, radius: Vec2)
        case linear(angleRadians: Float)
        /// Conic sweep (`GradientGeometry::Conic`): normalized centre, CSS start angle in radians.
        case conic(center: Vec2, fromAngle: Float)
    }

    public var geometry: Geometry
    public var stops: [(Float, Color)]

    public init(geometry: Geometry, stops: [(Float, Color)]) {
        self.geometry = geometry
        self.stops = stops
    }

    public static func == (lhs: HTMLGradientSpec, rhs: HTMLGradientSpec) -> Bool {
        guard lhs.geometry == rhs.geometry, lhs.stops.count == rhs.stops.count else { return false }
        return zip(lhs.stops, rhs.stops).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
    }
}

/// Image `object-fit` mode for static HTML `<img>` export.
public enum HTMLObjectFit: String, Sendable, Equatable, Hashable {
    case fill
    case fit = "contain"
    case cover = "cover"
}

public extension El {
    /// Sets a raw ARIA/HTML semantic role tag string (including web landmark/table roles such as
    /// `"main"`, `"navigation"`, `"banner"`, `"contentinfo"`, `"region"`, `"article"`,
    /// `"complementary"`, `"list"`, `"listitem"`, `"figure"`, `"table"`, `"row"`, `"cell"`,
    /// `"columnheader"`, `"rowheader"`).
    func htmlRole(_ rawRole: String) -> Self {
        var copy = self
        copy.runtimeExtras["htmlRole"] = rawRole
        switch rawRole {
        case "none", "presentation": copy.role = .presentation
        case "main": copy.role = .main
        case "region": copy.role = .region
        case "navigation": copy.role = .navigation
        case "banner": copy.role = .banner
        case "complementary": copy.role = .complementary
        case "contentinfo": copy.role = .contentInfo
        case "form": copy.role = .form
        case "search": copy.role = .search
        case "heading": copy.role = .heading
        case "listitem": copy.role = .listItem
        case "row": copy.role = .row
        case "columnheader": copy.role = .columnHeader
        case "rowheader": copy.role = .rowHeader
        case "cell": copy.role = .cell
        case "image", "img": copy.role = .image
        case "link": copy.role = .link
        case "button": copy.role = .button
        case "alertdialog": copy.role = .dialog
        default: if let role = ElementRole(rawValue: rawRole) { copy.role = role }
        }
        return copy
    }

    /// Attaches inline `<a href="...">` UTF-8 byte ranges for static HTML export.
    func htmlLinks(_ links: [HTMLLink]) -> Self {
        var copy = self
        copy.runtimeExtras["htmlLinks"] = links
        return copy
    }

    /// Appends one inline `<a href="...">` UTF-8 byte range for static HTML export.
    func htmlLink(_ range: Range<Int>, _ url: String) -> Self {
        var copy = self
        var existing = (copy.runtimeExtras["htmlLinks"] as? [HTMLLink]) ?? []
        existing.append(HTMLLink(range, url: url))
        copy.runtimeExtras["htmlLinks"] = existing
        return copy
    }

    /// Allows wrapping anywhere inside long tokens (`overflow-wrap: anywhere` in HTML/CSS & native text).
    func wrapAnywhere(_ enabled: Bool = true) -> Self {
        applyWrapAnywhere(enabled)
    }

    /// Sets justified text alignment for static HTML export (`text-align: justify`).
    func textJustify(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.runtimeExtras["htmlTextJustify"] = enabled
        return copy
    }

    /// Marks subtree unselectable (`user-select: none` in page mode).
    func unselectable(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.runtimeExtras["htmlUnselectable"] = enabled
        return copy
    }

    /// Point radii and normalized center are shared by HTML and painted gradients.
    func radialGradient(center: Vec2, radius: Vec2, stops: [(Float, Color)]) -> Self {
        radialGradient(center: center, radius: .xy(radius.x, radius.y), stops: stops)
    }

    /// Records external image `src` / `srcset` / `object-fit` metadata for `<img>` export.
    func htmlImageSource(url: String, sourceSet: String? = nil, objectFit: HTMLObjectFit? = nil) -> Self {
        var copy = self
        copy.runtimeExtras["htmlImageUrl"] = url
        if let sourceSet { copy.runtimeExtras["htmlImageSrcSet"] = sourceSet }
        if let objectFit { copy.runtimeExtras["htmlImageFit"] = objectFit }
        return copy
    }
}

/// Static HTML & CSS generator (`--html`, `--html-widths`, `--html-template`).
public enum ToolingHTML {
    public static let settleFrames: Int = 240
    public static let cssMarker = "<!-- rune:css -->"
    public static let bodyMarker = "<!-- rune:body -->"
    public static let defaultTemplate =
        "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><style>:root{--rune-sans:system-ui,sans-serif;--rune-mono:ui-monospace,monospace}body{margin:0}</style><!-- rune:css --></head><body><!-- rune:body --></body></html>"

    /// Escapes HTML text and attribute values.
    public static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count)
        for ch in s.unicodeScalars {
            switch ch {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            case "\"": out.append("&quot;")
            case "'": out.append("&#39;")
            default: out.unicodeScalars.append(ch)
            }
        }
        return out
    }

    /// Places `css` and `body` into `template` at `<!-- rune:css -->` and `<!-- rune:body -->`,
    /// or before `</head>` and immediately after `<body...>` when markers are absent.
    public static func fill(template: String, css: String, body: String) -> String {
        let style = "<style data-rune-static>\(escapeStaticCSS(css))</style>"
        let withCSS: String
        if let r = template.range(of: cssMarker) {
            var copy = template
            copy.replaceSubrange(r, with: style)
            withCSS = copy
        } else if let r = template.range(of: "</head>") {
            withCSS = String(template[..<r.lowerBound]) + style + String(template[r.lowerBound...])
        } else {
            withCSS = style + template
        }

        if let r = withCSS.range(of: bodyMarker) {
            var copy = withCSS
            copy.replaceSubrange(r, with: body)
            return copy
        }

        if let bodyOpen = withCSS.range(of: "<body"),
           let closeBracket = withCSS[bodyOpen.lowerBound...].firstIndex(of: ">") {
            let insertAt = withCSS.index(after: closeBracket)
            return String(withCSS[..<insertAt]) + body + String(withCSS[insertAt...])
        }
        return withCSS + body
    }

    /// Lands entrance motion and steps until settled or `settleFrames` (240 frames at 60 Hz) pass.
    public static func settle<State>(_ runtime: Runtime<State>) {
        runtime.markNeedsCommit(settle: true)
        _ = runtime.frame(at: 0.0)
        // Second initial commit lets `cx.layoutSize` / layout-read feedback observe the settled viewport.
        runtime.markNeedsCommit(settle: true)
        _ = runtime.frame(at: 0.0)
        var t = 0.0
        for _ in 0..<settleFrames {
            if !runtime.isAnimating && !runtime.hasPendingCommit { break }
            t += 1.0 / 60.0
            _ = runtime.frame(at: t)
        }
    }

    public enum ExportError: Error, LocalizedError, Equatable {
        case unknownScene(String)

        public var errorDescription: String? {
            switch self {
            case .unknownScene(let name): return "unknown scene '\(name)'"
            }
        }
    }

    /// Exports an `AppSpec` across one or more responsive widths as complete static HTML.
    public static func renderHTML<State>(
        spec: AppSpec<State>,
        widths: [Float] = [],
        height: Float? = nil,
        scale: Float = 2.0,
        dark: Bool = true,
        fitHeight: Bool = false,
        document: Bool = false,
        template: String? = nil,
        sceneName: String? = nil,
        testIdAttribute: String? = nil,
        playgroundHost: PlaygroundHost<State>? = nil,
        tooling: ToolingArgs? = nil,
        windowKey: String? = nil,
        configure: ((Runtime<State>, Waker) -> Void)? = nil
    ) throws -> (html: String, elementCount: Int, widths: [Float]) {
        let baseSize = tooling?.stageSize ?? tooling?.viewportOverride ?? spec.size
        let stageOnly = tooling?.hasPlayground == true
        if stageOnly && playgroundHost?.isEnabled != true {
            throw ToolingError.invalidArgument("--playground requires an enabled App.playground")
        }
        var resolvedWidths = widths.isEmpty ? [baseSize.x] : widths
        resolvedWidths.sort()
        var deduped: [Float] = []
        for w in resolvedWidths where deduped.last != w {
            deduped.append(w)
        }
        guard let firstWidth = deduped.first else {
            return ("", 0, [])
        }
        let targetHeight = height ?? baseSize.y
        let resolvedScale = max(0.5, scale)
        Credentials.noteHeadlessRuntime()
        var initTx = Tx()
        if let sceneName, !sceneName.isEmpty,
           spec.sceneRegistry[sceneName] == nil {
            throw ExportError.unknownScene(sceneName)
        }
        let (state, sceneSetup) = withSceneSetup {
            withSceneClock(SceneClock(now: 0, dt: 0)) {
                var initial = spec.makeState()
                if let sceneName, !sceneName.isEmpty { spec.sceneRegistry[sceneName]?(&initial, &initTx) }
                return initial
            }
        }

        let runtime = Runtime<State>(
            state: state,
            viewport: Vec2(firstWidth, targetHeight),
            pixelScale: resolvedScale,
            systemDark: dark,
            reducedMotion: tooling?.reducedMotion ?? false,
            onKey: spec.onKey,
            view: spec.view
        )
        runtime.prepareForHeadlessFrames()
        runtime.turnHooks = spec.turnHooks
        runtime.poll = spec.poll
        runtime.setOnClockChange(spec.onClockChange)
        runtime.registeredScenes = spec.sceneRegistry
        runtime.seedWindowAppearance(spec.colorScheme, override: tooling?.darkOverride)
        if let windowKey { runtime.setWindowKey(windowKey) }
        if let strictKeys = spec.strictKeys { runtime.setStrictKeys(strictKeys) }
        // The capture presets (`RUNE_CONTRAST`, `RUNE_INCREASE_CONTRAST`) as `tooling::runtime_for` applies them (#981).
        runtime.applyCapturePresets()
        runtime.applyTx(initTx, at: 0.0, markDirtyIfNotLiveOnly: false)
        runtime.mergeSceneSetup(sceneSetup)
        configure?(runtime, runtime.waker)
        tooling?.initialPreferences.apply(to: runtime)
        if let smoothing = tooling?.fontSmoothing { runtime.fontSmoothing = smoothing }
        if let tooling { runtime.textDisplayPolicy = tooling.applyingTextDisplayOverrides(to: runtime.textDisplayPolicy) }
        let ((), hostSetup) = withSceneSetup {
            withSceneClock(SceneClock(now: 0, dt: 0)) {
                runtime.runInitialSetup(spec.setupState, then: spec.setup, waker: runtime.waker)
            }
        }
        runtime.mergeSceneSetup(hostSetup)
        runtime.fitHeight = fitHeight
        if let testIdAttribute { runtime.setTestIdAttribute(testIdAttribute) }
        if document { runtime.setPageMode(true) }
        if stageOnly {
            try PlaygroundAttach.attach(
                runtime: runtime, host: playgroundHost, registry: spec.sceneRegistry,
                makeState: spec.makePlaygroundState, open: tooling?.playgroundName, openRequested: true,
                variant: tooling?.playgroundVariant, stageSize: Vec2(firstWidth, targetHeight), queueLaunch: true)
        }

        var taken: [(Float, [ExportNode])] = []
        taken.reserveCapacity(deduped.count)
        for w in deduped {
            let size = Vec2(w, targetHeight)
            runtime.setViewport(stageOnly ? runtime.windowSizeForStage(size) ?? size : size, pixelScale: resolvedScale)
            settle(runtime)
            taken.append((w, runtime.exportHTMLSnapshot(stageOnly: stageOnly).nodes))
        }
        let (body, css, count) = HTMLPageExporter.pageWithCount(taken)
        let html = fill(template: template ?? defaultTemplate, css: css, body: body)
        return (html, count, deduped)
    }

    /// Exports static HTML directly to `outputPath` (supporting CLI `--html`, `--html-widths`, `--html-template`).
    public static func exportToFile<State>(
        spec: AppSpec<State>,
        outputPath: String,
        widths: [Float] = [],
        height: Float? = nil,
        scale: Float = 2.0,
        dark: Bool = true,
        fitHeight: Bool = false,
        document: Bool = false,
        templatePath: String? = nil,
        sceneName: String? = nil,
        testIdAttribute: String? = nil,
        playgroundHost: PlaygroundHost<State>? = nil,
        tooling: ToolingArgs? = nil,
        windowKey: String? = nil,
        configure: ((Runtime<State>, Waker) -> Void)? = nil
    ) throws -> (elementCount: Int, widths: [Float]) {
        let tpl: String?
        if let templatePath {
            tpl = try String(contentsOfFile: templatePath, encoding: .utf8)
        } else {
            tpl = nil
        }
        let result = try renderHTML(
            spec: spec,
            widths: widths,
            height: height,
            scale: scale,
            dark: dark,
            fitHeight: fitHeight,
            document: document,
            template: tpl,
            sceneName: sceneName,
            testIdAttribute: testIdAttribute,
            playgroundHost: playgroundHost,
            tooling: tooling,
            windowKey: windowKey,
            configure: configure
        )
        let url = URL(fileURLWithPath: outputPath)
        let dir = url.deletingLastPathComponent()
        if !dir.path.isEmpty {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try result.html.write(to: url, atomically: true, encoding: .utf8)
        return (result.elementCount, result.widths)
    }
}

// MARK: - Page & CSS Folding

/// Multi-width CSS deduplication and responsive `@media (min-width:...)` generator.
public enum HTMLPageExporter {
    public static let baseCSS =
        "[data-rune-static],[data-rune-static] *{box-sizing:border-box;display:flex;position:relative;margin:0;padding:0;min-width:0;border:0 solid transparent}[data-rune-static] a{color:inherit;text-decoration:none}[data-rune-static] .t *{display:inline;position:static}[data-rune-static] :where(img){display:block}:where([data-rune-static]) img{height:auto}[data-rune-static] svg{display:block;position:absolute;inset:0}"

    private static let rangePrefix = ["a", "b", "c", "d", "e", "f"]

    private static func responsiveNumber(_ value: Float) -> String {
        if value.isNaN { return "NaN" }
        let raw = String(value.magnitude)
        let sign = value.sign == .minus ? "-" : ""
        if raw.hasSuffix(".0") { return sign + raw.dropLast(2) }
        guard value.isFinite, var decimal = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")) else {
            return String(value)
        }
        // Rust prints the shortest plain decimal, choosing the greater magnitude on a tie.
        // Swift's shortest representation chooses the even final digit.
        let unit = Decimal(sign: .plus, exponent: decimal.exponent, significand: 1)
        if Double((decimal + unit / 2).description) == Double(value.magnitude) {
            decimal += unit
        }
        return sign + decimal.description
    }

    private static func initialValue(for prop: String, tag: String) -> String {
        switch prop {
        case "display": return tag == "img" ? "block" : "flex"
        case "position": return "relative"
        case "min-width": return "0"
        case "border-width": return "0"
        case "margin", "padding": return "0"
        case "flex-direction": return "row"
        case "flex-wrap": return "nowrap"
        case "flex-grow", "row-gap", "column-gap", "border-radius": return "0"
        case "flex-shrink", "opacity": return "1"
        case "background", "box-shadow", "filter", "backdrop-filter", "clip-path": return "none"
        default: return "unset"
        }
    }

    private static func base36(_ value: Int) -> String {
        let digits = Array("0123456789abcdefghijklmnopqrstuvwxyz")
        var n = max(0, value)
        var out: [Character] = []
        repeat {
            out.append(digits[n % 36])
            n /= 36
        } while n > 0
        return String(out.reversed())
    }

    /// Folds snapshots taken at one or more ascending widths into HTML and CSS.
    public static func page(_ widths: [(Float, [ExportNode])]) -> (body: String, css: String) {
        let result = pageWithCount(widths)
        return (result.body, result.css)
    }

    public static func pageWithCount(
        _ widths: [(Float, [ExportNode])]
    ) -> (body: String, css: String, elementCount: Int) {
        pageWithCount(widths, budget: nil)
    }

    static func pageWithCount(
        _ widths: [(Float, [ExportNode])], budget: HTMLSnapshotBudget?
    ) -> (body: String, css: String, elementCount: Int) {
        guard !widths.isEmpty else { return ("", "", 0) }
        let flat = mergeSnapshots(widths)
        var classes: [[String: String]] = Array(repeating: [:], count: widths.count)
        var body = ""
        var open: [String] = []
        var seenIDs: Set<String> = []
        for item in flat {
            let node = item.node
            let rep = node.representative
            let found = node.found.enumerated().map { k, index in index.map { widths[k].1[$0] } }
            var props: [String] = []
            for case let n? in found {
                for decl in n.decls where !props.contains(decl.property) { props.append(decl.property) }
            }
            if found.contains(where: { $0 == nil }) && !props.contains("display") { props.append("display") }

            var names = rep.text ? ["t"] : []
            var previous: String?
            for (k, maybeNode) in found.enumerated() {
                let text: String
                if let n = maybeNode {
                    text = props.map { prop in
                        let value = n.decls.last(where: { $0.property == prop })?.value
                            ?? initialValue(for: prop, tag: rep.tag)
                        return "\(prop):\(value)"
                    }.joined(separator: ";")
                } else {
                    text = "display:none"
                }
                // Preserve the explicit image breakpoint used by Swift's
                // fractional viewport API even when the value is the reset.
                let explicitImageDisplay = rep.tag == "img" && k > 0 &&
                    maybeNode?.decls.contains { $0.property == "display" } == true &&
                    found[k - 1]?.decls.contains { $0.property == "display" } == false
                if (previous != text || explicitImageDisplay) && !(k == 0 && text.isEmpty) {
                    if let existing = classes[k][text] {
                        names.append(existing)
                    } else {
                        let prefix = k < rangePrefix.count ? rangePrefix[k] : "r\(base36(k))_"
                        let name = prefix + base36(classes[k].count)
                        classes[k][text] = name
                        budget?.addRule(name: name, text: text)
                        names.append(name)
                    }
                }
                previous = text
            }
            while open.count > item.depth, let tag = open.popLast() { body += "</\(tag)>" }
            body += "<\(rep.tag)"
            if item.depth == 0 { body += " data-rune-static" + (budget?.scrollAttribute ?? "") }
            if !names.isEmpty { body += " class=\"\(names.joined(separator: " "))\"" }
            let attrs = emittedAttributes(node, widths: widths, seenIDs: &seenIDs)
            body += attrs.text
            if attrs.hasSrcSet { body += sizes(found, widths: widths) }
            body += ">"
            if rep.tag != "img" {
                body += rep.inner
                open.append(rep.tag)
            }
            if budget?.checkPage(body: body) == false { return ("", "", 0) }
        }
        while let tag = open.popLast() { body += "</\(tag)>" }

        if budget?.checkPage(body: body) == false { return ("", "", 0) }
        var css = baseCSS
        for (k, rules) in classes.enumerated() where !rules.isEmpty {
            if k > 0 { css += "@media (min-width:\(responsiveNumber(widths[k].0))px){" }
            let sorted = rules.sorted {
                if $0.value.count != $1.value.count { return $0.value.count < $1.value.count }
                return $0.value < $1.value
            }
            for (decls, name) in sorted { css += ".\(name){\(decls)}" }
            if k > 0 { css += "}" }
        }
        return (body, css, flat.count)
    }

    private static func sizes(_ found: [ExportNode?], widths: [(Float, [ExportNode])]) -> String {
        func vw(_ k: Int) -> Float? {
            guard let node = found[k] else { return nil }
            return ceilf((node.width / widths[k].0) * 100.0)
        }
        var parts: [String] = []
        for k in (1..<widths.count).reversed() {
            if let v = vw(k) {
                parts.append("(min-width:\(responsiveNumber(widths[k].0))px) \(responsiveNumber(v))vw")
            }
        }
        parts.append("\(responsiveNumber(vw(0) ?? 100.0))vw")
        return " sizes=\"\(parts.joined(separator: ","))\""
    }
}

// MARK: - CSS & Markup Serialization

public enum HTMLCSSExporter {
    public typealias Decl = ExportNode.Declaration

    public static func num(_ v: Float) -> String {
        let rounded = (v * 100.0).rounded() / 100.0
        let normalized: Float = (rounded == 0) ? 0 : rounded
        if normalized == normalized.rounded(.towardZero),
           normalized >= Float(Int64.min / 2),
           normalized <= Float(Int64.max / 2) {
            return String(Int64(normalized))
        }
        return String(format: "%g", Double(normalized))
    }

    public static func px(_ v: Float) -> String {
        v == 0 ? "0" : "\(num(v))px"
    }

    public static func color(_ c: Color) -> String {
        c.hexString()
    }

    private static func dimCSS(_ dim: Dimension) -> String? {
        switch dim {
        case .auto: return "auto"
        case .points(let pt): return px(pt)
        case .fraction(let f): return "\(num(f * 100.0))%"
        case .minContent: return "min-content"
        case .maxContent: return "max-content"
        case .fitContent: return "fit-content"
        case .fitContentPx, .fitContentPercent: return nil
        }
    }

    public static func layout(_ style: LayoutStyle, root: Bool) -> [Decl] {
        layout(style, root: root, viewportHeight: nil)
    }

    /// A visible input contributes its authored public box, including a
    /// one-line fallback height. Never size its paint from measured content,
    /// the current edit value, placeholder text, selection or IME preedit.
    static func inputPlaceholder<State>(
        _ el: El<State>, path: String, depth: Int, inline: Bool, root: Bool, viewportHeight: Float?,
        reducedTransparency: Bool = false
    ) -> ExportNode {
        let style = el.layout
        var declarations = layout(style, root: root, viewportHeight: viewportHeight)
        func fixed(_ dimension: Dimension) -> Float? {
            guard case .points(let value) = dimension, value.isFinite else { return nil }
            return max(0, value)
        }
        func publicSize(_ dimension: Dimension, _ minimum: Dimension, _ maximum: Dimension) -> Float {
            max(fixed(minimum) ?? 0, min(fixed(dimension) ?? 0, fixed(maximum) ?? .infinity))
        }
        var fallback: Float = 0
        if !root, !style.displayNone, style.aspectRatio == nil,
           style.height == .auto || style.height == .fitContent, style.minHeight == .auto,
           !style.isAbsolute || style.insetTop == .auto || style.insetBottom == .auto {
            let line = el.textStyle.linePx()
            let insets = [style.padding.top, style.padding.bottom, style.border.top, style.border.bottom]
                .filter { $0.isFinite && $0 > 0 }.reduce(0, +)
            let height = min(line + insets, fixed(style.maxHeight) ?? .infinity)
            if line.isFinite && line > 0 && height.isFinite && height > 0 {
                fallback = height
                var value = px(height)
                if case .fraction = style.maxHeight, let cap = dimCSS(style.maxHeight) {
                    value = "min(\(value),\(cap))"
                }
                declarations.append(Decl("min-height", value))
            }
        }
        let width = publicSize(style.width, style.minWidth, style.maxWidth)
        let height = max(fallback, publicSize(style.height, style.minHeight, style.maxHeight))
        paint(el, size: (width, height), reducedTransparency: reducedTransparency, into: &declarations)
        return ExportNode(path: path, depth: depth, tag: inline ? "span" : "div", attrs: " aria-hidden=\"true\"",
                          decls: declarations, width: 0, text: false)
    }

    /// Window roots need a definite containing block for percentage-height children.
    /// Documents and fit-height canvases keep their natural content height.
    static func layout(_ style: LayoutStyle, root: Bool, viewportHeight: Float?) -> [Decl] {
        var d: [Decl] = []
        func pushDim(_ prop: String, _ dim: Dimension, default def: String) {
            if let v = dimCSS(dim), v != def { d.append(Decl(prop, v)) }
        }
        func pushInset(_ prop: String, _ val: LengthPercentageAuto) {
            switch val {
            case .length(let points): d.append(Decl(prop, px(points)))
            case .percent(let amount): d.append(Decl(prop, "\(num(amount * 100))%"))
            case .auto: break
            }
        }

        if style.displayNone {
            d.append(Decl("display", "none"))
        } else {
            switch style.displayMode {
            case .flex: break
            case .grid: d.append(Decl("display", "grid"))
            case .block: d.append(Decl("display", "block"))
            }
        }

        switch style.direction {
        case .row: break
        case .column: d.append(Decl("flex-direction", "column"))
        case .rowReverse: d.append(Decl("flex-direction", "row-reverse"))
        case .columnReverse: d.append(Decl("flex-direction", "column-reverse"))
        }

        if style.wrapReverse {
            d.append(Decl("flex-wrap", "wrap-reverse"))
        } else if style.wrap {
            d.append(Decl("flex-wrap", "wrap"))
        }

        func alignString(_ a: AlignItems) -> String {
            switch a {
            case .normal: return "normal"
            case .flexStart: return "flex-start"
            case .flexEnd: return "flex-end"
            case .selfStart: return "self-start"
            case .selfEnd: return "self-end"
            case .start: return "flex-start"
            case .center: return "center"
            case .end: return "flex-end"
            case .stretch: return "stretch"
            case .baseline: return "baseline"
            }
        }
        func justifyString(_ j: JustifyContent) -> String {
            switch j {
            case .normal: return "normal"
            case .flexStart: return "flex-start"
            case .flexEnd: return "flex-end"
            case .stretch: return "stretch"
            case .start: return "flex-start"
            case .center: return "center"
            case .end: return "flex-end"
            case .spaceBetween: return "space-between"
            case .spaceAround: return "space-around"
            case .spaceEvenly: return "space-evenly"
            }
        }

        if style.alignItems != .stretch {
            d.append(Decl("align-items", alignString(style.alignItems)))
        }
        if let selfAlign = style.alignSelf {
            d.append(Decl("align-self", alignString(selfAlign)))
        }
        if style.justifyContent != .start {
            d.append(Decl("justify-content", justifyString(style.justifyContent)))
        }
        if let ac = style.alignContent {
            d.append(Decl("align-content", justifyString(ac)))
        }

        gridCSS(style, into: &d)
        if style.rowGap != 0 { d.append(Decl("row-gap", px(style.rowGap))) }
        if style.columnGap != 0 { d.append(Decl("column-gap", px(style.columnGap))) }
        func flex(_ value: Float) -> String { value > 0 && value < 0.01 ? String(value) : num(value) }
        if style.flexGrow != 0 { d.append(Decl("flex-grow", flex(style.flexGrow))) }
        if style.flexShrink != 1 { d.append(Decl("flex-shrink", flex(style.flexShrink))) }
        pushDim("flex-basis", style.flexBasis, default: "auto")

        if style.isAbsolute {
            d.append(Decl("position", "absolute"))
            pushInset("left", style.insetLeft)
            pushInset("right", style.insetRight)
            pushInset("top", style.insetTop)
            pushInset("bottom", style.insetBottom)
        }

        if root {
            d.append(Decl("width", "100%"))
            if let height = viewportHeight, height.isFinite && height > 0 {
                func resolved(_ dim: Dimension) -> String? {
                    switch dim {
                    case .points(let value) where value.isFinite: return px(max(0, value))
                    case .fraction(let value) where (value * height).isFinite: return px(max(0, value * height))
                    case .fitContent: return "fit-content"
                    default: return nil
                    }
                }
                d.append(Decl("height", resolved(style.height) ?? px(height)))
                if let min = resolved(style.minHeight) { d.append(Decl("min-height", min)) }
                if let max = resolved(style.maxHeight) { d.append(Decl("max-height", max)) }
            }
        } else {
            pushDim("width", style.width, default: "auto")
            pushDim("height", style.height, default: "auto")
            pushDim("min-width", style.minWidth, default: "auto")
            pushDim("min-height", style.minHeight, default: "auto")
            pushDim("max-width", style.maxWidth, default: "auto")
            pushDim("max-height", style.maxHeight, default: "auto")
        }

        if let ar = style.aspectRatio {
            d.append(Decl("aspect-ratio", num(ar)))
        }

        func shorthand(_ s: Sides) -> String? {
            let vals = [px(s.top), px(s.right), px(s.bottom), px(s.left)]
            if vals.allSatisfy({ $0 == "0" }) { return nil }
            if vals[0] == vals[2] && vals[1] == vals[3] {
                return vals[0] == vals[1] ? vals[0] : "\(vals[0]) \(vals[1])"
            }
            return vals.joined(separator: " ")
        }

        if let m = shorthand(style.margin) { d.append(Decl("margin", m)) }
        if let p = shorthand(style.padding) { d.append(Decl("padding", p)) }
        if style.borderLayout, let b = shorthand(style.border) {
            d.append(Decl("border-width", b))
        }

        if style.scrollAxes.contains(.horizontal) {
            d.append(Decl("overflow-x", "auto"))
        } else if style.clipOverflow {
            d.append(Decl("overflow-x", "clip"))
        }
        if style.scrollAxes.contains(.vertical) {
            d.append(Decl("overflow-y", "auto"))
        } else if style.clipOverflow {
            d.append(Decl("overflow-y", "clip"))
        }

        return d
    }

    public static func paint<State>(_ el: El<State>, size: (Float, Float), reducedTransparency: Bool = false, into d: inout [Decl]) {
        var layers: [String] = []
        if let image = tiledImage(el) {
            layers.append(image)
            if el._cold?.imageFilter == .nearest { d.append(Decl("image-rendering", "pixelated")) }
        }
        if let radial = el.runtimeExtra(RenderExtrasKey.radialGradient) as? RenderRadialGradientSpec {
            let center = radial.center
            let positions = radial.stops.map { ($0.offset, $0.color) }
            if let angle = radial.conicFromAngle {
                layers.append(gradientCSS(
                    .init(geometry: .conic(center: center, fromAngle: angle), stops: positions), size: size))
            } else if let radii = resolveRadialRadii(radial.radius,
                    centerLocal: Vec2(center.x * size.0, center.y * size.1), size: Vec2(size.0, size.1)) {
                layers.append(gradientCSS(
                    .init(geometry: .radial(center: center, radius: Vec2(radii.rx, radii.ry)), stops: positions),
                    size: size))
            }
        } else if let linear = el.runtimeExtra(RenderExtrasKey.linearGradient) as? RenderLinearGradientSpec {
            layers.append(gradientCSS(
                .init(geometry: .linear(angleRadians: linear.angleRadians),
                      stops: linear.stops.map { ($0.offset, $0.color) }), size: size))
        } else if let grad = el.gradient {
            switch grad {
            case let .radial(inner, outer):
                layers.append(gradientCSS(
                    HTMLGradientSpec(
                        geometry: .radial(center: Vec2(0.5, 0.5), radius: Vec2(size.0 * 0.5, size.1 * 0.5)),
                        stops: [(0.0, inner), (1.0, outer)]
                    ),
                    size: size
                ))
            case let .linear(top, bottom, angleRadians):
                if abs(angleRadians - (.pi * 0.5)) < 0.001 {
                    layers.append("linear-gradient(\(color(top)),\(color(bottom)))")
                } else {
                    let deg = angleRadians * 180.0 / .pi
                    layers.append("linear-gradient(\(num(deg))deg,\(color(top)),\(color(bottom)))")
                }
            }
        }
        if el.background.a > 0 {
            layers.append(color(el.background))
        }
        if !layers.isEmpty {
            d.append(Decl("background", layers.joined(separator: ",")))
        }

        let axes: ClipAxes = el.clipRadius != nil || el.clipCorners != nil ? .both : el.childClipAxes
        if var fade = el.clipFade, !el.clipFadeOnlyWhileMoving {
            switch el.clipAxes {
            case .both: break
            case .x: fade.y = 0; fade.w = 0
            case .y: fade.x = 0; fade.z = 0
            }
            maskCSS(fade, axes: axes, into: &d)
        }

        let r = [el.corners.topLeft, el.corners.topRight, el.corners.bottomRight, el.corners.bottomLeft]
        if r.contains(where: { $0 > 0 }) {
            let value = r.allSatisfy({ $0 == r[0] }) ? px(r[0]) : r.map(px).joined(separator: " ")
            d.append(Decl("border-radius", value))
        }

        let laidOutBorder = d.contains(where: { $0.property == "border-width" })
        var shadows: [String] = []
        if el.borderWidth > 0 && el.borderColor.a > 0 {
            if laidOutBorder {
                d.append(Decl("border-style", "solid"))
                d.append(Decl("border-color", color(el.borderColor)))
            } else if let sides = el.borderSides {
                let entries: [(Float, Float, Float)] = [
                    (0, sides.top, sides.top),
                    (-sides.right, 0, sides.right),
                    (0, -sides.bottom, sides.bottom),
                    (sides.left, 0, sides.left),
                ]
                for (x, y, w) in entries where w > 0 {
                    shadows.append("inset \(px(x)) \(px(y)) 0 0 \(color(el.borderColor))")
                }
            } else {
                shadows.append("inset 0 0 0 \(px(el.borderWidth)) \(color(el.borderColor))")
            }
        }

        for s in el.shadows where !s.isAlphaCast {
            let inset = s.inset ? "inset " : ""
            shadows.append("\(inset)\(px(s.x)) \(px(s.y)) \(px(s.blur)) \(px(s.spread)) \(color(s.color))")
        }
        if !shadows.isEmpty {
            d.append(Decl("box-shadow", shadows.joined(separator: ",")))
        }

        if el.opacity < 0.999 {
            d.append(Decl("opacity", num(el.opacity)))
        }
        if el.clipFade != nil || el.clipRadius != nil || el.clipCorners != nil {
            if !d.contains(where: { $0.property.hasPrefix("overflow") }) {
                if axes == .both {
                    d.append(Decl("overflow", "hidden"))
                } else {
                    d.append(Decl("overflow-x", axes == .x ? "clip" : "visible"))
                    d.append(Decl("overflow-y", axes == .y ? "clip" : "visible"))
                }
            }
        }
        if el.backdropBlur > 0 && !reducedTransparency {
            d.append(Decl("backdrop-filter", "blur(\(px(el.backdropBlur)))"))
        }
        var filters: [String] = []
        if el.blur > 0 { filters.append("blur(\(px(el.blur)))") }
        for s in el.shadows where s.isAlphaCast {
            filters.append("drop-shadow(\(px(s.x)) \(px(s.y)) \(px(s.blur * 0.5)) \(color(s.color)))")
        }
        if !filters.isEmpty { d.append(Decl("filter", filters.joined(separator: " "))) }
        if let polygon = slantCSS(el.slant, size: size) {
            d.append(Decl("clip-path", polygon))
        }
    }

    private static func gradientCSS(_ spec: HTMLGradientSpec, size: (Float, Float)) -> String {
        let stops = spec.stops.map { "\(color($0.1)) \(num($0.0 * 100.0))%" }.joined(separator: ",")
        switch spec.geometry {
        case let .radial(center, radius):
            func pct(_ r: Float, _ side: Float) -> String {
                side > 0 ? "\(num((r / side) * 100.0))%" : px(r)
            }
            return "radial-gradient(\(pct(radius.x, size.0)) \(pct(radius.y, size.1)) at \(num(center.x * 100.0))% \(num(center.y * 100.0))%,\(stops))"
        case let .linear(angle):
            let deg = angle * 180.0 / .pi
            return "linear-gradient(\(num(deg))deg,\(stops))"
        case let .conic(center, fromAngle):
            return "conic-gradient(from \(num(fromAngle))rad at \(num(center.x * 100.0))% \(num(center.y * 100.0))%,\(stops))"
        }
    }

    private static func maskCSS(_ fade: SIMD4<Float>, axes: ClipAxes, into d: inout [Decl]) {
        func ramp(to dir: String, _ a: Float, _ z: Float) -> String? {
            if a == 0 && z == 0 { return nil }
            func side(_ w: Float, fromEnd: Bool) -> [String] {
                let at = fromEnd ? "calc(100% - \(px(abs(w))))" : px(abs(w))
                let edge = fromEnd ? "100%" : "0"
                var s = ["transparent \(edge)", "#000 \(at)"]
                if fromEnd { s.reverse() }
                return s
            }
            var stops = (a != 0) ? side(a, fromEnd: false) : ["#000 0"]
            stops.append(contentsOf: (z != 0) ? side(z, fromEnd: true) : ["#000 100%"])
            return "linear-gradient(to \(dir),\(stops.joined(separator: ",")))"
        }
        let layers = [ramp(to: "right", fade.x, fade.z), ramp(to: "bottom", fade.y, fade.w)].compactMap { $0 }
        guard !layers.isEmpty else { return }
        let image = layers.joined(separator: ",")
        d.append(Decl("-webkit-mask-image", image))
        d.append(Decl("mask-image", image))
        if axes != .both { d.append(Decl("mask-clip", "no-clip")) }
        if layers.count == 2 {
            d.append(Decl("-webkit-mask-composite", "source-in"))
            d.append(Decl("mask-composite", "intersect"))
        }
    }

    private static func familyCSS(_ family: FontFamily) -> String {
        switch family {
        case .systemUI: return "var(--rune-sans)"
        case .monospace, .systemMono: return "var(--rune-mono)"
        case .custom(let name): return safeFamily(name)
        }
    }

    public static func text<State>(_ el: El<State>, systemDark: Bool = true, into d: inout [Decl]) {
        let s = el.textStyle
        if !d.contains(where: { $0.property == "display" }) {
            d.append(Decl("display", "block"))
        }
        d.append(Decl("font-family", familyCSS(s.family)))
        d.append(Decl("font-size", px(s.size)))
        d.append(Decl("font-weight", num(s.weight)))
        d.append(Decl("line-height", s.lineHeightMode == .fontMetrics ? "normal" : px(s.linePx())))
        if s.letterSpacing != 0 {
            d.append(Decl("letter-spacing", px(s.letterSpacing)))
        }
        if s.italic {
            d.append(Decl("font-style", "italic"))
        }
        if let mode = el.textCaseValue { d.append(Decl("text-transform", mode.rawValue)) }
        if let align = el._cold?.textAlignY, align != .start {
            d.append(Decl("align-content", align == .center ? "center" : "end"))
        }
        let resolvedColor = el.textColor ?? Tok.theme(dark: systemDark).text
        d.append(Decl("color", color(resolvedColor)))
        // `css.rs` text-indent, else the continuation-line hanging indent (`c49e2103e`).
        if s.textIndent != 0 {
            d.append(Decl("text-indent", px(s.textIndent)))
        } else if let hang = s.hangingIndent.cssTextIndent(px: { px($0) }) {
            d.append(Decl("text-indent", hang))
        }

        switch s.align {
        case .leading: break
        case .center: d.append(Decl("text-align", "center"))
        case .trailing: d.append(Decl("text-align", "right"))
        case .justified: d.append(Decl("text-align", "justify"))
        }
        if (el.runtimeExtras["htmlTextJustify"] as? Bool) == true {
            d.append(Decl("text-align", "justify"))
        }
        textFxCSS(el, into: &d)
        if s.wrap == .ellipsis {
            d.append(Decl("white-space", "pre"))
            d.append(Decl("overflow", "hidden"))
            d.append(Decl("text-overflow", "ellipsis"))
        } else {
            d.append(Decl("white-space", s.wrap == .wrap ? "pre-wrap" : "pre"))
            if s.wrapAnywhere || (el.runtimeExtras["htmlWrapAnywhere"] as? Bool) == true {
                d.append(Decl("overflow-wrap", "anywhere"))
            }
            if (s.pretty ?? TextSystem.prettyWrap) && !el.isWrapGreedy && !el.isSecure &&
                s.align != .justified && el.runtimeExtras["htmlTextJustify"] as? Bool != true {
                d.append(Decl("text-wrap-style", "pretty"))
            }
        }
        if s.monoTabColumns != defaultMonoTabColumns,
           s.family == .monospace || s.family == .systemMono || el.richSpans?.contains(where: \.monospace) == true {
            d.append(Decl("tab-size", String(s.monoTabColumns)))
        }
    }

    public static func textHTML<State>(_ el: El<State>) -> String {
        textHTML(el, budget: nil)
    }

    static func textHTML<State>(_ el: El<State>, budget: HTMLSnapshotBudget?) -> String {
        let authored = el.runtimeExtras["htmlLinks"] as? [HTMLLink] ?? []
        var links = authored.compactMap { link -> HTMLLink? in
            guard link.startUTF8 < link.endUTF8, let href = WebURLSecurity.checkHref(link.url) else { return nil }
            return HTMLLink(link.startUTF8..<link.endUTF8, url: href)
        }
        for link in el.textLinks {
            if let href = A11ySpokenText.resolvedLinkHref(id: link.id, href: link.href, policy: .relative)
                .flatMap(WebURLSecurity.checkHref) {
                links.append(HTMLLink(link.byteRange, url: href))
            }
        }
        let spanStyles = el.textStyle.spanStyles
        let cases = el.caseRangeOverrides
        let decorations = el.textDecorations
        let nowrap = el.textStyle.noWrapRanges
        let uncopied = el.uncopiedRanges
        let images = el.pillChips.filter { $0.inlineImage != nil && $0.replacedImageLabel != nil }
        func render(_ content: String, _ spans: [(start: Int, end: Int, span: TextSpan)]) -> String {
            renderContentWithLinks(content, spanRanges: spans, links: links, spanStyles: spanStyles,
                                   defaultCase: el.textCaseValue, caseRanges: cases, decorations: decorations,
                                   nowrap: nowrap, uncopied: uncopied, images: images, paragraph: el.textStyle, budget: budget)
        }
        if let colors = el.compactColors, let text = el.plainText {
            return render(text, colors.map { ($0.start, $0.end, TextSpan("", color: $0.color)) })
        }
        if let spans = el.richSpans {
            if let budget, uncopied.isEmpty && images.isEmpty {
                var count = 0
                for span in spans {
                    count += span.text.utf8.count
                    guard budget.fits(count) else { return "" }
                }
            }
            let full = spans.map(\.text).joined()
            // Flatten spans into UTF-8 ranges so links split cleanly across spans too.
            var spanRanges: [(start: Int, end: Int, span: TextSpan)] = []
            var cursor = 0
            for sp in spans {
                let len = sp.text.utf8.count
                spanRanges.append((cursor, cursor + len, sp))
                cursor += len
            }
            return render(full, spanRanges)
        }
        let plain = el.plainText ?? el.liveText?.get() ?? ""
        return render(plain, [])
    }

    private static func renderContentWithLinks(
        _ content: String,
        spanRanges: [(start: Int, end: Int, span: TextSpan)],
        links: [HTMLLink],
        spanStyles: [SpanStyle] = [],
        defaultCase: TextCase? = nil,
        caseRanges: [(Range<Int>, TextCase)] = [],
        decorations: [TextDecoration] = [],
        nowrap: [Range<Int>] = [],
        uncopied: [Range<Int>] = [],
        images: [PillChip] = [],
        paragraph: TextStyle, budget: HTMLSnapshotBudget?
    ) -> String {
        if uncopied.isEmpty && images.isEmpty && budget?.fits(content.utf8.count) == false { return "" }
        if links.isEmpty && spanRanges.isEmpty && spanStyles.isEmpty && caseRanges.isEmpty && decorations.isEmpty &&
            nowrap.isEmpty && uncopied.isEmpty && images.isEmpty {
            return ToolingHTML.escape(content)
        }
        let utf8 = Array(content.utf8)
        let total = utf8.count
        let runs = TextCaseMapping.caseRuns(content, defaultCase: defaultCase, ranges: caseRanges)
        var cuts: [Int] = [0, total]
        for run in runs { cuts.append(run.range.lowerBound); cuts.append(run.range.upperBound) }
        for s in spanRanges { cuts.append(s.start); cuts.append(s.end) }
        for l in links { cuts.append(l.startUTF8); cuts.append(l.endUTF8) }
        for s in spanStyles { cuts.append(s.start); cuts.append(s.end) }
        for d in decorations { cuts.append(d.start); cuts.append(d.end) }
        for range in nowrap { cuts.append(range.lowerBound); cuts.append(range.upperBound) }
        for image in images { cuts.append(image.range.lowerBound); cuts.append(image.range.upperBound) }

        let validBounds: Set<Int> = {
            var set: Set<Int> = [0, total]
            var offset = 0
            for scalar in content.unicodeScalars {
                offset += scalar.utf8.count
                set.insert(offset)
            }
            return set
        }()
        cuts = Array(Set(cuts.filter { offset in
            validBounds.contains(offset) &&
                !images.contains { $0.range.lowerBound < offset && offset < $0.range.upperBound }
        })).sorted()

        var out = ""
        var openLink: Int? = nil
        var openNowrap: Int? = nil
        var runIndex = 0
        for k in 0..<max(0, cuts.count - 1) {
            let a = cuts[k]
            let b = cuts[k + 1]
            if a == b { continue }
            let linkIdx = links.firstIndex(where: { $0.startUTF8 <= a && b <= $0.endUTF8 })
            if linkIdx != openLink {
                if openNowrap != nil { out += "</span>"; openNowrap = nil }
                if openLink != nil { out += "</a>" }
                if let li = linkIdx {
                    out += "<a href=\"\(ToolingHTML.escape(links[li].url))\">"
                }
                openLink = linkIdx
            }
            let nowrapIndex = nowrap.firstIndex { $0.lowerBound <= a && b <= $0.upperBound }
            if nowrapIndex != openNowrap {
                if openNowrap != nil { out += "</span>" }
                if nowrapIndex != nil { out += "<span style=\"white-space:pre\">" }
                openNowrap = nowrapIndex
            }
            let slice: String
            if uncopied.isEmpty && images.isEmpty {
                slice = String(decoding: utf8[a..<b], as: UTF8.self)
            } else {
                guard let extracted = A11ySpokenText.extractSlice(content: content, range: a..<b,
                                                                 uncopied: uncopied, pills: images, mode: .export),
                      !extracted.isEmpty else { continue }
                slice = extracted
            }
            let piece = ToolingHTML.escape(slice)
            var style = ""
            let span = spanRanges.last(where: { $0.start <= a && b <= $0.end })?.span
            if let s = span {
                if let w = s.weight { style += "font-weight:\(num(w));" }
                if s.monospace { style += "font-family:var(--rune-mono);" }
                if let size = s.size { style += "font-size:\(px(size));" }
                if let c = s.color { style += "color:\(color(c));" }
                if let bg = s.background { style += "background:\(color(bg));border-radius:3px;padding:0 \(px(s.pad));" }
                if s.italic { style += "font-style:italic;" }
            }
            style += decorationCSS(decorations, start: a, end: b, span: span)
            style += SpanStyle.css(spanStyles, a, b, span: span, paragraph: paragraph, hasStyle: !style.isEmpty)
            while runIndex < runs.count && runs[runIndex].range.upperBound <= a { runIndex += 1 }
            if runIndex < runs.count, let mode = runs[runIndex].mode, mode != defaultCase {
                style += "text-transform:\(mode.rawValue);"
            }
            if style.isEmpty {
                out += piece
            } else {
                let trimmed = style.hasSuffix(";") ? String(style.dropLast()) : style
                out += "<span style=\"\(ToolingHTML.escape(trimmed))\">\(piece)</span>"
            }
            if budget?.fits(out.utf8.count) == false { return "" }
        }
        if openNowrap != nil { out += "</span>" }
        if openLink != nil { out += "</a>" }
        return out
    }

    private static func decorationCSS(
        _ decorations: [TextDecoration], start: Int, end: Int, span: TextSpan?
    ) -> String {
        var lines: Set<DecorationLine> = []
        if span?.underline == true { lines.insert(.underline) }
        if span?.overline == true { lines.insert(.overline) }
        if span?.strikethrough == true { lines.insert(.strikethrough) }
        var selected: DecorationStyle?
        var tint = span?.underline == true ? span?.underlineColor : nil
        var thickness: Float?
        var offset: Float?
        for d in decorations where d.start <= start && end <= d.end {
            lines.insert(d.line)
            selected = d.style
            if let c = d.color { tint = c }
            if let t = d.thickness { thickness = t }
            if d.line == .underline, let value = d.offset { offset = value }
        }
        guard !lines.isEmpty else { return "" }
        var names: [String] = []
        if lines.contains(.underline) { names.append("underline") }
        if lines.contains(.overline) { names.append("overline") }
        if lines.contains(.strikethrough) { names.append("line-through") }
        guard let selected else {
            let colors = tint.map { " " + color($0) } ?? ""
            return "text-decoration:\(names.joined(separator: " "))\(colors);"
        }
        var css = "text-decoration-line:\(names.joined(separator: " "));"
        let kind: String = switch selected {
        case .solid: "solid"
        case .double: "double"
        case .dotted: "dotted"
        case .dashed: "dashed"
        case .wavy: "wavy"
        }
        css += "text-decoration-style:\(kind);"
        if let tint { css += "text-decoration-color:\(color(tint));" }
        if let thickness { css += "text-decoration-thickness:\(px(thickness));" }
        if let offset { css += "text-underline-offset:\(px(offset));" }
        return css
    }
}

// MARK: - Runtime HTML Export & Page Mode

private struct HTMLWalkEntry<State> {
    let el: El<State>
    let solved: LayoutEngine.ResultNode?
    var index: Int? = nil
    let path: String
    let origin: Vec2
    let parentSelects: Bool
    let isRoot: Bool
}

public extension Runtime {
    /// Enables natural document layout and browser text selection for static HTML export.
    func setPageMode(_ enabled: Bool = true) { pageMode(enabled) }

    /// Exports the visible laid-out scene as static HTML `ExportNode`s at the runtime's current viewport.
    func exportHTMLNodes() -> [ExportNode] {
        exportHTMLSnapshot().nodes
    }

    /// Gather redaction counts and nodes in the same traversal. A secure
    /// subtree disappears entirely, an ordinary edit keeps only its box.
    func exportHTMLSnapshot(stageOnly: Bool = false) -> (nodes: [ExportNode], omittedInputNodes: Int, omittedSecureNodes: Int) {
        exportHTMLSnapshot(stageOnly: stageOnly, budget: nil)
    }

    internal func exportHTMLSnapshot(stageOnly: Bool, budget: HTMLSnapshotBudget?)
        -> (nodes: [ExportNode], omittedInputNodes: Int, omittedSecureNodes: Int) {
        let committed = elements()
        var committedByPath: [String: ElementInfo] = [:]
        committedByPath.reserveCapacity(committed.count)
        for item in committed {
            committedByPath[item.path] = item
        }

        // Capture the committed story tree, including its scoped state and environment.
        // Calling the app's root view again would lose owned stories and triggered variants.
        let rootIndex = stageOnly ? playgroundLive?.appRootIndex ?? 0 : 0
        let mounted = flatNodes.indices.contains(rootIndex) ? flatNodes[rootIndex] : nil
        let rootEl: El<State>
        if let mounted {
            rootEl = mounted.el
        } else {
            var cx = makeViewCx(focusedCaret: nil, collector: LayoutReadCollector(), layoutSource: self).cx
            rootEl = view(state, &cx)
        }
        let scrollStage = stageOnly && mounted?.parentIndex.map { flatNodes[$0].key == "playground-margin" } == true
        let contentSize = stageOnly ? mounted?.localSize ?? viewport : viewport
        let layoutCoord = RetainedLayoutCoordinator()
        // Runtime captures walk the mounted nodes in place. The CLI can
        // still request a separate responsive width or a standalone stage.
        let solvedRoot = budget != nil ? nil : layoutCoord.compute(
            root: rootEl,
            state: state,
            viewport: contentSize,
            pixelScale: pixelScale,
            textSystem: textSystem,
            fitHeight: fitHeight || scrollStage
        )

        var out: [ExportNode] = []
        var stack: [(endDepth: Int, tag: String)] = []
        var omittedInputs = 0
        var omittedSecure = 0
        let pageMode = isPageMode

        func effectiveRole(_ el: El<State>) -> String {
            (el.runtimeExtras["htmlRole"] as? String) ?? el.a11yRawRole ?? AccessibilityRoleSpec.name(of: el.role)
        }

        func containerTag(role: String) -> String? {
            if role == "note" || role == "document" { return "div" }
            return AccessibilityRoleSpec.byName[role]?.tag
        }

        func ariaRole(role: String) -> String? {
            if role == "note" || role == "document" { return role }
            return AccessibilityRoleSpec.byName[role]?.containerARIA
        }

        // Inspect an inert subtree once. Never export a placeholder for hidden content, a
        // field, a semantic control or a drawing that happens to occupy layout space.
        func layoutOnly(_ el: El<State>) -> Bool {
            guard !el.isSecure, el.handlers.editLens == nil,
                  el.plainText == nil, el.richSpans == nil, el.liveText == nil,
                  ["group", "none", "presentation"].contains(effectiveRole(el)),
                  el.a11yLabel?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
                  el.a11yHref == nil, !el.focusable, el.handlers.onClick == nil,
                  el.pixelsPayload == nil, el.iconPayload == nil, el.surfacePayload == nil,
                  el.terminalGridPayload == nil, el.shapes.isEmpty, el._cold?.shapeBuilder == nil,
                  el._cold?.webImageUrl == nil, el.runtimeExtras["htmlImageUrl"] == nil else { return false }
            return el.children.allSatisfy { $0.layout.displayNone || $0.opacity <= 0.01 || layoutOnly($0) }
        }

        func visit(_ entry: HTMLWalkEntry<State>, depth: Int, inSpacer: Bool = false) {
            let el = entry.el
            let info = committedByPath[entry.path]
            if info?.exiting == true || el.layout.displayNone { return }
            let opacity = info?.opacity ?? el.opacity
            if opacity <= 0.01 { return }
            let spacer = inSpacer || info?.inert == true || el.isInert
            if budget?.failure != nil { return }
            if let i = entry.index, flatNodes[i].isHidden || subtreeExiting(i) { return }
            let secure = el.isSecure || info?.secure == true || el.handlers.activeEditLens(in: state)?.get(state).isSecure == true
            if secure {
                if !spacer || budget != nil { omittedSecure += 1 }
                guard budget?.options.excludeSecure == false else { return }
            }
            let inline = stack.contains { ["a", "h1", "h2", "h3", "h4", "h5", "h6", "span", "p"].contains($0.tag) }
            let rootHeight = fitHeight || pageMode || scrollStage ? nil : viewport.y
            if secure || el.hasEditLens {
                if !spacer || secure {
                    if !secure { omittedInputs += 1 }
                    if budget?.reserve(5) == false { return }
                    out.append(HTMLCSSExporter.inputPlaceholder(
                        el, path: entry.path, depth: depth, inline: inline, root: entry.isRoot, viewportHeight: rootHeight,
                        reducedTransparency: cxSettings.systemReducedTransparency
                    ))
                }
                return
            }

            guard let rect = entry.solved?.layout.localRect ?? entry.index.map({ flatNodes[$0].localRect }) else { return }
            let worldX = entry.origin.x + rect.x
            let worldY = entry.origin.y + rect.y
            let width = rect.width
            let height = rect.height
            if spacer {
                let m = el.layout.margin
                let hasMargin = [m.top, m.right, m.bottom, m.left].contains { $0.isFinite && $0 > 0 }
                guard !el.layout.displayNone, !el.layout.isAbsolute, el.opacity > 0.01,
                      width > 0 || height > 0 || hasMargin, inSpacer || layoutOnly(el) else { return }
            }

            if budget?.reserve(depth == 0 ? 22 : 5) == false { return }
            if let budget, pageMode, el.layout.scrollAxes == [.horizontal],
               a11yModalMember(entry.path) != false, let x = scrollOffsets[entry.path]?.x, x.isFinite, x > 0 {
                budget.scrollX.append((entry.path, x))
            }
            let roleStr = effectiveRole(el)
            let hasText = el.plainText != nil || el.richSpans != nil || el.liveText != nil
            let isLeaf = entry.index.map { i in
                i + 1 == flatNodes.count || flatNodes[i + 1].parentIndex != i
            } ?? el.children.isEmpty
            let imageURL: String?
            if isLeaf, el._cold?.pixelsWrap == nil {
                let source = (el.runtimeExtras["htmlImageUrl"] as? String) ?? el.pixelsPayload?.sourceURLString
                imageURL = source.flatMap(WebURLSecurity.checkImageURL) ?? el.validatedWebImageURL
            } else {
                imageURL = nil
            }
            let href = el.a11yHref.flatMap(WebURLSecurity.checkHref)
            let listStart = roleStr == "list" ? el._cold?.a11yListStart : nil

            let tag: String
            if listStart != nil {
                tag = "ol"
            } else if let ct = containerTag(role: roleStr) {
                tag = ct
            } else if href != nil {
                tag = "a"
            } else if roleStr == "heading" {
                let lv = max(1, min(6, el.a11yLevel ?? 2))
                tag = "h\(lv)"
            } else if imageURL != nil {
                tag = "img"
            } else if hasText {
                tag = inline ? "span" : "p"
            } else if inline {
                tag = "span"
            } else {
                tag = "div"
            }

            var attrs = ""
            if ["a", "h1", "h2", "h3", "h4", "h5", "h6"].contains(tag) || containerTag(role: roleStr) != nil {
                if let id = webAnchorID(el.keyId) {
                    attrs += " id=\"\(id)\""
                }
            }
            if let start = listStart, start != 1 {
                attrs += " start=\"\(start)\""
            }
            var hasRole = false
            if let aria = ariaRole(role: roleStr) {
                attrs += " role=\"\(aria)\""
                hasRole = true
            }
            if let href {
                attrs += " href=\"\(ToolingHTML.escape(href))\""
            }
            let trimmedLabel = el.a11yLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
            let nonEmptyLabel = (trimmedLabel?.isEmpty == false) ? el.a11yLabel : el.a11yHelp.flatMap { $0.isEmpty ? nil : $0 }
            if let url = imageURL {
                let imageWidth = HTMLCSSExporter.num(max(0, width.rounded()))
                let imageHeight = HTMLCSSExporter.num(max(0, height.rounded()))
                attrs +=
                    " src=\"\(ToolingHTML.escape(url))\" alt=\"\(ToolingHTML.escape(nonEmptyLabel ?? ""))\" width=\"\(imageWidth)\" height=\"\(imageHeight)\" decoding=\"async\""
                if let srcset = (el.runtimeExtras["htmlImageSrcSet"] as? String) ?? el.pixelsPayload?.sourceSetString {
                    attrs += " srcset=\"\(ToolingHTML.escape(srcset))\""
                }
                if worldY > 900.0 {
                    attrs += " loading=\"lazy\""
                }
            } else if let l = nonEmptyLabel, !hasText, tag != "a" {
                let roleAttr = (roleStr == "image" || roleStr == "img") ? " role=\"img\"" : ""
                attrs += "\(roleAttr) aria-label=\"\(ToolingHTML.escape(l))\""
                hasRole = hasRole || !roleAttr.isEmpty
            }
            if !el.isA11yHidden, let description = el.a11yRoleDescription, !description.isEmpty {
                if tag != "div" && tag != "span" { hasRole = true }
                if !hasRole {
                    let control = roleStr == "button" || roleStr == "progressbar"
                        || AccessibilityRoleSpec.byName[roleStr]?.controlARIA != nil
                    if roleStr == "image" || roleStr == "img" {
                        attrs += " role=\"img\""
                        hasRole = true
                    } else if control || (roleStr == "group" && el.a11yExplicitGroup) {
                        attrs += " role=\"\(roleStr)\""
                        hasRole = true
                    }
                }
                if hasRole {
                    attrs += " aria-roledescription=\"\(ToolingHTML.escape(description))\""
                }
            }
            if !el.isA11yHidden, let current = el._cold?.a11yCurrent {
                attrs += " aria-current=\"\(current.rawValue)\""
            }
            // `El.testId` under `App.testIdAttribute` (`runtime/web/export.rs`, 320e59160).
            if !el.isA11yHidden, let ti = el.a11yTestId {
                attrs += " \(testIdAttribute)=\"\(ToolingHTML.escape(ti))\""
            }
            if el.isA11yHidden {
                attrs += " aria-hidden=\"true\""
            }

            var decls = HTMLCSSExporter.layout(el.layout, root: entry.isRoot, viewportHeight: rootHeight)
            HTMLCSSExporter.paint(el, size: (width, height), reducedTransparency: cxSettings.systemReducedTransparency, into: &decls)
            if spacer {
                attrs = " aria-hidden=\"true\""
                decls.append(ExportNode.Declaration("pointer-events", "none"))
            }
            var inner = ""
            if tag != "img" {
                if hasText {
                    HTMLCSSExporter.text(el, systemDark: systemDark, into: &decls)
                    inner = HTMLCSSExporter.textHTML(el, budget: budget)
                } else if let firstShape = el.shapes.first {
                    inner = HTMLCSSExporter.svg(firstShape, size: (width, height))
                }
                if budget?.reserve(inner.utf8.count) == false { return }
            }
            if tag == "img" {
                let fit = (el.runtimeExtras["htmlImageFit"] as? HTMLObjectFit)?.rawValue ??
                    WebImage.cssFit(fit: el.pixelsFitMode, unscaled: el.surfacePlace.unscaled)
                decls.append(ExportNode.Declaration("object-fit", fit))
                let position = WebImage.cssPosition(anchor: el.surfacePlace.anchor)
                if position != "50% 50%" { decls.append(ExportNode.Declaration("object-position", position)) }
                if el._cold?.imageFilter == .nearest { decls.append(ExportNode.Declaration("image-rendering", "pixelated")) }
            }

            let explicitSelectable = el.isSelectable
            let mySelects: Bool
            if pageMode && !spacer {
                mySelects = (entry.parentSelects && webPageTextSelects(el)) || explicitSelectable
                if !mySelects && entry.parentSelects {
                    decls.append(ExportNode.Declaration("-webkit-user-select", "none"))
                    decls.append(ExportNode.Declaration("user-select", "none"))
                } else if explicitSelectable && !entry.parentSelects {
                    decls.append(ExportNode.Declaration("-webkit-user-select", "text"))
                    decls.append(ExportNode.Declaration("user-select", "text"))
                }
            } else {
                mySelects = false
            }

            out.append(ExportNode(
                path: entry.path,
                depth: depth,
                tag: tag,
                attrs: attrs,
                inner: inner,
                decls: decls,
                width: spacer ? 0 : width,
                text: hasText
            ))

            if tag == "img" { return }

            stack.append((depth, tag))
            defer { _ = stack.popLast() }

            if let index = entry.index {
                var child = index + 1
                while child < flatNodes.count, flatNodes[child].parentIndex == index, budget?.failure == nil {
                    let node = flatNodes[child]
                    visit(HTMLWalkEntry(el: node.el, solved: nil, index: child, path: node.path,
                                        origin: Vec2(worldX, worldY), parentSelects: mySelects, isRoot: false),
                          depth: depth + 1, inSpacer: spacer)
                    child = retainedSubtreeEnd(child)
                }
                return
            }
            guard let solved = entry.solved else { return }
            for (idx, childEl) in el.children.enumerated() {
                guard idx < solved.children.count else { continue }
                let childSolved = solved.children[idx]
                let childPath = childEl.storageKeyId.map { "\(entry.path)/@\($0)" } ?? "\(entry.path)/\(idx)"
                visit(
                    HTMLWalkEntry(
                        el: childEl,
                        solved: childSolved,
                        path: childPath,
                        origin: Vec2(worldX, worldY),
                        parentSelects: mySelects,
                        isRoot: false
                    ),
                    depth: depth + 1,
                    inSpacer: spacer
                )
            }
        }

        let rootPath = mounted?.path ?? rootEl.storageKeyId.map { "/@\($0)" } ?? "/0"
        visit(
            HTMLWalkEntry(
                el: rootEl,
                solved: solvedRoot,
                index: budget == nil ? nil : rootIndex,
                path: rootPath,
                origin: .zero,
                parentSelects: true,
                isRoot: true
            ),
            depth: 0
        )
        return (out, omittedInputs, omittedSecure)
    }
}
