import Foundation
import Testing
@testable import Rune

/// Port of upstream `crates/rune/src/platform/ios/picker_tests.rs` (5d631b188).
@Suite("Sync3355 Mobile iOS Input — document picker planning (platform/ios/picker_tests.rs)")
struct Sync3355MobileIOSInputPickerTests {
    @Test("content_types_for folder always uses public.folder")
    func contentTypesForFolderAlwaysUsesPublicFolder() {
        let opts = FileDialogOptions().filter("Images", extensions: ["png", "jpg"])
        #expect(IOSPicker.contentTypes(for: .folder, filters: opts.filters) == [.identifier("public.folder")])
    }

    @Test("content_types_for save is empty for export mode")
    func contentTypesForSaveIsEmptyForExportMode() {
        let opts = FileDialogOptions().filter("JSON", extensions: ["json"])
        #expect(IOSPicker.contentTypes(for: .save, filters: opts.filters).isEmpty)
    }

    @Test("content_types_for open falls back to public.item when unfiltered or wildcard")
    func contentTypesForOpenFallsBackToPublicItemWhenUnfilteredOrWildcard() {
        #expect(IOSPicker.contentTypes(for: .open, filters: [FileDialogFilter]()) == [.identifier("public.item")])
        let wildcard = FileDialogOptions()
            .filter("Images", extensions: ["png"])
            .filter("All", extensions: ["*"])
        #expect(IOSPicker.contentTypes(for: .open, filters: wildcard.filters) == [.identifier("public.item")])
        let allMime = FileDialogOptions().filter("Any", extensions: ["*/*"])
        #expect(IOSPicker.contentTypes(for: .open, filters: allMime.filters) == [.identifier("public.item")])
    }

