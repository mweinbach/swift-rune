#if os(Windows)
import CRuneWin32
import Foundation
import RuneMotion

private func windowsOverlayCursor() -> (Int32, Int32)? {
    var x: Int32 = 0, y: Int32 = 0
    return rune_win_overlay_pointer(&x, &y) != 0 ? (x, y) : nil
}

@MainActor
private enum WindowsOverlayLevels {
    static var levels: [(window: OpaquePointer, level: OverlayLevel)] = []
    static func order(_ window: OpaquePointer, _ level: OverlayLevel) {
        levels.removeAll { $0.window == window }
        levels.append((window, level))
        for priority in [OverlayLevel.status, .aboveStatus, .aboveOverlays] {
            for item in levels where item.level == priority { rune_win_overlay_raise(item.window) }
        }
    }
}

@MainActor
final class RuneWindowsOverlayHost<State>: Win32Callback, DesktopOverlayHost {
    private weak var handle: OverlayHandle<State>?

    func systemAppearance(_ settings: OverlayAppearance) {
        handle?.applySystemAppearance(settings)
    }

    private let window: OpaquePointer
    private var renderer: PortableGLRenderer?
    private var layered: LayeredOverlayPainter?
    private var paceGrid: VSyncGrid?
    private let popups: WindowsPopup<State>
    private let accessibility: WindowsAccessibilityHost
    private let dragSource = Win32DragSource()
    private var keyboard = Win32Keyboard()
    private let imeHost = WindowsImeHost()
    private var appliedCursor: Cursor?
    private var nativeCursor = Win32Cursor()
    private var cursorDPI: UInt32 = 0
    private let samples: Win32PointerHook.Samples
    private var observer: PointerObserver { samples.observer }
    private var watch: OpaquePointer?
    private var monitors = [DisplayInfo]()
    private var bounds = [PointerIntRect]()
    private var placement = RuneWinPlacement()
    private var mode = OverlayInput.none
    private var options: OverlayOptions
    private var layout: OverlayGeometry.Placement
    private var regions = [MotionRect]()
    private var buttons: Set<UInt32> = []
    private var last = Vec2.zero
    private var currentMonitor: Int?
    private var refollow = OverlayRefollow()
    private var capabilities: OverlayCapabilities
    private var visible = false
    private var fade: (start: Double, end: Double, from: Double, to: Double)?
    private var alpha = 1.0
    private var closed = false

    init(handle: OverlayHandle<State>) throws {
        self.handle = handle
        let configuration = handle.desktopConfiguration()
        layout = configuration.placement
        options = configuration.options
        capabilities = OverlayCapabilities(
            nonactivatingKeys: OverlayKeys.keysSupport(options.keyPolicy, focuser: true),
            globalPointer: .supported
        )
        capabilities.placement = .supported
        capabilities.alwaysOnTop = .supported
        capabilities.clickThrough = .supported
        capabilities.idleInhibit = .unsupported
        capabilities.shortcutsInhibit = .unsupported
        let backend = handle.desktopBackend(windows: true)
        if backend == .gpuCompositorOverride {
            handle.reportFeatureFallback("overlay \(handle.name) has a compositor and will use the GPU")
        }
        var error = [CChar](repeating: 0, count: 512)
        var cpu = backend == .windowsCpuLayered
        func openWindow(cpu: Bool) -> OpaquePointer? {
            (Array(handle.name.utf16) + [0]).withUnsafeBufferPointer { title in
                if cpu { return rune_win_create_cpu(title.baseAddress, 1, 1, 1, 1, 0, &error, 512) }
                return rune_win_create(title.baseAddress, 1, 1, 1, 1, 0, &error, 512)
            }
        }
        let keys = OverlayKeys.canTakeKeys(configuration.options.keyPolicy)
        func configureWindow(_ window: OpaquePointer) -> Bool {
            var style = RuneWinOptions()
            style.borderless = 1
            rune_win_configure(window, style)
            return rune_win_overlay_setup_mode(
                window, keys ? 1 : 0, WindowsOverlayDiagnostics.omitLayered ? 1 : 0
            ) != 0
        }
        var candidate = openWindow(cpu: cpu)
        if cpu && candidate.map(configureWindow) != true {
            if let candidate { rune_win_destroy(candidate) }
            handle.reportFeatureFallback("layered window setup failed for \(handle.name), using the GPU")
            cpu = false
            candidate = openWindow(cpu: false)
        }
        guard let window = candidate else { throw DesktopWindowError(String(decoding: error.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)) }
        self.window = window
        if cpu {
            let engine = LayeredOverlayPainter(threads: ProcessInfo.processInfo.activeProcessorCount)
            layered = engine
            handle.withLockedRuntime { runtime in
                runtime.installCpuTier(.softwareCpu)
                runtime.setCaptureHosted(true)
                engine.painter.attachMasks(to: runtime.textSystem.glyphAtlas)
            }
        } else {
            do {
                guard configureWindow(window) else {
                    throw DesktopWindowError("Could not compose the Windows RGBA overlay")
                }
                let gl = try PortableGLRenderer.forSurface(resolve: rune_win_gl_proc, isGLES: false)
                renderer = gl
                handle.withLockedRuntime { $0.installGpuTier(gl.adapter) }
                handle.attachOverlayGpu(gl.gpuTracker)
            } catch { rune_win_destroy(window); throw error }
        }
        popups = handle.windowsPopups(window: window)
        accessibility = WindowsAccessibilityHost(window: rune_win_hwnd(window)) { [weak handle] bridge in
            handle?.withLockedRuntime { bridge.update($0) }
        }
        // Unregistering joins in-flight callbacks before destroying the HWND.
        let address = UInt(bitPattern: window)
        samples = Win32PointerHook.Samples(observer: PointerObserver {
            rune_win_overlay_observed(OpaquePointer(bitPattern: address))
        })
        super.init()
        rune_win_start(window, Unmanaged.passUnretained(self).toOpaque(), dispatchWin32, 1, 0)
        configure()
        handle.desktopCreated(windowNumber: nil, capabilities: capabilities, description:
            layered?.surfaceDescription ?? renderer?.adapter.description ?? "Windows overlay")
    }

