import Foundation
#if os(Android)
import Android
#endif

// MARK: - Web Start Mode, Surface Config, Backend Policy & Timers (`platform/web_math.rs`)

/// How a web page chooses its initial renderer (`window::WebStart`).
public enum WebStart: String, Sendable, Equatable, Hashable, Codable {
    /// Start on `CpuCanvas` and hand over to WebGPU/WebGL2 once ready (`CpuFirst::Auto` full window).
    case cpuFirst
    /// Keep the CPU canvas alive until a device, including a software renderer, is ready.
    case cpuFirstGpu

    public var isCpuFirst: Bool { self == .cpuFirst || self == .cpuFirstGpu }
    /// Stay permanently on `CpuCanvas` (`CpuFirst::Only`).
    case cpuOnly
    /// Start directly on GPU without CPU fallback (`CpuFirst::Off`, automatic inline canvases, `web_document`, or `GpuLossPolicy::Terminal`).
    case gpuFirst

    /// Resolves `WebStart` from `CpuFirst`, embedding mode, document mode, and `GpuLossPolicy`.
    public static func resolve(
        cpuFirst: CpuFirst,
        embedded: Bool,
        document: Bool,
        gpuLossPolicy: GpuLossPolicy = .recover
    ) -> WebStart {
        if document || gpuLossPolicy == .terminal || (embedded && cpuFirst != .only) {
            return .gpuFirst
        }
        switch cpuFirst {
        case .auto: return .cpuFirst
        case .gpu: return .cpuFirstGpu
        case .only: return .cpuOnly
        case .off: return .gpuFirst
        }
    }
}

extension WebMath {
    /// Limit the temporary software preview before GPU startup. Both the
    /// backing buffer and the independently rounded paint target must fit.
    static func cpuBackingScale(width: Int, height: Int, native: Float, viewport: Vec2, cap: Bool) -> Float {
        guard cap, native.isFinite, native > 0 else { return native }
        let maximum = 2_000_000.0
        let w = Float(max(1, width)), h = Float(max(1, height))
        let ceiling = min(native, 1.25)
        func fits(_ scale: Float) -> Bool {
            func pixels(_ width: Float, _ height: Float) -> Double {
                Double(max(1, width.rounded())) * Double(max(1, height.rounded()))
            }
            let ratio = scale / native
            return pixels(w * ratio, h * ratio) <= maximum &&
                pixels(viewport.x * scale, viewport.y * scale) <= maximum
        }
        if fits(ceiling) { return ceiling }
        let estimate = Float(Double(native) * (maximum / (Double(w) * Double(h))).squareRoot())
        var high = min(ceiling, estimate * 1.01)
        if !high.isFinite || high <= 0 || fits(high) { high = ceiling }
        var low = min(high, estimate * 0.99)
        while low > Float.leastNormalMagnitude && !fits(low) { low *= 0.5 }
        for _ in 0..<28 {
            let mid = low + (high - low) * 0.5
            if mid <= low || mid >= high { break }
            if fits(mid) { low = mid } else { high = mid }
        }
        return max(Float.leastNormalMagnitude, low)
    }
}

/// GPU backend kind for web canvas selection (`web_math::WebBackend`).
public enum WebBackend: String, Sendable, Equatable, Hashable {
    case webGPU
    case webGL2
}

/// Texture format abstraction for pure-Swift surface format selection (`web_math::SurfaceFormats`).
public enum WebTextureFormat: String, Sendable, Equatable, Hashable {
    case rgba8Unorm
    case rgba8UnormSrgb
    case bgra8Unorm
    case bgra8UnormSrgb

    public var isSRGB: Bool {
        switch self {
        case .rgba8UnormSrgb, .bgra8UnormSrgb: return true
        case .rgba8Unorm, .bgra8Unorm: return false
        }
    }

    public func addingSRGBSuffix() -> WebTextureFormat {
        switch self {
        case .rgba8Unorm, .rgba8UnormSrgb: return .rgba8UnormSrgb
        case .bgra8Unorm, .bgra8UnormSrgb: return .bgra8UnormSrgb
        }
    }

    public func removingSRGBSuffix() -> WebTextureFormat {
        switch self {
        case .rgba8Unorm, .rgba8UnormSrgb: return .rgba8Unorm
        case .bgra8Unorm, .bgra8UnormSrgb: return .bgra8Unorm
        }
    }
}

/// Surface configuration format, optional view format, and render target format (`web_math::SurfaceFormats`).
public struct WebSurfaceFormats: Sendable, Equatable, Hashable {
    public var surface: WebTextureFormat
    public var viewFormat: WebTextureFormat?
    public var render: WebTextureFormat

    public init(surface: WebTextureFormat, viewFormat: WebTextureFormat? = nil, render: WebTextureFormat) {
        self.surface = surface
        self.viewFormat = viewFormat
        self.render = render
    }

    /// Whether the renderer must sRGB-encode sampled images in the shader (non-sRGB target).
    public var srgbBlend: Bool { !render.isSRGB }
}

/// Bitmask mirroring `wgpu::TextureUsages` for `web_math::surface_usage`.
public struct WebTextureUsages: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let renderAttachment = WebTextureUsages(rawValue: 1 << 0)
    public static let copySrc = WebTextureUsages(rawValue: 1 << 1)
    public static let copyDst = WebTextureUsages(rawValue: 1 << 2)
    public static let textureBinding = WebTextureUsages(rawValue: 1 << 3)
}

/// How the web host handles a lost GPU device or WebGL2 context (`web_math::LossAction`).
public enum WebLossAction: Sendable, Equatable, Hashable {
    case fallbackToCPU(recoverable: Bool)
    case pauseForRestore
    case fatal
    case terminalLatch
}

/// Web touch long-press confirmation strategy (`web_math::web_touch_hold_policy`).
public enum WebTouchHoldPolicy: String, Sendable, Equatable, Hashable {
    case hostContextMenu
    case confirmingTimer
}

// MARK: - Resize Redraw Microtask State Machine (`web_math::ResizeRedraw`)

public enum WebResizeRedraw: Sendable, Equatable, Hashable {
    case idle
    case queued
}

public enum WebResizeRedrawEvent: Sendable, Equatable, Hashable {
    case resized
    case fired
    case drawing
}

public enum WebResizeRedrawEffect: Sendable, Equatable, Hashable {
    case queueMicrotask
    case draw
}

// MARK: - Surface Health & Backoff State Machine (`web_math::SurfaceHealth`)

public enum WebSurfaceHealth: Sendable, Equatable, Hashable {
    case ready(failures: UInt8)
    case configuring(failures: UInt8, attempt: AttemptToken)
    case configuringPresented(failures: UInt8, attempt: AttemptToken)
    case waitingRetry(failures: UInt8, attempt: AttemptToken)
    case gaveUp

    public static let `default`: WebSurfaceHealth = .ready(failures: 0)
    public static let configureRetryBaseSeconds: Double = 0.050
    public static let configureMaxFailures: UInt8 = 5

    public var canDraw: Bool {
        switch self {
        case .ready, .configuring, .configuringPresented: return true
        case .waitingRetry, .gaveUp: return false
        }
    }

    /// Returns whether a web surface with dimensions `(width, height)` may attempt texture acquisition
    /// (`platform/web/gpu.rs::acquire_texture`, `#2971`). Zero dimensions skip as `.occluded`.
    public func canAcquire(width: UInt32, height: UInt32) -> Bool {
        canDraw && width > 0 && height > 0
    }

