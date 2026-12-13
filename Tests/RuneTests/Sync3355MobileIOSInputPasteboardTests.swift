import Foundation
import Testing
import RuneMotion
@testable import Rune

private func samplePNG() throws -> Data {
    try #require(ClipboardImage.fromRGBA(width: 2, height: 1, rgba: Data([255, 0, 0, 255, 0, 255, 0, 255]))).pngData
}

/// Ports of `crates/rune/src/clipboard/ios_tests.rs` (upstream 7cc1a5736).
@Suite("Sync3355 iOS UIPasteboard backend (clipboard/ios_tests.rs)")
struct Sync3355MobileIOSInputPasteboardTests {
    @Test("ios_change_count_maps_non_negative_revisions_and_rejects_negative")
    func changeCountRevision() {
        #expect(IOSPasteboard.revision(changeCount: 0) == 0)
        #expect(IOSPasteboard.revision(changeCount: 42) == 42)
        #expect(IOSPasteboard.revision(changeCount: Int.max) == UInt64(Int.max))
        #expect(IOSPasteboard.revision(changeCount: -1) == nil)
        #expect(IOSPasteboard.revision(changeCount: Int.min) == nil)
    }

    @Test("ios_declare_utf8_adds_meta_only_when_missing")
    func declareUTF8() {
        #expect(IOSPasteboard.declareUTF8("<b>hi</b>") == "<meta charset=\"utf-8\"><b>hi</b>")
        let already = "<meta charset=\"UTF-8\"><b>hi</b>"
        #expect(IOSPasteboard.declareUTF8(already) == already)
    }

    @Test("ios_prepare_write_handles_text_rich_image_custom_secret_and_files")
    func prepareWrite() throws {
        let plain = try IOSPasteboard.prepareWrite(RichClipboardPayload(text: "hello")).get()
        #expect(!plain.localOnly)
        #expect(plain.expirationSecs == nil)
        #expect(plain == IOSPasteboardWritePlan(entries: [(IOSPasteboard.utiUTF8PlainText, .string("hello"))]))

        let png = try samplePNG()
        let img = try #require(ClipboardImage.fromPNG(png))
        let rich = try IOSPasteboard.prepareWrite(RichClipboardPayload(
            text: "caption", html: "<b>caption</b>", rtf: #"{\rtf1 caption}"#, image: img,
            customPayloads: ["application/x-rune-note": Data("note-1".utf8)])).get()
        #expect(!rich.localOnly)
        #expect(rich == IOSPasteboardWritePlan(entries: [
            (IOSPasteboard.utiUTF8PlainText, .string("caption")),
            (IOSPasteboard.utiHTML, .data(Data("<meta charset=\"utf-8\"><b>caption</b>".utf8))),
            (IOSPasteboard.utiRTF, .data(Data(#"{\rtf1 caption}"#.utf8))),
            (IOSPasteboard.utiPNG, .data(img.pngData)),
            ("application/x-rune-note", .data(Data("note-1".utf8))),
        ]))

        // Image-only omits empty plain text beside the PNG.
        let imageOnly = try IOSPasteboard.prepareWrite(RichClipboardPayload(image: img)).get()
        #expect(imageOnly == IOSPasteboardWritePlan(entries: [(IOSPasteboard.utiPNG, .data(img.pngData))]))

        // Secret writes plain text only with localOnly + expirationDate.
        let secret = try IOSPasteboard.prepareWrite(RichClipboardPayload(text: "otp-999", html: "<b>x</b>", isConcealed: true),
                                                    clearAfter: 45).get()
        #expect(secret.localOnly, "secrets must set UIPasteboard.OptionsKey.localOnly")
        #expect(secret.expirationSecs == 45)
        #expect(secret.entries.count == 1)
        #expect(secret.types == [IOSPasteboard.utiUTF8PlainText])
        #expect(try IOSPasteboard.prepareWrite(RichClipboardPayload(text: "x", isConcealed: true), clearAfter: -.infinity).get().expirationSecs == nil)

        // Files-only refuses to wipe the pasteboard with empty text.
        let doc = URL(fileURLWithPath: "/tmp/doc.pdf")
        guard case .failure = IOSPasteboard.prepareWrite(RichClipboardPayload(text: "", files: [doc])) else {
            Issue.record("files-only write must fail"); return
        }
        // Files alongside text fall back to the text.
        let filesWithText = try IOSPasteboard.prepareWrite(RichClipboardPayload(text: "doc.pdf", files: [doc])).get()
        #expect(filesWithText == IOSPasteboardWritePlan(entries: [(IOSPasteboard.utiUTF8PlainText, .string("doc.pdf"))]))
    }