    private func cursor() -> (Int32, Int32)? {
        guard watch != nil else { return windowsOverlayCursor() }
        return samples.resolve(at: ProcessInfo.processInfo.systemUptime, read: windowsOverlayCursor)
    }

    private func configure(policyOnly: Bool = false) {
        guard let handle else { return }
        let previous = options
        let retarget = handle.takeDisplayRetarget()
        let anchor = currentMonitor.flatMap { monitors.indices.contains($0) ? monitors[$0] : nil }
        let before = placement
        let config = handle.desktopConfiguration()
        options = config.options
        layout = config.placement
        mode = options.input.resolved(interactive: options.interactive)
        monitors = (try? DesktopDisplays.connected()) ?? []
        bounds = monitors.map { d in
            PointerIntRect(d.position.0, d.position.1, Int32(clamping: Int64(d.position.0) + Int64(d.size.0)),
                           Int32(clamping: Int64(d.position.1) + Int64(d.size.1)))
        }
        // Use the same sample to select the display and resolve the offset.
        let sample = cursor()
        let target: Int?
        switch options.display {
        case .primary: target = monitors.firstIndex(where: \.primary)
        case .index(let i): target = i
        case .named(let name): target = monitors.firstIndex { $0.name == name }
        case .id(let id): target = monitors.firstIndex { $0.matches(id) }
        case .native(let id): target = monitors.firstIndex { $0.matches(id) }
        case .underPointer:
            let center = (Int32(clamping: Int64(placement.content_x) + Int64(placement.width / 2)),
                          Int32(clamping: Int64(placement.content_y) + Int64(placement.height / 2)))
            target = OverlayGeometry.resolveLiveDisplayIndex(monitors, bounds: bounds,
                anchor: !retarget && previous.display == .underPointer ? anchor : nil,
                followPointer: options.followPointer, pointerAnchored: options.resolvedPlacement?.pointerOffset != nil,
                windowCenter: center, sampled: sample)
        }
        if let target, monitors.indices.contains(target) { place(on: target, sampled: sample) }
        else if let fallback = monitors.firstIndex(where: \.primary) ?? monitors.indices.first { place(on: fallback, sampled: sample) }
        if previous.keyPolicy != options.keyPolicy {
            _ = rune_win_overlay_set_keys(window, OverlayKeys.canTakeKeys(options.keyPolicy) ? 1 : 0)
        }
        capabilities.nonactivatingKeys = OverlayKeys.keysSupport(options.keyPolicy, focuser: true)
        if previous.excludeFromCapture != options.excludeFromCapture || options.excludeFromCapture && capabilities.captureExclusion == .unknown {
            let applied = rune_win_overlay_exclude(window, options.excludeFromCapture ? 1 : 0) != 0
            capabilities.captureExclusion = options.excludeFromCapture ? (applied ? .requested : .failed) : .unknown
        }
        refreshWatch()
        if visible {
            refreshHit()
            if !policyOnly { WindowsOverlayLevels.order(window, options.level) }
            if !policyOnly || before.width != placement.width || before.height != placement.height ||
                before.scale != placement.scale { rune_win_wake(window) }
        }
    }

