// file_dialog/handle_tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Ranged file reads")
struct FileHandleRangeTests {
    struct Plain: FileHandleProvider {
        let bytes: Data
        func readData() -> Data { bytes }
    }

    struct Streaming: StreamingFileHandleProvider {
        let bytes: Data
        func reader() -> RuneFileReader { RuneFileReader(bytes: bytes) }
        func readData() throws -> Data { throw FileDialogError("unexpected full read") }
    }

    struct Ranged: FileHandleProvider {
        func readData() throws -> Data { throw FileDialogError("unexpected full read") }
        func readRange(offset: UInt64, length: Int) throws -> Data {
            guard offset == 5, length == 2 else { throw FileDialogError("unexpected range") }
            return Data([5, 6])
        }
    }

    @Test func providerCanServeOnlyRangesThroughMimeTags() async throws {
        let file = RuneFileHandle(name: "partial.dat", provider: Ranged()).withMime("application/octet-stream")
        #expect(try file.readRangeBytes(offset: 5, length: 2) == Data([5, 6]))
        #expect(try await file.readRange(offset: 5, length: 2) == Data([5, 6]))
    }

    @Test func prefixMiddleTailEOFAndIndependentChunkedCursors() async throws {
        let body = Data((0...255).map(UInt8.init)).dropFirst(11)
        var files: [RuneFileHandle] = [
            .fromBytes(name: "memory", bytes: body),
            RuneFileHandle(name: "plain", provider: Plain(bytes: body)),
            RuneFileHandle(name: "stream", provider: Streaming(bytes: body)),
        ]
        #if !os(WASI)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try body.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        files.append(.fromPath(url))
        #endif
        for file in files {
            for (start, length) in [(0, 5), (7, 11), (body.count - 6, 64), (5, 0), (121, Int.max)] {
                let expected = Data(body.dropFirst(start).prefix(min(length, body.count)))
                #expect(try file.readRangeBytes(offset: UInt64(start), length: length) == expected)
                #expect(try await file.readRange(offset: UInt64(start), length: length) == expected)
            }
            for start in [UInt64(body.count), 1024, UInt64(Int64.max), UInt64.max] {
                #expect(try file.readRangeBytes(offset: start, length: 16).isEmpty)
                #expect(try await file.readRange(offset: start, length: 1).isEmpty)
            }
            #expect(throws: FileDialogError.self) { try file.readRangeBytes(offset: 0, length: -1) }
            var rebuilt = Data()
            while true {
                let part = try file.readRangeBytes(offset: UInt64(rebuilt.count), length: 17)
                if part.isEmpty { break }
                rebuilt.append(part)
            }
            #expect(rebuilt == body)
        }
    }

    @Test func partialStreamReadsAreBounded() throws {
        var requests = [Int]()
        var available = 70_019
        let result = try RuneFileHandle.readStreamRange(offset: 70_000, length: 86) { count in
            requests.append(count)
            let take = min(available, count, 5300)
            available -= take
            return Data(repeating: 17, count: take)
        }
        #expect(requests.max() == 65_536)
        #expect(result == Data(repeating: 17, count: 19))
        #expect(throws: FileDialogError.self) {
            try RuneFileHandle.readStreamRange(offset: 3, length: 4) { Data(count: $0 + 1) }
        }
    }

    #if os(Linux) || canImport(Darwin)
    @Test func nonSeekableDescriptorsSkipOnlyTheRequestedPrefix() throws {
        let pipe = Pipe()
        defer { try? pipe.fileHandleForReading.close() }
        try pipe.fileHandleForWriting.write(contentsOf: Data([1, 2, 3, 4, 5, 6, 7]))
        try pipe.fileHandleForWriting.close()
        let data = try RuneFileHandle.readFileRange(pipe.fileHandleForReading, offset: 3, length: 2)
        #expect(data == Data([4, 5]))
        #expect(try pipe.fileHandleForReading.readToEnd() == Data([6, 7]))
    }
    #endif

    #if os(Linux)
    @Test func zeroStatSizeCanContainReadableBytes() throws {
        let status = RuneFileHandle.fromPath("/proc/self/status")
        #expect(try status.readRangeBytes(offset: 0, length: 3) == Data("Nam".utf8))
        #expect(try status.readRangeBytes(offset: 3, length: 2) == Data("e:".utf8))
        #expect(try status.readRangeBytes(offset: UInt64(Int64.max), length: 1).isEmpty)
        let empty = RuneFileHandle.fromPath("/dev/null")
        #expect(try empty.readRangeBytes(offset: 12, length: Int.max).isEmpty)
    }
    #endif
}
