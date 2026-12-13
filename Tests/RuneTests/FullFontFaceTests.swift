import Foundation
import Testing
@testable import Rune

@Suite("Runtime font arrival, shared sources and PUA routing")
struct FullFontFaceTests {
    @Test func puaCutsRespectSpanAndPlatformPrecedence() {
        #expect(appendPUA(["Sans", "ICONS", "Rune Platform", "RUNE PLATFORM"], ["Icons", "Marks"])
                == ["Sans", "ICONS", "Marks", "Rune Platform", "RUNE PLATFORM"])
        #expect(appendPUA(["Rune Platform"], ["Icons"]) == ["Icons", "Rune Platform"])
        #expect(appendPUA([], ["Upper", "Lower"]) == ["Upper", "Lower"])
        let text = "x\u{E0A0}\u{F120}\u{F0001}y"
        let segments = ShapeStyles.segments(text: text, spanStyles: [], scriptRuns: [],
            extraCuts: [4, 7], puaRanges: puaRanges(text))
        #expect(segments.map(\.range) == [1..<4, 4..<7, 7..<11])
        #expect(segments.allSatisfy { $0.pua })
        let mix = ShapeStyles.segments(text: text, spanStyles: [], scriptRuns: [(0..<4, "Latn")],
            puaRanges: puaRanges(text))
        #expect(mix.map(\.range) == [0..<1, 1..<4, 4..<11])
        #expect(mix.map(\.pua) == [false, true, true])
        #expect(mix.map(\.script) == ["Latn", "Latn", nil])
    }

    @Test func sourceCacheIsOrderedAndBounded() throws {
        let cache = CustomFontCache()
        let a = Data([1]), b = Data([2])
        #expect(cache.getOrInit([]) { SharedFontSet([]) } == nil)
        let ab = try #require(cache.getOrInit([a, b]) { SharedFontSet([]) })
        let ba = try #require(cache.getOrInit([b, a]) { SharedFontSet([]) })
        #expect(ab !== ba)
        #expect(cache.getOrInit([a, b]) { SharedFontSet([]) } === ab)
        for n in 0..<(CustomFontCache.maxCustomFontSets - 2) {
            #expect(cache.getOrInit([Data([UInt8(n)])]) { SharedFontSet([]) } != nil)
        }
        #expect(cache.count == CustomFontCache.maxCustomFontSets)
        #expect(cache.getOrInit([Data([99])]) { SharedFontSet([]) } == nil)
        #expect(cache.getOrInit([b, a]) { SharedFontSet([]) } === ba)
    }

    #if !os(WASI)
    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var entries = Set<ObjectIdentifier>()
        private var count = 0
        func recordBuild() { lock.withLock { count += 1 } }
        func record(_ set: SharedFontSet) { _ = lock.withLock { entries.insert(ObjectIdentifier(set)) } }
        var values: [Int] { lock.withLock { [entries.count, count] } }
    }

    @Test func sameSourcesInitializeOnceAcrossThreads() {
        let cache = CustomFontCache(), seen = Seen()
        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            if let value = cache.getOrInit([Data([1, 2])], build: {
                seen.recordBuild()
                return SharedFontSet([])
            }) {
                seen.record(value)
            }
        }
        #expect(seen.values == [1, 1])
    }

    private static func source(_ name: String) throws -> Data {
        try Data(contentsOf: #require(DefaultFonts.fontURL(named: name)))
    }

    @Test func registryRejectsInvalidDataAndCoalescesByContent() throws {
        let faces = FullFaceRegistry()
        let inter = try Self.source("Inter-Regular")
        let mono = try Self.source("IBMPlexMono-Regular")
        #expect(!faces.add(Data()).added)
        #expect(!faces.add(Data("not a font".utf8)).added)
        #expect(!faces.add(inter, maxBytes: inter.count - 1).added)
        #expect(!faces.add(Data("wOF2bad".utf8)).added)
        #expect(faces.count == 0)
        let arrived = faces.arrive([inter, Data(), mono, Data(Array(inter))])
        #expect(arrived.families == ["Inter", "IBM Plex Mono"])
        #expect(arrived.added == 2)
        let again = faces.add(Data(Array(inter)))
        #expect(again.families == ["Inter"])
        #expect(!again.added)
        #expect(faces.count == 2)
        #expect(faces.since(1).first?.families == ["IBM Plex Mono"])
        #expect(faces.since(2).isEmpty)
        #expect(faces.data == [inter, mono])
    }

    @Test func ownedFacesShareStorageRespectLimitsAndPublishInOneBatch() throws {
        let inter = try Self.source("Inter-Regular")
        let mono = try Self.source("IBMPlexMono-Regular")
        let raw = try #require(decodeOwnedFace(inter, maxBytes: inter.count))
        #expect(inter.withUnsafeBytes { lhs in raw.withUnsafeBytes { rhs in lhs.baseAddress == rhs.baseAddress } })
        #expect(decodeOwnedFace(inter, maxBytes: inter.count - 1) == nil)
        #expect(decodeOwnedFace(Data()) == nil)
        #expect(decodeOwnedFace(Data("wOF2corrupt".utf8)) == nil)
        #expect(!arriveOne(Data()).added)

        let registry = FullFaceRegistry()
        var seen = [[Data]]()
        let batch = registry.arrive([inter, mono, inter, Data()]) { _ in
            seen.append(registry.data)
        }
        #expect(batch.families == ["Inter", "IBM Plex Mono"] && batch.added == 2)
        #expect(seen == [[inter, mono], [inter, mono]])
        let again = registry.arrive([mono, inter]) { _ in Issue.record("Duplicate face published twice") }
        #expect(again.families == ["IBM Plex Mono", "Inter"] && again.added == 0)
    }

    /// Use two copies of Inter with disjoint single-character cmap format 12
    /// tables. The small and wide glyphs are 'i' and 'M' in the bundled face.
    /// Local face registration recalculates checksums when it rebinds names.
    static func subset(_ unicode: UInt32, _ glyph: UInt32) throws -> Data {
        var bytes = try source("Inter-Regular")
        let needle = Data("Inter".utf8.flatMap { [UInt8(0), $0] })
        let alias = Data("Puaux".utf8.flatMap { [UInt8(0), $0] })
        while let match = bytes.range(of: needle) { bytes.replaceSubrange(match, with: alias) }
        let tables = Int(bytes[4]) * 256 + Int(bytes[5])
        let table = try #require((0..<tables).map { 12 + 16 * $0 }.first {
            bytes[$0..<($0 + 4)] == Data("cmap".utf8)
        })
        func word(_ n: UInt32) -> [UInt8] { withUnsafeBytes(of: n.bigEndian) { Array($0) } }
        let cmap: [UInt32] = [1, 0x0003000a, 12, 0x000c0000, 28, 0, 1, unicode, unicode, glyph]
        while bytes.count % 4 != 0 { bytes.append(0) }
        bytes.replaceSubrange((table + 8)..<(table + 12), with: word(UInt32(bytes.count)))
        bytes.replaceSubrange((table + 12)..<(table + 16), with: word(UInt32(cmap.count * 4)))
        bytes.append(contentsOf: cmap.flatMap(word))
        return bytes
    }

    @Test func sameFamilySubsetsBothReachTheNativeShaper() throws {
        let a = try Self.subset(0xe0a0, 689), b = try Self.subset(0xf120, 292)
        let mono = try Self.source("IBMPlexMono-Regular")
        let system = TextSystem(config: FontConfig().fonts([mono]).lazyPUAFonts([a, b])
            .families("IBM Plex Mono", "IBM Plex Mono").systemFonts(false))
        let style = TextStyle(size: 32)
        let before = system.currentFontEpoch
        #expect(system.localFontSelection?.faces["puaux"] == nil)
        let text = "\u{E0A0}\u{F120}"
        let shaped = system.shape(text: text, style: style, maxWidth: nil, pixelScale: 1)
        let selected = try #require(system.localFontSelection)
        #expect(selected.faces["puaux"]?.count == 2)
        #expect(selected.nativeCandidates("Puaux", weight: 400, italic: false).count == 2)
        #expect(selected.pua == ["Puaux"])
        #expect(before != system.currentFontEpoch)
        #if os(Linux) || canImport(CoreText)
        let reference = TextSystem(config: FontConfig().fonts([try Self.source("Inter-Regular")]).systemFonts(false))
        let expected = reference.shape(text: "iM", style: style, maxWidth: nil, pixelScale: 1)
        #expect(abs(shaped.size.x - expected.size.x) < 0.25)
        #expect(shaped.glyphs.count == 2)
        #endif
    }

    #if os(macOS) || os(Linux) || os(Windows)
    @Test func arrivalIsSharedAcrossWindowsAndNotIsolatedCollections() async {
        await #expect(processExitsWith: .success) { try Self.checkWindowArrival() }
    }

    private static func checkWindowArrival() throws {
        func window() -> Runtime<Int> {
            Runtime(state: 0, viewport: Vec2(200, 100), pixelScale: 1) { _, _ in
                text("iM").size(120, 40)
            }
        }
        let a = window(), b = window()
        let local = TextSystem(config: FontConfig().bundledFonts(false))
        _ = a.frame(at: 0)
        _ = b.frame(at: 0)
        let first = try Self.subset(0xe0a0, 689)
        let second = try Self.subset(0xf120, 292)
        #expect(a.addStaticFont(first) == ["Puaux"])
        #expect(!a.textSystem.fullFacesBehind)
        #expect(a.hasPendingCommit)
        #expect(b.textSystem.fullFacesBehind)
        #expect(b.hasPendingCommit)
        _ = a.frame(at: 0.1)
        _ = b.frame(at: 0.1)
        #expect(!b.textSystem.fullFacesBehind)
        #expect(b.textSystem.localFontSelection?.faces["puaux"]?.count == 1)
        var tx = Tx()
        #expect(tx.addFont(first) == ["Puaux"])
        #expect(tx.addedFonts.isEmpty)
        #expect(tx.addStaticFont(second) == ["Puaux"])
        #expect(tx.addedFonts.count == 1)
        #expect(b.textSystem.fullFacesBehind)
        #expect(b.textSystem.followFullFaces())
        #expect(!b.textSystem.followFullFaces())
        #expect(b.textSystem.localFontSelection?.faces["puaux"]?.count == 1)
        #expect(!local.fullFacesBehind)
        #expect(!local.followFullFaces())
        #expect(local.localFontSelection?.faces["puaux"] == nil)
    }
    #endif
    #endif
}
