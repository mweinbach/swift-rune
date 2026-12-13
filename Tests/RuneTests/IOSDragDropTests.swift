import Foundation
import Testing
@testable import Rune

@Suite("iOS drag and drop")
struct IOSDragDropTests {
    typealias Types = IOSDropTypes
    typealias Staging = IOSDropStaging

    @Test func preserveFilesBeforeURLOrTextAndPreferConcreteImageRepresentations() throws {
        let file = try #require(Types.classify(["public.url", "public.file-url", "public.png", "public.text"], name: "/tmp/test"))
        #expect(file.kind == .file && file.type == "public.png" && file.hoverName == "test.png")
        let image = try #require(Types.classify(["public.image", "public.jpeg", "public.url"]))
        #expect(image.kind == .image && image.hoverName == "Image.jpg")
        let generic = try #require(Types.classify(["public.camera-raw-image"]))
        #expect(generic.kind == .image && generic.type == "public.image" && generic.hoverName == "Image.png")
        let custom = Types.classify(["dev.test.raw"], provider: { ["public.image", "public.heic"].contains($0) })
        #expect(custom?.type == "public.heic")
        #expect(Types.classify(["public.zip-archive", "public.text"])?.kind == .file)
        #expect(Types.classify(["public.python-script"])?.kind == .text)
        #expect(Types.classify(["public.data"]) == nil)
        #expect(Types.classify(["public.avi"])?.type == "public.movie")
        #expect(Types.classify(["public.aiff-audio"])?.type == "public.audio")
        #expect(Types.classify(["org.7-zip.7-zip-archive"])?.type == "public.archive")
        #expect(Types.classify(["public.text", "public.url"])?.kind == .url)
        #expect(Types.classify(["public.file-url"], name: "picture.JPG")?.suffix == "jpg")
    }

    @Test func mixedSessionAndLocalAdmission() throws {
        let text = try #require(Types.classify(["public.utf8-plain-text"]))
        let image = try #require(Types.classify(["public.png"]))
        #expect(Types.Plan([text]).text)
        #expect(!Types.Plan([]).supported)
        let mixed = Types.Plan([image, text, image])
        #expect(mixed.text && mixed.paths == ["Image.png", "Image.png"])
        let capped = Types.Plan(Array(repeating: image, count: 64) + [text])
        #expect(!capped.text && capped.paths.count == 64)
        #expect(Types.canHandle(hasTargets: true, local: false, withinApp: false, supported: true))
        #expect(Types.canHandle(hasTargets: true, local: true, withinApp: true, supported: true))
        #expect(!Types.canHandle(hasTargets: true, local: true, withinApp: false, supported: true))
        #expect(!Types.canHandle(hasTargets: false, local: false, withinApp: false, supported: true))
        #expect(!Types.canHandle(hasTargets: true, local: false, withinApp: false, supported: false))
    }

    @Test func typesExportsAndPromises() throws {
        for (mime, suffix) in [("image/PNG", "png"), ("image/jpeg", "jpg"), ("application/pdf", "pdf"),
                               ("text/html;charset=UTF-8", "html"), ("text/markdown", "md")] {
            let type = try #require(Types.uti(mime: mime))
            #expect(Types.ext(type) == suffix)
            #expect(Types.uti(extension: suffix.uppercased()) == type)
        }
        let item = DragItem().urlWithTitle("https://example.org/桥", title: "Bridge")
            .promiseBytes("book.pdf") { Data([1, 2]) }.operation([.copy, .move]).withinApp()
        let exported = IOSDragExport(item)
        #expect(exported.allowsMove && exported.withinApp)
        #expect(exported.title == "Bridge")
        #expect(exported.promises.first?.type == "com.adobe.pdf")
        let url = try #require(exported.representations.first { $0.type == "public.url" })
        #expect(String(decoding: url.data, as: UTF8.self) == "https://example.org/%E6%A1%A5")
        let files = IOSDragExport(item.file(path: "/tmp/book.pdf"))
        #expect(!files.representations.contains { $0.type == "public.url" })
        #expect(files.files.count == 1)
    }

