import Foundation

// MARK: - Paste Routing, Clipboard Reads & Paste Forms
// Ports `clipboard.rs` (`Forms`, `Purpose`, `flush_memory`), `clipboard/tx.rs` (`read_clipboard`),
// `runtime/input/keys.rs` (`accepts_paste`, `paste_target`, `paste_forms`, `paste_result`) and
// `runtime/input/action.rs` (`Action::Paste`, `Action::ClipboardRead`).

extension Clipboard {
    /// The forms a paste target takes, so a read fetches no more than it needs (`clipboard::Forms`).
    public enum Forms: Sendable, Equatable {
        /// A plain field or a plain `onPaste`.
        case text
        /// A rich `TextEdit` with no hook: text, HTML and RTF.
        case rich
        /// A hook (`onInputPaste`, `onPasteContent`): every form, images too.
        case all
    }
}

extension ClipboardImage {
    /// Wraps PNG bytes, reading the size from the `IHDR` header (`ClipboardImage::from_png`).
    /// Returns `nil` for anything that is not a PNG of a valid size.
    public static func fromPNG(_ png: Data) -> ClipboardImage? {
        guard (24...maxImageBytes).contains(png.count) else { return nil }
        let bytes = Array(png.prefix(24))
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard Array(bytes[0..<8]) == signature,
              Array(bytes[12..<16]) == Array("IHDR".utf8) else {
            return nil
        }
        func be(_ at: Int) -> UInt32 {
            (UInt32(bytes[at]) << 24) | (UInt32(bytes[at + 1]) << 16) | (UInt32(bytes[at + 2]) << 8) | UInt32(bytes[at + 3])
        }
        let w = be(16)
        let h = be(20)
        guard validSize(width: w, height: h) else { return nil }
        return ClipboardImage(width: w, height: h, pngData: png)
    }

    /// `content::valid_image_size`.
    static func validSize(width: UInt32, height: UInt32) -> Bool {
        width > 0 && height > 0 && UInt64(width) * UInt64(height) <= maxImagePixels
    }

    /// Width and height in pixels, from the PNG header (`ClipboardImage::size`).
    public var size: (width: UInt32, height: UInt32) { (width, height) }
}

extension ClipboardContent {
    /// HTML, RTF, an image or files beside the text (`ClipboardContent::is_rich`).
    public var isRich: Bool { html != nil || rtf != nil || image != nil || !files.isEmpty || url != nil || !webFiles.isEmpty || !customTypes.isEmpty }
    /// No text and no other form (`ClipboardContent::is_empty`).
    public var isEmpty: Bool { text.isEmpty && !isRich }
    /// Plain consumers (a field without `onInputPaste`, a text `onPaste`) take it (`has_plain`).
    public var hasPlain: Bool { !offeredOnly && (!text.isEmpty || !isRich) }
    /// Content from another app, its HTML sanitised (`ClipboardContent::untrusted`).
    public func untrusted() -> ClipboardContent {
        var c = self
        if let html = c.html { c.html = ClipboardHTMLSanitizer.sanitize(html) }
        return c
    }
}

extension RichClipboardPayload {
    fileprivate var anyImage: ClipboardImage? { content.image ?? image }
    fileprivate var anyFiles: [URL] { files.isEmpty ? content.files : files }
    fileprivate var pasteIsRich: Bool {
        content.isRich || anyImage != nil || !anyFiles.isEmpty || !customPayloads.isEmpty
    }
    var pasteIsEmpty: Bool { content.text.isEmpty && !pasteIsRich }

    /// What a read for `forms` fetches (`Purpose::answer`): `.text` only when the clipboard has
    /// plain text (`Backend::text`); `.rich` the text forms (`text_forms`, `nil` when an image or
    /// files were all it had); `.all` every form.
    func answer(_ forms: Clipboard.Forms) -> ClipboardContent? {
        switch forms {
        case .text:
            guard !content.offeredOnly, !content.text.isEmpty || !pasteIsRich else { return nil }
            return ClipboardContent(content.text)
        case .rich:
            guard let textForms = content.textForms() else { return nil }
            return !pasteIsEmpty && textForms.isEmpty ? nil : textForms
        case .all:
            var all = content; all.image = anyImage; all.files = anyFiles; return all
        }
    }
}