    private func place(on index: Int, fitted: OverlayGeometry.Placement? = nil,
                       sampled: (Int32, Int32)? = nil) {
        let d = monitors[index]
        let work = d.workArea()
        let policy = handle?.overlayPointerEdge ?? .clamp
        let area = OverlaySizing.targetAreaPx(placement: options.legacyPlacement, displaySize: d.size,
                                             workAreaSize: work.1, policy: policy)
        let density = max(0.5, Float(d.scale))
        let maxPixels = renderer?.gpuLimits.maxTextureDimension2D ?? OverlaySizing.defaultMaxPhysDim
        let sizing = NativeOverlaySizing(options: options,
            workArea: Vec2(Float(area.0) / density, Float(area.1) / density),
            scale: density, maxPhysDim: maxPixels)
        layout = fitted ?? handle?.prepareNativeFit(sizing) ?? layout
        var frame = OverlayGeometry.physicalFrame(
            display: (d.position, d.size), workArea: work, scale: d.scale,
            at: layout, placement: sizing.fittedTarget(size: layout.size), pointer: sampled ?? cursor(), policy: policy)
        if handle?.overlayPositionManaged == false, placement.width > 0 {
            frame.x = placement.content_x
            frame.y = placement.content_y
        } else {
            currentMonitor = index
        }
        if let layered {
            let size = Win32LayeredOverlay.boundedLayeredSize(
                logical: (Float(frame.width), Float(frame.height)), scale: 1)
            if placement.width != Int32(size.0) || placement.height != Int32(size.1) {
                layered.invalidateFull()
            }
            rune_win_overlay_place(window, frame.x, frame.y, Int32(size.0), Int32(size.1))
        } else {
            let extent = OverlaySizing.overlaySurfaceSize((Float(frame.width), Float(frame.height)),
                                                           scale: 1, maxDim: maxPixels)
            rune_win_overlay_place(window, frame.x, frame.y, Int32(clamping: extent.0), Int32(clamping: extent.1))
        }
        refreshGeometry()
    }

    /// Keep a static cursor badge's backing intact. Re-fit on monitor changes only.
    private func followPointer(_ sample: (Int32, Int32)?) {
        guard options.resolvedPlacement?.isFollowPointer == true,
              handle?.overlayPositionManaged == true,
              let index = currentMonitor, monitors.indices.contains(index) else { return }
        let monitor = monitors[index]
        let frame = OverlayGeometry.physicalFrame(
            display: (monitor.position, monitor.size), workArea: monitor.workArea(), scale: monitor.scale,
            at: layout, placement: options.resolvedPlacement, pointer: sample,
            policy: handle?.overlayPointerEdge ?? .clamp)
        guard frame.x != placement.content_x || frame.y != placement.content_y else { return }
        rune_win_place(window, 1, frame.x, frame.y, 0, 0, 0)
        refreshGeometry()
    }

    private func refreshGeometry() {
        let previous = placement
        guard rune_win_placement(window, &placement) != 0 else { return }
        if previous.width != placement.width || previous.height != placement.height ||
            previous.scale != placement.scale {
            layered?.invalidateFull()
            paceGrid = nil
        }
        let x = placement.content_x, y = placement.content_y
        handle?.publishScreenTransform(visible ? ((x, y), scale) : nil)
        handle?.withLockedRuntime { runtime in
            runtime.setWindowPixels((x, y))
            runtime.setWindowOrigin(WindowEvent.screenOrigin((x, y), scale: scale), at: Date().timeIntervalSinceReferenceDate)
        }
        let canvas = PointerIntRect(x, y, Int32(clamping: Int64(x) + Int64(placement.width)),
                                    Int32(clamping: Int64(y) + Int64(placement.height)))
        let follow = FollowMode(options)
        observer.configure(canvas: canvas, displays: follow.needsDisplays ? bounds : [], follow: follow)
        if watch != nil, let point = cursor() { observer.observe(point) }
    }

    private func refreshWatch() {
        let wanted = acceptsInput && (mode == .regions || FollowMode(options).isActive)
        if wanted && watch == nil {
            watch = rune_win_mouse_watch(Unmanaged.passUnretained(samples).toOpaque()) { context, x, y in
                guard let context else { return }
                let source = Unmanaged<Win32PointerHook.Samples>.fromOpaque(context).takeUnretainedValue()
                source.record((x, y), cursorBefore: windowsOverlayCursor(), at: ProcessInfo.processInfo.systemUptime)
            }
        } else if !wanted && watch != nil {
            rune_win_mouse_unwatch(watch)
            watch = nil
            samples.reset()
        }
        if watch != nil, let point = cursor() { observer.observe(point) }
        capabilities.globalPointer = wanted && rune_win_mouse_watch_active(watch) == 0 ? .failed : .supported
        handle?.desktopCapabilities(capabilities)
    }

