import Foundation
import RuneMotion
import XCTest
@testable import Rune

// Upstream bf28c3b5a `runtime/drop_handles_tests.rs` (cross-target `El::on_drop_file_handles`,
// `El::on_drop_rejected_file_handles`, desktop path delivery, opaque web drag-over hover +
// `FileHandle` drop routing) and `file_dialog/handle_tests.rs`
// (`file_handle_metadata_extension_mime_and_size_work_across_backends`).
final class Sync3355RuntimeDragDropHandlesTests: XCTestCase {
    struct Dropped: Equatable {
        var name: String
        var mime: String?
        var size: UInt64?
        var bytes: Data
        var path: String?
    }

    struct PaneApp {
        var paneOver = false
        var pickerOver = false
        var pickerRejectedOver = false
        var withinOver = false
        var paneDropped: [Dropped] = []
        var pickerDropped: [Dropped] = []
        var pickerRejected: [String] = []
        var desktopPaths: [URL] = []
        var lastPoint: Vec2? = nil
        var lastOp: DragOperation? = nil
        var hoverDragPathsSeen: [Bool] = []
        var pickerClaimsRejects = false
        var readOnly = false
    }

    private static func dropped(_ f: RuneFileHandle) -> Dropped {
        Dropped(name: f.name, mime: f.mime, size: f.size, bytes: (try? f.readData()) ?? Data(), path: f.path)
    }

    private static func paneView(_ s: PaneApp) -> El<PaneApp> {
        var picker = el()
            .key("picker")
            .absolute(x: 0, y: 0)
            .w(100)
            .h(100)
            .acceptsExtensions(["png", "jpg"])
            .onDropFileHandles { (s: inout PaneApp, files: [RuneFileHandle], tx: inout Tx) in
                s.lastPoint = tx.dropPoint?.local
                s.lastOp = tx.dropOperation()
                for f in files { s.pickerDropped.append(dropped(f)) }
            }
            .onDropHover { (s: inout PaneApp, over: Bool, tx: inout Tx) in
                s.pickerOver = over
                if over { s.hoverDragPathsSeen.append(!tx.dragPaths().isEmpty) }
            }
        if s.pickerClaimsRejects {
            picker = picker
                .onDropRejectedFileHandles { (s: inout PaneApp, files: [RuneFileHandle], _: inout Tx) in
                    s.pickerRejected.append(contentsOf: files.map(\.name))
                }
                .onDropRejectedHover { (s: inout PaneApp, over: Bool, _: inout Tx) in s.pickerRejectedOver = over }
        }
        return el()
            .key("pane")
            .w(300)
            .h(200)
            .onDropHoverWithin { (s: inout PaneApp, over: Bool, _: inout Tx) in s.withinOver = over }
            .onDropFileHandles { (s: inout PaneApp, files: [RuneFileHandle], tx: inout Tx) in
                s.lastPoint = tx.dropPoint?.local
                s.lastOp = tx.dropOperation()
                for f in files { s.paneDropped.append(dropped(f)) }
            }
            .onDropFiles { (s: inout PaneApp, files: [URL], _: inout Tx) in s.desktopPaths.append(contentsOf: files) }
            .onDropHover { (s: inout PaneApp, over: Bool, _: inout Tx) in s.paneOver = over }
            .dropFeedback { (s: PaneApp, info: DropInfo) in
                if s.readOnly { return DropFeedback.none() }
                return DropFeedback.new(info.defaultOperation)
            }
            .child(picker)
    }

    private func makePaneRuntime() -> Runtime<PaneApp> {
        let rt = Runtime<PaneApp>(state: PaneApp(), viewport: Vec2(300, 200), view: { s, _ in Self.paneView(s) })
        _ = rt.frame(at: 0.0)
        return rt
    }

    private func feedbackOperation(_ rt: Runtime<some Any>) -> DragOperation? {
        rt.sync2921.activeDropOperation
    }