/// A `Tx.readClipboard` callback. Copies of a `Tx` share it; the runtime takes it once (`ClipboardRead`).
internal final class TxClipboardRead {
    typealias Fn = (_ state: inout Any, _ content: ClipboardContent, _ tx: inout Tx) -> Void
    private var fn: Fn?
    init(_ fn: @escaping Fn) { self.fn = fn }
    func take() -> Fn? {
        defer { fn = nil }
        return fn
    }
}

/// Queued clipboard replies, run in event order by the next frame (`Action::Paste`, `Action::ClipboardRead`).
internal enum ClipboardReply {
    /// A paste and, for a reply to a request, the target it was asked for (`Some(target)`).
    case paste(ClipboardContent, target: String??, primary: Bool = false)
    case commitContent(ClipboardContent, target: String?)
    case read(UInt64, ClipboardContent)
}

/// The runtime's paste and read bookkeeping (`Runtime::paste_request`, `read_requests`, `clipboard_reads`).
internal struct ClipboardRoutingState {
    /// Browser clipboard reads complete asynchronously, after a user activation or a paste event.
    var hostAnswersRequests = false
    var hostAnswersPastes = false
    var pastes = PasteQueue()
    var pasteReplies: ClipboardPasteReplies?
    var drainingPastes = false
    var lastPasteAccepted = false
    var readRequests: [UInt64] = []
    var clipboardReads: [(id: UInt64, read: TxClipboardRead.Fn)] = []
    var nextClipboardRead: UInt64 = 0
    /// Each reply with the arrival time of the input being dispatched when it was queued, `nil`
    /// for what no input caused (`Queued::at`); the frame runs it under that stamp.
    var replies: [(reply: ClipboardReply, at: Double?)] = []
    var copies = ClipboardCopyState()
    var primary = PrimarySelection()
}

extension Tx {
    /// Reads the clipboard and hands what it holds to `body`, as an update, once it arrives: an
    /// empty `ClipboardContent` when it holds nothing readable. HTML is sanitised. Nothing is
    /// pasted anywhere (`Tx::read_clipboard`).
    public mutating func readClipboard<S>(_ body: @escaping (_ state: inout S, _ content: ClipboardContent, _ tx: inout Tx) -> Void) {
        clipboardReads.append(TxClipboardRead { stateBox, content, tx in
            guard var typed = stateBox as? S else { return }
            body(&typed, content, &tx)
            stateBox = typed
        })
    }
}

extension Runtime {
    // MARK: Targets

    private var appPasteRootIndex: Int? {
        modalScopePasteRootPath.flatMap { nodeByPath[$0] } ?? (flatNodes.isEmpty ? nil : 0)
    }

    /// Whether the active modal or root has `onPaste`/`onPasteContent` (`app_paste_handler`).
    internal var hasAppPasteHandler: Bool {
        guard let idx = appPasteRootIndex else { return false }
        let h = flatNodes[idx].el.handlers
        return h.onPasteContent != nil || h.onPaste != nil
    }

    /// Whether a paste has anywhere to go: a focused editor or a window paste handler (`accepts_paste`).
    public var acceptsPaste: Bool {
        pasteTarget != nil || hasAppPasteHandler
    }

    internal func acceptsCommitContent() -> Bool {
        guard !focusedIsSecure() else { return false }
        if let path = focusedPath, let element = focusedInputElement(at: path), element.hasEditAccess {
            guard let field = mobileEditableField(), !field.secure, field.mode != .none else { return false }
            return element.handlers.onInputPaste != nil
        }
        guard let i = mobileAppEditor(), !isInSecureTextQuerySubtree(i),
              flatNodes[i].el.imePurposeValue != .password,
              let root = appPasteRootIndex else { return false }
        return flatNodes[root].el.handlers.onPasteContent != nil
    }

    internal func clearPasteAccepted() { clipboardRouting.lastPasteAccepted = false }
    internal func takePasteAccepted() -> Bool {
        defer { clearPasteAccepted() }
        return clipboardRouting.lastPasteAccepted
    }

    internal func commitContentPaste(target: String?, _ content: ClipboardContent) {
        clipboardRouting.replies.append((.commitContent(content.untrusted(), target: target), InputTime.arrival()))
    }

