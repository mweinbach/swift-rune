import Foundation
import RuneMotion
import RuneRef

// MARK: - 1. Live Visual Diff & Click-to-Blame Workbench State

/// Attribution result when inspecting or clicking a pixel in the live visual diff viewer.
public struct PlaygroundBlameInfo: Sendable, Equatable {
    public var x: Int
    public var y: Int
    public var expectedRGBA: [UInt8]
    public var actualRGBA: [UInt8]
    public var maxChannelDelta: Int
    public var deltaE: Float
    public var elementKey: String?
    public var elementPath: String?
    public var elementRect: [Float]?
    public var primitiveIndex: Int?
    public var primitiveKind: String?

    public init(
        x: Int,
        y: Int,
        expectedRGBA: [UInt8],
        actualRGBA: [UInt8],
        maxChannelDelta: Int,
        deltaE: Float,
        elementKey: String? = nil,
        elementPath: String? = nil,
        elementRect: [Float]? = nil,
        primitiveIndex: Int? = nil,
        primitiveKind: String? = nil
    ) {
        self.x = x
        self.y = y
        self.expectedRGBA = expectedRGBA
        self.actualRGBA = actualRGBA
        self.maxChannelDelta = maxChannelDelta
        self.deltaE = deltaE
        self.elementKey = elementKey
        self.elementPath = elementPath
        self.elementRect = elementRect
        self.primitiveIndex = primitiveIndex
        self.primitiveKind = primitiveKind
    }
}

/// Interactive state for the Playground live visual diff panel (Side-by-Side, Swipe, Onion-Skin,
/// Magenta Diff, OKLab ΔE Heatmap, Click-to-Blame, and Accept Golden).
public final class PlaygroundVisualDiffState: @unchecked Sendable {
    public var isActive: Bool = false
    public var mode: VisualDiffMode = .magentaDiff
    public var splitFraction: Float = 0.5
    public var onionAlpha: Float = 0.5
    public var tolerance: Int = 2
    public var maxDiffPct: Double = 0.0
    public var pinnedBaseline: Frame? = nil
    public var latestActual: Frame? = nil
    public var latestScene: RefScene? = nil
    public var lastResult: VisualDiffResult? = nil
    public var lastBlame: PlaygroundBlameInfo? = nil
    public var goldenURL: URL? = nil

    public init() {}

    /// Pins a baseline frame (typically captured right before a hot reload or loaded from a golden PNG).
    public func pinBaseline(_ frame: Frame, goldenURL: URL? = nil) {
        self.pinnedBaseline = frame
        if let goldenURL { self.goldenURL = goldenURL }
        if let actual = latestActual {
            lastResult = VisualDiff.compare(
                expected: frame,
                actual: actual,
                tolerance: tolerance,
                maxDiffPct: maxDiffPct
            )
        }
    }

    /// Loads a baseline PNG from disk and pins it for live visual diff comparisons.
    public func loadGolden(from url: URL) throws {
        let data = try Data(contentsOf: url)
        let frame = try Frame.fromPNG(data: data)
        pinBaseline(frame, goldenURL: url)
    }

    public func clearBaseline() {
        pinnedBaseline = nil
        lastResult = nil
        lastBlame = nil
    }

    /// Records the latest rendered `actual` frame (and optional `RefScene` for blame) and computes
    /// a fresh `VisualDiffResult` whenever a baseline is pinned.
    @discardableResult
    public func updateActual(_ actual: Frame, scene: RefScene? = nil) -> VisualDiffResult? {
        latestActual = actual
        if let scene { latestScene = scene }
        guard let baseline = pinnedBaseline else {
            lastResult = nil
            return nil
        }
        let result = VisualDiff.compare(
            expected: baseline,
            actual: actual,
            tolerance: tolerance,
            maxDiffPct: maxDiffPct
        )
        lastResult = result
        return result
    }

    /// Produces the current composite frame for rendering inside the Playground stage.
    public func currentCompositeFrame() -> Frame? {
        guard let actual = latestActual else { return nil }
        guard let baseline = pinnedBaseline else { return actual }
        return VisualDiff.composite(
            expected: baseline,
            actual: actual,
            mode: mode,
            splitFraction: splitFraction,
            onionAlpha: onionAlpha,
            tolerance: tolerance
        )
    }

