import Foundation
import RuneRef
#if canImport(Metal)
import Metal
#endif

/// Feature flags requested by a `Compositor` (`rune::compose::Features`).
public struct CompositorFeatures: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// Pass an sRGB-encoded render target when `srgbBlend` is disabled, or linear/unorm matching `srgbBlend`.
    public static let prefersSurfaceFormatMatch = CompositorFeatures(rawValue: 1 << 0)
    /// Compositor clears the target itself before drawing.
    public static let customClear = CompositorFeatures(rawValue: 1 << 1)
    /// The compositor's custom passes require native Metal command buffers and shaders.
    public static let requiresMetal = CompositorFeatures(rawValue: 1 << 2)
}

/// A borrowed framebuffer in the compositor's current OpenGL or OpenGL ES context.
/// Texture and framebuffer names are valid only for the enclosing render callback.
public struct OpenGLCompositorTarget {
    public typealias ProcResolver = @convention(c) (UnsafePointer<CChar>?) -> UnsafeMutableRawPointer?
    public let framebuffer: UInt32
    public let pixelSize: (width: Int, height: Int)
    public let resolve: ProcResolver
    /// A read-only snapshot of earlier content when the effect requests a backdrop.
    public let backdropTexture: UInt32?
}

/// An ordered effect slot in a Rune UI pass. Coordinates and painter metadata are shared by backends.
public struct CompositorEffectPass {
    public let site: EffectSite
    public let openGL: OpenGLCompositorTarget?
    #if canImport(Metal)
    public let metalEncoder: MTLRenderCommandEncoder?
    #endif
}

public typealias CompositorEffectHook = (CompositorEffectPass) throws -> Void

public enum CompositorError: Error, Equatable, CustomStringConvertible {
    case effectPassUnavailable
    case expiredFrame
    case recursiveUIDraw
    case nativeCompositorInBrowser

    public var description: String {
        switch self {
        case .effectPassUnavailable: return "This rendering target has no GPU effect pass."
        case .expiredFrame: return "The compositor frame has ended."
        case .recursiveUIDraw: return "Rune UI drawing cannot reenter an active UI pass."
        case .nativeCompositorInBrowser:
            return "The browser owns its WebGL 2 context. Supply custom effect passes with the drawEffect option of mountRuneBrowser."
        }
    }
}

/// Render frame context passed to `Compositor.render(frame:)` (`rune::compose::Frame<'a, S>`).
public final class CompositorFrame<State> {
    public let deviceKey: DeviceKey
    public let pixelSize: (width: Int, height: Int)
    public let dt: Float
    public let updateMilliseconds: Double
    public let srgbBlend: Bool
    public let runtime: Runtime<State>
    public private(set) var uiDrawCount: Int = 0

    private var drawingUI = false
    private var drawUIImpl: (() -> Void)?
    internal var drawUIWithEffects: ((@escaping CompositorEffectHook) throws -> Void)?
    public internal(set) var openGL: OpenGLCompositorTarget?
    /// Current frame's painted `RenderFrame`, when supplied by the host for pre-pass inspection.
    public internal(set) var renderFrame: RenderFrame?
    /// Host callback restoring Rune's device-lost / uncaptured-error callbacks (`Frame::restore_device_callbacks`, #2560).
    public internal(set) var restoreDeviceCallbacksHandler: (() -> Void)?

    #if canImport(Metal)
    public let device: MTLDevice?
    public let commandQueue: MTLCommandQueue?
    public let commandBuffer: MTLCommandBuffer?
    public let targetTexture: MTLTexture?
    public let pixelFormat: MTLPixelFormat
    public let renderer: MetalRenderer?
    #endif

    #if canImport(Metal)
    public init(
        deviceKey: DeviceKey,
        pixelSize: (width: Int, height: Int),
        dt: Float,
        updateMilliseconds: Double,
        srgbBlend: Bool,
        runtime: Runtime<State>,
        device: MTLDevice? = nil,
        commandQueue: MTLCommandQueue? = nil,
        commandBuffer: MTLCommandBuffer? = nil,
        targetTexture: MTLTexture? = nil,
        pixelFormat: MTLPixelFormat = .bgra8Unorm,
        renderer: MetalRenderer? = nil,
        drawUI: @escaping () -> Void = {}
    ) {
        self.deviceKey = deviceKey
        self.pixelSize = pixelSize
        self.dt = dt
        self.updateMilliseconds = updateMilliseconds
        self.srgbBlend = srgbBlend
        self.runtime = runtime
        self.device = device
        self.commandQueue = commandQueue
        self.commandBuffer = commandBuffer
        self.targetTexture = targetTexture
        self.pixelFormat = pixelFormat
        self.renderer = renderer
        self.drawUIImpl = drawUI
    }

