#if !os(WASI)
import Foundation
import Testing
@testable import RunePreview

struct PreviewFilesTests {
    @Test func standaloneNoFollowOperationsAndBoundedReader() throws {
        let manager = FileManager.default
        let dir = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: dir) }
        let child = try ensureDirNoSymlink(dir, "nested/files")
        try checkNoSymlinkDir(child)
        #expect(try !isSymlinkOrReparse(child))
        let path = child.appendingPathComponent("values")
        let bytes = (0..<66_000).map { UInt8(truncatingIfNeeded: $0) }
        try writeFileNoSymlink(path, bytes: bytes)
        let checked = try checkNoSymlinkWithin(dir, "nested/files/values")
        #expect(checked.path == path.path)
        let file = try openReadNoFollow(path)
        #expect(try file.read(upToCount: 0).isEmpty)
        #expect(try file.read(upToCount: 3) == Data(bytes.prefix(3)))
        #expect(throws: PreviewError.self) { try file.read(upToCount: -1) }
        try file.close()
        #expect(try readFileBounded(path, limit: UInt64(bytes.count)) == bytes)
        #expect(throws: PreviewError.self) { try readFileBounded(path, limit: UInt64(bytes.count - 1)) }
        #expect(throws: PreviewError.self) { try checkNoSymlinkWithin(dir, "nested/files") }
        #expect(throws: PreviewError.self) { try checkNoSymlinkWithin(dir, "") }
        #expect(throws: PreviewError.self) { try ensureDirNoSymlink(dir, "nested/../bad") }
        #expect(throws: PreviewError.self) { try ensureDirNoSymlink(dir, "nested/../\u{301}files") }
        #expect(throws: PreviewError.self) { try ensureDirNoSymlink(dir, "/absolute") }
        #expect(throws: PreviewError.self) { try ensureDirNoSymlink(dir, "nested/files/values/directory") }
    }

    @Test func diskRoundTripTamperingAndBudget() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundle = try buildBundle(previewFixture(2))
        try writeBundle(to: dir, bundle: bundle)
        try writeBundle(to: dir, bundle: bundle)
        let manifest = try loadManifest(from: dir)
        #expect(manifest == bundle.manifest)
        try verifyBundleAssets(in: dir, manifest: manifest)

        let root = try PreviewDirectory(dir)
        var budget = ByteBudget(limit: 17)
        try root.writeFile("tiny", bytes: [1, 2, 3])
        let tiny = try root.readFile("tiny", singleLimit: 4, budget: &budget)
        #expect(tiny == [1, 2, 3])
        #expect(budget.remaining == 14)
        #expect(throws: PreviewError.self) { try root.readFile("manifest.json", singleLimit: 8192, budget: &budget) }
        #expect(budget.remaining == 14)
        #expect(try root.tryReadFile("missing", singleLimit: 15, budget: &budget) == nil)
        #expect(throws: PreviewError.self) { try root.writeFile("../outside", bytes: [0]) }

        let path = manifest.chromeCSS
        var css = try #require(bundle.files[path])
        css[0] ^= 1
        try root.writeFile(path, bytes: css)
        #expect(throws: PreviewError.self) { try verifyBundleAssets(in: dir, manifest: manifest) }
        try root.writeFile(path, bytes: [])
        #expect(throws: PreviewError.self) { try verifyBundleAssets(in: dir, manifest: manifest) }
    }

    #if !os(Windows)
    @Test func rejectsSymlinkedRootsChildrenAndLeaves() throws {
        let manager = FileManager.default
        let scratch = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = scratch.appendingPathComponent("bundle")
        defer { try? manager.removeItem(at: scratch) }
        let bundle = try buildBundle(previewFixture(2))
        try writeBundle(to: dir, bundle: bundle)
        let linked = scratch.appendingPathComponent("linked")
        try manager.createSymbolicLink(at: linked, withDestinationURL: dir)
        #expect(try isSymlinkOrReparse(linked))
        #expect(throws: PreviewError.self) { try checkNoSymlinkDir(linked) }
        #expect(throws: (any Error).self) { try ensureDirNoSymlink(linked, "no") }
        #expect(throws: PreviewError.self) { try loadManifest(from: linked) }
        #expect(throws: (any Error).self) { try writeBundle(to: linked, bundle: bundle) }

        let css = dir.appendingPathComponent(bundle.manifest.chromeCSS)
        let copy = scratch.appendingPathComponent("outside")
        try manager.moveItem(at: css, to: copy)
        try manager.createSymbolicLink(at: css, withDestinationURL: copy)
        #expect(throws: PreviewError.self) { try openReadNoFollow(css) }
        #expect(throws: PreviewError.self) { try checkNoSymlinkWithin(dir, bundle.manifest.chromeCSS) }
        #expect(throws: PreviewError.self) { try writeFileNoSymlink(css, bytes: []) }
        #expect(throws: PreviewError.self) { try verifyBundleAssets(in: dir, manifest: bundle.manifest) }
        #expect(throws: PreviewError.self) { try writeBundle(to: dir, bundle: bundle) }
        var budget = ByteBudget(limit: 8192)
        let probe = try PreviewDirectory(dir).tryReadFile(bundle.manifest.chromeCSS, singleLimit: 8192, budget: &budget)
        #expect(probe == nil && budget.remaining == 8192)
        try manager.removeItem(at: css)
        try manager.moveItem(at: copy, to: css)

        let assets = dir.appendingPathComponent("assets")
        let elsewhere = scratch.appendingPathComponent("elsewhere")
        try manager.moveItem(at: assets, to: elsewhere)
        try manager.createSymbolicLink(at: assets, withDestinationURL: elsewhere)
        #expect(throws: PreviewError.self) { try verifyBundleAssets(in: dir, manifest: bundle.manifest) }
        #expect(throws: PreviewError.self) { try writeBundle(to: dir, bundle: bundle) }
    }
    #endif
}
#endif