    /// Writes `latestActual` atomically as the new golden PNG and updates `pinnedBaseline` in-place.
    public func acceptGolden(to url: URL? = nil) throws {
        guard let actual = latestActual else {
            throw HotIOError("No rendered frame available to accept as golden")
        }
        guard let dest = url ?? goldenURL else {
            throw HotIOError("No golden destination URL configured")
        }
        let png = try actual.pngData()
        switch HotSnapshotIO.atomicWrite(path: dest.path, data: png) {
        case .success:
            goldenURL = dest
            pinBaseline(actual, goldenURL: dest)
        case .failure(let err):
            throw err
        }
    }

    /// Attributes a pixel click at `(x, y)` (in frame pixel coordinates) to both the topmost covering
    /// `RefScene` primitive and the deepest matching `ElementInfo` node.
    @discardableResult
    public func blamePixel(
        x: Int,
        y: Int,
        scene: RefScene? = nil,
        elements: [ElementInfo] = [],
        pixelScale: Float = 1.0
    ) -> PlaygroundBlameInfo? {
        guard let baseline = pinnedBaseline, let actual = latestActual else { return nil }
        let effectiveScene = scene ?? latestScene
        let ex = (x >= 0 && x < baseline.width && y >= 0 && y < baseline.height)
            ? baseline.pixel(x: x, y: y)
            : SIMD4<UInt8>(0, 0, 0, 0)
        let ac = (x >= 0 && x < actual.width && y >= 0 && y < actual.height)
            ? actual.pixel(x: x, y: y)
            : SIMD4<UInt8>(0, 0, 0, 0)

        var primIdx: Int? = nil
        var primKind: String? = nil
        var maxDelta = max(
            max(abs(Int(ex.x) - Int(ac.x)), abs(Int(ex.y) - Int(ac.y))),
            max(abs(Int(ex.z) - Int(ac.z)), abs(Int(ex.w) - Int(ac.w)))
        )

        if let effectiveScene {
            let pb = VisualDiff.blamePixel(scene: effectiveScene, expected: baseline, actual: actual, x: x, y: y)
            primIdx = pb.primitiveIndex
            primKind = pb.primitiveKind.map { "\($0)" }
            maxDelta = pb.maxChannelDelta
        }

        let invScale = 1.0 / max(0.25, pixelScale)
        let ptX = Float(x) * invScale
        let ptY = Float(y) * invScale

        // Deepest (last in pre-order paint list) visible element covering `(ptX, ptY)`.
        let hit = elements.reversed().first { el in
            guard el.rect.count >= 4, el.opacity > 0.001, !el.exiting else { return false }
            let rx = el.rect[0], ry = el.rect[1], rw = el.rect[2], rh = el.rect[3]
            return rw > 0 && rh > 0 && ptX >= rx && ptX <= rx + rw && ptY >= ry && ptY <= ry + rh
        }

        let info = PlaygroundBlameInfo(
            x: x,
            y: y,
            expectedRGBA: [ex.x, ex.y, ex.z, ex.w],
            actualRGBA: [ac.x, ac.y, ac.z, ac.w],
            maxChannelDelta: maxDelta,
            deltaE: VisualDiff.deltaE(ex, ac),
            elementKey: hit?.key,
            elementPath: hit?.path,
            elementRect: hit?.rect,
            primitiveIndex: primIdx,
            primitiveKind: primKind
        )
        lastBlame = info
        return info
    }
}

// MARK: - 2. Runtime Offscreen Deterministic Frame Helper

extension Runtime {
    /// Steps `frame(at:)` and deterministically rasterizes the resulting `RefScene` via `RuneRef`
    /// into an sRGB8 `Frame` without requiring a window or GPU context.
    public func renderFrameOffscreen(at now: Double? = nil) throws -> (scene: RefScene, frame: Frame) {
        let t = now ?? currentTime
        let scene = frame(at: t)
        let rendered = try RuneRef.render(scene)
        return (scene, rendered)
    }
}

// MARK: - 3. Multi-Axis Live Verification Matrix

