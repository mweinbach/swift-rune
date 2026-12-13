import Foundation

/// The CPU renderer is an explicit opt-in. A user compositor still needs a GL
/// device, and one failed first submission must not retry GDI every frame.
internal enum OverlayBackendChoice: Equatable {
    case gpu, windowsCpuLayered, gpuCompositorOverride, gpuAfterLayeredFailure, gpuPlatformUnsupported

    static func select(windows: Bool, requested: RendererKind, hasCompositor: Bool,
                       layeredFailed: Bool = false) -> Self {
        guard requested == .cpu else { return .gpu }
        guard windows else { return .gpuPlatformUnsupported }
        if hasCompositor { return .gpuCompositorOverride }
        if layeredFailed { return .gpuAfterLayeredFailure }
        return .windowsCpuLayered
    }

    var rendererKind: RendererKind { self == .windowsCpuLayered ? .cpu : .gpu }
}

extension Win32LayeredOverlay {
    /// Returns nil when the retained pixels, dimensions and fade are unchanged.
    static func layeredUpdate(origin: (Int32, Int32), size: (UInt32, UInt32), alpha: UInt8,
                              full: Bool, rects: [[UInt32]]) -> LayeredUpdate? {
        guard size.0 > 0, size.1 > 0, !exceedsDibLimit(size) else { return nil }
        let dirty = full ? nil : dirtyBounds(rects, size: size)
        guard full || dirty != nil else { return nil }
        return LayeredUpdate(dst: origin, size: (Int32(size.0), Int32(size.1)),
                             blend: .perPixel(alpha: alpha), dirty: dirty)
    }
}

/// A CPU overlay can stay on screen through an unpaintable frame, but it
/// cannot reveal an empty window when frame one requires exact GPU rendering.
internal enum LayeredOverlayResult: Equatable {
    case presented(degraded: NeedsGpu?, newlyLogged: Bool)
    case unchanged(degraded: NeedsGpu?)
    case heldPreviousFrame(reason: NeedsGpu, newlyLogged: Bool)
    case firstFrameUnavailable(NeedsGpu)
    case failed(initial: Bool)
}

internal final class LayeredOverlayPainter {
    typealias Update = Win32LayeredOverlay.LayeredUpdate
    typealias Present = (_ update: Update, _ pixels: CpuBootTarget?) -> Bool
    let painter: CpuPainter
    private(set) var target = CpuBootTarget(width: 0, height: 0)
    private(set) var hasPresented = false
    private(set) var lastAlpha: UInt8 = 255
    private(set) var activeDegraded: NeedsGpu?
    private var lastSize: (UInt32, UInt32)?
    private var requiresFull = true
    private var logged: Set<String> = []

    init(threads: Int = 4) { painter = CpuPainter(threads: min(4, max(1, threads))) }

    var surfaceDescription: String {
        activeDegraded.map { "CpuPainter (Win32 layered, degraded: \($0.name))" }
            ?? "CpuPainter (Win32 layered, ULW_ALPHA)"
    }

    func invalidateFull() { requiresFull = true }

    func hide() {
        lastSize = nil
        lastAlpha = 255
        requiresFull = true
        target = CpuBootTarget(width: 0, height: 0)
        painter.forget()
    }

    private func note(_ reason: NeedsGpu) -> Bool {
        return logged.insert(reason.name).inserted
    }

    // Pure fades use the current native DIB, without repainting or uploading.
    func fade(origin: (Int32, Int32), alpha: UInt8, present: Present) -> Bool {
        guard let lastSize, alpha != lastAlpha || requiresFull else { return true }
        guard let update = Win32LayeredOverlay.layeredUpdate(origin: origin, size: lastSize, alpha: alpha,
                                                             full: true, rects: []),
              present(update, nil) else { return false }
        lastAlpha = alpha
        requiresFull = false
        return true
    }

    func paint(_ scene: CpuBootScene, origin: (Int32, Int32), alpha: UInt8,
               force: Bool = false, didPaint: (CpuBootTarget) -> Void = { _ in },
               present: Present) -> LayeredOverlayResult {
        let (width, height) = scene.size
        guard width > 0, height > 0, width <= Int(Win32LayeredOverlay.maxLayeredDim),
              height <= Int(Win32LayeredOverlay.maxLayeredDim),
              width * height * 4 <= Win32LayeredOverlay.maxLayeredBytes else {
            return .failed(initial: !hasPresented)
        }
        let size = (UInt32(width), UInt32(height))
        if target.width != width || target.height != height {
            target = CpuBootTarget(width: width, height: height)
            painter.forget()
            requiresFull = true
        }
        var degraded: NeedsGpu?
        let painted: CpuBootPainted
        do {
            do {
                painted = try painter.paint(scene, into: &target)
            } catch let why as NeedsGpu where why.isDegradable {
                painted = try painter.paint(scene.degraded(), into: &target)
                degraded = why
            }
        } catch let why as NeedsGpu {
            return hasPresented ? .heldPreviousFrame(reason: why, newlyLogged: note(why))
                : .firstFrameUnavailable(why)
        } catch {
            return .failed(initial: !hasPresented)
        }
        didPaint(target)
        activeDegraded = degraded
        let full = requiresFull || force || lastSize.map { $0 != size } != false || lastAlpha != alpha
        // A CPU scroll blit also moves retained pixels outside the rasterized
        // strips. Publish its destination to the separate native DIB.
        let dirty = painted.rects
        guard let update = Win32LayeredOverlay.layeredUpdate(origin: origin, size: size,
                alpha: alpha, full: full, rects: dirty) else { return .unchanged(degraded: degraded) }
        guard present(update, target) else {
            requiresFull = true
            return .failed(initial: !hasPresented)
        }
        lastSize = size
        lastAlpha = alpha
        hasPresented = true
        requiresFull = false
        return .presented(degraded: degraded, newlyLogged: degraded.map(note) ?? false)
    }

    func paint<State>(_ frame: RenderFrame, runtime: Runtime<State>, origin: (Int32, Int32),
                      alpha: UInt8, present: Present) -> LayeredOverlayResult {
        var scene = CpuBootScene(frame: frame, lcd: false, smoothing: runtime.fontSmoothing,
                                 atlasResets: Int(clamping: runtime.textSystem.glyphAtlas.resets))
        scene.clear = .zero
        let result = paint(scene, origin: origin, alpha: alpha, force: runtime.hasPendingAfterPresented) { target in
            runtime.cpuPaintOwners?.painted()
            let requests = runtime.takeFrameCaptures()
            if !requests.isEmpty {
                FrameCapture.captureCPUBufferData(target.pixels,
                    size: (UInt32(target.width), UInt32(target.height)), stride: target.stride,
                    scale: runtime.pixelScale, requests: requests) { id, result in
                    runtime.answerCapturedData(id: id, result: result)
                }
            }
        } present: { update, target in
            guard present(update, target) else { return false }
            runtime.cpuPaintOwners?.didPresent()
            if let rect = update.dirty { runtime.recordPresentedDamageBounds([rect.map { UInt32(clamping: $0) }]) }
            else { runtime.recordPresentedDamage(nil) }
            return true
        }
        if case .presented = result { runtime.fulfillPendingSubtreeCaptures() }
        return result
    }
}
