import Foundation
import Testing
@testable import Rune

@MainActor @Suite("Shared content and Android share intents")
struct IncomingShareTests {
    private final class Log: @unchecked Sendable {
        var events: [String] = []
        var values: [SharedContent] = []
        var reads = 0
    }

    @Test func builderOmitsEmptyStringsAndRetainsFileOrder() throws {
        let content = SharedContent.new().withText("").withMIME("text/plain").withSubject("").withHTML("")
        #expect(content.text == nil && content.subject == nil && content.html == nil)
        #expect(content.isEmpty)
        let files = content.withFile(.fromBytes(name: "a", bytes: Data([4])))
            .withFiles([.fromBytes(name: "b", bytes: Data([5]))])
        #expect(!files.isEmpty)
        #expect(files.files.map(\.name) == ["a", "b"])
        #expect(try files.files[1].readData() == Data([5]))
    }

    @Test func launchBuffersAndRoutesToOldestListenerUntilCancellation() throws {
        let inbox = IncomingShareInbox(), log = Log()
        inbox.prepare()
        #expect(inbox.tryReceive(.init(text: "startup")))
        let one = try #require(inbox.listen { payload in log.events.append("one \(payload.text ?? "")") })
        let two = try #require(inbox.listen { payload in log.events.append("two \(payload.text ?? "")") })
        inbox.settle()
        #expect(inbox.tryReceive(.init(text: "warm")))
        one.cancel()
        #expect(inbox.tryReceive(.init(text: "warm")))
        two.cancel()
        #expect(!inbox.tryReceive(.init(text: "gone")))
        #expect(log.events == ["one startup", "one warm", "two warm"])
        inbox.prepare()
        #expect(inbox.tryReceive(.init(subject: "unclaimed")))
        inbox.settle()
        #expect(!inbox.tryReceive(.init(subject: "late")))
        #expect(inbox.listen { _ in } == nil)
    }

    @Test func coldLaunchRunsBeforeFirstViewAndRepeatedWarmIntentsAreDistinct() throws {
        let log = Log()
        let app = App(title: "share", size: Vec2(240, 120), state: 0) { _, _ in
            log.events.append("view")
            return el().sizeFull()
        }.onShare { state, content, _ in
            state += 1
            log.events.append("share")
            log.values.append(content)
        }
        let host = AndroidHostCoordinator()
        defer { _ = host.handle(.destroy) }
        let data = Data(#"{"created":true,"recreated":false,"flags":0,"action":"android.intent.action.SEND","text":"reply","files":[]}"#.utf8)
        let warm = Data(#"{"created":false,"recreated":false,"flags":0,"action":"android.intent.action.SEND","text":"again","files":[]}"#.utf8)
        #expect(host.pages.links.receiveShare(data))
        host.pages.setInitial([AppWindowSpec.fromApp("main", app).boxed()])
        host.handle(.started)
        host.handle(.resumed)
        host.handle(.surfaceCreated(widthPx: 480, heightPx: 240, scale: 2, dark: false))
        host.handle(.frame)
        #expect(log.events.first == "share")
        #expect(log.values.map(\.text) == ["reply"])
        #expect(host.pages.links.receiveShare(warm))
        #expect(host.pages.links.receiveShare(warm))
        host.handle(.frame)
        #expect(log.values.map(\.text) == ["reply", "again", "again"])
    }

    @Test func attachmentReadsAreLazyAndRetainProviderMetadata() throws {
        let links = AndroidLinks(), log = Log()
        links.prepare()
        let owner = try #require(links.shares.listen { log.values.append($0) })
        defer { owner.cancel() }
        links.settle()
        let bytes = Data(#"""
        {"created":false,"recreated":false,"flags":0,"action":"android.intent.action.SEND_MULTIPLE",
        "text":"hello","html":"<p>hello</p>","mime":"*/*","subject":"subject",
        "files":[{"uri":"content://example/doc/one","name":"../photo.png","size":3,"mime":"image/png"},
                 {"uri":"content://example/doc/one","name":"duplicate"},
                 {"uri":"file:///tmp/bad","name":"bad"},
                 {"uri":"content://example/doc/two?x=y","name":"..","mime":"a/b/c"}]}
        """#.utf8)
        let received = links.receiveShare(bytes) { uri in
            AndroidDocumentProvider(uri: uri, read: { name in
                log.reads += 1
                return Data(name.utf8)
            }, write: { _, _ in Issue.record("a share grant may not write the source URI") },
            readRange: { name, offset, length in
                #expect(name == "content://example/doc/one")
                #expect(offset == 1 && length == 2)
                return Data([2, 3])
            })
        }
        #expect(received && log.reads == 0)
        let share = try #require(log.values.first)
        #expect(share.text == "hello" && share.html == "<p>hello</p>")
        #expect(share.subject == "subject" && share.mime == "*/*")
        #expect(share.files.map(\.name) == ["photo.png", "two"])
        let doc = try #require(share.files.first)
        #expect(doc.path == nil && doc.mime == "image/png" && doc.size == 3)
        #expect(try doc.readRangeBytes(offset: 1, length: 2) == Data([2, 3]))
        #expect(log.reads == 0)
        #expect(throws: FileDialogError.self) { try doc.writeData(Data([9])) }
        #expect(try doc.readData() == Data("content://example/doc/one".utf8))
        #expect(log.reads == 1)
        #expect(share.files.last?.mime == nil)
    }

    @Test func rotationHistoryMalformedTextAndLocalPathsAreRejected() throws {
        typealias Intent = AndroidIncomingShare
        #expect(Intent.extract(source: .create(recreated: true), action: Intent.actionSend, text: "a") == nil)
        #expect(Intent.extract(source: .newIntent, action: Intent.actionSend, flags: AndroidLinks.launchedFromHistory,
                               text: "a") == nil)
        #expect(Intent.extract(source: .newIntent, action: AndroidLinks.actionView, text: "a") == nil)
        #expect(Intent.extract(source: .newIntent, action: Intent.actionSend, mime: "text/plain") == nil)
        #expect(Intent.extract(source: .newIntent, action: Intent.actionSend, text: "\0", files: [
            .init(uri: "content:///tmp/path"), .init(uri: "file:///tmp/path"), .init(uri: "content://"),
            .init(uri: "storage://files/path"), .init(uri: "https://example.net/")]) == nil)
        #expect(Intent.decodeUTF16Text([0xD800], maxLength: 4) == nil)
        #expect(Intent.decodeUTF16Text([65,0,66], maxLength: 4) == nil)
        #expect(Intent.decodeUTF16Text([0xD83D,0xDE00], maxLength: 3) == nil)
        #expect(Intent.decodeUTF16Text([0xD83D,0xDE00], maxLength: 4) == "😀")
        #expect(Intent.sanitizeMIME(" a/b ") == "a/b")
        #expect(Intent.sanitizeMIME("a/b\r\n") == nil)
        #expect(Intent.sanitizeMIME("a b/c") == nil)
        #expect(Intent.sanitizeDisplayName("..\\dir/ a\n", uri: "content://x/document") == "a")
        let payload = try #require(Intent.extract(source: .newIntent, action: Intent.actionSendMultiple,
            files: (0..<300).map { Intent.File(uri: "content://host/\($0)") }))
        #expect(payload.files.count == 256)
    }
}
