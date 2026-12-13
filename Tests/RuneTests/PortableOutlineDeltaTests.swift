#if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
import Testing
@testable import Rune

@MainActor
@Suite("GPU outline deltas")
struct PortableOutlineDeltaTests {
    private func add(_ store: OutlineStore, id: UInt32) throws -> UInt32 {
        let found = store.nativeGlyph(.init(font: 1, glyph: id)) {
            NativeOutlinePath(commands: [
                .moveTo(.zero), .lineTo(SIMD2(13, 0)), .lineTo(SIMD2(13, 11)),
                .quadTo(SIMD2(8, 10), SIMD2(0, 9)), .close,
            ], upem: 14)
        }
        guard case .outline(let glyph) = found else { throw Failure.full }
        return glyph.record
    }

    private enum Failure: Error { case full }

    private func frame(_ store: OutlineStore, record: UInt32) throws -> RenderFrame {
        let ink = RenderInstance(rect: SIMD4(0, 0, 22, 22), radii: SIMD4(4.25, 18.75, 1, 1),
                                 fill: SIMD4(repeating: 1), border: SIMD4(Float(record), 0, 0, 2),
                                 params: SIMD4(0, KIND_GLYPH, 0, 1))
        let snapshot = try #require(store.snapshot())
        return RenderFrame(width: 22, height: 22, srgbBlend: true, clearColor: SIMD4(0, 0, 0, 1),
                           outlines: snapshot, instances: [ink])
    }

    @Test func uploadGrowthRoundTripsAndDeviceMigration() throws {
        let store = OutlineStore()
        store.setBacking(.gpu)
        let first = try add(store, id: 1)
        let initial = try frame(store, record: first)
        var reference = [UInt8]()
        try withTestGLTarget { gl, capture in
            reference = try capture(22, 22) { try gl.draw(initial) }.rgba
            #expect(reference.enumerated().contains { $0.offset % 4 == 0 && $0.element > 200 })
            store.acceptCompletedUploads()
            #expect(store.gpuUploadedTexels == initial.outlines?.usedTexels)
            let row = Int(OutlineStore.width)
            var id: UInt32 = 2
            for extent in [1, row + 1, row * 4 + 5] {
                var last: UInt32
                repeat {
                    last = try add(store, id: id)
                    id += 1
                } while store.usedLen < extent
                let partial = try frame(store, record: last)
                #expect(partial.outlines?.payload.base == store.gpuUploadedTexels)
                let fresh = try capture(22, 22) { try gl.draw(partial) }
                #expect(fresh.rgba == reference)
                store.acceptCompletedUploads()
                #expect(store.gpuUploadedTexels == store.usedLen)
                let recovered = try frame(store, record: first)
                #expect(recovered.outlines?.payload.values.isEmpty == true)
                let original = try capture(22, 22) { try gl.draw(recovered) }
                #expect(original.rgba == reference)
            }
            let stale = try capture(22, 22) { try gl.draw(initial) }
            #expect(stale.rgba == reference)
        }
        let retained = try frame(store, record: first)
        store.release()
        try withTestGLTarget { gl, capture in
            let migrated = try capture(22, 22) { try gl.draw(retained) }
            #expect(migrated.rgba == reference)
        }
    }

    @Test func runtimeReleasesUploadedOutlinesOnFollowingFrame() throws {
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(216, 90), pixelScale: 1) { _, _ in
            el().wFull().hFull().center().child(
                text("Delta 123").font(TextStyle(size: 24).smoothing(.windfoilChromium)).color(.white)
            )
        }
        runtime.clearColor = .black
        runtime.srgbBlend = true
        let atlas = runtime.textSystem.glyphAtlas
        try withTestGLTarget { gl, capture in
            let first = gl.frame(runtime, at: 0)
            let reference = try capture(first.width, first.height) { try gl.draw(first) }
            let next = gl.frame(runtime, at: 1.0 / 60)
            atlas.withOutlineStore { store in
                #expect(store.backing == .gpu)
                #expect(store.usedLen > 1)
                #expect(store.gpuUploadedTexels == store.usedLen)
            }
            let result = try capture(next.width, next.height) { try gl.draw(next) }
            #expect(result.rgba == reference.rgba)
        }
    }
}
#endif
