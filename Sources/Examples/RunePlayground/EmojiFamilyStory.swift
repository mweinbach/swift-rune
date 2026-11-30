import Foundation
import Rune

public let demoEmojiFamilyName: String = "Rune Demo Emoji"

private let cachedIBMPlexMonoData: Data = {
    guard let url = DefaultFonts.fontURL(named: "IBMPlexMono-Regular"),
          let data = try? Data(contentsOf: url) else {
        return Data()
    }
    return data
}()

public func bundledIBMPlexMonoData() -> Data {
    cachedIBMPlexMonoData
}

private func readU16BE(_ bytes: [UInt8], _ off: Int) -> UInt16 {
    (UInt16(bytes[off]) << 8) | UInt16(bytes[off + 1])
}

private func readI16BE(_ bytes: [UInt8], _ off: Int) -> Int16 {
    Int16(bitPattern: readU16BE(bytes, off))
}

private func readU32BE(_ bytes: [UInt8], _ off: Int) -> UInt32 {
    (UInt32(bytes[off]) << 24)
        | (UInt32(bytes[off + 1]) << 16)
        | (UInt32(bytes[off + 2]) << 8)
        | UInt32(bytes[off + 3])
}

private func appendU16BE(_ out: inout [UInt8], _ value: UInt16) {
    out.append(UInt8((value >> 8) & 0xFF))
    out.append(UInt8(value & 0xFF))
}

private func appendU32BE(_ out: inout [UInt8], _ value: UInt32) {
    out.append(UInt8((value >> 24) & 0xFF))
    out.append(UInt8((value >> 16) & 0xFF))
    out.append(UInt8((value >> 8) & 0xFF))
    out.append(UInt8(value & 0xFF))
}

/// Looks up `cp` in a TTF's Format 4 `cmap` subtable, returning a nonzero glyph ID or `1`.
private func lookupCmapFormat4(_ cmap: [UInt8], cp: UInt16) -> UInt16 {
    guard cmap.count >= 4 else { return 1 }
    let numTables = Int(readU16BE(cmap, 2))
    for i in 0..<numTables {
        let rec = 4 + i * 8
        if rec + 8 > cmap.count { break }
        let off = Int(readU32BE(cmap, rec + 4))
        if off + 14 > cmap.count || readU16BE(cmap, off) != 4 {
            continue
        }
        let segCount = Int(readU16BE(cmap, off + 6) / 2)
        let endOff = off + 14
        let startOff = endOff + segCount * 2 + 2
        let deltaOff = startOff + segCount * 2
        let rangeOff = deltaOff + segCount * 2
        if rangeOff + segCount * 2 > cmap.count {
            continue
        }
        for seg in 0..<segCount {
            let end = readU16BE(cmap, endOff + seg * 2)
            let start = readU16BE(cmap, startOff + seg * 2)
            if cp < start || cp > end {
                continue
            }
            let delta = readI16BE(cmap, deltaOff + seg * 2)
            let ro = readU16BE(cmap, rangeOff + seg * 2)
            let gid: UInt16
            if ro == 0 {
                gid = UInt16(truncatingIfNeeded: Int32(cp) + Int32(delta))
            } else {
                let addr = rangeOff + seg * 2 + Int(ro) + Int(cp - start) * 2
                if addr + 2 > cmap.count {
                    return 1
                }
                let raw = readU16BE(cmap, addr)
                gid = raw == 0 ? 0 : UInt16(truncatingIfNeeded: Int32(raw) + Int32(delta))
            }
            if gid != 0 {
                return gid
            }
        }
    }
    return 1
}

