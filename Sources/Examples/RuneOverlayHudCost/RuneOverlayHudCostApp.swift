import Foundation
import Rune
#if canImport(Darwin)
import Darwin
#endif
#if os(macOS)
import AppKit
import Metal
import ObjectiveC.runtime
import QuartzCore
#endif

/// Overlay HUD compositor cost probe mirroring `crates/rune/examples/overlay_hud_cost.rs`.
/// The visible overlay owns the compositor. Repeated show requests run on
/// a separate clock so their requested frequency never inflates measured FPS.
@main
public enum RuneOverlayHudCostApp {
    public struct Hud: Sendable {
        public var phase: Float = 0
        public var fps: Double = 0
        public var lastDrawn: UInt64 = 0
        public var fpsAtNs: UInt64 = DispatchTime.now().uptimeNanoseconds
        public init() {}
    }

    public struct Report: Sendable {
        public let frames: Int
        public let uiDraws: Int
        public let overlayName: String
        public let overlayVisibleAfterShow: Bool
    }

    struct EnvConfig: Sendable {
        let presumeVisible: Bool
        let countMetal: Bool
        let labels: Bool
        let commitStacks: Bool
        let seconds: Double
        let writes: Int
        let staged: Bool
        let immediates: Bool
        let showHz: Double

        static func fromEnv(_ env: [String: String] = ProcessInfo.processInfo.environment) -> EnvConfig {
            func number(_ key: String, fallback: Double = 0) -> Double {
                guard let raw = env[key], let value = Double(raw), value.isFinite, value >= 0 else { return fallback }
                return value
            }
            return EnvConfig(
                presumeVisible: env["OVERLAY_PRESUME_VISIBLE"] != nil,
                countMetal: env["OVERLAY_COUNT_METAL"] != nil,
                labels: env["OVERLAY_COUNT_METAL"] == "labels",
                commitStacks: env["OVERLAY_COMMIT_STACKS"] == "1",
                seconds: number("OVERLAY_SECONDS", fallback: 12),
                writes: max(0, Int(env["OVERLAY_WRITES"] ?? "") ?? 0),
                staged: number("OVERLAY_STAGED") != 0,
                immediates: number("OVERLAY_IMMEDIATES") != 0,
                showHz: number("OVERLAY_SHOW_HZ")
            )
        }
    }

    #if os(macOS)
    private static let triangleMSL = """
    #include <metal_stdlib>
    using namespace metal;
    vertex float4 vs_main(uint id [[vertex_id]]) {
        return float4(float2((id << 1) & 2, id & 2) * 2.0 - 1.0, 0.0, 1.0);
    }
    fragment float4 fs_main(constant float4* fill [[buffer(0)]]) {
        return float4(0.0, 0.0, fill[0].x * 0.4, 0.4);
    }
    """

    // A direct Metal write must not overwrite uniforms still in flight. Reuse
    // the storage only once the command buffer that consumed it has finished.
    private final class Uniforms: @unchecked Sendable {
        private let lock = NSLock()
        private var ready: [MTLBuffer] = []

        func checkout(on command: MTLCommandBuffer) -> MTLBuffer? {
            let reuse = lock.withLock { ready.popLast() }
            guard let buffer = reuse ?? command.device.makeBuffer(length: 256, options: .storageModeShared) else { return nil }
            command.addCompletedHandler { [self] _ in
                lock.withLock { ready.append(buffer) }
            }
            return buffer
        }
    }
    #endif

    public final class TriangleCompositor: Compositor {
        public typealias State = Hud

        public let writes: Int
        public let staged: Bool
        public let immediates: Bool
        public private(set) var renderedFrames: Int = 0
        public private(set) var bufferWritesPerformed: Int = 0

        private let started = DispatchTime.now().uptimeNanoseconds
        fileprivate var sample: ((Int, UInt64, UInt64) -> Void)?

        #if os(macOS)
        private var pipeline: MTLRenderPipelineState?
        private var uniformBuffer: MTLBuffer?
        private var pool = Uniforms()
        private var fill = [Float](repeating: 0, count: 64)
        #endif