    func testWebOpaqueHoverAndHandleDropRouteThroughHitTestAndAcceptsExtensions() {
        let rt = makePaneRuntime()
        var t = 0.0
        func frame() { t += 1.0 / 60.0; _ = rt.frame(at: t) }

        // 1. Opaque web hover over the image picker optimistically accepts (browsers hide file
        // names during dragover).
        rt.dragFileHandles(at: Vec2(40, 50), at: t)
        frame()
        XCTAssertTrue(rt.state.pickerOver, "picker must receive onDropHover(true) on web dragover")
        XCTAssertFalse(rt.state.paneOver, "inner picker wins hover over enclosing pane")
        XCTAssertTrue(rt.state.withinOver, "enclosing pane receives onDropHoverWithin(true)")
        XCTAssertEqual(rt.state.hoverDragPathsSeen, [false], "opaque web drag exposes no local paths")
        XCTAssertEqual(feedbackOperation(rt), .copy)

        // 2. Dropping a matching PNG lands on the picker with readable bytes, mime, size, and
        // drop point.
        let png = RuneFileHandle.fromBytes(name: "photo.PNG", bytes: Data("PNGDATA".utf8)).withMime("image/png")
        rt.dropFileHandles([png], at: Vec2(40, 50), at: t)
        frame()
        XCTAssertTrue(rt.takeLastDropClaimed(), "matching drop must report claimed")
        XCTAssertFalse(rt.state.pickerOver || rt.state.withinOver, "drop clears hover state")
        XCTAssertEqual(rt.state.pickerDropped, [Dropped(name: "photo.PNG", mime: "image/png", size: 7, bytes: Data("PNGDATA".utf8), path: nil)])
        XCTAssertEqual(rt.state.lastPoint, Vec2(40, 50))
        XCTAssertEqual(rt.state.lastOp, .copy)
        XCTAssertTrue(rt.state.paneDropped.isEmpty)

        // 3. A non-image dropped over the picker bubbles up to the enclosing pane when the picker
        // doesn't claim rejects.
        let pdf = RuneFileHandle.fromBytes(name: "spec.pdf", bytes: Data("%PDF".utf8)).withMime("application/pdf")
        rt.dragFileHandles(at: Vec2(40, 50), at: t)
        frame()
        XCTAssertTrue(rt.state.pickerOver)
        rt.dropFileHandles([pdf], at: Vec2(40, 50), at: t)
        frame()
        XCTAssertTrue(rt.takeLastDropClaimed(), "enclosing pane claims bubbled drop")
        XCTAssertFalse(rt.state.pickerOver)
        XCTAssertEqual(rt.state.paneDropped.count, 1)
        XCTAssertEqual(rt.state.paneDropped.first?.name, "spec.pdf")
        XCTAssertEqual(rt.state.paneDropped.first?.mime, "application/pdf")
        XCTAssertEqual(rt.state.paneDropped.first?.size, 4)
        XCTAssertEqual(rt.state.paneDropped.first?.bytes, Data("%PDF".utf8))
        XCTAssertNil(rt.state.paneDropped.first?.path, "web/memory handle has no filesystem path")

        // 4. With onDropRejectedFileHandles, a mixed drop splits accepted and rejected cleanly on
        // the picker.
        rt.update(at: t) { s, _ in
            s.pickerClaimsRejects = true
            s.pickerDropped.removeAll()
            s.paneDropped.removeAll()
        }
        frame()
        let jpg = RuneFileHandle.fromBytes(name: "a.jpg", bytes: Data("JPG".utf8)).withMime("image/jpeg")
        let doc = RuneFileHandle.fromBytes(name: "b.txt", bytes: Data("TXT".utf8)).withMime("text/plain")
        rt.dropFileHandles([jpg, doc], at: Vec2(40, 50), at: t)
        frame()
        XCTAssertTrue(rt.takeLastDropClaimed())
        XCTAssertEqual(rt.state.pickerDropped.map(\.name), ["a.jpg"])
        XCTAssertEqual(rt.state.pickerRejected, ["b.txt"])
        XCTAssertTrue(rt.state.paneDropped.isEmpty)
    }

