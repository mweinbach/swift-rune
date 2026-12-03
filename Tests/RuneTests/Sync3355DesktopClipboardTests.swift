import Foundation
import Testing
import RuneMotion
@testable import Rune

/// A thread-safe hit counter for `@Sendable` lazy providers and `onLost` notices.
private final class Hits: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func hit() { lock.withLock { n += 1 } }
    var count: Int { lock.withLock { n } }
}

/// Ports of `crates/rune/src/clipboard/offer_tests.rs` (upstream cf4c3dd10 multi-MIME offers,
/// typed reads and ownership-loss notices; c8d492dda `Tx::read_primary_selection`) and
/// `overlay/primary_selection_tests.rs` (4aabd469b).
@Suite("Sync3355 desktop clipboard: multi-MIME offers, typed reads, PRIMARY reads")
@MainActor
struct Sync3355DesktopClipboardTests {
    static let utf8 = "text/plain;charset=utf-8"
    static let plain = "text/plain"

    @Test("offer_tests.rs offer_preserves_order_replaces_duplicates_and_validates_mimes")
    func offerPreservesOrderReplacesDuplicatesAndValidatesMIMEs() {
        let offer = ClipboardOffer()
            .mime("x-special/gnome-copied-files", Data("cut\nfile:///a".utf8))
            .mime("application/x-kde-cutselection", Data("1".utf8))
            .mime("", Data("ignored".utf8))
            .mime("bad mime", Data("ignored".utf8))
            .mime("bad\0mime", Data("ignored".utf8))
            .mime("x-special/gnome-copied-files", Data("copy\nfile:///b".utf8))
            .text("/b")

        #expect(offer.formats == ["x-special/gnome-copied-files", "application/x-kde-cutselection", Self.utf8, Self.plain])
        #expect(offer.resolve("x-special/gnome-copied-files") == Data("copy\nfile:///b".utf8))
        #expect(offer.resolve("UTF8_STRING") == Data("/b".utf8))
        #expect(offer.resolve("application/missing") == nil)
        // The description never leaks payload bytes.
        let described = String(describing: offer)
        #expect(described.contains("x-special/gnome-copied-files"))
        #expect(!described.contains("file:///b"))
        #expect(ClipboardOffer.isValidMIME("application/vnd.rune+json"))
        #expect(!ClipboardOffer.isValidMIME(""))
        #expect(!ClipboardOffer.isValidMIME("a b"))
        #expect(!ClipboardOffer.isValidMIME(String(repeating: "a", count: 256)))
        #expect(ClipboardOffer.maxFormatBytes == 32 * 1024 * 1024)
    }

    @Test("offer_tests.rs offer_lazy_provider_runs_on_demand (a failing provider gives nil)")
    func offerLazyProviderRunsOnDemand() {
        let calls = Hits()
        let offer = ClipboardOffer()
            .mimeLazy("application/x-lazy") {
                calls.hit()
                return Data("generated".utf8)
            }
            .mimeLazy("application/x-failing") { nil }
            .mimeLazy("application/x-huge") { Data(count: ClipboardOffer.maxFormatBytes + 1) }

        #expect(calls.count == 0, "a lazy provider must not run on construction")
        #expect(offer.resolve("application/x-lazy") == Data("generated".utf8))
        #expect(calls.count == 1)
        #expect(offer.resolve("application/x-failing") == nil)
        #expect(offer.resolve("application/x-huge") == nil, "over MAX_FORMAT_BYTES resolves to nothing")
    }

    @Test("offer_tests.rs clipboard_content_with_type_packs_all_forms_in_one_offer")
    func clipboardContentWithTypePacksAllFormsInOneOffer() {
        let content = ClipboardContent("/fixtures/a.txt", html: "<b>a.txt</b>", files: [URL(fileURLWithPath: "/fixtures/a.txt")])
            .withType("x-special/gnome-copied-files", Data("cut\nfile:///fixtures/a.txt".utf8))
            .withType("application/x-kde-cutselection", Data("1".utf8))

        #expect(content.isRich)
        #expect(content.customType("application/x-kde-cutselection") == Data("1".utf8))
        // The rich-text projection strips custom MIME types, files and images.
        let textOnly = RichClipboardPayload(content: content).answer(.rich)
        #expect(textOnly?.customType("application/x-kde-cutselection") == nil)
        #expect(textOnly?.html == "<b>a.txt</b>")
        // Every form survives an `.all` read.
        #expect(RichClipboardPayload(content: content).answer(.all)?.customType("application/x-kde-cutselection") == Data("1".utf8))

        let formats = ClipboardOffer.fromContent(content).formats
        for mime in ["x-special/gnome-copied-files", "application/x-kde-cutselection", "text/uri-list", "text/html", Self.utf8, Self.plain] {
            #expect(formats.contains(mime), "missing \(mime)")
        }
        // Custom types are part of equality; invalid names and oversized payloads are ignored.
        #expect(content != ClipboardContent("/fixtures/a.txt", html: "<b>a.txt</b>", files: [URL(fileURLWithPath: "/fixtures/a.txt")]))
        #expect(ClipboardContent("x").withType("bad mime", Data("1".utf8)).customTypes.isEmpty)
    }

