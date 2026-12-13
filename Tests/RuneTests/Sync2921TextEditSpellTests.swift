import Foundation
import Testing
@testable import Rune

@Suite("Sync2921TextEdit: Hunspell, LinuxSpellBackend, WebSpellDictStore & SpellPauseWatch")
struct Sync2921TextEditSpellTests {

    @Test("Hunspell encoding detection, affix expansion, suggestions, tag matching")
    func hunspellEngineParity() throws {
        let aff = """
        SET UTF-8
        TRY esianrtolcdugmphbyfvkwz
        REP 1
        REP ph f
        SFX S Y 1
        SFX S 0 s .
        PFX U Y 1
        PFX U 0 un .
        """
        let dic = """
        4
        cat/S
        happy/U
        phone
        café
        """
        let dict = try #require(Hunspell.parse(aff: Data(aff.utf8), dic: Data(dic.utf8)))
        #expect(dict.check("cat"))
        #expect(dict.check("cats"))
        #expect(dict.check("happy"))
        #expect(dict.check("unhappy"))
        #expect(dict.check("café"))
        #expect(!dict.check("caat"))
        #expect(!dict.check("fone"))

        // Suggestions use REP ("ph" <-> "f") and edit distance.
        let phoneSugg = dict.suggest("fone", limit: 5)
        #expect(phoneSugg.contains("phone"))
        let catSugg = dict.suggest("caat", limit: 5)
        #expect(catSugg.contains("cat"))

        // ISO-8859-1 / ISO-8859-15 decoding.
        let latin1Aff = Data("SET ISO8859-1\n".utf8)
        let latin1Dic = Data(Array("1\ncaf".utf8) + [0xE9, 0x0A])
        let latin1Dict = try #require(Hunspell.parse(aff: latin1Aff, dic: latin1Dic))
        #expect(latin1Dict.check("café"))

        // Tag normalization & exact case/`_`-insensitive matching (upstream `tags_match`).
        #expect(Hunspell.tagsMatch("en-US", "en_us"))
        #expect(Hunspell.tagsMatch(" en_GB ", "EN-gb"))
        #expect(!Hunspell.tagsMatch("en", "en-GB"))
        #expect(!Hunspell.tagsMatch("fr-FR", "en-US"))
        #expect(Hunspell.escapeDicWord("foo/bar") == "foo\\/bar")
    }

    @Test("LinuxSpellBackend directory discovery, preferred languages, learn, and bounds")
    func linuxSpellBackendDiscoveryAndLearn() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-spell-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let aff = "SET UTF-8\nTRY etaoinshrdlu\nSFX S Y 1\nSFX S 0 s .\n"
        let dic = "2\nhello\nworld/S\n"
        try aff.write(to: tmp.appendingPathComponent("en_US.aff"), atomically: true, encoding: .utf8)
        try dic.write(to: tmp.appendingPathComponent("en_US.dic"), atomically: true, encoding: .utf8)
        // Missing .aff companion should be ignored.
        try dic.write(to: tmp.appendingPathComponent("de_DE.dic"), atomically: true, encoding: .utf8)

        let backend = LinuxSpellBackend(dirs: [tmp], preferred: ["en-US"])
        #expect(backend.available() == ["en-US"])

        let bad = backend.misspelled(generation: 0, active: ["en-US"], text: "hello worlds wrld")
        #expect(bad.count == 1)
        #expect(bad[0] == 13..<17)

        let sugg = backend.suggest(generation: 0, active: ["en-US"], word: "wrld")
        #expect(sugg.contains("world"))

        // Learning a word marks it valid immediately.
        backend.learn("wrld")
        #expect(backend.misspelled(generation: 0, active: ["en-US"], text: "hello worlds wrld").isEmpty)

        // Symlink to a regular dictionary succeeds; symlink to a directory is rejected via resolvingSymlinksInPath().
        let symDir = tmp.appendingPathComponent("sym-dicts", isDirectory: true)
        let targetDir = tmp.appendingPathComponent("real-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: symDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: symDir.appendingPathComponent("en_GB.aff"),
            withDestinationURL: tmp.appendingPathComponent("en_US.aff")
        )
        try FileManager.default.createSymbolicLink(
            at: symDir.appendingPathComponent("en_GB.dic"),
            withDestinationURL: tmp.appendingPathComponent("en_US.dic")
        )
        try FileManager.default.createSymbolicLink(
            at: symDir.appendingPathComponent("fr_FR.aff"),
            withDestinationURL: targetDir
        )
        try FileManager.default.createSymbolicLink(
            at: symDir.appendingPathComponent("fr_FR.dic"),
            withDestinationURL: targetDir
        )
        let symBackend = LinuxSpellBackend(dirs: [symDir], preferred: ["en-GB"])
        #expect(symBackend.available().contains("en-GB"))
        #expect(!symBackend.available().contains("fr-FR"))
        #expect(symBackend.misspelled(generation: 0, active: ["en-GB"], text: "hello").isEmpty)
        #expect(symBackend.misspelled(generation: 0, active: ["en-GB"], text: "zzzzz").count == 1)

