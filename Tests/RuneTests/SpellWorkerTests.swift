import Foundation
#if os(Linux)
import Glibc
#endif
import Testing
import RuneRef
@testable import Rune
#if os(Linux) || os(Windows)
import Dispatch
#endif

@Suite struct SpellWorkerTests {
    private final class Backend: SpellCheckBackend, @unchecked Sendable {
        private let lock = NSLock()
        private var events = [String]()
        var calls: [String] { lock.withLock { events } }
        func misspelledUTF8Ranges(in text: String) -> [Range<Int>] {
            lock.withLock { events.append(text) }
            return [0..<text.utf8.count]
        }
        func suggestions(for word: String) -> [String] {
            lock.withLock { events.append(word) }
            return [word, "one", "two", "three", word, "four", "five", "six"]
        }
        func learnWord(_ word: String) { lock.withLock { events.append(word) } }
        func ignoreWord(_ word: String) { lock.withLock { events.append(word) } }
    }

    @Test func languageMenusSortValuesAndKeepTies() {
        let checker = SpellChecker(backend: Backend())
        var names = [("Zulu", 2), ("Apple", 3), ("Apple", 4), ("Sulu", 1)]
        checker.sortNames(&names, in: "en-US")
        #expect(names.map { $0.1 } == [3, 4, 1, 2])
        #expect(checker.languageName(for: "EN_us") == "American English")
        #if os(Windows)
        if let german = checker.languageName(for: "en-US", in: "de") {
            #expect(german == "Amerikanisches Englisch")
            var swedish = [("Ö", 1), ("Z", 2), ("Å", 3)]
            checker.sortNames(&swedish, in: "sv")
            #expect(swedish.map { $0.1 } == [2, 3, 1])
        }
        #endif
    }

    @Test func singleLettersInSeparateTokensAreQuiet() {
        let counter = Backend()
        let checker = SpellChecker(backend: counter)
        for text in ["", " ", "😅 !💥 90", "a b", "a\u{00a0}Z", "甲 い", "a\u{0000}b", "é", "X-9."] {
            #expect(checker.misspelledUTF8Ranges(in: text).isEmpty)
            #expect(checker.suggestions(for: text).isEmpty)
        }
        checker.learnWord(" \t\n")
        checker.ignoreWord("\u{2002}")
        #expect(counter.calls.isEmpty)
        #expect(checker.suggestions(for: "é-β") == ["one", "two", "three", "four", "five"])
        #expect(checker.misspelledAt("甲い", at: 6) == 0..<6)
        #expect(checker.misspelledAt("甲い", at: -1) == nil)
        #expect(checker.misspelledAt("甲い", at: 7) == nil)
        #expect(counter.calls == ["é-β", "甲い"])
    }

