// crates/rune/src/compose/effect.rs and el/effect.rs
import RuneMotion
import RuneRef
#if canImport(Metal)
import Metal
#endif

/// The painter-facing portion of a live compositor frame. It borrows the
/// existing renderer, target and display list without exposing app state.
/// Use the frame and its native handles only during the render callback.
public protocol PaintFrame: AnyObject {
    var deviceKey: DeviceKey { get }
    var windowKey: String? { get }
    var pixelSize: (width: Int, height: Int) { get }
    var dt: Float { get }
    var updateMilliseconds: Double { get }
    var srgbBlend: Bool { get }
    var openGL: OpenGLCompositorTarget? { get }
    #if canImport(Metal)
    var device: MTLDevice? { get }
    var commandQueue: MTLCommandQueue? { get }
    var commandBuffer: MTLCommandBuffer? { get }
    var targetTexture: MTLTexture? { get }
    var pixelFormat: MTLPixelFormat { get }
    var renderer: MetalRenderer? { get }
    func writeBuffer(_ buffer: MTLBuffer, offset: Int, bytes: UnsafeRawPointer, length: Int)
    @discardableResult
    func drawUIAtScale(_ scale: Float, into target: MTLTexture,
                       load: ScaledTargetLoad) throws -> (width: UInt32, height: UInt32)
    func drawScaledRange(_ paint: ScaledPaint, into target: MTLTexture,
                         load: ScaledTargetLoad, range: Range<UInt32>?,
                         withEffects hook: CompositorEffectHook?) throws
    #endif
    #if canImport(CRuneGL)
    @discardableResult
    func writeBuffer(_ buffer: UInt32, offset: Int, bytes: UnsafeRawPointer, length: Int) -> Bool
    #endif
    func gpuHandle() -> GpuHandle?
    func instance() -> CompositorInstance?
    func adapter() -> DisplayGpuAdapter?
    func restoreDeviceCallbacks()
    func pipelineCache() -> CompositorPipelineCache?
    func notePipelineCompiled()
    func surfaceTexture(for surface: NativeSurface) throws -> ImportedSurface?

    var clearColor: SIMD4<Float> { get }
    var t: Double { get }
    var clock: Double { get }
    var viewport: Vec2 { get }
    var scale: Float { get }
    var dark: Bool { get }
    var pointer: Vec2? { get }
    var instances: [RenderInstance] { get }
    var marks: [UInt32] { get }
    func fadeStops() -> SIMD2<Float>
    func effectSlots() -> [EffectSlot]
    func effectSlot(mark: UInt32) -> EffectSlot?
    func paintBuffersMut<Result>(_ body: (inout PaintBuffers) throws -> Result) throws -> Result
    func effectsUnchanged()
    func requestRedraw()
    @discardableResult func prepareUI() throws -> RenderFrame
    func prepareUILists(_ lists: [[RenderInstance]]) throws -> (frame: RenderFrame, ranges: [Range<Int>])
    func drawUI()
    func drawUI(withEffects hook: @escaping CompositorEffectHook) throws
    func paintAtScale(_ scale: Float) -> Result<ScaledPaint, SubtreeCaptureError>
    func paintRectAtScale(_ rect: SIMD4<Float>, scale: Float) -> Result<ScaledPaint, SubtreeCaptureError>
    func paintSubtreeAtScale(_ key: String, scale: Float) -> Result<ScaledPaint, SubtreeCaptureError>
    @discardableResult
    func drawUIAtScale(_ scale: Float, into target: OpenGLCompositorTarget,
                       format: GpuTextureFormat, load: ScaledTargetLoad) throws -> (width: UInt32, height: UInt32)
    func drawScaledRange(_ paint: ScaledPaint, into target: OpenGLCompositorTarget,
                         format: GpuTextureFormat, load: ScaledTargetLoad, range: Range<UInt32>?,
                         withEffects hook: CompositorEffectHook?) throws
}

