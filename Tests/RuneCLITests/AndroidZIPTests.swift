import Foundation
import Testing
@testable import RuneCLI

@Suite("Android stored ZIP / aapt2 archive merge")
struct AndroidZIPTests {
    @Test func pathsAndChecksums() throws {
        #expect(AndroidZIP.crc32(Data("123456789".utf8)) == 0xcbf43926)
        #expect(AndroidZIP.crc32(Data()) == 0)
        #expect(try AndroidZIP.normalize("lib\\x86//./libdemo.so") == "lib/x86/libdemo.so")
        for path in ["", ".", "..", "././", "a/../../foo", "/root", "\\\\server\\p", "c:lib", "./D:\\a", "a\0b"] {
            #expect(throws: CLIError.self) { try AndroidZIP.normalize(path) }
        }
        let first = AndroidZIP.Entry(name: "a/file", data: Data())
        let second = AndroidZIP.Entry(name: "a//file", data: Data())
        #expect(throws: CLIError.self) { try AndroidZIP.write([first, second]) }
        #expect(throws: CLIError.self) { try AndroidZIP.normalize(String(repeating: "a", count: 65536)) }
    }

    @Test func deterministicStoredArchiveAndTruncation() throws {
        let entries = [AndroidZIP.Entry(name: "classes.dex", data: Data("hello".utf8)),
                       AndroidZIP.Entry(name: "lib/a.so", data: Data([1, 2, 3]))]
        let archive = try AndroidZIP.write(entries)
        #expect(try AndroidZIP.write(entries) == archive)
        #expect(try AndroidZIP.write([], merging: archive) == archive)
        let sliced = (Data([0xff]) + archive).dropFirst()
        let records = try AndroidZIP.read(sliced)
        #expect(records.map(\.name) == entries.map(\.name))
        #expect(records.map(\.payload) == entries.map(\.data))
        #expect(records.allSatisfy { $0.method == 0 && $0.date == 33 && $0.time == 0 })
        for length in 0..<archive.count {
            #expect(throws: CLIError.self) { try AndroidZIP.read(archive.prefix(length)) }
        }
        for offset in [0, 26, 28, archive.count - 12, archive.count - 10, archive.count - 6] {
            var corrupt = archive
            corrupt[offset] = 0xff
            #expect(throws: CLIError.self) { try AndroidZIP.read(corrupt) }
        }
    }

    @Test func compressedDataDescriptorAndCommentSurviveDexReplacement() throws {
        // Two files from an independent Python zipfile streaming writer.
        // The manifest is deflated, with a custom extra field and comment.
        let input = try #require(Data(base64Encoded:
            "UEsDBBQACAAIAAAAIQAAAAAAAAAAAAAAAAATAAcAQW5kcm9pZE1hbmlmZXN0LnhtbP7KAwBhYmMLKs1LVUjOz0vLTC8tSizJzM9TBABQSwcIQg+6cxUAAAATAAAAUEsDBBQACAAAAAAAIQAAAAAAAAAAAAAAAAALAAAAY2xhc3Nlcy5kZXhvbGRQSwcI5dRdPwMAAAADAAAAUEsBAhQDFAAIAAgAAAAhAEIPunMVAAAAEwAAABMABwAEAAAAAAAAAIABAAAAAEFuZHJvaWRNYW5pZmVzdC54bWz+ygMAYWJjYmFzZVBLAQIUAxQACAAAAAAAIQDl1F0/AwAAAAMAAAALAAAAAAAAAAAAAACAAV0AAABjbGFzc2VzLmRleFBLBQYAAAAAAgACAIUAAACZAAAACwBub3QgUEsFBmVuZA=="))
        let original = try AndroidZIP.read(input)
        #expect(original.count == 2 && original[0].flags == 8)
        let entries = [AndroidZIP.Entry(name: "classes.dex", data: Data("new".utf8)),
                       AndroidZIP.Entry(name: "lib/x86/libapp.so", data: Data([3, 4]))]
        let merged = try AndroidZIP.write(entries, merging: input)
        let output = try AndroidZIP.read(merged)
        #expect(output.map(\.name) == ["AndroidManifest.xml", "classes.dex", "lib/x86/libapp.so"])
        let manifest = output[0]
        #expect(manifest.method == 8 && manifest.flags == 0)
        #expect(manifest.crc == AndroidZIP.crc32(Data("Rune configuration!".utf8)))
        #expect(manifest.payload == original[0].payload)
        #expect(manifest.localExtra == original[0].localExtra)
        #expect(manifest.centralExtra == original[0].centralExtra && manifest.comment == Data("base".utf8))
        #expect(output[1].payload == Data("new".utf8))
        #expect(output[2].method == 0 && output[2].payload == Data([3, 4]))
    }
}