/// Axes expanded by `PlaygroundHost.evaluateVisualMatrix` for live cross-configuration verification.
public struct PlaygroundMatrixAxes: Sendable {
    public var themes: [Bool]
    public var viewports: [ViewportPreset]?
    public var directions: [Direction]
    public var fontScales: [Float]
    public var reduceMotions: [Bool]
    public var pixelScale: Float
    public var renderPixels: Bool
    public var baselines: [String: Frame]
    public var diffTolerance: Int
    public var maxDiffPct: Double

    public init(
        themes: [Bool] = [false, true],
        viewports: [ViewportPreset]? = nil,
        directions: [Direction] = [.ltr],
        fontScales: [Float] = [1.0],
        reduceMotions: [Bool] = [false],
        pixelScale: Float = 1.0,
        renderPixels: Bool = true,
        baselines: [String: Frame] = [:],
        diffTolerance: Int = 2,
        maxDiffPct: Double = 0.0
    ) {
        self.themes = themes.isEmpty ? [true] : themes
        self.viewports = viewports
        self.directions = directions.isEmpty ? [.ltr] : directions
        self.fontScales = fontScales.isEmpty ? [1.0] : fontScales
        self.reduceMotions = reduceMotions.isEmpty ? [false] : reduceMotions
        self.pixelScale = max(1.0, pixelScale)
        self.renderPixels = renderPixels
        self.baselines = baselines
        self.diffTolerance = diffTolerance
        self.maxDiffPct = maxDiffPct
    }
}

/// One rendered cell in the live Multi-Axis Matrix (Light/Dark × Viewport × LTR/RTL × Font Scale × Reduce Motion).
public struct PlaygroundMatrixTile: Sendable, Equatable {
    public var id: String
    public var storyPath: String
    public var storySlug: String
    public var presetName: String
    public var viewport: Vec2
    public var dark: Bool
    public var direction: Direction
    public var fontScale: Float
    public var reduceMotion: Bool
    public var rootWidth: Float
    public var rootHeight: Float
    public var elementCount: Int
    public var truncatedCount: Int
    public var overflowCount: Int
    public var duplicateKeyCount: Int
    public var frame: Frame?
    public var diffReport: VisualDiffReport?

    public var passed: Bool {
        let diffOk = diffReport?.passed ?? true
        return duplicateKeyCount == 0 && diffOk
    }

    public init(
        id: String,
        storyPath: String,
        storySlug: String,
        presetName: String,
        viewport: Vec2,
        dark: Bool,
        direction: Direction,
        fontScale: Float,
        reduceMotion: Bool,
        rootWidth: Float,
        rootHeight: Float,
        elementCount: Int,
        truncatedCount: Int,
        overflowCount: Int,
        duplicateKeyCount: Int,
        frame: Frame?,
        diffReport: VisualDiffReport?
    ) {
        self.id = id
        self.storyPath = storyPath
        self.storySlug = storySlug
        self.presetName = presetName
        self.viewport = viewport
        self.dark = dark
        self.direction = direction
        self.fontScale = fontScale
        self.reduceMotion = reduceMotion
        self.rootWidth = rootWidth
        self.rootHeight = rootHeight
        self.elementCount = elementCount
        self.truncatedCount = truncatedCount
        self.overflowCount = overflowCount
        self.duplicateKeyCount = duplicateKeyCount
        self.frame = frame
        self.diffReport = diffReport
    }

    public var badgeSummary: String {
        var parts = [
            presetName,
            dark ? "Dark" : "Light",
            direction == .rtl ? "RTL" : "LTR",
        ]
        if abs(fontScale - 1.0) > 0.01 {
            parts.append(String(format: "%.2fx", fontScale))
        }
        if reduceMotion {
            parts.append("RM")
        }
        return parts.joined(separator: " · ")
    }
}

