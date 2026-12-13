#if os(Linux)
import Foundation
import Testing
@testable import Rune

@Suite("Development file notifications")
struct DevNativeWatchTests {
    private final class Seen: @unchecked Sendable {
        let lock = NSLock()
        var paths = Set<String>()

        func add(_ batch: [HotFileEvent]) {
            lock.lock()
            defer { lock.unlock() }
            paths.formUnion(batch.map(\.url.path))
        }

        func contains(_ url: URL) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return paths.contains(url.path)
        }
    }

    @Test func movingAPopulatedDirectoryReportsItsContentsAndSkipsLinkedTrees() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("rune-watch-\(UUID().uuidString)")
        let app = root.appendingPathComponent("app")
        let external = root.appendingPathComponent("external")
        let stage = root.appendingPathComponent("staged")
        let ui = app.appendingPathComponent("UI")
        try manager.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        for directory in [external, stage, stage.appendingPathComponent("Cards")] {
            try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        try manager.createSymbolicLink(at: app.appendingPathComponent("linked"), withDestinationURL: external)
        try manager.createSymbolicLink(at: app.appendingPathComponent("loop"), withDestinationURL: app)
        try Data("func view() {}".utf8).write(to: stage.appendingPathComponent("Cards/View.swift"))
        let seen = Seen()
        let watch = try HotFileWatcher(roots: [app], extensions: ["swift"], debounceMs: 15) { seen.add($0) }
        watch.start()
        defer { watch.stop() }
        try Data().write(to: external.appendingPathComponent("Ignored.swift"))
        try manager.moveItem(at: stage, to: ui)
        let expected = ui.appendingPathComponent("Cards/View.swift")
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline && !seen.contains(expected) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(seen.contains(expected))
        #expect(!seen.contains(app.appendingPathComponent("linked/Ignored.swift")))
        #expect(!seen.contains(app.appendingPathComponent("loop/UI/Cards/View.swift")))
    }
}
#endif
