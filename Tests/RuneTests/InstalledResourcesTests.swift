#if os(macOS) || os(Linux)
import Foundation
import Testing
@testable import Rune

@Suite("Installed SwiftPM resources")
struct InstalledResourcesTests {
    @Test func stagedBundlesOutliveTheirOriginalBuildDirectory() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let output = root.appendingPathComponent("build", isDirectory: true)
        let resources = root.appendingPathComponent("Demo.app/Contents/Resources", isDirectory: true)
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: resources, withIntermediateDirectories: true)
        func stage(_ name: String) throws {
            let folder = output.appendingPathComponent(name + ".bundle", isDirectory: true)
            let content = folder.appendingPathComponent("Contents/Resources", isDirectory: true)
            try files.createDirectory(at: content, withIntermediateDirectories: true)
            try Data(name.utf8).write(to: content.appendingPathComponent("asset.txt"))
            try files.copyItem(at: folder, to: resources.appendingPathComponent(folder.lastPathComponent))
        }
        let targets = ["Rune", "RuneKit", "RuneFX", "RuneLight", "RuneKitGalleryScene"]
        for target in targets { try stage("swift-rune_" + target) }
        try stage("fork_Rune")
        try files.removeItem(at: output)
        for target in targets {
            let bundle = try #require(Bundle.packagedModule(target, in: resources))
            let file = try #require(bundle.url(forResource: "asset", withExtension: "txt"))
            #expect(try String(contentsOf: file, encoding: .utf8) == "swift-rune_" + target)
        }
        #expect(Bundle.packagedModule("Absent", in: resources) == nil)
    }

    @Test func downstreamPackageNamesRequireAnUnambiguousTarget() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let first = root.appendingPathComponent("custom_Rune.bundle", isDirectory: true)
        try files.createDirectory(at: first, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let found = try #require(Bundle.packagedModule("Rune", in: root))
        #expect(found.bundleURL.lastPathComponent == first.lastPathComponent)
        let second = root.appendingPathComponent("other_Rune.bundle", isDirectory: true)
        try files.createDirectory(at: second, withIntermediateDirectories: true)
        #expect(Bundle.packagedModule("Rune", in: root) == nil)
    }
}
#endif
