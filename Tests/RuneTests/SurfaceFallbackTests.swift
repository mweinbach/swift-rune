import Foundation
import Testing
@testable import Rune

@Suite("Surface and headless adapter setup")
struct SurfaceFallbackTests {
    private final class Surface {
        let id: Int
        init(_ id: Int) { self.id = id }
    }

    /// Track device and surface identity separately. Each fresh surface
    /// must be created after the previous rejected surface is released.
    private final class Driver {
        var first = "first"
        var offers = ["first", "software", "other", "integrated", "unused"]
        var surfaceCount = 0
        var failSurface: Int?
        weak var liveSurface: Surface?
        var retainedRejectedSurface = false
        var enumerationCount = 0
        var attempts: [String] = []
        var bindings: [Int] = []
        var replacement: InstanceFallbackAction?
        var allowWidenCalls: [Bool] = []
        var pickFailures: [SurfaceSetupError] = []
        var failures: [String: SurfaceSetupError] = [:]
        var stale = false
        var refreshCount = 0

        func run(policy: GpuFallbackPolicy = .automatic, pinned: Bool = false) throws(SurfaceSetupError) -> String {
            try SurfaceSetupPolicy.trySetup(
                instance: 0, policy: policy, pinnedOverride: pinned, presented: true,
                makeSurface: { _ in
                    self.retainedRejectedSurface = self.retainedRejectedSurface || self.liveSurface != nil
                    self.surfaceCount += 1
                    if self.surfaceCount == self.failSurface { throw SurfaceSetupError.unsupported("no surface") }
                    let surface = Surface(self.surfaceCount)
                    self.liveSurface = surface
                    return surface
                },
                pick: { _, _ in
                    if !self.pickFailures.isEmpty { throw self.pickFailures.removeFirst() }
                    return self.first
                },
                enumerate: { _ in self.enumerationCount += 1; return self.offers },
                describe: { name, _, i in
                    let type: GpuDeviceType = name == "software" ? .cpu : name == "integrated" ? .integratedGpu : .discreteGpu
                    return GpuFallbackCandidate(index: i, name: name, deviceType: type, surfaceSupported: name != "unused")
                },
                create: { name in
                    self.attempts.append(name)
                    if let failure = self.failures[name], failure.kind == .deviceCreate { throw failure }
                    return name
                },
                setup: { name, surface in
                    self.bindings.append(surface.id)
                    if let failure = self.failures[name] { throw failure }
                    return name
                },
                isCurrent: { _ in !self.stale },
                refresh: { instance in self.refreshCount += 1; return instance + 1 },
                fallbackInstance: { instance, allowWiden, _ in
                    self.allowWidenCalls.append(allowWiden)
                    guard let replacement = self.replacement else { return nil }
                    self.failures = [:]
                    self.offers.append("new")
                    return (replacement, instance + 1)
                })
        }
    }

    @Test func successAvoidsAllFallbackWork() throws {
        let d = Driver()
        #expect(try d.run() == "first")
        #expect(d.surfaceCount == 1)
        #expect(d.enumerationCount == 0)
        #expect(d.allowWidenCalls.isEmpty)
        #expect(d.attempts == ["first"])
        #expect(d.liveSurface == nil)
    }

    @Test func setupRefusalReleasesItsSurfaceAndDeviceFailureReusesTheNextOne() throws {
        final class Messages: @unchecked Sendable {
            private let lock = NSLock()
            private var buffer: [Diagnostic] = []
            func add(_ d: Diagnostic) { lock.withLock { buffer.append(d) } }
            var all: [Diagnostic] { lock.withLock { buffer } }
        }
        let messages = Messages()
        let tap = tapDiagnostics { diagnostic in
            if diagnostic.code == .gpuAdapterFallback && diagnostic.message.contains("first refused setup") {
                messages.add(diagnostic)
            }
        }
        defer { tap.cancel() }
        let d = Driver()
        d.failures = ["first": .unsupported("first refused setup"),
                      "integrated": .init(kind: .deviceCreate, message: "queue refused")]
        #expect(try d.run() == "other")
        #expect(d.attempts == ["first", "integrated", "other"])
        #expect(d.bindings == [1, 2])
        #expect(d.surfaceCount == 2)
        #expect(!d.retainedRejectedSurface)
        let diagnostic = try #require(messages.all.first)
        #expect(diagnostic.subsystem == .gpu)
        #expect(diagnostic.severity == .degraded)
        #expect(diagnostic.message.contains("this surface"))
        #expect(diagnostic.message.contains("falling back to other"))
    }