    @Test func textAndURLCapsShareOneBudgetAndChargeLossyExpansion() {
        var stage = Staging(remaining: 36)
        let rejected = ["file:///private/x", "javascript:bad", "vbscript:bad", "//example.org", "https://", "bad\u{0}data", ""]
        for url in rejected {
            let text = stage.decode(Data(url.utf8), url: true)
            #expect(text == nil)
        }
        #expect(stage.remaining == 36)
        var plain = Staging()
        // URL drops deliver the URI as text. The shared URI-list policy
        // also permits data and application-specific schemes.
        for url in ["data:text/plain,note", "rune://document/page", "mailto:team@example.org"] {
            let delivered = plain.decode(Data(url.utf8), url: true)
            #expect(delivered == url)
        }
        let link = stage.decode(Data("https://test.io\0\0".utf8), url: true)
        #expect(link == "https://test.io" && stage.remaining == 21)
        let text = stage.decode(Data([255, 0]), url: false)
        #expect(text == "�" && stage.remaining == 18)
        let tooLarge = stage.decode(Data(repeating: 1, count: 19), url: false)
        #expect(tooLarge == nil && stage.remaining == 18)
        var unlimited = Staging()
        let hugeLink = unlimited.decode(Data(repeating: 65, count: ClipboardURIList.maxURLBytes + 1), url: true)
        let hugeText = unlimited.decode(Data(repeating: 65, count: Types.textLimit + 1), url: false)
        #expect(hugeLink == nil && hugeText == nil && unlimited.remaining == Types.batchLimit)
    }

    @Test func pathSanitizationAndSourceSuffix() {
        #expect(Staging.leaf("../../a\\b:ad\u{0}\n.png") == "bad.png")
        #expect(Staging.leaf(" / .. ") == nil)
        #expect(Staging.leaf("x/") == nil)
        #expect(Staging.leaf("...  hello") == "hello")
        #expect(Staging.filename(at: 0, suggested: "photo.txt", source: "img.png", fallback: "jpg") == "photo.png")
        #expect(Staging.filename(at: 0, suggested: "literal.gif", source: nil, fallback: "jpg") == "literal.gif")
        #expect(Staging.filename(at: 2, suggested: nil, source: nil, fallback: "jpg") == "drop-3.jpg")
        #expect(Staging.leaf(String(repeating: "日", count: 400))?.utf8.count == 120)
    }

