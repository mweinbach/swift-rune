#if canImport(CRuneGL)
import CRuneGL

extension Runtime {
    /// Read only the requested rectangles after the compositor and before
    /// swap. Use the active renderer's context on EGL, including embedders
    /// that supply a non-default framebuffer.
    func capturePresentedGL(_ frame: RenderFrame, resolve: RuneGLResolve) {
        guard hasPendingFrameCaptures else { return }
        let scale = pixelScale
        let size = (UInt32(clamping: frame.width), UInt32(clamping: frame.height))
        var previous: (SIMD4<UInt32>, FramePixels)?
        for request in takeFrameCaptures() {
            let result = FrameCapture.cropRect(request.rect, scale: scale, size: size).flatMap { box
                -> Result<FramePixels, CaptureError> in
                if let previous, previous.0 == box { return .success(previous.1) }
                guard let height = Int32(exactly: frame.height), Int32(exactly: frame.width) != nil,
                      let n = pixelsRGBAByteLen(box.z, box.w) else { return .failure(.unsupportedFormat) }
                var bytes = [UInt8](repeating: 0, count: n)
                let read = bytes.withUnsafeMutableBufferPointer {
                    rune_gl_window_snapshot(resolve, Int32(box.x), Int32(box.y), Int32(box.z), Int32(box.w),
                                            height, $0.baseAddress, $0.count)
                }
                guard read != 0 else { return .failure(.failed("could not read the GL window framebuffer")) }
                let pixels = FramePixels(width: box.z, height: box.w, scale: scale, rgba: bytes)
                previous = (box, pixels)
                return .success(pixels)
            }
            answerCapturedData(id: request.id, result: result.flatMap { $0.data(for: request.kind) })
        }
        if hasCaptureAnswers { waker.wake() }
    }
}
#endif