extension PlaygroundHost {
    /// Evaluates stories across the full multi-axis verification matrix (Light/Dark, Viewport presets,
    /// LTR/RTL direction, font/zoom scale, and reduced-motion), optionally rasterizing live pixel
    /// previews and diffing each tile against baseline frames.
    public func evaluateVisualMatrix(
        initialState: () -> State,
        axes: PlaygroundMatrixAxes = PlaygroundMatrixAxes(),
        storyPaths: [String]? = nil
    ) -> [PlaygroundMatrixTile] {
        let targetStories: [PlaygroundStory<State>]
        if let storyPaths {
            let filterSet = Set(storyPaths.map { TextUTF8Key($0) })
            targetStories = stories.filter {
                filterSet.contains(TextUTF8Key($0.path)) || filterSet.contains(TextUTF8Key($0.slug))
            }
        } else {
            targetStories = stories
        }
        let viewports = axes.viewports ?? presets
        let clock = SceneClock(now: now, dt: 1.0 / 60.0)
        var tiles: [PlaygroundMatrixTile] = []

        for story in targetStories {
            for preset in viewports {
                for dark in axes.themes {
                    for dir in axes.directions {
                        for scale in axes.fontScales {
                            for rm in axes.reduceMotions {
                                let st = withSceneClock(clock) {
                                    story.makeState?() ?? initialState()
                                }
                                let rt = Runtime<State>(
                                    state: st,
                                    viewport: preset.size,
                                    pixelScale: axes.pixelScale,
                                    systemDark: dark,
                                    view: { s, cx in
                                        let built = story.view(s, self.controls, &cx)
                                        return dir == .ltr ? built : built.dir(dir)
                                    }
                                )
                                rt.motionNeedsCause = true
                                rt.applyCapturePresets()
                                rt.reducedMotion = rm
                                if abs(scale - 1.0) > 0.001 {
                                    rt.cxSettings.zoomState.k = max(0.5, min(3.0, scale))
                                }
                                let scene = rt.frame(at: 0)
                                let els = rt.elements()
                                let rootRect = els.first?.rect ?? [0, 0, 0, 0]
                                let rw = rootRect.count >= 4 ? rootRect[2] : 0
                                let rh = rootRect.count >= 4 ? rootRect[3] : 0
                                let truncated = els.filter(\.textCut).count
                                let overflow = els.filter { e in
                                    guard e.rect.count >= 4, !e.clips else { return false }
                                    return (e.rect[0] + e.rect[2] > preset.size.x + 1.0)
                                        || (e.rect[1] + e.rect[3] > preset.size.y + 1.0)
                                }.count
                                let dups = els.filter { ($0.key?.contains("#dup") ?? false) || $0.path.contains("#dup") }.count

                                let dirTag = dir == .rtl ? "rtl" : "ltr"
                                let tileId = "\(story.slug)|\(preset.name)|dark=\(dark)|\(dirTag)|scale=\(String(format: "%.2f", scale))|rm=\(rm)"

                                var renderedFrame: Frame? = nil
                                var diffReport: VisualDiffReport? = nil
                                if axes.renderPixels {
                                    renderedFrame = try? RuneRef.render(scene)
                                    if let actual = renderedFrame, let expected = axes.baselines[tileId] {
                                        diffReport = VisualDiff.compare(
                                            expected: expected,
                                            actual: actual,
                                            tolerance: axes.diffTolerance,
                                            maxDiffPct: axes.maxDiffPct
                                        ).report
                                    }
                                }

                                tiles.append(PlaygroundMatrixTile(
                                    id: tileId,
                                    storyPath: story.path,
                                    storySlug: story.slug,
                                    presetName: preset.name,
                                    viewport: preset.size,
                                    dark: dark,
                                    direction: dir,
                                    fontScale: scale,
                                    reduceMotion: rm,
                                    rootWidth: rw,
                                    rootHeight: rh,
                                    elementCount: els.count,
                                    truncatedCount: truncated,
                                    overflowCount: overflow,
                                    duplicateKeyCount: dups,
                                    frame: renderedFrame,
                                    diffReport: diffReport
                                ))
                            }
                        }
                    }
                }
            }
        }
        return tiles
    }

    /// Replaces all stories registered for a hot-reloaded `module` prefix cleanly without leaving
    /// stale entries behind (designed to pair with `RuneRegister.DistributedRegistry.replace(module:)`).
    @discardableResult
    public func replaceStories(prefix: String, with updated: [PlaygroundStory<State>]) -> Self {
        let normalizedPrefix = prefix.hasSuffix("/") ? prefix : (prefix.isEmpty ? "" : prefix + "/")
        if !normalizedPrefix.isEmpty {
            func matches(_ path: String) -> Bool {
                path.utf8.starts(with: normalizedPrefix.utf8) || TextUTF8Key.equalBytes(path, prefix)
            }
            stories.removeAll { matches($0.path) }
            liveSpec.orderedPages.removeAll { matches($0.path) }
        }
        for s in updated {
            stories.removeAll { TextUTF8Key.equalBytes($0.path, s.path) }
            liveSpec.orderedPages.removeAll { TextUTF8Key.equalBytes($0.path, s.path) }
            _ = story(s)
        }
        return self
    }
}

