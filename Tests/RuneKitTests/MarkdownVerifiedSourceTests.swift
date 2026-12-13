import Foundation
import Testing
import Rune
@testable import RuneKit

@Suite("Verified Markdown source keys and bounded snapshots")
struct MarkdownVerifiedSourceTests {
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var now: UInt64 = 0
        var value: UInt64 {
            get { lock.withLock { now } }
            set { lock.withLock { now = newValue } }
        }
    }

    @Test func resolutionRequiresExactLengthAndAnIntactEpoch() {
        let key = StreamSourceKey(sourceID: 123, epoch: 1, len: 100)
        func resolve(_ epoch: UInt64?, _ length: Int?, _ actual: Int = 100) -> MarkdownStreamResolution {
            MarkdownStreamResolution.resolve(epoch: epoch, length: length, proof: key, byteCount: actual)
        }
        #expect(resolve(nil, nil, 99) == .invalidProof)
        #expect(resolve(1, 50, 99) == .invalidProof)
        #expect(resolve(nil, nil) == .miss)
        #expect(resolve(1, 100) == .exact)
        #expect(resolve(1, 64) == .append(64))
        #expect(resolve(1, 150) == .shorterPrefix)
        #expect(resolve(2, 100) == .epochMismatch)
    }

    @Test func ownerBumpsEpochOnMutationsThatInvalidatePrefixes() {
        var source = AppendableSource(sourceID: 42)
        #expect(source.isEmpty && source.epoch == 1)
        source.clear()
        source.append("Aé💚")
        #expect(source.epoch == 1 && source.len == 7)
        #expect(source.prefixKey(500) == source.streamKey())
        source.truncate(6)
        #expect(source.asStr() == "Aé" && source.epoch == 2)
        source.truncate(3)
        #expect(source.epoch == 2)
        source.truncate(2)
        #expect(source.asStr() == "A" && source.epoch == 3)
        source.replace("e\u{301}")
        source.truncate(1)
        #expect(source.asStr() == "e" && source.epoch == 5)
        source.clear()
        #expect(source.isEmpty && source.epoch == 6)
        for input in [MarkdownSource.local("é"), .owned("é"), .shared("é")] {
            #expect(input.len == 2 && !input.isEmpty)
            #expect(Markdown.fromSource(input).source == "é")
        }
    }

    @Test func exactReopenAndSameLengthRewriteUseTheirOwnSnapshots() {
        let cache = MarkdownDocCache()
        var source = AppendableSource(sourceID: 3, initial: "head\n\nabc\n\ntail")
        let first = cache.streamCached(source.asStr(), key: source.streamKey())
        #expect(first == cache.streamCached(source.asStr(), key: source.streamKey()))
        #expect(cache.verifiedHitCount == 1 && cache.fullParseCount == 1)
        let malformed = source.streamKey().withLen(0)
        let independent = cache.streamCached("distinct", key: malformed)
        #expect(independent.blocks == [.para(.init(text: "distinct"))])
        #expect(first == cache.streamCached(source.asStr(), key: source.streamKey()))
        #expect(cache.verifiedHitCount == 2)
        source.replace("head\n\nxyz\n\ntail")
        let changed = cache.streamCached(source.asStr(), key: source.streamKey())
        #expect(changed != first)
        #expect(changed.blocks[1] == .para(.init(text: "xyz")))
        #expect(first.blocks[1] == .para(.init(text: "abc")))
        #expect(cache.verifiedCount == 1)
        #expect(cache.incrementalExtendCount == 0)
        #expect(cache.gaugePayloadBytes == cache.estimatedBytes)
        #expect(cache.gaugeBytes == cache.estimatedBytes + cache.tableBytes)
    }

    @Test func stream128KiBDoesNotParseTheSettledPrefixOrRetainSourceSnapshots() {
        let cache = MarkdownDocCache()
        var source = AppendableSource(sourceID: 4)
        let paragraph = "First line with *emphasis* and [a link](/read).\nSecond line with a tail.\n\n"
        let chunk = String(repeating: paragraph, count: 8)
        while source.len < 128 * 1024 {
            source.append(chunk)
            _ = cache.streamCached(source.asStr(), key: source.streamKey())
        }
        let hits = cache.verifiedHitCount
        let before = cache.reparsedBytes
        let expected = MarkdownTailStream.parseStreaming(source.asStr(), dialect: .init())
        #expect(cache.streamCached(source.asStr(), key: source.streamKey()) == expected)
        #expect(cache.verifiedHitCount == hits + 1 && before == cache.reparsedBytes)
        #expect(cache.sourceCopiedBytes == 0)
        #expect(cache.fullParseCount == 1)
        #expect(cache.incrementalExtendCount > 200)
        #expect(cache.reparsedBytes < 2 * source.len)
        #expect(cache.currentEntryCount == 1 && cache.gaugeBytes == cache.verifiedBytes + cache.tableBytes)
    }

    @Test func copyClosuresKeepTheirPrefixThroughAppendEpochChangesAndRest() {
        let cache = MarkdownDocCache(budgetBytes: 4 << 20, frameGeneration: { 0 })
        var source = AppendableSource(sourceID: 5)
        var snapshots: [MarkdownCopySource] = []
        var values: [String] = []
        func observe() {
            let raw = source.asStr(), key = source.streamKey()
            _ = cache.cachedWithMeta(raw, dialect: .init(), streaming: true, streamKey: key, copySource: true)
            snapshots.append(cache.copySource(raw, key: key, dialect: .init(), streaming: true, transform: nil))
            values.append(raw)
        }
        for delta in ["# α\n\n", "日本語\n\n", "last line", "\r\n\r\n", "final"] {
            source.append(delta)
            observe()
            #expect(cache.sourceCopiedBytes == source.len)
        }
        observe()
        #expect(cache.sourceCopiedBytes == source.len)
        let end = source.len
        source.replace("other")
        observe()
        #expect(cache.sourceCopiedBytes == end + 5)
        cache.rest()
        #expect(cache.currentEntryCount == 0 && cache.gaugeBytes == 0)
        #expect(snapshots.map { $0.text() } == values)
    }

    @Test func shorterPrefixesInterleavedDocumentsAndDialectsDoNotCrossContaminate() {
        let cache = MarkdownDocCache()
        let a = AppendableSource(sourceID: 21, initial: "one <a>\n\nthree")
        let b = AppendableSource(sourceID: 22, initial: "two <b>\n\nfour!")
        for size in [14, 8, 2, 0, 14, 8, 14] {
            for source in [a, b] {
                for dialect in [MarkdownDialect(), .init(htmlAsText: true)] {
                    let prefix = String(source.asStr().prefix(size))
                    let key = source.prefixKey(size)
                    let parsed = cache.docCached(prefix, key: key, dialect: dialect)
                    #expect(parsed == MarkdownParser.parseDocument(prefix, dialect: dialect))
                }
            }
        }
        #expect(cache.verifiedCount == 4)
        let t = MarkdownInputTransform { _ in [.insert(at: 0, "# ")] }
        let transformed = cache.docCached(a.asStr(), key: a.streamKey(), transform: t)
        #expect(transformed == MarkdownParser.parseDocument(a.asStr(), transform: t))
        #expect(cache.verifiedCount == 5)
    }

    @Test func verifiedRowsStayBoundedWithinOneLiveCommitAndExpireAfterIdle() {
        let clock = Clock()
        clock.value = 3
        let cache = MarkdownDocCache(budgetBytes: 4 << 20, frameGeneration: { clock.value })
        for i in 0..<64 {
            let source = AppendableSource(sourceID: UInt64(i), initial: "source \(i)")
            _ = cache.streamCached(source.asStr(), key: source.streamKey())
            #expect(cache.verifiedCount <= 16 && cache.gaugeBytes == cache.verifiedBytes + cache.tableBytes)
        }
        #expect(cache.verifiedCount == 16 && cache.verifiedBytes > 0)
        clock.value = 1027
        cache.trimUnused()
        #expect(cache.verifiedCount == 16)
        clock.value = 1028
        cache.trimUnused()
        #expect(cache.currentEntryCount == 0 && cache.estimatedBytes == 0 && cache.gaugeBytes == 0)
    }

    @Test func explicitCacheClockCannotAliasALiveWindowsCommit() {
        let peer = Runtime<Int>(state: 0, viewport: Vec2(100, 100)) { _, _ in col() }
        peer.frame(at: 0)
        let clock = Clock()
        clock.value = Rune.commitGeneration()
        #expect(isLiveCommit(clock.value))
        let cache = MarkdownDocCache(budgetBytes: 4 << 20, frameGeneration: { clock.value })
        let source = AppendableSource(sourceID: 1, initial: "verified")
        _ = cache.streamCached(source.asStr(), key: source.streamKey())
        _ = cache.docCached("ordinary")
        #expect(cache.currentEntryCount == 2)
        clock.value += 1025
        cache.trimUnused()
        #expect(cache.currentEntryCount == 0)
        withExtendedLifetime(peer) {}
    }

    @Test func builderUsesBorrowedTextAndSeparateCallerKeys() {
        var src = AppendableSource(sourceID: 0xa112a, initial: "hello <name>")
        let kit = Kit.neutral(dark: false)
        let rt = Runtime<AppendableSource>(state: src, viewport: Vec2(320, 200)) { value, _ in
            Markdown.forStream(value.streamKey()).htmlAsText().selectable().copySource().buildStr(kit, value.asStr())
        }
        _ = rt.frame(at: 0)
        #expect(Markdown.forStream(src).htmlAsText().plainText() == "hello <name>")
        // The angle-bracketed unit draws with directional isolates, which
        // are absent from authored text, search and source-copy offsets.
        #expect(rt.elements().contains { $0.text == "hello \u{2066}<name>\u{2069}" })
        src.append("\n\nmore")
        rt.update(at: 1) { state, _ in state = src }
        _ = rt.frame(at: 1)
        #expect(rt.elements().contains { $0.text == "more" })
        #expect(Markdown.forStream(src).htmlAsText().blocks().count == 2)
    }
}