public extension PaintFrame {
    /// Custom frames without access to a mounted scene can still supply the
    /// existing whole-window and subtree paint operations.
    func paintRectAtScale(_ rect: SIMD4<Float>, scale: Float) -> Result<ScaledPaint, SubtreeCaptureError> {
        .failure(.init("window-region painting requires a mounted UI"))
    }

    func paintRectAtScale(_ rect: [Float], scale: Float) -> Result<ScaledPaint, SubtreeCaptureError> {
        guard rect.count == 4 else { return .failure(.init("scaled rect requires four coordinates")) }
        return paintRectAtScale(SIMD4(rect), scale: scale)
    }

    /// Repaint [x, y, width, height] in window points into the current GL
    /// context's framebuffer without consuming the ordinary window UI pass.
    @discardableResult
    func drawUIRectAtScale(_ rect: SIMD4<Float>, scale: Float, into target: OpenGLCompositorTarget,
                           format: GpuTextureFormat = .rgba8Unorm,
                           load: ScaledTargetLoad = .clear(.zero)) throws -> (width: UInt32, height: UInt32) {
        let paint = try paintRectAtScale(rect, scale: scale).get()
        try drawScaledRange(paint, into: target, format: format, load: load, range: nil, withEffects: nil)
        return paint.size
    }

    @discardableResult
    func drawUIRectAtScale(_ rect: [Float], scale: Float, into target: OpenGLCompositorTarget,
                           format: GpuTextureFormat = .rgba8Unorm,
                           load: ScaledTargetLoad = .clear(.zero)) throws -> (width: UInt32, height: UInt32) {
        guard rect.count == 4 else { throw SubtreeCaptureError("scaled rect requires four coordinates") }
        return try drawUIRectAtScale(SIMD4(rect), scale: scale, into: target, format: format, load: load)
    }

    #if canImport(Metal)
    /// Encode an isolated, origin-translated crop on the frame's command buffer.
    @discardableResult
    func drawUIRectAtScale(_ rect: SIMD4<Float>, scale: Float, into target: MTLTexture,
                           load: ScaledTargetLoad = .clear(.zero)) throws -> (width: UInt32, height: UInt32) {
        let paint = try paintRectAtScale(rect, scale: scale).get()
        try drawScaledRange(paint, into: target, load: load, range: nil, withEffects: nil)
        return paint.size
    }

    @discardableResult
    func drawUIRectAtScale(_ rect: [Float], scale: Float, into target: MTLTexture,
                           load: ScaledTargetLoad = .clear(.zero)) throws -> (width: UInt32, height: UInt32) {
        guard rect.count == 4 else { throw SubtreeCaptureError("scaled rect requires four coordinates") }
        return try drawUIRectAtScale(SIMD4(rect), scale: scale, into: target, load: load)
    }
    #endif
}

extension CompositorFrame: PaintFrame {
    public func paintFrame() -> any PaintFrame { self }
    public var clearColor: SIMD4<Float> { renderFrame?.clearColor ?? .zero }
    public var t: Double { runtime.t }
    public var clock: Double { runtime.clock() }
    public var viewport: Vec2 { runtime.viewport }
    public var scale: Float { runtime.pixelScale }
    public var dark: Bool { runtime.systemDark }
    public var pointer: Vec2? { runtime.pointer() }
    public var instances: [RenderInstance] { renderFrame?.instances ?? [] }
    public var marks: [UInt32] { renderFrame?.marks ?? [] }
}

/// A compositor installable into windows of any model type.
public protocol EffectCompositor {
    var features: CompositorFeatures { get }
    func render(frame: any PaintFrame)
    func releaseGpu()
    var isAnimating: Bool { get }
    var drawsOwnContent: Bool { get }
    var partialFrames: Bool { get }
    func summary() -> String?
}

public extension EffectCompositor {
    var features: CompositorFeatures { [] }
    func releaseGpu() {}
    var isAnimating: Bool { false }
    var drawsOwnContent: Bool { true }
    var partialFrames: Bool { false }
    func summary() -> String? { nil }
}

