import Foundation
import RuneMotion

// MARK: - Isolated element-subtree capture (`ed5a47449` + `e42bc2609`)
//
// Upstream `runtime/paint/build/subtree.rs` re-runs the paint walk over the keyed node's subtree
// with an isolated parent inheritance (no ancestor clip, fade, opacity, blur, cache, or turn) and
// translates the stream to (0, 0). Swift's paint walk lives in one large pass, so the Swift port
// paints the mounted element subtree in a scratch runtime that borrows this window's text system,
// display configuration and runtime id (like `prepareText`), sized to the element's presented
// rect, over a transparent ground. The live frame's instances, hit regions and caches are never
// touched. Live-only state of the captured nodes (hover/press springs, scroll offsets, running
// animations) restarts at rest in the snapshot.

/// Maximum width or height (device pixels) of one isolated subtree capture (`MAX_CAPTURE_DIM`).
public let MAX_SUBTREE_CAPTURE_DIM: UInt32 = 16_384
/// Maximum raw RGBA byte budget (256 MiB) of one isolated subtree capture (`MAX_CAPTURE_BYTES`).
public let MAX_SUBTREE_CAPTURE_BYTES: UInt64 = 256 * 1024 * 1024

/// Why an isolated subtree capture failed (upstream `Err(String)`).
public struct SubtreeCaptureError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

extension Runtime {
    /// Captures the isolated element subtree named `key` from the last built frame into
    /// straight-alpha sRGB `Pixels` at this runtime's physical scale
    /// (`Runtime::capture_subtree_pixels`).
    ///
    /// Only the element named `key` and its descendants are rendered, translated so the element's
    /// top-left sits at `(0, 0)` over a transparent background. Surrounding siblings, ancestor
    /// backgrounds, ancestor clips, ancestor opacity, and overlapping overlays outside the subtree
    /// are excluded.
    ///
    /// Fails if no frame has been built yet, `key` is not mounted, has zero physical size,
    /// exceeds the capture size limit, or requires non-CPU-rasterizable features.
    public func captureSubtreePixels(_ key: String) -> Result<Pixels, SubtreeCaptureError> {
        captureSubtreePixels(key, painter: nil)
    }

    internal func captureSubtreePixels(_ key: String, painter: CpuPainter?) -> Result<Pixels, SubtreeCaptureError> {
        switch prepareSubtreeCapture(key) {
        case .failure(let e):
            return .failure(e)
        case .success(let frame):
            switch CapturePainting.paint(frame, clear: .zero, painter: painter) {
            case .failure(let why):
                return .failure(SubtreeCaptureError("subtree \"\(key)\" requires GPU rendering (\(why))"))
            case .success(let target):
                let region = SIMD4<UInt32>(0, 0, UInt32(target.width), UInt32(target.height))
                switch FrameCapture.decodeRegionToStraightRGBA(target.pixels, rowBytes: target.stride, region: region, format: .bgra8Unorm) {
                case .success(let rgba):
                    return .success(Pixels.fromRGBA(width: region.z, height: region.w, rgba: rgba))
                case .failure(let e):
                    return .failure(SubtreeCaptureError("subtree \"\(key)\" readback failed: \(e)"))
                }
            }
        }
    }