    @Test("ios_prepare_offer_maps_standard_mimes_and_custom_types")
    func prepareOffer() throws {
        let png = try samplePNG()
        let offer: [(mime: String, bytes: Data)] = [
            ("text/plain;charset=utf-8", Data("hello".utf8)),
            ("text/html", Data("<i>hello</i>".utf8)),
            ("text/rtf", Data(#"{\rtf1 hello}"#.utf8)),
            ("image/png", png),
            ("application/x-custom", Data("abc".utf8)),
        ]
        let plan = try IOSPasteboard.prepareOffer(offer, secret: false).get()
        #expect(!plan.localOnly)
        #expect(plan == IOSPasteboardWritePlan(entries: [
            (IOSPasteboard.utiUTF8PlainText, .string("hello")),
            (IOSPasteboard.utiHTML, .data(Data("<meta charset=\"utf-8\"><i>hello</i>".utf8))),
            (IOSPasteboard.utiRTF, .data(Data(#"{\rtf1 hello}"#.utf8))),
            (IOSPasteboard.utiPNG, .data(png)),
            ("application/x-custom", .data(Data("abc".utf8))),
        ]))
        let secret = try IOSPasteboard.prepareOffer(offer, secret: true).get()
        #expect(secret.localOnly)
        #expect(secret == IOSPasteboardWritePlan(entries: [(IOSPasteboard.utiUTF8PlainText, .string("hello"))], localOnly: true))
        guard case .failure = IOSPasteboard.prepareOffer([], secret: false) else {
            Issue.record("empty offer must fail"); return
        }
    }

    @Test("ios_map_pasteboard_types_normalizes_utis_and_deduplicates")
    func mapPasteboardTypes() {
        let types = IOSPasteboard.mapPasteboardTypes([
            "public.utf8-plain-text", "public.plain-text", "public.html", "public.rtf", "public.png",
            "public.jpeg", "public.file-url", "application/x-rune", "",
        ])
        #expect(types == ["text/plain;charset=utf-8", "text/html", "text/rtf", "image/png", "text/uri-list", "application/x-rune"])
    }

    @Test("ios_assemble_content_validates_png_caps_rich_forms_and_tracks_offered_types")
    func assembleContent() throws {
        #expect(IOSPasteboard.assembleContent(text: nil, html: nil, rtf: nil, png: nil) == nil)
        #expect(IOSPasteboard.assembleContent(text: nil, html: "", rtf: "", png: Data("bad".utf8)) == nil)

        let png = try samplePNG()
        let imgOnly = try #require(IOSPasteboard.assembleContent(text: nil, html: nil, rtf: nil, png: png, offeredTypes: ["image/png"]))
        #expect(imgOnly.content.text == "")
        #expect(!imgOnly.hasPlain)
        #expect(imgOnly.content.image != nil)
        #expect(imgOnly.offeredTypes == ["image/png"])

        let oversized = String(repeating: "a", count: IOSPasteboard.maxRichBytes + 1)
        let capped = try #require(IOSPasteboard.assembleContent(text: "safe", html: oversized, rtf: oversized, png: nil))
        #expect(capped.content.text == "safe")
        #expect(capped.content.html == nil)
        #expect(capped.content.rtf == nil)

        let active = "<" + "scr" + "ipt>alert(1)</" + "scr" + "ipt>"
        let rich = try #require(IOSPasteboard.assembleContent(text: "hi", html: "<b>hi</b>" + active, rtf: #"{\rtf1 hi}"#, png: nil,
                                                              offeredTypes: ["text/plain;charset=utf-8", "text/html"])).untrusted()
        #expect(rich.content.text == "hi")
        #expect(rich.content.html == "<b>hi</b>")
        #expect(rich.content.rtf == #"{\rtf1 hi}"#)
    }