public final class StatelessCompositor<State>: Compositor {
    public var inner: any EffectCompositor
    public init(_ inner: any EffectCompositor) { self.inner = inner }
    public var features: CompositorFeatures { inner.features }
    public func render(frame: CompositorFrame<State>) {
        // Reference-only snapshots can supply a normalized scene with no
        // native paint buffers. Keep its authored fallback fills intact.
        guard frame.renderFrame != nil else { frame.drawUI(); return }
        inner.render(frame: frame.paintFrame())
    }
    public func releaseGpu() { inner.releaseGpu() }
    public var isAnimating: Bool { inner.isAnimating }
    public var drawsOwnContent: Bool { inner.drawsOwnContent }
    public var partialFrames: Bool { inner.partialFrames }
    public func summary() -> String? { inner.summary() }
}

public extension App {
    func effectCompositor(_ effects: any EffectCompositor) -> Self {
        compositor(StatelessCompositor<State>(effects))
    }
}

public extension AppWindowSpec {
    func effectCompositor(_ effects: any EffectCompositor) -> Self {
        compositor(StatelessCompositor<State>(effects))
    }
}

public extension El {
    /// Apply a separately loaded effect builder without changing the model.
    func fxDyn(_ build: (Self) -> Self) -> Self { build(self) }
}

/// One handler for every visible occurrence of an authored effect mark.
public protocol EffectPainter {
    var features: CompositorFeatures { get }
    func prepare(_ frame: any PaintFrame)
    func draw(_ pass: CompositorEffectPass, site: EffectSite)
    func releaseGpu()
    var isAnimating: Bool { get }
}

public extension EffectPainter {
    var features: CompositorFeatures { [] }
    func prepare(_ frame: any PaintFrame) {}
    func releaseGpu() {}
    var isAnimating: Bool { false }
}

/// Install painters by their UInt32 mark. Registration changes during a
/// callback apply to the next frame. Each painter prepares once per frame,
/// even if a mark occurs multiple times in the display list.
public final class EffectRegistry: EffectCompositor {
    private struct FunctionPainter: EffectPainter {
        let body: (CompositorEffectPass, EffectSite) -> Void
        func draw(_ pass: CompositorEffectPass, site: EffectSite) { body(pass, site) }
    }

    private var painters: [UInt32: any EffectPainter] = [:]
    public init() {}
    public func install(_ installer: (EffectRegistry) -> Void) { installer(self) }
    public func register(_ mark: UInt32, _ painter: any EffectPainter) { painters[mark] = painter }
    public func registerBoxed(_ mark: UInt32, _ painter: any EffectPainter) { register(mark, painter) }
    public func registerFn(_ mark: UInt32, _ draw: @escaping (CompositorEffectPass, EffectSite) -> Void) {
        register(mark, FunctionPainter(body: draw))
    }
    @discardableResult
    public func unregister(_ mark: UInt32) -> Bool { painters.removeValue(forKey: mark) != nil }
    public func contains(_ mark: UInt32) -> Bool { painters[mark] != nil }
    public var count: Int { painters.count }
    public var isEmpty: Bool { painters.isEmpty }
    public var features: CompositorFeatures {
        painters.values.reduce(into: []) { $0.formUnion($1.features) }
    }
    public var isAnimating: Bool { painters.values.contains { $0.isAnimating } }
    public var drawsOwnContent: Bool { !painters.isEmpty }
    public func releaseGpu() { for painter in painters.values { painter.releaseGpu() } }

    public func render(frame: any PaintFrame) {
        guard !painters.isEmpty else { frame.drawUI(); return }
        let active = painters
        for painter in active.values { painter.prepare(frame) }
        do {
            try frame.prepareUI()
            try frame.drawUI { pass in active[pass.site.mark]?.draw(pass, site: pass.site) }
        } catch CompositorError.nativeCompositorInBrowser, CompositorError.effectPassUnavailable {
            // The browser owns the pass and dispatches its effect slots.
            frame.drawUI()
        } catch {
            RuneStandardIO.error("Rune effect pass failed: \(error)\n")
            frame.drawUI()
        }
    }
}
