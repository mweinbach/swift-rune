import Foundation
import Testing
@testable import Rune
import RuneKit

/// Builds two private faces from the checked-in Inter. One includes AAT
/// optical tracking. The other maps only Latin glyphs so U+202F falls back.
private enum MarkdownPadFont {
    private static func short(_ n: Int) -> [UInt8] {
        [UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)]
    }

    private static func word(_ n: Int) -> [UInt8] { short(n >> 16) + short(n) }

    private static func read(_ data: [UInt8], _ start: Int, _ count: Int = 4) -> Int {
        data[start..<(start + count)].reduce(0) { $0 * 256 + Int($1) }
    }

    private static func nameTable(_ family: String) -> [UInt8] {
        let names = [(1, family), (2, "Regular"), (4, family), (6, family), (16, family)]
        var result = short(0) + short(names.count) + short(6 + names.count * 12)
        var storage: [UInt8] = []
        for (id, value) in names {
            let bytes = value.utf16.flatMap { short(Int($0)) }
            result += [3, 1, 0x0409, id, bytes.count, storage.count].flatMap(short)
            storage += bytes
        }
        return result + storage
    }

    private static func latinCmap(_ cmap: [UInt8]) throws -> [UInt8] {
        let offsets = (0..<read(cmap, 2, 2)).map { read(cmap, 8 + 8 * $0) }
        let offset = try #require(offsets.first { read(cmap, $0, 2) == 12 })
        var groups: [UInt8] = []
        for index in 0..<read(cmap, offset + 12) {
            let record = offset + 16 + index * 12
            if read(cmap, record + 4) < 0x0200 {
                groups += cmap[record..<(record + 12)]
            }
        }
        try #require(!groups.isEmpty)
        let header = [0, 1, 3, 10].flatMap(short) + word(12)
        return header + [0x000C0000, 16 + groups.count, 0, groups.count / 12].flatMap(word) + groups
    }

    static func fonts() throws -> [Data] {
        let source = try #require(DefaultFonts.fontURL(named: "Inter-Regular"))
        let bytes = [UInt8](try Data(contentsOf: source))
        var tables: [String: [UInt8]] = [:]
        for i in 0..<read(bytes, 4, 2) {
            let record = 12 + 16 * i
            let tag = String(decoding: bytes[record..<(record + 4)], as: UTF8.self)
            let start = read(bytes, record + 8)
            tables[tag] = Array(bytes[start..<(start + read(bytes, record + 12))])
        }
        var fallback = tables
        fallback["name"] = nameTable("NoNarrow5436")
        fallback["cmap"] = try latinCmap(#require(tables["cmap"]))
        tables["name"] = nameTable("TrakSans5436")
        tables["STAT"] = [1, 1, 8, 0, 0, 0, 0, 0, 0, 2].flatMap(short)
        // One tracking curve with signed advances at 12, 13, 14, 24 and 28 pt.
        let trak = [1, 0, 0, 12, 0, 0, 1, 5, 0, 28, 0, 0, 0, 48].flatMap(short)
        let sizes = [12, 13, 14, 24, 28].flatMap { word($0 << 16) }
        tables["trak"] = trak + sizes + [0, -12, -22, 6, 28].flatMap(short)
        return [assemble(tables), assemble(fallback)]
    }

    private static func assemble(_ tables: [String: [UInt8]]) -> Data {
        let count = tables.count
        let log = Int.bitWidth - 1 - count.leadingZeroBitCount
        let search = (1 << log) * 16
        var file = word(0x00010000) + [count, search, log, 16 * count - search].flatMap(short)
        func checksum(_ bytes: [UInt8]) -> UInt32 {
            var result: UInt32 = 0
            for start in stride(from: 0, to: bytes.count, by: 4) {
                result &+= UInt32(read(bytes, start))
            }
            return result
        }
        var body: [UInt8] = []
        var adjustment = 0
        for (tag, bytes) in tables.sorted(by: { $0.key < $1.key }) {
            let offset = 12 + count * 16 + body.count
            var data = bytes
            if tag == "head" {
                adjustment = offset + 8
                data.replaceSubrange(8..<12, with: word(0))
            }
            while data.count % 4 != 0 { data.append(0) }
            file += Array(tag.utf8) + word(Int(checksum(data))) + word(offset) + word(bytes.count)
            body += data
        }
        file += body
        let value = 0xB1B0AFBA &- checksum(file)
        file.replaceSubrange(adjustment..<(adjustment + 4), with: word(Int(value)))
        return Data(file)
    }
}

@Suite("Markdown inline padding with fallback and AAT fonts")
@MainActor
struct MarkdownPadFontTests {
    private struct Case {
        var source: String
        var pad: Float = 3.5
        var font: TextStyle
        var rowBubble: Bool = false
        var width: Float?
    }