    /// The focused editable field's path, the target a paste is asked for (`paste_target`).
    public var pasteTarget: String? {
        isEditableTextFieldFocused() ? focusedPath : nil
    }

    /// What the paste target hears (`paste_forms`): every form for a field with `onInputPaste`
    /// or a root `onPasteContent`; text, HTML and RTF for a rich `TextEdit`; only the text for
    /// anything else (a plain field, a plain `onPaste`).
    public func pasteForms(_ target: String?) -> Clipboard.Forms {
        if let path = target {
            guard let el = focusedInputElement(at: path) else { return .text }
            if el.handlers.onInputPaste != nil { return .all }
            if let lens = el.handlers.activeEditLens(in: state) {
                let edit = lens.get(state)
                if edit.isRichEnabled && !edit.isSecure && !el.isSecure,
                   path != focusedPath || !focusedIsSecure() { return .rich }
            }
            return .text
        }
        if let idx = appPasteRootIndex, flatNodes[idx].el.handlers.onPasteContent != nil { return .all }
        return .text
    }

    // MARK: Entry points

    /// Pastes `text` as the next frame's first input, wherever paste goes now (`Runtime::paste`).
    public func paste(_ text: String) {
        clipboardRouting.replies.append((.paste(ClipboardContent(text), target: nil), InputTime.arrival()))
    }

    /// `paste(_:)` with several forms, as from another app: its HTML is sanitised (`paste_content`).
    public func pasteContent(_ content: ClipboardContent) {
        clipboardRouting.replies.append((.paste(content.untrusted(), target: nil), InputTime.arrival()))
    }

    /// A clipboard reply for a paste asked for `target`. The next frame drops it if the paste
    /// target changed meanwhile (`paste_result`).
    public func pasteResult(target: String?, _ content: ClipboardContent) {
        clipboardRouting.replies.append((.paste(content, target: .some(target)), InputTime.arrival()))
    }

    /// A clipboard reply for `Tx.readClipboard` read `id` (`read_result`).
    internal func readResult(id: UInt64, _ content: ClipboardContent) {
        clipboardRouting.replies.append((.read(id, content), InputTime.arrival()))
    }

    /// Reads waiting for the clipboard (`Runtime::read_requests`).
    internal var readRequests: [UInt64] { clipboardRouting.readRequests }
    /// Read callbacks waiting for their reply (`Runtime::clipboard_reads`).
    internal var pendingClipboardReadIds: [UInt64] { clipboardRouting.clipboardReads.map(\.id) }

    // MARK: Latching and answering

    /// Latches a `Tx`'s paste and read requests and answers them from the clipboard at once
    /// (`latch_requests` + `flush_memory`).
    internal func latchClipboardRequests(_ tx: Tx) {
        if let copy = tx.runtimeActions[txSecretCopyKey] as? TxSecretCopy {
            applySecretCopy(copy)
        }
        var localPastes: [PasteRequest] = []
        if tx.pasteRequested {
            let target = pasteTarget
            for _ in 0..<min(Int(tx.pasteRequestCount), PasteQueue.maxPendingPastes) {
                if !beginHostedPaste(target), let request = queuePasteRequest(target) {
                    // Only answer this transaction's local reads. An older host
                    // request may still be outstanding when the board changes.
                    _ = clipboardRouting.pastes.takeOutbound(request.id)
                    localPastes.append(request)
                }
            }
        }
        for read in tx.clipboardReads {
            guard let fn = read.take() else { continue }
            clipboardRouting.nextClipboardRead += 1
            let id = clipboardRouting.nextClipboardRead
            clipboardRouting.clipboardReads.append((id, fn))
            clipboardRouting.readRequests.append(id)
        }
        // S3 clipboard extensions (Tx.copyFormatsThen/clipboardFormats/readClipboardFormat/readPrimarySelection*, Platform/ClipboardTx.swift) latch here in call order.
        for key in tx.runtimeActions.keys.sorted() where key.hasPrefix("clipboardEffect#") {
            (tx.runtimeActions[key] as? (AnyObject) -> Void)?(self)
        }
        answerClipboardRequests(localPastes)
    }

