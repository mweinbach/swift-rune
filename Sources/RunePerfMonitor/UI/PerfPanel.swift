import Foundation
import Rune

/// A dockable monitor for one window. Store the state with the window and
/// build the panel from the same observer used for gated frame callbacks.
public struct PerfPanel {
    private let state: PerfPanelState
    private var heading = defaultPanelTitle
    private var colors: PerfTheme?
    private var details = PerfAttribution()
    private var paths: FastPathsReport??
    private var offersExport = true
    private var exporting = false
    private var available: Vec2?
    private var compactIfNeeded = true
    private var closeHint: String?
    private var rendererOverride: RendererKind?
    private var refreshOverride: Double?

    public init(_ state: PerfPanelState) { self.state = state }

    public consuming func renderer(_ renderer: RendererKind) -> Self {
        rendererOverride = renderer
        return self
    }

    public consuming func displayHz(_ hz: Double) -> Self {
        refreshOverride = hz
        return self
    }

    public consuming func title(_ title: String) -> Self {
        heading = title.isEmpty ? defaultPanelTitle : title
        return self
    }

    public consuming func theme(_ theme: PerfTheme) -> Self {
        colors = theme
        return self
    }

    public consuming func attribution(_ attribution: PerfAttribution) -> Self {
        details = attribution
        return self
    }

    /// Passing nil explicitly hides the fast path strip, even if the state has reports.
    public consuming func fastPaths(_ report: FastPathsReport?) -> Self {
        paths = .some(report)
        return self
    }

    public consuming func exportEnabled(_ enabled: Bool) -> Self {
        offersExport = enabled
        return self
    }

    public consuming func exportBusy(_ busy: Bool) -> Self {
        exporting = busy
        return self
    }

    public consuming func viewport(_ width: Float, _ height: Float) -> Self {
        available = Vec2(width, height)
        return self
    }

    public consuming func autoCompact(_ enabled: Bool) -> Self {
        compactIfNeeded = enabled
        return self
    }

    public consuming func closeShortcutHint(_ hint: String) -> Self {
        let trimmed = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        closeHint = trimmed.isEmpty ? nil : trimmed
        return self
    }

    func context<State>(_ cx: Cx<State>, onAction: @escaping (inout State, PerfAction, inout Tx) -> Void)
        -> PanelView<State>? {
        guard state.isVisible else { return nil }
        let (winW, winH) = cx.windowSize()
        let raw = available ?? Vec2(winW, winH)
        let w = raw.x.isFinite && raw.x > 0 ? raw.x : 0
        let h = raw.y.isFinite && raw.y > 0 ? raw.y : 0
        let saved = state.layout
        let layout = compactIfNeeded ? saved.effectiveForViewport(width: w, height: h) : saved
        let snapshot = state.snapshot ?? .init()
        let latency = snapshot.window.latency
        let hz = refreshOverride.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? state.displayHz
        let pace = computeDisplayPace(displayHz: hz, count: latency.count, p95: latency.p95)
        var attribution = details
        let published = state.publishedHostSpans
        var topSystem: (name: String, us: UInt32)?
        if let published {
            switch state.stageMode {
            case .spike:
                attribution.spans = published.spikeSpans
                topSystem = published.spikeTopSystem
            case .avg:
                if attribution.spans.isEmpty { attribution.spans = published.avgSpans }
                topSystem = published.avgTopSystem
            }
        }
        let sink = state.actionSink
        sink.set(onAction)
        return PanelView(title: heading, theme: colors ?? .forDark(cx.getSystemDark()), pubRev: state.pubRev,
                         snapshot: snapshot, fastPaths: paths ?? state.fastPaths,
                         renderer: rendererOverride ?? cx.rendererKind(), pace: pace,
                         hasHostSpanTable: published?.hasTable ?? false, hostSpansTopSystem: topSystem,
                         observer: state.observer, budgetMs: Float(pace.vsyncMs), liveBars: state.allowsLiveBars,
                         stageMode: state.stageMode, attribution: attribution, exportEnabled: offersExport,
                         exportBusy: exporting, viewport: Vec2(max(240, w), max(200, h)),
                         availableHeight: h > 0 ? h : nil, layout: layout, savedLayout: saved,
                         forcedCompact: compactIfNeeded && saved.isForcedCompact(width: w, height: h),
                         closeHint: closeHint, actionSinkID: ObjectIdentifier(sink),
                         onAction: { state, command, tx in sink.dispatch(&state, command, &tx) })
    }
}

