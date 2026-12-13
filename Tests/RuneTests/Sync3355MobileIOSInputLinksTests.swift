import Foundation
import Testing
@testable import Rune

/// Port of upstream `crates/rune/src/platform/ios/links_tests.rs` (5d631b188).
@Suite("Sync3355 Mobile iOS Input — links & URL schemes (platform/ios/links_tests.rs)")
struct Sync3355MobileIOSInputLinksTests {
    @Test func asynchronousSystemOpenFailureUsesTheRequestLoggingPolicy() {
        let url = "https://auth.example.com/oauth/authorize?state=s3cr3t&code_challenge=pkce#frag"
        let summary = IOSLinks.formatOpenFailure(url, redactLogs: false)
        let privateLog = IOSLinks.formatOpenFailure(url, redactLogs: true)
        #expect(summary == "rune: open_url(https://auth.example.com/<redacted>): UIApplication failed to open URL")
        #expect(privateLog == "rune: open_url(<redacted>): UIApplication failed to open URL")
    }

    private final class CountingGlue: IncomingURLGlue, @unchecked Sendable {
        var installs = 0
        var removes = 0
        func handledElsewhere() -> Bool { false }
        func install() -> Bool { installs += 1; return true }
        func remove() { removes += 1 }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func bump() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    private final class UpdateQueue: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [(inout [String], inout Tx) -> Void] = []
        func push(_ f: @escaping (inout [String], inout Tx) -> Void) { lock.withLock { items.append(f) } }
        func take() -> [(inout [String], inout Tx) -> Void] {
            lock.withLock { defer { items.removeAll() }; return items }
        }
    }

    @Test("prepare_outgoing_url validates and encodes non-ASCII outside host")
    func prepareOutgoingURLValidatesAndEncodesNonASCIIOutsideHost() {
        #expect(IOSLinks.prepareOutgoingURL("  HTTPS://example.com/docs?q=1#top  ") == .success("https://example.com/docs?q=1#top"))
        #expect(IOSLinks.prepareOutgoingURL("mailto:hello@example.com?subject=Hi") == .success("mailto:hello@example.com?subject=Hi"))
        // Non-ASCII in path is percent-encoded; non-ASCII host stays intact for Foundation IDNA.
        #expect(IOSLinks.prepareOutgoingURL("https://münchen.de/café?x=1") == .success("https://münchen.de/caf%C3%A9?x=1"))
        // Existing %XX escapes are preserved without double-encoding.
        #expect(IOSLinks.prepareOutgoingURL("https://example.com/a%20b/café") == .success("https://example.com/a%20b/caf%C3%A9"))
    }

    @Test("prepare_outgoing_url rejects unsafe and malformed URLs")
    func prepareOutgoingURLRejectsUnsafeAndMalformedURLs() {
        #expect(IOSLinks.prepareOutgoingURL("") == .failure(.empty))
        #expect(IOSLinks.prepareOutgoingURL("   ") == .failure(.empty))
        #expect(IOSLinks.prepareOutgoingURL("javascript:alert(1)") == .failure(.unsupportedScheme("javascript")))
        #expect(IOSLinks.prepareOutgoingURL("file:///etc/passwd") == .failure(.unsupportedScheme("file")))
        #expect(IOSLinks.prepareOutgoingURL("myapp://open/123") == .failure(.unsupportedScheme("myapp")))
        for bad in [
            "example.com",
            "https://",
            "https://a b.example",
            "https://example.com/a\nb",
            "https://example.com/%ZZ",
            "https://example.com/%00",
            "mailto:",
            "mailto://example.com",
        ] {
            #expect(IOSLinks.prepareOutgoingURL(bad) == .failure(.invalid), "\(bad.debugDescription)")
        }
    }

    @Test("prepared outgoing URLs build a Foundation URL (build_ios_url)")
    func preparedOutgoingURLsBuildFoundationURL() throws {
        let encoded = try IOSLinks.prepareOutgoingURL("https://example.com/a%20b/café").get()
        let url = try #require(IOSLinks.buildURL(encoded))
        #expect(url.scheme == "https")
        #expect(url.host == "example.com")
    }

    @Test("sanitize_incoming_url accepts custom schemes, universal links, and file URLs")
    func sanitizeIncomingURLAcceptsCustomSchemesUniversalLinksAndFileURLs() {
        for (raw, want) in [
            ("myapp://open/item/42?tab=details#top", "myapp://open/item/42?tab=details#top"),
            ("  my.app+v2://callback?code=AbC123  ", "my.app+v2://callback?code=AbC123"),
            ("https://example.com/universal/link?id=7", "https://example.com/universal/link?id=7"),
            ("file:///Documents/note.md", "file:///Documents/note.md"),
            ("mailto:team@example.com", "mailto:team@example.com"),
            ("MyApp://KeepCase/Path", "MyApp://KeepCase/Path"),
        ] {
            #expect(IOSLinks.sanitizeIncomingURL(raw) == want, "\(raw.debugDescription)")
        }
    }