    /// Copies bytes into a host-visible Metal buffer at `offset` (`Frame::write_buffer`).
    public func writeBuffer(
        _ buffer: MTLBuffer,
        offset: Int = 0,
        bytes: UnsafeRawPointer,
        length: Int
    ) {
        guard length > 0, offset >= 0, offset + length <= buffer.length else { return }
        memcpy(buffer.contents().advanced(by: offset), bytes, length)
    }
    #else
    public init(
        deviceKey: DeviceKey,
        pixelSize: (width: Int, height: Int),
        dt: Float,
        updateMilliseconds: Double,
        srgbBlend: Bool,
        runtime: Runtime<State>,
        drawUI: @escaping () -> Void = {}
    ) {
        self.deviceKey = deviceKey
        self.pixelSize = pixelSize
        self.dt = dt
        self.updateMilliseconds = updateMilliseconds
        self.srgbBlend = srgbBlend
        self.runtime = runtime
        self.drawUIImpl = drawUI
    }
    #endif

    /// Submits a complete Rune UI pass using the current frame and its clear color (`Frame::draw_ui`).
    public func drawUI() {
        guard let drawUIImpl, !drawingUI else { return }
        drawingUI = true
        defer { drawingUI = false }
        uiDrawCount += 1
        drawUIImpl()
    }

    /// Draws the UI and invokes the hook at each visible authored effect in painter order.
    public func drawUI(withEffects hook: @escaping CompositorEffectHook) throws {
        guard drawUIImpl != nil else { throw CompositorError.expiredFrame }
        guard !drawingUI else { throw CompositorError.recursiveUIDraw }
        guard let drawUIWithEffects else { throw CompositorError.effectPassUnavailable }
        drawingUI = true
        defer { drawingUI = false }
        uiDrawCount += 1
        do {
            try drawUIWithEffects(hook)
        } catch {
            uiDrawCount -= 1
            throw error
        }
    }

    /// Re-installs Rune's device-lost and uncaptured-error callbacks on the active device (`Frame::restore_device_callbacks`, #2560).
    public func restoreDeviceCallbacks() {
        restoreDeviceCallbacksHandler?()
    }

    /// Packed explicit scroll-fade stops for this frame (`Frame::fade_stops`, #1329).
    public func fadeStops() -> SIMD2<Float> {
        renderFrame?.fadeStops ?? .zero
    }

    /// Returns every `El.effect` slot in this frame's laid-out instances, in painter order (`Frame::effect_slots`, #2571).
    public func effectSlots() -> [EffectSlot] {
        guard let renderFrame else { return [] }
        return runtime.effectSlots(in: renderFrame)
    }

    /// Returns the first `El.effect` slot in this frame tagged `mark`, in painter order (`Frame::effect_slot`, #2571).
    public func effectSlot(mark: UInt32) -> EffectSlot? {
        effectSlots().first { $0.mark == mark }
    }

    internal func endFrame() {
        openGL = nil
        renderFrame = nil
        restoreDeviceCallbacksHandler = nil
        drawUIImpl = nil
        drawUIWithEffects = nil
    }
}

extension Runtime {
    /// Returns every `El.effect` slot in `frame`, in painter order (`Runtime::effect_slots`, #2571).
    public func effectSlots(in frame: RenderFrame) -> [EffectSlot] {
        var out: [EffectSlot] = []
        for (idx, inst) in frame.instances.enumerated() where inst.params.y == KIND_EFFECT {
            let mark = idx < frame.marks.count && frame.marks[idx] != 0
                ? frame.marks[idx]
                : (inst.effectMarkValue() ?? 0)
            guard mark != 0 else { continue }
            out.append(EffectSlot(
                index: UInt32(idx),
                mark: mark,
                data: inst.uv,
                rect: inst.rect,
                scale: inst.params.w,
                opacity: inst.fill.w,
                bleed: inst.params.z,
                backdrop: inst.params.x != 0.0
            ))
        }
        return out
    }

    /// Returns the first `El.effect` slot tagged `mark` in `frame`, in painter order (`Runtime::effect_slot`, #2571).
    public func effectSlot(mark: UInt32, in frame: RenderFrame) -> EffectSlot? {
        effectSlots(in: frame).first { $0.mark == mark }
    }
}

#if canImport(Metal)
extension CompositorFrame {
    /// Installs the ordered hook on the frame already painted by the host.
    internal func installMetalEffects(_ encode: @escaping (@escaping EffectHook) -> Void) {
        drawUIWithEffects = { hook in
            var failure: (any Error)?
            encode { encoder, site in
                guard failure == nil else { return }
                do {
                    try hook(CompositorEffectPass(site: site, openGL: nil, metalEncoder: encoder))
                } catch {
                    failure = error
                }
            }
            if let failure { throw failure }
        }
    }
}
#endif