    private var scale: Float { max(0.5, Float(placement.scale)) }
    private func local(_ p: (Int32, Int32)) -> Vec2 {
        Vec2(Float(Int64(p.0) - Int64(placement.content_x)) / scale, Float(Int64(p.1) - Int64(placement.content_y)) / scale)
    }
    private var acceptsInput: Bool { visible && fade?.to != 0 }

    private func hit(_ pt: Vec2) -> Bool {
        guard acceptsInput else { return false }
        return !buttons.isEmpty || mode == .all || mode == .regions && regions.contains {
            pt.x >= $0.x && pt.y >= $0.y && pt.x < $0.right && pt.y < $0.bottom
        }
    }
    private func refreshHit() {
        _ = rune_win_click_through(window, hit(cursor().map(local) ?? last) ? 0 : 1)
    }

    func apply(_ command: DesktopOverlayCommand) {
        guard !closed else { return }
        let now = Date().timeIntervalSinceReferenceDate
        switch command {
        case .prewarm:
            guard let handle else { break }
            let viewport = Vec2(Float(placement.width) / scale, Float(placement.height) / scale)
            if let layered {
                _ = handle.desktopRenderFrame(at: now, viewport: viewport, scale: scale,
                                              renderer: nil, window: window, prewarm: true, layered: layered)
                layered.invalidateFull()
                break
            }
            guard let renderer, rune_win_make_current(window) != 0 else { break }
            do { try handle.desktopPrewarm(at: now, viewport: viewport, scale: scale, renderer: renderer) }
            catch {
                let reason = String(describing: error)
                if !handle.recordOverlayGpuFailure(.uncapturedError, reason) { handle.desktopFailure(reason) }
            }
        case .show(let duration):
            let wasHidden = !visible
            visible = true
            if wasHidden { alpha = duration > 0 ? 0 : 1 }
            animate(to: 1, duration: duration, now: now)
            configure()
            if let layered, let handle {
                if wasHidden { handle.withLockedRuntime { $0.settleReveal() } }
                layered.invalidateFull()
                // A layered HWND must have real per-pixel contents before it can appear.
                guard drawFrame(handle, at: now) != -2, visible else { return }
            }
            rune_win_show(window, 1)
            WindowsOverlayLevels.order(window, options.level)
            rune_win_wake(window)
        case .hide(let duration):
            handle?.withLockedRuntime { _ in popups.cancel() }
            rune_win_overlay_release_pointer(window)
            if duration > 0 && visible && alpha > 0 {
                animate(to: 0, duration: duration, now: now)
                refreshWatch()
                refreshHit()
            } else { hide(at: now) }
        case .pointerEdge:
            if handle?.overlayPositionManaged == true, options.resolvedPlacement?.pointerOffset != nil {
                configure(policyOnly: true)
            }
        case .configure: configure()
        case .refollow:
            let sample = cursor()
            let pointer = sample.flatMap { point in bounds.firstIndex { $0.contains(point) } }
            if let away = refollow.sample(current: currentMonitor, pointer: pointer,
                                         underPointer: options.display == .underPointer) {
                place(on: away, sampled: sample)
            } else {
                followPointer(sample)
            }
        case .focus:
            if visible && OverlayKeys.canTakeKeys(options.keyPolicy) {
                _ = rune_win_overlay_request_keys(window)
            }
        case .wake, .armTimer:
            _ = handle?.drainShownPointers(at: now)
            if visible { rune_win_wake(window) }
            else { handle?.withLockedRuntime { if $0.hasPopup { popups.cancel() } } }
        case .release, .discardSurface: close()
        }
    }

    private var alphaByte: UInt8 { UInt8((min(1, max(0, alpha)) * 255).rounded()) }
    private var origin: (Int32, Int32) { (placement.content_x, placement.content_y) }

    private func applyAlpha() {
        if let layered {
            if !layered.fade(origin: origin, alpha: alphaByte, present: submitLayered) {
                handle?.reportPresentFailure("CPU layered overlay fade failed")
                layered.invalidateFull()
                rune_win_wake(window)
            }
        } else {
            rune_win_overlay_alpha(window, alphaByte)
        }
    }