    /// Builds the isolated, origin-translated paint stream for the live mounted element named
    /// `key` (`RuntimeCore::prepare_subtree_capture`), as a transparent `RenderFrame` sized to the
    /// element's presented rect in device pixels.
    internal func prepareSubtreeCapture(_ key: String) -> Result<RenderFrame, SubtreeCaptureError> {
        guard paintCount > 0, !flatNodes.isEmpty else {
            return .failure(SubtreeCaptureError("frame has not been built yet; call Runtime.renderFrame(at:) before capturing"))
        }
        guard let idx = flatNodes.lastIndex(where: { $0.key == key || $0.el.keyId == key }) else {
            return .failure(SubtreeCaptureError("no mounted element with key \"\(key)\""))
        }
        let node = flatNodes[idx]
        let rect = presentedRectByPath[node.path] ?? node.targetRect
        let scale = max(pixelScale, 0.5)
        let x0 = (rect.left * scale).rounded(.down), y0 = (rect.top * scale).rounded(.down)
        let x1 = (max(rect.right, rect.left) * scale).rounded(.up), y1 = (max(rect.bottom, rect.top) * scale).rounded(.up)
        let wf = max(x1 - x0, 0), hf = max(y1 - y0, 0)
        guard wf.isFinite, hf.isFinite, wf >= 1, hf >= 1 else {
            return .failure(SubtreeCaptureError("element \"\(key)\" has zero size"))
        }
        let wPx = UInt32(wf), hPx = UInt32(hf)
        if wPx > MAX_SUBTREE_CAPTURE_DIM || hPx > MAX_SUBTREE_CAPTURE_DIM
            || UInt64(wPx) * UInt64(hPx) * 4 > MAX_SUBTREE_CAPTURE_BYTES {
            return .failure(SubtreeCaptureError("element \"\(key)\" (\(wPx)x\(hPx)) exceeds capture size limit"))
        }
        // Logical size covering the whole device-pixel box, so the scratch frame is exactly wPx x hPx.
        let size = Vec2(Float(wPx) / scale, Float(hPx) / scale)
        let elW = max(rect.right - rect.left, 0), elH = max(rect.bottom - rect.top, 0)
        var isolated = node.el
        isolated.layout.isAbsolute = true
        isolated.layout.pinLeft = rect.left - x0 / scale
        isolated.layout.pinTop = rect.top - y0 / scale
        isolated.layout.pinRight = nil
        isolated.layout.pinBottom = nil
        isolated.layout.margin = .all(0)
        isolated.layout.width = .points(elW)
        isolated.layout.height = .points(elH)
        isolated.layout.minWidth = .auto
        isolated.layout.minHeight = .auto
        isolated.layout.maxWidth = .auto
        isolated.layout.maxHeight = .auto
        isolated.layout.flexGrow = 0
        isolated.layout.flexShrink = 0
        var root: El<State> = el()
        root.layout.width = .points(size.x)
        root.layout.height = .points(size.y)
        root.children = [isolated]
        let view: ViewFn = { _, _ in root }

        // A fresh runtime id keeps the scratch frame from draining this runtime's capture queue.
        let scratch = Runtime(state: state, viewport: size, pixelScale: pixelScale, systemDark: systemDark,
                              reducedMotion: reducedMotion, textSystem: textSystem, waker: Waker(), onKey: nil,
                              runtimeId: RuntimeIdScope.nextId(), view: view)
        scratch.copyTextDisplayConfiguration(from: self)
        scratch.srgbBlend = srgbBlend
        scratch.fontSmoothing = fontSmoothing
        var frame = scratch.renderFrame(at: currentTime)
        frame.clearColor = .zero
        // Rounding of the scratch viewport may disagree by a pixel; keep the requested box.
        frame.width = Int(wPx)
        frame.height = Int(hPx)
        return .success(frame)
    }
}

extension CpuPainter {
    /// Captures the isolated element subtree named `key` from `runtime` into straight-alpha sRGB
    /// `Pixels` at the runtime's physical scale, using this painter without disturbing the retained
    /// window buffer it paints (`CpuPainter::capture_subtree`).
    public func captureSubtree<State>(_ runtime: Runtime<State>, key: String) -> Result<Pixels, SubtreeCaptureError> {
        runtime.captureSubtreePixels(key, painter: CpuPainter(threads: 1))
    }
}

extension Tx {
    /// Captures the isolated element subtree named `key` from the next painted frame into
    /// straight-alpha sRGB `Pixels` at the window's physical scale (`Tx::capture_subtree`).
    ///
    /// Only the element named `key` and its descendants are rendered, translated so the element's
    /// top-left sits at `(0, 0)` over a transparent background. `onResult` runs on a subsequent
    /// frame with the pixels, or an error when `key` is not mounted, has zero size, or cannot be
    /// captured.
    public mutating func captureSubtree<S>(
        _ key: String,
        _ onResult: @escaping (_ state: inout S, _ result: Result<Pixels, SubtreeCaptureError>, _ tx: inout Tx) -> Void
    ) {
        let invoke: CaptureRegistry.SubtreeCallback = { box, result, tx in
            guard var typed = box as? S else { return false }
            onResult(&typed, result, &tx)
            box = typed
            return true
        }
        CaptureRegistry.enqueue(.subtree(key: key, invoke: invoke), into: &self)
    }
}
