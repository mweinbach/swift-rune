import Foundation
import Testing
@testable import Rune

#if os(Linux) || os(macOS)
@Suite("DRM format and backing validation")
struct DmabufFormatTests {
    private func withFile<T>(_ data: Data, _ body: (FileHandle) throws -> T) throws -> T {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rune-drm-\(UUID().uuidString)")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        return try body(file)
    }

    @Test func fourccAndLinearRequirements() throws {
        let names = ["AR24", "XR24", "AB24", "XB24", "AB30", "XB30", "AR30", "XR30",
                     "AB4H", "XB4H", "NV12", "P010"]
        #expect(names.count == DmabufFormat.allCases.count)
        try withFile(Data(count: 1024)) { file in
            let fd = file.fileDescriptor
            for (name, layout) in zip(names, DmabufFormat.allCases) {
                let code = name.utf8.enumerated().reduce(UInt32.zero) { value, next in
                    value | (UInt32(next.element) << (next.offset * 8))
                }
                #expect(code == layout.rawValue)
                let format = layout.surfaceFormat()
                let row = UInt32(format.rowBytesPerPixel * 8)
                var planes = [DmabufPlane(fd: fd, stride: row)]
                if format.isBiplanar {
                    planes.append(DmabufPlane(fd: fd, offset: 8 * row, stride: row))
                }
                let allocation = try DmabufBuffer(planes: planes, size: (8, 8), fourcc: code)
                #expect(allocation.planeCount == layout.logicalPlanes)
                #expect(allocation.estimatedBytes == 1024)
                #expect(allocation.sameBacking)
                let view = Dmabuf(buffer: allocation)
                #expect(view.color.transfer == layout.defaultTransfer)
                #expect(view.format == format)
                let copied = try view.readLinearPlanes()
                let expected = try format.planeByteSizes(width: 8, height: 8)
                #expect(copied.map(\.count) == expected)
                planes[0].stride -= 1
                #expect(throws: NativeSurfaceError.self) {
                    try DmabufBuffer(planes: planes, size: (8, 8), fourcc: code)
                }
            }
        }
    }

    @Test func packedFormatsPreserveColorsAndFillUnusedAlpha() throws {
        let values: [(DmabufFormat, [UInt8], [UInt8])] = [
            (.argb8888, [3, 2, 1, 99], [3, 2, 1, 99]),
            (.xrgb8888, [3, 2, 1, 99], [3, 2, 1, 255]),
            (.abgr8888, [3, 2, 1, 99], [1, 2, 3, 99]),
            (.xbgr8888, [3, 2, 1, 99], [1, 2, 3, 255]),
            (.argb2101010, [255, 3, 8, 64], [255, 128, 0, 85]),
            (.xbgr2101010, [255, 3, 8, 64], [0, 128, 255, 255]),
            (.xbgr16161616F, [0, 60, 0, 64, 0, 56, 0, 0], [0, 60, 0, 64, 0, 56, 0, 60])
        ]
        for (layout, input, expected) in values {
            try withFile(Data([0, 0] + input + [0, 0])) { file in
                let plane = DmabufPlane(fd: file.fileDescriptor, offset: 2, stride: UInt32(input.count + 2))
                let allocation = try DmabufBuffer(plane: plane, size: (1, 1), fourcc: layout.rawValue)
                let view = Dmabuf(buffer: allocation)
                #expect(try view.readLinearPlanes() == [Data(expected)])
            }
        }
    }

    @Test func metadataAndDisjointPlaneCopies() throws {
        try withFile(Data([9, 1, 2, 3, 4, 77, 5, 6, 7, 8, 88])) { luma in
            try withFile(Data([9, 10, 11, 12])) { chroma in
                let planes = [DmabufPlane(fd: luma.fileDescriptor, offset: 1, stride: 5),
                              DmabufPlane(fd: chroma.fileDescriptor, stride: 4)]
                let allocation = try DmabufBuffer(planes: planes, size: (2, 2), fourcc: Dmabuf.formatP010)
                #expect(!allocation.sameBacking)
                #expect(allocation.estimatedBytes == 15)
                let metadata = SurfaceColorInfo(matrix: .bt2020, transfer: .pq, gamut: .bt2020)
                let view = Dmabuf(buffer: allocation).withFullRange(true).withColor(metadata).withHDRPeakNits(2_000)
                let surface = NativeSurface()
                try surface.pushDmabufOriented(view, orient: .rotate90CW, frameId: 2)
                let frame = try #require(surface.currentFrame())
                #expect(frame.orient == .rotate90CW)
                #expect(frame.format == .p010Full)
                #expect(frame.color == metadata)
                #expect(frame.hdrPeakNits == 2_000)
                let expected = [Data(1...8), Data(9...12)]
                #expect(try frame.bytePlanes() == expected)
                // Reuse the backing after read completion. The prior snapshot
                // remains stable and the next submission sees the new bytes.
                try luma.truncate(atOffset: 0)
                #expect(try frame.bytePlanes() == expected)
                #expect(throws: NativeSurfaceError.self) { try Dmabuf(buffer: allocation).readLinearPlanes() }
                #expect(throws: NativeSurfaceError.self) {
                    try DmabufBuffer(planes: planes, size: (2, 2), fourcc: Dmabuf.formatP010)
                }
            }
        }
    }

    @Test func modifierAndSizeValidation() throws {
        try withFile(Data(count: 64)) { file in
            let fd = file.fileDescriptor
            func plane(_ modifier: UInt64, at offset: UInt32 = 0) -> DmabufPlane {
                DmabufPlane(fd: fd, offset: offset, stride: 8, modifier: modifier)
            }
            let explicit: UInt64 = 0x0100_0000_0000_0001
            let tiled = try DmabufBuffer(planes: [plane(explicit), plane(explicit, at: 16)],
                                          size: (32, 16), fourcc: Dmabuf.formatARGB8888)
            #expect(tiled.modifier == explicit)
            #expect(throws: NativeSurfaceError.self) { try Dmabuf(buffer: tiled).readLinearPlanes() }
            let invalid: [[DmabufPlane]] = [[], [plane(Dmabuf.modifierInvalid)],
                [plane(explicit), plane(1)], [plane(explicit, at: 64)], [plane(0), plane(0)],
                [plane(0, at: .max)], Array(repeating: plane(explicit), count: 5)]
            for planes in invalid {
                #expect(throws: NativeSurfaceError.self) {
                    try DmabufBuffer(planes: planes, size: (2, 2), fourcc: Dmabuf.formatARGB8888)
                }
            }
            for size: (UInt32, UInt32) in [(0, 1), (1, 0), (16_385, 1), (1, 16_385)] {
                #expect(throws: NativeSurfaceError.self) {
                    try DmabufBuffer(planes: [plane(0)], size: size, fourcc: Dmabuf.formatARGB8888)
                }
            }
            #expect(throws: NativeSurfaceError.self) {
                try DmabufBuffer(planes: [plane(0), plane(0)], size: (3, 2), fourcc: Dmabuf.formatNV12)
            }
            #expect(throws: NativeSurfaceError.self) {
                try DmabufBuffer(planes: [plane(0)], size: (2, 2), fourcc: UInt32.max)
            }
        }
    }

    @Test func readCallbacksMayReenterAndObserveImmutableCopy() throws {
        final class Read: @unchecked Sendable {
            let lock = NSLock()
            var copies: [Data] = []
            func append(_ copy: Data) { lock.withLock { copies.append(copy) } }
        }
        let reader = Read()
        try withFile(Data([1, 2, 3, 4])) { file in
            let buffer = try DmabufBuffer(plane: DmabufPlane(fd: file.fileDescriptor, stride: 4),
                                           size: (1, 1), fourcc: Dmabuf.formatARGB8888)
            let frame = Dmabuf(buffer: buffer)
            frame.onRead { [weak frame] result in
                if case .success = result, let copy = try? frame?.readLinearBGRA() { reader.append(copy) }
            }
            let colors = try frame.readLinearBGRA()
            frame.notifyReleased()
            #expect(reader.copies == [colors])
        }
    }
}
#endif
