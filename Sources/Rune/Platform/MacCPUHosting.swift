#if os(macOS)
import AppKit
import Metal
import QuartzCore

/// A CPU window has no device, drawable or display link. A caller-owned
/// device always takes priority over the process-wide launch preference.
@MainActor
extension MacCPUWindow {
    /// Start pipeline compilation beside AppKit launch. A CPU-only
    /// window and a caller-owned device never need a provisional GPU.
    static func prewarmIfNeeded(mode: CpuFirst, policy: GpuLossPolicy, externalGPU: ExternalGpu?) {
        guard externalGPU == nil else { return }
        let effective: CpuFirst = policy == .terminal ? .off : mode.effective()
        if !effective.macOSOpensOnCPU(policy: GpuAdapterPicker.envPolicy(), hasGPU: false,
                                     hasMetalDevice: MTLCreateSystemDefaultDevice() != nil) {
            prewarmGpu()
        }
    }

    static func renderer(mode: CpuFirst, policy: GpuLossPolicy, externalGPU: ExternalGpu?, screen: NSScreen?) throws -> MetalRenderer? {
        let effective: CpuFirst = policy == .terminal ? .off : mode.effective()
        if effective.macOSOpensOnCPU(policy: GpuAdapterPicker.envPolicy(), hasGPU: externalGPU != nil,
                                    hasMetalDevice: MTLCreateSystemDefaultDevice() != nil) {
            if effective != .only { GpuBackendPolicy.markMetalUnavailable("no Metal device") }
            return nil
        }
        LaunchMarks.mark("gpu.begin")
        return try WindowRendererLaunch.build {
            try MetalRenderer.forWindow(externalGpu: externalGPU, preferredDevice: MetalAdapterPicker.forScreen(screen))
        } shader: { $0.uberShader }
    }

    static func install(in view: NSView, colorSpace: MacColorSpace, anchor: ResizeAnchor) -> MacCPUWindow {
        let scale = view.window.map { MacOSWindowOrigin.backingScale(of: $0) } ?? NSScreen.main?.backingScaleFactor ?? 1
        let root = CALayer()
        MacOSMetalLayerSurface.disableImplicitAnimations(on: root)
        root.contentsScale = scale
        root.frame = view.bounds
        root.isOpaque = view.window?.isOpaque ?? true
        view.layer = root
        let sink = MacCPULayer(root: root, alpha: !root.isOpaque, scale: Double(scale),
                               colorSpace: colorSpace, anchor: anchor)
        let frames = MacCPUFrames(sink: sink, alpha: !root.isOpaque, scale: Double(scale), anchor: anchor)
        return MacCPUWindow(frames: frames)
    }

    enum Submission {
        case closed, blocked, unchanged
        case submitted(Double)
    }

    static func frameInterval(in view: NSView) -> TimeInterval {
        let fps = view.window?.screen?.maximumFramesPerSecond ?? 0
        return CpuFirst.monitorFrameInterval(refreshMilliHz: fps > 0 ? UInt32(clamping: fps * 1_000) : nil)
    }

    /// Share processing between the typed application and erased window
    /// groups. Keep the old contents and retry if a frame cannot be painted.
    func draw<State>(_ runtime: Runtime<State>, in view: NSView, nativeViews: MacNativeViews,
                     materialHost: (Bool) -> RuneMaterialHost?,
                     at time: Double, started: Double, force: Bool, reports: FrameReports<State>?,
                     compositor: AnyCompositor<State>?, timing: (any WindowFrameTiming)?,
                     applyWindowRequests: () -> Bool) -> Submission {
        guard let layer = view.layer else { return .blocked }
        let before = runtime.viewCommitCount
        prepareFrame(runtime)
        runtime.nativeDotCycles = false
        let transparent = view.window.map { !$0.isOpaque } ?? !layer.isOpaque
        if layer.isOpaque == transparent { layer.isOpaque = !transparent }
        frames.setScale(Double(layer.contentsScale))
        frames.setAlpha(transparent)
        let mode = MaterialMode.launchMode
        let gate = LoopGate(hidden: view.window?.isVisible != true, liveResize: view.inLiveResize,
                            compositorAnimating: compositor?.isAnimating == true,
                            nativeBlocking: runtime.nativeMaterials)
        var frame = FrameStageEmitter.withStage(.runtime) {
            runtime.cpuHostFrame(self, at: time, firstFrameReady: runtime.cpuPaintOwners?.presented == true,
                                 fullRepaint: force || lastBlocker != nil, gate: gate,
                                 compositorDrawsOwn: compositor?.drawsOwnContent == true) {
                runtime.renderFrame(at: time)
            }
        }
        let material = runtime.resolveCPUMaterials(&frame, transparent: transparent, mode: mode)
        if frames.alpha { frame.clearColor = .zero }
        let updateMs = (CACurrentMediaTime() - started) * 1_000
        if applyWindowRequests() { return .closed }
        let ok = try? FrameStageEmitter.withStage(.encode) {
            try paint(frame, smoothing: runtime.fontSmoothing, compositor: compositor != nil,
                      atlasResets: Int(clamping: runtime.textSystem.glyphAtlas.resets), force: force)
        }
        if runtime.serviceGpuResources(nil as MetalRenderer?, at: time) { runtime.waker.wake() }
        guard ok == true else {
            if let reason = lastBlocker {
                runtime.reportNeedsGpu(reason, scene: CpuBootScene(frame: frame, compositor: compositor != nil,
                    smoothing: runtime.fontSmoothing, atlasResets: Int(clamping: runtime.textSystem.glyphAtlas.resets)),
                    firstFrame: runtime.cpuPaintOwners?.presented != true, waitsForGpu: false)
            }
            timing?.skipped(.surface)
            return .blocked
        }
        if degraded { LaunchMarks.mark("cpu_first.degraded_paint") }
        runtime.cpuPaintOwners?.painted()
        let changed = damage
        let sent: Bool? = FrameStageEmitter.withStage(.present) {
            func submit() -> Bool? {
                nativeViews.present(runtime, in: view, layer: layer, synchronized: false) { _ in present() }
            }
            guard let host = materialHost(material.active) else { return submit() }
            return host.presentCPU(draws: material.active ? frame.materials : [], in: view,
                                   layer: layer, scale: layer.contentsScale, mode: mode,
                                   limit: runtime.maxNativeMaterials, submit)
        }
        if sent != true, changed?.isEmpty != true {
            timing?.skipped(.surface)
            return .blocked
        }
        let submitted = CACurrentMediaTime()
        if sent == true { runtime.cpuPaintOwners?.didPresent() }
        runtime.recordPresentedDamage(changed)
        runtime.submittedWithoutClock(frameSeq: reports?.nextSeq)
        runtime.interactionSubmitted(at: submitted)
        if sent == true, frames.alpha, view.window?.hasShadow == true { view.window?.invalidateShadow() }
        if sent != true, !force {
            timing?.unchanged(presentsAt: nil)
            return .unchanged
        }
        (timing as? FrameRedraw<State>)?.finish(runtime)
        reports?.presented(frame, at: time, started: started, updateMs: updateMs, drawCount: 1,
                           committed: runtime.viewCommitCount != before, runtime: runtime, compositor: compositor,
                           target: nil, refreshHz: 1 / Self.frameInterval(in: view), submitted: submitted)
        return .submitted(submitted)
    }
}
#endif
