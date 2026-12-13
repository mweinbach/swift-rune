#if os(WASI)
/// A host service uses the reactor's shared transfer buffer only during
/// a synchronous exchange, after the frame packet has been consumed.
@MainActor
package enum RuneWebServiceBuffer {
    package static func write(_ count: Int, _ body: (UnsafeMutableRawBufferPointer) -> Void) -> Int {
        guard count > 0, let base = RuneWebReactor.reserve(count) else { return 0 }
        body(UnsafeMutableRawBufferPointer(start: base, count: count))
        return count
    }

    package static func read(_ count: Int) -> [UInt8]? {
        guard count > 0, count <= RuneWebReactor.capacity, let base = RuneWebReactor.buffer else { return nil }
        return Array(UnsafeRawBufferPointer(start: base, count: count))
    }

    package static func requestPaint() {
        RuneWebReactor.session?.requestPaint()
        WASIEventLoop.wake(after: 0)
    }
}
#endif