    public mutating func drainRetry(
        seq: inout Seq,
        retryDue: inout AttemptToken?,
        suspended: Bool
    ) -> Bool {
        guard !suspended, let attempt = retryDue else { return false }
        retryDue = nil
        return step(seq: &seq, event: .retryDue(attempt)).contains(.configure)
    }

    public mutating func step(
        seq: inout Seq,
        event: WebSurfaceHealthEvent
    ) -> Effects<WebSurfaceHealthEffect> {
        switch (self, event) {
        case (.ready(let failures), .begin(let attempt)),
             (.configuring(let failures, _), .begin(let attempt)),
             (.configuringPresented(let failures, _), .begin(let attempt)),
             (.waitingRetry(let failures, _), .begin(let attempt)):
            self = .configuring(failures: failures, attempt: attempt)
            return .none

        case (.gaveUp, .begin(let attempt)):
            self = .configuring(failures: 0, attempt: attempt)
            return .none

        case (.configuring(let failures, let expected), .outcome(let attempt, error: nil)) where attempt == expected:
            self = .ready(failures: failures)
            return .none

        case (.configuringPresented(_, let expected), .outcome(let attempt, error: nil)) where attempt == expected:
            self = .ready(failures: 0)
            return .none

        case (.configuring(let failures, let expected), .outcome(let attempt, error: .some(let why))) where attempt == expected,
             (.configuringPresented(let failures, let expected), .outcome(let attempt, error: .some(let why))) where attempt == expected:
            let next = failures &+ 1
            if next >= Self.configureMaxFailures || next < failures {
                self = .gaveUp
                return .one(.reportGaveUp(why))
            }
            let retry = seq.nextAttempt()
            let delay = Self.configureRetryBaseSeconds * Double(1 << Int(next - 1))
            self = .waitingRetry(failures: next, attempt: retry)
            let schedule = WebSurfaceHealthEffect.scheduleRetry(attempt: retry, delaySeconds: delay)
            if next == 1 {
                return .two(.reportFirst(why), schedule)
            }
            return .one(schedule)

        case (.waitingRetry(let failures, let expected), .retryDue(let attempt)) where attempt == expected:
            self = .ready(failures: failures)
            return .one(.configure)

        case (.ready, .presented):
            self = .ready(failures: 0)
            return .none

        case (.configuring(let failures, let attempt), .presented):
            self = .configuringPresented(failures: failures, attempt: attempt)
            return .none

        case (.gaveUp, .resized), (.waitingRetry, .resized):
            self = .ready(failures: 0)
            return .none

        default:
            return .none
        }
    }
}

public enum WebSurfaceHealthEvent: Sendable, Equatable, Hashable {
    case begin(AttemptToken)
    case outcome(attempt: AttemptToken, error: String?)
    case retryDue(AttemptToken)
    case presented
    case resized
}

public enum WebSurfaceHealthEffect: Sendable, Equatable, Hashable {
    case configure
    case scheduleRetry(attempt: AttemptToken, delaySeconds: Double)
    case reportFirst(String)
    case reportGaveUp(String)
}

/// Synchronous GPUCanvasContext.configure results and host retry notifications.
enum WebSurfaceSignal: Int32 {
    case rejected = 0, retryDue, presented, resized
}

extension WebAppHost {
    /// The browser owns the timer. The canvas health machine owns the
    /// budget and returns the next delay in milliseconds, or zero to stop.
    func webSurfaceStatus(_ signal: WebSurfaceSignal, reason: String = "") -> Int32 {
        switch signal {
        case .rejected:
            guard surfaceHealth.canDraw else { return 0 }
            let attempt = machineSeq.nextAttempt()
            _ = surfaceHealth.step(seq: &machineSeq, event: .begin(attempt))
            let effects = surfaceHealth.step(seq: &machineSeq, event: .outcome(attempt: attempt, error: reason))
            for effect in effects {
                switch effect {
                case .reportFirst(let message):
                    Diagnostic.emit(.surface, .error, .surfaceConfigureFailed,
                                    message: "Web canvas refused configuration: \(message)")
                case .reportGaveUp(let message):
                    Diagnostic.emit(.surface, .error, .surfaceConfigureFailed,
                                    message: "Web canvas is waiting for a resize: \(message)")
                case .scheduleRetry(_, let delay):
                    return Int32((delay * 1000).rounded())
                case .configure: break
                }
            }
        case .retryDue:
            if case .waitingRetry(_, let attempt) = surfaceHealth {
                _ = surfaceHealth.step(seq: &machineSeq, event: .retryDue(attempt))
            }
        case .presented:
            _ = surfaceHealth.step(seq: &machineSeq, event: .presented)
            Diagnostic.resetCodeForWindow(.surfaceConfigureFailed, window: nil)
        case .resized:
            _ = surfaceHealth.step(seq: &machineSeq, event: .resized)
        }
        return 0
    }
}

// MARK: - CPU-First GPU Startup Scheduler (`web_math::GpuStartup`)

public enum WebGpuStartPhase: Sendable, Equatable, Hashable {
    case probeWebGPU
    case waitQuietForWebGPU
    case waitQuietForWebGL2
    case startWebGL2Now
    case noBackend
}

public enum WebGpuStartup: Sendable, Equatable, Hashable {
    case idle
    case scheduled(
        attempt: AttemptToken,
        firstAt: Double,
        drawnAt: Double,
        phase: WebGpuStartPhase,
        webglEnabled: Bool,
        urgent: Bool
    )
    case probingWebGPU(
        firstAt: Double,
        drawnAt: Double,
        webglEnabled: Bool,
        urgent: Bool
    )
    case done

    public static let quietSeconds: Double = 0.250
    public static let quietLimitSeconds: Double = 3.0

    private static func quietRemaining(firstAt: Double, drawnAt: Double, now: Double) -> Double? {
        let sinceFirst = max(0, now - firstAt)
        if sinceFirst >= quietLimitSeconds { return nil }
        let sinceDraw = max(0, now - drawnAt)
        if sinceDraw >= quietSeconds { return nil }
        return min(quietSeconds - sinceDraw, quietLimitSeconds - sinceFirst)
    }

