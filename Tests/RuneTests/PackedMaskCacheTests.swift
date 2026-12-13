import Testing
@testable import Rune

@Suite("Windfoil launch cache packing and asynchronous GPU recovery")
struct PackedMaskCacheTests {
    private let sample = MaskCache.StableKey(
        font: 0x0102_0304_0506_0708, index: 513, glyph: 0x12_3456, size: Float(16).bitPattern,
        coords: 0x1122_3344_5566_7788, dilation: 0x3e80_0000,
        subpx: 59, subpy: 3, apple: 0x65, skew: 12, bold: true
    )

    @Test func poisonedAlphaLcdAndColorMasksAreSkippedWithoutLosingWhitespaceOrLaterEntries() throws {
        var whitespace = sample
        whitespace.glyph += 1
        var good = sample
        good.glyph += 2
        for mode in 0..<3 {
            var key = sample
            key.color = mode == 2
            let width: UInt32 = mode == 1 ? 3 : 1
            let count = mode == 2 ? 4 : Int(width)
            let zero = MaskCache.SnapshotEntry(key: key, width: width, height: 1, left: 0, top: 1,
                lcd: mode == 1, color: key.color, bytes: Array(repeating: 0, count: count))
            let blank = MaskCache.SnapshotEntry(key: whitespace, width: 0, height: 0, left: 0, top: 0, bytes: [])
            let last = MaskCache.SnapshotEntry(key: good, width: 1, height: 1, left: 0, top: 0, bytes: [33])
            let clean = MaskCache.encode(stamp: 42, items: [blank, last])
            #expect(MaskCache.encode(stamp: 42, items: [zero, blank, last]) == clean)

            var initial = zero
            initial.bytes[count - 1] = 1
            var stale = MaskCache.encode(stamp: 42, items: [initial, blank, last])
            stale[stale.count - 2] = 0
            let decoded = try #require(MaskCache.decode(stale, stamp: 42))
            #expect(decoded.count == 2)
            #expect(decoded.lookup(key) == nil && decoded.bytes(for: key) == nil)
            #expect(decoded.bytes(for: whitespace)?.isEmpty == true)
            #expect(decoded.bytes(for: good)?.first == 33)
            #expect(MaskCache.encode(stamp: 42, items: [], earlier: decoded) == clean)
        }
    }

    @Test func zeroMaskCannotConsumeBudgetOrHideALaterSuccessfulRecovery() {
        let items = MaskSnapshot(items: [
            .bitmap(sample, [1, 2], [0, 0]), .bitmap(sample, [1, 2], [0, 9])
        ])
        let entries = items.entries(budget: MaskCache.entryBytes + 2) { _ in nil }
        #expect(entries.count == 1 && entries.first?.bytes == [0, 9])
    }

    @Test func compactTableKeepsTheVersionTwoWireFormatAndSwiftProfileIdentity() throws {
        #expect(MemoryLayout<MaskCache.PackedKey>.stride == 32)
        #expect(MemoryLayout<MaskCache.PackedEntry>.stride == 16)
        #expect(MemoryLayout<MaskCache.PackedTable.Row>.stride == 48)
        let packed = try #require(MaskCache.PackedKey(sample))
        #expect(packed.stable(profile: 0) == sample)
        #expect(packed.meta == 0x4c65_fb02_0112_3456)
        var other = sample
        other.displayProfileBits = 0x2864
        let icon = MaskCache.StableKey(
            font: MaskCache.iconFont, index: 0x0180, glyph: 0xfedc_ba98,
            size: 0x8000_0018, coords: 0xfedc_ba98_7654_3210
        )
        let packedIcon = try #require(MaskCache.PackedKey(icon))
        #expect(packedIcon.stable(profile: 0) == icon)
        #expect(packedIcon.meta & 0xff_ffff == 0xdc_ba98)
        let first = [UInt8](repeating: 11, count: 12)
        let bytes = MaskCache.encode(stamp: 42, items: [
            .init(key: sample, width: 6, height: 2, left: -3, top: 11, lcd: true, bytes: first),
            .init(key: other, width: 1, height: 3, left: 0, top: 0, lcd: true, verticalLcd: true, bytes: [21, 22, 23]),
            .init(key: icon, width: 1, height: 1, left: 0, top: 0, bytes: [33])
        ])
        let key: [UInt8] = [
            8, 7, 6, 5, 4, 3, 2, 1, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
            1, 2, 0, 0, 0x56, 0x34, 0x12, 0, 0, 0, 0x80, 0x41, 0, 0, 0x80, 0x3e, 59, 3, 0x65, 12, 1, 0, 0, 0
        ]
        #expect(bytes[24..<64].elementsEqual(key))
        let cache = try #require(MaskCache.decode(bytes, stamp: 42))
        #expect(cache.order == [sample, other, icon])
        #expect(cache.entries[sample]?.left == -3)
        #expect(cache.lookup(other)?.verticalLcd == true)
        #expect(cache.bytes(for: sample)?.elementsEqual(first) == true)
        #expect(cache.bytes(for: other)?.elementsEqual([21, 22, 23]) == true)
        #expect(cache.bytes(for: icon)?.first == 33)
        #expect(MaskCache.encode(stamp: 42, items: [], earlier: cache) == bytes)
        var corrupt = bytes
        corrupt[24 + 2 * MaskCache.entryBytes + 23] ^= 1
        #expect(MaskCache.decode(corrupt, stamp: 42)?.order == [sample, other])
    }

