import Foundation
import RuneMotion
import RuneRef

/// The environment is sampled once before any story is staged. Shot overrides
/// then apply to these defaults, independently of changes in preceding stories.
struct ResolvedPlaygroundPlan {
    let baseline: PlaygroundCapturePlan.Defaults
    let shots: [PlaygroundCapturePlan.ResolvedShot]

    struct StageKey: Equatable {
        let story: String
        let variant: String?
        let size: Vec2
        let scale: Float
        let dark: Bool
        let reduceMotion: Bool
        let reduceTransparency: Bool
        let increaseContrast: Bool
        let textScale: Float
        let fps: Double

        init(_ shot: PlaygroundCapturePlan.ResolvedShot, size: Vec2) {
            story = shot.story
            variant = shot.variant
            self.size = size
            scale = shot.scale
            dark = shot.dark
            reduceMotion = shot.reduceMotion
            reduceTransparency = shot.reduceTransparency
            increaseContrast = shot.increaseContrast
            textScale = shot.textScale
            fps = shot.fps
        }
    }

    struct CachedFrame {
        let stage: StageKey
        let index: Int
        let settled: Bool
        let pixels: Frame
    }

    func size<State>(for sizing: PlaygroundCapturePlan.Sizing, live: PlaygroundLive<State>) -> Vec2 {
        switch sizing {
        case .window(let size): return size
        case .stage(let stage): return live.windowSizeForStage(stage)
        case .inherited: return baseline.stage.map(live.windowSizeForStage) ?? baseline.size
        }
    }
}

extension HeadlessRunner.HeadlessRunPrepared {
    func setCaptureSize(_ size: Vec2, scale: Float) throws {
        try HeadlessStepperConfig.checkSize(size, scale: scale)
        runtime.setViewport(size, pixelScale: scale)
        vp = runtime.viewport
        surfaceW = max(1, Int((vp.x * scale).rounded()))
        surfaceH = max(1, Int((vp.y * scale).rounded()))
    }

    private func applyShot(
        _ shot: PlaygroundCapturePlan.ResolvedShot, size: Vec2, timeScale: Float, at now: Double
    ) throws {
        runtime.setSystemDark(shot.dark)
        runtime.setSystemReducedMotion(shot.reduceMotion)
        runtime.setSystemReducedTransparency(shot.reduceTransparency)
        runtime.setSystemIncreasedContrast(shot.increaseContrast)
        runtime.setSystemTextScale(shot.textScale)
        try setCaptureSize(size, scale: shot.scale)
        try runtime.preparePlanShot(shot.story, variant: shot.variant, at: now)
        runtime.cxSettings.setTimeScale(timeScale, at: now)
    }

    fileprivate func advancePlan(
        _ shot: PlaygroundCapturePlan.ResolvedShot, size: Vec2, baseline: PlaygroundCapturePlan.Defaults,
        cache: inout ResolvedPlaygroundPlan.CachedFrame?, now: inout Double, steps: inout Int,
        settleOutcome: inout HeadlessRunner.SettleOutcome?, overlaps: inout [String]
    ) throws -> Frame {
        let key = ResolvedPlaygroundPlan.StageKey(shot, size: size)
        let start: Int
        if let previous = cache, previous.stage == key,
           previous.index == shot.targetFrame, previous.settled || !shot.settle {
            // Crop, output name and wholeWindow never affect the underlying pixels.
            return previous.pixels
        } else if let previous = cache, previous.stage == key, previous.index < shot.targetFrame {
            start = previous.index + 1
        } else {
            try applyShot(shot, size: size, timeScale: baseline.timeScale, at: now)
            start = 0
        }

        var result: Frame?
        settleOutcome = nil
        for index in start...shot.targetFrame {
            if index != 0 { now += 1 / shot.fps }
            drainSharedUpdates(at: now)
            let attempt = FrameRedraw(reports, runtime: runtime)
            defer { attempt?.end() }
            attempt?.latchInput()
            var capture = try captureFrame(at: now)
            let final = index == shot.targetFrame
            if final && shot.settle {
                settleOutcome = try settle(&capture, at: now, maxPasses: HeadlessRunner.settlePasses).outcome
                if let settleOutcome, settleOutcome.timedOut {
                    let warning = String(format: "rune: --settle timed out on frame %d (t=%.3fs) after %.1f ms waiting for settle_ready (capture may be incomplete)\n", index, shot.at, settleOutcome.waitMs)
                    standardError.write(Data(warning.utf8))
                }
            }
            steps += 1
            if final || compositor != nil || runtime.hasPendingFrameCaptures || runtime.hasPendingPresentConfirmations {
                let pixels = try renderAndReport(capture, at: now, attempt: attempt)
                if final { result = pixels }
            }
        }
        guard var pixels = result else { throw ToolingError.invalidArgument("missing readback frame") }
        if args.chromeOverlay {
            let headless = Chrome.resolvedHeadless(
                base: chrome, titlebar: customTitlebar,
                borderless: (windowOptions?.borderless ?? false) || chrome.borderless,
                override: runtime.cxSettings.titlebarOverride
            )
            if let lights = headless.trafficLightRectsIn(width: size.x, rtl: RuneLabels.shared.isRTL) {
                pixels = HeadlessRunner.paintTrafficLights(pixels, scale: shot.scale, lights: lights)
                overlaps = HeadlessRunner.findTrafficLightOverlaps(runtime: runtime, lights: lights, standardError: standardError)
            }
        }
        cache = .init(stage: key, index: shot.targetFrame, settled: shot.settle, pixels: pixels)
        return pixels
    }