    /// What the clipboard holds now, or `nil` when it holds nothing: never written, cleared
    /// (`Board::clear` leaves no content) or an empty system clipboard. Without a bound
    /// `Clipboard`, the runtime's own last copy stands in for it.
    private func currentClipboardPayload(all: Bool) -> RichClipboardPayload? {
        if let board = boundClipboard {
            let payload = board.readRich(sanitizeUntrustedHTML: false, all: all)
            return payload.pasteIsEmpty && payload.content.offeredTypes.isEmpty ? nil : payload
        }
        let local = richClipboard.content == clipboard ? richClipboard : RichClipboardPayload(content: clipboard)
        return local.pasteIsEmpty && local.content.offeredTypes.isEmpty ? nil : local
    }

    /// Answers the latched paste and reads (`flush_memory`): a paste skips an empty clipboard;
    /// a read always hears back.
    private func answerClipboardRequests(_ pastes: [PasteRequest]) {
        if clipboardRouting.hostAnswersRequests { return }
        guard !pastes.isEmpty || !clipboardRouting.readRequests.isEmpty else { return }
        let all = !clipboardRouting.readRequests.isEmpty || pastes.contains { pasteForms($0.target) == .all }
        let payload = currentClipboardPayload(all: all)
        for request in pastes {
            completePaste(request.id, payload?.answer(pasteForms(request.target)))
        }
        let reads = clipboardRouting.readRequests
        clipboardRouting.readRequests.removeAll()
        for id in reads {
            readResult(id: id, markOwnPills((payload?.answer(.all) ?? ClipboardContent()).untrusted()))
        }
    }

    /// Reads the clipboard for the current paste target and pastes now (a paste key or menu).
    /// Whenever something accepts a paste the command is consumed, even when the clipboard is
    /// empty or holds only an image (`physical.rs` edit command `v`).
    @discardableResult
    internal func pasteClipboardNow(at now: Double) -> Bool {
        guard acceptsPaste else { return false }
        let target = pasteTarget
        if beginHostedPaste(target) { return true }
        let forms = pasteForms(target)
        if let content = currentClipboardPayload(all: forms == .all)?.answer(forms) {
            runPasteReply(markOwnPills(content.untrusted()), target: .some(target), at: now)
        }
        return true
    }

    // MARK: Delivery

    /// Runs the queued clipboard replies in order (`Action::Paste`, `Action::ClipboardRead`).
    internal func flushPendingPasteRequests(at now: Double) {
        completeClipboardImages()
        pollSecretCopy()
        drainReadyPastes(at: now)
        guard !clipboardRouting.replies.isEmpty else { return }
        let replies = clipboardRouting.replies
        clipboardRouting.replies.removeAll()
        for (reply, at) in replies {
            if insideFramePollOrInput && panicRecovery.caughtInFrame {
                if case .read(let id, _) = reply {
                    clipboardRouting.clipboardReads.removeAll { $0.id == id }
                }
                continue
            }
            // Each runs under the stamp of the input that queued it (`frame.rs`: `scope(at)`).
            InputTime.withArrival(at) {
                switch reply {
                case .paste(let content, let target, let primary):
                    // `Action::Paste` is routed input: the poll's change splits from it, and what
                    // it changes is INPUT.
                    let inputMark = beginInputDispatch(at: now, routed: true)
                    runPasteReply(content, target: target, primary: primary, at: now)
                    endInputDispatch(inputMark, queuedAction: true)
                case .commitContent(let content, let target):
                    let inputMark = beginInputDispatch(at: now, routed: true)
                    let accepted = runPasteReply(content, target: .some(target), commitContent: true, at: now)
                    clipboardRouting.lastPasteAccepted = accepted
                    endInputDispatch(inputMark, queuedAction: true)
                case .read(let id, let content):
                    // `Action::ClipboardRead` is no input (`ActionQueue::push`): its change is
                    // DIRTY, and lands unprompted under `motionNeedsCause`.
                    asInputObserver { runClipboardRead(id: id, content, at: now) }
                }
            }
        }
    }

    @discardableResult
    internal func deliverPaste(_ content: ClipboardContent, at now: Double) -> Bool {
        runPasteReply(content, target: nil, at: now)
    }

