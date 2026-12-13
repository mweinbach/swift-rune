import Foundation
import Testing
@testable import Rune

@Suite("Photo picker selection and temporary files")
struct IOSPhotoPickerTests {
    @Test func representationUsesProviderFallbacksAndTranscodedExtension() {
        #expect(IOSPicker.preferredPhotoTypeIdentifier(
            filter: .imagesAndVideos, hasImage: true, hasMovie: true, firstRegistered: "public.item"
        ) == "public.movie")
        #expect(IOSPicker.preferredPhotoTypeIdentifier(
            filter: .videos, hasImage: true, hasMovie: false, firstRegistered: "public.png"
        ) == "public.png")
        #expect(IOSPicker.preferredPhotoTypeIdentifier(
            filter: .images, hasImage: false, hasMovie: false, firstRegistered: ""
        ) == "public.item")
        #expect(IOSPicker.resolvePhotoFileName(
            index: 0, suggestedName: "../Summer.heic", urlFileName: "asset.jpeg"
        ) == "Summer.jpeg")
        #expect(IOSPicker.resolvePhotoFileName(index: 6, suggestedName: "..", urlFileName: nil) == "photo-7")
        #expect(IOSPicker.photoMime(forExtension: "MoV") == "video/quicktime")
        #expect(IOSPicker.photoMime(forExtension: "m4v") == "video/mp4")
        #expect(IOSPicker.photoMime(forExtension: "arbitrary") == nil)
    }

    @Test func orderedResultsRejectDuplicatesAndIgnoreLateCancellationCallbacks() throws {
        let batch = IOSPhotoBatch(count: 2)
        let first = RuneFileHandle.fromBytes(name: "a", bytes: Data([1]))
        let second = RuneFileHandle.fromBytes(name: "b", bytes: Data([2]))
        #expect(batch.complete(index: 1, result: .success(second)) == nil)
        #expect(batch.complete(index: 1, result: .failure(.failed("duplicate"))) == nil)
        let answer = try #require(batch.complete(index: 0, result: .success(first)))
        #expect(try answer.get()?.map(\.name) == ["a", "b"])
        #expect(!batch.isActive)
        #expect(batch.complete(index: 0, result: .success(first)) == nil)
        let cancelled = IOSPhotoBatch(count: 1)
        cancelled.cancel()
        #expect(!cancelled.isActive)
        #expect(cancelled.complete(index: 0, result: .success(first)) == nil)
    }

    @Test func failureUsesSelectionOrderAndNeverLeaksAPartialResult() throws {
        let batch = IOSPhotoBatch(count: 3)
        #expect(batch.complete(index: 2, result: .failure(.failed("last"))) == nil)
        #expect(batch.complete(index: 1, result: .success(.fromPath("/tmp/b"))) == nil)
        let answer = try #require(batch.complete(index: 0, result: .failure(.failed("first"))))
        #expect(throws: PhotoPickerError.failed("first")) { _ = try answer.get() }
    }

    #if !os(WASI)
    @Test func scopedFileOutlivesProviderCallbackAndCleansUpOnLastRelease() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let original = root.appendingPathComponent("temp.jpg")
        try Data([5, 6, 7]).write(to: original)
        var handle: RuneFileHandle? = try IOSPicker.copyToTempPhotoHandle(
            source: original, displayName: "../../portrait.jpg", root: root
        )
        try manager.removeItem(at: original)
        #expect(handle?.name == "portrait.jpg")
        #expect(handle?.size == 3 && handle?.mime == "image/jpeg")
        #expect(handle?.path == nil)
        var copy = handle
        handle = nil
        #expect(try copy?.readData() == Data([5, 6, 7]))
        #expect(try copy?.readRangeBytes(offset: 1, length: 10) == Data([6, 7]))
        #expect(throws: (any Error).self) { try copy?.writeData(Data()) }
        #expect(try manager.contentsOfDirectory(atPath: root.path).count == 1)
        copy = nil
        #expect(try manager.contentsOfDirectory(atPath: root.path).isEmpty)
        #expect(throws: (any Error).self) {
            _ = try IOSPicker.copyToTempPhotoHandle(source: root, displayName: "bad", root: root)
        }
    }
    #endif
}