    @Test func persistentExhaustionReturnsOriginalErrorAndIgnoresUnsupportedAdapters() {
        let d = Driver()
        let first = SurfaceSetupError(kind: .deviceCreate, message: "first queue failure")
        d.failures = ["first": first, "integrated": .unsupported("incompatible"),
                      "other": .init(kind: .shaderRejected, message: "driver"),
                      "software": .init(kind: .surfaceRefused, message: "refused")]
        #expect(throws: first) { try d.run() }
        #expect(d.attempts == ["first", "integrated", "other", "software"])
        #expect(d.bindings == [1, 2, 3])
        #expect(!d.retainedRejectedSurface)
        #expect(d.allowWidenCalls == [true])
    }

    @Test func transientFailuresStopImmediatelyIncludingAfterARejectedShader() {
        for kind in [GpuFallbackFailure.outOfMemory, .deviceLost, .surfaceCreate] {
            let error = SurfaceSetupError(kind: kind, message: "transient")
            for first in [true, false] {
                let d = Driver()
                d.failures = ["first": first ? error : .fromShader(.init(kind: .rejected, message: "bad shader")),
                              "integrated": error]
                d.replacement = .switchBackend
                #expect(throws: error) { try d.run() }
                #expect(d.enumerationCount == (first ? 0 : 1))
                #expect(d.attempts.count == (first ? 1 : 2))
                #expect(d.allowWidenCalls.isEmpty)
            }
        }
        let driver = Driver()
        driver.failures = ["first": .unsupported("unsupported"), "integrated": .unsupported("unsupported")]
        driver.failSurface = 3
        #expect(throws: SurfaceSetupError(kind: .surfaceCreate, message: "no surface")) { try driver.run() }
        #expect(driver.attempts == ["first", "integrated"])
    }

    @Test func wideningExcludesTriedAdaptersWhileABackendSwitchRetriesTheSameDevice() throws {
        for action in [InstanceFallbackAction.widen, .switchBackend] {
            let d = Driver()
            d.offers = ["first"]
            d.failures = ["first": .unsupported("unsupported")]
            d.replacement = action
            #expect(try d.run() == (action == .widen ? "new" : "first"))
            #expect(d.allowWidenCalls == [true])
            #expect(d.enumerationCount == 2)
            #expect(!d.retainedRejectedSurface)
        }
    }

    @Test func pinningAllowsBackendReplacementWithoutChangingTheAdapter() throws {
        for pickFailed in [false, true] {
            let d = Driver()
            let failure = SurfaceSetupError(kind: .deviceCreate, message: "unsupported backend")
            if pickFailed { d.pickFailures = [failure] } else { d.failures = ["first": failure] }
            d.replacement = .switchBackend
            #expect(try d.run(policy: .pinned) == "first")
            #expect(d.enumerationCount == 0)
            #expect(d.allowWidenCalls == [false])
            #expect(d.attempts.allSatisfy { $0 == "first" })
        }
        let d = Driver()
        d.replacement = .widen
        d.failures = ["first": .unsupported("pinned")]
        #expect(throws: SurfaceSetupError.unsupported("pinned")) { try d.run(policy: .pinned) }
        #expect(d.attempts == ["first"])
    }

    @Test func aStaleUnpinnedInstanceRefreshesOnlyOnceAndNeverForMemoryPressure() throws {
        for kind in [GpuFallbackFailure.deviceCreate, .outOfMemory, .deviceLost] {
            for pinned in [true, false] {
                let d = Driver()
                d.stale = true
                let error = SurfaceSetupError(kind: kind, message: "stale")
                d.pickFailures = [error, error]
                #expect(throws: error) { try d.run(pinned: pinned) }
                #expect(d.refreshCount == (pinned || kind == .outOfMemory ? 0 : 1))
                #expect(d.surfaceCount == d.refreshCount + 1)
                #expect(!d.retainedRejectedSurface)
            }
        }
        let stale = Driver()
        stale.stale = true
        stale.failures = ["first": .deviceLost("transient")]
        #expect(throws: SurfaceSetupError.deviceLost("transient")) { try stale.run() }
        #expect(stale.attempts == ["first", "first"])
        #expect(stale.refreshCount == 1)
    }

    @Test func configureErrorClassificationIncludesOptionalPrefix() {
        let cases: [(SurfaceConfigureErrorKind, GpuFallbackFailure)] = [
            (.outOfMemory, .outOfMemory), (.deviceLost, .deviceLost), (.refused, .surfaceRefused), (.other, .surfaceRefused)]
        for (kind, expected) in cases {
            let error = SurfaceConfigureError(kind: kind, message: "failed")
            #expect(SurfaceSetupError.fromConfigure("", error: error) == .init(kind: expected, message: "failed"))
            #expect(SurfaceSetupError.fromConfigure("HDR", error: error).message == "HDR: failed")
        }
    }
}
