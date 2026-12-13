#if canImport(CRuneGL)
import CRuneGL
import Foundation

/// Only the render thread issues GL commands. The completion receiver can
/// read a coherent sample once its fence signals, then return that pair.
/// Running out of slots omits timing without delaying the video frame.
internal final class OpenGLSurfaceTimer: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: OpaquePointer?
    private var free = (UInt32(1) << RuneGLSurfaceTimingSlots) - 1
    private var recording: Int32?

    final class Sample: Sendable {
        fileprivate let timer: OpenGLSurfaceTimer
        fileprivate let index: Int32

        fileprivate init(timer: OpenGLSurfaceTimer, index: Int32) {
            self.timer = timer
            self.index = index
        }

        /// Read after the submission fence, before invoking any observers.
        func interval() -> (start: Double, end: Double)? {
            timer.lock.withLock {
                var a: UInt64 = 0, b: UInt64 = 0
                guard let handle = timer.handle,
                      rune_gl_surface_timer_result(handle, index, &a, &b) != 0 else { return nil }
                return (Double(a) * 1e-9, Double(b) * 1e-9)
            }
        }

        deinit { timer.lock.withLock { timer.free |= 1 << index } }
    }

    init?(resolve: RuneGLPlaneResolve) {
        guard let handle = rune_gl_surface_timer_create(resolve) else { return nil }
        self.handle = handle
    }

    func begin(observed: Bool) {
        lock.withLock {
            if let recording {
                // A second prepare can replace a pass that was never submitted.
                free |= 1 << recording
                self.recording = nil
            }
            guard observed, let handle, free != 0 else { return }
            let index = Int32(free.trailingZeroBitCount)
            free &= ~(1 << index)
            recording = index
            rune_gl_surface_timer_begin(handle, index)
        }
    }

    func end() -> Sample? {
        lock.withLock {
            guard let handle, let index = recording else { return nil }
            recording = nil
            rune_gl_surface_timer_end(handle, index)
            return Sample(timer: self, index: index)
        }
    }

    func close(contextLost: Bool = false) {
        lock.withLock {
            guard let handle else { return }
            self.handle = nil
            rune_gl_surface_timer_destroy(handle, contextLost ? 1 : 0)
        }
    }

    deinit { close(contextLost: true) }
}
#endif