    private func animate(to target: Double, duration: Double, now: Double) {
        fade = duration > 0 && alpha != target ? (now, now + duration, alpha, target) : nil
        if fade == nil { alpha = target }
        applyAlpha()
        rune_win_overlay_due(window, fade == nil ? 0 : 10)
    }

    private func hide(at now: Double) {
        visible = false
        handle?.updateOverlayPosition(.leftReleased)
        fade = nil
        buttons.removeAll()
        WindowsOverlayLevels.levels.removeAll { $0.window == window }
        rune_win_show(window, 0)
        layered?.hide()
        if layered != nil { rune_win_overlay_discard(window) }
        paceGrid = nil
        refreshWatch()
        handle?.advanceDue(at: now)
        let release = handle?.desktopPresence().releaseAt
        rune_win_overlay_due(window, release.map { UInt32(min(Double(Int32.max), max(1, ceil(($0 - now) * 1000)))) } ?? 0)
    }

    private func tick(at now: Double) {
        guard let fade else { handle?.advanceDue(at: now); return }
        let t = min(1, max(0, (now - fade.start) / (fade.end - fade.start)))
        alpha = fade.from + (fade.to - fade.from) * t
        applyAlpha()
        if t < 1 { rune_win_overlay_due(window, 10) }
        else if fade.to == 0 { hide(at: now) }
        else { self.fade = nil }
    }

    /// Post OLE's drag while the native move still owns its press. A preview reads
    /// this overlay's framebuffer even if a different Rune window presented last.
    private func observe(_ point: Vec2, mods: Mods = .none, at now: Double, handle: OverlayHandle<State>) -> Bool {
        guard mode != .none, handle.acceptNativePointer(.move(.native)) else { return false }
        let dirty = handle.withLockedRuntime { $0.overlayObserveWindowPointer(at: point, mods: mods, at: now) }
        if buttons.contains(0), handle.takeOverlayDragRequest(canMove: true) {
            rune_win_titlebar(window, 0)
            return true
        }
        guard !dragSource.pending, let start = handle.withLockedRuntime({ $0.takeDragOut() }) else { return dirty }
        var binding = RuneOverlayGLBinding()
        let bound = renderer != nil && rune_win_overlay_bind(window, &binding) != 0
        let picture = (bound || start.item.dragImage != nil) ? DesktopDragPreview.picture(
            start: start, scale: scale, pixelWidth: Int(placement.width), pixelHeight: Int(placement.height)) : nil
        if bound { rune_win_overlay_restore(binding) }
        dragSource.begin(window: window, start: start, picture: picture, scale: scale) { [weak handle] outcome in
            handle?.withLockedRuntime { runtime in
                runtime.queueDragEnd(path: start.path, outcome)
                runtime.waker.wake()
            }
        }
        _ = handle.applyInput()
        return true
    }

    private func submitLayered(_ update: Win32LayeredOverlay.LayeredUpdate, _ target: CpuBootTarget?) -> Bool {
        func submit(_ pixels: UnsafePointer<UInt8>?, _ stride: Int32, _ dirty: UnsafePointer<Int32>?) -> Bool {
            rune_win_overlay_layered(window, pixels, update.size.0, update.size.1, stride,
                                    update.dst.0, update.dst.1, update.blend.sourceConstantAlpha, dirty) != 0
        }
        guard let target else { return submit(nil, 0, nil) }
        return target.pixels.withUnsafeBufferPointer { bytes in
            if let dirty = update.dirty {
                return dirty.withUnsafeBufferPointer { submit(bytes.baseAddress, Int32(target.stride), $0.baseAddress) }
            }
            return submit(bytes.baseAddress, Int32(target.stride), nil)
        }
    }

    private func promoteLayered(_ handle: OverlayHandle<State>) throws {
        handle.reportFeatureFallback("first layered update failed for \(handle.name), switching to the GPU")
        layered?.painter.registerTracker(nil)
        layered = nil
        handle.withLockedRuntime { runtime in
            runtime.setCaptureHosted(false)
            runtime.setRenderTier(nil)
            runtime.resetShaderStatuses()
        }
        guard rune_win_overlay_promote(window) != 0 else {
            throw DesktopWindowError("Could not switch the failed layered overlay to OpenGL")
        }
        let gl = try PortableGLRenderer.forSurface(resolve: rune_win_gl_proc, isGLES: false)
        renderer = gl
        handle.withLockedRuntime { $0.installGpuTier(gl.adapter) }
        handle.attachOverlayGpu(gl.gpuTracker)
        handle.desktopSurface(gl.adapter.description)
        applyAlpha()
    }