struct PanelView<State> {
    typealias Element = El<State>

    let title: String
    let theme: PerfTheme
    let pubRev: UInt64
    let snapshot: PanelSnapshot
    let fastPaths: FastPathsReport?
    let renderer: RendererKind
    let pace: DisplayPace
    let hasHostSpanTable: Bool
    let hostSpansTopSystem: (name: String, us: UInt32)?
    let observer: PerfObserverHandle
    let budgetMs: Float
    let liveBars: Bool
    let stageMode: StageMode
    let attribution: PerfAttribution
    let exportEnabled: Bool
    let exportBusy: Bool
    let viewport: Vec2
    let availableHeight: Float?
    let layout: PerfLayout
    let savedLayout: PerfLayout
    let forcedCompact: Bool
    let closeHint: String?
    let actionSinkID: ObjectIdentifier
    let onAction: (inout State, PerfAction, inout Tx) -> Void

    var window: WindowMetrics { snapshot.window }

    func row() -> Element { Rune.row() }
    func col() -> Element { Rune.col() }
    func el() -> Element { Rune.el() }

    func ltr(_ value: String, _ font: TextStyle, _ color: Color) -> Element {
        text(value).font(font).color(color).nowrap().dir(.ltr)
    }

    func chart(_ key: String, _ kind: PerfChartKind, opts: ChartOpts = .init()) -> Element {
        let base = el().key(key).role(.image).label(kind.accessibleLabel).wFull().hFull()
        if liveBars && kind.isLiveBar {
            return base.paintContainedSelf().shapeWithRev(observer.chartRevision) { [theme, observer, budgetMs] size, scale, shape in
                buildLiveShape(kind, ring: observer.ring, budgetMs: budgetMs, fallbackCeil: observer.ceilState.rungMs,
                               theme: theme, size: size, scale: scale, opts: opts, shape: shape)
            }
        }
        return base.shapeWith { [snapshot, theme, budgetMs] size, scale in
            buildShapeWithBudget(kind, snapshot: snapshot, theme: theme, size: size, scale: scale,
                                 opts: opts, budgetOverride: budgetMs)
        }
    }

    func chartTray(_ key: String, radius: Float, pad: Float, child: Element) -> Element {
        col().key(key).bg(theme.surface1).border(0.5, theme.borderWeak).rounded(radius)
            .px(pad).py(pad)
            .child(col().wFull().hFull().grow().minW(0).minH(0).child(child))
    }

    func led(_ key: String) -> Element {
        let color: Color, label: String
        if window.latency.verdict == .breach {
            (color, label) = (theme.vermilion, "Budget breach")
        } else if case .phantomWake = window.activity {
            (color, label) = (theme.amber, "Phantom wake detected")
        } else {
            color = theme.ledNeutral
            label = window.latency.verdict == .warming ? "Warming up" : "Within budget"
        }
        return el().key(key).role(.status).liveRegion(.off).label(label)
            .size(5, 5).rounded(2.5).bg(color).shrink(0)
    }

    func separator(_ key: String) -> Element {
        row().key(key).size(3, 12).center().shrink(0)
            .child(el().size(1.5, 1.5).rounded(0.75).bg(theme.iconWeak))
    }

    func hRule(_ key: String) -> Element { el().key(key).wFull().h(0.5).bg(theme.borderWeak).shrink(0) }
    func vRule(_ key: String) -> Element { el().key(key).w(0.5).hFull().bg(theme.borderWeak).shrink(0) }
}
