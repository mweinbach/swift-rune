import Foundation
import Testing
@testable import Rune

@Suite("Outline mask recordings")
struct OutlineFillRecordingTests {
    private func sample(in store: OutlineStore) throws -> QueuedOutlineFill {
        let found = store.nativeGlyph(.init(font: 2, glyph: 7)) {
            NativeOutlinePath(commands: [
                .moveTo(SIMD2(0, 0)), .lineTo(SIMD2(8, 0)), .lineTo(SIMD2(8, 8)),
                .lineTo(SIMD2(0, 8)), .close
            ], upem: 12)
        }
        guard case .outline(let shape) = found else { throw FixtureError.missing }
        let fill = OutlineFillParams(record: shape.record, scale: 1, radius: 0, pen: SIMD2(2.5, 10.75))
        return .init(rect: SIMD4(1, 2, 16, 16), fill: fill)
    }

    private enum FixtureError: Error { case missing }

    @Test func standardRecordingPreservesBytesAndLaneOrder() throws {
        let store = OutlineStore()
        let item = try sample(in: store)
        var second = item
        second.rect.x = 19
        second.fill.pen.x += 0.25
        let set = OutlineFillSet(store: store, fills: [item, second])
        let bytes = try #require(set.encode())
        #expect(Array(bytes.prefix(8)) == Array("RUNEFIL1".utf8))
        #expect(bytes.count == 16 + 16 * store.usedLen + 44 * 2)
        let restored = try #require(OutlineFillSet.decode(bytes))
        #expect(restored.texels == 512)
        #expect(restored.fills == set.fills)
        #expect(restored.encode() == bytes)
        let original = set.bytes(lanes: .one)
        #expect(original.contains { $0 > 0 })
        for lanes: OutlineFillLanes in [.one, .portable, .native] {
            #expect(restored.bytes(lanes: lanes) == original)
            #expect(restored.time(threads: 2, lanes: lanes) > 0)
        }
        #expect(restored.census() == set.census())
    }

    @Test func nativeCellsAndCustomSubpixelGeometrySurviveReplay() throws {
        let store = OutlineStore()
        var item = try sample(in: store)
        item.crop = SIMD4(3, 4, 10, 9)
        item.fill.subpixel2D = OutlineSubpixel2D(
            red: SIMD4(-0.25, 0.15, 0.36, 0.45),
            blue: SIMD4(0.25, -0.15, 0.36, 0.45),
            strength: 0.7)
        let set = OutlineFillSet(store: store, fills: [item])
        let bytes = try #require(set.encode())
        let restored = try #require(OutlineFillSet.decode(bytes))
        #expect(restored.fills == set.fills)
        #expect(restored.bytes(lanes: .native) == set.bytes(lanes: .native))
        #expect(restored.encode() == bytes)
        #expect(OutlineFillSet.decode(Array(bytes.dropLast())) == nil)
        let standard = try #require(OutlineFillSet.decode(Array(bytes.prefix(16 + 16 * store.usedLen + 44))))
        #expect(standard.fills[0].crop == nil)
        #expect(standard.fills[0].fill.subpixel2D == .none)
    }

    @Test func truncatedOrImplausibleCapturesAreRejectedBeforeReservingStorage() {
        let impossible = [UInt8](repeating: 255, count: 4)
        #expect(OutlineFillSet.decode(OutlineFillSet.magic + impossible) == nil)
        #expect(OutlineFillSet.decode(OutlineFillSet.magic + [0, 0, 0, 0] + impossible) == nil)
        #expect(OutlineFillSet.decode(OutlineFillSet.magic + [0, 0, 0, 0, 1, 0, 0, 0]) == nil)
    }

    #if DEBUG && !os(WASI)
    @Test func cpuAndGpuDequeuesRecordOnlyNewWorkAndRetainCurveTexels() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let atlas = GlyphAtlas(width: 64, height: 64)
        atlas.fillRecorder = OutlineFillRecorder(directory: directory)
        atlas.defersOutlineMasks = true
        let item = try atlas.withRecordingStore { try sample(in: $0) }
        atlas.prepareGPUOutlines()
        #expect(atlas.withOutlineStore { $0.backing } == .cpu)

        _ = try #require(atlas.placeOutlineMask(width: 16, height: 16, fill: item.fill))
        let cpu = atlas.takeCPUFills()
        #expect(cpu.count == 1)
        #expect(atlas.takeCPUFills().isEmpty)
        _ = try #require(atlas.placeOutlineMask(width: 16, height: 16, fill: item.fill))
        let gpu = atlas.takeFills()
        #expect(gpu.count == 1)
        #expect(atlas.takeFills().isEmpty)
        _ = try #require(atlas.placeOutlineMask(width: 16, height: 16, fill: item.fill))
        _ = atlas.framePages()
        _ = atlas.framePages()
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        #expect(files == ["fills-0.bin", "fills-1.bin", "fills-2.bin"])
        for (index, name) in files.enumerated() {
            let bytes = try Data(contentsOf: directory.appendingPathComponent(name))
            let set = try #require(OutlineFillSet.decode(Array(bytes)))
            #expect(set.fills.count == 1)
            if index == 0 { #expect(set.fills == cpu[0].fills) }
            if index == 1 { #expect(set.fills == gpu[0].fills) }
            #expect(set.bytes(lanes: .native).contains { $0 > 0 })
        }
    }
    #endif
}

#if DEBUG && !os(WASI)
private extension GlyphAtlas {
    func withRecordingStore<R>(_ body: (OutlineStore) throws -> R) throws -> R {
        try withOutlineStore { store in Result { try body(store) } }.get()
    }
}
#endif