    private func drawFrame(_ handle: OverlayHandle<State>, at now: Double, timer: Bool = false) -> Int32 {
        guard visible, placement.width > 0, placement.height > 0 else { return -1 }
        if layered == nil, let delay = handle.overlayHoldDelay() { return Int32(max(1, ceil(delay * 1000))) }
        handle.withLockedRuntime { _ = accessibility.drainActions($0, at: now) }
        var viewport = Vec2(Float(placement.width) / scale, Float(placement.height) / scale)
        if let next = handle.prepareLiveFit(at: now, viewport: viewport, scale: scale),
           let monitor = currentMonitor, monitors.indices.contains(monitor) {
            place(on: monitor, fitted: next)
            viewport = Vec2(Float(placement.width) / scale, Float(placement.height) / scale)
        }
        guard let result = handle.desktopRenderFrame(at: now, viewport: viewport, scale: scale, renderer: renderer,
                                                     window: window, layered: layered,
                                                     refreshMilliHz: UInt32(clamping: Int64(rune_win_refresh_hz(window)) * 1000),
                                                     timer: timer) else { return -1 }
        do {
            if let layered {
                let outcome = handle.withLockedRuntime { runtime in
                    layered.paint(result.frame, runtime: runtime, origin: origin, alpha: alphaByte,
                                  present: submitLayered)
                }
                switch outcome {
                case .presented(let degraded, let log):
                    if log, let degraded {
                        handle.reportFeatureFallback("CPU overlay \(handle.name) degraded \(degraded)")
                    }
                    handle.desktopSurface(layered.surfaceDescription)
                    handle.desktopSubmitted(result.frame, scale: scale, renderer: nil)
                case .unchanged:
                    handle.desktopSurface(layered.surfaceDescription)
                case .heldPreviousFrame(let reason, let log):
                    if log { handle.reportFeatureFallback("holding CPU overlay \(handle.name) for \(reason)") }
                case .firstFrameUnavailable(let reason):
                    handle.desktopFailure("CPU overlay cannot render frame 1: \(reason) requires RendererKind.gpu")
                    return -2
                case .failed(initial: true):
                    handle.reportPresentFailure("Initial UpdateLayeredWindowIndirect failed")
                    try promoteLayered(handle)
                    return drawFrame(handle, at: now)
                case .failed(initial: false):
                    handle.reportPresentFailure("UpdateLayeredWindowIndirect failed on \(handle.name)")
                }
            } else if let renderer, !result.unchanged {
                handle.overlayTextureAcquired()
                defer { handle.overlayTextureReleased() }
                let activity = try handle.desktopDraw(result.frame, at: now, renderer: renderer)
                guard !handle.pollTerminalGpuLoss() else { return -1 }
                guard rune_win_swap(window) != 0 else { throw DesktopWindowError("The Windows overlay swap failed") }
                GpuEvents.presented()
                handle.desktopSubmitted(result.frame, scale: scale, renderer: renderer, activity: activity)
            }
        } catch {
            let reason = String(describing: error)
            if !handle.recordOverlayGpuFailure(.surfaceFailed, reason) { handle.desktopSurfaceRefused(reason) }
            return -2
        }
        handle.withLockedRuntime { runtime in
            accessibility.update(runtime)
            imeHost.sync(runtime, window: window,
                         focused: runtime.windowFocused && acceptsInput && OverlayKeys.canTakeKeys(options.keyPolicy),
                         scale: scale)
            if acceptsInput { popups.pump() }
            else if runtime.hasPopup { popups.cancel() }
            let nextCursor = runtime.currentCursor()
            let dpi = UInt32((scale * 96).rounded())
            if appliedCursor != nextCursor || cursorDPI != dpi {
                nativeCursor.apply(nextCursor, dpi: dpi, window: window)
                appliedCursor = nextCursor
                cursorDPI = dpi
            }
        }
        if regions != result.regions { regions = result.regions; refreshHit() }
        if let next = handle.takeNativeFit(), let monitor = currentMonitor, monitors.indices.contains(monitor) {
            place(on: monitor, fitted: next)
            rune_win_wake(window)
        }
        var wake = result.nextWake
        let submitted = Date().timeIntervalSinceReferenceDate
        if result.isAnimating {
            guard layered != nil else { return RUNE_WIN_CONTINUE_MOTION }
            paceGrid = .desktop(now: submitted, refreshHz: rune_win_refresh_hz(window), previous: paceGrid, polled: now)
            let next = paceGrid.map { PollPaceConstants.nextTick(after: submitted, grid: $0) }
                ?? submitted + WindowPacingConstants.timerFrame
            wake = min(next, wake ?? next)
        }
        return wake.map { Int32(min(Double(Int32.max), max(1, ceil(($0 - submitted) * 1000)))) } ?? -1
    }

