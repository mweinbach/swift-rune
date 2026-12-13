/// Surface setup spans enclose construction of the renderer for a native
/// window. A failed construction leaves a begin mark without a ready mark.
enum WindowRendererLaunch {
    static func build<Device>(_ make: () throws -> Device, shader: (Device) -> String) rethrows -> Device {
        LaunchMarks.mark("gpu.surface")
        LaunchMarks.mark("renderer.begin")
        let device = try make()
        LaunchMarks.note("uber", shader(device))
        LaunchMarks.mark("renderer.ready")
        return device
    }
}

#if canImport(CRuneGL) && (os(Linux) || os(Windows))
extension PortableGLRenderer {
    /// Non-Metal desktop windows wait only for their first GPU frame.
    /// Completion makes the initial pixels safe for a retained-window reveal.
    func finishFirstWindowFrame() {
        guard !gpuTracker.isLost, let entry = resolver("glFinish") else { return }
        let finish = unsafeBitCast(entry, to: (@convention(c) () -> Void).self)
        finish()
        if !gpuTracker.isLost { LaunchMarks.mark("frame.first.gpu_done") }
    }
}
#endif
