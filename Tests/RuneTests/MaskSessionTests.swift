import Foundation
import Testing
@testable import Rune

@Suite("Window glyph mask offers and replay")
struct MaskSessionTests {
    private final class WeakSnapshot {
        weak var value: OfferedMasks?
        init(_ snapshot: OfferedMasks?) { value = snapshot }
    }

    private let stamp: UInt64 = 91
    private let icon = SVGIcon(viewBox: 24, paths: ["M 4 12 L 10 18 L 20 6"], strokeWidth: 2)

    private func fixtures(_ atlas: GlyphAtlas) throws -> [[UInt8]] {
        var masks: [[UInt8]] = []
        for (pixels, drawn, mirrored, scale) in [
            (18, Float(18), false, Float(1)), (18, 18, true, 1),
            (17, 16.5, false, 1), (18, 18, false, 2)
        ] {
            let entry = try #require(atlas.rasterizeIconIfPlaced(icon, pixelSize: pixels,
                                                                drawnSize: drawn, mirrored: mirrored,
                                                                strokeScale: scale))
            let bytes = try #require(atlas.readMask(page: Int(entry.page), origin: entry.pixelOrigin,
                                                    size: entry.pixelSize, recover: true))
            masks.append(bytes.pixels)
        }
        return masks
    }

    private func cache(_ atlas: GlyphAtlas) throws -> MaskCache {
        let encoded = MaskCache.encode(stamp: stamp, items: atlas.maskSnapshot())
        return try #require(MaskCache.decode(encoded, stamp: stamp))
    }

    @Test func strokeScaleFacingAndFractionalIconMasksReplayExactly() throws {
        let first = GlyphAtlas()
        let drawn = try fixtures(first)
        #expect(drawn[0] != drawn[1])
        #expect(drawn[0] != drawn[3])
        let snapshot = try cache(first)
        #expect(snapshot.count == 4)
        #expect(Set(snapshot.order.map(\.index)).count == 2)
        let slot = OfferedMaskSlot()
        slot.set(snapshot)
        let next = GlyphAtlas()
        next.maskCacheFrame(true, now: 0, slot: slot, stamp: stamp, sink: nil)
        let replayed = try fixtures(next)
        #expect(replayed == drawn)
        #expect(next.maskCacheHits == 4)
        let copied = try cache(next)
        #expect(copied.data == snapshot.data)
        next.evictPage(0)
        next.trimMasks(idle: false, slot: slot, writable: false)
        #expect(next.maskSnapshot().isEmpty)
        #expect(slot.get() != nil)
        next.trimMasks(idle: true, slot: slot, writable: false)
        #expect(slot.get() == nil)
        _ = try fixtures(next)
        #expect(next.maskCacheHits == 4)
    }

    @Test func retiringOnlyTheExactLaunchSnapshotReleasesSiblingWindows() throws {
        let first = GlyphAtlas()
        _ = try fixtures(first)
        let snapshot = try cache(first)
        let slot = OfferedMaskSlot()
        slot.set(snapshot)
        var a = MaskSession(), b = MaskSession()
        a.offered = slot.get()
        b.offered = slot.get()
        let initial = WeakSnapshot(a.offered)
        a.trim(slot: slot, idle: false, writable: true, now: 1)
        a.trim(slot: slot, idle: true, writable: true, now: 2)
        #expect(initial.value != nil && slot.get() === initial.value)
        let done = MaskCacheAtomicFlag(false)
        a.saving.markWriting(done: done, placed: 4)
        a.trim(slot: slot, idle: true, writable: true, now: 3)
        #expect(a.offered != nil)
        done.store(true)
        a.trim(slot: slot, idle: false, writable: true, now: 4)
        #expect(a.offered == nil && slot.get() == nil)
        #expect(initial.value != nil)
        b.trim(slot: slot, idle: true, writable: true, now: 5)
        #expect(initial.value == nil)
        slot.set(snapshot)
        var older = MaskSession()
        older.offered = slot.get()
        let old = WeakSnapshot(older.offered)
        slot.set(snapshot)
        let newer = try #require(slot.get())
        older.saving.markWriting(done: done, placed: 5)
        older.trim(slot: slot, idle: false, writable: true, now: 8)
        #expect(old.value == nil)
        #expect(slot.get() === newer)
        slot.set(MaskCache())
        #expect(slot.get() == nil)
    }

    @Test func settlingOnlyCompletesExistingWrites() {
        var saving = MaskCacheSaving.unstarted
        #expect(saving.step(.frame(now: 0, placed: 0)) == [.wakeIn(MaskCache.settleInterval)])
        #expect(saving.step(.settle(now: 20)).isEmpty)
        #expect(saving.step(.poll(now: 20, placed: 5)) == [.write])
        let done = MaskCacheAtomicFlag(true)
        saving.markWriting(done: done, placed: 5)
        #expect(saving.step(.settle(now: 21)).isEmpty)
        #expect(saving.step(.settle(now: 63)).isEmpty)
        #expect(saving.step(.frame(now: 63, placed: 5)).isEmpty)
        #expect(saving.step(.poll(now: 63, placed: 6)) == [.write])
    }

    @Test func peTimestampNeedsAValidNonzeroCoffHeader() {
        var words: [Int: UInt32] = [0: 0x90_5a4d, 0x3c: 0x100, 0x100: 0x4550, 0x108: 0xbbccdde0]
        #expect(MaskCache.imageStamp { words[$0] } == 0xbbccdde0)
        words[0x108] = 0
        #expect(MaskCache.imageStamp { words[$0] } == nil)
        words[0x108] = 819
        words[0x100] = 0x0000
        #expect(MaskCache.imageStamp { words[$0] } == nil)
        words[0x3c] = UInt32.max
        #expect(MaskCache.imageStamp { words[$0] } == nil)
    }

    #if canImport(Dispatch) && !os(WASI)
    private final class ResultBox: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var value: [UInt8] = []
        func save(_ bytes: [UInt8]) {
            lock.withLock { value = bytes }
            done.signal()
        }
    }

    @Test func aTimerPollPersistsAFrameWithoutHoldingTheAtlasLock() throws {
        let slot = OfferedMaskSlot()
        let atlas = GlyphAtlas()
        let result = ResultBox()
        let sink: @Sendable ([UInt8]) -> Void = { bytes in
            _ = atlas.cachedEntryCount
            result.save(bytes)
        }
        #expect(atlas.maskCacheFrame(false, now: 10, slot: slot, stamp: stamp, sink: sink) == nil)
        #expect(atlas.maskCacheFrame(true, now: 11, slot: slot, stamp: stamp, sink: sink) == 3)
        _ = try fixtures(atlas)
        atlas.maskCacheFrame(false, now: 13, slot: slot, stamp: stamp, sink: sink)
        #expect(result.lock.withLock { result.value.isEmpty })
        atlas.maskCacheFrame(false, now: 14, slot: slot, stamp: stamp, sink: sink)
        atlas.releaseMasks()
        #expect(result.done.wait(timeout: .now() + 10) == .success)
        let data = result.lock.withLock { result.value }
        let encoded = try #require(MaskCache.decode(data, stamp: stamp))
        #expect(encoded.count == 4)
        #expect(MaskCache.decode(data, stamp: stamp + 1) == nil)
    }
    #endif

    #if os(Linux) && canImport(CRuneDesktopText)
    private func key(_ text: String, profile: UInt16 = 0) -> DesktopMaskKey {
        let font = DesktopFont(style: TextStyle(size: 16), span: nil,
                               families: ("DejaVu Sans", "DejaVu Sans Mono"), language: nil, scale: 1)
        var key = DesktopMaskKey(text: TextUTF8Key(text), font: font, x: 0, y: 0)
        key.outlineMode = .windfoil
        key.displayProfileBits = profile
        return key
    }

    @Test func classicMasksQuantizeTheRestingPenBeforeTranslatingIt() {
        // glyph_emit.rs::place. Exercise all five CoreText grids, including
        // a run crossing a pixel while its glyph is still in the previous one.
        let origins: [Float] = [-0.25, 0, 0.4375, 0.5, 0.8125]
        let anchors: [Float] = [-0.25, 0.125, 0.75, 4.25]
        var mask = key("A")
        mask.outlineMode = .on
        mask.classicPipeline = .smoothed
        for ppem: Float in [8, 10, 16, 26, 48] {
            for origin in origins {
                for quarter in [-7, -3, -2, -1, 0, 1, 2, 3, 7] {
                    let movement = Float(quarter) / 4
                    let run = TextBoxGeometry.glyphPen(at: origin, ppem: ppem, glide: movement, smoothing: .on)
                    mask.phase.x = Int(run.phase)
                    mask.classicGlideX = UInt8((quarter & 3) * 15)
                    mask.outlineResidualX = TextBoxGeometry.outlineResidualX(
                        origin: origin, pixel: run.pixel, phase: run.phase, glide: movement)
                    for anchor in anchors {
                        let rest = TextCoreTextMatch.glyphX(origin + anchor, ppem: ppem)
                        let expected = Int(rest.pixel) * 60 + Int(rest.phase) + quarter * 15
                        let actual = mask.classicPen(anchorX: anchor, ppem: ppem)
                        #expect(Int(run.pixel + actual.pixel) * 60 + Int(actual.phase) == expected)
                    }
                }
            }
        }
    }

    @Test func persistedClassicMasksDistinguishMovementAndSmoothing() throws {
        var still = key("A")
        still.outlineMode = .on
        still.classicPipeline = .smoothed
        var moving = still
        moving.classicGlideX = 15
        var unhinted = still
        unhinted.classicPipeline?.hint = false
        let atlas = GlyphAtlas()
        let keys = [still, moving, unhinted]
        for (offset, item) in keys.enumerated() {
            _ = try #require(atlas.desktopMask(key: item, width: 2, height: 2) { [0, UInt8(offset), 255, 0] })
        }
        let saved = try cache(atlas)
        #expect(saved.count == keys.count)
        atlas.releaseMasks()
        let offered = OfferedMaskSlot()
        offered.set(saved)
        atlas.maskCacheFrame(true, now: 0, slot: offered, stamp: stamp, sink: nil)
        for (offset, item) in keys.enumerated() {
            let slot = try #require(atlas.desktopMask(key: item, width: 2, height: 2) { nil })
            let bytes = try #require(atlas.readMask(page: Int(slot.page), origin: slot.pixelOrigin,
                                                    size: slot.pixelSize, recover: true))
            #expect(bytes.pixels == [0, UInt8(offset), 255, 0])
        }
        #expect(atlas.maskCacheHits == keys.count)
    }

    @Test func isolatedGlyphsReplayWithTheirExactDisplayProfileAndFont() throws {
        let atlas = GlyphAtlas()
        let alpha: [UInt8] = [0, 75, 255, 0]
        let rgba = Data([20, 0, 5, 255])
        _ = try #require(atlas.desktopMask(key: key("A"), width: 2, height: 2) { alpha })
        _ = try #require(atlas.desktopMask(key: key("AB"), width: 2, height: 2) { alpha })
        _ = try #require(atlas.desktopColor(key: key("B"), width: 1, height: 1) { rgba })
        let saved = try cache(atlas)
        // A native run tile containing more than one grapheme is never persisted.
        #expect(saved.count == 2 && saved.hasColor)
        #expect(atlas.maskFontCount == 1)
        atlas.trimMasks(idle: true)
        #expect(atlas.maskFontCount == 1)
        atlas.releaseMasks()
        atlas.trimMasks(idle: false)
        #expect(atlas.maskFontCount == 0)
        let boot = OfferedMaskSlot()
        boot.set(saved)
        atlas.maskCacheFrame(true, now: 0, slot: boot, stamp: stamp, sink: nil)
        let slot = try #require(atlas.desktopMask(key: key("A"), width: 2, height: 2) { nil })
        let bytes = try #require(atlas.readMask(page: Int(slot.page), origin: slot.pixelOrigin,
                                                size: slot.pixelSize, recover: true))
        #expect(bytes.pixels == alpha)
        let color = try #require(atlas.desktopColor(key: key("B"), width: 1, height: 1) { nil })
        #expect(color.rgba == rgba)
        #expect(atlas.desktopMask(key: key("A", profile: 9), width: 2, height: 2) { nil } == nil)
        #expect(atlas.maskCacheHits == 2)
    }

    @Test func snapshotsRecreateDroppedGpuCurvesAndOmitUnrecoverableHints() throws {
        let atlas = GlyphAtlas()
        atlas.defersOutlineMasks = true
        let store = atlas.withOutlineStore { $0 }
        store.setBacking(.gpu)
        let found = store.nativeGlyph(.init(font: 27, glyph: 8)) {
            NativeOutlinePath(commands: [
                .moveTo(SIMD2(0, 0)), .lineTo(SIMD2(8, 0)),
                .lineTo(SIMD2(8, 8)), .lineTo(SIMD2(0, 8)), .close
            ], upem: 12)
        }
        guard case .outline(let record) = found else { Issue.record("Missing glyph fixture"); return }
        func tile(_ hint: UInt32) -> DesktopOutlineTile? {
            var outline = GlyphOutline(pen: SIMD2(2, 12), scale: 1, zoom: 1, record: record.record)
            outline.hint = hint
            let part = TextOutlineGlyph(rect: SIMD4(0, 0, 16, 16), outline: outline)
            let group = TextOutlineGroup(size: SIMD2(16, 16), glyphs: [part], smoothing: .windfoil,
                                         generation: store.generation)
            return DesktopOutlineTile(group: group, width: 16, height: 16)
        }
        _ = try #require(atlas.desktopMask(key: key("A"), width: 16, height: 16,
                                          deferredTile: { tile(0) }, bitmap: { nil }))
        let first = try cache(atlas)
        #expect(first.count == 1 && first.data.contains { $0 != 0 })
        let upload = try #require(store.snapshot())
        upload.acknowledgeUpload()
        store.acceptCompletedUploads()
        #expect(store.cpuTexelBytes == 0)
        #expect(try cache(atlas) == first)
        _ = try #require(atlas.desktopMask(key: key("B"), width: 16, height: 16,
                                          deferredTile: { tile(0xffff) }, bitmap: { nil }))
        #expect(try cache(atlas) == first)
        store.reset()
        #expect(atlas.maskSnapshot().isEmpty)
    }
    #endif
}