    func testDesktopPathDropsDeliverToBothOnDropFilesAndOnDropFileHandles() {
        let rt = makePaneRuntime()

        // Drop a .txt on the pane (outside the 100x100 picker) via desktop dropFiles.
        let url = URL(fileURLWithPath: "notes/meeting.txt")
        rt.dragFiles([url], at: Vec2(200, 120), at: 0.01)
        _ = rt.frame(at: 0.016)
        XCTAssertTrue(rt.state.paneOver)
        rt.dropFiles([url], at: Vec2(200, 120), at: 0.02)
        _ = rt.frame(at: 0.032)
        XCTAssertTrue(rt.takeLastDropClaimed())
        XCTAssertEqual(rt.state.desktopPaths, [url], "existing onDropFiles stays unchanged")
        XCTAssertEqual(rt.state.paneDropped.count, 1)
        XCTAssertEqual(rt.state.paneDropped.first?.name, "meeting.txt")
        XCTAssertEqual(rt.state.paneDropped.first?.path, url.path)
    }

    struct SplitApp {
        var desktopHits = 0
        var handleHits: [String] = []
        var hasOuter = false
    }

    func testDesktopOnlyOnDropFilesIsSkippedForWebHandlesAndUnclaimedReportsFalse() {
        let rt = Runtime<SplitApp>(state: SplitApp(), viewport: Vec2(200, 200), view: { s, _ in
            let inner = el()
                .key("desktop-only")
                .absolute(x: 0, y: 0)
                .w(100)
                .h(100)
                .onDropFiles { (s: inout SplitApp, _: [URL], _: inout Tx) in s.desktopHits += 1 }
            let root: El<SplitApp> = el().key("root").w(200).h(200).child(inner)
            if s.hasOuter {
                return root.onDropFileHandles { (s: inout SplitApp, files: [RuneFileHandle], _: inout Tx) in
                    s.handleHits.append(contentsOf: files.map(\.name))
                }
            }
            return root
        })
        _ = rt.frame(at: 0.0)

        // 1. With no handle target anywhere, desktop-only onDropFiles claims neither the web
        // hover nor the drop.
        rt.dragFileHandles(at: Vec2(50, 50), at: 0.01)
        _ = rt.frame(at: 0.016)
        XCTAssertNil(feedbackOperation(rt))
        rt.dropFileHandles([RuneFileHandle.fromBytes(name: "a.txt", bytes: Data("x".utf8))], at: Vec2(50, 50), at: 0.02)
        _ = rt.frame(at: 0.032)
        XCTAssertFalse(rt.takeLastDropClaimed(), "unclaimed web drop lets browser fall back to focused text field")
        XCTAssertEqual(rt.state.desktopHits, 0)

        // 2. With an outer onDropFileHandles target, the desktop-only inner target is skipped and
        // the outer receives the drop.
        rt.update(at: 0.04) { s, _ in s.hasOuter = true }
        _ = rt.frame(at: 0.048)
        rt.dragFileHandles(at: Vec2(50, 50), at: 0.05)
        _ = rt.frame(at: 0.064)
        XCTAssertEqual(feedbackOperation(rt), .copy)
        rt.dropFileHandles([RuneFileHandle.fromBytes(name: "b.txt", bytes: Data("y".utf8))], at: Vec2(50, 50), at: 0.07)
        _ = rt.frame(at: 0.08)
        XCTAssertTrue(rt.takeLastDropClaimed())
        XCTAssertEqual(rt.state.handleHits, ["b.txt"])
        XCTAssertEqual(rt.state.desktopHits, 0)
    }