    public mutating func step(
        seq: inout Seq,
        event: WebGpuStartupEvent
    ) -> Effects<WebGpuStartupEffect> {
        switch (self, event) {
        case (.idle, .firstPresented(let at, let hasNavigatorGPU, let compilesAsync, let webglEnabled)):
            let phase: WebGpuStartPhase
            let delay: Double
            if hasNavigatorGPU && compilesAsync {
                phase = .probeWebGPU; delay = 0
            } else if hasNavigatorGPU {
                phase = .waitQuietForWebGPU; delay = Self.quietSeconds
            } else if webglEnabled {
                phase = .waitQuietForWebGL2; delay = Self.quietSeconds
            } else {
                phase = .noBackend; delay = 0
            }
            let attempt = seq.nextAttempt()
            self = .scheduled(attempt: attempt, firstAt: at, drawnAt: at, phase: phase, webglEnabled: webglEnabled, urgent: false)
            return .one(.scheduleCheck(attempt: attempt, delaySeconds: delay))

        case (.idle, .needsGPU(let at, let hasNavigatorGPU, let webglEnabled)):
            let phase: WebGpuStartPhase
            if hasNavigatorGPU { phase = .probeWebGPU }
            else if webglEnabled { phase = .startWebGL2Now }
            else { phase = .noBackend }
            let attempt = seq.nextAttempt()
            self = .scheduled(attempt: attempt, firstAt: at, drawnAt: at, phase: phase, webglEnabled: webglEnabled, urgent: true)
            return .one(.scheduleCheck(attempt: attempt, delaySeconds: 0))

        case (.scheduled(_, let firstAt, let drawnAt, let phase, let webglEnabled, false), .needsGPU):
            let nextPhase: WebGpuStartPhase = switch phase {
            case .waitQuietForWebGPU: .probeWebGPU
            case .waitQuietForWebGL2: .startWebGL2Now
            default: phase
            }
            let attempt = seq.nextAttempt()
            self = .scheduled(attempt: attempt, firstAt: firstAt, drawnAt: drawnAt, phase: nextPhase, webglEnabled: webglEnabled, urgent: true)
            return .one(.scheduleCheck(attempt: attempt, delaySeconds: 0))

        case (.probingWebGPU(let firstAt, let drawnAt, let webglEnabled, false), .needsGPU):
            self = .probingWebGPU(firstAt: firstAt, drawnAt: drawnAt, webglEnabled: webglEnabled, urgent: true)
            return .none

        case (.scheduled(let attempt, let firstAt, let drawnAt, let phase, let webglEnabled, let urgent), .frameDrawn(let at)):
            self = .scheduled(attempt: attempt, firstAt: firstAt, drawnAt: max(drawnAt, at), phase: phase, webglEnabled: webglEnabled, urgent: urgent)
            return .none

        case (.probingWebGPU(let firstAt, let drawnAt, let webglEnabled, let urgent), .frameDrawn(let at)):
            self = .probingWebGPU(firstAt: firstAt, drawnAt: max(drawnAt, at), webglEnabled: webglEnabled, urgent: urgent)
            return .none

        case (.scheduled(let expected, let firstAt, let drawnAt, let phase, let webglEnabled, let urgent), .checkDue(let attempt, let now)) where attempt == expected:
            switch phase {
            case .probeWebGPU:
                self = .probingWebGPU(firstAt: firstAt, drawnAt: drawnAt, webglEnabled: webglEnabled, urgent: urgent)
                return .one(.askWebGPU)
            case .waitQuietForWebGPU:
                if let delay = Self.quietRemaining(firstAt: firstAt, drawnAt: drawnAt, now: now) {
                    let next = seq.nextAttempt()
                    self = .scheduled(attempt: next, firstAt: firstAt, drawnAt: drawnAt, phase: phase, webglEnabled: webglEnabled, urgent: urgent)
                    return .one(.scheduleCheck(attempt: next, delaySeconds: delay))
                } else {
                    self = .probingWebGPU(firstAt: firstAt, drawnAt: drawnAt, webglEnabled: webglEnabled, urgent: urgent)
                    return .one(.askWebGPU)
                }
            case .waitQuietForWebGL2:
                if let delay = Self.quietRemaining(firstAt: firstAt, drawnAt: drawnAt, now: now) {
                    let next = seq.nextAttempt()
                    self = .scheduled(attempt: next, firstAt: firstAt, drawnAt: drawnAt, phase: phase, webglEnabled: webglEnabled, urgent: urgent)
                    return .one(.scheduleCheck(attempt: next, delaySeconds: delay))
                } else {
                    self = .done
                    return .one(.askWebGL2)
                }
            case .startWebGL2Now:
                self = .done
                return .one(.askWebGL2)
            case .noBackend:
                self = .done
                return .one(.failNoBackend)
            }

        case (.probingWebGPU, .webGPUSucceeded):
            self = .done
            return .none

        case (.probingWebGPU(let firstAt, let drawnAt, let webglEnabled, let urgent), .webGPUFailed(let now)):
            guard webglEnabled else {
                self = .done
                return .one(.failNoBackend)
            }
            let phase: WebGpuStartPhase
            let delay: Double
            if urgent {
                phase = .startWebGL2Now
                delay = 0
            } else {
                phase = .waitQuietForWebGL2
                delay = Self.quietRemaining(firstAt: firstAt, drawnAt: drawnAt, now: now) ?? 0
            }
            let attempt = seq.nextAttempt()
            self = .scheduled(attempt: attempt, firstAt: firstAt, drawnAt: drawnAt, phase: phase, webglEnabled: true, urgent: urgent)
            return .one(.scheduleCheck(attempt: attempt, delaySeconds: delay))

        default:
            return .none
        }
    }
}

public enum WebGpuStartupEvent: Sendable, Equatable, Hashable {
    case firstPresented(at: Double, hasNavigatorGPU: Bool, compilesAsync: Bool, webglEnabled: Bool)
    case needsGPU(at: Double, hasNavigatorGPU: Bool, webglEnabled: Bool)
    case frameDrawn(at: Double)
    case checkDue(attempt: AttemptToken, now: Double)
    case webGPUSucceeded
    case webGPUFailed(now: Double)
}

public enum WebGpuStartupEffect: Sendable, Equatable, Hashable {
    case scheduleCheck(attempt: AttemptToken, delaySeconds: Double)
    case askWebGPU
    case askWebGL2
    case failNoBackend
}

/// Per-canvas bridge for CPU-first startup. The timer in the browser owns
/// cancellation. The original AttemptToken remains private to the Swift reducer.
extension WebGpuStartup {
    /// The browser passes its monotonic clock in milliseconds. A nonnegative
    /// result schedules the next macrotask, including a zero-delay yield.
    mutating func browserStep(_ event: Int32, capabilities: Int32, at nowMs: Double, seq: inout Seq) -> Double {
        let now = nowMs / 1_000
        let gpu = capabilities & 1 != 0
        let compilesAsync = capabilities & 2 != 0
        let gl = capabilities & 4 != 0
        let input: WebGpuStartupEvent
        switch event {
        case 0: input = .firstPresented(at: now, hasNavigatorGPU: gpu, compilesAsync: compilesAsync, webglEnabled: gl)
        case 1: input = .needsGPU(at: now, hasNavigatorGPU: gpu, webglEnabled: gl)
        case 2: input = .frameDrawn(at: now)
        case 3:
            guard case .scheduled(let token, _, _, _, _, _) = self else { return -1 }
            input = .checkDue(attempt: token, now: now)
        case 4: input = .webGPUSucceeded
        case 5: input = .webGPUFailed(now: now)
        default: return -1
        }
        switch step(seq: &seq, event: input).array.first {
        case .scheduleCheck(_, let delay): return delay * 1_000
        case .askWebGPU: return -2
        case .askWebGL2: return -3
        case .failNoBackend: return -4
        case nil: return -1
        }
    }
}

// MARK: - CPU Canvas Policy (`platform/web_math/cpu_canvas.rs`)

public extension NeedsGpu {
    /// Whether `CpuPainter` can re-render the scene in degraded mode without the GPU-only modifier (`NeedsGpu::is_degradable`).
    var isDegradable: Bool {
        switch self {
        case .linearBlend, .nativeSurfaces, .compositor, .effect, .rotatedLayer,
             .filteredLayer, .layerBlurUnsupported, .backdropInLayer,
             .elementShader, .layerMask, .layerMotionBlur, .scrollFadeBlur, .layerDropShadow:
            return true
        case .target, .slugText, .atlasResets, .outlineGlyph, .unbalancedLayer, .unknownKind:
            return false
        }
    }
}