    override func receive(_ event: RuneWinEvent) -> Int32 {
        guard let handle, !closed else { return -1 }
        let now = Date().timeIntervalSinceReferenceDate
        let point = Vec2(Float(event.x) / scale, Float(event.y) / scale)
        let mods = Win32KeyMap.modifiers(event.mods)
        var edge: NativeInputEdge?
        defer {
            if let edge, handle.dispatchOverlayInput(edge, at: now), visible && !closed {
                let next = handle.withLockedRuntime { runtime in
                    accessibility.update(runtime)
                    imeHost.sync(runtime, window: window,
                                 focused: runtime.windowFocused && acceptsInput && OverlayKeys.canTakeKeys(options.keyPolicy),
                                 scale: scale)
                    if acceptsInput { popups.pump() }
                    else if runtime.hasPopup { popups.cancel() }
                    return runtime.overlayInteractiveRegions()
                }
                if regions != next { regions = next; refreshHit() }
            }
        }
        switch event.kind {
        case RUNE_WIN_FRAME: return drawFrame(handle, at: now, timer: event.value == RUNE_WIN_DRAW_TIMER)
        case RUNE_WIN_OVERLAY_DUE: tick(at: now)
        case RUNE_WIN_OVERLAY_HIT: return hit(point) ? 1 : 0
        case RUNE_WIN_OVERLAY_POINTER:
            guard acceptsInput, watch != nil, let p = observer.take() else { break }
            if options.followPointer && options.display == .underPointer && handle.overlayPositionManaged,
               let target = bounds.firstIndex(where: { $0.contains(p) }), target != currentMonitor {
                place(on: target, sampled: p)
            } else {
                followPointer(p)
            }
            last = local(p)
            _ = rune_win_click_through(window, hit(last) ? 0 : 1)
            if observe(last, at: now, handle: handle) { rune_win_wake(window) }
        case RUNE_WIN_SIZE, RUNE_WIN_POSITION:
            if event.kind == RUNE_WIN_POSITION &&
                (event.x != placement.content_x || event.y != placement.content_y) {
                handle.updateOverlayPosition(.windowMoved)
            }
            handle.releaseOverlayHold()
            refreshGeometry()
        case RUNE_WIN_RESIZE_EXIT:
            handle.updateOverlayPosition(.leftReleased)
            refreshGeometry()
        case RUNE_WIN_SETTINGS:
            notifyHourCycleSettingChange()
            handle.withLockedRuntime { _ = $0.syncWindowsHourCycleIfChanged() }
            let area = event.text.map { Array(UnsafeBufferPointer(start: $0, count: Int(event.length))) }
            PlatformLanguages.notifySettingChange(area)
            configure()
        case RUNE_WIN_SESSION_LOCK: Clipboard.shared.clearCurrentSecret()
        case RUNE_WIN_MOVE:
            guard acceptsInput else { return 0 }
            last = point
            return observe(point, mods: mods, at: now, handle: handle) ? 1 : 0
        case RUNE_WIN_LEAVE:
            guard mode != .none, handle.acceptNativePointer(.leave(.native)) else { return 0 }
            handle.withLockedRuntime { rt in
                if rt.hasPointerMap() { _ = rt.observePointerLeave(at: now) }
                else { rt.pointerExit(at: now) }
            }
        case RUNE_WIN_DOWN, RUNE_WIN_UP:
            guard acceptsInput else { break }
            let mapping: [PointerButton] = [.primary, .secondary, .middle, .back, .forward]
            guard mapping.indices.contains(Int(event.value)) else { break }
            let button = mapping[Int(event.value)]
            let ownership: OverlayOwnershipEvent = event.kind == RUNE_WIN_DOWN
                ? .down(source: .native, button: button) : .up(source: .native, button: button)
            guard handle.acceptNativePointer(ownership) else { break }
            edge = .pointer
            last = point
            if event.kind == RUNE_WIN_DOWN {
                buttons.insert(event.value)
                handle.withLockedRuntime { rt in
                    _ = rt.dispatchMappedHostButton(at: rt.mapWindowPoint(point), button: button,
                                                    pressed: true, mods: mods, at: now)
                }
                if button == .primary && handle.takeOverlayDragRequest(canMove: true) {
                    rune_win_titlebar(window, 0)
                }
            } else {
                buttons.remove(event.value)
                if button == .primary { handle.updateOverlayPosition(.leftReleased) }
                handle.withLockedRuntime { rt in
                    _ = rt.dispatchMappedHostButton(at: rt.mapWindowPoint(point), button: button,
                                                    pressed: false, mods: mods, at: now)
                }
                _ = handle.applyInput()
            }
            refreshHit()
        case RUNE_WIN_CAPTURE_LOST:
            guard handle.acceptNativePointer(.cancel(.native)) else { break }
            edge = .pointer
            buttons.removeAll()
            handle.withLockedRuntime { $0.windowReleaseLost(at: last, at: now) }
            _ = handle.applyInput()
            refreshHit()
        case RUNE_WIN_WHEEL:
            guard acceptsInput, handle.acceptNativePointer(.wheel(.native)) else { break }
            handle.withLockedRuntime { runtime in
                guard let mapped = runtime.mapWindowPoint(point) else { return }
                runtime.windowsWheel(count: event.count, ticks: event.ticks, horizontal: event.horizontal != 0,
                                     at: mapped, mods: mods, now: now)
            }
        case RUNE_WIN_KEY_DOWN, RUNE_WIN_KEY_UP:
            guard acceptsInput, handle.acceptNativeKey() else { return 0 }
            edge = .keyboard
            let down = event.kind == RUNE_WIN_KEY_DOWN
            let altGr = mods.ctrl && (event.mods & 16) != 0
            let layout = UnicodeScalar(event.layout_char)
            let shortcut = UnicodeScalar(event.shortcut_char)
            return handle.withLockedRuntime { runtime in
                self.keyboard.key(vk: event.value, scan: event.scan, down: down,
                                  repeated: event.repeated != 0, mods: mods, altGr: altGr,
                                  layoutCharacter: layout, shortcutCharacter: shortcut, to: runtime, at: now)
            } ? 1 : 0
        case RUNE_WIN_CHAR:
            guard acceptsInput, handle.acceptNativeKey() else { return 0 }
            edge = .keyboard
            let altGr = mods.ctrl && (event.mods & 16) != 0
            return handle.withLockedRuntime { runtime in
                self.keyboard.character(UInt16(truncatingIfNeeded: event.value), scan: event.scan, mods: mods,
                                        altGr: altGr, repeated: event.repeated != 0, to: runtime, at: now)
            } ? 1 : 0
        case RUNE_WIN_IME_PREEDIT, RUNE_WIN_IME_COMMIT, RUNE_WIN_IME_ENABLED, RUNE_WIN_IME_DISABLED:
            guard acceptsInput, handle.acceptNativeKey() else { return 0 }
            if event.kind == RUNE_WIN_IME_COMMIT { edge = .keyboard }
            return handle.withLockedRuntime { runtime in
                imeHost.dispatch(event, to: runtime, at: now)
            } ? 1 : 0
        case RUNE_WIN_CLOSE: handle.hide()
        case RUNE_WIN_FOCUS:
            handle.releaseOverlayHold()
            let focused = event.value != 0
            if !focused { keyboard = Win32Keyboard() }
            handle.deliverNativeFocus(focused, at: now)
            if !focused && !closed {
                handle.withLockedRuntime { runtime in
                    imeHost.sync(runtime, window: window, focused: false, scale: scale)
                }
            }
        default: break
        }
        return 0
    }

