import Foundation
import Testing
@testable import Rune

@Suite struct WebSurfacePacketTests {
    @Test func packsOnlyChangedRowsWhenTheBrowserHasThePredecessor() throws {
        let surface = NativeSurface()
        let luma = Data((0..<128).map(UInt8.init))
        let uv = Data((128..<192).map(UInt8.init))
        let bytes = try ByteFrame(width: 8, height: 8, format: .p010Full, color: .bt709, planes: [luma, uv])
        let draw = SurfaceDraw(surface: surface, fit: .stretch, rect: [0, 0, 8, 8])
        let viewport = SIMD2<UInt32>(8, 8)
        try surface.pushBytes(bytes, frameId: 20)
        let full = try WebSurfacePacket([draw], srgbBlend: false, size: viewport)
        #expect(full.bytes.count == 248 + 192)
        let previous = surface.revision
        try surface.pushDirtyBytes(bytes.withDirtyRects([[3, 4, 3, 1], [7, 1, .max, 1]])
            .withPredecessorFrameId(20), frameId: 21)
        let patch = try WebSurfacePacket([draw, draw], srgbBlend: false, size: viewport, previous: full.next)
        #expect(patch.bytes.count == 248 + 12 + 32 + 24 + 12 + 248)
        patch.bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            func word(_ i: Int) -> UInt32 { raw.loadUnaligned(fromByteOffset: 4 * i, as: UInt32.self) }
            #expect(word(7) == 0x1000_0006)
            #expect(word(8) == 24 && word(9) == 12)
            #expect(UInt64(word(62)) | (UInt64(word(63)) << 32) == previous)
            #expect(word(64) == 2)
            #expect((65...72).map(word) == [2, 4, 4, 2, 6, 0, 2, 2])
        }
        let yRows = luma[68..<76] + luma[84..<92] + luma[12..<16] + luma[28..<32]
        let uvRows = uv[36..<44] + uv[12..<16]
        #expect(patch.bytes[292..<316] == yRows)
        #expect(patch.bytes[316..<328] == uvRows)
        try surface.pushDirtyBytes(bytes.withDirtyRects([]).withPredecessorFrameId(21), frameId: 22)
        let empty = try WebSurfacePacket([draw], srgbBlend: false, size: viewport, previous: patch.next)
        #expect(empty.bytes.count == 260)
        let missed = try WebSurfacePacket([draw], srgbBlend: false, size: viewport, previous: full.next)
        #expect(missed.bytes.count == full.bytes.count)
        try surface.pushDirtyBytes(bytes.withDirtyRects([[0, 0, 8, 6]]).withPredecessorFrameId(22), frameId: 23)
        let costly = try WebSurfacePacket([draw], srgbBlend: false, size: viewport, previous: empty.next)
        #expect(costly.bytes.count == full.bytes.count)
    }

    @Test func placementsShareOneUploadAcrossFramesAndLoseItWhenRemoved() throws {
        let surface = NativeSurface()
        let placed = surface.placed(SurfacePlace(anchor: (.end, .start), unscaled: true))
        let planes = [Data([16, 20, 40, 235]), Data([127, 130])]
        let image = try ByteFrame(width: 2, height: 2, format: .nv12Video, color: .bt709, planes: planes)
        try surface.pushBytes(image, frameId: 7)
        let bounds = SIMD4<Float>(0, 0, 14, 10)
        let draws = [surface, placed].enumerated().map { index, view in
            SurfaceDraw(surface: view, fit: .fit, beforeInstance: UInt32(index), rect: bounds, clip: bounds)
        }
        let first = try WebSurfacePacket(draws, srgbBlend: false, size: SIMD2(14, 10))
        #expect(first.count == 2)
        #expect(first.bytes.count == 248 * 2 + 6)
        #expect(first.bytes.subdata(in: 248..<254) == planes[0] + planes[1])
        first.bytes.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            #expect(bytes.loadUnaligned(fromByteOffset: 32, as: UInt32.self) == 4)
            #expect(bytes.loadUnaligned(fromByteOffset: 36, as: UInt32.self) == 2)
            #expect(bytes.loadUnaligned(fromByteOffset: 254, as: UInt32.self) == 1)
            #expect(bytes.loadUnaligned(fromByteOffset: 254 + 32, as: UInt32.self) == 0)
            #expect(bytes.loadUnaligned(fromByteOffset: 254 + 40 + 32, as: Float.self) == 12)
        }
        let next = try WebSurfacePacket(draws, srgbBlend: false, size: SIMD2(14, 10), previous: first.next)
        #expect(next.bytes.count == 248 * 2)
        // A repeated frame ID can contain new pixels. Rune tracks publication revisions independently.
        try surface.pushBytes(image, frameId: 7)
        let updated = try WebSurfacePacket(draws, srgbBlend: false, size: SIMD2(14, 10), previous: next.next)
        #expect(updated.bytes.count == first.bytes.count)
        let absent = try WebSurfacePacket([], srgbBlend: false, size: SIMD2(14, 10), previous: updated.next)
        #expect(absent.bytes.isEmpty)
        let reappeared = try WebSurfacePacket(draws, srgbBlend: false, size: SIMD2(14, 10), previous: absent.next)
        #expect(reappeared.bytes.count == first.bytes.count)
    }

    @Test func submittedSurfacesKeepTheirPresentedFrameIDsUntilTheFenceSignals() throws {
        let surface = NativeSurface()
        let image = try ByteFrame(width: 1, height: 1, format: .rgba, color: .srgb, planes: [Data([1, 2, 3, 255])])
        try surface.pushBytes(image, frameId: 123)
        let rect = SIMD4<Float>(0, 0, 4, 4)
        let draw = SurfaceDraw(surface: surface, fit: .fit, beforeInstance: 0, rect: rect, clip: rect)
        var cache = try WebSurfacePacket([draw, draw], srgbBlend: false, size: SIMD2(4, 4)).next
        let timings = WebSurfaceTimings()
        let first = timings.submit(cache.takeParticipants())
        #expect(first != 0)
        #expect(timings.submit(cache.takeParticipants()) == 0)
        #expect(surface.counts().0 == 2 && surface.counts().1 == 0)
        try surface.pushBytes(image, frameId: 124)
        timings.complete(first, success: true)
        timings.complete(first, success: true)
        #expect(surface.counts().1 == 2)
        #expect(surface.timing()?.frameId == 123)
        #expect(surface.timing()?.completedAt != nil)
        let second = timings.submit([(surface, 124)])
        timings.complete(second, success: false)
        #expect(surface.counts().0 == 3 && surface.counts().1 == 2)
        #expect(surface.timing()?.frameId == 124)
        #expect(surface.timing()?.completedAt == nil)
    }
}