/// Clamped dirty rectangle and row-aligned byte slice inside a `canvasW x canvasH` BGRA buffer (`cpu_canvas::DirtyRectUpload`).
public struct WebDirtyRectUpload: Sendable, Equatable, Hashable {
    public var x0: UInt32
    public var y0: UInt32
    public var rw: UInt32
    public var rh: UInt32
    public var byteStart: Int
    public var byteEnd: Int

    public init(x0: UInt32, y0: UInt32, rw: UInt32, rh: UInt32, byteStart: Int, byteEnd: Int) {
        self.x0 = x0
        self.y0 = y0
        self.rw = rw
        self.rh = rh
        self.byteStart = byteStart
        self.byteEnd = byteEnd
    }
}

/// How `WebCPUCanvas` responds when an exact `CpuPainter.paint` throws `NeedsGpu` (`cpu_canvas::WebCpuNeedsGpuAction`).
public enum WebCpuNeedsGpuAction: Sendable, Equatable {
    case paintDegraded(NeedsGpu)
    case holdPreviousFrame(NeedsGpu)
}

/// Once-per-reason bitmask preventing repeated console spam for `NeedsGpu` (`cpu_canvas::NeedsGpuLogMask`).
public struct WebNeedsGpuLogMask: Sendable, Equatable, Hashable {
    private var bits: UInt32 = 0

    public init() {}

    private static func bit(for reason: NeedsGpu) -> UInt32 {
        switch reason {
        case .linearBlend: return 1 << 0
        case .nativeSurfaces: return 1 << 1
        case .slugText: return 1 << 2
        case .filteredLayer, .layerBlurUnsupported: return 1 << 3
        case .rotatedLayer: return 1 << 4
        case .backdropInLayer: return 1 << 5
        case .effect: return 1 << 6
        case .outlineGlyph: return 1 << 7
        case .unknownKind: return 1 << 8
        case .target: return 1 << 9
        case .elementShader: return 1 << 10
        case .layerMask: return 1 << 11
        case .layerMotionBlur: return 1 << 12
        case .scrollFadeBlur: return 1 << 13
        case .layerDropShadow: return 1 << 14
        case .compositor: return 1 << 15
        case .atlasResets: return 1 << 16
        case .unbalancedLayer: return 1 << 17
        }
    }

    /// Returns `true` the first time `reason` is noted, and `false` thereafter.
    @discardableResult
    public mutating func note(_ reason: NeedsGpu) -> Bool {
        let mask = Self.bit(for: reason)
        if (bits & mask) != 0 { return false }
        bits |= mask
        return true
    }
}

// MARK: - Explicit CPU Reason & Draw Mode Machine (`platform/web_math/draw_mode.rs`)

public enum WebCpuReason: String, Sendable, Equatable, Hashable {
    case pendingGpu
    case cpuOnly
    case initFailed
    case shaderFailed
    case handoverTimedOut
    case webGlLost
    case webGpuRecovering
    case webGpuExhausted

    public static func forStart(_ start: WebStart) -> WebCpuReason {
        switch start {
        case .cpuOnly: return .cpuOnly
        case .cpuFirst, .cpuFirstGpu, .gpuFirst: return .pendingGpu
        }
    }

    public static func onPendingGpuFailed(restoring: Bool) -> WebCpuReason {
        restoring ? .webGlLost : .initFailed
    }

    public var awaitsInitialGpu: Bool { self == .pendingGpu }
    public var allowsWebGlRestore: Bool { !awaitsInitialGpu }
}

public enum WebDrawMode: Sendable, Equatable, Hashable {
    case cpu(WebCpuReason)
    case handingOver
    case gpu
    case contextLost
    case terminalFailed
    case moving

    public static func startCpu(_ start: WebStart) -> WebDrawMode {
        .cpu(.forStart(start))
    }

    public var kind: WebMath.WebDrawKind {
        switch self {
        case .cpu: return .cpu
        case .handingOver: return .handingOver(waitingForGpu: false)
        case .gpu: return .gpu
        case .contextLost, .terminalFailed: return .contextLost
        case .moving: return .moving
        }
    }

    public var canRestoreWebGL: Bool {
        switch self {
        case .cpu(let reason): return reason.allowsWebGlRestore
        case .contextLost: return true
        case .handingOver, .gpu, .terminalFailed, .moving: return false
        }
    }

    public var canRecoverWebGPU: Bool {
        switch self {
        case .cpu, .contextLost: return true
        case .handingOver, .gpu, .terminalFailed, .moving: return false
        }
    }

    public func canTakePendingGpu(
        presented: Bool,
        cpuBlockedOnGpu: Bool,
        start: WebStart,
        webglRestoring: Bool
    ) -> Bool {
        let initialTakeover: Bool
        if start.isCpuFirst, case .cpu(let reason) = self, reason.awaitsInitialGpu {
            initialTakeover = true
        } else {
            initialTakeover = false
        }
        let webglRestore: Bool
        if webglRestoring {
            switch self {
            case .cpu, .contextLost: webglRestore = true
            default: webglRestore = false
            }
        } else {
            webglRestore = false
        }
        return (presented || cpuBlockedOnGpu) && (initialTakeover || webglRestore)
    }

    public mutating func step(_ event: WebDrawEvent) -> Effects<WebDrawEffect> {
        switch (self, event) {
        case (.gpu, .webGlLostPause), (.gpu, .webGpuLostPause):
            self = .contextLost
            return .one(.pauseForRestore)

        case (.gpu, .webGlLostFallback(hasCpuCanvas: true)):
            self = .cpu(.webGlLost)
            return .one(.enterCpu(reason: .webGlLost, clearLastPresented: true))

        case (.handingOver, .webGlLostFallback):
            self = .cpu(.webGlLost)
            return .one(.enterCpu(reason: .webGlLost, clearLastPresented: false))

        case (.gpu, .shaderFailedFallback(hasCpuCanvas: true)),
             (.handingOver, .shaderFailedFallback):
            self = .cpu(.shaderFailed)
            return .one(.enterCpu(reason: .shaderFailed, clearLastPresented: true))

        case (.gpu, .webGpuLostFallback(hasCpuCanvas: true)):
            self = .cpu(.webGpuRecovering)
            return .one(.enterCpu(reason: .webGpuRecovering, clearLastPresented: true))

        case (.handingOver, .webGpuLostFallback):
            self = .cpu(.webGpuRecovering)
            return .one(.enterCpu(reason: .webGpuRecovering, clearLastPresented: false))

        case (.gpu, .webGpuExhaustedFallback(hasCpuCanvas: true)),
             (.handingOver, .webGpuExhaustedFallback):
            self = .cpu(.webGpuExhausted)
            return .one(.enterCpu(reason: .webGpuExhausted, clearLastPresented: true))

        case (.cpu, .webGpuExhaustedFallback):
            self = .cpu(.webGpuExhausted)
            return .one(.setCpuReason(.webGpuExhausted))

        case (.gpu, .webGlLostFallback(hasCpuCanvas: false)),
             (.gpu, .shaderFailedFallback(hasCpuCanvas: false)),
             (.gpu, .webGpuLostFallback(hasCpuCanvas: false)),
             (.gpu, .webGpuExhaustedFallback(hasCpuCanvas: false)):
            return .one(.fatalNoCpuCanvas)

        case (.handingOver, .handoverTimedOut):
            self = .cpu(.handoverTimedOut)
            return .one(.enterCpu(reason: .handoverTimedOut, clearLastPresented: false))

        case (.gpu, .terminalLatch), (.handingOver, .terminalLatch):
            self = .terminalFailed
            return .one(.releaseGpu)

        case (_, .terminalLatch):
            self = .terminalFailed
            return .none

        case (.cpu, .pendingGpuFailed(let restoring)):
            let reason = WebCpuReason.onPendingGpuFailed(restoring: restoring)
            let stage: GpuFallbackStage = restoring ? .deviceLost : .`init`
            self = .cpu(reason)
            return .two(.setCpuReason(reason), .notifyFallback(stage))

        case (_, .pendingGpuFailed(let restoring)):
            let stage: GpuFallbackStage = restoring ? .deviceLost : .`init`
            return .one(.notifyFallback(stage))

        case (.contextLost, .pendingGpuReady), (.contextLost, .webGpuRecovered):
            self = .gpu
            return .one(.installGpu)

        case (.cpu, .pendingGpuReady(let restoring)):
            self = .handingOver
            return .one(.startHandover(restored: restoring))

        case (.cpu, .webGpuRecovered):
            self = .handingOver
            return .one(.startHandover(restored: true))

        case (.handingOver, .handoverCompleted):
            self = .gpu
            return .one(.completeHandover)

        case (.gpu, .webGpuExhaustedFatal), (.handingOver, .webGpuExhaustedFatal):
            self = .contextLost
            return .one(.releaseGpu)

        default:
            return .none
        }
    }
}

