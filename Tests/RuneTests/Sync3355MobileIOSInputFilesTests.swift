import Foundation
import Testing
@testable import Rune

/// Host-runnable coverage for the portable parts of upstream `crates/rune/src/platform/ios/files.rs`
/// (5d631b188): security-scoped guard lifetime, outcome building, and save placeholder export.
@Suite("Sync3355 Mobile iOS Input — security-scoped files (platform/ios/files.rs)")
struct Sync3355MobileIOSInputFilesTests {
    final class Ledger: @unchecked Sendable {
        private let lock = NSLock()
        private var started: [String] = []
        private var stopped: [String] = []
        func start(_ url: URL) { lock.withLock { started.append(url.path) } }
        func stop(_ url: URL) { lock.withLock { stopped.append(url.path) } }
        var starts: [String] { lock.withLock { started } }
        var stops: [String] { lock.withLock { stopped } }
    }

    @Test("guard stops access exactly once on release iff start returned true")
    func guardStopsAccessOnReleaseIffStarted() {
        let ledger = Ledger()
        do {
            let g = IOSSecurityScopedGuard.acquire(
                URL(fileURLWithPath: "/picked/a.md"),
                start: { ledger.start($0); return true },
                stop: { ledger.stop($0) }
            )
            #expect(g?.path == "/picked/a.md")
            #expect(g?.isActive == true)
            #expect(g?.displayName == "a.md")
            #expect(ledger.stops.isEmpty)
        }
        #expect(ledger.starts == ["/picked/a.md"])
        #expect(ledger.stops == ["/picked/a.md"])

        // Inside the sandbox: start returns NO, so no stop is issued.
        do {
            let g = IOSSecurityScopedGuard.acquire(
                URL(fileURLWithPath: "/sandbox/b.md"),
                start: { _ in false },
                stop: { ledger.stop($0) }
            )
            #expect(g?.isActive == false)
        }
        #expect(ledger.stops == ["/picked/a.md"])

        // Non-file URLs are refused without touching security scope.
        let web = IOSSecurityScopedGuard.acquire(
            URL(string: "https://example.com/x")!,
            start: { ledger.start($0); return true },
            stop: { ledger.stop($0) }
        )
        #expect(web == nil)
        #expect(ledger.starts == ["/picked/a.md"])
    }

    @Test("build_outcome: path picks return guards for tracking; handle picks own their guards")
    func buildOutcomePathsAndHandles() throws {
        let ledger = Ledger()
        func guards() -> [IOSSecurityScopedGuard] {
            IOSFiles.acquireGuards(
                [URL(fileURLWithPath: "/p/one.txt"), URL(string: "https://nope")!, URL(fileURLWithPath: "/p/two.txt")],
                start: { _ in true },
                stop: { ledger.stop($0) }
            )
        }

        let single = IOSFiles.buildOutcome(multiple: false, handles: false, guards: guards())
        #expect(single.outcome == .success(.single(URL(fileURLWithPath: "/p/one.txt"))))
        #expect(single.pathGuards.map(\.path) == ["/p/one.txt", "/p/two.txt"])

        let many = IOSFiles.buildOutcome(multiple: true, handles: false, guards: guards())
        #expect(many.outcome == .success(.many([URL(fileURLWithPath: "/p/one.txt"), URL(fileURLWithPath: "/p/two.txt")])))

        let handles = IOSFiles.buildOutcome(multiple: true, handles: true, guards: guards())
        #expect(handles.pathGuards.isEmpty)
        guard case .success(.handles(let list?)) = handles.outcome else {
            Issue.record("expected handles outcome")
            return
        }
        #expect(list.map(\.name) == ["one.txt", "two.txt"])
        #expect(list.allSatisfy { $0.provider is IOSSecurityScopedFileHandleProvider })

        #expect(IOSFiles.buildOutcome(multiple: false, handles: false, guards: []).outcome == .success(.single(nil)))
        #expect(IOSFiles.buildOutcome(multiple: true, handles: true, guards: []).outcome == .success(.handles(nil)))
    }

    @Test("tracked guards release through the bounded tracker")
    func trackedGuardsReleaseThroughTracker() {
        let ledger = Ledger()
        var tracker = IOSSecurityScopeTracker<IOSSecurityScopedGuard>(capacity: 1)
        for path in ["/t/a", "/t/b"] {
            let g = IOSSecurityScopedGuard.acquire(URL(fileURLWithPath: path), start: { _ in true }, stop: { ledger.stop($0) })!
            tracker.track(g.path, g)
        }
        #expect(ledger.stops == ["/t/a"])
        tracker.clear()
        #expect(ledger.stops == ["/t/a", "/t/b"])
    }

    @Test("save placeholder export creates a sanitized empty file in a fresh temp dir")
    func savePlaceholderExport() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-ios-files-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let first = try IOSFiles.createSavePlaceholder(suggestedName: "../evil/notes.md", in: root).get()
        let second = try IOSFiles.createSavePlaceholder(suggestedName: "notes.md", in: root).get()
        #expect(first.file.lastPathComponent == "notes.md")
        #expect(first.file.deletingLastPathComponent().standardizedFileURL == first.directory.standardizedFileURL)
        #expect(first.directory != second.directory, "each export gets its own directory")
        #expect(FileManager.default.fileExists(atPath: first.file.path))
        #expect((try Data(contentsOf: first.file)).isEmpty)

        IOSFiles.cleanupTempDir(first.directory)
        #expect(!FileManager.default.fileExists(atPath: first.directory.path))
        IOSFiles.cleanupTempDir(nil)
    }

    @Test("security-scoped provider reads and rewrites the picked file")
    func providerReadsAndWrites() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-ios-provider-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("doc.txt")
        try Data("hello".utf8).write(to: file)

        let acquired = IOSSecurityScopedGuard.acquire(file, start: { _ in false }, stop: { _ in })
        let g = try #require(acquired)
        let provider = IOSSecurityScopedFileHandleProvider(scopeGuard: g)
        let handle = RuneFileHandle(name: g.displayName, path: g.path, provider: provider)
        #expect(try handle.readData() == Data("hello".utf8))
        #expect(try handle.readRangeBytes(offset: 1, length: 3) == Data("ell".utf8))
        #expect(try handle.readRangeBytes(offset: 9, length: 1).isEmpty)
        try handle.writeData(Data("bye".utf8))
        #expect(try Data(contentsOf: file) == Data("bye".utf8))
        #expect(provider.size == 3)
    }
}
