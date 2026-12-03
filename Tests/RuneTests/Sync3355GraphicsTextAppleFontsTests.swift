import Foundation
import Testing
@testable import Rune

/// Upstream 1271a38ee (rune-text parts): `apple_names_tests.rs`, `chinese_tests.rs`,
/// `color_glyph/faces_tests.rs`, `color_glyph/sbix_tests.rs`.
@Suite("Sync3355GraphicsText: Apple system fonts, Chinese fallbacks, colour faces, sbix")
struct Sync3355GraphicsTextAppleFontsTests {
    typealias Names = AppleSystemFontNames

    // MARK: apple_names_tests.rs

    @Test("The system font's names stand for its faces on both platforms")
    func systemFontNames() {
        for name in ["System Font", ".SF NS", ".SF UI"] { #expect(Names.systemFamily(name) == .ui, "\(name)") }
        for name in [".SF NS Mono", ".SF UI Mono"] { #expect(Names.systemFamily(name) == .uiMono, "\(name)") }
        for name in ["Menlo", "SF Pro", ".SF Arabic", ".SF NSMono", ".SF UIMono", ".SF NS ", ".SF UI ", ".SF", "system font", ""] {
            #expect(Names.systemFamily(name) == nil, "\(name)")
        }
    }

    @Test("Any family named after the UI font's is a file beside it")
    func uiSiblings() {
        for (name, rest, suffix) in [
            (".SF NS Rounded", "Rounded", "Rounded"), (".SF UI Rounded", "Rounded", "Rounded"),
            (".SF NS Symbols", "Symbols", "Symbols"), (".SF UI Symbols", "Symbols", "Symbols"),
            (".SF NS Compact Rounded", "Compact Rounded", "CompactRounded"),
            (".SF UI Compact Rounded", "Compact Rounded", "CompactRounded"),
        ] {
            #expect(Names.systemFamily(name) == .uiSibling(rest), "\(name)")
            #expect(Names.SystemFace.uiSibling(rest).suffix == suffix, "\(name)")
        }
        #expect(Names.SystemFace.ui.suffix == nil)
        #expect(Names.SystemFace.uiMono.suffix == "Mono")
        #expect(Names.siblingFile(uiStem: "SFNS", suffix: "Mono") == "SFNSMono.ttf")
        #expect(Names.siblingFile(uiStem: "SFNS", suffix: "MonoItalic") == "SFNSMonoItalic.ttf")
        #expect(Names.siblingFile(uiStem: "SFUI", suffix: "Mono") == "SFUIMono.ttf")
        #expect(Names.siblingFile(uiStem: "SFUI", suffix: "Rounded") == "SFUIRounded.ttf")
    }

    @Test("Hidden families add only their own file; public families add the rest of the family")
    func fallbackFiles() {
        let own = "/System/Library/Fonts/Core/SFArabic.ttf"
        for family in [".SF Arabic", ".PingFang UI SC", ".AppleSystemUIFont"] {
            var matched = false
            #expect(Names.fallbackFiles(own: own, family: family, byName: { _ in matched = true; return [] }) == [own])
            #expect(Names.fallbackFiles(own: nil, family: family, byName: { _ in matched = true; return [] }).isEmpty)
            #expect(!matched, "\(family) matched by name")
        }
        let family: (String) -> [String] = { name in
            #expect(name == "Hiragino Sans")
            return ["W3.ttc", "W4.ttc"]
        }
        #expect(Names.fallbackFiles(own: "W4.ttc", family: "Hiragino Sans", byName: family) == ["W4.ttc", "W3.ttc"])
        #expect(Names.fallbackFiles(own: nil, family: "Hiragino Sans", byName: family) == ["W3.ttc", "W4.ttc"])
    }

    @Test("Last resort and PingFang are known by their resolved names")
    func lastResortAndPingFang() {
        #expect(Names.isLastResort(".LastResort"))
        #expect(Names.isLastResort("LastResort"))
        for family in [".SF Arabic", "Last Resort Sans", "", "."] { #expect(!Names.isLastResort(family), "\(family)") }
        for family in ["PingFang SC", "PingFang HK", ".PingFang UI SC", ".PingFang UI TC"] {
            #expect(Names.isPingFang(family: family, file: nil))
            #expect(Names.isPingFang(family: family, file: "/System/Library/Fonts/Hiragino Sans GB.ttc"))
        }
        for file in ["/System/Library/PrivateFrameworks/FontServices.framework/CorePrivate/PingFangUI.ttc", "/System/Library/Fonts/PingFang.ttc"] {
            #expect(Names.isPingFang(family: "Heiti SC", file: file), "\(file)")
        }
        for family in ["Hiragino Sans GB", "Heiti SC", ".Hiragino Kaku Gothic Interface", ".AppleSimplifiedChineseFont"] {
            #expect(!Names.isPingFang(family: family, file: nil))
            #expect(!Names.isPingFang(family: family, file: "/System/Library/Fonts/STHeiti Light.ttc"))
            #expect(!Names.isPingFang(family: family, file: "/Fonts/PingFang/Other.ttc"), "a folder's name is not the file's")
        }
    }

    @Test("Chinese candidates follow the locale, then PingFang's variant")
    func chineseCandidates() {
        let simplified = ["Hiragino Sans GB", "Heiti SC", "Heiti TC"]
        let traditional = ["Heiti TC", "Heiti SC", "Hiragino Sans GB"]
        #expect(Names.cjkCandidates(family: ".PingFang UI SC", locale: nil) == simplified)
        #expect(Names.cjkCandidates(family: "PingFang SC", locale: nil) == simplified)
        #expect(Names.cjkCandidates(family: ".PingFang UI TC", locale: nil) == traditional)
        #expect(Names.cjkCandidates(family: "PingFang HK", locale: nil) == traditional)
        #expect(Names.cjkCandidates(family: "PingFang MO", locale: nil) == traditional)
        for locale in ["zh-Hans", "zh-Hans-CN", "zh-CN", "zh", "en"] {
            #expect(Names.cjkCandidates(family: ".PingFang UI SC", locale: locale) == simplified, "\(locale)")
        }
        for locale in ["zh-Hant", "zh-Hant-TW", "zh-TW", "zh-HK", "zh-MO"] {
            #expect(Names.cjkCandidates(family: ".PingFang UI SC", locale: locale) == traditional, "\(locale)")
            #expect(Names.cjkCandidates(family: ".PingFang UI TC", locale: locale) == traditional, "\(locale)")
        }
    }

    // MARK: chinese_tests.rs

    private final class System {
        let families: [String: [String]]
        var lookups = 0
        init(_ families: [String: [String]]) { self.families = families }
        func family(_ state: inout ChineseFallbacks<UInt32>, _ pingfang: String, _ locale: String?) -> [String]? {
            state.family(Names.cjkCandidates(family: pingfang, locale: locale)) { name in
                lookups += 1
                return families[name] ?? []
            }
        }
    }

    private static let mac: [String: [String]] = [
        "Hiragino Sans GB": ["Hiragino Sans GB.ttc"],
        "Heiti SC": ["STHeiti Light.ttc", "STHeiti Medium.ttc"],
        "Heiti TC": ["STHeiti Light.ttc", "STHeiti Medium.ttc"],
    ]

    @Test("The first candidate with files is chosen, once per Simplified/Traditional list")
    func chineseFamilyResolution() {
        let system = System(Self.mac)
        var state = ChineseFallbacks<UInt32>()
        #expect(system.family(&state, ".PingFang UI SC", nil) == ["Hiragino Sans GB.ttc"])
        #expect(system.family(&state, ".PingFang UI SC", "zh-Hant") == ["STHeiti Light.ttc", "STHeiti Medium.ttc"])
        var fresh = ChineseFallbacks<UInt32>()
        #expect(System(["Heiti SC": ["STHeiti Light.ttc"]]).family(&fresh, "PingFang SC", "zh-Hans") == ["STHeiti Light.ttc"])
        var none = ChineseFallbacks<UInt32>()
        #expect(System([:]).family(&none, "PingFang SC", nil) == nil)

        for (families, lookups) in [(Self.mac, 1), ([:], 3)] {
            let sys = System(families)
            var st = ChineseFallbacks<UInt32>()
            let first = sys.family(&st, ".PingFang UI SC", "zh-Hans")
            #expect(sys.lookups == lookups)
            for locale in ["zh-Hans", nil, "zh-CN", "en"] { #expect(sys.family(&st, ".PingFang UI SC", locale) == first) }
            #expect(sys.lookups == lookups, "asked again")
        }

        let both = System(Self.mac)
        var st = ChineseFallbacks<UInt32>()
        _ = both.family(&st, ".PingFang UI SC", nil)
        _ = both.family(&st, ".PingFang UI TC", nil)
        #expect(both.lookups == 2)
        _ = both.family(&st, ".PingFang UI SC", "zh-TW")
        _ = both.family(&st, "PingFang HK", nil)
        #expect(both.lookups == 2)
    }

    @Test("A cascade is listed once per locale and the lists kept are bounded")
    func cascadeBounds() {
        var state = ChineseFallbacks<UInt32>()
        var builds = 0
        func cascade(_ locale: String?, _ fonts: [UInt32]) -> [UInt32] {
            state.cascade(locale) { builds += 1; return fonts }
        }
        #expect(cascade(nil, [1, 2]) == [1, 2])
        #expect(cascade(nil, [9]) == [1, 2], "the list kept")
        #expect(cascade("zh-Hant", [3]) == [3])
        #expect(cascade("zh-Hant", [9]) == [3])
        #expect(builds == 2)
        let long = (0..<UInt32(2 * ChineseFallbacks<UInt32>.maxCascade)).map { $0 }
        #expect(cascade("ja", long).count == ChineseFallbacks<UInt32>.maxCascade)
        for i in 0..<(ChineseFallbacks<UInt32>.maxLocales - 3) { _ = cascade("l\(i)", [0]) }
        #expect(builds == ChineseFallbacks<UInt32>.maxLocales)
        #expect(cascade(nil, [7]) == [1, 2], "still kept at the bound")
        _ = cascade("one-more", [0])
        #expect(cascade(nil, [7]) == [7], "listed again")

        var s = ChineseFallbacks<UInt32>()
        let simplified = Names.cjkCandidates(family: ".PingFang UI SC", locale: nil)
        #expect(s.cachedFamily(simplified) == nil)
        s.storeFamily(simplified, chosen: nil)
        #expect(s.cachedFamily(simplified) == .some(nil))
        s.storeFamily(simplified, chosen: ["Late.ttc"])
        #expect(s.cachedFamily(simplified) == .some(nil), "duplicate store does not overwrite")
        #expect(s.cachedCascade("zh-Hans") == nil)
        #expect(s.storeCascade("zh-Hans", fonts: [10, 20]) == [10, 20])
        #expect(s.cachedCascade("zh-Hans") == [10, 20])
    }

    // MARK: faces_tests.rs

    @Test("Colour faces open once, are bounded, evict LRU, and remember failures")
    func colorFaces() {
        var opened = 0
        func get(_ faces: inout ColorGlyphFaces<UInt32>, _ blob: UInt64, _ index: UInt32) -> UInt32? {
            faces.get(ColorGlyphFaceKey(blob: blob, index: index)) { opened += 1; return index }
        }
        var faces = ColorGlyphFaces<UInt32>()
        #expect(get(&faces, 7, 0) == 0)
        #expect(get(&faces, 7, 0) == 0)
        #expect(opened == 1 && faces.count == 1)
        #expect(get(&faces, 7, 1) == 1)
        #expect(get(&faces, 8, 0) == 0)
        #expect(opened == 3 && faces.count == 3)

        var bounded = ColorGlyphFaces<UInt32>()
        for blob in 0..<UInt64(3 * ColorGlyphFaces<UInt32>.maxFaces) {
            _ = get(&bounded, blob, 0)
            #expect(bounded.count <= ColorGlyphFaces<UInt32>.maxFaces)
        }
        #expect(bounded.count == ColorGlyphFaces<UInt32>.maxFaces)

        var lru = ColorGlyphFaces<UInt32>()
        for blob in 0..<UInt64(ColorGlyphFaces<UInt32>.maxFaces) { _ = get(&lru, blob, 0) }
        _ = get(&lru, 0, 0)
        _ = get(&lru, 100, 0)
        let count = opened
        _ = get(&lru, 0, 0)
        #expect(opened == count, "the face used again stayed")
        _ = get(&lru, 1, 0)
        #expect(opened == count + 1, "the face used longest ago left and is opened again")

        var failing = ColorGlyphFaces<UInt32>()
        var asked = 0
        for _ in 0..<3 {
            #expect(failing.get(ColorGlyphFaceKey(blob: 7, index: 0)) { asked += 1; return nil } == nil)
        }
        #expect(asked == 1 && failing.count == 1)
    }

    @Test("unpremultiplyRGBA converts partial alpha and leaves opaque and clear alone")
    func unpremultiply() {
        var px: [UInt8] = [0, 0, 0, 0, 120, 60, 30, 255, 64, 32, 16, 128, 200, 100, 50, 100]
        SbixTable.unpremultiplyRGBA(&px)
        #expect(Array(px[0..<4]) == [0, 0, 0, 0])
        #expect(Array(px[4..<8]) == [120, 60, 30, 255])
        #expect(Array(px[8..<12]) == [128, 64, 32, 128])
        #expect(Array(px[12..<16]) == [255, 255, 128, 100])
    }

    // MARK: sbix_tests.rs

    private typealias StrikeGlyph = (tag: String, data: [UInt8])?

    private static func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

    private static func strike(_ ppem: UInt16, _ glyphs: [StrikeGlyph]) -> [UInt8] {
        var out: [UInt8] = [UInt8(ppem >> 8), UInt8(ppem & 0xFF), 0, 72]
        var at = 4 + (glyphs.count + 1) * 4
        var images: [UInt8] = []
        for glyph in glyphs {
            out += be32(at)
            if let glyph {
                images += [0, 0, 0, 0] + Array(glyph.tag.utf8) + glyph.data
                at += 8 + glyph.data.count
            }
        }
        out += be32(at)
        return out + images
    }

    private static func table(_ strikes: [(UInt16, [StrikeGlyph])]) -> [UInt8] {
        var out: [UInt8] = [0, 1, 0, 1] + be32(strikes.count)
        var at = 8 + strikes.count * 4
        let bodies = strikes.map { strike($0.0, $0.1) }
        for body in bodies {
            out += be32(at)
            at += body.count
        }
        return out + bodies.flatMap { $0 }
    }

    @Test("sbix foreign images: non-PNG, missing, PNG-only, any strike, dupe one step, cut tables")
    func sbixForeignImages() {
        let mixed = Self.table([(160, [nil, ("emjc", [1, 2, 3]), ("png ", [4, 5]), ("jpg ", [6])])])
        #expect(SbixTable.foreignImage(mixed, glyph: 1))
        #expect(!SbixTable.foreignImage(mixed, glyph: 2), "bitmap decoder draws a PNG")
        #expect(SbixTable.foreignImage(mixed, glyph: 3))

        let sparse = Self.table([(160, [nil, ("emjc", [1])])])
        #expect(!SbixTable.foreignImage(sparse, glyph: 0))
        #expect(!SbixTable.foreignImage(sparse, glyph: 400))
        #expect(!SbixTable.foreignImage(sparse, glyph: .max))

        let pngs = Self.table([
            (20, [("png ", [1]), ("png ", [2])]),
            (40, [("png ", [3]), ("dupe", [0, 0])]),
            (160, [("png ", [5]), nil]),
        ])
        #expect(!SbixTable.foreignImage(pngs, glyph: 0))
        #expect(!SbixTable.foreignImage(pngs, glyph: 1))

        let any = Self.table([
            (20, [nil, ("png ", [1])]),
            (40, [("png ", [1]), ("png ", [1])]),
            (160, [("emjc", [1]), ("emjc", [1])]),
        ])
        #expect(SbixTable.foreignImage(any, glyph: 0))
        #expect(SbixTable.foreignImage(any, glyph: 1))
        #expect(SbixTable.foreignImage(Self.table([(20, [("emjc", [1])]), (160, [("png ", [1])])]), glyph: 0))

        let dupes = Self.table([(160, [
            ("dupe", [0, 2]), ("dupe", [0, 0]), ("emjc", [9]), ("dupe", [0, 4]), nil,
            ("dupe", [0, 6]), ("png ", [7]), ("dupe", [0, 5]), ("dupe", [1, 0]),
        ])])
        #expect(SbixTable.foreignImage(dupes, glyph: 0))
        #expect(SbixTable.foreignImage(dupes, glyph: 1))
        #expect(!SbixTable.foreignImage(dupes, glyph: 3))
        #expect(!SbixTable.foreignImage(dupes, glyph: 5))
        #expect(SbixTable.foreignImage(dupes, glyph: 7))
        #expect(!SbixTable.foreignImage(dupes, glyph: 8))

        let cut = Self.table([(160, [("emjc", [1, 2, 3])])])
        #expect(SbixTable.foreignImage(cut, glyph: 0))
        for len in 0..<(cut.count - 3) {
            #expect(!SbixTable.foreignImage(Array(cut[..<len]), glyph: 0), "cut to \(len) bytes")
        }
        let standIn = Self.table([(160, [("dupe", [0, 1]), ("emjc", [1])])])
        #expect(SbixTable.foreignImage(standIn, glyph: 0))
        let id = standIn.count - 9 - 2
        #expect(Array(standIn[(id - 4)..<id]) == Array("dupe".utf8))
        #expect(!SbixTable.foreignImage(Array(standIn[..<(id + 1)]), glyph: 0))
        var many = cut
        many.replaceSubrange(4..<8, with: [0xFF, 0xFF, 0xFF, 0xFF])
        #expect(SbixTable.foreignImage(many, glyph: 0))
    }
}