// MARK: - 4. Promoted Universal Playground Element Inspector

/// Inspected element entry promoted from the ad-hoc `RunePlayground` story into a universal
/// Playground inspector panel available for every Rune app.
public struct PlaygroundInspectedElement: Sendable, Equatable {
    public var path: String
    public var key: String?
    public var role: ElementRole
    public var rect: [Float]
    public var fill: Color
    public var borderColor: Color?
    public var textColor: Color?
    public var text: String?
    public var textSize: [Float]?
    public var textCut: Bool
    public var clips: Bool
    public var scrollAxes: [Bool]
    public var inset: [Float]
    public var a11yLabel: String?
    public var a11yDescription: String?
    public var isDuplicateKey: Bool

    public init(from info: ElementInfo) {
        self.path = info.path
        self.key = info.key
        self.role = info.role
        self.rect = info.rect
        self.fill = info.fill
        self.borderColor = info.borderColor
        self.textColor = info.textColor
        self.text = info.text
        self.textSize = info.textSize
        self.textCut = info.textCut
        self.clips = info.clips
        self.scrollAxes = info.scrollAxes
        self.inset = info.inset
        self.a11yLabel = info.label
        self.a11yDescription = info.a11yDescription
        self.isDuplicateKey = (info.key?.contains("#dup") ?? false) || info.path.contains("#dup")
    }

    public var displayName: String {
        if let key, !key.isEmpty { return key }
        return path
    }

    public var detailSummary: String {
        var parts: [String] = []
        if rect.count >= 4 {
            parts.append(String(format: "%.0f×%.0f@(%.0f,%.0f)", rect[2], rect[3], rect[0], rect[1]))
        }
        if let b = borderColor {
            parts.append("border \(b.hex())")
        }
        if let ts = textSize, ts.count >= 2 {
            parts.append(String(format: "text %.0f×%.0f%@", ts[0], ts[1], textCut ? " (cut)" : ""))
        }
        if clips {
            parts.append("clips")
        }
        if let desc = a11yDescription, !desc.isEmpty {
            parts.append("desc '\(desc)'")
        }
        if isDuplicateKey {
            parts.append("DUP KEY")
        }
        return parts.joined(separator: " · ")
    }
}

/// Live state for the universal Playground Element Inspector panel.
public final class PlaygroundElementInspectorState: @unchecked Sendable {
    public var isOpen: Bool = false
    public var elements: [PlaygroundInspectedElement] = []
    public var selectedPath: String? = nil
    public var filterQuery: String = ""
    public var borderedCount: Int = 0
    public var clippedCount: Int = 0
    public var truncatedCount: Int = 0
    public var duplicateKeyCount: Int = 0

    public init() {}

    public func capture(from infos: [ElementInfo]) {
        let mapped = infos.map(PlaygroundInspectedElement.init(from:))
        elements = mapped
        borderedCount = mapped.filter { $0.borderColor != nil }.count
        clippedCount = mapped.filter(\.clips).count
        truncatedCount = mapped.filter(\.textCut).count
        duplicateKeyCount = mapped.filter(\.isDuplicateKey).count
        if let sel = selectedPath, !mapped.contains(where: { $0.path == sel }) {
            selectedPath = nil
        }
    }

    public func filteredElements() -> [PlaygroundInspectedElement] {
        let q = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return elements }
        return elements.filter { el in
            el.path.lowercased().contains(q)
                || (el.key?.lowercased().contains(q) ?? false)
                || (el.a11yLabel?.lowercased().contains(q) ?? false)
                || (el.text?.lowercased().contains(q) ?? false)
        }
    }

    public func hitTest(x: Float, y: Float) -> PlaygroundInspectedElement? {
        elements.reversed().first { el in
            guard el.rect.count >= 4 else { return false }
            let rx = el.rect[0], ry = el.rect[1], rw = el.rect[2], rh = el.rect[3]
            return rw > 0 && rh > 0 && x >= rx && x <= rx + rw && y >= ry && y <= ry + rh
        }
    }
}
