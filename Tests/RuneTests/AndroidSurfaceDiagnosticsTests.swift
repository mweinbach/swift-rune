import Foundation
import Testing
@testable import Rune

@Suite("Android surface recovery diagnostics")
struct AndroidSurfaceDiagnosticsTests {
    @Test func unavailableAlphaAndRejectedReconfigurationKeepTheLastGoodTarget() throws {
        final class Log: @unchecked Sendable {
            let lock = NSLock()
            var items: [Diagnostic] = []
            func append(_ item: Diagnostic) { lock.withLock { items.append(item) } }
            var snapshot: [Diagnostic] { lock.withLock { items } }
        }
        let messages = Log()
        let tap = tapDiagnostics { item in
            guard item.subsystem == .surface, item.message.hasPrefix("android surface") else { return }
            messages.append(item)
        }
        defer { tap.cancel() }
        let host = AndroidHostCoordinator()
        host.attachConfigure = { _ in .failure(AndroidSurfaceError("probe-attach")) }
        host.handle(.surfaceCreated(widthPx: 40, heightPx: 20, scale: 1, dark: false))
        #expect(!host.surface.isAttached)
        #expect(messages.snapshot.contains {
            $0.severity == .error && $0.code == .surfaceUnavailable && $0.message.hasSuffix("probe-attach")
        })
        let target = AndroidSharedSurface(backend: .vulkan, supportedTranslucentAlpha: nil)
        _ = try target.attach(viewport: Vec2(40, 30), scale: 2, srgbBlend: true, transparent: true).get()
        #expect(target.requestedTransparent)
        #expect(!target.effectiveTransparent)
        #expect(messages.snapshot.contains { $0.severity == .degraded && $0.code == .surfaceTransparencyUnavailable })
        let original = target.config
        let applied = target.resize(viewport: Vec2(90, 45), scale: 2) { _ in
            .failure(AndroidSurfaceError("probe-resize"))
        }
        #expect(applied?.viewport == Vec2(40, 30))
        #expect(target.config == original)
        #expect(!target.syncTransparent(false, srgbBlend: true))
        target.supportedTranslucentAlpha = .preMultiplied
        let nowTransparent = target.syncTransparent(true, srgbBlend: true) { _ in
            .failure(AndroidSurfaceError("probe-alpha"))
        }
        #expect(!nowTransparent && !target.requestedTransparent)
        #expect(target.config == original)
        let result: AndroidSurfaceAcquire<Int> = target.acquire(gpuLost: { false }, getTexture: { .outdatedOrLost }) { _ in
            .failure(AndroidSurfaceError("probe-reacquire"))
        }
        #expect(result == .missed(.unconfigured))
        let failures = messages.snapshot.filter {
            $0.severity == .error && $0.code == .surfaceConfigureFailed && $0.message.contains("probe-")
        }
        #expect(failures.map { $0.message } == [
            "android surface refused its new size: probe-resize",
            "android surface refused alpha-mode reconfiguration: probe-alpha",
            "android surface refused reconfiguration: probe-reacquire"
        ])
    }

    @Test func extremeDeviceDimensionsAreClampedBeforeNarrowingToIntegers() throws {
        let target = AndroidSharedSurface(maxTextureDimension2D: 1024)
        let applied = try target.attach(viewport: Vec2(.greatestFiniteMagnitude, .infinity),
                                        scale: 2, srgbBlend: false).get()
        #expect(applied.viewport == Vec2(512, 512))
        let tiny = try #require(target.resize(viewport: Vec2(0.1, 0.2), scale: 1))
        #expect(tiny.viewport == Vec2(1, 1))
        #expect(target.resize(viewport: Vec2(0, 7), scale: 2) == nil)
        #expect(target.isSuspended)
        let next = try #require(target.resize(viewport: Vec2(9000, 84), scale: 2))
        #expect(next.viewport == Vec2(512, 84))
        #expect(!target.isSuspended)
    }
}
