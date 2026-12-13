#if os(macOS) || os(Linux)
import Foundation

/// macOS keeps a premultiplied BGRA buffer. Core Animation retains a
/// snapshot while the painter changes the next frame in place.
enum MacCPUFrameLayout {
    static let maxDimension = 16_384
    static let maxBytes = 256 * 1024 * 1024

    static func bitmapInfo(alpha: Bool) -> UInt32 {
        // byteOrder32Little and premultipliedFirst / noneSkipFirst.
        (2 << 12) | (alpha ? 2 : 6)
    }

    static func frameLength(width: Int, height: Int) -> Int? {
        guard width >= 0, height >= 0 else { return nil }
        let (stride, strideOverflow) = width.multipliedReportingOverflow(by: 4)
        let (bytes, sizeOverflow) = height.multipliedReportingOverflow(by: stride)
        guard !strideOverflow, !sizeOverflow, bytes <= maxBytes else { return nil }
        return bytes
    }

    static func validScale(_ value: Double) -> Double? {
        value > 0 && value.isFinite ? value : nil
    }
}

/// The first material needs holes painted beneath its native views. Removing
/// the last one needs no corrective pass because there are no holes left.
struct CPUMaterialUpdate: Equatable {
    let active: Bool
    let rebuild: Bool

    init(wasActive: Bool, transparent: Bool, found: Bool, mode: MaterialMode) {
        active = transparent && found && mode != .fallback
        rebuild = active ? !wasActive : wasActive && found
    }
}

extension Runtime {
    /// The material list is known after paint. Repaint the mounted scene at
    /// its current sample so the first upload already has the right alpha.
    @discardableResult
    func resolveCPUMaterials(_ frame: inout RenderFrame, transparent: Bool, mode: MaterialMode) -> CPUMaterialUpdate {
        let step = CPUMaterialUpdate(wasActive: nativeMaterials, transparent: transparent,
                                     found: !frame.materials.isEmpty, mode: mode)
        nativeMaterials = step.active
        if step.rebuild, let next = repaintWindowMaterials() { frame = next }
        return step
    }
}

enum MacCPUPacing: Equatable {
    case idle, backoff

    static func next(hidden: Bool, idle: Bool, traceFrames: Bool) -> Self {
        hidden || (idle && !traceFrames) ? .idle : .backoff
    }
}

extension CpuFirst {
    static func monitorFrameInterval(refreshMilliHz: UInt32?) -> TimeInterval {
        let hz = refreshMilliHz.map { Double($0) / 1_000 } ?? 60
        return 1 / max(24, min(480, hz))
    }
}

struct MacCPUUpload: Sendable {
    let target: CpuBootTarget
    let scale: Double
    let alpha: Bool
    var bitmapInfo: UInt32 { MacCPUFrameLayout.bitmapInfo(alpha: alpha) }
}

@MainActor
protocol MacCPUFrameSink: AnyObject {
    func setScale(_ value: Double)
    func setAnchor(_ anchor: ResizeAnchor)
    func present(_ frame: MacCPUUpload) -> Bool
    func teardown()
}

@MainActor
final class MacCPUFrames {
    private let sink: any MacCPUFrameSink
    private(set) var scale: Double
    private(set) var anchor: ResizeAnchor
    private(set) var alpha: Bool
    private var painted = false
    private var closed = false
    var target = CpuBootTarget(width: 0, height: 0)

    init(sink: any MacCPUFrameSink, alpha: Bool, scale: Double, anchor: ResizeAnchor) {
        self.sink = sink
        self.alpha = alpha
        self.scale = MacCPUFrameLayout.validScale(scale) ?? 1
        self.anchor = anchor
    }

    func setScale(_ value: Double) {
        guard !closed, let value = MacCPUFrameLayout.validScale(value), abs(scale - value) > Double.ulpOfOne else { return }
        scale = value
        sink.setScale(value)
    }

    func setAnchor(_ value: ResizeAnchor) {
        guard !closed, value != anchor else { return }
        anchor = value
        sink.setAnchor(value)
    }

    func setAlpha(_ value: Bool) {
        guard !closed, value != alpha else { return }
        alpha = value
        forget()
    }