    @Test("read_format MIME fallbacks map to standard pasteboard types")
    func readFormatFallbacks() {
        #expect(IOSPasteboard.pasteboardType(forMIME: "text/plain") == IOSPasteboard.utiUTF8PlainText)
        #expect(IOSPasteboard.pasteboardType(forMIME: "TEXT/PLAIN;charset=UTF-8") == IOSPasteboard.utiUTF8PlainText)
        #expect(IOSPasteboard.pasteboardType(forMIME: "text/html") == IOSPasteboard.utiHTML)
        #expect(IOSPasteboard.pasteboardType(forMIME: "application/rtf") == IOSPasteboard.utiRTF)
        #expect(IOSPasteboard.pasteboardType(forMIME: "image/png") == IOSPasteboard.utiPNG)
        #expect(IOSPasteboard.pasteboardType(forMIME: "application/x-rune") == nil)
    }
}

/// Ports of `crates/rune/src/platform/ios/edit_actions_tests.rs` (upstream 7cc1a5736).
@Suite("Sync3355 iOS RuneView edit actions (platform/ios/edit_actions_tests.rs)")
@MainActor
struct Sync3355MobileIOSInputEditActionsTests {
    static let style = TextStyle(size: 14, weight: 400)

    @Test("selector_names_map_clipboard_select_all_and_history_actions")
    func selectorNames() {
        #expect(IOSEditAction.fromSelector("copy:") == .copy)
        #expect(IOSEditAction.fromSelector("cut:") == .cut)
        #expect(IOSEditAction.fromSelector("paste:") == .paste)
        #expect(IOSEditAction.fromSelector("selectAll:") == .selectAll)
        #expect(IOSEditAction.fromSelector("undo:") == .undo)
        #expect(IOSEditAction.fromSelector("redo:") == .redo)
        #expect(IOSEditAction.fromSelector("undo") == nil)
        #expect(IOSEditAction.fromSelector("redo::") == nil)
        #expect(IOSEditAction.fromSelector("delete:") == nil)
        #expect(IOSEditAction.fromSelector("") == nil)
        for action in IOSEditAction.allCases {
            #expect(IOSEditAction.fromSelector(action.selectorName) == action)
        }
    }

    @Test("availability table: secure, read-only, disabled, page selection")
    func availabilityTable() {
        let none = IOSEditContext(hasPasteHandler: true)
        #expect(!IOSEditActions.canPerform(.copy, in: none))
        #expect(!IOSEditActions.canPerform(.cut, in: none))
        #expect(IOSEditActions.canPerform(.paste, in: none))
        #expect(!IOSEditActions.canPerform(.selectAll, in: none))

        let secure = IOSEditContext(focusedInput: true, secure: true, hasSelection: true, nonEmpty: true, hasPasteTarget: true)
        #expect(!IOSEditActions.canPerform(.copy, in: secure))
        #expect(!IOSEditActions.canPerform(.cut, in: secure))
        #expect(IOSEditActions.canPerform(.paste, in: secure))
        #expect(IOSEditActions.canPerform(.selectAll, in: secure))

        let readOnly = IOSEditContext(focusedInput: true, hasSelection: true, nonEmpty: true, readOnly: true)
        #expect(IOSEditActions.canPerform(.copy, in: readOnly))
        #expect(!IOSEditActions.canPerform(.cut, in: readOnly))
        #expect(!IOSEditActions.canPerform(.paste, in: readOnly))
        #expect(IOSEditActions.canPerform(.selectAll, in: readOnly))

        let disabled = IOSEditContext(focusedInput: true, disabled: true, hasSelection: true, nonEmpty: true)
        #expect(!IOSEditActions.canPerform(.copy, in: disabled))
        #expect(!IOSEditActions.canPerform(.selectAll, in: disabled))

        let page = IOSEditContext(hasPageSelection: true, canSelectAllText: true)
        #expect(IOSEditActions.canPerform(.copy, in: page))
        #expect(!IOSEditActions.canPerform(.cut, in: page))
        #expect(IOSEditActions.canPerform(.selectAll, in: page))
    }

