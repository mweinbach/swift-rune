// crates/rune/src/overlay/availability_tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Overlay diagnostic delivery")
struct OverlayDiagnosticsTests {
    private final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private var reports: [Diagnostic] = []
        var entries: [Diagnostic] { lock.withLock { reports } }
        func append(_ event: Diagnostic) { lock.withLock { reports.append(event) } }
    }

    #if os(Linux) || os(Windows)
    @Test func rejectedNativeSurfaceReportsTheNamespaceAndCompositorReason() {
        let name = "diagnostic-unavailable"
        let handle = OverlaySpec(name: name, size: Vec2(64, 50), edge: .top,
                                 makeState: { 0 }) { _, _ in el().sizeFull() }
            .configured(OverlayOptions()).makeHandle()
        defer { handle.close() }
        let probe = Probe()
        let listener = tapDiagnostics { event in
            if event.window == name { probe.append(event) }
        }
        defer { listener.cancel() }
        handle.desktopSurfaceRefused("compositor rejected layer")
        #expect(handle.availability == .unavailable)
        #expect(handle.failure == "compositor rejected layer")
        let entries = probe.entries
        #expect(entries.count == 1)
        #expect(entries.first?.subsystem == .overlay && entries.first?.severity == .error)
        #expect(entries.first?.code == .overlayUnavailable)
        #expect(entries.first?.message.contains("compositor rejected layer") == true)
        handle.reportFeatureFallback("using a CPU approximation")
        handle.reportPresentFailure("layered presentation failed")
        #expect(probe.entries.suffix(2).map(\.code) == [.overlayFeatureFallback, .overlayPresentFailed])
        #expect(probe.entries.suffix(2).map(\.severity) == [.degraded, .error])
    }
    #endif

    #if canImport(Dispatch)
    @Test func keyWatchdogReleaseCanBeAcknowledgedFromTheDiagnosticListener() {
        let probe = Probe(), acknowledged = DispatchSemaphore(value: 0)
        let name = "diagnostic-watchdog"
        let driver = LayerShellKeyWatchdogDriver(stall: 0.04, wake: {}, releaseDiagnostic: {
            .init(window: name, message: "released exclusive keyboard")
        })
        defer { driver.stop() }
        let listener = tapDiagnostics { event in
            guard event.window == name && event.code == .overlayKeyboardWatchdogReleased else { return }
            probe.append(event)
            if driver.takeReleased() { acknowledged.signal() }
        }
        defer { listener.cancel() }
        driver.armWith {}
        let result = acknowledged.wait(timeout: .now() + 5)
        #expect(result == .success)
        #expect(!driver.takeReleased())
        #expect(probe.entries.count == 1)
        #expect(probe.entries.first?.severity == .error)
        #expect(probe.entries.first?.message == "released exclusive keyboard")
    }
    #endif
}
