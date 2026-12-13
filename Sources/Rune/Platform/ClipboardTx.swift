import Foundation

// MARK: - Tx clipboard requests for multi-MIME offers, typed reads and PRIMARY reads
// (`crates/rune/src/clipboard/tx.rs` `copy_formats`, `copy_formats_then`, `clipboard_formats`,
// `read_clipboard_format`, `read_primary_selection`, `read_primary_selection_format`; the runtime
// side of `runtime/frame/latch.rs` and `runtime/input/primary_selection.rs`; upstream cf4c3dd10,
// c8d492dda, and 4aabd469b for handing PRIMARY over without a drawn frame.)
//
// A request is stored on the `Tx` as a `clipboardEffect#<seq>` runtime action, which
// `Runtime.latchClipboardRequests` runs in call order with the runtime. Its answer comes back
// through the clipboard read queue, so the callback runs as an update on a later frame, exactly
// as `Tx.readClipboard`'s does.

/// Orders clipboard effects across `Tx` merges.
private final class ClipboardEffectSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var next: UInt64 = 0
    func take() -> UInt64 { lock.withLock { next &+= 1; return next } }
}

private let clipboardEffectSequence = ClipboardEffectSequence()

#if os(Linux)
/// Kept by the Wayland source while it is advertised, independently of
/// window visibility and the ordinary CLIPBOARD selection.
internal final class LinuxPrimaryProvider {
    let read: () -> String?
    let lost: () -> Void

    init(read: @escaping () -> String?, lost: @escaping () -> Void) {
        self.read = read
        self.lost = lost
    }
}
#endif

/// The prefix `Runtime.latchClipboardRequests` runs effects under.
internal let clipboardEffectKeyPrefix = "clipboardEffect#"

/// What a `Tx` clipboard effect needs from the runtime that latches it.
internal protocol ClipboardEffectHost: AnyObject {
    /// The clipboard the runtime reads and writes (`Runtime.useClipboard`), if any.
    var clipboardEffectBoard: Clipboard? { get }
    /// The runtime's own last copy, which stands in for an unbound clipboard.
    var clipboardEffectLocalOffer: ClipboardOffer? { get }
    /// `Some(text)` while this runtime holds the primary selection in-process
    /// (`owns_in_process_primary` + `owned_primary_text`), `nil` otherwise.
    func clipboardEffectOwnedPrimary() -> String??
    /// Queues `body` to run as an update on a later frame (`Action::ClipboardRead`-like delivery).
    func clipboardEffectDeliver(_ body: @escaping (inout Any, inout Tx) -> Void)
    /// `clipboardEffectDeliver` from any thread: hops to the main queue and asks for a frame.
    func clipboardEffectDeliverLater(_ body: @escaping (inout Any, inout Tx) -> Void)
}

/// Runs `start` with a completion that may fire before `start` returns (memory clipboards,
/// platforms without PRIMARY) or later on another thread (Linux services).
private final class ClipboardAnswer<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T??
    private var returned = false

    /// Records the answer; false once the call has returned, so the caller must deliver it itself.
    func answer(_ v: T?) -> Bool {
        lock.withLock {
            guard !returned else { return false }
            value = .some(v)
            return true
        }
    }

    /// Marks the call returned, giving the answer when it came inline.
    func returnedValue() -> T?? {
        lock.withLock {
            returned = true
            return value
        }
    }
}

private final class UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

extension Tx {
    private mutating func addClipboardEffect(_ effect: @escaping (ClipboardEffectHost) -> Void) {
        let seq = String(clipboardEffectSequence.take())
        let key = clipboardEffectKeyPrefix + String(repeating: "0", count: max(0, 20 - seq.count)) + seq
        let erased: (AnyObject) -> Void = { host in
            guard let host = host as? ClipboardEffectHost else { return }
            effect(host)
        }
        runtimeActions[key] = erased
    }

    /// Copies a multi-MIME `ClipboardOffer` in one atomic clipboard write: custom MIME types, lazy
    /// providers, and an optional `onLost` ownership notice (`Tx::copy_formats`).
    ///
    /// ```swift
    /// tx.copyFormats(
    ///     ClipboardOffer()
    ///         .mime("application/x-my-app", Data("payload".utf8))
    ///         .text("fallback")
    /// )
    /// ```
    public mutating func copyFormats(_ offer: ClipboardOffer) {
        copyRich(RichClipboardPayload(copying: offer))
    }

    /// Like `copyFormats(_:)`, and calls `onResult` on a later frame with `.success` once the
    /// clipboard accepts the write, or `.failure(CopyError)` when it is superseded or rejected
    /// (`Tx::copy_formats_then`).
    public mutating func copyFormatsThen<S>(
        _ offer: ClipboardOffer,
        _ onResult: @escaping (_ state: inout S, _ result: Result<Void, CopyError>, _ tx: inout Tx) -> Void
    ) {
        copyFormats(offer)
        attachCopyReply(onResult)
    }