    @Test("offer_tests.rs tx_copy_formats_available_formats_typed_read_and_on_lost_end_to_end")
    func txCopyFormatsAvailableFormatsTypedReadAndOnLostEndToEnd() {
        struct S {
            var copyResults: [Result<Void, CopyError>] = []
            var formats: [String] = []
            var customRead: Data?
            var missingRead: Data??
        }
        let board = Clipboard.memory()
        let rt = Runtime(state: S(), viewport: Vec2(200, 200), pixelScale: 1.0) { _, _ in col() }
        rt.useClipboard(board)
        _ = rt.frame(at: 0)

        let lost = Hits()
        let lazy = Hits()
        rt.update { _, tx in
            let offer = ClipboardOffer()
                .mime("x-special/gnome-copied-files", Data("cut\nfile:///a".utf8))
                .mimeLazy("application/x-custom") {
                    lazy.hit()
                    return Data("lazy-bytes".utf8)
                }
                .text("fallback")
                .onLost { lost.hit() }
            tx.copyFormatsThen(offer) { (s: inout S, result, _) in s.copyResults.append(result) }
        }
        _ = rt.frame(at: 0)

        #expect(rt.state.copyResults.count == 1)
        if case .success = rt.state.copyResults.first {} else { Issue.record("copy failed: \(rt.state.copyResults)") }
        #expect(lost.count == 0, "the offer still owns the clipboard")
        let expected = ["x-special/gnome-copied-files", "application/x-custom", Self.utf8, Self.plain]
        #expect(board.availableFormats() == expected)

        rt.update { _, tx in
            tx.clipboardFormats { (s: inout S, formats, _) in s.formats = formats }
            tx.readClipboardFormat("x-special/gnome-copied-files") { (s: inout S, data, _) in s.customRead = data }
            tx.readClipboardFormat("application/does-not-exist") { (s: inout S, data, _) in s.missingRead = .some(data) }
        }
        _ = rt.frame(at: 0)

        #expect(rt.state.formats == expected)
        #expect(rt.state.customRead == Data("cut\nfile:///a".utf8))
        #expect(rt.state.missingRead == .some(nil))
        #expect(board.readFormat("application/x-custom") == Data("lazy-bytes".utf8))
        #expect(lazy.count >= 1)

        // Another application claims the clipboard: `onLost` fires exactly once.
        board.setText("taken by another app")
        #expect(lost.count == 1)
        board.setText("taken again")
        #expect(lost.count == 1, "onLost must fire at most once")
    }

    @Test("offer_tests.rs on_lost_fires_on_superseded_or_failed_copy")
    func onLostFiresOnSupersededOrFailedCopy() {
        let board = Clipboard.memory()
        let rt = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: 1.0) { _, _ in col() }
        rt.useClipboard(board)
        _ = rt.frame(at: 0)

        let lostFirst = Hits()
        let lostSecond = Hits()
        // Two copyFormats in one handler: the first is superseded at once.
        rt.update { _, tx in
            tx.copyFormats(ClipboardOffer().text("one").onLost { lostFirst.hit() })
            tx.copyFormats(ClipboardOffer().text("two").onLost { lostSecond.hit() })
        }
        _ = rt.frame(at: 0)
        #expect(lostFirst.count == 1)
        #expect(lostSecond.count == 0)
        #expect(board.readRich().content.text == "two")

