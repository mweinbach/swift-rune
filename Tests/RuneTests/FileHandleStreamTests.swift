import Foundation
import Testing
@testable import Rune

@Suite("File handle byte streams")
struct FileHandleStreamTests {
    @Test func memoryReadersUseSnapshotsWhileWritersShareTheBackingStore() throws {
        let handle = RuneFileHandle.fromBytes(name: "録音.txt", bytes: Data([1, 2, 3]))
        let reader = try handle.reader()
        let clone = handle.withMime("audio/mpeg")
        let writer = try clone.writer()
        #expect(try handle.readBytes().isEmpty)
        try writer.write(Data([9]))
        try writer.write(Data([5]))
        try writer.close()
        #expect(try handle.readBytes() == Data([9, 5]))
        #expect(try reader.read(upToCount: 1) == Data([1]))
        #expect(try reader.readToEnd() == Data([2, 3]))
        #expect(try reader.read(upToCount: 1) == nil)
        #expect(throws: FileDialogError.self) { try writer.write(Data([0])) }
    }

    @Test func invalidOrClosedReaderRefusesFurtherReads() throws {
        let reader = RuneFileReader(read: { _ in Data([1, 2]) })
        #expect(try reader.read(upToCount: 0) == Data())
        #expect(throws: FileDialogError.self) { _ = try reader.read(upToCount: -1) }
        #expect(throws: FileDialogError.self) { _ = try reader.read(upToCount: 1) }
        try reader.close()
        try reader.close()
        #expect(throws: FileDialogError.self) { _ = try reader.read(upToCount: 2) }
    }

    #if !os(WASI)
    @Test func diskWritersCreateAndTruncateAndReadersRespectChunkSizes() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let handle = RuneFileHandle.fromPath(url)
        let first = try handle.writer()
        try first.write(Data([1, 2, 3, 4]))
        try first.close()
        let read = try handle.reader()
        #expect(try read.read(upToCount: 2) == Data([1, 2]))
        #expect(try read.readToEnd() == Data([3, 4]))
        try read.close()
        let second = try handle.writer()
        try second.write(Data([9]))
        try second.close()
        #expect(try handle.readBytes() == Data([9]))
    }

    @Test func photoReaderKeepsTemporaryFileUntilStreamCloses() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let source = root.appendingPathComponent("image.png")
        try Data([10, 20]).write(to: source)
        var handle: RuneFileHandle? = try IOSPicker.copyToTempPhotoHandle(
            source: source, displayName: "copy.png", root: root
        )
        let stream = try #require(try handle?.reader())
        handle = nil
        try manager.removeItem(at: source)
        #expect(try manager.contentsOfDirectory(atPath: root.path).count == 1)
        #expect(try stream.readToEnd() == Data([10, 20]))
        try stream.close()
        #expect(try manager.contentsOfDirectory(atPath: root.path).isEmpty)
    }
    #endif
}