    private func runClipboardRead(id: UInt64, _ content: ClipboardContent, at now: Double) {
        enterWindowTurn()
        defer { leaveWindowTurn() }
        guard let i = clipboardRouting.clipboardReads.firstIndex(where: { $0.id == id }) else { return }
        let fn = clipboardRouting.clipboardReads.remove(at: i).read
        var tx = makeTx(at: now)
        var box: Any = state
        withPanicScope { fn(&box, content, &tx) }
        if absorbPanic(&tx, phase: .handler, at: now) { return }
        if let updated = box as? State { state = updated }
        applyTx(tx, at: now)
    }

    /// A paste into the focused field, else the window's paste handler. A reply asked for one
    /// target is dropped once the target changed (`Action::Paste`).
    @discardableResult
    internal func runPasteReply(_ content: ClipboardContent, target: String??, primary: Bool = false, commitContent: Bool = false, at now: Double) -> Bool {
        let traceTiming = beginInteraction("paste", 3, focusedPath)
        defer { endInteraction(traceTiming) }
        if case .some(let asked) = target, asked != pasteTarget { return false }
        if commitContent {
            // The editor can lose focus or become secret between reading the
            // provider and delivering its bytes. Never fall through to a window
            // callback or overwrite the runtime clipboard on this path.
            guard acceptsCommitContent() else { return false }
        } else if primary {
            guard let path = pasteTarget, !focusedIsSecure(), let el = focusedInputElement(at: path),
                  !el.isSecure, let lens = el.handlers.activeEditLens(in: state), !lens.get(state).isSecure else { return false }
        } else {
            clipboard = content
            richClipboard = RichClipboardPayload(content: content)
        }

        // A reply without a captured target (including Runtime.paste) still
        // resolves the live focused field at delivery, after any state changes.
        if let fPath = pasteTarget, let fEl = focusedInputElement(at: fPath),
           let editLens = fEl.handlers.activeEditLens(in: state) {
            let before = editLens.get(state)
            if commitContent && before.isSecure { return false }
            var consumed = false
            if let hook = fEl.handlers.onInputPaste {
                var tx = makeTx(at: now, sourcePath: fPath)
                consumed = fEl.handlers.withEditOverrides(in: &turnState) { hook(&$0, content, &tx) }
                applyTx(tx, at: now)
                guard fEl.handlers.editIsAvailable?(state) != false else { return !commitContent || consumed }
                if commitContent && !consumed { return false }
            }
            if consumed {
                let after = editLens.get(state)
                if after.text != before.text {
                    deliverInputEdit(el: fEl, previousEdit: before, newEdit: after, editLens: editLens, at: now)
                } else {
                    dirtyCommit(at: now, why: CommitWhy.input)
                }
            } else {
                var edit = editLens.get(state)
                let stateRevealed = edit.isRevealed
                if fEl.isSecure {
                    edit.isSecure = true
                    if fEl.isRevealed { edit.isRevealed = true }
                }
                if let html = content.html, edit.isRichEnabled && !edit.isSecure && !focusedIsSecure() {
                    if content.ownPills {
                        edit.pasteHTMLWithPills(html, plain: content.text)
                    } else {
                        edit.pasteHTML(html, plain: content.text)
                    }
                } else if content.hasPlain {
                    edit.paste(content.text)
                }
                edit.isRevealed = stateRevealed
                if edit != before {
                    deliverInputEdit(el: fEl, previousEdit: before, newEdit: edit, editLens: editLens, at: now)
                }
            }
            logInputEvent("paste field")
            return true
        }

        if commitContent && pasteTarget != nil { return false }
        guard let rIdx = appPasteRootIndex else { return false }
        let rootEl = flatNodes[rIdx].el
        if let onRich = rootEl.handlers.onPasteContent {
            var tx = makeTx(at: now, source: rIdx)
            invokeInputHandler(&tx) { state, tx in onRich(&state, content, &tx) }
            applyTx(tx, at: now)
            logInputEvent("paste window")
            return true
        }
        if content.hasPlain, let onText = rootEl.handlers.onPaste {
            var tx = makeTx(at: now, source: rIdx)
            invokeInputHandler(&tx) { state, tx in onText(&state, content.text, &tx) }
            applyTx(tx, at: now)
            logInputEvent("paste window")
            return true
        }
        return false
    }
}
