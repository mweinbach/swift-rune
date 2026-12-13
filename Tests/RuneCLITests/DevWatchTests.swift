import Foundation
import Testing
@testable import RuneCLI

@Suite("Development source snapshots")
struct DevWatchTests {
    @Test func walkAndExplicitSourcesSkipSecretsGitWorktreesBuildsAndSymlinks() throws {
        let tmp = try ProjectScratch()
        defer { tmp.remove() }
        let keep = [".gitignore", ".gitattributes", ".gitmodules", ".cargo/config", "Cargo.toml", "src/lib.rs",
                    "src/name.key.rs", "src/env", "src/entry.swift"]
        let ignored = [".git", "packages/tool/.git", ".env", ".env.local", "src/data.key", "src/public.pem",
                       "src/.envrc", ".build/debug/app", ".swiftpm/config", "node_modules/dep/main",
                       "__pycache__/data", "target/debug/cached.rs", "nested/.git/objects/chunk"]
        for name in keep + ignored { try tmp.write(name, name) }
        #if !os(Windows)
        try FileManager.default.createSymbolicLink(at: tmp.url("alias"), withDestinationURL: tmp.url("src"))
        try FileManager.default.createSymbolicLink(at: tmp.url("src/link.rs"), withDestinationURL: tmp.url(".env"))
        #endif
        #expect(ProjectWatch.walk(tmp.directory) == keep.sorted())
        var cache = ProjectFileCache()
        var sources = ["lib": tmp.url("src/lib.rs"), "a": tmp.url(".git"), "b": tmp.url("packages/tool/.git"),
                       "c": tmp.url(".env"), "d": tmp.url("absent"), "e": tmp.url("src/data.key")]
        #if !os(Windows)
        sources["f"] = tmp.url("src/link.rs")
        #endif
        let data = try cache.scan(sources)
        #expect(data == ["lib": Data("src/lib.rs".utf8)])
    }

    @Test func sortedChangesStableReadsAndAtomicReplacementWithSameLengthAndTimestamp() throws {
        let tmp = try ProjectScratch()
        defer { tmp.remove() }
        try tmp.write("a", "first")
        try tmp.write("z", "gone")
        var cache = ProjectFileCache()
        let sources = ["a": tmp.url("a"), "b": tmp.url("b"), "z": tmp.url("z")]
        var reads = 0
        func read(_ file: URL) throws -> Data {
            reads += 1
            return try ProjectWatch.read(file)
        }
        let before = try cache.scan(sources, read: read)
        let repeated = try cache.scan(sources, read: read)
        #expect(ProjectSnapshotDiff(before: before, after: repeated).isEmpty)
        #expect(reads == 2)
        let manager = FileManager.default
        let attrs = try manager.attributesOfItem(atPath: tmp.url("a").path)
        let modified = try #require(attrs[.modificationDate] as? Date)
        try tmp.write("a", "other")
        #if !os(Windows)
        try manager.setAttributes([.modificationDate: modified], ofItemAtPath: tmp.url("a").path)
        #else
        try manager.setAttributes([.modificationDate: modified.addingTimeInterval(1)], ofItemAtPath: tmp.url("a").path)
        #endif
        try tmp.write("b", "new")
        try manager.removeItem(at: tmp.url("z"))
        let after = try cache.scan(sources, read: read)
        let diff = ProjectSnapshotDiff(before: before, after: after)
        #expect(reads == 4)
        #expect(diff.modified == ["a"])
        #expect(diff.added == ["b"])
        #expect(diff.removed == ["z"])
        #expect(diff.allChanged == ["a", "b", "z"])
    }

    @Test func partialWritesLeaveLastCompleteCacheAvailable() throws {
        let tmp = try ProjectScratch()
        defer { tmp.remove() }
        try tmp.write("source", "before")
        var cache = ProjectFileCache()
        let sources = ["a": tmp.url("source")]
        _ = try cache.scan(sources)
        try tmp.write("source", "intermediate")
        #expect(throws: CLIError.self) {
            try cache.scan(sources) { file in
                let bytes = try ProjectWatch.read(file)
                try tmp.write("source", "final")
                return bytes
            }
        }
        #expect(try cache.scan(sources) == ["a":Data("final".utf8)])
    }
}
