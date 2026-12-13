import Foundation
import RuneRef

/// Pixel backing for a CPU-first browser window. Only damage crosses into page-owned ImageData.
final class WebCPUCanvas {
    private let painter = CpuPainter(threads: 1)
    private var target = CpuBootTarget(width: 0, height: 0)
    let transparent: Bool
    private(set) var rects: [[UInt32]] = []
    private var transfer: CpuBootUploadPlan?
    // 0...7 are always the ordinary damage rectangles. A host that
    // successfully self-copied a scroll can request the smaller set at 8...15.
    static let shiftedIndex = 8
    private var rasterUs: Double = 0
    private var paintUs: Double = 0
    private var fillUs: Double = 0
    private(set) var needsGPU = false
    private(set) var degraded = false
    private(set) var blockedOnGPU = false
    private(set) var lastNeedsGPU: NeedsGpu? = nil
    private var logMask = WebNeedsGpuLogMask()
    #if os(WASI)
    private(set) var browserSurfaces: [WebCanvasSurface] = []
    #endif

    init(glyphAtlas: GlyphAtlas? = nil, transparent: Bool = false) {
        self.transparent = transparent
        if let glyphAtlas { painter.attachMasks(to: glyphAtlas) }
    }

    func trim(_ effect: WindowRestMachine.Effect) -> Bool {
        switch effect {
        case .trimUnused:
            painter.trimUnused()
            return false
        case .giveBackUnused, .giveBackAll:
            return painter.giveBack(all: effect == .giveBackAll)
        }
    }

    /// Acquire before runtime paint so a CPU frame can reuse resident bitmaps.
    func registerTracker(_ tracker: ResidentLayerTracker?) {
        painter.registerTracker(tracker)
    }

    /// Swizzles one little-endian premultiplied BGRA word into straight RGBA for HTML Canvas 2D
    /// `ImageData` (`cpu_canvas.js::swizzlePremulWord`, #3026).
    static func swizzlePremultipliedBGRAWord(_ v: UInt32) -> UInt32 {
        let a = v >> 24
        if a == 255 {
            return (v & 0xff00_ff00) | ((v >> 16) & 0xff) | ((v & 0xff) << 16)
        }
        if a == 0 {
            return 0
        }
        let half = a >> 1
        let r = min(255, (((v >> 16) & 0xff) * 255 + half) / a)
        let g = min(255, (((v >> 8) & 0xff) * 255 + half) / a)
        let b = min(255, ((v & 0xff) * 255 + half) / a)
        return r | (g << 8) | (b << 16) | (a << 24)
    }

