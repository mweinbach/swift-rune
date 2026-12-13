import Foundation
import RuneMotion

// MARK: - Isolated element-subtree capture (`ed5a47449` + `e42bc2609`)
//
// Upstream `runtime/paint/build/subtree.rs` re-runs the paint walk over the keyed node's subtree
// with an isolated parent inheritance (no ancestor clip, fade, opacity, blur, cache, or turn) and
// translates the stream to (0, 0). IsolatedPaint shares this walk with scaled compositors.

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
            switch CapturePainting.paint(frame, clear: .zero, smoothing: fontSmoothing, painter: painter) {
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
        isolatedPaint(key: key, at: pixelScale, native: true).map(\.frame)
    }
}

extension CpuPainter {
    /// Captures the isolated element subtree named `key` from `runtime` into straight-alpha sRGB
    /// `Pixels` at the runtime's physical scale, using this painter without disturbing the retained
    /// window buffer it paints (`CpuPainter::capture_subtree`).
    public func captureSubtree<State>(_ runtime: Runtime<State>, key: String) -> Result<Pixels, SubtreeCaptureError> {
        runtime.captureSubtreePixels(key, painter: self)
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

    /// Deliver the result with checked state access for reusable components.
    /// The capture uses the same queue and next-frame timing as the typed callback.
    public mutating func captureSubtreeErased(
        _ key: String,
        _ onResult: @escaping (inout StateAccess, Result<Pixels, SubtreeCaptureError>, inout Tx) -> Void
    ) {
        CaptureRegistry.enqueue(.subtree(key: key) { state, result, tx in
            StateAccess.erased(&state) { onResult(&$0, result, &tx) }
            return true
        }, into: &self)
    }
}
