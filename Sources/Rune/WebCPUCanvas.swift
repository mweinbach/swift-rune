import Foundation

/// Pixel backing for a CPU-first browser window. Only damage crosses into page-owned ImageData.
final class WebCPUCanvas {
    private let painter = CpuPainter(threads: 1)
    private var target = CpuBootTarget(width: 0, height: 0)
    let transparent: Bool
    private(set) var rects: [[UInt32]] = []
    private var rasterUs: Double = 0
    private var paintUs: Double = 0
    private var fillUs: Double = 0
    private(set) var needsGPU = false
    private(set) var degraded = false
    private(set) var blockedOnGPU = false
    private(set) var lastNeedsGPU: NeedsGpu? = nil
    private var logMask = WebNeedsGpuLogMask()

    init(glyphAtlas: GlyphAtlas? = nil, transparent: Bool = false) {
        self.transparent = transparent
        if let glyphAtlas { painter.attachMasks(to: glyphAtlas) }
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
        allowDegraded: Bool = false
    ) throws {
        if target.width != frame.width || target.height != frame.height {
            target = CpuBootTarget(width: frame.width, height: frame.height)
            painter.forget()
        } else if force {
            painter.forget()
        }
        rects.removeAll(keepingCapacity: true)
        rasterUs = 0
        paintUs = 0
        fillUs = Double(fillNs) / 1_000
        needsGPU = false
        degraded = false
        blockedOnGPU = false
        lastNeedsGPU = nil
        var scene = CpuBootScene(frame: frame, compositor: compositor, smoothing: smoothing)
        if transparent {
            scene.lcd = false
        }
        do {
            let result = try painter.paint(scene, into: &target)
            rects = result.rects
            rasterUs = Double(result.report.rasterNs) / 1_000
            paintUs = Double(result.report.totalNs) / 1_000
        } catch let reason as NeedsGpu {
            needsGPU = true
            lastNeedsGPU = reason
            _ = logMask.note(reason)
            if allowDegraded {
                switch WebMath.classifyCpuNeedsGpu(reason) {
                case .paintDegraded:
                    var fallback = frame
                    fallback.srgbBlend = true
                    fallback.surfaces = []
                    fallback.instances = Self.degradeInstances(frame.instances)
                    var degradedScene = CpuBootScene(frame: fallback, compositor: false, smoothing: smoothing)
                    if transparent {
                        degradedScene.lcd = false
                    }
                    if let result = try? painter.paint(degradedScene, into: &target) {
                        rects = result.rects
                        rasterUs = Double(result.report.rasterNs) / 1_000
                        paintUs = Double(result.report.totalNs) / 1_000
                        degraded = true
                    } else {
                        blockedOnGPU = true
                    }
                case .holdPreviousFrame:
                    blockedOnGPU = true
                }
            } else {
                blockedOnGPU = !reason.isDegradable
            }
        }
    }

    /// Strips GPU-only modifiers (effects, backdrop blur, layer blur/rotation) for degraded CPU fallback (`#2611`).
    private static func degradeInstances(_ instances: [RenderInstance]) -> [RenderInstance] {
        var out: [RenderInstance] = []
        out.reserveCapacity(instances.count)
        for var inst in instances {
            let kind = inst.params.y
            if kind == KIND_EFFECT || kind == KIND_BACKDROP_BLUR {
                continue
            }
            if kind == KIND_LAYER {
                // Drop layer blur (`params.z`) and layer rotation (`border.y`) while preserving opacity/clip scope.
                inst.params.z = 0
                inst.border.y = 0
            }
            out.append(inst)
        }
        return out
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
        guard rects.indices.contains(index), row >= 0, count > 0 else { return 0 }
        let rect = rects[index]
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
