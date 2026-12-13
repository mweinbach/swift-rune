#if !os(WASI)
import Foundation
import RuneRef

/// Each inspected window retains its own cursor, semantic history and clock.
/// Incoming RPCs stay on the owning window thread, even with unrelated app
/// state types in a multiwindow host.
protocol InspectionTarget: AnyObject {
    associatedtype Model
    var inspectionRuntime: Runtime<Model> { get }
}

extension Runtime: InspectionTarget {
    var inspectionRuntime: Runtime<State> { self }
}

extension InspectionTarget {
    var inspectClock: Double { inspectionRuntime.currentTime }
    var inspectAnimationTime: Double { inspectionRuntime.t }
    var inspectRevision: UInt64 { inspectionRuntime.commitCount }
    var inspectDark: Bool { inspectionRuntime.systemDark }
    var inspectSize: Vec2 { inspectionRuntime.windowViewport() }
    var inspectScale: Float { inspectionRuntime.pixelScale }
    var inspectAnimating: Bool { inspectionRuntime.isAnimating }
    var inspectDirty: Bool {
        let rt = inspectionRuntime
        return rt.hasPendingCommit || rt.hasPendingActions || rt.hasPendingInput ||
            rt.hasPendingFrameCaptures || rt.hasCaptureAnswers || rt.hasPendingWindowFrame
    }
    var inspectWake: Double? { inspectionRuntime.nextWakeDeadline(after: inspectClock) }
    var inspectPopup: Bool { inspectionRuntime.popupJSON() != nil }
    var inspectUserPresence: Bool { inspectionRuntime.userPresence != nil }
    var inspectFileDialog: Bool {
        inspectionRuntime.fileDialogJSON() != nil || inspectionRuntime.hasOpenFilesDialog()
    }

    func inspectMatches(_ condition: InspectionWait, window: InspectionWindow) -> Bool {
        condition.matches(inspectionRuntime, frame: window.frame, idle: window.idle)
    }

    func inspectTree(_ window: InspectionWindow) -> InspectionObject {
        window.semantics.tree(inspectionRuntime, window: window.key, frame: window.frame,
                              idle: window.idle, time: inspectClock)
    }

    func inspectDiff(_ window: InspectionWindow, since: UInt64?, allowKeys: [String]) -> InspectionObject {
        window.semantics.diff(inspectionRuntime, window: window.key, frame: window.frame,
                              idle: window.idle, since: since, allowKeys: allowKeys)
    }

    func inspectFind(_ query: InspectionQuery, window: InspectionWindow) -> InspectionObject {
        query.evaluate(inspectionRuntime, window: window.key, frame: window.frame)
    }

    func inspectCapture(_ window: InspectionWindow, options: Runecap.Options) -> Runecap {
        var surface = window.surface
        if let counts = inspectionRuntime.surfaceMeter?.totalsSnapshot() {
            surface.redraws = counts.redraws
            surface.unpaced = counts.unpaced
            surface.presents = counts.presents
            surface.skipped = counts.skipped
            surface.occluded = counts.occluded
            surface.timeouts = counts.timeouts
            surface.outdated = counts.outdated
            surface.configures = counts.configures
        }
        return window.semantics.capture(inspectionRuntime, window: window.key, frame: window.frame,
                                        options: options, surface: surface)
    }

    func inspectAction(_ action: InspectionAction, window: InspectionWindow) throws {
        try window.semantics.dispatch(action, to: inspectionRuntime, at: inspectClock)
    }

    func inspectResize(_ size: Vec2) {
        inspectionRuntime.setViewport(size, pixelScale: inspectScale)
    }

    func inspectAppearance(_ patch: InspectionAppearance, window: InspectionWindow) {
        let rt = inspectionRuntime
        if let scheme = patch.scheme {
            switch scheme {
            case .light: window.setScheme?(.light); rt.systemDark = false
            case .dark: window.setScheme?(.dark); rt.systemDark = true
            case .system:
                if let setScheme = window.setScheme { setScheme(.system) }
                else { rt.systemDark = window.initialDark }
            }
        }
        HeadlessLivePreferences(prefer: .init(reduceMotion: patch.reduceMotion,
            reduceTransparency: patch.reduceTransparency, increaseContrast: patch.increaseContrast),
            textScale: patch.textScale).apply(to: rt)
    }