    /// Lists the MIME types the clipboard offers and hands them to `body` on a later frame
    /// (`Tx::clipboard_formats`).
    public mutating func clipboardFormats<S>(
        _ body: @escaping (_ state: inout S, _ formats: [String], _ tx: inout Tx) -> Void
    ) {
        addClipboardEffect { host in
            let formats = host.clipboardEffectBoard?.availableFormats() ?? host.clipboardEffectLocalOffer?.formats ?? []
            host.clipboardEffectDeliver { stateBox, tx in
                guard var typed = stateBox as? S else { return }
                body(&typed, formats, &tx)
                stateBox = typed
            }
        }
    }

    /// Reads the raw bytes of one `mime` type from the clipboard and hands `body` the bytes, or
    /// `nil` when it isn't offered, on a later frame (`Tx::read_clipboard_format`).
    public mutating func readClipboardFormat<S>(
        _ mime: String,
        _ body: @escaping (_ state: inout S, _ data: Data?, _ tx: inout Tx) -> Void
    ) {
        addClipboardEffect { host in
            let data: Data?
            if let board = host.clipboardEffectBoard {
                data = board.readFormat(mime)
            } else {
                data = host.clipboardEffectLocalOffer?.resolve(mime)
            }
            host.clipboardEffectDeliver { stateBox, tx in
                guard var typed = stateBox as? S else { return }
                body(&typed, data, &tx)
                stateBox = typed
            }
        }
    }

    /// Reads the Linux primary selection (Wayland's and X11's `PRIMARY`) and hands its plain text
    /// to `body` on a later frame: the text when non-empty, `nil` when empty, unavailable, or on
    /// platforms without a primary selection (macOS, Windows, iOS, Android, the web). Nothing is
    /// pasted anywhere. While this app holds the selection itself, its own text answers
    /// (`Tx::read_primary_selection`).
    ///
    /// Use it in custom views (a terminal grid, a canvas) that handle middle-click paste themselves
    /// beside `offerPrimarySelection`.
    public mutating func readPrimarySelection<S>(
        _ body: @escaping (_ state: inout S, _ text: String?, _ tx: inout Tx) -> Void
    ) {
        addClipboardEffect { host in
            func deliver(_ host: ClipboardEffectHost, _ text: String?, later: Bool) {
                let run: (inout Any, inout Tx) -> Void = { stateBox, tx in
                    guard var typed = stateBox as? S else { return }
                    body(&typed, text, &tx)
                    stateBox = typed
                }
                if later { host.clipboardEffectDeliverLater(run) } else { host.clipboardEffectDeliver(run) }
            }
            if let owned = host.clipboardEffectOwnedPrimary() {
                deliver(host, owned, later: false)
                return
            }
            guard let board = host.clipboardEffectBoard else {
                deliver(host, nil, later: false)
                return
            }
            let answer = ClipboardAnswer<String>()
            let hostBox = UncheckedBox(host)
            let deliverBox = UncheckedBox(deliver)
            board.readPrimary { text in
                if !answer.answer(text) { deliverBox.value(hostBox.value, text, true) }
            }
            if let inline = answer.returnedValue() { deliver(host, inline, later: false) }
        }
    }

    /// Reads the raw bytes of one `mime` type from the Linux primary selection and hands `body`
    /// the bytes, or `nil` when unavailable or on platforms without a primary selection, on a
    /// later frame (`Tx::read_primary_selection_format`). While this app holds the selection, a
    /// plain-text MIME type answers with its own text and any other type with `nil`.
    public mutating func readPrimarySelectionFormat<S>(
        _ mime: String,
        _ body: @escaping (_ state: inout S, _ data: Data?, _ tx: inout Tx) -> Void
    ) {
        addClipboardEffect { host in
            func deliver(_ host: ClipboardEffectHost, _ data: Data?, later: Bool) {
                let run: (inout Any, inout Tx) -> Void = { stateBox, tx in
                    guard var typed = stateBox as? S else { return }
                    body(&typed, data, &tx)
                    stateBox = typed
                }
                if later { host.clipboardEffectDeliverLater(run) } else { host.clipboardEffectDeliver(run) }
            }
            if let owned = host.clipboardEffectOwnedPrimary() {
                let bytes = ClipboardOffer.isValidMIME(mime) && ClipboardMIME.isPlainText(mime) ? owned.map { Data($0.utf8) } : nil
                deliver(host, bytes, later: false)
                return
            }
            guard let board = host.clipboardEffectBoard else {
                deliver(host, nil, later: false)
                return
            }
            let answer = ClipboardAnswer<Data>()
            let hostBox = UncheckedBox(host)
            let deliverBox = UncheckedBox(deliver)
            board.readPrimaryFormat(mime) { data in
                if !answer.answer(data) { deliverBox.value(hostBox.value, data, true) }
            }
            if let inline = answer.returnedValue() { deliver(host, inline, later: false) }
        }
    }
}

