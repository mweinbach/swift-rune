import Testing
@testable import RuneStaging

@Suite("Direct shared texture row migration")
struct DirectTextureRowTests {
    private static let direct: StagingDirectCopyTextureRows = { source, destination, rows in
        guard let source = source as? InMemoryStagingTexture,
              let destination = destination as? InMemoryStagingTexture,
              source.width == destination.width, source.bytesPerPixel == destination.bytesPerPixel else {
            return false
        }
        let bytes = source.readBytes()
        bytes.withUnsafeBytes {
            destination.writeRows(from: $0, sourceOffset: 0, bytesPerRow: source.width * source.bytesPerPixel,
                                  y: 0, rows: rows)
        }
        return true
    }

    @Test func nonBlittableTextureSubmitsItsOwnPendingWritesFirst() {
        let backend = InMemoryStagingBackend()
        let staging = Staging(backend: backend, directCopyTextureRows: Self.direct)
        let source = InMemoryStagingTexture(width: 3, height: 2, bytesPerPixel: 1, supportsCopySource: false)
        let destination = InMemoryStagingTexture(width: 3, height: 3, bytesPerPixel: 1)
        staging.writeTextureRows(source, y: 0, rows: [1,2,3,4,5,6])
        staging.writeTextureRows(destination, y: 0, rows: [9,9,9])
        #expect(staging.busy)
        let copied = staging.tryCopyTextureRows(from: source, to: destination, rows: 9)
        #expect(copied && !staging.busy)
        #expect(destination.readBytes() == [1,2,3,4,5,6,0,0,0])
        let unsupported = InMemoryStagingTexture(width: 1, height: 3, bytesPerPixel: 1)
        #expect(!staging.tryCopyTextureRows(from: source, to: unsupported, rows: 2))
        #expect(staging.tryCopyTextureRows(from: source, to: unsupported, rows: 0))
        #expect(!staging.busy && unsupported.readBytes() == [0,0,0])
    }

    @Test func queuedCopiesStayInSequenceWhileIndependentTexturesCopyImmediately() {
        let staging = Staging(backend: InMemoryStagingBackend(), directCopyTextureRows: Self.direct)
        let source = InMemoryStagingTexture(width: 2, height: 2, bytesPerPixel: 1)
        let pending = InMemoryStagingTexture(width: 2, height: 2, bytesPerPixel: 1)
        let independent = InMemoryStagingTexture(width: 2, height: 2, bytesPerPixel: 1)
        let target = InMemoryStagingTexture(width: 2, height: 2, bytesPerPixel: 1)
        source.bytes = [1,2,3,4]
        staging.writeTextureRows(pending, y: 0, rows: [9,9,9,9])
        #expect(staging.tryCopyTextureRows(from: source, to: pending, rows: 1))
        #expect(pending.readBytes() == [0,0,0,0])
        #expect(staging.tryCopyTextureRows(from: pending, to: target, rows: 2))
        independent.bytes = [5,6,7,8]
        let result = InMemoryStagingTexture(width: 2, height: 2, bytesPerPixel: 1)
        #expect(staging.tryCopyTextureRows(from: independent, to: result, rows: 2))
        #expect(result.readBytes() == [5,6,7,8])
        #expect(staging.busy)
        staging.submit()
        #expect(target.readBytes() == [1,2,9,9])
        #expect(!staging.busy)
    }

    @Test func stripCopyClearsTailAndAvoidsUninitializedSourceBytes() throws {
        let transfer = try #require(SharedTextureRows(
            sourceWidth: 512, sourceHeight: 90, destinationWidth: 512, destinationHeight: 194,
            bytesPerPixel: 4, rows: 99))
        for valid in [true, false] {
            var readRows = 0, writtenRows = 0
            transfer.transfer(initialized: valid) { y, count, target in
                #expect(valid && count <= 32 && y == readRows)
                readRows += count
                target.initializeMemory(as: UInt8.self, repeating: 85, count: 2048 * count)
            } write: { y, count, source in
                #expect(y == writtenRows && count > 0 && count <= 32)
                writtenRows += count
                let expected: UInt8 = valid && y < 90 ? 85 : 0
                let data = UnsafeRawBufferPointer(start: source, count: 2048 * count)
                #expect(data.allSatisfy { $0 == expected })
            }
            #expect(writtenRows == 194)
            #expect(readRows == (valid ? 90 : 0))
        }
        #expect(SharedTextureRows(sourceWidth: 2, sourceHeight: 2, destinationWidth: 4,
                                  destinationHeight: 2, bytesPerPixel: 4, rows: 2) == nil)
        #expect(SharedTextureRows(sourceWidth: .max, sourceHeight: 1, destinationWidth: .max,
                                  destinationHeight: 1, bytesPerPixel: 8, rows: 1) == nil)
    }
}