    @Test("edit_actions_copy_cut_paste_select_all_round_trip_through_clipboard_client")
    func copyCutPasteSelectAllRoundTrip() {
        struct S {
            var note = TextEdit("Hello iOS")
            var pasted: [String] = []
        }
        let m = Clipboard(kind: .memory)
        let rt = Runtime(state: S(), viewport: Vec2(390, 200), pixelScale: 3.0) { _, _ in
            col().size(390, 200)
                .onPaste { s, text, _ in s.pasted.append(text) }
                .child(textInput(key: "note", \S.note).font(Self.style).size(300, 44))
        }
        rt.useClipboard(m)
        _ = rt.frame(at: 0)

        // Unfocused: only root onPaste can run.
        #expect(!IOSEditActions.canPerform(.copy, in: rt))
        #expect(!IOSEditActions.canPerform(.cut, in: rt))
        #expect(IOSEditActions.canPerform(.paste, in: rt))
        #expect(!IOSEditActions.canPerform(.selectAll, in: rt))

        // Focused with collapsed caret: Paste & SelectAll allowed; Copy/Cut disabled.
        rt.update { _, tx in tx.focus("note") }
        _ = rt.frame(at: 0)
        rt.update { s, _ in s.note.setSelection(anchor: 9, focus: 9) }
        _ = rt.frame(at: 0)
        #expect(!IOSEditActions.canPerform(.copy, in: rt))
        #expect(!IOSEditActions.canPerform(.cut, in: rt))
        #expect(IOSEditActions.canPerform(.paste, in: rt))
        #expect(IOSEditActions.canPerform(.selectAll, in: rt))

        // SelectAll selects the full text and updates availability before the next frame.
        #expect(IOSEditActions.perform(.selectAll, in: rt, at: 0.1))
        #expect(rt.state.note.selectedText == "Hello iOS")
        #expect(IOSEditActions.canPerform(.copy, in: rt))
        #expect(IOSEditActions.canPerform(.cut, in: rt))
        _ = rt.frame(at: 0.1)

        #expect(IOSEditActions.perform(.copy, in: rt, at: 0.2))
        _ = rt.frame(at: 0.2)
        #expect(m.readRich().content.text == "Hello iOS")
        #expect(rt.state.note.text == "Hello iOS")

        #expect(IOSEditActions.perform(.cut, in: rt, at: 0.3))
        _ = rt.frame(at: 0.3)
        #expect(rt.state.note.text == "")
        #expect(m.readRich().content.text == "Hello iOS")

        #expect(IOSEditActions.perform(.paste, in: rt, at: 0.4))
        _ = rt.frame(at: 0.4)
        #expect(rt.state.note.text == "Hello iOS")
        #expect(rt.state.pasted.isEmpty, "focused field received the paste")
    }

    @Test("edit_actions_respect_secure_fields")
    func secureFieldsRefuseCopyAndCut() {
        struct S {
            var secret: TextEdit = {
                var e = TextEdit("hunter2")
                e.isSecure = true
                return e
            }()
        }
        let m = Clipboard(kind: .memory)
        let rt = Runtime(state: S(), viewport: Vec2(390, 240), pixelScale: 3.0) { _, _ in
            col().size(390, 240).child(textInput(key: "secret", \S.secret).font(Self.style).size(300, 44))
        }
        rt.useClipboard(m)
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.focus("secret") }
        _ = rt.frame(at: 0)
        rt.update { s, _ in s.secret.setSelection(anchor: 0, focus: 7) }
        _ = rt.frame(at: 0)
        #expect(!IOSEditActions.canPerform(.copy, in: rt))
        #expect(!IOSEditActions.canPerform(.cut, in: rt))
        #expect(IOSEditActions.canPerform(.paste, in: rt))
        #expect(!IOSEditActions.perform(.copy, in: rt, at: 0.1))
        #expect(!IOSEditActions.perform(.cut, in: rt, at: 0.1))
        #expect(rt.state.secret.text == "hunter2")
    }
}