    /// Whether the retained pixels describe the last completed paint.
    /// An unrepresentable resize leaves the previous snapshot intact.
    func begin(width: Int, height: Int) -> Bool? {
        guard !closed else { return nil }
        let w = max(1, min(MacCPUFrameLayout.maxDimension, width))
        let h = max(1, min(MacCPUFrameLayout.maxDimension, height))
        if w != target.width || h != target.height {
            guard MacCPUFrameLayout.frameLength(width: w, height: h) != nil else { return nil }
            target = CpuBootTarget(width: w, height: h)
            painted = false
        }
        return painted
    }

    /// nil denotes a required full upload. Empty damage keeps the existing
    /// layer contents, including after a paint with no visible changes.
    func present(_ damage: [[UInt32]]?) -> Bool {
        guard !closed, target.width > 0, target.height > 0, target.stride >= target.width * 4,
              target.pixels.count / target.stride >= target.height else { return false }
        painted = true
        if let damage, !damage.contains(where: { r in
            r.count == 4 && r[0] < min(r[2], UInt32(target.width)) && r[1] < min(r[3], UInt32(target.height))
        }) { return false }
        let sent = sink.present(MacCPUUpload(target: target, scale: scale, alpha: alpha))
        if !sent { forget() }
        return sent
    }

    func forget() { painted = false }
    var last: CpuBootTarget? { painted ? target : nil }

    func close() {
        if closed { return }
        closed = true
        painted = false
        sink.teardown()
    }

    isolated deinit { close() }
}

/// Unlike Linux startup, a macOS CPU window stays on the CPU. GPU-only
/// effects use their declared fallback and unsupported outlines or invalid
/// scenes leave the last good image displayed.
@MainActor
final class MacCPUWindow {
    private let painter: CpuPainter
    let frames: MacCPUFrames
    private var prepared: [[UInt32]]?
    private(set) var degraded = false
    private(set) var lastBlocker: NeedsGpu?

    init(frames: MacCPUFrames, threads: Int = CpuFirst.painterThreads) {
        self.frames = frames
        self.painter = CpuPainter(threads: threads)
    }

    func prepareFrame<State>(_ runtime: Runtime<State>) {
        runtime.installCpuTier(.softwareCpu)
        runtime.setCaptureHosted(false)
        painter.attachMasks(to: runtime.textSystem.glyphAtlas)
        painter.registerTracker(runtime.residentCacheTracker)
    }

    /// Keep native view changes in the same transaction as the final layer
    /// assignment. Painting happens outside the transaction.
    func paint(_ frame: RenderFrame, smoothing: FontSmoothing, compositor: Bool,
               atlasResets: Int, force: Bool) throws -> Bool {
        prepared = nil
        degraded = false
        lastBlocker = nil
        guard frame.width > 0, frame.height > 0, frame.width <= MacCPUFrameLayout.maxDimension,
              frame.height <= MacCPUFrameLayout.maxDimension,
              let kept = frames.begin(width: frame.width, height: frame.height) else {
            lastBlocker = .target
            return false
        }
        if !kept { painter.forget() }
        var scene = CpuBootScene(frame: frame, compositor: compositor, smoothing: smoothing, atlasResets: atlasResets)
        if frames.alpha { scene.lcd = false }
        let result: CpuBootPainted
        do {
            result = try painter.paint(scene, into: &frames.target)
        } catch let reason as NeedsGpu {
            lastBlocker = reason
            guard reason.isDegradable else { return false }
            do {
                result = try painter.paint(scene.degraded(), into: &frames.target)
                degraded = true
            } catch let blocker as NeedsGpu {
                lastBlocker = blocker
                return false
            }
        }
        prepared = force || !kept ? [[0, 0, UInt32(frame.width), UInt32(frame.height)]] : result.rects
        return true
    }

    var damage: [SIMD4<UInt32>]? {
        prepared?.map { SIMD4($0[0], $0[1], $0[2] - $0[0], $0[3] - $0[1]) }
    }

    func present() -> Bool {
        guard let prepared else { return false }
        self.prepared = nil
        return frames.present(prepared)
    }

    func trimUnused() { painter.trimUnused() }

    func giveBack(all: Bool) {
        painter.giveBack(all: all)
        if all {
            frames.forget()
            frames.target = CpuBootTarget(width: 0, height: 0)
        }
    }

    func close() {
        painter.registerTracker(nil)
        frames.close()
    }
}
#endif