    @Test func malformedKeyOrWideBearingDropsExactlyOneMaskAndConsumesItsPayload() throws {
        var color = sample
        color.color = true
        let first = MaskCache.SnapshotEntry(key: color, width: 1, height: 1, left: 2, top: 4,
                                            color: true, bytes: [1, 2, 3, 4])
        let second = MaskCache.SnapshotEntry(key: sample, width: 2, height: 1, left: -32768,
                                             top: 32767, bytes: [9, 8])
        let bytes = MaskCache.encode(stamp: 42, items: [first, second])
        let invalid: [(Int, UInt8)] = [
            (18, 1), (23, 1), (32, 64), (33, 4), (35, 64), (49, 128), (54, 1)
        ]
        for (position, value) in invalid {
            var changed = bytes
            changed[24 + position] = value
            let decoded = try #require(MaskCache.decode(changed, stamp: 42))
            #expect(decoded.count == 1 && !decoded.hasColor)
            #expect(decoded.lookup(sample)?.offset == 4)
            #expect(decoded.lookup(sample)?.left == -32768)
            #expect(decoded.lookup(sample)?.top == 32767)
            #expect(decoded.bytes(for: sample)?.elementsEqual([9, 8]) == true)
        }
        var wide = first
        wide.left = 32768
        var oversized = first
        oversized.key.glyph = 0x0100_0000
        var alsoInvalid = first
        alsoInvalid.key.index = 0x1_0000
        let encoded = MaskCache.encode(stamp: 42, items: [wide, oversized, alsoInvalid, second])
        #expect(encoded == MaskCache.encode(stamp: 42, items: [second]))
        var impossible = bytes
        impossible.replaceSubrange(20..<24, with: repeatElement(255, count: 4))
        #expect(MaskCache.decode(impossible, stamp: 42) == nil)
        #expect(MaskCache.decode(Array(bytes.dropLast()), stamp: 42) == nil)
        impossible = bytes
        impossible[24 + 41] = 9
        #expect(MaskCache.decode(impossible, stamp: 42) == nil)
    }

    #if os(Linux) && canImport(CRuneDesktopText)
    @Test func promotedMasksAreCapturedWithoutRasterizationAndSurviveAtlasRelease() async throws {
        let atlas = GlyphAtlas(width: 128, height: 128)
        atlas.setBacking(.gpu)
        atlas.defersOutlineMasks = true
        let store = atlas.withOutlineStore { $0 }
        store.setBacking(.gpu)
        let value = store.nativeGlyph(.init(font: 1, glyph: 11)) {
            NativeOutlinePath(commands: [
                .moveTo(SIMD2(0, 0)), .lineTo(SIMD2(10, 1.5)),
                .lineTo(SIMD2(5, 11)), .lineTo(SIMD2(4, 3)), .close
            ], upem: 12)
        }
        guard case .outline(let glyph) = value else { Issue.record("Expected a recoverable outline"); return }
        let padding = [SIMD4<UInt32>](repeating: .zero, count: 5 * Int(OutlineStore.width))
        _ = try #require(store.push(padding, relative: false))
        let font = DesktopFont(style: TextStyle(size: 16), span: nil,
                               families: ("DejaVu Sans", "DejaVu Sans Mono"), language: nil, scale: 1)
        var expected: [[UInt8]] = []
        for (i, character) in "abcdefghijklmno".enumerated() {
            var key = DesktopMaskKey(text: TextUTF8Key(String(character)), font: font, x: 0, y: 0)
            key.outlineMode = .windfoil
            let outline = GlyphOutline(pen: SIMD2(2 + Float(i) / 20, 12), scale: 1, zoom: 1, record: glyph.record)
            let part = TextOutlineGlyph(rect: SIMD4(0, 0, 16, 16), outline: outline)
            let group = TextOutlineGroup(size: SIMD2(16, 16), glyphs: [part], smoothing: .windfoil,
                                         generation: store.generation)
            let entry = try #require(atlas.desktopMask(key: key, width: 16, height: 16, deferredTile: {
                DesktopOutlineTile(group: group, width: 16, height: 16)
            }, bitmap: { nil }))
            let mask = try #require(atlas.readMask(page: Int(entry.page), origin: entry.pixelOrigin,
                                                    size: entry.pixelSize, recover: true))
            expected.append(mask.pixels)
        }
        let active = atlas.captureMasks()
        #expect(active.items.count == 15)
        store.drainDirtyRects { _, _, _, _, _ in }
        _ = atlas.takeFills()
        atlas.restOutlines()
        #expect(atlas.hasGPUMasks && !atlas.hasOutlineRecords)
        let snapshot = atlas.captureMasks()
        #expect(snapshot.items.count == 15)
        for item in snapshot.items + active.items {
            guard case .deferred(_, let descriptor) = item, case .paths = descriptor.backing else {
                Issue.record("Snapshot copied a mask or curve atlas on the caller thread")
                return
            }
        }
        atlas.releaseMasks()
        let decoded = await Task.detached { snapshot.entries() }.value
        #expect(decoded.map(\.bytes) == Array(expected.reversed()))
        #expect(decoded == active.entries())

        let first = try #require(snapshot.items.first)
        let next = try #require(snapshot.items.dropFirst().first)
        let batch = MaskSnapshot(items: [first, first, next])
        var recoveries = 0
        var scratch = DeferredGlyphMask.Scratch()
        let one = batch.entries(budget: MaskCache.entryBytes * 2 + 511) {
            recoveries += 1
            return $0.recover(&scratch)
        }
        #expect(one.count == 1 && recoveries == 1)
        let two = batch.entries(budget: MaskCache.entryBytes * 2 + 512) {
            recoveries += 1
            return $0.recover(&scratch)
        }
        #expect(two.count == 2 && recoveries == 3)
    }
    #endif
}
