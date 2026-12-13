#if os(Windows) || os(Linux)
import CRuneGL
import Foundation

/// Snapshot only geometry. A warm draw must never wait on video fences,
/// sample an application's image atlas or run a compositor callback.
struct GPUWarmFrame: Sendable {
    let width: Int
    let height: Int
    let srgb: Bool
    private let source: [RenderInstance]

    init(_ frame: RenderFrame) {
        width = frame.width
        height = frame.height
        srgb = frame.srgbBlend
        source = frame.instances
    }

    func scrubbed() -> RenderFrame {
        let draws = source.map { original -> RenderInstance in
            var draw = original
            switch draw.params.y {
            case KIND_IMAGE:
                draw.params.y = KIND_RECT
            case KIND_EFFECT:
                draw.params.y = KIND_RECT
                draw.fill = SIMD4(0, 0, 0, draw.fill.w)
                draw.border = .zero
                // Opaque effect payload words may be NaNs as Float.
                draw.uv = .zero
            case KIND_GLYPH:
                draw.params.z = 0
                // Direct outline references are private to the text system.
                draw.radii.w = 0
            default: break
            }
            return draw
        }
        return RenderFrame(width: width, height: height, srgbBlend: srgb, clearColor: .zero,
                           glyphGeneration: 0, imageRevision: 0, instances: draws)
    }
}

/// The window may have resized or scrolled during device creation. Read
/// the newest geometry only after compiling the native frame program.
final class LatestGPUWarmFrame: @unchecked Sendable {
    private let lock = NSLock()
    private var frame: GPUWarmFrame?

    func offer(_ next: RenderFrame) {
        let previous = lock.withLock {
            let old = frame
            frame = GPUWarmFrame(next)
            return old
        }
        withExtendedLifetime(previous) {}
    }

    func take() -> GPUWarmFrame? {
        lock.withLock {
            defer { frame = nil }
            return frame
        }
    }
}

extension PortableGLRenderer {
    /// Compile programs, allocate production staging and layer textures,
    /// then wait for the offscreen batch before moving the context.
    func warmWindowFrame(_ snapshot: GPUWarmFrame, cancelled: () -> Bool = { false }) throws {
        let frame = snapshot.scrubbed()
        // A surface-only scene has no Rune geometry or layer allocations
        // to prepare. Its external textures arrive on the window thread.
        guard !frame.instances.isEmpty else { return }
        guard let handle else { throw RenderError("Warm frame needs a current GL renderer") }
        defer { finishWarmFrame() }
        prepareWindowPipelines(frame, cancelled: cancelled)
        guard !cancelled() else { return }
        try withTemporaryFramebuffer(width: frame.width, height: frame.height) { _, _ in
            try draw(frame)
            guard let fence = rune_gl_submit_fence(handle) else {
                throw RenderError("Cannot submit the GL warm frame")
            }
            defer { rune_gl_surface_fence_free(handle, fence) }
            guard rune_gl_surface_wait(handle, fence, 1) == 1 else {
                throw RenderError("Waiting for the GL warm frame failed")
            }
        }
        LaunchMarks.mark("gpu.window.warmed")
    }
}
#endif