extension MarkdownVerifiedSourceTests {
    @Test func quietAndRestingStreamsReleaseSpareStorageWithoutLosingSnapshots() throws {
        let clock = Clock()
        clock.value = 10
        let cache = MarkdownDocCache(budgetBytes: 4 << 20, frameGeneration: { clock.value })

        func grown(_ id: UInt64) -> AppendableSource {
            var source = AppendableSource(sourceID: id, initial: String(repeating: "line\n\n", count: 64))
            for extra in ["", "Tail grows after a large prefix."] {
                source.append(extra)
                _ = cache.cachedWithMeta(source.asStr(), dialect: .init(), streaming: true,
                                         streamKey: source.streamKey(), copySource: true)
            }
            return source
        }

        let quiet = grown(7)
        let quietKey = quiet.streamKey()
        let oldSnapshot = cache.copySource(quiet.asStr(), key: quietKey, dialect: .init(), streaming: true, transform: nil)
        let before = try #require(cache.verifiedCapacities(quietKey))
        let cost = cache.verifiedBytes
        cache.trimUnused()
        #expect(cache.verifiedCapacities(quietKey) == before)
        clock.value += 63
        cache.trimUnused()
        #expect(cache.verifiedCapacities(quietKey) == before)
        clock.value += 1
        cache.trimUnused()
        let after = try #require(cache.verifiedCapacities(quietKey))
        #expect(after[3] < before[3])
        #expect(after[0...2].reduce(0, +) < before[0...2].reduce(0, +))
        #expect(cache.verifiedBytes < cost)
        #expect(cache.gaugeBytes == cache.verifiedBytes + cache.tableBytes)
        #expect(oldSnapshot.text() == quiet.asStr())

        for id in 10..<22 {
            let source = AppendableSource(sourceID: UInt64(id), initial: "old \(id)")
            _ = cache.streamCached(source.asStr(), key: source.streamKey())
        }
        clock.value += 1
        let active = grown(23)
        let activeKey = active.streamKey()
        let snapshot = cache.copySource(active.asStr(), key: activeKey, dialect: .init(), streaming: true, transform: nil)
        let activeBefore = try #require(cache.verifiedCapacities(activeKey))
        let mapCapacity = cache.verifiedCapacity
        cache.rest()
        let activeAfter = try #require(cache.verifiedCapacities(activeKey))
        #expect(cache.verifiedCount == 1)
        #expect(cache.verifiedCapacity < mapCapacity)
        #expect(activeAfter == after)
        #expect(activeAfter[3] < activeBefore[3])
        #expect(cache.verifiedCapacities(quietKey) == nil)
        #expect(snapshot.text() == active.asStr())
        #expect(oldSnapshot.text() == quiet.asStr())
        #expect(cache.gaugeBytes == cache.verifiedBytes + cache.tableBytes)
    }