private let cachedDemoEmojiFontData: Data = {
    let baseBytes = Array(bundledIBMPlexMonoData())
    guard baseBytes.count >= 12 else { return Data() }
    let num = Int(readU16BE(baseBytes, 4))
    guard 12 + num * 16 <= baseBytes.count else { return Data() }

    var tables: [(tag: [UInt8], data: [UInt8])] = []
    tables.reserveCapacity(num + 2)
    for i in 0..<num {
        let rec = 12 + i * 16
        let tag = [baseBytes[rec], baseBytes[rec + 1], baseBytes[rec + 2], baseBytes[rec + 3]]
        let off = Int(readU32BE(baseBytes, rec + 8))
        let len = Int(readU32BE(baseBytes, rec + 12))
        if off + len <= baseBytes.count {
            tables.append((tag, Array(baseBytes[off..<(off + len)])))
        }
    }

    let cmapTag: [UInt8] = Array("cmap".utf8)
    let nameTag: [UInt8] = Array("name".utf8)
    let colrTag: [UInt8] = Array("COLR".utf8)
    let cpalTag: [UInt8] = Array("CPAL".utf8)

    let origCmap = tables.first(where: { $0.tag == cmapTag })?.data ?? []
    // Distinct coloured letter/symbol badges: rocket (blue), heart (coral), B (green), R (gold).
    let mappings: [(cp: UInt32, gid: UInt16, pal: UInt16)] = [
        (0x2764, lookupCmapFormat4(origCmap, cp: UInt16(UnicodeScalar("H").value)), 1),   // ❤️
        (0x1F1E7, lookupCmapFormat4(origCmap, cp: UInt16(UnicodeScalar("B").value)), 2),  // 🇧
        (0x1F1F7, lookupCmapFormat4(origCmap, cp: UInt16(UnicodeScalar("R").value)), 3),  // 🇷
        (0x1F680, lookupCmapFormat4(origCmap, cp: UInt16(UnicodeScalar("A").value)), 0),  // 🚀
    ]

    // Format 12 cmap (sorted by codepoint).
    let subLen = UInt32(16 + 12 * mappings.count)
    var cmap: [UInt8] = []
    cmap.reserveCapacity(12 + Int(subLen))
    appendU16BE(&cmap, 0)
    appendU16BE(&cmap, 1)
    appendU16BE(&cmap, 3)
    appendU16BE(&cmap, 10)
    appendU32BE(&cmap, 12)
    appendU16BE(&cmap, 12)
    appendU16BE(&cmap, 0)
    appendU32BE(&cmap, subLen)
    appendU32BE(&cmap, 0)
    appendU32BE(&cmap, UInt32(mappings.count))
    for m in mappings {
        appendU32BE(&cmap, m.cp)
        appendU32BE(&cmap, m.cp)
        appendU32BE(&cmap, UInt32(m.gid))
    }

    // CPAL v0 with 4 BGRA colours: #009FFF, #EF3B44, #009C3B, #FFDF00.
    let palette: [[UInt8]] = [
        [0xFF, 0x9F, 0x00, 0xFF],
        [0x44, 0x3B, 0xEF, 0xFF],
        [0x3B, 0x9C, 0x00, 0xFF],
        [0x00, 0xDF, 0xFF, 0xFF],
    ]
    var cpal: [UInt8] = []
    cpal.reserveCapacity(14 + palette.count * 4)
    appendU16BE(&cpal, 0)
    appendU16BE(&cpal, UInt16(palette.count))
    appendU16BE(&cpal, 1)
    appendU16BE(&cpal, UInt16(palette.count))
    appendU32BE(&cpal, 14)
    appendU16BE(&cpal, 0)
    for bgra in palette {
        cpal.append(contentsOf: bgra)
    }

    // COLR v0: base glyph records sorted ascending by glyph ID.
    let sortedMappings = mappings.sorted { $0.gid < $1.gid }
    var colrEntries: [(gid: UInt16, pal: UInt16)] = []
    for m in sortedMappings {
        if colrEntries.last?.gid != m.gid {
            colrEntries.append((m.gid, m.pal))
        }
    }
    let n = UInt16(colrEntries.count)
    let baseOff: UInt32 = 14
    let layerOff: UInt32 = baseOff + UInt32(n) * 6
    var colr: [UInt8] = []
    colr.reserveCapacity(Int(layerOff) + colrEntries.count * 4)
    appendU16BE(&colr, 0)
    appendU16BE(&colr, n)
    appendU32BE(&colr, baseOff)
    appendU32BE(&colr, layerOff)
    appendU16BE(&colr, n)
    for (i, entry) in colrEntries.enumerated() {
        appendU16BE(&colr, entry.gid)
        appendU16BE(&colr, UInt16(i))
        appendU16BE(&colr, 1)
    }
    for entry in colrEntries {
        appendU16BE(&colr, entry.gid)
        appendU16BE(&colr, entry.pal)
    }

    // Format 0 name table for demoEmojiFamilyName.
    let ps = demoEmojiFamilyName.replacingOccurrences(of: " ", with: "")
    let entries: [(UInt16, String)] = [
        (1, demoEmojiFamilyName),
        (2, "Regular"),
        (4, demoEmojiFamilyName),
        (6, ps),
        (16, demoEmojiFamilyName),
    ]
    var strData: [UInt8] = []
    var records: [(nameID: UInt16, len: UInt16, offset: UInt16)] = []
    for (nameID, val) in entries {
        let offset = UInt16(strData.count)
        for u in val.utf16 {
            appendU16BE(&strData, u)
        }
        let len = UInt16(strData.count) - offset
        records.append((nameID, len, offset))
    }
    let storageOff = UInt16(6 + records.count * 12)
    var name: [UInt8] = []
    name.reserveCapacity(Int(storageOff) + strData.count)
    appendU16BE(&name, 0)
    appendU16BE(&name, UInt16(records.count))
    appendU16BE(&name, storageOff)
    for rec in records {
        appendU16BE(&name, 3)
        appendU16BE(&name, 1)
        appendU16BE(&name, 0x0409)
        appendU16BE(&name, rec.nameID)
        appendU16BE(&name, rec.len)
        appendU16BE(&name, rec.offset)
    }
    name.append(contentsOf: strData)

    tables.removeAll { $0.tag == cmapTag || $0.tag == nameTag || $0.tag == colrTag || $0.tag == cpalTag }
    tables.append((cmapTag, cmap))
    tables.append((nameTag, name))
    tables.append((colrTag, colr))
    tables.append((cpalTag, cpal))
    tables.sort { a, b in
        a.tag.lexicographicallyPrecedes(b.tag)
    }

    let count = UInt16(tables.count)
    var entrySel: UInt16 = 0
    while (UInt16(1) << (entrySel + 1)) <= count {
        entrySel += 1
    }
    let searchRange = (UInt16(1) << entrySel) * 16
    let rangeShift = count * 16 - searchRange

    var out: [UInt8] = [0, 1, 0, 0]
    appendU16BE(&out, count)
    appendU16BE(&out, searchRange)
    appendU16BE(&out, entrySel)
    appendU16BE(&out, rangeShift)

    var offset = 12 + tables.count * 16
    for table in tables {
        out.append(contentsOf: table.tag)
        appendU32BE(&out, 0)
        appendU32BE(&out, UInt32(offset))
        appendU32BE(&out, UInt32(table.data.count))
        offset += (table.data.count + 3) & ~3
    }
    for table in tables {
        out.append(contentsOf: table.data)
        while out.count % 4 != 0 {
            out.append(0)
        }
    }
    return Data(out)
}()