        public init(writes: Int = 0, staged: Bool = false, immediates: Bool = false) {
            self.writes = max(0, writes)
            self.staged = staged
            self.immediates = immediates
        }

        public var features: CompositorFeatures {
            [.customClear, .requiresMetal]
        }

        public var isAnimating: Bool { true }
        public var drawsOwnContent: Bool { true }

        public func releaseGpu() {
            #if os(macOS)
            pipeline = nil
            uniformBuffer = nil
            pool = Uniforms()
            #endif
        }

        public func render(frame: CompositorFrame<Hud>) {
            let entered = threadCPU()
            let now = DispatchTime.now().uptimeNanoseconds
            renderedFrames += 1
            #if os(macOS)
            defer { sample?(renderedFrames, now, entered) }
            guard let dev = frame.device, let command = frame.commandBuffer, let target = frame.targetTexture else { return }
            let phase = Float(sin(Double(now &- started) * 2e-9) * 0.5 + 0.5)
            var uniforms: MTLBuffer?
            if writes > 0 {
                if pipeline == nil {
                    guard let lib = try? dev.makeLibrary(source: triangleMSL, options: nil) else { return }
                    let desc = MTLRenderPipelineDescriptor()
                    desc.vertexFunction = lib.makeFunction(name: "vs_main")
                    desc.fragmentFunction = lib.makeFunction(name: "fs_main")
                    desc.colorAttachments[0].pixelFormat = frame.pixelFormat
                    pipeline = try? dev.makeRenderPipelineState(descriptor: desc)
                }
                guard pipeline != nil else { return }
                for i in fill.indices { fill[i] = phase }
                if !immediates {
                    if staged {
                        if uniformBuffer == nil {
                            uniformBuffer = dev.makeBuffer(length: 256, options: .storageModePrivate)
                        }
                        uniforms = uniformBuffer
                    } else {
                        uniforms = pool.checkout(on: command)
                    }
                    guard let buffer = uniforms else { return }
                    fill.withUnsafeBytes { data in
                        guard let bytes = data.baseAddress else { return }
                        for _ in 0..<writes {
                            if staged {
                                frame.writeBuffer(buffer, bytes: bytes, length: data.count)
                            } else {
                                memcpy(buffer.contents(), bytes, data.count)
                            }
                            bufferWritesPerformed += 1
                        }
                    }
                }
            }

            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, Double(phase) * 0.4, 0.4)
            guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
            defer { encoder.endEncoding() }
            guard let pipeline else { return }  // Zero writes measures the clear alone.
            encoder.setRenderPipelineState(pipeline)
            if immediates {
                fill.withUnsafeBytes { data in
                    guard let bytes = data.baseAddress else { return }
                    for _ in 0..<writes {
                        encoder.setFragmentBytes(bytes, length: data.count, index: 0)
                        bufferWritesPerformed += 1
                    }
                }
            } else {
                encoder.setFragmentBuffer(uniforms, offset: 0, index: 0)
            }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            #else
            sample?(renderedFrames, now, entered)
            #endif
        }
    }

    public static func overlaySpec(showHz: Bool = false) -> ConfiguredOverlay<Hud> {
        OverlaySpec<Hud>(
            name: "HUD",
            size: Vec2(360, 80),
            edge: .bottom,
            margin: 60,
            align: .center,
            interactive: false,
            options: OverlayOptions(
                placement: .edge(.bottom, margin: 60),
                keyPolicy: .nonActivating,
                releaseGpuWhenHidden: false
            ),
            makeState: { Hud() },
            view: { hud, _ in
                if !showHz {
                    return el().size(360, 80)
                }
                let hz = hud.fps > 0 ? String(format: "%.0f Hz", hud.fps) : "… Hz"
                return row()
                    .wFull()
                    .hFull()
                    .center()
                    .child(
                        row()
                            .px(14)
                            .h(32)
                            .centerY()
                            .rounded(16)
                            .bg(Color(r: 0.08, g: 0.10, b: 0.14, a: 0.86))
                            .border(1, Color(r: 1, g: 1, b: 1, a: 0.16))
                            .child(
                                text("HUD \(hz)")
                                    .font(Tok.Typography.label)
                                    .color(Color(r: 0.95, g: 0.96, b: 0.99, a: 1.0))
                            )
                    )
            }
        )
        .configured(
            OverlayOptions(
                placement: .edge(.bottom, margin: 60),
                display: .primary,
                keyPolicy: .nonActivating,
                input: .none,
                prewarm: true,
                interactive: false
            )
        )
    }

    /// The start and end of the measurement are compositor callbacks. Repeated
    /// calls to show() need not produce a frame, and the display may be idle.
    struct Window {
        let start: UInt64
        let seconds: Double
        private(set) var first: (frame: Int, time: UInt64)?
        private(set) var done = false

        init(start: UInt64, seconds: Double) {
            self.start = start
            self.seconds = seconds
        }

        mutating func record(frame: Int, at time: UInt64) -> (frames: Int, elapsed: Double)? {
            guard !done, time >= start else { return nil }
            guard let first else {
                if time - start >= 2_000_000_000 { first = (frame, time) }
                return nil
            }
            guard time > first.time, frame > first.frame else { return nil }
            let elapsed = Double(time - first.time) / 1e9
            guard elapsed >= seconds else { return nil }
            done = true
            return (frame - first.frame, elapsed)
        }
    }

    @MainActor
    public static func main() throws {
        let cfg = EnvConfig.fromEnv()
        let compositor = TriangleCompositor(writes: cfg.writes, staged: cfg.staged, immediates: cfg.immediates)
        let spec = overlaySpec().compositor(compositor)
        let app = App<Hud>(
            "Overlay HUD Cost",
            size: Vec2(360, 80),
            init: { Hud() },
            view: spec.spec.view
        )
        .accessory(true)
        .windowless(true)
        if ToolingArgs.parse().isHeadlessRequested {
            try app.compositor(compositor).run()
            return
        }

        if cfg.presumeVisible { MetalProbe.presumeVisible() }
        if cfg.countMetal { MetalProbe.install(labels: cfg.labels, captureCommitStacks: cfg.commitStacks) }
        let handle = app.handle()
        var window = Window(start: DispatchTime.now().uptimeNanoseconds, seconds: cfg.seconds)
        var baseline: Snapshot?
        var callbackNS: UInt64 = 0
        compositor.sample = { frame, now, entered in
            let result = window.record(frame: frame, at: now)
            guard window.first != nil else { return }
            guard let start = baseline else {
                baseline = Snapshot()
                return
            }
            callbackNS &+= threadCPU() &- entered
            guard let (frames, elapsed) = result else { return }
            Snapshot().report(since: start, frames: frames, elapsed: elapsed, callbackNS: callbackNS, config: cfg)
            handle.quit()
        }
        var timer: DispatchSourceTimer?
        let visible = app.overlay(spec) { hud in
            hud.show()
            guard cfg.showHz > 0 else { return }
            let interval = 1.0 / cfg.showHz
            guard interval.isFinite, interval < Double(Int.max) / 1e9 else { return }
            let source = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
            source.schedule(deadline: .now() + interval, repeating: interval)
            source.setEventHandler { hud.show() }
            source.resume()
            timer = source
        }
        let watchdog = DispatchWorkItem {
            RuneStandardIO.error("overlay_hud_cost: no frames came; quitting\n")
            handle.quit()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + cfg.seconds + 20, execute: watchdog)
        defer {
            watchdog.cancel()
            timer?.cancel()
            compositor.sample = nil
        }
        try visible.run()
    }

    private static func threadCPU() -> UInt64 {
        #if os(macOS)
        clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        #else
        0
        #endif
    }

    private struct Snapshot {
        let mainNS = threadCPU()
        let cpu = procCpuUs()
        let counters = threadCounts()
        let metal = MetalProbe.snapshot()
        let blocks = mallocAllocatedBlocks()

        func report(since start: Self, frames: Int, elapsed: Double, callbackNS: UInt64, config: EnvConfig) {
            let n = Double(frames)
            let main = Double(mainNS &- start.mainNS) / 1e6
            let process = Double(cpu &- start.cpu) / 1e4 / elapsed
            // malloc_zone_statistics reports live blocks only. Keep the sign
            // when the end of the sample has fewer blocks than the beginning.
            let net = Double(Int64(blocks) - Int64(start.blocks)) / n
            print(String(
                format: "overlay_hud: frames=%d elapsed=%.2fs fps=%.1f main_ms_per_s=%.1f main_us_per_frame=%.1f callback_us_per_frame=%.1f process_cpu_pct=%.2f kinstr_per_s=%.0f kcycles_per_s=%.0f net_blocks_per_frame=%.2f",
                frames, elapsed, n / elapsed, main / elapsed, main * 1e3 / n, Double(callbackNS) / 1e3 / n,
                process, Double(counters.instructions &- start.counters.instructions) / 1e3 / elapsed,
                Double(counters.cycles &- start.counters.cycles) / 1e3 / elapsed, net
            ))
            print("  writes=\(config.writes) immediates=\(config.immediates) staged=\(config.staged) presume_visible=\(config.presumeVisible)")
            if config.countMetal {
                func per(_ key: KeyPath<MetalCounts, UInt64>) -> Double {
                    Double(metal[keyPath: key] &- start.metal[keyPath: key]) / n
                }
                print(String(
                    format: "per_frame: command_buffers=%.2f render_encoders=%.2f blit_encoders=%.2f presents=%.2f completed_handlers=%.2f drawables=%.2f",
                    per(\.commits), per(\.renders), per(\.blits), per(\.presents), per(\.handlers), per(\.drawables)
                ))
                for key in metal.labels.keys.sorted() {
                    let total = metal.labels[key, default: 0] &- start.metal.labels[key, default: 0]
                    if total > 0 { print("  commits=\(total) \(key)") }
                }
            }
        }
    }

    public static func runHeadlessVerify(frames: Int = 12, writes: Int = 2) -> Report {
        let comp = TriangleCompositor(writes: writes, staged: false, immediates: false)
        let rt = Runtime<Hud>(
            state: Hud(),
            viewport: Vec2(360, 80),
            pixelScale: 2.0,
            view: overlaySpec(showHz: true).spec.view
        )
        let count = max(1, frames)
        var totalUiDraws = 0
        for i in 0..<count {
            let f = CompositorFrame<Hud>(
                deviceKey: DeviceKey.next(),
                pixelSize: (720, 160),
                dt: 1.0 / 60.0,
                updateMilliseconds: 0.2,
                srgbBlend: true,
                runtime: rt,
                drawUI: { _ = rt.frame(at: Double(i) / 60.0) }
            )
            rt.state.phase = Float(i) * 0.1
            comp.render(frame: f)
            f.drawUI()
            totalUiDraws += f.uiDrawCount
        }
        let hud = OverlayHandle(configured: overlaySpec(showHz: false).compositor(comp))
        hud.show()
        return Report(
            frames: comp.renderedFrames,
            uiDraws: totalUiDraws,
            overlayName: hud.name,
            overlayVisibleAfterShow: hud.isVisible
        )
    }

    // MARK: - Telemetry Helpers

    private static func procCpuUs() -> UInt64 {
        #if canImport(Darwin) && os(macOS)
        var info = rusage_info_v4()
        let rc: Int32 = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        if rc == 0 {
            return (info.ri_user_time &+ info.ri_system_time) / 1000
        }
        #endif
        return 0
    }

    private static func threadCounts() -> (instructions: UInt64, cycles: UInt64) {
        #if canImport(Darwin) && os(macOS)
        var info = rusage_info_v4()
        let rc: Int32 = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        if rc == 0 {
            return (info.ri_instructions, info.ri_cycles)
        }
        #endif
        return (0, 0)
    }

    private static func mallocAllocatedBlocks() -> UInt64 {
        #if canImport(Darwin) && os(macOS)
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return UInt64(stats.blocks_in_use)
        #else
        return 0
        #endif
    }

    private struct MetalCounts: Sendable {
        var drawables: UInt64 = 0
        var renders: UInt64 = 0
        var blits: UInt64 = 0
        var presents: UInt64 = 0
        var handlers: UInt64 = 0
        var commits: UInt64 = 0
        var labels: [String: UInt64] = [:]
    }

    private enum MetalProbe {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var installed = false
        nonisolated(unsafe) private static var counts = MetalCounts()

        // These profiling hooks live only in this executable and are installed
        // before opening a window. Each selector keeps its original ABI.
        #if os(macOS)
        private typealias Getter = @convention(c) (AnyObject, Selector) -> AnyObject?
        private typealias Create = @convention(c) (AnyObject, Selector, AnyObject) -> AnyObject?
        private typealias Submit = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        private typealias Commit = @convention(c) (AnyObject, Selector) -> Void

        private static func countGetter(_ cls: AnyClass, _ name: String, _ key: WritableKeyPath<MetalCounts, UInt64>) {
            let sel = NSSelectorFromString(name)
            guard let method = class_getInstanceMethod(cls, sel) else { return }
            let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
            let block: @convention(block) (AnyObject) -> AnyObject? = { obj in
                lock.withLock { counts[keyPath: key] &+= 1 }
                return original(obj, sel)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }

        private static func countSubmit(_ cls: AnyClass, _ name: String, _ key: WritableKeyPath<MetalCounts, UInt64>) {
            let sel = NSSelectorFromString(name)
            guard let method = class_getInstanceMethod(cls, sel) else { return }
            let original = unsafeBitCast(method_getImplementation(method), to: Submit.self)
            let block: @convention(block) (AnyObject, AnyObject) -> Void = { obj, arg in
                lock.withLock { counts[keyPath: key] &+= 1 }
                original(obj, sel, arg)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }
        #endif

        static func presumeVisible() {
            #if os(macOS)
            guard let method = class_getInstanceMethod(NSWindow.self, NSSelectorFromString("occlusionState")) else { return }
            let visible = NSWindow.OcclusionState.visible.rawValue
            let block: @convention(block) (AnyObject) -> UInt = { _ in visible }
            method_setImplementation(method, imp_implementationWithBlock(block))
            #endif
        }

        static func install(labels: Bool, captureCommitStacks: Bool) {
            #if os(macOS)
            guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
                  let command = queue.makeCommandBuffer(), let cls: AnyClass = object_getClass(command) else { return }
            guard lock.withLock({
                if installed { return false }
                installed = true
                return true
            }) else { return }
            countGetter(CAMetalLayer.self, "nextDrawable", \.drawables)
            countGetter(cls, "blitCommandEncoder", \.blits)
            countSubmit(cls, "presentDrawable:", \.presents)
            countSubmit(cls, "addCompletedHandler:", \.handlers)
            let render = NSSelectorFromString("renderCommandEncoderWithDescriptor:")
            if let method = class_getInstanceMethod(cls, render) {
                let original = unsafeBitCast(method_getImplementation(method), to: Create.self)
                let block: @convention(block) (AnyObject, AnyObject) -> AnyObject? = { obj, descriptor in
                    lock.withLock { counts.renders &+= 1 }
                    return original(obj, render, descriptor)
                }
                method_setImplementation(method, imp_implementationWithBlock(block))
            }
            let commit = NSSelectorFromString("commit")
            if let method = class_getInstanceMethod(cls, commit) {
                let original = unsafeBitCast(method_getImplementation(method), to: Commit.self)
                let block: @convention(block) (AnyObject) -> Void = { obj in
                    var key: String?
                    if labels || captureCommitStacks {
                        let thread = Thread.isMainThread ? "main" : (Thread.current.name ?? "worker")
                        let label = (obj as? MTLCommandBuffer)?.label ?? "<unlabelled>"
                        let stack = captureCommitStacks ? " " + Thread.callStackSymbols.prefix(10).joined(separator: "\n") : ""
                        key = thread + " " + label + stack
                    }
                    lock.withLock {
                        counts.commits &+= 1
                        if let key { counts.labels[key, default: 0] &+= 1 }
                    }
                    original(obj, commit)
                }
                method_setImplementation(method, imp_implementationWithBlock(block))
            }
            #endif
        }

        static func snapshot() -> MetalCounts {
            lock.withLock { counts }
        }
    }
}