    @Test func fallbackForMissingNarrowSpaceKeepsListHeight() throws {
        let fonts = try MarkdownPadFont.fonts()
        let list = "1. Put a small script before `</head>` on every page of example.com. I'll send you the exact code and test it.\n2. Add one line where a letter is sent, so it gets counted. I'll send you that line as well.\n3. Add a sentence to your privacy page about it."
        try withFonts(fonts, sans: "Inter", mono: "IBM Plex Mono") {
            #if os(Linux) || canImport(CoreText)
            let selection = try #require(FontFamiliesRegistry.threadOverride?.fontSet?.selection)
            #expect(selection.names.contains("NoNarrow5436"))
            #expect(selection.names.contains("TrakSans5436"))
            #endif
            func firstHeight(_ pad: Float) throws -> Float {
                let rt = Runtime(state: pad, viewport: Vec2(480, 400)) { pad, _ in
                    let body = TextStyle(size: 14, weight: 700, lineHeight: 23)
                        .family(.custom("NoNarrow5436, TrakSans5436"))
                    let style = MarkdownStyle.neutral(dark: false).bodyFont(body).list(24, 8).inlineCodePad(pad)
                    return col().wFull().hFull().itemsStart().child(col().w(340).child(Markdown(list).render(style)))
                }
                _ = rt.frame(at: 0)
                return try #require(rt.elements().first { $0.path.hasSuffix("/@i0") }).rect[3]
            }
            let baseline = try firstHeight(0)
            for pad: Float in [3.5, 6, 12] {
                let height = try firstHeight(pad)
                #expect(abs(height - baseline) < 0.001)
            }
        }
    }

    @Test func tightBubblesNeverWrapUntilConstrained() throws {
        let fonts = try MarkdownPadFont.fonts()
        let short = "Run `cargo test`"
        let long = "- Shrink-wrapped markdown list item stays on one line when ending in `cargo test --workspace`"
        let fallback = FontFamily.custom("NoNarrow5436, TrakSans5436")
        let body = TextStyle(size: 14, weight: 400, lineHeight: 22.4)
        try withFonts(fonts, sans: "Inter", mono: "IBM Plex Mono") {
            for scale: Float in [1, 2] {
                let initial = Case(source: short, font: body)
                let rt = Runtime(state: initial, viewport: Vec2(1390, 600), pixelScale: scale, systemDark: true) { item, _ in
                    let style = MarkdownStyle.neutral(dark: true).bodyFont(item.font).inlineCodePad(item.pad)
                    let md: El<Case> = Markdown(item.source).render(style).key("md")
                    let bubble: El<Case> = col().key("bubble")
                    let parent: El<Case> = col().wFull().itemsStart()
                    if let width = item.width { return parent.child(bubble.w(width).child(md)) }
                    if item.rowBubble {
                        let box = bubble.child(col().wFull().px(12).child(md))
                        return parent.child(row().wFull().child(box.shrink(1).minW(0)))
                    }
                    return parent.child(bubble.child(md))
                }
                var time: Double = 0
                func measure(_ item: Case) throws -> (box: [Float], height: Float) {
                    rt.update(at: time) { state, _ in state = item }
                    _ = rt.frame(at: time)
                    time += 1.0 / 60
                    let box = try #require(rt.element(byKey: "bubble")).rect
                    let leaves = rt.elements().filter { $0.textSize != nil && $0.path.contains("/@md/") }
                    try #require(leaves.contains { $0.key == "b0" })
                    let heights = leaves.compactMap { $0.textSize?[1] }
                    let height = try #require(heights.max())
                    return (box, height)
                }
                for family in [FontFamily.sans, .custom("TrakSans5436"), fallback] {
                    for pad: Float in [0, 3.5, 6] {
                        for (tracking, features) in [(Float.zero, ""), (-0.25, ""), (0, "'trak' 0")] {
                            let font = body.family(family).tracking(tracking).features(features)
                            for source in [short, long] {
                                for row in [false, true] {
                                    let item = Case(source: source, pad: pad, font: font, rowBubble: row)
                                    let result = try measure(item)
                                    let what = "\(family), \(source), scale=\(scale), pad=\(pad), tracking=\(tracking), row=\(row)"
                                    #expect(result.height <= 22.4 * 1.35, "\(what)")
                                    #expect(abs(result.box[3] - result.height) < 0.25, "\(what)")
                                }
                            }
                        }
                    }
                }
                let font = body.family(fallback)
                for source in [short + " ", short + ".", "Run cargo test"] {
                    let result = try measure(Case(source: source, font: font, rowBubble: true))
                    #expect(result.height <= 22.4 * 1.35)
                }
                // Moving from a shrinkable row back to a column can revive
                // its previous, much wider, bubble during an animated exit.
                // Settle the intrinsic width before constraining it by 8 pt.
                let intrinsic = Case(source: short, font: font)
                _ = try measure(intrinsic)
                time += 1
                let fitting = try measure(intrinsic)
                let natural = try #require(rt.flatNodes.first { $0.key == "bubble" }).targetRect
                #expect(abs(natural.width - fitting.box[2]) < 0.25)
                #expect(fitting.height <= 22.4 * 1.35)
                let narrow = try measure(Case(source: short, font: font, width: fitting.box[2] - 8))
                // Runtime reports presented geometry during a live resize. Verify
                // the committed height immediately and the final painted box too.
                let target = try #require(rt.flatNodes.first { $0.key == "bubble" }).targetRect
                #expect(abs(target.width - fitting.box[2] + 8) < 0.25)
                #expect(narrow.height >= 22.4 * 1.9)
                #expect(target.height >= 22.4 * 1.9)
                _ = rt.frame(at: time + 1)
                let settled = try #require(rt.element(byKey: "bubble")).rect
                #expect(settled[3] >= 22.4 * 1.9)
            }
        }
    }
}