    @Test("sanitize_incoming_url rejects empty, control, whitespace, oversize, and schemeless")
    func sanitizeIncomingURLRejectsEmptyControlWhitespaceOversizeAndSchemeless() {
        let tooLong = "myapp://" + String(repeating: "a", count: IOSLinks.maxIncomingURLLength)
        for bad in [
            "",
            "   ",
            "//evil.example/path",
            "/relative/path",
            "no-scheme",
            "1bad://host",
            "bad_scheme://host",
            "://missing-scheme",
            "myapp:",
            "myapp://has space",
            "myapp://has\nnewline",
            "myapp://has\rcarriage",
            "myapp://has\0nul",
            "myapp://has\u{07}bell",
            tooLong,
        ] {
            #expect(IOSLinks.sanitizeIncomingURL(bad) == nil, "must reject \(bad.prefix(40).debugDescription)")
        }
    }

    @Test("incoming dispatch buffers launch URL and wakes running app")
    func incomingDispatchBuffersLaunchURLAndWakesRunningApp() {
        let inbox = IncomingURLInbox()
        let glue = CountingGlue()
        inbox.prepare(glue: glue)

        // Cold-launch URL arriving before the view attaches is buffered in arrival order.
        #expect(IOSLinks.handleOpenURL("myapp://launch?step=1", inbox: inbox))
        #expect(!IOSLinks.handleOpenURL("   ", inbox: inbox))
        #expect(!IOSLinks.handleOpenURL("myapp://bad\0nul", inbox: inbox))

        let rt = Runtime<[String]>(state: [], viewport: Vec2(390, 844), view: { _, _ in el() })
        rt.onOpenUrl = { seen, url, _ in seen.append(url) }
        let wakes = Counter()
        let updates = UpdateQueue()
        let sub = inbox.listen(runtime: rt, glue: glue) { f in
            updates.push(f)
            wakes.bump()
        }
        #expect(sub != nil, "iOS glue installs listener")
        inbox.settle(glue: glue)
        #expect(glue.installs == 1)

        // Runtime URL wakes the view immediately.
        let wakesBefore = wakes.count
        #expect(IOSLinks.handleOpenURL("https://example.com/universal/42", inbox: inbox))
        #expect(wakes.count == wakesBefore + 1)

        for f in updates.take() {
            rt.update { state, tx in f(&state, &tx) }
        }
        #expect(rt.state == ["myapp://launch?step=1", "https://example.com/universal/42"])
        sub?.cancel()
    }

    @Test("incoming dispatch rejects when the deliverer drops (no listener after settle)")
    func incomingDispatchReturnsFalseAfterSettleWhenNoListenerExists() {
        let inbox = IncomingURLInbox()
        let glue = CountingGlue()
        inbox.prepare(glue: glue)
        let plain = Runtime<Int>(state: 0, viewport: Vec2(390, 844), view: { _, _ in el() })
        #expect(inbox.listen(runtime: plain, glue: glue, enqueueUpdate: { _ in }) == nil, "no onOpenUrl hook → no listener")
        inbox.settle(glue: glue)
        #expect(glue.removes == 1)
        // `IncomingURLInbox.tryReceive` is a pending wiring request; model the dropped delivery with
        // a deliverer that reports false, which `dispatchIncomingURL` must propagate.
        #expect(!IOSLinks.dispatchIncomingURL("myapp://ignored") { _ in false })
        #expect(!IOSLinks.dispatchIncomingURL("myapp://bad\0") { _ in true })
        #expect(IOSLinks.dispatchIncomingURL(" myapp://ok ") { $0 == "myapp://ok" })
    }

    @Test("user activity, URL contexts, and URL-or-string objects forward only valid links")
    func userActivityURLContextsAndObjectsForwardOnlyValidLinks() {
        final class Bag: @unchecked Sendable {
            private let lock = NSLock()
            private var storage: [String] = []
            func append(_ s: String) { lock.withLock { storage.append(s) } }
            var items: [String] { lock.withLock { storage } }
        }
        let inbox = IncomingURLInbox()
        let glue = CountingGlue()
        inbox.prepare(glue: glue)
        let got = Bag()
        let sub = inbox.listen(glue: glue) { got.append($0) }

        #expect(IOSLinks.handleUserActivity(
            type: IOSLinks.browsingWebActivityType,
            webpageURL: URL(string: "https://example.com/u/1"),
            inbox: inbox
        ))
        #expect(!IOSLinks.handleUserActivity(type: "com.example.handoff", webpageURL: URL(string: "https://example.com/x"), inbox: inbox))
        #expect(!IOSLinks.handleUserActivity(type: IOSLinks.browsingWebActivityType, webpageURL: nil, inbox: inbox))

        #expect(IOSLinks.handleURLs([URL(string: "myapp://a")!, URL(string: "myapp://b")!], inbox: inbox))
        #expect(!IOSLinks.handleURLs([], inbox: inbox))

        #expect(IOSLinks.handleOpenURLObject("myapp://str", inbox: inbox))
        #expect(IOSLinks.handleOpenURLObject(URL(string: "myapp://url")!, inbox: inbox))
        #expect(IOSLinks.handleOpenURLObject(NSString(string: "myapp://nsstring"), inbox: inbox))
        #expect(!IOSLinks.handleOpenURLObject(42, inbox: inbox))
        #expect(!IOSLinks.handleOpenURLObject(nil, inbox: inbox))

        #expect(got.items == [
            "https://example.com/u/1", "myapp://a", "myapp://b",
            "myapp://str", "myapp://url", "myapp://nsstring",
        ])
        sub?.cancel()

        let ios = IOSIncomingURLGlue()
        #expect(!ios.handledElsewhere())
        #expect(ios.install())
    }
}