    func close() {
        guard !closed else { return }
        closed = true
        WindowsOverlayLevels.levels.removeAll { $0.window == window }
        rune_win_mouse_unwatch(watch)
        watch = nil
        handle?.withLockedRuntime { _ in popups.close() }
        accessibility.close()
        rune_win_drag_cancel(rune_win_hwnd(window))
        handle?.attachOverlayGpu(nil)
        if let renderer {
            if rune_win_make_current(window) != 0 { renderer.close() } else { renderer.abandon() }
        }
        if let layered {
            layered.painter.registerTracker(nil)
            handle?.withLockedRuntime { $0.closeFrameCaptureHost() }
        }
        rune_win_destroy(window)
        handle?.desktopClosed()
    }
}

/// Bridges Windows atomic replace (`MoveFileExW` + `MOVEFILE_REPLACE_EXISTING`) and yield/sleep
/// for `Prefs` without adding `CRuneWin32` imports to `DesktopIntegration.swift` (`#1284`).
internal func runeWindowsReplaceFile(from source: URL, to destination: URL) -> UInt32 {
    let src = Array(source.path.utf16) + [0]
    let dst = Array(destination.path.utf16) + [0]
    return src.withUnsafeBufferPointer { s in
        dst.withUnsafeBufferPointer { d in
            rune_win_replace_file(s.baseAddress, d.baseAddress)
        }
    }
}

internal func runeWindowsYieldOrSleep(ms: UInt32) {
    rune_win_yield_or_sleep_ms(ms)
}
#endif