    @Test func recentPrefixesRetainOnlyOneWindowPerModeAndReleaseTheBuffer() {
        let clock = Clock()
        clock.value = 8
        let cache = MarkdownDocCache(budgetBytes: 4 << 20, frameGeneration: { clock.value })
        for n in 0..<16 { _ = cache.docCached("regular \(n)") }
        clock.value += 1
        for n in 0..<16 { _ = cache.streamCached("stream \(n)") }
        let capacity = cache.recentCapacity
        #expect(cache.recentSources(streaming: false).count == MarkdownDocCache.recentLimit)
        #expect(cache.recentSources().count == MarkdownDocCache.recentLimit)
        cache.rest()
        #expect(cache.recentSources(streaming: false).isEmpty)
        #expect(cache.recentSources().count == MarkdownDocCache.recentLimit)
        #expect(cache.recentCapacity < capacity)
        clock.value += 1
        cache.rest()
        #expect(cache.recentCapacity == 0)
        #expect(cache.estimatedBytes == 0)
    }

    #if !os(WASI)
    @Test func elapsedTimeKeepsLiveAndPreviousSiblingStreamsButTrimsStaleOwners() throws {
        let cache = MarkdownDocCache()
        let shared = AppendableSource(sourceID: 40, initial: "shared")
        let retired = AppendableSource(sourceID: 41, initial: "retired")
        let a = Runtime(state: true, viewport: Vec2(100, 100)) { visible, _ in
            if visible { _ = cache.streamCached(shared.asStr(), key: shared.streamKey()) }
            return col()
        }
        let b = Runtime(state: true, viewport: Vec2(100, 100)) { visible, _ in
            if visible {
                _ = cache.streamCached(shared.asStr(), key: shared.streamKey())
                _ = cache.streamCached(retired.asStr(), key: retired.streamKey())
            }
            return col()
        }
        _ = a.frame(at: 0)
        _ = b.frame(at: 0)
        b.update(at: 1) { value, _ in value = false }
        _ = b.frame(at: 1)
        let expired = ProcessInfo.processInfo.systemUptime + BudgetCache<Int, Int>.staleWallAge + 1
        cache.trimUnused(atWall: expired)
        #expect(cache.verifiedCapacities(retired.streamKey()) == nil)
        #expect(cache.verifiedCapacities(shared.streamKey()) != nil)
        a.update(at: 2) { value, _ in value = false }
        _ = a.frame(at: 2)
        cache.trimUnused(atWall: expired + 5)
        #expect(cache.verifiedCount == 0)
        #expect(cache.gaugePayloadBytes == 0)
        // Soft trim can keep a small bucket table. Rest returns it too.
        #expect(cache.verifiedCapacity <= 8)
        #expect(cache.gaugeBytes == cache.tableBytes)
        cache.rest()
        #expect(cache.gaugeBytes == 0)
        withExtendedLifetime((a, b)) {}
    }
    #endif
}