public enum WebDrawEvent: Sendable, Equatable, Hashable {
    case webGlLostPause
    case webGlLostFallback(hasCpuCanvas: Bool)
    case shaderFailedFallback(hasCpuCanvas: Bool)
    case terminalLatch
    case pendingGpuFailed(restoring: Bool)
    case pendingGpuReady(restoring: Bool)
    case handoverCompleted
    case handoverTimedOut
    case webGpuLostPause
    case webGpuLostFallback(hasCpuCanvas: Bool)
    case webGpuRecovered
    case webGpuExhaustedFatal
    case webGpuExhaustedFallback(hasCpuCanvas: Bool)
}

public enum WebDrawEffect: Sendable, Equatable, Hashable {
    case pauseForRestore
    case releaseGpu
    case enterCpu(reason: WebCpuReason, clearLastPresented: Bool)
    case setCpuReason(WebCpuReason)
    case fatalNoCpuCanvas
    case installGpu
    case startHandover(restored: Bool)
    case completeHandover
    case notifyFallback(GpuFallbackStage)
}

// MARK: - WebGPU Software Rejection, Bounded Recovery & Terminal Latch (`platform/web_math/gpu_recovery.rs`)

public struct WebGpuAdapterInfo: Sendable, Equatable, Hashable {
    public var name: String
    public var driver: String
    public var driverInfo: String
    public var isFallbackCpu: Bool

    public init(name: String = "", driver: String = "", driverInfo: String = "", isFallbackCpu: Bool = false) {
        self.name = name
        self.driver = driver
        self.driverInfo = driverInfo
        self.isFallbackCpu = isFallbackCpu
    }
}

/// 3-loss / 5-minute forgiveness window matching `rune_gpu::fallback::LossState`.
public struct WebGpuLossWindow: Sendable, Equatable, Hashable {
    public static let maxLosses = GpuFallbackChain.lossLimit
    public static let forgivenessSeconds = GpuFallbackChain.forgiveLossSeconds

    public var losses: UInt8
    public var lastLossAt: Double?

    public init(losses: UInt8 = 0, lastLossAt: Double? = nil) {
        self.losses = losses
        self.lastLossAt = lastLossAt
    }

    public func effectiveLosses(at now: Double) -> UInt8 {
        guard let last = lastLossAt else { return 0 }
        return GpuLossState.counting(mode: .hardware, losses: losses, lastLoss: last).effectiveLosses(at: now)
    }

    /// The third loss exhausts the budget. Each quiet five-minute interval forgives one loss.
    public mutating func recordLoss(at now: Double) -> UInt8? {
        let base = effectiveLosses(at: now)
        let next = base == .max ? base : base + 1
        losses = next
        lastLossAt = now
        return next < Self.maxLosses ? next : nil
    }
}

public enum WebGpuRecovery: Sendable, Equatable, Hashable {
    case idle(losses: WebGpuLossWindow)
    case waitingBackoff(losses: WebGpuLossWindow, attempt: AttemptToken, due: Double)
    case acquiring(losses: WebGpuLossWindow, attempt: AttemptToken)
    case exhausted

    public static let backoffBaseSeconds: Double = 0.100
    public static let `default`: WebGpuRecovery = .idle(losses: WebGpuLossWindow())

    public func isAcquiring(_ attempt: AttemptToken) -> Bool {
        if case .acquiring(_, let expected) = self { return expected == attempt }
        return false
    }

    public var isExhausted: Bool {
        if case .exhausted = self { return true }
        return false
    }

    public mutating func step(
        seq: inout Seq,
        event: WebGpuRecoveryEvent
    ) -> Effects<WebGpuRecoveryEffect> {
        switch (self, event) {
        case (_, .cancel):
            self = .exhausted
            return .none

        case (.idle(var losses), .deviceLost(let now, let reason)):
            return recordLossAndSchedule(seq: &seq, losses: &losses, now: now, reason: reason)

        case (.waitingBackoff(let losses, let expected, _), .retryDue(let attempt)) where attempt == expected:
            let probe = seq.nextAttempt()
            self = .acquiring(losses: losses, attempt: probe)
            return .one(.acquire(attempt: probe))

        case (.acquiring(let losses, let expected), .acquireSucceeded(let attempt)) where attempt == expected:
            self = .idle(losses: losses)
            return .none

        case (.acquiring(var losses, let expected), .acquireFailed(let attempt, let now, let reason)) where attempt == expected:
            return recordLossAndSchedule(seq: &seq, losses: &losses, now: now, reason: reason)

        default:
            return .none
        }
    }

    private mutating func recordLossAndSchedule(
        seq: inout Seq,
        losses: inout WebGpuLossWindow,
        now: Double,
        reason: String
    ) -> Effects<WebGpuRecoveryEffect> {
        guard let count = losses.recordLoss(at: now) else {
            self = .exhausted
            return .one(.giveUp(reason: reason))
        }
        let delay = Self.backoffBaseSeconds * Double(max(1, count))
        let attempt = seq.nextAttempt()
        self = .waitingBackoff(losses: losses, attempt: attempt, due: now + delay)
        return .one(.scheduleRetry(attempt: attempt, delaySeconds: delay))
    }
}

public enum WebGpuRecoveryEvent: Sendable, Equatable, Hashable {
    case deviceLost(now: Double, reason: String)
    case retryDue(attempt: AttemptToken)
    case acquireSucceeded(attempt: AttemptToken)
    case acquireFailed(attempt: AttemptToken, now: Double, reason: String)
    case cancel
}

