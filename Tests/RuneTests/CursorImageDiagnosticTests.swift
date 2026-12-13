// crates/rune/src/input/cursor/{image_tests,web}.rs
import Foundation
import Testing
@testable import Rune

@Suite struct CursorImageDiagnosticTests {
    private final class Probe: @unchecked Sendable {
        private let thread = ObjectIdentifier(Thread.current)
        // The thread guard keeps mutable UI-owned caches on their caller.
        private(set) var reports: [Diagnostic] = []
        let cache = CursorImageCache<Int>()
        let browser = WebCursorProjection()
        let invalid = CursorImage(png: [1, 2, 3], hot: .zero)
        var web = false

        func listen() -> DiagnosticGuard {
            tapDiagnostics { [self] event in
                guard ObjectIdentifier(Thread.current) == thread, event.code == .imageCursorRejected else { return }
                reports.append(event)
                // A synchronous repaint from the hook must observe the cache entry.
                if web { _ = browser.update(.image(invalid)) }
                else { _ = cache.get(invalid, scale: 1) { _ in 1 } }
            }
        }
    }

    @Test func malformedImagesFallbackOncePerResidentEntryAndHookMayReenter() throws {
        let probe = Probe()
        let tap = probe.listen()
        defer { tap.cancel() }
        for _ in 0..<3 {
            let value = probe.cache.get(probe.invalid, scale: 1) { _ in 1 }
            #expect(value == nil)
        }
        #expect(probe.cache.decodes == 1)
        #expect(probe.reports.count == 1)
        // Native and browser hosts normally live in separate processes.
        // Start a fresh listener so its identical-message deduplication
        // does not suppress the independent browser rejection.
        tap.cancel()
        let browserTap = probe.listen()
        defer { browserTap.cancel() }
        probe.web = true
        let data = try #require(probe.browser.update(.image(probe.invalid)))
        let packet = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(packet["css"] as? String == "default")
        _ = probe.browser.update(.default)
        _ = probe.browser.update(.image(probe.invalid))
        #expect(probe.reports.count == 2)
        for event in probe.reports {
            #expect(event.severity == .degraded && event.subsystem == .image)
            #expect(event.window == nil)
            #expect(event.message.contains("not a valid PNG"))
            #expect(event.message.contains("3 bytes"))
            #expect(event.message == packet["error"] as? String)
        }
    }
}
