@testable import RuneHighlights
import Testing

struct HighlightsWorkerTests {
    private typealias Wire = HighlightsWorkerWire
    private typealias Host = HighlightsWorker

    private func reply(_ id: UInt32, _ words: [UInt32]) -> [UInt8] {
        var bytes: [UInt8] = [82, 87, 48, 49, 1, 2, 0, 0]
        for value in [id, UInt32(words.count * 4)] + words {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }
        return bytes
    }

    @Test func checkedHighlightReportsSettledNativeTokens() {
        let highlighter = Highlighter()
        for language: Language in [.auto, .plain, .rust, .swift, .msl] {
            for source in ["", "/* π */ let value = \"🦀\""] {
                let result = highlighter.highlightChecked(source, language: language)
                #expect(!result.provisional)
                #expect(result.tokens == highlighter.highlight(source, language: language))
            }
        }
    }

    @Test func validatesEnvelopeBytesBeforeReadingTokenRecords() throws {
        let packet = try #require(Wire.request(id: 1, language: .rust, source: "é"))
        #expect(packet == [82, 87, 48, 49, 1, 1, 0, 0, 1, 0, 0, 0, 10, 0, 0, 0,
                           1, Language.rust.rawValue, 0, 0, 2, 0, 0, 0, 195, 169])
        #expect(Wire.request(id: 9, language: .rust, source: "a", operation: .highlightLines)?[16] == 2)
        #expect(Wire.request(id: 0, language: .rust, source: "x") == nil)
        #expect(Wire.request(id: 8, language: .auto, source: "x") == nil)
        #expect(Wire.request(id: 8, language: .plain, source: "x") == nil)
        let valid = reply(3, [2, 1])
        #expect(Wire.records(valid, expected: 3)?.count == 8)
        for index in [0, 4, 5, 6, 7, 8, 12] {
            var damaged = valid
            damaged[index] = 0xff
            #expect(Wire.records(damaged, expected: 3) == nil)
        }
        #expect(Wire.records(reply(3, [2]), expected: 3) == nil)
        #expect(Wire.records(reply(0, [2, 1]), expected: 0) == nil)
        #expect(Wire.records(Array(valid.dropLast()), expected: 3) == nil)
        #expect(Wire.records(reply(7, []), expected: 7)?.isEmpty == true)
    }

    @Test func coalescesOnlyExactByteMatchesAndMapsUTF16ToUTF8() throws {
        let host = Host()
        var messages: [UInt32] = []
        let post: Host.Send = { id, _ in messages.append(id); return true }
        for source in ["🦀é", "🦀é", "🦀e\u{301}"] {
            #expect(host.request(.rust, source, send: post) == .pending)
        }
        #expect(host.queuedCount == 2)
        #expect(messages.count == 1)
        let id = try #require(messages.first)
        let token = UInt32(HighlightToken.Kind.comment.rawValue)
        #expect(host.receive(id, bytes: reply(id, [2, 0, 3, token]), send: post))
        #expect(!host.receive(id, bytes: reply(id, []), send: post))
        #expect(messages.count == 2)
        let next = try #require(messages.last)
        #expect(host.receive(next, bytes: reply(next, [2, 0, 4, token]), send: post))
        #expect(host.count == 2)
        #expect(host.queuedCount == 0)
        for (source, expected) in [("🦀é", 4..<6), ("🦀e\u{301}", 4..<7)] {
            guard case .settled(let tokens) = host.request(.rust, source, send: post) else {
                Issue.record("Completed lexer response should be reusable")
                return
            }
            #expect(tokens.map(\.utf8Range) == [expected])
            #expect(tokens.first?.token == HighlightToken(.comment))
        }
    }

    @Test func duplicateURLsKeepWorkAndChangedURLsRejectStaleReplies() throws {
        let host = Host()
        var messages: [UInt32] = []
        let post: Host.Send = { id, _ in messages.append(id); return true }
        #expect(host.request(.swift, "let", send: post) == .pending)
        let first = try #require(messages.first)
        #expect(!host.setURL("  \n"))
        #expect(!host.setURL("\n highlights.wasm "))
        #expect(host.receive(first, bytes: reply(first, []), send: post))
        #expect(host.request(.swift, "let", send: post) == .settled([]))
        #expect(host.request(.swift, "var", send: post) == .pending)
        let old = try #require(messages.last)
        #expect(host.setURL("  lexer-2.wasm  "))
        #expect(host.url == "lexer-2.wasm" && host.queuedCount == 0 && host.count == 0)
        #expect(host.request(.swift, "var", send: post) == .pending)
        let current = try #require(messages.last)
        #expect(current != old)
        #expect(!host.receive(old, bytes: reply(old, []), send: post))
        #expect(!host.setURL("\tlexer-2.wasm\n"))
        #expect(host.receive(current, bytes: reply(current, []), send: post))
        #expect(messages.count == 3)
    }

    @Test func staleAndMalformedResultsNeverRestartAnEndlessJob() throws {
        let host = Host()
        var id: UInt32 = 0
        let post: Host.Send = { current, _ in id = current; return true }
        #expect(host.request(.rust, "old", send: post) == .pending)
        let old = id
        host.reset()
        #expect(host.request(.rust, "next", send: post) == .pending)
        #expect(id != old)
        #expect(!host.interrupted(old))
        #expect(!host.receive(old, bytes: reply(old, []), send: post))
        #expect(host.receive(id, bytes: reply(id, [1]), send: post))
        #expect(host.request(.rust, "next", send: post) == .synchronous)
        #expect(host.request(.swift, "next", send: { _, _ in false }) == .synchronous)
        #expect(host.queuedCount == 0)
        let large = String(repeating: "a", count: Host.maxCacheBytes + 1)
        #expect(host.request(.swift, large, send: post) == .pending)
        #expect(host.receive(id, bytes: reply(id, []), send: post))
        #expect(host.request(.swift, large, send: post) == .synchronous)
        #expect(host.cacheBytes == 0)
    }

    @Test func queueAndResultStorageStayBounded() {
        let host = Host()
        var id: UInt32 = 0
        let post: Host.Send = { current, _ in id = current; return true }
        for i in 0...Host.maxJobs {
            #expect(host.request(.swift, String(i), send: post) == .pending)
        }
        #expect(host.queuedCount == 32)
        #expect(host.interrupted(0))
        #expect(host.queuedCount == 0)
        for i in 0...Host.maxEntries {
            #expect(host.request(.swift, String(i), send: post) == .pending)
            #expect(host.receive(id, bytes: reply(id, []), send: post))
        }
        #expect(host.count == 64)
        #expect(host.request(.swift, "0", send: post) == .pending)
        #expect(host.request(.swift, "1", send: post) == .settled([]))
        #expect(host.cacheBytes <= Host.maxCacheBytes)
    }

    @Test func guestRangesHaveRelativeIndicesAndCannotOverflow() throws {
        let module = WasmHighlightsModule()
        let offset = module.memorySize - 4
        try module.write(at: offset, count: 4) { raw in
            raw.storeBytes(of: UInt32(0x11223344).littleEndian, as: UInt32.self)
        }
        let bytes = try module.read(at: offset, count: 4)
        #expect(bytes.lexerWord(at: 0) == 0x11223344)
        #expect(try module.read(at: module.memorySize, count: 0).isEmpty)
        #expect(throws: WasmTrap.self) { try module.read(at: offset, count: 5) }
        #expect(throws: WasmTrap.self) { try module.read(at: -1, count: 1) }
        #expect(throws: WasmTrap.self) { try module.read(at: 0, count: -1) }
        #expect(throws: WasmTrap.self) { try module.write(at: Int.max, count: 1) { _ in } }
    }
}
