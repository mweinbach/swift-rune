#if os(Linux) || os(macOS)
import Foundation
import Testing
@testable import Rune
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

@Suite("Unix single-instance socket names")
struct UnixInstancePathTests {
    @Test func fallbackFitsLongIDsAndIsAccessibleOnlyToItsOwner() throws {
        let id = "com.example.a-long-app-name-0123456789abcdef"
        let path = try #require(UnixInstance.socketPath(id: id, runtimeDirectory: nil))
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
        #if os(macOS)
        #expect(parent == "/tmp/rune-\(getuid())")
        #expect(path.utf8.count <= 103)
        #else
        #expect(parent.hasSuffix("/rune-\(getuid())"))
        #expect(path.utf8.count <= 107)
        #endif
        #expect(path.hasSuffix("/rune-instance-\(id).sock"))
        var info = stat()
        #expect(lstat(parent, &info) == 0)
        #expect(info.st_mode & S_IFMT == S_IFDIR)
        #expect(info.st_uid == getuid() && info.st_mode & 0o077 == 0)
    }

    @Test func explicitScopeRejectsSymlinksUnsafeModesAndOverlongNames() throws {
        let url = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
        let link = url.appendingPathExtension("link")
        defer {
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.removeItem(at: url)
        }
        let path = try #require(UnixInstance.socketPath(id: "with/slash🦀", directory: url.path))
        #expect(path == url.path + "/rune-instance-with-slash-.sock")
        #expect(UnixInstance.socketPath(id: String(repeating: "x", count: 120), directory: url.path) == nil)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        #expect(UnixInstance.socketPath(id: "x", directory: link.path) == nil)
        try #require(chmod(url.path, 0o722) == 0)
        #expect(UnixInstance.socketPath(id: "x", directory: url.path) == nil)
    }
}
#endif