    #if os(Linux) || os(Windows)
    #if os(Linux)
    @Test func discoveryFollowsFileLinksAndSkipsPipesAndOversizedFiles() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let source = root.appendingPathComponent("shared")
        let body = Data("1\nhello\n".utf8)
        try body.write(to: source)
        let file = root.appendingPathComponent("en_US.dic")
        try files.createSymbolicLink(at: file, withDestinationURL: source)
        try Data("SET UTF-8\n".utf8).write(to: root.appendingPathComponent("en_US.aff"))
        let pipe = root.appendingPathComponent("de.dic")
        try Data("SET UTF-8\n".utf8).write(to: root.appendingPathComponent("de.aff"))
        try #require(mkfifo(pipe.path, 0o600) == 0)
        let found = LinuxSpellBackend.discover(in: [root])
        #expect(found.map { $0.tag } == ["en-US"])
        #expect(LinuxSpellBackend.readBounded(file) == body)
        #expect(LinuxSpellBackend.readBounded(pipe) == nil)
        let handle = try FileHandle(forWritingTo: source)
        try handle.truncate(atOffset: LinuxSpellBackend.maxDictFileBytes + 1)
        try handle.close()
        #expect(LinuxSpellBackend.readBounded(file) == nil)
    }
    #endif

    @Test func noDictionaryDiscoveryForAnEmptyField() {
        let desktop = DesktopSpellChecker()
        let checker = SpellChecker(backend: desktop)
        checker.setLanguages(["en-US"])
        #expect(!desktop.dictionariesReady)
        #expect(checker.misspelledUTF8Ranges(in: "x 😊 2026", wake: SpellArrival()).isEmpty)
        #expect(checker.suggestions(for: "42").isEmpty)
        checker.learnWord("\t")
        #expect(!desktop.dictionariesReady)
        _ = checker.languages()
        #expect(desktop.dictionariesReady)
    }

    @Test func answersFollowExactUTF8AndCrossingRangesAreIgnored() throws {
        let worker = SpellWorker(), found = DispatchSemaphore(value: 0)
        let arrival = SpellArrival(), receiver = LiveWake { found.signal() }
        arrival.install(receiver)
        let text = "éx e\u{301}x\néx\u{0}123 é"
        let check: SpellWorker.Check = { batch in
            // Lexicographic UTF-8 ordering keeps canonically equivalent
            // spellings separate. Neither the NUL nor the digit starts a job.
            #expect(Array(batch.utf8) == Array("e\u{301}x\néx".utf8))
            return [5..<8, 0..<4, 3..<7, 7..<9]
        }
        #expect(worker.request(text, wake: arrival, check: check).isEmpty)
        withExtendedLifetime(receiver) {
            #expect(found.wait(timeout: .now() + 5) == .success)
        }
        #expect(arrival.pending)
        arrival.beginFrame()
        #expect(!arrival.pending)
        #expect(worker.request(text, wake: arrival, check: check) == [0..<3, 4..<8, 9..<12])
        #expect(worker.request("👋 \néx", wake: arrival, check: check) == [6..<9])
        #expect(worker.arrivals == 1)
    }

    @Test func pendingRequestsCoalesceAndNotifyEveryWaitingWindow() {
        let worker = SpellWorker()
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let found = DispatchSemaphore(value: 0)
        let one = SpellArrival(), two = SpellArrival()
        let receiver = LiveWake {
            // Reentrant cache access from the host's wake callback.
            #expect(worker.arrivals == 1)
            found.signal()
        }
        let second = LiveWake { found.signal() }
        one.install(receiver)
        two.install(second)
        let backend = Backend()
        let check: SpellWorker.Check = { batch in
            _ = backend.misspelledUTF8Ranges(in: batch)
            if batch == "first" {
                entered.signal()
                _ = release.wait(timeout: .now() + 5)
                return [] // A correct answer causes no redraw.
            }
            return [0..<3, 4..<7]
        }
        #expect(worker.request("first", wake: one, check: check).isEmpty)
        #expect(entered.wait(timeout: .now() + 5) == .success)
        #expect(worker.request("bad bad", wake: one, check: check).isEmpty)
        #expect(worker.request("bad old first", wake: two, check: check).isEmpty)
        release.signal()
        withExtendedLifetime((receiver, second)) {
            #expect(found.wait(timeout: .now() + 5) == .success)
            #expect(found.wait(timeout: .now() + 5) == .success)
        }
        #expect(backend.calls == ["first", "bad\nold"])
        #expect(worker.arrivals == 1)
        #expect(worker.request("old\nbad bad", wake: nil, check: check) == [0..<3, 4..<7, 8..<11])
    }

    @Test func staleDictionaryCannotPublishOrConsumeTheNewWord() {
        let worker = SpellWorker()
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let found = DispatchSemaphore(value: 0)
        let backend = Backend()
        let old = SpellArrival(), fresh = SpellArrival()
        let receiver = LiveWake { found.signal() }
        fresh.install(receiver)
        let check: SpellWorker.Check = { batch in
            _ = backend.misspelledUTF8Ranges(in: batch)
            if backend.calls.count == 1 {
                entered.signal()
                _ = release.wait(timeout: .now() + 5)
                return [0..<4]
            }
            return [1..<3]
        }
        #expect(worker.request("word", wake: old, check: check).isEmpty)
        #expect(entered.wait(timeout: .now() + 5) == .success)
        worker.invalidate()
        #expect(worker.request("word", wake: fresh, check: check).isEmpty)
        release.signal()
        withExtendedLifetime(receiver) {
            #expect(found.wait(timeout: .now() + 5) == .success)
        }
        #expect(!old.pending)
        #expect(fresh.pending)
        #expect(worker.arrivals == 1)
        #expect(worker.request("word", wake: fresh, check: check) == [1..<3])
    }

    @Test func desktopPaintRepliesWakeAnUnsubscribedWindow() throws {
        struct State { var edit = TextEdit("qzzjxvv") }
        let rt = Runtime(state: State(), viewport: Vec2(230, 60)) { _, _ in
            textInput(key: "draft", \State.edit).size(220, 48).spellcheck(true).color(.black)
        }
        let checker = SpellChecker(backend: DesktopSpellChecker())
        // Deterministic desktop fallback, independent of the host dictionary.
        checker.setAvailableLanguages([])
        rt.fieldSpelling.checker = checker
        let wake = DispatchSemaphore(value: 0)
        rt.setLiveWaker { wake.signal() }
        func marks(_ scene: RefScene) -> Int {
            scene.primitives.filter { $0.fill.x > 0.9 && $0.fill.y < 0.5 && $0.fill.z < 0.5 && $0.fill.w > 0.9 }.count
        }
        #expect(marks(rt.frame(at: 0)) == 0)
        #expect(wake.wait(timeout: .now() + 5) == .success)
        #expect(rt.livePending)
        #expect(marks(rt.frame(at: 0.2)) > 0)
        #expect(!rt.fieldSpelling.arrival.pending)
        checker.ignoreWord("qzzjxvv")
        #expect(marks(rt.frame(at: 0.3)) == 0)
    }
    #endif
}
