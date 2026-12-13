#if canImport(CRuneGL) && !canImport(Metal)
import Foundation
import CRuneGL

/// A GPU handle does not keep the OpenGL context alive. Unlike a Metal
/// command queue, a GL context can only be used on its owning thread, and
/// a render callback may be nested inside a different window's callback.
final class OpenGLDeviceAccess {
    private static let name = "Rune.OpenGLDeviceAccess"
    let lease: GpuLease
    let handle: GpuHandle
    let resolve: OpenGLCompositorTarget.ProcResolver

    init(_ renderer: PortableGLRenderer) {
        lease = GpuLease(tracker: renderer.gpuTracker)
        handle = GpuHandle(lease: lease, tracker: renderer.gpuTracker, key: renderer.compositorDeviceKey,
                           limits: renderer.gpuLimits)
        resolve = renderer.resolver
    }

    static var current: OpenGLDeviceAccess? {
        Thread.current.threadDictionary[name] as? OpenGLDeviceAccess
    }

    func perform<R>(_ body: () throws -> R) rethrows -> R {
        let thread = Thread.current.threadDictionary
        let previous = Self.current
        thread[Self.name] = self
        defer {
            if let previous { thread[Self.name] = previous }
            else { thread.removeObject(forKey: Self.name) }
        }
        return try body()
    }
}
#endif
