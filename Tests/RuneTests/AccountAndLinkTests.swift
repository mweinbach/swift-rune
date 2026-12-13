import Foundation
import Testing
@testable import Rune

@Suite struct AccountAndLinkTests {
    @Test func exactAccountsShareTheStoreAndPreserveSiblings() throws {
        let store = Credentials.memory()
        let copy = store
        try store.write(service: "svc", account: "alice", secretString: "original")
        try copy.writeAccount(service: "svc", account: "Alice", secret: Data([0, 255]))
        try copy.writeAccount(service: "svc", account: "alice", secretString: "updated")
        #expect(try store.readAccount(service: "svc", account: "Alice")?.secret == [0, 255])
        #expect(try store.readAccount(service: "svc", account: "alice")?.secretString == "updated")
        #expect(try store.deleteAccount(service: "svc", account: "Alice"))
        #expect(try !store.deleteAccount(service: "svc", account: "Alice"))
        #expect(try store.read(service: "svc")?.account == "alice")
        #expect(try store.delete(service: "svc"))
        #expect(try !store.delete(service: "svc"))
        #expect(try copy.readAccount(service: "svc", account: "alice") == nil)
    }

    @Test func exactNamesDistinguishUnicodeSpellings() throws {
        let store = Credentials.memory()
        let a = "é", b = "e\u{301}"
        try store.writeAccount(service: a, account: a, secret: [1])
        try store.writeAccount(service: a, account: b, secret: [2])
        try store.writeAccount(service: b, account: a, secret: [3])
        #expect(try store.readAccount(service: a, account: a)?.secret == [1])
        #expect(try store.readAccount(service: a, account: b)?.secret == [2])
        #expect(try store.delete(service: a))
        #expect(try store.readAccount(service: b, account: a)?.secret == [3])
    }

    @Test func headlessStepperUsesMemoryBeforeMakingState() throws {
        let app = App<Bool>("Credentials", size: Vec2(8, 8), init: {
            Credentials.isHeadlessRuntimeNoted && !Credentials.system(environment: [:]).isPersistent
        }, view: { _, _ in el().sizeFull() })
        let stepper = try app.gpuBackend(.software).headlessStepper()
        #expect(stepper.state)
    }

    @Test func invalidAccountDoesNotReplaceExistingCredential() throws {
        let store = Credentials.memory()
        try store.writeAccount(service: "svc", account: "a", secretString: "secret-value")
        #expect(throws: CredentialError.empty) { try store.writeAccount(service: "svc", account: "", secret: [1]) }
        #expect(throws: CredentialError.invalid) { try store.readAccount(service: "svc", account: "a\0") }
        #expect(throws: CredentialError.empty) { try store.deleteAccount(service: "", account: "a") }
        let credential = try #require(try store.readAccount(service: "svc", account: "a"))
        #expect(credential.secretString == "secret-value")
        #expect(!String(reflecting: credential).contains("secret-value"))
        try store.write(service: "svc", account: "", secretString: "anonymous")
        #expect(try store.readAccount(service: "svc", account: "a") == nil)
        #expect(try store.read(service: "svc")?.account == "")
    }

    @Test func removeOnceUnderContention() async throws {
        let store = Credentials.memory()
        try store.writeAccount(service: "s", account: "a", secret: [1])
        try store.writeAccount(service: "s", account: "b", secret: [2])
        let count = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 {
                group.addTask { try store.deleteAccount(service: "s", account: "a") }
            }
            return try await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(count == 1)
        #expect(try store.readAccount(service: "s", account: "b")?.secret == [2])
    }

    @Test func diagnosticsStripSensitiveParts() {
        #expect(UrlOpener.redactURLForLog("https://user:pwd@example.org:8080/a?state=q#x") == "https://example.org:8080/<redacted>")
        #expect(UrlOpener.redactURLForLog("http://[::1]:9090/") == "http://[::1]:9090/")
        #expect(UrlOpener.redactURLForLog("mailto:a@example.org") == "mailto:<redacted>")
        #expect(UrlOpener.redactURLForLog("/reset/secret") == "<redacted>")
        #expect(UrlOpener.redactURLForLog("https://example.org?q=private") == "https://example.org/<redacted>")
    }

    @Test func redactedLinksKeepPayloadAndCallback() throws {
        let url = "https://login.example.org/reset?state=private"
        let rt = Runtime<Int>(state: 0, viewport: Vec2(50, 50)) { _, _ in
            El<Int>().size(40, 40).onClick { _, tx in
                try? tx.openUrlRedacted(url)
                try? tx.openUrlSameTabRedacted("file:///etc/hosts")
                try? tx.openUrlSameTabRedactedThen(url) { (s: inout Int, result, _) in
                    if case .success = result { s += 1 }
                }
            }
        }
        _ = rt.frame(at: 0)
        rt.pointerDown(at: Vec2(5, 5), button: .primary, mods: .none, at: 0)
        rt.pointerUp(at: Vec2(5, 5), button: .primary, mods: .none, at: 0)
        _ = rt.frame(at: 0)
        let requests = rt.takeUrlRequests()
        #expect(requests == [OpenUrlRequest(url: url, redactLogs: true)])
        #expect(!String(reflecting: requests).contains("example.org"))
        let pending = try #require(rt.takeOpenUrlThenRequests().first)
        #expect(pending.link == OpenUrlRequest(url: url, sameTab: true, redactLogs: true))
        #expect(!String(reflecting: pending).contains("example.org"))
        #expect(rt.resolveOpenUrlThen(pending.id, result: .success(())))
        #expect(!rt.resolveOpenUrlThen(pending.id, result: .success(())))
        #expect(rt.state == 1)
    }

    @Test func syntheticDisplaysRemainDistinctFromNativeIDs() throws {
        let desk = VirtualDesktop(displays: [
            VirtualDisplay(id: 5, frame: [0, 0, 400, 400], scale: 1, primary: true),
            VirtualDisplay(id: 7, frame: [400, 0, 400, 400], scale: 2),
        ])
        let displays = desk.displayInfos()
        #expect(displays.map { $0.id?.raw } == [5, 7])
        #expect(displays.allSatisfy { $0.nativeId == nil })
        #expect(diffDisplays(previous: displays, current: displays.reversed()).isEmpty)
        #expect(desk.placeOverlay(requested: .id(.fromRaw(7)), placement: nil, size: (5, 5)).displayId == 7)
        #expect(desk.placeOverlay(requested: .id(.fromRaw(.max)), placement: nil, size: (5, 5)).displayId == 5)
        let id = RuneDisplayId.fromRaw(.max)
        #expect(try JSONDecoder().decode(RuneDisplayId.self, from: JSONEncoder().encode(id)) == id)
        #expect(id != RuneDisplayId(native: .other(.max)))
    }
}