public enum WebGpuRecoveryEffect: Sendable, Equatable, Hashable {
    case scheduleRetry(attempt: AttemptToken, delaySeconds: Double)
    case acquire(attempt: AttemptToken)
    case giveUp(reason: String)
}

/// Terminal GPU failure latch (`web_math::gpu_recovery::WebTerminal`).
public enum WebTerminal: Sendable, Equatable, Hashable {
    case live
    case pollOwed
    case latched

    public var failed: Bool { self != .live }

    public mutating func step(_ event: WebTerminalEvent) -> Effects<WebTerminalEffect> {
        switch (self, event) {
        case (.live, .enter):
            self = .pollOwed
            return .one(.latch)
        case (.pollOwed, .appWake):
            self = .latched
            return .one(.pollHidden)
        default:
            return .none
        }
    }
}

public enum WebTerminalEvent: Sendable, Equatable, Hashable {
    case enter
    case appWake
}

public enum WebTerminalEffect: Sendable, Equatable, Hashable {
    case latch
    case pollHidden
}

// MARK: - CPU-to-GPU Handover & WebGL2 rAF Sync Poll (`platform/web_math/handover_machine.rs`)

public enum WebHandoverState: Sendable, Equatable, Hashable {
    case building(built: Bool)
    case waitingChecks
    case waitingDone(attempt: AttemptToken, deadline: Double)
    case readyToFlip
    case done
    case failed

    public static let finishLimitSeconds: Double = 5.0
    public static let timeoutPadSeconds: Double = 0.050
    public static let `default`: WebHandoverState = .building(built: false)

    public var waitingForGpu: Bool {
        if case .waitingDone = self { return true }
        return false
    }

    public mutating func step(
        seq: inout Seq,
        event: WebHandoverEvent
    ) -> Effects<WebHandoverEffect> {
        switch (self, event) {
        case (.building(built: false), .built(checkingGpu: true)):
            self = .waitingChecks
            return .none

        case (.building(built: false), .built(checkingGpu: false)):
            self = .building(built: true)
            return .one(.requestRedraw)

        case (.waitingChecks, .checksSettled(stillChecking: false)):
            self = .building(built: true)
            return .one(.requestRedraw)

        case (.building(built: true), .prepareFrame(checkingGpu: true)),
             (.readyToFlip, .prepareFrame(checkingGpu: true)):
            self = .waitingChecks
            return .none

        case (.building(built: true), .prepareFrame(checkingGpu: false)),
             (.readyToFlip, .prepareFrame(checkingGpu: false)):
            return .one(.precheckFeatures)

        case (.waitingChecks, .prepareFrame(checkingGpu: false)):
            self = .building(built: true)
            return .one(.precheckFeatures)

        case (.building(built: true), .prechecked(checkingGpu: true)),
             (.readyToFlip, .prechecked(checkingGpu: true)):
            self = .waitingChecks
            return .none

        case (.building(built: true), .prechecked(checkingGpu: false)):
            return .one(.drawGpuFrame)

        case (.readyToFlip, .prechecked(checkingGpu: false)):
            return .one(.drawFlipFrame)

        case (.building(built: true), .gpuSubmitted(checkingGpu: true, _)),
             (.readyToFlip, .gpuSubmitted(checkingGpu: true, _)):
            self = .waitingChecks
            return .none

        case (.building(built: true), .gpuSubmitted(checkingGpu: false, let now)):
            let attempt = seq.nextAttempt()
            self = .waitingDone(attempt: attempt, deadline: now + Self.finishLimitSeconds)
            return .one(.armFinishWait(attempt: attempt, delaySeconds: Self.finishLimitSeconds + Self.timeoutPadSeconds))

        case (.readyToFlip, .gpuSubmitted(checkingGpu: false, _)):
            self = .done
            return .one(.complete)

        case (.waitingDone(let expected, _), .gpuDone(let attempt)) where attempt == expected:
            self = .readyToFlip
            return .one(.requestRedraw)

        case (.waitingDone(_, let deadline), .tick(let now)) where now >= deadline:
            self = .failed
            return .one(.failTimeout)

        default:
            return .none
        }
    }
}

public enum WebHandoverEvent: Sendable, Equatable, Hashable {
    case built(checkingGpu: Bool)
    case checksSettled(stillChecking: Bool)
    case prepareFrame(checkingGpu: Bool)
    case prechecked(checkingGpu: Bool)
    case gpuSubmitted(checkingGpu: Bool, now: Double)
    case gpuDone(attempt: AttemptToken)
    case tick(now: Double)
}

public enum WebHandoverEffect: Sendable, Equatable, Hashable {
    case precheckFeatures
    case drawGpuFrame
    case drawFlipFrame
    case armFinishWait(attempt: AttemptToken, delaySeconds: Double)
    case requestRedraw
    case complete
    case failTimeout
}

/// rAF-driven WebGL2 `Device::poll` state machine (`handover_machine::GlSyncPoll`).
public enum WebGlSyncPoll: Sendable, Equatable, Hashable {
    case idle
    case waitingFrame(attempt: AttemptToken, deadline: Double)
    case polling(attempt: AttemptToken, deadline: Double)
    case done

    public mutating func step(
        seq: inout Seq,
        event: WebGlSyncPollEvent
    ) -> Effects<WebGlSyncPollEffect> {
        switch (self, event) {
        case (.idle, .start(let deadline)):
            let attempt = seq.nextAttempt()
            self = .waitingFrame(attempt: attempt, deadline: deadline)
            return .one(.requestAnimationFrame(attempt: attempt))

        case (.waitingFrame(let expected, let deadline), .animationFrame(let attempt, let now)) where attempt == expected:
            if now >= deadline {
                self = .done
                return .none
            }
            self = .polling(attempt: attempt, deadline: deadline)
            return .one(.pollDevice(attempt: attempt))

        case (.polling(let expected, let deadline), .polled(let attempt, let completed, let deviceError, let now)) where attempt == expected:
            if completed || deviceError || now >= deadline {
                self = .done
                return .none
            }
            let next = seq.nextAttempt()
            self = .waitingFrame(attempt: next, deadline: deadline)
            return .one(.requestAnimationFrame(attempt: next))

        case (.waitingFrame, .cancel), (.polling, .cancel):
            self = .done
            return .none

        default:
            return .none
        }
    }
}

public enum WebGlSyncPollEvent: Sendable, Equatable, Hashable {
    case start(deadline: Double)
    case animationFrame(attempt: AttemptToken, now: Double)
    case polled(attempt: AttemptToken, completed: Bool, deviceError: Bool, now: Double)
    case cancel
}

public enum WebGlSyncPollEffect: Sendable, Equatable, Hashable {
    case requestAnimationFrame(attempt: AttemptToken)
    case pollDevice(attempt: AttemptToken)
}

// MARK: - Platform Events & Startup Snapshot Coalescing (`platform/web_math/platform_events.rs`)

public enum WebPrimaryPointer: String, Sendable, Equatable, Hashable {
    case hover
    case noHover
    case touch
}

public struct WebFocusChange: Sendable, Equatable, Hashable {
    public var focused: Bool
    public var changed: Bool

    public init(focused: Bool, changed: Bool) {
        self.focused = focused
        self.changed = changed
    }
}

public enum WebVisibilityAction: Sendable, Equatable, Hashable {
    case noOp
    case redraw
    case hide
    case show
}