/// Builds a small valid COLR v0 + CPAL TTF from bundled `IBMPlexMono-Regular.ttf` covering `🚀`, `❤️`, and `🇧🇷`
/// (leaving `🎉` uncovered to demonstrate system emoji fallback).
public func demoEmojiFont() -> Data {
    cachedDemoEmojiFontData
}

public struct EmojiFamilyDemo: Sendable {
    public var useCustom: Bool = false
    public var applied: Bool = false
    public var registered: Bool = false

    public init(useCustom: Bool = false, applied: Bool = false, registered: Bool = false) {
        self.useCustom = useCustom
        self.applied = applied
        self.registered = registered
    }
}

private func emojiFamilyPoll(_ s: inout EmojiFamilyDemo, _ now: Double, _ play: inout Play<EmojiFamilyDemo>) -> Bool {
    if s.applied == s.useCustom {
        return false
    }
    s.applied = s.useCustom
    if s.useCustom {
        if !s.registered {
            _ = play.tx.addFont(demoEmojiFont())
            s.registered = true
        }
        play.tx.setEmojiFamily(demoEmojiFamilyName)
    } else {
        play.tx.setEmojiFamily(nil)
    }
    return true
}

public func emojiFamilyStory() -> Story<EmojiFamilyDemo> {
    Story(path: "Text/Emoji family", { EmojiFamilyDemo() }, emojiFamilyView)
        .poll(emojiFamilyPoll)
        .trigger("e", "Toggle custom COLR emoji family") { s, play in
            s.useCustom.toggle()
            play.wakeAfter(0.0)
        }
        .variant("System default") { _, _ in }
        .variant("Demo COLR emoji") { s, _ in
            s.useCustom = true
        }
}