        // A failed write fires onLost on the failing offer, and leaves the held one alone.
        board.setFailWrites("denied")
        let lostFailed = Hits()
        rt.update { _, tx in
            tx.copyFormats(ClipboardOffer().text("three").onLost { lostFailed.hit() })
        }
        _ = rt.frame(at: 0)
        #expect(lostFailed.count == 1)
        #expect(lostSecond.count == 0)
        #expect(board.readRich().content.text == "two")
    }

    @Test("copy_formats_then reports Superseded for a copy replaced in the same handler, and the write error")
    func copyFormatsThenSupersededAndFailed() {
        struct S { var results: [String] = [] }
        func label(_ r: Result<Void, CopyError>) -> String {
            switch r {
            case .success: return "ok"
            case .failure(.superseded): return "superseded"
            case .failure(.failed(let m)): return "failed:\(m)"
            }
        }
        let board = Clipboard.memory()
        let rt = Runtime(state: S(), viewport: Vec2(200, 200), pixelScale: 1.0) { _, _ in col() }
        rt.useClipboard(board)
        _ = rt.frame(at: 0)
        rt.update { _, tx in
            tx.copyFormatsThen(ClipboardOffer().text("a")) { (s: inout S, r, _) in s.results.append("a:" + label(r)) }
            tx.copyFormatsThen(ClipboardOffer().text("b")) { (s: inout S, r, _) in s.results.append("b:" + label(r)) }
        }
        _ = rt.frame(at: 0)
        #expect(rt.state.results.sorted() == ["a:superseded", "b:ok"])

        board.setFailWrites("denied")
        rt.update { _, tx in
            tx.copyFormatsThen(ClipboardOffer().text("c")) { (s: inout S, r, _) in s.results.append("c:" + label(r)) }
        }
        _ = rt.frame(at: 0)
        #expect(rt.state.results.last == "c:failed:denied")
        #expect(label(board.writeFormats(ClipboardOffer().text("d"))) == "failed:denied")
        board.setFailWrites(nil)
        #expect(label(board.writeFormats(ClipboardOffer().text("d"))) == "ok")
    }

    @Test("offer_tests.rs wayland_mime_matching_and_uri_list_round_trip")
    func mimeMatchingAndURIListRoundTrip() {
        let offered = ["x-special/gnome-copied-files", "UTF8_STRING", Self.plain]
        #expect(ClipboardMIME.match(offered, "x-special/gnome-copied-files") == "x-special/gnome-copied-files")
        #expect(ClipboardMIME.match(offered, Self.utf8) == "UTF8_STRING")
        #expect(ClipboardMIME.match(offered, "application/x-other") == nil)
        #expect(ClipboardMIME.normalize(["a", "", "b", "a"]) == ["a", "b"])

        let raw = Data("# comment\r\nfile:///tmp/hello%20world.txt\r\nfile://localhost/var/a%25b.txt\r\nhttp://x/y\r\nfile://remote/z\r\n".utf8)
        let paths = ClipboardMIME.parseURIList(raw)
        #expect(paths.count == 2)
        #expect(paths.first?.path(percentEncoded: false).hasSuffix("hello world.txt") == true)
        #expect(paths.last?.path(percentEncoded: false).hasSuffix("a%b.txt") == true)
        let encoded = ClipboardMIME.uriList(from: paths)
        #expect(String(decoding: encoded, as: UTF8.self) == "file:///tmp/hello%20world.txt\r\nfile:///var/a%25b.txt\r\n")
        #expect(ClipboardMIME.parseURIList(encoded) == paths)
    }

    @Test("offer_tests.rs x11_primary_selection_atom_and_text_decoding (text parts)")
    func primaryTextDecodingAndSpacedCharset() {
        #expect(ClipboardMIME.match(["text/plain; charset=utf-8"], Self.utf8) == "text/plain; charset=utf-8")
        #expect(ClipboardMIME.match(["text/plain;charset=\"UTF-8\""], Self.plain) == "text/plain;charset=\"UTF-8\"")
        #expect(ClipboardMIME.decodePrimaryText(Data()) == nil)
        #expect(ClipboardMIME.decodePrimaryText(Data("hello".utf8)) == "hello")
        #expect(ClipboardMIME.decodePrimaryText(Data([0xFF, UInt8(ascii: "a")])) != nil)
    }

    @Test("offer_tests.rs read_primary_selection_reads_primary_separately_from_clipboard")
    func readPrimarySelectionReadsPrimarySeparatelyFromClipboard() {
        struct S {
            var primaryReads: [String?] = []
            var primaryRaw: [Data?] = []
            var clipText: String?
        }
        let board = Clipboard.memory()
        board.setText("C")
        board.setPrimaryOffer(ClipboardOffer().text("P").mime("application/x-term", Data("term-bytes".utf8)))

        let rt = Runtime(state: S(), viewport: Vec2(200, 100), pixelScale: 1.0) { _, _ in col().size(200, 100) }
        rt.useClipboard(board)
        _ = rt.frame(at: 0)

        rt.update { _, tx in
            tx.readPrimarySelection { (s: inout S, text, _) in s.primaryReads.append(text) }
            tx.readPrimarySelectionFormat(Self.utf8) { (s: inout S, data, _) in s.primaryRaw.append(data) }
            tx.readPrimarySelectionFormat("application/x-term") { (s: inout S, data, _) in s.primaryRaw.append(data) }
            tx.readPrimarySelectionFormat("bad mime") { (s: inout S, data, _) in s.primaryRaw.append(data) }
            tx.readClipboard { (s: inout S, content, _) in s.clipText = content.text }
        }
        _ = rt.frame(at: 1.0 / 60.0)

        #expect(rt.state.primaryReads == ["P"])
        #expect(rt.state.primaryRaw == [Data("P".utf8), Data("term-bytes".utf8), nil])
        #expect(rt.state.clipText == "C")

        // An empty PRIMARY delivers nil once.
        board.setPrimaryText("")
        rt.update { _, tx in
            tx.readPrimarySelection { (s: inout S, text, _) in s.primaryReads.append(text) }
        }
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(rt.state.primaryReads == ["P", nil])
        #expect(board.primaryText() == nil)
    }

    @Test("offer_tests.rs read_primary_selection_uses_in_process_owned_primary_until_lost")
    func readPrimarySelectionUsesInProcessOwnedPrimaryUntilLost() {
        struct S {
            var owned = "in-process-P"
            var reads: [String?] = []
            var rawUTF8: Data??
            var rawCustom: Data??
        }
        let board = Clipboard.memory()
        board.setPrimaryText("external-P")
        board.setText("external-C")

        let rt = Runtime(state: S(), viewport: Vec2(200, 100), pixelScale: 1.0) { _, _ in col().size(200, 100) }
        rt.useClipboard(board)
        _ = rt.frame(at: 0)

        rt.update { _, tx in
            tx.offerPrimarySelection { (s: S) in s.owned }
            tx.readPrimarySelection { (s: inout S, text, _) in s.reads.append(text) }
            tx.readPrimarySelectionFormat(Self.utf8) { (s: inout S, data, _) in s.rawUTF8 = .some(data) }
            tx.readPrimarySelectionFormat("image/png") { (s: inout S, data, _) in s.rawCustom = .some(data) }
        }
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(rt.state.reads == ["in-process-P"])
        #expect(rt.state.rawUTF8 == .some(Data("in-process-P".utf8)))
        #expect(rt.state.rawCustom == .some(nil))

        // Once another client takes PRIMARY, reads fall back to the backend's selection.
        rt.primarySelectionLost()
        rt.update { _, tx in
            tx.readPrimarySelection { (s: inout S, text, _) in s.reads.append(text) }
        }
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(rt.state.reads == ["in-process-P", "external-P"])
    }

    @Test("offer_tests.rs non_linux_primary_reads_are_clean_noops")
    func nonLinuxPrimaryReadsAreCleanNoops() {
        struct S {
            var gotText: String??
            var gotFormat: Data??
        }
        #if !os(Linux)
        #expect(Clipboard.shared.primaryText() == nil)
        #expect(Clipboard.shared.readPrimaryFormat(Self.utf8) == nil)
        #endif
        // A runtime without a clipboard still answers once, with nothing.
        let rt = Runtime(state: S(), viewport: Vec2(100, 100), pixelScale: 1.0) { _, _ in col().size(100, 100) }
        _ = rt.frame(at: 0)
        rt.update { _, tx in
            tx.readPrimarySelection { (s: inout S, text, _) in s.gotText = .some(text) }
            tx.readPrimarySelectionFormat(Self.utf8) { (s: inout S, data, _) in s.gotFormat = .some(data) }
        }
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(rt.state.gotText == .some(nil))
        #expect(rt.state.gotFormat == .some(nil))
    }

    @Test("an unbound runtime lists and reads its own last copy's formats")
    func unboundRuntimeAnswersFromItsOwnCopy() {
        struct S { var formats: [String] = []; var data: Data? }
        let rt = Runtime(state: S(), viewport: Vec2(100, 100), pixelScale: 1.0) { _, _ in col().size(100, 100) }
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.copyFormats(ClipboardOffer().mime("application/x-app", Data("A".utf8)).text("t")) }
        _ = rt.frame(at: 0)
        rt.update { _, tx in
            tx.clipboardFormats { (s: inout S, f, _) in s.formats = f }
            tx.readClipboardFormat("application/x-app") { (s: inout S, d, _) in s.data = d }
        }
        _ = rt.frame(at: 0)
        #expect(rt.state.formats == ["application/x-app", Self.utf8, Self.plain])
        #expect(rt.state.data == Data("A".utf8))
    }

    @Test("readClipboard hears custom MIME forms and the offered types")
    func readClipboardCarriesCustomForms() {
        struct S { var content: ClipboardContent? }
        let board = Clipboard.memory()
        board.setOffer(ClipboardOffer().mime("application/x-app", Data("A".utf8)).text("t"))
        let rt = Runtime(state: S(), viewport: Vec2(100, 100), pixelScale: 1.0) { _, _ in col().size(100, 100) }
        rt.useClipboard(board)
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.readClipboard { (s: inout S, c, _) in s.content = c } }
        _ = rt.frame(at: 0)
        #expect(rt.state.content?.text == "t")
        #expect(rt.state.content?.customType("application/x-app") == Data("A".utf8))
        #expect(rt.state.content?.offeredTypes == ["application/x-app", Self.utf8, Self.plain])
        // Custom-only content still answers a read.
        board.setOffer(ClipboardOffer().mime("application/x-only", Data("O".utf8)))
        rt.update { _, tx in tx.readClipboard { (s: inout S, c, _) in s.content = c } }
        _ = rt.frame(at: 0)
        #expect(rt.state.content?.customType("application/x-only") == Data("O".utf8))
        #expect(rt.state.content?.isRich == true)
    }

    @Test("primary_selection_tests.rs: a claimed primary selection is handed over without drawing")
    func primaryDueServesWithoutDrawing() {
        struct S { var owned = "app-selection" }
        let rt = Runtime(state: S(), viewport: Vec2(40, 20), pixelScale: 1.0) { _, _ in col().size(40, 20) }
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.offerPrimarySelection { (s: S) in s.owned } }
        let commits = rt.viewCommitCount
        #expect(rt.clipboardRouting.primary.claim)
        #expect(rt.primaryDue() == "app-selection", "the app's selection is built in the turn it is due")
        #expect(!rt.clipboardRouting.primary.claim, "and handed to the backend")
        #expect(rt.viewCommitCount == commits, "serving the primary selection draws no frame")
        #expect(rt.primaryDue() == nil, "nothing new to hand over")
        // Handed over, the runtime no longer answers PRIMARY reads in-process.
        #expect(!rt.ownsInProcessPrimary)
    }

    #if os(macOS)
    @Test("macos.rs write_offer / available_formats / read_format on a named pasteboard")
    func macOSPasteboardOffers() throws {
        let board = Clipboard(namedPasteboard: "rune.sync3355.clipboard.\(UUID().uuidString)")
        let lost = Hits()
        let file = URL(fileURLWithPath: "/tmp/rune sync/a.txt")
        let offer = ClipboardOffer()
            .mime("application/x-rune-test", Data("payload".utf8))
            .html("<b>hi</b>")
            .files([file])
            .text("hi")
            .onLost { lost.hit() }
        if case .success = board.writeFormats(offer) {} else { Issue.record("the named pasteboard refused the offer") }
        let formats = board.availableFormats()
        for mime in ["application/x-rune-test", "text/html", "text/uri-list", Self.utf8] {
            #expect(formats.contains(mime), "missing \(mime) in \(formats)")
        }
        #expect(board.readFormat("application/x-rune-test") == Data("payload".utf8))
        #expect(board.readFormat(Self.plain) == Data("hi".utf8))
        #expect(board.readFormat("text/html").map { String(decoding: $0, as: UTF8.self) }?.contains("hi") == true)
        let rich = board.readRich()
        #expect(rich.content.text == "hi")
        #expect(rich.customPayloads["application/x-rune-test"] == Data("payload".utf8))
        #expect(rich.content.offeredTypes.contains("application/x-rune-test"))
        #expect(rich.files.map(\.path) == [file.path])
        #expect(board.holdsOffer(offer))
        #expect(lost.count == 0)
        // Rewriting the same offer keeps it held; another write loses it once.
        board.writeRich(RichClipboardPayload(offer: offer))
        #expect(lost.count == 0)
        board.writeText("other")
        #expect(lost.count == 1)
        #expect(!board.holdsOffer(offer))
        board.clear()
        #expect(lost.count == 1)
    }
    #endif
}