    @Test("content_types_for open maps and deduplicates extensions and MIMEs")
    func contentTypesForOpenMapsAndDeduplicatesExtensionsAndMimes() {
        let opts = FileDialogOptions()
            .filter("Images", extensions: ["*.PNG", ".jpg", "jpeg", "image/jpeg", "image/png"])
            .filter("Custom", extensions: [".rs", "RS", "application/vnd.rune+json"])
        #expect(IOSPicker.contentTypes(for: .open, filters: opts.filters) == [
            .identifier("public.png"),
            .identifier("public.jpeg"),
            .fileExtension("rs"),
            .mimeType("application/vnd.rune+json"),
        ])
    }

    @Test("content_types_for open maps MIME media ranges to Apple UTIs")
    func contentTypesForOpenMapsMimeMediaRangesToAppleUTIs() {
        let opts = FileDialogOptions().filter(
            "Media",
            extensions: ["image/*", "audio/*", "video/*", "text/*", "font/*", "application/*"]
        )
        #expect(IOSPicker.contentTypes(for: .open, filters: opts.filters) == [
            .identifier("public.image"),
            .identifier("public.audio"),
            .identifier("public.movie"),
            .identifier("public.text"),
            .identifier("public.font"),
            .identifier("public.data"),
        ])
        // Unknown media range widens safely to public.item.
        let unknown = FileDialogOptions().filter("X", extensions: ["x-custom/*"])
        #expect(IOSPicker.contentTypes(for: .open, filters: unknown.filters) == [.identifier("public.item")])
    }

    @Test("content_types_for open ignores invalid entries and falls back safely")
    func contentTypesForOpenIgnoresInvalidEntriesAndFallsBackSafely() {
        let bad = FileDialogOptions().filter("Bad", extensions: ["", "   ", "bad\0ext", "a/b/c"])
        #expect(IOSPicker.contentTypes(for: .open, filters: bad.filters) == [.identifier("public.item")])
    }

    @Test("filter pattern parsing matches file_dialog/filter.rs")
    func filterPatternParsingMatchesUpstream() {
        #expect(IOSPicker.parseFilterPattern("*") == .wildcard)
        #expect(IOSPicker.parseFilterPattern("*.*") == .wildcard)
        #expect(IOSPicker.parseFilterPattern("*/*") == .wildcard)
        #expect(IOSPicker.parseFilterPattern("*.") == .wildcard)
        #expect(IOSPicker.parseFilterPattern(" *.PNG ") == .fileExtension("PNG"))
        #expect(IOSPicker.parseFilterPattern("Image/PNG") == .mime("image/png"))
        #expect(IOSPicker.parseFilterPattern("image/*") == .mime("image/*"))
        #expect(IOSPicker.parseFilterPattern("*/png") == nil)
        #expect(IOSPicker.parseFilterPattern("image/png; q=1") == nil)
        #expect(IOSPicker.parseFilterPattern("a/b/c") == nil)
        #expect(IOSPicker.parseFilterPattern("bad\0ext") == nil)
        #expect(IOSPicker.parseFilterPattern("   ") == nil)
    }

    @Test("suggested_save_file_name sanitizes and infers extension")
    func suggestedSaveFileNameSanitizesAndInfersExtension() {
        #expect(IOSPicker.suggestedSaveFileName(FileDialogOptions(fileName: "report.pdf")) == "report.pdf")
        #expect(IOSPicker.suggestedSaveFileName(FileDialogOptions(fileName: "../../secret/notes.md")) == "notes.md")
        #expect(IOSPicker.suggestedSaveFileName(FileDialogOptions(fileName: "...").filter("JSON", extensions: ["json"])) == "Untitled.json")
        #expect(IOSPicker.suggestedSaveFileName(FileDialogOptions(fileName: "bad\0name:here")) == "badnamehere")
        #expect(IOSPicker.suggestedSaveFileName(FileDialogOptions()) == "Untitled")
    }

    struct S {
        var single: [FileDialogResult] = []
        var many: [FileDialogFilesResult] = []
    }

    @Test("take_pick claims dialog once and delivers single and multi answers")
    func takePickClaimsDialogOnceAndDeliversSingleAndMultiAnswers() throws {
        let rt = Runtime<S>(state: S(), viewport: Vec2(390, 844), view: { _, _ in el() })
        _ = rt.frame(at: 0.0)

        // Request a single-file open dialog.
        rt.update(at: 0.01) { _, tx in
            let opts = FileDialogOptions(title: "Open", directory: URL(fileURLWithPath: "/Documents"))
                .filter("Markdown", extensions: ["md"])
            tx.openFile(opts) { (s: inout S, res, _) in s.single.append(res) }
        }
        _ = rt.frame(at: 1.0 / 60.0)

        let req = try #require(IOSPicker.takePick(rt), "pending dialog claimed")
        #expect(req.kind == .open)
        #expect(req.source == .fileDialog)
        #expect(!req.multiple)
        #expect(!req.handles)
        #expect(req.contentTypes == [.identifier("net.daringfireball.markdown")])
        #expect(req.directory == URL(fileURLWithPath: "/Documents"))
        #expect(IOSPicker.takePick(rt) == nil, "showing dialog is not claimed twice")

        // Stale answer id is ignored; real id delivers path.
        var stale = req
        stale.id += 99
        IOSPicker.deliver(IOSPicker.pathsOutcome(multiple: false, urls: [URL(fileURLWithPath: "/wrong.md")]), for: stale, to: rt)
        IOSPicker.deliver(IOSPicker.pathsOutcome(multiple: false, urls: [URL(fileURLWithPath: "/Documents/readme.md")]), for: req, to: rt)
        _ = rt.frame(at: 2.0 / 60.0)
        #expect(rt.state.single == [.success(URL(fileURLWithPath: "/Documents/readme.md"))])

        // Request a multi-file open dialog and cancel it.
        rt.update(at: 0.05) { _, tx in
            tx.openFiles(FileDialogOptions()) { (s: inout S, res, _) in s.many.append(res) }
        }
        _ = rt.frame(at: 3.0 / 60.0)
        let req2 = try #require(IOSPicker.takePick(rt), "multi dialog claimed")
        #expect(req2.multiple)
        #expect(req2.source == .openFiles)
        #expect(IOSPicker.deliver(IOSPicker.pathsOutcome(multiple: true, urls: nil), for: req2, to: rt))
        _ = rt.frame(at: 4.0 / 60.0)
        #expect(rt.state.many == [.success(nil)])

        // Request a save dialog and answer with an error outcome.
        rt.update(at: 0.08) { _, tx in
            tx.saveFile(FileDialogOptions()) { (s: inout S, res, _) in s.single.append(res) }
        }
        _ = rt.frame(at: 5.0 / 60.0)
        let req3 = try #require(IOSPicker.takePick(rt), "save dialog claimed")
        #expect(req3.kind == .save)
        #expect(req3.suggestedName == "Untitled")
        #expect(req3.contentTypes.isEmpty)
        IOSPicker.deliver(IOSPicker.errorOutcome("no view controller"), for: req3, to: rt)
        _ = rt.frame(at: 6.0 / 60.0)
        #expect(rt.state.single.count == 2)
        #expect(rt.state.single[1] == .failure(FileDialogError("no view controller")))
    }

    @Test("extra queued openFiles requests are refused while one is claimed")
    func extraQueuedOpenFilesAreRefused() throws {
        let rt = Runtime<S>(state: S(), viewport: Vec2(390, 844), view: { _, _ in el() })
        _ = rt.frame(at: 0.0)
        rt.update(at: 0.01) { _, tx in
            tx.openFiles(FileDialogOptions()) { (s: inout S, res, _) in s.many.append(res) }
            tx.openFiles(FileDialogOptions()) { (s: inout S, res, _) in s.many.append(res) }
        }
        _ = rt.frame(at: 1.0 / 60.0)
        let req = try #require(IOSPicker.takePick(rt))
        #expect(rt.state.many == [.failure(FileDialogError(IOSPicker.errAlreadyOpen))])
        IOSPicker.deliver(IOSPicker.pathsOutcome(multiple: true, urls: [URL(fileURLWithPath: "/a"), URL(fileURLWithPath: "/b")]), for: req, to: rt)
        #expect(rt.state.many.last == .success(["/a", "/b"]))
    }

    @Test("paths, cancelled, and error outcomes match picker.rs")
    func outcomesMatchUpstream() {
        let a = URL(fileURLWithPath: "/a"), b = URL(fileURLWithPath: "/b")
        #expect(IOSPicker.pathsOutcome(multiple: false, urls: nil) == .success(.single(nil)))
        #expect(IOSPicker.pathsOutcome(multiple: true, urls: []) == .success(.many(nil)))
        #expect(IOSPicker.pathsOutcome(multiple: false, urls: [a, b]) == .success(.single(a)))
        #expect(IOSPicker.pathsOutcome(multiple: true, urls: [a, b]) == .success(.many([a, b])))
        #expect(IOSPicker.cancelledOutcome(multiple: true, handles: true) == .success(.handles(nil)))
        #expect(IOSPicker.errorOutcome("x") == .failure(FileDialogError("x")))
        #expect((try? IOSPicker.filesResult(.success(.many([a, b]))).get()) == ["/a", "/b"])
        #expect((try? IOSPicker.singleResult(.success(.many([a, b]))).get()) == a)
        let build = IOSPicker.buildRequest(id: 7, kind: .save, multiple: true, handles: true, options: FileDialogOptions(fileName: "x/y.txt"))
        #expect(!build.multiple, "multiple only applies to Open")
        #expect(build.suggestedName == "y.txt")
    }

    @Test("security scope tracker deduplicates, evicts FIFO, and releases on clear")
    func securityScopeTrackerDeduplicatesEvictsFIFOAndReleasesOnClear() {
        final class Drops: @unchecked Sendable {
            var count = 0
        }
        final class CountingGuard {
            let drops: Drops
            init(_ drops: Drops) { self.drops = drops }
            deinit { drops.count += 1 }
        }

        let drops = Drops()
        var tracker = IOSSecurityScopeTracker<CountingGuard>(capacity: 2)

        tracker.track("/a", CountingGuard(drops))
        tracker.track("/b", CountingGuard(drops))
        #expect(tracker.count == 2)
        #expect(drops.count == 0)

        // Re-picking "/a" refreshes its recency and drops the redundant new guard (1:1 start/stop).
        tracker.track("/a", CountingGuard(drops))
        #expect(tracker.count == 2)
        #expect(drops.count == 1)

        // Adding "/c" evicts "/b" (now the oldest) and keeps "/a" and "/c".
        tracker.track("/c", CountingGuard(drops))
        #expect(tracker.count == 2)
        #expect(drops.count == 2)
        #expect(tracker.contains("/a"))
        #expect(!tracker.contains("/b"))
        #expect(tracker.contains("/c"))
        #expect(tracker.paths == ["/a", "/c"])

        // Shutdown clears and releases all remaining active guards.
        tracker.clear()
        #expect(tracker.count == 0)
        #expect(drops.count == 4)

        #expect(IOSSecurityScopeTracker<CountingGuard>(capacity: 0).capacity == 1)
        #expect(IOSSecurityScopeTracker<CountingGuard>().capacity == IOSPicker.maxActiveScopes)
    }
}