    /// An unsupported frame leaves the displayed pixels intact until the GPU is ready, or when
    /// `allowDegraded` is enabled and the reason is degradable (`#2611`), strips GPU-only features
    /// so CPU-first startup and fallback stay live.
    func paint(
        _ frame: RenderFrame,
        smoothing: FontSmoothing,
        compositor: Bool,
        force: Bool,
        fillNs: UInt64 = 0,
        allowDegraded: Bool = false,
        atlasResets: Int = 0,
        referenceCanvas: ((RenderFrame) -> RefScene)? = nil
    ) throws {
        if target.width != frame.width || target.height != frame.height {
            target = CpuBootTarget(width: frame.width, height: frame.height)
            painter.forget()
        } else if force {
            painter.forget()
        }
        rects.removeAll(keepingCapacity: true)
        transfer = nil
        rasterUs = 0
        paintUs = 0
        fillUs = Double(fillNs) / 1_000
        needsGPU = false
        degraded = false
        blockedOnGPU = false
        lastNeedsGPU = nil
        #if os(WASI)
        // These images live outside WASM memory and draw directly onto the
        // page canvas after the CPU backing is blitted. Restore the tiles
        // beneath both the old and next placements to prevent scroll ghosts.
        let hadExternal = !browserSurfaces.isEmpty
        browserSurfaces.removeAll(keepingCapacity: true)
        var backing = frame
        if !frame.surfaces.isEmpty {
            backing.surfaces.removeAll { draw in
                guard let source = draw.surface.currentFrame()?.source else { return false }
                switch source {
                case .webExternal, .webVideo:
                    if let item = WebCanvasSurface(draw) { browserSurfaces.append(item) }
                    return true
                default: return false
                }
            }
        }
        if hadExternal || !browserSurfaces.isEmpty { painter.forget() }
        #else
        let backing = frame
        #endif
        // An explicitly selected CPU backend stays on Canvas 2D. Native
        // byte planes must be composited in painter order before the host
        // adds any DOM-owned images. GPU startup still defers these frames.
        if !backing.surfaces.isEmpty, let referenceCanvas {
            let start = RuneExecutionContext.hostUptime
            let layers = try NativeSurfaceReference.capture(backing.surfaces, srgbBlend: backing.srgbBlend)
            let rendered = try RuneRef.render(referenceCanvas(backing), surfaces: layers)
            painter.forget()
            target.pixels = PixelConversion.toBGRAPremul(rendered.rgba)
            rects = [[0, 0, UInt32(rendered.width), UInt32(rendered.height)]]
            rasterUs = max(0, RuneExecutionContext.hostUptime - start) * 1_000_000
            paintUs = rasterUs
            return
        }
        var scene = CpuBootScene(frame: backing, compositor: compositor, smoothing: smoothing, atlasResets: atlasResets)
        if transparent {
            scene.lcd = false
        }
        do {
            let result = try painter.paint(scene, into: &target)
            accept(result)
        } catch let reason as NeedsGpu {
            needsGPU = true
            lastNeedsGPU = reason
            _ = logMask.note(reason)
            if allowDegraded {
                switch WebMath.classifyCpuNeedsGpu(reason) {
                case .paintDegraded:
                    if let result = try? painter.paint(scene.degraded(), into: &target) {
                        accept(result)
                        degraded = true
                    } else {
                        blockedOnGPU = true
                    }
                case .holdPreviousFrame:
                    blockedOnGPU = true
                }
            } else {
                // The host disallowed degraded painting. Even if a fallback is
                // possible, no pixels were prepared for this submission.
                blockedOnGPU = true
            }
        }
    }

    /// Read the committed BGRA backing, including pixels reused from previous
    /// frames. Only dirty rectangles are sent to Canvas2D.
    func answerCaptures<State>(_ runtime: Runtime<State>) {
        guard !blockedOnGPU else { return }
        if runtime.hasPendingFrameCaptures {
            FrameCapture.captureCPUBufferData(target.pixels, size: (UInt32(target.width), UInt32(target.height)),
                stride: target.stride, scale: max(0.5, runtime.pixelScale),
                requests: runtime.takeFrameCaptures()) { id, data in
                runtime.answerCapturedData(id: id, result: data)
            }
        }
        if runtime.hasPendingSubtreeCaptures {
            runtime.fulfillPendingSubtreeCaptures(using: painter)
        }
    }

    private func accept(_ result: CpuBootPainted) {
        rects = result.rects
        rasterUs = Double(result.report.rasterNs) / 1_000
        paintUs = Double(result.report.totalNs) / 1_000
        if !transparent && result.scrolled != nil {
            transfer = painter.uploadPlan(result, size: (UInt32(target.width), UInt32(target.height)))
        }
    }

    /// The optional self-copy descriptor is separate from the original
    /// header so older pages and failed Canvas2D copies can use the full set.
    func writeBlit(reserve: (Int) -> UnsafeMutableRawPointer?) -> Int {
        guard let transfer, let blit = transfer.blit else { return 0 }
        let count = transfer.uploads.count
        let n = 28 + 16 * count
        guard count <= Self.shiftedIndex, let output = reserve(n) else { return 0 }
        let words = output.assumingMemoryBound(to: UInt32.self)
        words[0] = blit.srcX.littleEndian
        words[1] = blit.srcY.littleEndian
        words[2] = blit.dstX.littleEndian
        words[3] = blit.dstY.littleEndian
        words[4] = blit.width.littleEndian
        words[5] = blit.height.littleEndian
        words[6] = UInt32(count).littleEndian
        for (index, rect) in transfer.uploads.enumerated() {
            for side in 0..<4 { words[7 + index * 4 + side] = rect[side].littleEndian }
        }
        return n
    }