public func emojiFamilyView(_ s: EmojiFamilyDemo, _ cx: inout Cx<EmojiFamilyDemo>) -> El<EmojiFamilyDemo> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let sampleStyle = TextStyle(size: 20, weight: 400)

    func modeBtn(_ key: String, _ label: String, active: Bool, custom: Bool) -> El<EmojiFamilyDemo> {
        row()
            .key(key)
            .h(28)
            .px(12)
            .center()
            .rounded(Tok.Radius.sm)
            .bg(active ? accent : t.controlTrack)
            .hover(active ? accent : t.hover)
            .focusable(true)
            .role(.button)
            .label(label)
            .checked(active)
            .onClick { state, tx in
                if custom {
                    if !state.registered {
                        _ = tx.addFont(demoEmojiFont())
                        state.registered = true
                    }
                    state.useCustom = true
                    state.applied = true
                    tx.setEmojiFamily(demoEmojiFamilyName)
                } else {
                    state.useCustom = false
                    state.applied = false
                    tx.setEmojiFamily(nil)
                }
            }
            .child(text(label).font(Tok.Typography.label).color(active ? .white : t.text).a11yHidden())
    }

    let activeDesc = s.useCustom
        ? #"Active: emoji_family = Some("Rune Demo Emoji") — 🚀 ❤️ 🇧🇷 use COLR demo font; 🎉 falls back to system emoji"#
        : "Active: emoji_family = None — all emoji use the platform's system emoji font"

    return col()
        .wFull()
        .hFull()
        .center()
        .p(20)
        .child(
            col()
                .w(460)
                .gap(12)
                .child(
                    row()
                        .gap(8)
                        .centerY()
                        .child(modeBtn("emoji-system", "System default", active: !s.useCustom, custom: false))
                        .child(modeBtn("emoji-custom", "Demo COLR emoji", active: s.useCustom, custom: true))
                )
                .child(text(activeDesc).key("emoji-status").font(Tok.Typography.label).color(t.textSecondary).wFull().wrap(.wrap))
                .child(
                    col()
                        .key("emoji-samples")
                        .wFull()
                        .p(14)
                        .gap(10)
                        .rounded(Tok.Radius.md)
                        .bg(t.card)
                        .outline(width: 1, offset: 0, color: t.cardBorder)
                        .child(
                            col()
                                .gap(2)
                                .child(text("Covered by demo COLR font (default, U+FE0F, flag)").font(Tok.Typography.label).color(t.textSecondary))
                                .child(text("Launch 🚀  Heart ❤️  Brazil 🇧🇷").key("sample-covered").font(sampleStyle).color(t.text))
                        )
                        .child(
                            col()
                                .gap(2)
                                .child(text("Uncovered emoji falls back to system emoji font").font(Tok.Typography.label).color(t.textSecondary))
                                .child(text("Party 🎉  Rainbow 🏳\u{FE0F}\u{200D}🌈").key("sample-fallback").font(sampleStyle).color(t.text))
                        )
                        .child(
                            col()
                                .gap(2)
                                .child(text("Monochrome text symbols stay on the text font").font(Tok.Typography.label).color(t.textSecondary))
                                .child(text("Plain heart ❤  Text smile ☺\u{FE0E}").key("sample-mono").font(sampleStyle).color(t.text))
                        )
                )
        )
}