/// True when `primitive` encodes a glyph quad (`rune::compose::is_glyph`).
public func isGlyph(_ primitive: Primitive) -> Bool {
    primitive.kind == .glyph
}

/// Custom GPU/Metal compositor protocol hooked onto `App` (`rune::compose::Compositor<S>`).
public protocol Compositor<State>: AnyObject {
    associatedtype State

    var features: CompositorFeatures { get }
    func render(frame: CompositorFrame<State>)
    /// Drops GPU resources owned by the compositor before device recreation (`Compositor::release_gpu`, #2110).
    func releaseGpu()
    var isAnimating: Bool { get }
    var drawsOwnContent: Bool { get }
    /// Opts in to partial frames: a frame where only small regions change redraws only them into the
    /// frame the window keeps (`Compositor::partial_frames`, `73a372dd6`). Return true only when
    /// everything the compositor paints goes through `drawUI` / `drawUI(withEffects:)` and its hooks
    /// keep inside `EffectSite.scissor`; then call `CompositorFrame.effectsUnchanged()` on frames whose
    /// effect slots paint what they painted in the last. False by default: every frame draws whole.
    var partialFrames: Bool { get }
    func summary() -> String?
}

public extension Compositor {
    var features: CompositorFeatures { [] }
    func releaseGpu() {}
    var isAnimating: Bool { false }
    var drawsOwnContent: Bool { true }
    var partialFrames: Bool { false }
    func summary() -> String? { nil }
}

/// Type-erased wrapper for any `Compositor` or legacy `RuneCompositor`.
public final class AnyCompositor<State> {
    private let featuresImpl: () -> CompositorFeatures
    private let renderImpl: (CompositorFrame<State>) -> Void
    private let releaseGpuImpl: () -> Void
    private let animatingImpl: () -> Bool
    private let drawsOwnImpl: () -> Bool
    private let summaryImpl: () -> String?
    private let partialFramesImpl: () -> Bool
    /// One follow-up frame asked for by `CompositorFrame.requestRedraw()` (`Frame::request_redraw`).
    private var redrawPending = false

    public init<C: Compositor>(_ compositor: C) where C.State == State {
        self.featuresImpl = { compositor.features }
        self.renderImpl = { compositor.render(frame: $0) }
        self.releaseGpuImpl = { compositor.releaseGpu() }
        self.animatingImpl = { compositor.isAnimating }
        self.drawsOwnImpl = { compositor.drawsOwnContent }
        self.summaryImpl = { compositor.summary() }
        self.partialFramesImpl = { compositor.partialFrames }
    }

    private init(
        features: @escaping () -> CompositorFeatures,
        render: @escaping (CompositorFrame<State>) -> Void,
        releaseGpu: @escaping () -> Void,
        isAnimating: @escaping () -> Bool,
        drawsOwnContent: @escaping () -> Bool,
        summary: @escaping () -> String?
    ) {
        self.featuresImpl = features
        self.renderImpl = render
        self.releaseGpuImpl = releaseGpu
        self.animatingImpl = isAnimating
        self.drawsOwnImpl = drawsOwnContent
        self.summaryImpl = summary
        self.partialFramesImpl = { false }
    }

    /// Adapts a legacy `RuneCompositor` from `FlightAndMemo.swift`.
    public static func wrapping(_ legacy: RuneCompositor) -> AnyCompositor<State> {
        AnyCompositor(
            features: { [] },
            render: { frame in
                let info = CompositorFrameInfo(
                    deviceKey: frame.deviceKey,
                    pixelSize: frame.pixelSize,
                    dt: Double(frame.dt),
                    updateMilliseconds: frame.updateMilliseconds,
                    srgbBlend: frame.srgbBlend
                )
                legacy.render(frame: info)
                if !legacy.drawsOwnContent {
                    frame.drawUI()
                }
            },
            releaseGpu: { legacy.releaseGpu() },
            isAnimating: { legacy.isAnimating },
            drawsOwnContent: { legacy.drawsOwnContent },
            summary: { legacy.summary() }
        )
    }

    public var features: CompositorFeatures { featuresImpl() }
    public func render(frame: CompositorFrame<State>) {
        renderImpl(frame)
        redrawPending = frame.takeRedrawRequest()
    }
    public func releaseGpu() { releaseGpuImpl() }
    /// The compositor's own animating state, or one follow-up frame it requested.
    public var isAnimating: Bool { animatingImpl() || redrawPending }
    public var drawsOwnContent: Bool { drawsOwnImpl() }
    public var partialFrames: Bool { partialFramesImpl() }
    public func summary() -> String? { summaryImpl() }
}
