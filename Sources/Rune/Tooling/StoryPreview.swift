import Foundation
import RunePreview

/// Capture a configured Rune application into the portable RunePreview
/// bundle format. Fixture identifiers, clocks, seeds and action traces
/// describe the harness. The app or selected scene supplies the state.
public enum StoryPreview {
    public struct CaptureOptions: Sendable, Equatable {
        public var story: String
        public var title: String?
        public var scene: String?
        public var variant: String?
        public var fixtureID: String
        public var fontPackID = "builtin-inter"
        public var seed: UInt64 = 0
        public var virtualClock = "1970-01-01T00:00:00Z"
        public var widths: [UInt32] = [1024]
        public var heightPx: UInt32?
        public var scale: Float = 2
        public var theme: PreviewTheme = .dark
        public var git = GitMetadata()
        public var actions: [ActionStep] = []
        public var handoff: [HandoffMeasurement] = []
        public var notes: [String] = []

        public init(story: String) {
            self.story = story
            fixtureID = sanitizeSlug(story)
        }
    }

    public struct CapturedViewport: Sendable, Equatable {
        public var widthPx: UInt32
        public var heightPx: UInt32
        public var html: String
        public var css: String
        public var nodeCount: Int
        public var omittedInputNodes: Int
        public var omittedSecureNodes: Int

        public init(
            widthPx: UInt32, heightPx: UInt32, html: String, css: String, nodeCount: Int,
            omittedInputNodes: Int = 0, omittedSecureNodes: Int = 0
        ) {
            self.widthPx = widthPx
            self.heightPx = heightPx
            self.html = html
            self.css = css
            self.nodeCount = nodeCount
            self.omittedInputNodes = omittedInputNodes
            self.omittedSecureNodes = omittedSecureNodes
        }
    }

    public struct CapturedSide: Sendable, Equatable {
        public var viewports: [CapturedViewport]
        public init(viewports: [CapturedViewport]) { self.viewports = viewports }
    }

    private static let baseCSS =
        ":root{--rune-sans:system-ui,sans-serif;--rune-mono:ui-monospace,monospace}body{margin:0}\n"

    /// Reuse one initialized runtime, including the app's font policy,
    /// scene setup and strict-key configuration, across the requested widths.
    public static func captureApp<State>(
        _ app: App<State>, scene: String? = nil, widths: [UInt32] = [], heightPx: UInt32? = nil,
        scale: Float = 2, theme: PreviewTheme = .dark
    ) throws -> CapturedSide {
        guard scale > 0 && scale <= 16 else { throw PreviewError("scale must be finite and in (0, 16]") }
        func pixels(_ dimension: Float) -> UInt32 {
            guard dimension.isFinite else { return 1 }
            return UInt32(min(Double(UInt32.max), max(1, Double(dimension.rounded()))))
        }
        let normalized = widths.isEmpty ? [pixels(app.size.x)] : Set(widths).sorted()
        guard normalized.count <= PreviewLimits.maxViewports, let first = normalized.first else {
            throw PreviewError("widths count must be in 1...\(PreviewLimits.maxViewports)")
        }
        let height = heightPx ?? pixels(app.size.y)
        guard first > 0, height > 0 else { throw PreviewError("viewport width and height must be greater than 0") }
        if let scene, app.sceneRegistry[scene] == nil { throw ToolingHTML.ExportError.unknownScene(scene) }

        return RuneMultiWindow.withOpenedScope {
            Credentials.noteHeadlessRuntime()
            HeadlessRunner.registerFonts(app.fontData)
            let runtime = app.makeRuntime(
                viewport: Vec2(Float(first), Float(height)), pixelScale: scale, systemDark: theme == .dark, sceneName: scene
            )
            runtime.applyCapturePresets()
            runtime.fitHeight = app.isFitContentHeight
            if app.isWebDocument { runtime.setPageMode() }
            var frames: [CapturedViewport] = []
            for width in normalized {
                runtime.viewport = Vec2(Float(width), Float(height))
                runtime.pixelScale = scale
                ToolingHTML.settle(runtime)
                let snapshot = runtime.exportHTMLSnapshot()
                let (html, css) = HTMLPageExporter.page([(Float(width), snapshot.nodes)])
                frames.append(CapturedViewport(
                    widthPx: width, heightPx: height, html: html, css: baseCSS + css,
                    nodeCount: snapshot.nodes.count, omittedInputNodes: snapshot.omittedInputNodes,
                    omittedSecureNodes: snapshot.omittedSecureNodes
                ))
            }
            return CapturedSide(viewports: frames)
        }
    }

    public static func buildStoryBundle(
        options: CaptureOptions, head: CapturedSide, baseline: CapturedSide? = nil,
        interactive: InteractiveInput? = nil
    ) throws -> RenderedBundle {
        var byWidth: [UInt32: CapturedViewport] = [:]
        for viewport in baseline?.viewports ?? [] { byWidth[viewport.widthPx] = viewport }
        let scenario = ScenarioMetadata(
            story: options.story, title: options.title ?? options.story, variant: options.variant,
            fixtureID: options.fixtureID, fontPackID: options.fontPackID, seed: options.seed,
            virtualClock: options.virtualClock, theme: options.theme, scale: options.scale,
            heightPx: options.heightPx ?? head.viewports.first?.heightPx ?? 720, git: options.git
        )
        let viewports = head.viewports.map { frame in
            let base = byWidth[frame.widthPx]
            return ViewportInput(
                widthPx: frame.widthPx, heightPx: frame.heightPx,
                headHTML: frame.html, headCSS: frame.css, headNodes: frame.nodeCount,
                baselineHTML: base?.html, baselineCSS: base?.css, baselineNodes: base?.nodeCount,
                omittedInputNodes: frame.omittedInputNodes, omittedSecureNodes: frame.omittedSecureNodes
            )
        }
        return try buildBundle(PreviewBuildInput(
            scenario: scenario, viewports: viewports, actions: options.actions, handoff: options.handoff,
            interactive: interactive, notes: options.notes
        ))
    }

    #if !os(WASI)
    @discardableResult
    public static func exportStoryBundle<State>(
        _ app: App<State>, options: CaptureOptions, baseline: CapturedSide? = nil,
        interactive: InteractiveInput? = nil, to directory: URL
    ) throws -> RenderedBundle {
        let head = try captureApp(app, scene: options.scene, widths: options.widths,
                                  heightPx: options.heightPx, scale: options.scale, theme: options.theme)
        let bundle = try buildStoryBundle(options: options, head: head, baseline: baseline, interactive: interactive)
        try writeBundle(to: directory, bundle: bundle)
        return bundle
    }
    #endif
}