/// Ports of `crates/rune/src/platform/ios/haptics_tests.rs` (upstream 7587a9ef8).
@Suite("Sync3355 iOS UIKit haptics (platform/ios/haptics_tests.rs)")
struct Sync3355MobileIOSInputHapticsTests {
    @Test("maps_every_haptic_variant_to_matching_uikit_generator_and_raw_enum")
    func mapsEveryVariant() {
        #expect(IOSHaptics.map(.selection) == .selection)
        #expect(IOSHaptics.map(.levelChange) == .selection)
        #expect(IOSHaptics.map(.impact(.light)) == .impact(IOSHaptics.impactLight))
        #expect(IOSHaptics.map(.impact(.medium)) == .impact(IOSHaptics.impactMedium))
        #expect(IOSHaptics.map(.impact(.heavy)) == .impact(IOSHaptics.impactHeavy))
        #expect(IOSHaptics.map(.alignment) == .impact(IOSHaptics.impactLight))
        #expect(IOSHaptics.map(.success) == .notification(IOSHaptics.notificationSuccess))
        #expect(IOSHaptics.map(.warning) == .notification(IOSHaptics.notificationWarning))
        #expect(IOSHaptics.map(.error) == .notification(IOSHaptics.notificationError))
        // Pin UIKit's NSInteger enum ABI values.
        let impactStyles: [Int] = [IOSHaptics.impactLight, IOSHaptics.impactMedium, IOSHaptics.impactHeavy,
                                   IOSHaptics.impactSoft, IOSHaptics.impactRigid]
        let notificationTypes: [Int] = [IOSHaptics.notificationSuccess, IOSHaptics.notificationWarning,
                                        IOSHaptics.notificationError]
        #expect(impactStyles == [0, 1, 2, 3, 4])
        #expect(notificationTypes == [0, 1, 2])
    }

    @Test("impact_slot_maps_every_valid_style_uniquely_and_rejects_out_of_range")
    func impactSlots() throws {
        var seen = Array(repeating: false, count: IOSHaptics.impactStyleCount)
        for style in [IOSHaptics.impactLight, IOSHaptics.impactMedium, IOSHaptics.impactHeavy, IOSHaptics.impactSoft, IOSHaptics.impactRigid] {
            let slot = try #require(IOSHaptics.impactSlot(style))
            #expect(slot < IOSHaptics.impactStyleCount)
            #expect(!seen[slot], "impact style \(style) collided on cache slot \(slot)")
            seen[slot] = true
        }
        #expect(seen.allSatisfy { $0 })
        #expect(IOSHaptics.impactSlot(-1) == nil)
        #expect(IOSHaptics.impactSlot(5) == nil)
        #expect(IOSHaptics.impactSlot(Int.max) == nil)
    }

    @Test("flush_preserves_fifo_order_when_playing_and_discards_when_not_drawn")
    func flushOrderAndGating() {
        let queued: [Haptic] = [.selection, .impact(.light), .impact(.heavy), .success, .error]
        var played: [IOSHapticKind] = []
        IOSHaptics.flush(queued, play: true) { played.append($0) }
        #expect(played == [.selection, .impact(IOSHaptics.impactLight), .impact(IOSHaptics.impactHeavy),
                           .notification(IOSHaptics.notificationSuccess), .notification(IOSHaptics.notificationError)])
        var suppressed: [IOSHapticKind] = []
        IOSHaptics.flush(queued, play: false) { suppressed.append($0) }
        #expect(suppressed.isEmpty, "missed/detached frames must discard haptics without invoking UIKit")
    }

    @Test("haptic queue drains once and flushes in order")
    func queueDrainsOnce() {
        var queue = HapticQueue()
        queue.push(.selection, at: 0)
        queue.push(.impact(.medium), at: 0)
        queue.push(.warning, at: 0)
        var played: [IOSHapticKind] = []
        IOSHaptics.flush(&queue, play: true) { played.append($0) }
        #expect(played == [.selection, .impact(IOSHaptics.impactMedium), .notification(IOSHaptics.notificationWarning)])
        #expect(queue.isEmpty, "taking haptics drains the queue")

        // A missed frame still drains so stale haptics never fire on resume.
        queue.push(.impact(.heavy), at: 1)
        played.removeAll()
        IOSHaptics.flush(&queue, play: false) { played.append($0) }
        #expect(played.isEmpty)
        #expect(queue.isEmpty)
    }
}