public enum WebInitAction: Sendable, Equatable, Hashable {
    case noOp
    case commitFrame
    case commitHidden
}

public struct WebInitOutcome: Sendable, Equatable, Hashable {
    public var action: WebInitAction
    public var focus: WebFocusChange
    public var clearPresented: Bool

    public init(action: WebInitAction, focus: WebFocusChange, clearPresented: Bool) {
        self.action = action
        self.focus = focus
        self.clearPresented = clearPresented
    }
}

/// Coalesced browser startup / platform preference snapshot (`platform_events::apply_init`).
public struct WebPlatformSnapshot: Sendable, Equatable {
    public var dark: Bool?
    public var reducedMotion: Bool
    public var reducedTransparency: Bool
    public var increasedContrast: Bool
    public var forcedColors: [[Double]]?
    public var textScale: Double?
    public var languages: [String]?
    public var hourCycle: HourCycle?
    public var hover: Bool?
    public var coarse: Bool?
    public var focused: Bool
    public var visible: Bool
    public var visualViewport: [Float]?
    public var largeViewportHeight: Float

    public init(
        dark: Bool? = nil,
        reducedMotion: Bool = false,
        reducedTransparency: Bool = false,
        increasedContrast: Bool = false,
        forcedColors: [[Double]]? = nil,
        textScale: Double? = nil,
        languages: [String]? = nil,
        hourCycle: HourCycle? = nil,
        hover: Bool? = nil,
        coarse: Bool? = nil,
        focused: Bool = true,
        visible: Bool = true,
        visualViewport: [Float]? = nil,
        largeViewportHeight: Float = 0
    ) {
        self.dark = dark
        self.reducedMotion = reducedMotion
        self.reducedTransparency = reducedTransparency
        self.increasedContrast = increasedContrast
        self.forcedColors = forcedColors
        self.textScale = textScale
        self.languages = languages
        self.hourCycle = hourCycle
        self.hover = hover
        self.coarse = coarse
        self.focused = focused
        self.visible = visible
        self.visualViewport = visualViewport
        self.largeViewportHeight = largeViewportHeight
    }
}

// MARK: - WebMath Static Functions

/// Canvas composite alpha modes mirrored from `wgpu::CompositeAlphaMode` (`web_math.rs`, #3026).
public enum WebCompositeAlphaMode: Equatable, Sendable {
    case auto
    case opaque
    case preMultiplied
    case postMultiplied
    case inherit
}

/// The canvas composite alpha mode and resulting runtime transparency for a web surface
/// (`web_math::SurfaceAlpha`, #3026).
public struct WebSurfaceAlpha: Equatable, Sendable {
    public var mode: WebCompositeAlphaMode
    public var transparent: Bool

    public init(mode: WebCompositeAlphaMode, transparent: Bool) {
        self.mode = mode
        self.transparent = transparent
    }
}

public extension WebMath {
    static let timerFrameSeconds: Double = 1.0 / 60.0

    static let softwareAdapterTokens: [String] = [
        "swiftshader",
        "llvmpipe",
        "lavapipe",
        "mesa offscreen",
        "microsoft basic render driver",
        "software rasterizer",
    ]

    /// Chooses canvas configuration, view, and render target formats (`web_math::select_surface_formats`).
    static func selectSurfaceFormats(
        preferred: WebTextureFormat,
        supported: [WebTextureFormat],
        backend: WebBackend,
        srgbBlend: Bool
    ) -> WebSurfaceFormats {
        let wanted = srgbBlend ? preferred.removingSRGBSuffix() : preferred.addingSRGBSuffix()
        if wanted == preferred {
            return WebSurfaceFormats(surface: preferred, viewFormat: nil, render: preferred)
        }
        if supported.contains(wanted) {
            return WebSurfaceFormats(surface: wanted, viewFormat: nil, render: wanted)
        }
        if backend != .webGL2 {
            return WebSurfaceFormats(surface: preferred, viewFormat: wanted, render: wanted)
        }
        return WebSurfaceFormats(surface: preferred, viewFormat: nil, render: preferred)
    }

    /// Chooses the canvas `WebCompositeAlphaMode` and effective runtime transparency for a web
    /// surface requesting `transparent` (`web_math::select_surface_alpha`, #3026).
    ///
    /// - Opaque apps keep `defaultMode` (`.opaque`) so the browser avoids compositing over the page.
    /// - Browser WebGPU supports premultiplied compositing even when the adapter omits it from its reported modes.
    /// - Transparent WebGL2 canvases keep `defaultMode` while enabling runtime transparency.
    static func selectSurfaceAlpha(
        defaultMode: WebCompositeAlphaMode,
        supported: [WebCompositeAlphaMode],
        backend: WebBackend,
        transparent: Bool
    ) -> WebSurfaceAlpha {
        guard transparent else {
            return WebSurfaceAlpha(mode: defaultMode, transparent: false)
        }
        if backend == .webGPU || supported.contains(.preMultiplied) {
            return WebSurfaceAlpha(mode: .preMultiplied, transparent: true)
        }
        if backend == .webGL2 {
            return WebSurfaceAlpha(mode: defaultMode, transparent: true)
        }
        return WebSurfaceAlpha(mode: defaultMode, transparent: false)
    }

    /// Surface texture usages for a web canvas (`web_math::surface_usage`).
    static func surfaceUsage(capsUsages: WebTextureUsages, backend: WebBackend) -> WebTextureUsages {
        var usage: WebTextureUsages = [.renderAttachment]
        if capsUsages.contains(.copySrc) { usage.insert(.copySrc) }
        if backend == .webGPU {
            usage.formUnion([.copyDst, .copySrc])
        }
        return usage
    }

    static func needsDevicePoll(backend: WebBackend) -> Bool {
        backend != .webGPU
    }

    static func needsReadyYield(backend: WebBackend) -> Bool {
        backend == .webGL2
    }

    static func backendOrder(hasNavigatorGPU: Bool, webglEnabled: Bool) -> [WebBackend] {
        switch (hasNavigatorGPU, webglEnabled) {
        case (true, true): return [.webGPU, .webGL2]
        case (true, false): return [.webGPU]
        case (false, true): return [.webGL2]
        case (false, false): return []
        }
    }

    static func webglPreventDefault(policy: GpuLossPolicy) -> Bool {
        policy != .terminal
    }

    static func lossActionForPolicy(
        policy: GpuLossPolicy,
        isWebGL: Bool,
        gpuFirst: Bool,
        embedded: Bool,
        document: Bool
    ) -> WebLossAction {
        if policy == .terminal { return .terminalLatch }
        return lossAction(isWebGL: isWebGL, gpuFirst: gpuFirst, embedded: embedded, document: document)
    }

    static func lossAction(
        isWebGL: Bool,
        gpuFirst: Bool,
        embedded: Bool,
        document: Bool
    ) -> WebLossAction {
        if isWebGL {
            if !embedded && !document {
                return .fallbackToCPU(recoverable: true)
            }
            return .pauseForRestore
        } else if gpuFirst || embedded || document {
            return .pauseForRestore
        } else {
            return .fallbackToCPU(recoverable: true)
        }
    }

    static func webWakeCovered(hidden: Bool, suspended: Bool) -> Bool {
        hidden || suspended
    }