    #if !os(WASI)
    @Test func boundedCopiesCleanFailedFilesWithoutOverwritingExistingOnes() throws {
        let directory = try Staging.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var stage = Staging(remaining: 14)
        let payload = Data([1, 2, 3, 4])
        let first = try stage.stage(payload, name: "../photo.png", in: directory, limit: 4)
        let second = try stage.copy(first, name: "photo.png", in: directory, limit: 4)
        #expect(second.lastPathComponent == "photo-2.png")
        #expect(try Data(contentsOf: second) == payload)
        #expect(throws: IOSDropStaging.Failure.self) {
            _ = try stage.copy(first, name: "overflow.png", in: directory, limit: 3)
        }
        #expect(stage.remaining == 6)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("overflow.png").path))
        _ = try stage.copy(second, name: "photo.png", in: directory, limit: 6)
        #expect(throws: IOSDropStaging.Failure.self) {
            _ = try stage.stage(payload, name: "unused.png", in: directory, limit: 5)
        }
        #expect(stage.remaining == 2)
        #expect(try Data(contentsOf: first) == payload)
    }

    @Test func failedImageCopyRetriesDataOnceOutsideTheBatchLock() throws {
        let batch = IOSDropBatch(count: 1, budget: 3) {}
        let png = try #require(Types.classify(["public.png"], name: "photo"))
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var retries = 0
        let bytes = Data([1, 2, 3])
        batch.receive(missing, at: 0, item: png) {
            retries += 1
            #expect(batch.take() == nil)
            batch.receive(missing, at: 0, item: png) { retries += 1 }
            batch.receive(bytes, at: 0, item: png)
        }
        #expect(retries == 1)
        let staged = try #require(batch.take()?.files.first)
        defer { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
        #expect(try Data(contentsOf: staged) == bytes)
        #expect(batch.take() == nil)
    }

    @Test func delayedCallbacksDeliverInProviderOrderAndOnlyOnce() throws {
        let batch = IOSDropBatch(count: 4, budget: 16) {}
        let text = try #require(Types.classify(["public.text"]))
        let png = try #require(Types.classify(["public.png"], name: "image"))
        batch.receive(Data("two".utf8), at: 3, item: text)
        batch.receive(Data([1, 2]), at: 1, item: png)
        batch.receive(Data("ignored".utf8), at: 3, item: text)
        batch.receive(nil as URL?, at: 2, item: png)
        #expect(batch.take() == nil)
        batch.receive(Data("one".utf8), at: 0, item: text)
        let result = try #require(batch.take())
        let url = try #require(result.files.first)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(result.files.count == 1 && url.lastPathComponent == "image.png")
        #expect(result.text == "one\ntwo")
        #expect(batch.take() == nil)
    }
    #endif

    @Test func hoverMoveExitAndCommitRespectLiveMoveAdmission() throws {
        var hover = IOSDropHover()
        let plan = Types.Plan([try #require(Types.classify(["public.text"]))])
        let ignored = hover.update(.init([]))
        let entered = hover.update(plan)
        let moved = hover.update(plan)
        #expect(ignored == nil && entered == .enter(plan) && moved == .move)
        hover.record(.move)
        let accepted = hover.begin(at: Vec2(30, 18), allowsMove: true)
        let fallback = hover.begin(at: Vec2(30, 19), allowsMove: false)
        #expect(accepted.operation == .move && accepted.allowed == [.copy, .move])
        #expect(fallback.operation == .copy && fallback.allowed == .copy)
        let first = hover.leave(), second = hover.leave()
        #expect(first && !second && !hover.hovering)
    }

    @Test func nativeLiftPreservesDeferredSourceCallbacksAndIgnoresBackground() throws {
        let runtime = Runtime(state: [String](), viewport: Vec2(200, 160)) { _, _ in
            col().sizeFull().child(el().key("source").size(90, 36)
                .dragOut(DragItem().text("hello"))
                .onDragStart { state, _ in state.append("start") }
                .onDragOutEnd { state, outcome, _ in state.append(outcome == .copied ? "copied" : "other") })
        }
        _ = runtime.frame(at: 0)
        #expect(runtime.beginDragOutAtWindow(Vec2(115, 120)) == nil)
        let point = try #require(runtime.find("source"))
        let request = try #require(runtime.beginDragOutAtWindow(point))
        #expect(request.key == "source" && request.item.text == "hello")
        #expect(runtime.state.isEmpty)
        runtime.queueDragEnd(path: request.path, .copied)
        _ = runtime.frame(at: 0.05)
        #expect(runtime.state == ["start", "copied"])
    }

    @Test func hoverAndDeliveryShareTheMappedDropTarget() throws {
        let runtime = Runtime(state: [String](), viewport: Vec2(200, 120)) { _, _ in
            el().key("target").size(160, 80).onDropText { state, text, _ in state.append(text) }
        }
        runtime.setPointerMap { _, point in point.x > 170 ? nil : point }
        _ = runtime.frame(at: 0)
        let plan = Types.Plan([try #require(Types.classify(["public.text"]))])
        var tracker = IOSDropHover()
        let point = Vec2(12, 10)
        let step = tracker.update(plan)
        let operation = runtime.updateIOSDrop(try #require(step), at: point, allowsMove: false)
        tracker.record(operation)
        #expect(operation == .copy)
        let dragID = try #require(runtime.fileDragId)
        _ = runtime.updateIOSDrop(.move, at: Vec2(190, 10), allowsMove: false)
        #expect(runtime.fileDragId == dragID)
        #expect(runtime.draggedFilesPoint == nil)
        let resumed = runtime.updateIOSDrop(.move, at: point, allowsMove: false)
        #expect(resumed == .copy)
        #expect(runtime.fileDragId == dragID)
        let dropped = runtime.deliverIOSDrop(.init([.text("file"), .text("text")]),
                                             commit: tracker.begin(at: point, allowsMove: false))
        #expect(dropped)
        _ = runtime.frame(at: 0.05)
        #expect(runtime.state == ["file\ntext"])
    }
}