        // Symlink to an oversized regular file (> maxDictFileBytes) must be rejected after resolving symlinks.
        let bigDir = tmp.appendingPathComponent("big-sym-dicts", isDirectory: true)
        try FileManager.default.createDirectory(at: bigDir, withIntermediateDirectories: true)
        let bigTarget = tmp.appendingPathComponent("oversized.dic")
        try #require(FileManager.default.createFile(atPath: bigTarget.path, contents: Data()))
        let fh = try FileHandle(forWritingTo: bigTarget)
        try fh.truncate(atOffset: LinuxSpellBackend.maxDictFileBytes + 4096)
        try fh.close()
        try FileManager.default.createSymbolicLink(
            at: bigDir.appendingPathComponent("de_DE.aff"),
            withDestinationURL: tmp.appendingPathComponent("en_US.aff")
        )
        try FileManager.default.createSymbolicLink(
            at: bigDir.appendingPathComponent("de_DE.dic"),
            withDestinationURL: bigTarget
        )
        let bigBackend = LinuxSpellBackend(dirs: [bigDir], preferred: ["de-DE"])
        #expect(bigBackend.available() == ["de-DE"])
        // Target exceeds maxDictFileBytes, so readBounded refuses to load it -> no active dicts -> empty misspelled.
        #expect(bigBackend.misspelled(generation: 0, active: ["de-DE"], text: "zzzzz").isEmpty)

        // Locale normalization & preferred language extraction.
        #expect(LinuxSpellBackend.normalizeTag("en_US") == "en-US")
        #expect(LinuxSpellBackend.normalizeTag("zh_hans_cn") == "zh-Hans-CN")
        #expect(LinuxSpellBackend.normalizeTag("C") == nil)
        let env: [String: String] = [
            "LANGUAGE": "de_DE:en_US.UTF-8:C",
            "LANG": "fr_FR.UTF-8",
        ]
        let langs = LinuxSpellBackend.preferredLanguages { env[$0] }
        #expect(langs == ["de-DE", "en-US", "fr-FR"])
    }

    @Test("WebSpellDictStore multi-tag loading wakes only waiters for the finished tag")
    func webSpellDictStoreMultiTagIsolation() {
        var store = WebSpellDictStore<String>()
        final class Counter: @unchecked Sendable {
            var count = 0
        }
        let enWakes = Counter()
        let frWakes = Counter()

        let enWake = SpellWakeHandle { enWakes.count += 1 }
        let frWake = SpellWakeHandle { frWakes.count += 1 }

        let prep1 = store.prepare(tags: ["en-US"], wake: enWake)
        #expect(!prep1.allReady && prep1.newlyStarted == ["en-US"])
        let prep2 = store.prepare(tags: ["fr-FR"], wake: frWake)
        #expect(!prep2.allReady && prep2.newlyStarted == ["fr-FR"])

        // Finishing fr-FR returns and wakes only fr-FR's waiter, leaving en-US untouched.
        let frReadyWaiters = store.finish(tag: "fr-FR", result: "FR_DICT")
        #expect(frReadyWaiters.count == 1)
        for waiter in frReadyWaiters { waiter.notify() }
        #expect(frWakes.count == 1)
        #expect(enWakes.count == 0)

        // Finishing en-US wakes en-US's waiter.
        let enReadyWaiters = store.finish(tag: "en-US", result: "EN_DICT")
        #expect(enReadyWaiters.count == 1)
        for waiter in enReadyWaiters { waiter.notify() }
        #expect(enWakes.count == 1)
        #expect(store.activeReady(active: ["en-US", "fr-FR"]).count == 2)

        // Already-ready tags need no new fetches.
        let prep3 = store.prepare(tags: ["en-US", "fr-FR"], wake: nil)
        #expect(prep3.allReady && prep3.newlyStarted.isEmpty)
    }

    @Test("SpellPauseWatch monotonic attemptSeq clears pending wake on caret move or expiry")
    func spellPauseWatchAttemptHardening() {
        var watch = SpellPauseWatch(path: "field-1", text: "helo")
        let suppressed = watch.observe(path: "field-1", text: "helox", caret: 5, now: 1.0)
        #expect(suppressed == 5)
        #expect(watch.wakeAt != nil)

        // Moving caret settles immediately and clears pending wake.
        let moved = watch.observe(path: "field-1", text: "helox", caret: 2, now: 1.1)
        #expect(moved == nil)
        #expect(watch.wakeAt == nil)

        // Typing again schedules a fresh wake that fires after SpellPause.duration.
        _ = watch.observe(path: "field-1", text: "heloxx", caret: 6, now: 2.0)
        let (wakeAfter, repaint) = watch.tick(now: 3.0)
        #expect(wakeAfter == nil)
        #expect(repaint)
    }
}