extension Runtime: ClipboardEffectHost {
    internal var clipboardEffectBoard: Clipboard? { boundClipboard }

    internal var clipboardEffectLocalOffer: ClipboardOffer? {
        let local = richClipboard.content == clipboard ? richClipboard : RichClipboardPayload(content: clipboard)
        if let offer = local.offer { return offer }
        return local.pasteIsEmpty ? nil : ClipboardOffer.fromContent(local.content)
    }

    /// Whether this runtime holds an in-process primary selection: an unhanded claim, a request
    /// being built or served, or a live backend source (`owns_in_process_primary`).
    internal var ownsInProcessPrimary: Bool {
        let primary = clipboardRouting.primary
        return primary.claim || primary.wanted || primary.served != nil || primary.source != nil
    }

    /// The text this runtime offers as its primary selection, without touching the backend;
    /// `nil` when empty (`owned_primary_text`).
    internal func ownedPrimaryText() -> String? {
        if let served = clipboardRouting.primary.served { return served.isEmpty ? nil : served }
        let text: String?
        switch clipboardRouting.primary.offer {
        case .none: text = nil
        case .text(let t): text = t
        case .selection: text = selectedText()
        case .app(let provider): text = withTurnRead(provider)
        }
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    internal func clipboardEffectOwnedPrimary() -> String?? {
        ownsInProcessPrimary ? .some(ownedPrimaryText()) : nil
    }

    internal func clipboardEffectDeliver(_ body: @escaping (inout Any, inout Tx) -> Void) {
        clipboardRouting.nextClipboardRead += 1
        let id = clipboardRouting.nextClipboardRead
        clipboardRouting.clipboardReads.append((id, { stateBox, _, tx in body(&stateBox, &tx) }))
        readResult(id: id, ClipboardContent())
    }

    internal func clipboardEffectDeliverLater(_ body: @escaping (inout Any, inout Tx) -> Void) {
        let box = UncheckedBox((runtime: self, body: body))
        let deliver: @Sendable () -> Void = {
            box.value.runtime.clipboardEffectDeliver(box.value.body)
            box.value.runtime.needsCommit = true
        }
        #if canImport(Dispatch)
        DispatchQueue.main.async(execute: deliver)
        #else
        MainQueueDispatcher.shared.enqueue(deliver)
        #endif
    }

    /// Builds and hands over a claimed primary selection in the current turn, shown or hidden,
    /// without waiting for a drawn frame (`OverlayCore::primary_due` / `Host` lifecycle, 4aabd469b).
    /// The services take PRIMARY's text up front, as upstream's X11 fallback does, so an app's own
    /// selection (`Tx.offerPrimarySelection`) and unbuilt virtual rows are read here, once, when
    /// the selection is taken. Returns the text for the backend, `nil` when there is nothing new.
    internal func primaryDue() -> String? {
        notePrimarySelection()
        guard clipboardRouting.primary.claim else { return nil }
        clipboardRouting.primary.claim = false
        let text: String?
        if let write = clipboardRouting.primary.write {
            text = write
        } else {
            switch clipboardRouting.primary.offer {
            case .none: text = nil
            case .text(let t): text = t
            case .selection: text = selectedText()
            case .app(let provider): text = withTurnRead(provider)
            }
        }
        clipboardRouting.primary.write = nil
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    #if os(Linux)
    /// Advertise a new claim on the host thread. A native paste can ask
    /// for the actual text later, including while an overlay is hidden.
    internal func handOverPrimaryDue(
        install: (LinuxPrimaryProvider) -> Bool = DesktopServices.installPrimaryProvider
    ) {
        notePrimarySelection()
        guard clipboardRouting.primary.claim else { return }
        let source = clipboardEffectSequence.take()
        let eager = clipboardRouting.primary.write
        let provider = LinuxPrimaryProvider(read: { [weak self] in
            guard let self, self.primaryTextWanted(source: source) else { return eager }
            let value = self.servePrimary()
            self.clipboardRouting.primary.served = nil
            return value
        }, lost: { [weak self] in
            guard let self, self.clipboardRouting.primary.source == source,
                  !self.clipboardRouting.primary.claim else { return }
            self.primarySelectionLost()
        })
        if install(provider) {
            clipboardRouting.primary.source = source
            clipboardRouting.primary.claim = false
            clipboardRouting.primary.wanted = false
            clipboardRouting.primary.write = nil
            clipboardRouting.primary.served = nil
        } else {
            // X11 and desktops without a Wayland PRIMARY device retain
            // the eager handoff to the toolkit-owned selection.
            clipboardRouting.primary.source = nil
            if let text = primaryDue() { DesktopServices.writePrimarySelection(text) }
        }
    }
    #endif
}