    static func webHiddenTimerTarget(deadline: Double, polledAt: Double) -> Double {
        max(deadline, polledAt + timerFrameSeconds)
    }

    static func shouldRecordPresented(
        drawn: Bool,
        moving: Bool,
        stale: Bool,
        hasWindowFrame: Bool
    ) -> Bool {
        drawn && !moving && !stale && !hasWindowFrame
    }

    static func webTouchHoldPolicy(liveContextMenu: Bool) -> WebTouchHoldPolicy {
        liveContextMenu ? .hostContextMenu : .confirmingTimer
    }

    static func webTouchEventTime(rtNow: Double, eventTimestampMs: Double, perfNowMs: Double) -> Double {
        guard eventTimestampMs.isFinite, eventTimestampMs > 0, perfNowMs.isFinite, perfNowMs > 0 else {
            return rtNow
        }
        let clamped = min(eventTimestampMs, perfNowMs)
        return rtNow - (perfNowMs - clamped) / 1000.0
    }

    static func stepResizeRedraw(
        _ state: inout WebResizeRedraw,
        event: WebResizeRedrawEvent
    ) -> Effects<WebResizeRedrawEffect> {
        switch (state, event) {
        case (.idle, .resized):
            state = .queued
            return .one(.queueMicrotask)
        case (.queued, .fired):
            state = .idle
            return .one(.draw)
        case (_, .drawing):
            state = .idle
            return .none
        default:
            return .none
        }
    }

    // MARK: cpu_canvas helpers

    static func dirtyRectRowSlice(
        canvasWidth: UInt32,
        canvasHeight: UInt32,
        rect: [UInt32]
    ) -> WebDirtyRectUpload? {
        guard rect.count == 4 else { return nil }
        let x0 = min(rect[0], canvasWidth)
        let y0 = min(rect[1], canvasHeight)
        let x1 = min(rect[2], canvasWidth)
        let y1 = min(rect[3], canvasHeight)
        guard x1 > x0, y1 > y0 else { return nil }
        let rw = x1 - x0
        let rh = y1 - y0
        let (rowBytes, ov0) = Int(canvasWidth).multipliedReportingOverflow(by: 4)
        guard !ov0 else { return nil }
        let (byteStart, ov1) = Int(y0).multipliedReportingOverflow(by: rowBytes)
        let (byteEnd, ov2) = Int(y1).multipliedReportingOverflow(by: rowBytes)
        guard !ov1, !ov2 else { return nil }
        return WebDirtyRectUpload(x0: x0, y0: y0, rw: rw, rh: rh, byteStart: byteStart, byteEnd: byteEnd)
    }

    static func classifyCpuNeedsGpu(_ reason: NeedsGpu) -> WebCpuNeedsGpuAction {
        reason.isDegradable ? .paintDegraded(reason) : .holdPreviousFrame(reason)
    }

    static func shouldCountHandoverDrift(cpuDrawn: Bool, cpuDegraded: Bool) -> Bool {
        cpuDrawn && !cpuDegraded
    }

    static func canTakePendingGpu(
        presented: Bool,
        cpuBlockedOnGpu: Bool,
        start: WebStart,
        mode: WebDrawMode,
        webglRestoring: Bool
    ) -> Bool {
        mode.canTakePendingGpu(
            presented: presented,
            cpuBlockedOnGpu: cpuBlockedOnGpu,
            start: start,
            webglRestoring: webglRestoring
        )
    }

    // MARK: gpu_recovery helpers

    static func rejectSoftwareAdapters(start: WebStart) -> Bool {
        start == .cpuFirst
    }

    static func isSoftwareAdapterName(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let lower = text.lowercased()
        return softwareAdapterTokens.contains { lower.contains($0) }
    }

    static func isSoftwareAdapter(_ info: WebGpuAdapterInfo) -> Bool {
        info.isFallbackCpu
            || isSoftwareAdapterName(info.name)
            || isSoftwareAdapterName(info.driver)
            || isSoftwareAdapterName(info.driverInfo)
    }

    static func checkAdapter(_ info: WebGpuAdapterInfo, rejectSoftware: Bool) -> Result<Void, StringStoreError> {
        if rejectSoftware && isSoftwareAdapter(info) {
            let label = info.name.isEmpty ? "fallback" : info.name
            return .failure(StringStoreError("software/fallback GPU adapter rejected (\(label))"))
        }
        return .success(())
    }

    static func webGpuExhaustedIsFatal(gpuFirst: Bool, embedded: Bool, document: Bool) -> Bool {
        gpuFirst || embedded || document
    }

    // MARK: handover_machine helpers

    static func webWantsFrame(
        animating: Bool,
        pendingInput: Bool,
        livePending: Bool,
        compAnimating: Bool
    ) -> Bool {
        animating || pendingInput || livePending || compAnimating
    }

    static func shouldRedrawAfterGpuCheck(
        checkingGpu: Bool,
        breakerSettled: Bool,
        hasLastPresented: Bool
    ) -> Bool {
        !checkingGpu && (breakerSettled || !hasLastPresented)
    }

    // MARK: platform_events helpers

    static func parsePrimaryPointer(hover: Bool?, coarse: Bool?) -> WebPrimaryPointer {
        switch (hover, coarse) {
        case (false?, true?): return .touch
        case (false?, _): return .noHover
        default: return .hover
        }
    }

    static func parseVisualViewport(_ values: [Float]?) -> (top: Float, bottom: Float, layoutHeight: Float)? {
        guard let values, values.count >= 3 else { return nil }
        let top = values[0], bottom = values[1], layoutH = values[2]
        guard top.isFinite, bottom.isFinite, layoutH.isFinite, layoutH > 0, bottom > top else { return nil }
        return (top, bottom, layoutH)
    }

    /// Parses the 8 browser `forced-colors` system RGB triples `[r, g, b]` in `0...255` into `SystemContrast`.
    static func parseSystemContrast(_ triples: [[Double]]?) -> SystemContrast? {
        guard let triples, triples.count == 8 else { return nil }
        func decode(_ c: [Double]) -> Color {
            func srgb(_ idx: Int) -> Float {
                let raw = idx < c.count ? Float(c[idx]) / 255.0 : 0.0
                let x = max(0, min(1, raw))
                return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
            }
            return Color(r: srgb(0), g: srgb(1), b: srgb(2), a: 1.0)
        }
        return SystemContrast(
            window: decode(triples[0]),
            text: decode(triples[1]),
            highlight: decode(triples[2]),
            highlightText: decode(triples[3]),
            disabled: decode(triples[4]),
            button: decode(triples[5]),
            buttonText: decode(triples[6]),
            link: decode(triples[7])
        )
    }

    /// Parses browser default font scale (`rootFontSize / 16px`) clamped to `[0.5, 4.0]`.
    static func parseClockChange(_ raw: String?) -> ClockChangeKind? {
        switch raw {
        case "time_zone": .timeZoneChanged
        case "system_clock": .systemClockAdjusted
        case "significant_time": .significantTimeChange
        default: nil
        }
    }

    static func parseHourCycle(_ raw: String?) -> HourCycle? {
        raw.flatMap(HourCycle.fromIntlHourCycle)
    }

    static func parseTextScale(_ raw: Double?) -> Float {
        guard let raw, raw.isFinite, raw > 0 else { return 1.0 }
        return Float(min(4.0, max(0.5, raw)))
    }
}
