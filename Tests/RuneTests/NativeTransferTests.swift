import Foundation
import Testing
@testable import Rune

@Suite("Native virtual-file transfer")
struct NativeTransferTests {
    @Test func uniqueLeafNamesStayWithinBothFilesystemLimits() {
        let long = String(repeating: "📦", count: 140) + ".jpeg"
        let names = PromisedFile.uniqueNames([
            "../list.txt", "List (2).txt", "folder\\LIST.txt", ".env", ".ENV",
            "e\u{301}.csv", "é.csv", "nul.txt", long, long
        ])
        #expect(Array(names.prefix(5)) == ["list.txt", "List (2).txt", "LIST (3).txt", ".env", ".ENV (2)"])
        #expect(names[6] == "é (2).csv")
        #expect(names[7] == "_nul.txt")
        #expect(names[8].hasSuffix(".jpeg"))
        #expect(names[9].hasSuffix(" (2).jpeg"))
        #expect(names.allSatisfy { $0.utf8.count <= 255 && $0.utf16.count <= 255 })
        #expect(Set(names.map { $0.lowercased() }).count == names.count)
    }

    private func fileGroup() -> Data {
        var raw = Data(count: 4 + 4 * 592)
        func put<T: FixedWidthInteger>(_ value: T, at p: Int) {
            withUnsafeBytes(of: value.littleEndian) {
                raw.replaceSubrange(p..<(p + $0.count), with: $0)
            }
        }
        put(UInt32(4), at: 0)
        for (i, name) in ["folder", "../../first.txt", "First.txt", ".."].enumerated() {
            let offset = 4 + i * 592
            for (j, unit) in name.utf16.enumerated() {
                put(unit, at: offset + 72 + j * 2)
            }
            put(UInt32(i == 0 ? 4 : i == 3 ? 0 : 0x40), at: offset)
            put(UInt32(0x10), at: offset + 36)
            if i == 1 {
                put(UInt32(3), at: offset + 64)
                put(UInt32(7), at: offset + 68)
            }
        }
        return raw
    }

    @Test func parsesBoundedFileGroupDescriptorWithoutRenumberingStreams() {
        let raw = fileGroup()
        let group = Win32PromisedFiles(raw)
        #expect(group.totalDescriptors == 4)
        #expect(group.entries.map(\.index) == [1, 2, 3])
        #expect(group.entries.map(\.name) == ["first.txt", "First (2).txt", "file"])
        #expect(group.entries.map(\.size) == [UInt64(3) << 32 | 7, 0, nil])
        #expect(Win32PromisedFiles(raw.dropLast()).entries.isEmpty)
        #expect(Win32PromisedFiles(Data([1, 0, 0])).entries.isEmpty)
        #expect(Win32PromisedFiles(Data([255, 255, 255, 255])).entries.isEmpty)
        var tooMany = Data(count: 4 + 4097 * 592)
        tooMany[0] = 1
        tooMany[1] = 16
        #expect(Win32PromisedFiles(tooMany).entries.isEmpty)
    }

    @Test func dropDescriptionsAreNulTerminatedAndSurrogateSafe() {
        #expect(Win32DropSession.descriptionField("a\0b", capacity: 3) == [97, 98, 0])
        #expect(Win32DropSession.descriptionField("a🚙", capacity: 3) == [97, 0])
        #expect(Win32DropSession.descriptionField("a🚙", capacity: 4) == Array("a🚙".utf16) + [0])
        #expect(Win32DropSession.descriptionField("a", capacity: 0).isEmpty)
        #expect(Win32DropSession.imageType(.warning) == 7)
        #expect(Win32DropSession.imageType(.noImage) == 8)
    }

    #if !os(WASI)
    @Test func stagedInputDropsRemoveFailedFilesAndKeepTheirSiblings() throws {
        let group = Win32PromisedFiles(fileGroup())
        let batch = group.materialize { entry, url in
            do {
                try Data([UInt8(entry.index)]).write(to: url)
                return entry.index != 2
            } catch { return false }
        }
        let base = try #require(batch.directory)
        defer { try? FileManager.default.removeItem(at: base) }
        #expect(batch.files.map(\.lastPathComponent) == ["first.txt", "file"])
        #expect(try Data(contentsOf: batch.files[1]) == Data([3]))
        let children = try FileManager.default.contentsOfDirectory(atPath: base.path)
        #expect(Set(children) == Set(batch.files.map(\.lastPathComponent)))
        var failedBase: URL?
        let failed = group.materialize { _, url in
            failedBase = url.deletingLastPathComponent()
            return false
        }
        #expect(failed.directory == nil && failed.files.isEmpty)
        let missing = try #require(failedBase)
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int = 0
        var count: Int { lock.withLock { value } }
        func bump() { lock.withLock { value += 1 } }
    }

    @Test func fileContentsAreLazyAndReuseTheFirstSuccessOrFailure() throws {
        let success = Counter()
        let failure = Counter()
        let writer = Win32PromiseWriter([
            .bytes("a.txt") { success.bump(); return Data([9]) },
            .bytes("a.txt") { failure.bump(); throw CocoaError(.fileWriteUnknown) }
        ])
        defer { writer.cleanup() }
        #expect(writer.names == ["a.txt", "a (2).txt"])
        #expect(success.count == 0 && failure.count == 0)
        #expect(throws: CocoaError.self) { try writer.materialize(2) }
        #expect(throws: CocoaError.self) { try writer.materialize(1) }
        #expect(throws: CocoaError.self) { try writer.materialize(1) }
        #expect(success.count == 0 && failure.count == 1)
        let path = try writer.materialize(0)
        #expect(try writer.materialize(0) == path)
        #expect(try Data(contentsOf: path) == Data([9]))
        #expect(success.count == 1)
        writer.cleanup()
        #expect(!FileManager.default.fileExists(atPath: path.path))
        #expect(throws: CocoaError.self) { try writer.materialize(0) }
    }

    @Test func sweepRemovesOnlyStaleSwiftRuneDirectories() throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: base) }
        let now = Date()
        func folder(_ name: String, age: Double) throws -> URL {
            let directory = base.appendingPathComponent(name, isDirectory: true)
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            try files.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: directory.path)
            return directory
        }
        let expired = try folder("swift-rune-" + UUID().uuidString, age: 86_402)
        let fresh = try folder("swift-rune-" + UUID().uuidString, age: 50)
        let unrelated = try folder("swift-rune-unrelated", age: 90_000)
        TransferStaging.sweep(in: base, now: now)
        #expect(!files.fileExists(atPath: expired.path))
        #expect(files.fileExists(atPath: fresh.path))
        #expect(files.fileExists(atPath: unrelated.path))
    }
    #endif
}
