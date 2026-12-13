#if canImport(CRuneGL)
import CRuneGL

/// Context-owned PBO pair. A command fence guarantees both reads have
/// completed before mapping. Only a new check, two completed frames, or a
/// renderer teardown can force a wait.
final class GLLoopPixelCheck {
    let monitor: LoopPixelMonitor
    private var pass: OpaquePointer?
    private var kept: OpaquePointer?
    private var whole: OpaquePointer?
    private var pending: (fence: UnsafeMutableRawPointer, age: Int, rects: [SIMD4<UInt32>])?
    private var width = 0
    private var height = 0

    init(_ monitor: LoopPixelMonitor) { self.monitor = monitor }

    func arm(handle: OpaquePointer, resolver: @escaping RuneGLResolve, width: Int, height: Int) -> Bool {
        resolve(handle: handle)
        guard let w = Int32(exactly: width), let h = Int32(exactly: height),
              width > 0, height > 0, width <= Int.max / 4 / height else { return false }
        if pass == nil { pass = rune_gl_pass_open(resolver, nil, 0) }
        guard let pass else { return false }
        if self.width != width || self.height != height {
            discardSlots(current: true)
            self.width = width
            self.height = height
        }
        if kept == nil { kept = rune_gl_readback_open(pass, w, h, RuneGLPassRGBA8, nil, 0) }
        if whole == nil { whole = rune_gl_readback_open(pass, w, h, RuneGLPassRGBA8, nil, 0) }
        guard let kept, let whole else {
            discardSlots(current: true)
            return false
        }
        rune_gl_loop_check_arm(handle, pass, kept, whole, monitor.spoil ? 1 : 0)
        return true
    }

    func submitted(handle: OpaquePointer, rects: [SIMD4<Int32>], success: Bool) {
        let state = rune_gl_loop_check_end(handle)
        guard state != 0 else { return }
        guard state == 1, success, let fence = rune_gl_submit_fence(handle) else {
            discardSlots(current: true)
            return
        }
        pending = (fence, 0, rects.map {
            SIMD4(UInt32(clamping: $0.x), UInt32(clamping: $0.y),
                  UInt32(clamping: Int64($0.z) - Int64($0.x)), UInt32(clamping: Int64($0.w) - Int64($0.y)))
        })
    }

    func frameEnded(handle: OpaquePointer) {
        pending?.age += 1
        if let pending, pending.age >= 2 { resolve(handle: handle) }
    }

    func resolve(handle: OpaquePointer) {
        guard let pending else { return }
        self.pending = nil
        defer { rune_gl_surface_fence_free(handle, pending.fence) }
        guard let pass, let kept, let whole, rune_gl_surface_wait(handle, pending.fence, 1) == 1 else {
            discardSlots(current: true)
            return
        }
        let count = width * height * 4
        let a = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 16)
        let b = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 16)
        defer { a.deallocate(); b.deallocate() }
        guard rune_gl_readback_take(pass, kept, a.baseAddress, count, nil, 0) != 0,
              rune_gl_readback_take(pass, whole, b.baseAddress, count, nil, 0) != 0,
              let difference = LoopPixelDifference.measure(
                kept: UnsafeRawBufferPointer(a), whole: UnsafeRawBufferPointer(b),
                width: width, height: height, rowBytes: width * 4
              ) else {
            discardSlots(current: true)
            return
        }
        monitor.record(difference, rects: pending.rects)
    }

    private func discardSlots(current: Bool) {
        if let kept { rune_gl_readback_close(current ? pass : nil, kept) }
        if let whole { rune_gl_readback_close(current ? pass : nil, whole) }
        kept = nil
        whole = nil
    }

    func release(current handle: OpaquePointer?) {
        if let handle { resolve(handle: handle) }
        pending = nil
        discardSlots(current: handle != nil)
        if let pass {
            if handle == nil { rune_gl_pass_abandon(pass) }
            else { rune_gl_pass_close(pass) }
        }
        pass = nil
    }

    deinit { release(current: nil) }
}
#endif
