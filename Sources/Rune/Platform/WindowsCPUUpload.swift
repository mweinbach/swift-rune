#if os(Windows)
import CRuneWin32
#endif

/// The compositor samples the visible rectangles. RAM synchronization
/// can copy fewer rows by moving an exact scroll in the retained DIB.
struct WindowsCPUUpload {
    /// The painter can successfully finish a turn with an unchanged front
    /// buffer. Only a real copy extends the idle resource retention deadline.
    enum Outcome: Int32 {
        case retry = -1, unavailable = 0, copied = 1, submitted = 2, unchanged = 3

        var accepted: Bool { rawValue > 0 }
        var blitted: Bool { self == .copied || self == .submitted }
    }

    private(set) var damage: [Int32] = []
    private(set) var strips: [Int32] = []
    private(set) var scroll: [Int32] = []

    mutating func prepare(visible: [[UInt32]], plan: CpuBootUploadPlan) {
        damage.removeAll(keepingCapacity: true)
        strips.removeAll(keepingCapacity: true)
        scroll.removeAll(keepingCapacity: true)
        for rect in visible where rect.count == 4 {
            for edge in rect { damage.append(Int32(clamping: edge)) }
        }
        guard let copy = plan.blit else { return }
        scroll.append(Int32(clamping: copy.srcX))
        scroll.append(Int32(clamping: copy.srcY))
        scroll.append(Int32(clamping: copy.dstX))
        scroll.append(Int32(clamping: copy.dstY))
        scroll.append(Int32(clamping: copy.width))
        scroll.append(Int32(clamping: copy.height))
        for rect in plan.uploads where rect.count == 4 {
            for edge in rect { strips.append(Int32(clamping: edge)) }
        }
    }

    #if os(Windows)
    func present(_ target: CpuBootTarget, to window: OpaquePointer, full: Bool, allowAsync: Bool) -> Int32 {
        target.pixels.withUnsafeBufferPointer { pixels in
            damage.withUnsafeBufferPointer { rects in
                scroll.withUnsafeBufferPointer { copy in
                    strips.withUnsafeBufferPointer { dirty in
                        let updates = copy.isEmpty ? rects : dirty
                        return rune_win_cpu_submit(
                            window, pixels.baseAddress, pixels.count, Int32(target.width), Int32(target.height),
                            Int32(target.stride), rects.baseAddress, Int32(rects.count / 4), full ? 1 : 0,
                            copy.isEmpty ? nil : copy.baseAddress, updates.baseAddress, Int32(updates.count / 4),
                            allowAsync ? 1 : 0)
                    }
                }
            }
        }
    }
    #endif
}