    func inspectQueueFrame(_ rect: SIMD4<Float>?, callback: @escaping CaptureRegistry.RawFrameCallback) {
        inspectionRuntime.captureRawFrame(rect, callback)
    }

    func inspectCancelFrames() {
        inspectionRuntime.cancelFrameCaptures(.windowClosed)
    }

    func inspectStep(by seconds: Double) {
        let rt = inspectionRuntime
        _ = rt.frame(at: rt.currentTime + seconds)
    }

    var inspectPendingPresentation: Bool { inspectionRuntime.hasPendingAfterPresented }

    func inspectFallback(at time: Double) {
        let rt = inspectionRuntime
        let hosted = CaptureRegistry.withHost(rt.runtimeId, create: false) { $0.hosted } ?? false
        if hosted { rt.setCaptureHosted(false) }
        defer { if hosted { rt.setCaptureHosted(true) } }
        _ = rt.renderFrame(at: time)
    }
}

struct InspectionClock {
    private(set) var mode: InspectionClockMode = .wall
    private(set) var pending: Double = 0

    mutating func set(_ next: InspectionClockMode) {
        mode = next
        if mode == .wall { pending = 0 }
    }

    mutating func queue(_ dt: Double) throws {
        guard mode == .virtual else {
            throw InspectionFailure("clock is in wall mode, switch to virtual mode first with {\"mode\": \"virtual\"}", code: .clock)
        }
        let max = RuneInspectionProtocol.maxClockAdvance
        guard dt.isFinite && (0...max).contains(dt) else {
            throw InspectionFailure("clock advance must be finite and between 0 and 60 seconds", code: .clock)
        }
        pending = min(max, pending + dt)
    }

    mutating func take() -> Double? {
        guard mode == .virtual else { return nil }
        defer { pending = 0 }
        return pending
    }
}

final class InspectionWindow {
    struct OverlaySnapshot {
        let frame: UInt64
        let shown: Bool
        let suspended: Bool
        let idle: Bool
    }
    var overlay: (() -> OverlaySnapshot?)?
    var overlaySuspended = false

    func updateOverlay() {
        guard !closed, let overlay else { return }
        guard let state = overlay() else { finish(); return }
        visible = state.shown
        overlaySuspended = state.suspended
        if state.frame > frame {
            surface.presents = state.frame
            redraw = false
        }
        hostBusy = !state.idle
    }
    static let fallbackDelay: Double = 0.25
    let key: String
    let target: any InspectionTarget
    let initialDark: Bool
    var inputDenied: Bool
    let headless: Bool
    let semantics = InspectionSemantics()
    var pointer: ScriptPointer
    var clock = InspectionClock()
    var surface = Runecap.SurfaceCounts()
    var mobile = false
    var visible = true
    var occluded = false
    var backgroundLocked = false
    var nativeAnchor: (wall: Double, clock: Double)?
    var hostBusy = false
    var closed = false
    var redraw = true
    var lastWall: Double?
    private(set) var offscreen = false
    private(set) var fallback: Double?
    var onEvent: ((ScriptStep) throws -> Bool)?
    var fireMenu: ((String) throws -> Void)?
    var onResize: ((Vec2) -> Void)?
    private(set) var resizeFrom: Vec2?

    private func applyResize(_ size: Vec2) {
        onResize?(size)
        // The OS can defer acknowledging a native resize. The next script
        // step must observe this size immediately, including on hidden windows.
        if target.inspectSize != size { target.inspectResize(size) }
    }

    func resizeExplicitly(_ size: Vec2) {
        resizeFrom = nil
        pointer.resizeFrom = size
        applyResize(size)
    }

    func resizeStep(dw: Float, dh: Float) {
        let start = dw == 0 && dh == 0 ? target.inspectSize : resizeFrom ?? target.inspectSize
        resizeFrom = start
        func axis(_ base: Float, _ delta: Float) -> Float {
            min(16_384, max(1, delta.isNaN ? base : base + delta))
        }
        applyResize(Vec2(axis(start.x, dw), axis(start.y, dh)))
    }
    var onRedraw: (() -> Void)?
    var setScheme: ((ColorScheme) -> Void)?
    var foreground: (() -> Void)?
    var drawSurface: ((Double, Float, Bool) throws -> Frame?)?
    var compositorAnimating: (() -> Bool)?
    private var snapshots: [(SIMD4<Float>?, CaptureRegistry.RawFrameCallback)] = []