    /// Row-aligned dirty-rect slices clamped to the current framebuffer (`web_math::cpu_canvas::dirty_rect_row_slice`).
    func dirtyUploadSlices() -> [WebDirtyRectUpload] {
        guard target.width > 0, target.height > 0 else { return [] }
        let w = UInt32(target.width)
        let h = UInt32(target.height)
        return rects.compactMap { WebMath.dirtyRectRowSlice(canvasWidth: w, canvasHeight: h, rect: $0) }
    }

    // Width, height, rectangle count, deferred flag, paint/raster microseconds, exclusive pixel edges, fill microseconds.
    var byteCount: Int { 40 + rects.count * 16 }

    func writeHeader(to output: UnsafeMutableRawPointer) {
        let words = output.assumingMemoryBound(to: UInt32.self)
        words[0] = UInt32(target.width).littleEndian
        words[1] = UInt32(target.height).littleEndian
        words[2] = UInt32(rects.count).littleEndian
        words[3] = (needsGPU && !degraded) ? 1 : 0
        words[4] = UInt32(truncatingIfNeeded: paintUs.bitPattern).littleEndian
        words[5] = UInt32(paintUs.bitPattern >> 32).littleEndian
        words[6] = UInt32(truncatingIfNeeded: rasterUs.bitPattern).littleEndian
        words[7] = UInt32(rasterUs.bitPattern >> 32).littleEndian
        for (index, rect) in rects.enumerated() {
            for side in 0..<4 { words[8 + index * 4 + side] = rect[side].littleEndian }
        }
        words[8 + rects.count * 4] = UInt32(truncatingIfNeeded: fillUs.bitPattern).littleEndian
        words[9 + rects.count * 4] = UInt32(fillUs.bitPattern >> 32).littleEndian
    }

    /// Swizzle in bounded strips so even a full-viewport scene never retains a second frame in WASM memory.
    func copyRGBA(rect index: Int, row: Int, count: Int, reserve: (Int) -> UnsafeMutableRawPointer?) -> Int {
        let rect: [UInt32]
        guard row >= 0, count > 0 else { return 0 }
        if index >= Self.shiftedIndex {
            let ix = index - Self.shiftedIndex
            guard let transfer, transfer.blit != nil, transfer.uploads.indices.contains(ix) else { return 0 }
            rect = transfer.uploads[ix]
        } else {
            guard rects.indices.contains(index) else { return 0 }
            rect = rects[index]
        }
        let w = Int(rect[2] - rect[0]), h = Int(rect[3] - rect[1])
        guard w > 0, row < h, count <= h - row, count <= max(1, 16_384 / w) else { return 0 }
        let bytes = w * count * 4
        guard let output = reserve(bytes) else { return 0 }
        let out = output.assumingMemoryBound(to: UInt32.self)
        let stride = target.stride / 4
        let offset = (Int(rect[1]) + row) * stride + Int(rect[0])
        let unpremul = transparent
        target.pixels.withUnsafeBytes { source in
            for y in 0..<count {
                let line = (offset + y * stride) * 4
                if unpremul {
                    for x in 0..<w {
                        let bgra = UInt32(littleEndian: source.loadUnaligned(fromByteOffset: line + x * 4, as: UInt32.self))
                        out[y * w + x] = Self.swizzlePremultipliedBGRAWord(bgra).littleEndian
                    }
                } else {
                    for x in 0..<w {
                        let bgra = UInt32(littleEndian: source.loadUnaligned(fromByteOffset: line + x * 4, as: UInt32.self))
                        out[y * w + x] = ((bgra & 0xff00_ff00) | ((bgra >> 16) & 0xff) | ((bgra & 0xff) << 16)).littleEndian
                    }
                }
            }
        }
        return bytes
    }
}