    fileprivate func cropShot(_ pixels: Frame, shot: PlaygroundCapturePlan.ResolvedShot) throws -> Frame {
        var crop = args
        crop.pixelScale = shot.scale
        crop.snapPath = shot.output
        crop.hasPlayground = true
        crop.wholeWindow = shot.wholeWindow
        crop.cropRects = []
        if case .key(let key) = shot.crop { crop.cropKey = key } else { crop.cropKey = nil }
        let base = try HeadlessRunner.snapshotCrop(pixels, runtime: runtime, args: crop)
        if case .rect(let rect) = shot.crop {
            return try HeadlessRunner.tileCrops(base, cropRectsPt: [rect], scale: shot.scale)
        }
        return base
    }
}

extension HeadlessRunner {
    /// Discovery does not build the app, call setup, seed a scene or initialize a renderer.
    @discardableResult
    static func listStories<State>(spec: AppSpec<State>, host: PlaygroundHost<State>?, to path: String?) throws -> Data {
        let stories: [[String: Any]]
        if let host, host.isEnabled {
            let live = PlaygroundAttach.makeLive(
                host: host, registry: spec.sceneRegistry, makeState: spec.makePlaygroundState)
            stories = live.storyManifest()
        } else {
            stories = []
        }
        let data = try JSONSerialization.data(withJSONObject: stories, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        if let path {
            let url = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        } else {
            print(String(decoding: data, as: UTF8.self))
        }
        return data
    }

    static func preparePlan<State>(
        _ raw: PlaygroundCapturePlan, args: ToolingArgs, spec: AppSpec<State>, host: PlaygroundHost<State>?,
        runtime: Runtime<State>
    ) throws -> ResolvedPlaygroundPlan {
        guard let host, host.isEnabled, let live = try PlaygroundAttach.attach(
            runtime: runtime, host: host, registry: spec.sceneRegistry, makeState: spec.makePlaygroundState,
            forceAttach: true
        ) else { throw ToolingError.invalidArgument("--plan requires an enabled App.playground") }

        let baseline = PlaygroundCapturePlan.Defaults(
            size: args.viewportOverride ?? spec.size, stage: args.stageSize, scale: args.pixelScale,
            dark: args.darkOverride ?? true, reduceMotion: runtime.systemReducedMotion(),
            reduceTransparency: runtime.systemReducedTransparency(), increaseContrast: runtime.systemIncreasedContrast(),
            textScale: runtime.systemTextScale(), at: args.atTime ?? 0, fps: args.fps,
            wholeWindow: args.wholeWindow, settle: args.settle, timeScale: runtime.cxSettings.viewTimeScale,
            crop: args.cropKey.map(PlaygroundCapturePlan.Crop.key)
        )
        let shots = try raw.resolve(baseline)
        let plan = ResolvedPlaygroundPlan(baseline: baseline, shots: shots)
        // Validate the complete plan before allocating the GPU or writing the first file.
        for shot in shots {
            do {
                _ = try live.checkStory(shot.story, variant: shot.variant)
                try HeadlessStepperConfig.checkSize(plan.size(for: shot.sizing, live: live), scale: shot.scale)
            } catch { throw ToolingError.invalidArgument("shot #\(shot.index): \(error.localizedDescription)") }
        }
        return plan
    }

    static func executePlan<State>(_ plan: ResolvedPlaygroundPlan, _ ctx: HeadlessRunPrepared<State>) throws -> Output {
        guard let live = ctx.runtime.playgroundLive else {
            throw ToolingError.invalidArgument("--plan requires an enabled App.playground")
        }
        let start = RuneExecutionContext.hostUptime
        var cache: ResolvedPlaygroundPlan.CachedFrame?
        var now = ctx.runtime.currentTime
        var steps = 0
        var lastPixels: Frame?
        var settle: SettleOutcome?
        var overlaps = [String]()
        for shot in plan.shots {
            do {
                let size = plan.size(for: shot.sizing, live: live)
                let pixels = try ctx.advancePlan(shot, size: size, baseline: plan.baseline, cache: &cache, now: &now,
                                                 steps: &steps, settleOutcome: &settle, overlaps: &overlaps)
                let cropped = try ctx.cropShot(pixels, shot: shot)
                try cropped.writePNG(to: URL(fileURLWithPath: PlaygroundCapturePlan.outputPath(shot.output)))
                lastPixels = cropped
            } catch { throw ToolingError.invalidArgument("shot #\(shot.index): \(error.localizedDescription)") }
        }
        guard let shot = plan.shots.last, let lastPixels else {
            throw ToolingError.invalidArgument("--plan must contain at least one shot")
        }
        let run = ctx.initialPublishedRun
        run.scale = shot.scale
        run.fps = Float(shot.fps)
        run.size = ctx.vp
        run.start = 0
        run.frames = steps
        run.end = shot.at
        let output = ctx.standardError
        if let summary = ctx.compositor?.summary() { output.write(Data("\(summary)\n".utf8)) }
        for req in ctx.runtime.urlOpener.takeRequests() {
            output.write(Data("rune: open_url \(req.logURL) (headless: not opened)\n".utf8))
        }
        for req in ctx.runtime.takePathRequests() {
            output.write(Data("rune: \(req.action.rawValue)_path \(req.path) (headless: not opened)\n".utf8))
        }
        let elapsed = String(format: "%.2f", RuneExecutionContext.hostUptime - start)
        let plural = plan.shots.count == 1 ? "" : "s"
        output.write(Data("rune: wrote \(plan.shots.count) plan shot\(plural) in \(elapsed) s wall\n".utf8))
        let tree = try ctx.runtime.enrichedTreeJSONData(realTime: now, settle: settle)
        return Output(finalFrame: lastPixels, treeJSON: tree, frameCount: steps, windowKeys: [ctx.windowKey],
                      chromeOverlaps: overlaps, settleOutcome: settle)
    }
}