    init(key: String, target: any InspectionTarget, inputDenied: Bool, headless: Bool) {
        self.key = key
        self.target = target
        self.headless = headless
        self.inputDenied = inputDenied
        self.initialDark = target.inspectDark
        self.pointer = .init(resizeFrom: target.inspectSize)
    }

    var frame: UInt64 { surface.presents }
    var hasSnapshots: Bool { !snapshots.isEmpty }
    var animating: Bool { target.inspectAnimating || compositorAnimating?() == true }
    var idle: Bool {
        frame > 0 && !closed && !hostBusy && !redraw && !target.inspectDirty &&
            !animating && clock.pending == 0 && (mobile ? !target.inspectPendingPresentation : target.inspectWake == nil)
    }
    var metadata: InspectionObject { ["window": key, "frame": frame] }
    var shown: Bool { visible && !closed }
    var canFallback: Bool { !headless && !closed && !mobile }
    var canPresent: Bool { shown || canFallback }

    /// Native hosts normally own the clock origin and playback rate. After
    /// a virtual pause, resume from the last sampled time, without charging
    /// the paused wall interval. Input and wake callbacks must not consume
    /// the queued advance before the frame can apply it.
    func nativeTime(_ original: Double, at wall: Double, scale: Double, frame: Bool = false) -> Double {
        if clock.mode == .virtual {
            return target.inspectClock + (frame ? clock.take() ?? 0 : 0)
        }
        guard let anchor = nativeAnchor else { return original }
        return max(target.inspectClock, anchor.clock + max(0, wall - anchor.wall) * scale)
    }

    func timeForFrame(at wall: Double) -> Double {
        let dt = clock.take() ?? max(0, wall - (lastWall ?? wall))
        return target.inspectClock + dt
    }

    func drawOffscreen(at now: Double) {
        guard canFallback else { return }
        let time = timeForFrame(at: now)
        if let drawSurface {
            do { _ = try drawSurface(time, Float(max(0, time - target.inspectClock)), false) }
            catch {
                // A failed encode resolves pending captures with its error.
                // A wait for an actual presentation must still time out.
                fallback = nil
                return
            }
        } else {
            target.inspectFallback(at: time)
        }
        presented(at: now)
        surface.unpaced &+= 1
        offscreen = true
    }

    func requestDraw() {
        redraw = true
        onRedraw?()
    }

    func requestCapture(rect: InspectionRect?, _ callback: @escaping CaptureRegistry.RawFrameCallback) {
        let region = rect.map { SIMD4($0.x, $0.y, $0.width, $0.height) }
        if headless {
            snapshots.append((region, callback))
        } else {
            target.inspectQueueFrame(region, callback: callback)
            if canFallback && fallback == nil { fallback = RuneExecutionContext.hostUptime + (occluded ? 0 : Self.fallbackDelay) }
        }
        requestDraw()
    }

    func presented(at wall: Double, capture: (() throws -> Frame)? = nil) {
        offscreen = false
        fallback = nil
        lastWall = wall
        redraw = false
        surface.redraws &+= 1
        surface.presents &+= 1
        guard !snapshots.isEmpty else { return }
        let waiting = snapshots
        snapshots.removeAll(keepingCapacity: true)
        do {
            guard let capture else { throw CaptureError.unsupportedSurface }
            // One readback serves a burst of snapshots and the recording tick.
            let frame = try capture()
            let scale = target.inspectScale
            for (rect, callback) in waiting {
                callback(Self.region(frame: frame, scale: scale, rect: rect))
            }
        } catch {
            let reason = error as? CaptureError ?? .failed(error.localizedDescription)
            for (_, callback) in waiting { callback(.failure(reason)) }
        }
    }

    static func region(frame: Frame, scale: Float, rect: SIMD4<Float>?) -> Result<FramePixels, CaptureError> {
        FrameCapture.renderedRegion(frame, scale: scale, rect: rect, kind: .srgb8, linear: nil)
            .flatMap { $0.bytes() }
    }

    func finish() {
        guard !closed else { return }
        closed = true
        drawSurface = nil
        compositorAnimating = nil
        for (_, callback) in snapshots { callback(.failure(.windowClosed)) }
        snapshots.removeAll()
        target.inspectCancelFrames()
    }
}
#endif