    func testWebDropFeedbackRefusalAndMoveModifierWorkWithHandleDrops() {
        let rt = makePaneRuntime()
        // Upstream holds Shift; Swift's `DragOperations.resolve` maps Move to Cmd.
        var moveMods = Mods.none
        moveMods.cmd = true
        let all: DragOperations = [.copy, .move, .link]
        rt.dragFileHandles(at: Vec2(200, 120), mods: moveMods, allowed: all, at: 0.01)
        _ = rt.frame(at: 0.016)
        XCTAssertEqual(feedbackOperation(rt), .move)

        // Moving to read-only refuses the drop and leaves claimed = false.
        rt.update(at: 0.02) { s, _ in s.readOnly = true }
        _ = rt.frame(at: 0.032)
        XCTAssertTrue(rt.dragFilesTo(Vec2(200, 120), mods: moveMods, allowed: all, at: 0.04))
        _ = rt.frame(at: 0.048)
        XCTAssertNil(feedbackOperation(rt))

        rt.dropFileHandles(
            [RuneFileHandle.fromBytes(name: "a.txt", bytes: Data("1".utf8))],
            at: Vec2(200, 120),
            mods: moveMods,
            allowed: all,
            operation: nil,
            at: 0.05
        )
        _ = rt.frame(at: 0.064)
        XCTAssertFalse(rt.takeLastDropClaimed(), "drop refused by dropFeedback must not claim")
        XCTAssertTrue(rt.state.paneDropped.isEmpty)

        // Leave clears hover cleanly.
        rt.update(at: 0.07) { s, _ in s.readOnly = false }
        _ = rt.frame(at: 0.08)
        rt.dragFileHandles(at: Vec2(200, 120), at: 0.09)
        _ = rt.frame(at: 0.096)
        XCTAssertTrue(rt.state.paneOver)
        rt.dragFilesLeave(at: 0.1)
        _ = rt.frame(at: 0.112)
        XCTAssertFalse(rt.state.paneOver)
        XCTAssertFalse(rt.state.withinOver)
        XCTAssertNil(rt.fileDragId)
    }

    struct HasTargets { var on = false }

    func testHasDropTargetsRecognizesOnDropFileHandles() {
        let rt = Runtime<HasTargets>(state: HasTargets(), viewport: Vec2(100, 100), view: { s, _ in
            let root: El<HasTargets> = el().w(100).h(100)
            if s.on {
                return root.child(el().key("h").w(50).h(50).onDropFileHandles { (_: inout HasTargets, _: [RuneFileHandle], _: inout Tx) in })
            }
            return root
        })
        _ = rt.frame(at: 0.0)
        XCTAssertFalse(rt.hasDropTargets())
        rt.update(at: 0.01) { s, _ in s.on = true }
        _ = rt.frame(at: 0.016)
        XCTAssertTrue(rt.hasDropTargets())
    }

    func testFileHandleMetadataExtensionMimeAndSizeWorkAcrossBackends() throws {
        // In-memory handle: extension, dynamic size, and withMime sharing the buffer.
        let mem = RuneFileHandle.fromBytes(name: "archive.tar.gz", bytes: Data("abcdef".utf8))
        XCTAssertEqual(mem.extension, "gz")
        XCTAssertNil(mem.mime)
        XCTAssertEqual(mem.size, 6)

        let typed = mem.withMime("application/gzip")
        XCTAssertEqual(typed.mime, "application/gzip")
        XCTAssertEqual(typed.size, 6)
        try typed.writeData(Data("1234567890".utf8))
        XCTAssertEqual(mem.size, 10)
        XCTAssertNil(typed.withMime("").mime)

        XCTAssertNil(RuneFileHandle.fromBytes(name: "README", bytes: Data()).extension)
        XCTAssertNil(RuneFileHandle.fromBytes(name: ".gitignore", bytes: Data()).extension)

        // Path-backed handle: extension and disk size via metadata.
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-sync3355-meta-\(UUID().uuidString).bin")
        let ph = RuneFileHandle.fromPath(path)
        XCTAssertEqual(ph.extension, "bin")
        XCTAssertNil(ph.mime)
        XCTAssertNil(ph.size, "non-existent path returns nil")
        try ph.writeData(Data("0123456789".utf8))
        XCTAssertEqual(ph.size, 10)
        let typedPath = ph.withMime("application/octet-stream")
        XCTAssertEqual(typedPath.path, ph.path, "withMime keeps the path")
        XCTAssertEqual(typedPath.size, 10)
        XCTAssertEqual(try typedPath.readData(), Data("0123456789".utf8))
        try? FileManager.default.removeItem(at: path)
    }
}
