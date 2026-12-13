import Foundation

#if os(WASI)
/// System clipboard access in a browser is event-scoped. Only a user paste supplies a
/// synchronous read. `Tx.readClipboard` is the asynchronous API outside that event.
final class WebSystemClipboard: @unchecked Sendable {
    static let shared = WebSystemClipboard()
    private let lock = NSLock()
    private var mounted = false
    private var writes: [RichClipboardPayload] = []
    private var pasted: RichClipboardPayload?

    func mount(_ enabled: Bool) {
        lock.withLock {
            mounted = enabled
            writes.removeAll()
            pasted = nil
        }
    }

    func enqueue(_ content: RichClipboardPayload) -> Int? {
        lock.withLock {
            guard mounted, !content.isConcealed else { return nil }
            writes.append(content)
            return 0 // The browser does not expose clipboard ownership or a change counter.
        }
    }

    func takeWrites() -> [RichClipboardPayload] {
        lock.withLock {
            defer { writes.removeAll(keepingCapacity: true) }
            return writes
        }
    }

    func duringPaste<T>(_ payload: RichClipboardPayload, _ body: () -> T) -> T {
        let previous = lock.withLock {
            let previous = pasted
            pasted = payload
            return previous
        }
        defer { lock.withLock { pasted = previous } }
        return body()
    }

    var currentPaste: RichClipboardPayload { lock.withLock { pasted ?? RichClipboardPayload() } }
}
#endif

/// Clipboard events carry the permitted text representations, optional PNG image, and browser `WebFile` descriptors.
struct WebClipboardContent: Codable {
    var text: String
    var html: String?
    var rtf: String?
    var png: Data?
    var files: [WebFileDescriptor]?

    init(_ source: ClipboardContent, image: ClipboardImage? = nil, files: [WebFileDescriptor]? = nil) {
        // Browsers may only accept plain text on a user gesture. Preserve
        // explicit labels and give a URL-only offer its plain representation.
        text = source.text.isEmpty ? (source.url ?? "") : source.text
        html = source.html
        rtf = source.rtf
        png = (image ?? source.image)?.pngData
        self.files = files
    }

    var untrusted: ClipboardContent {
        let decodedImage: ClipboardImage? = png.flatMap { data in
            guard data.count <= ClipboardImage.maxImageBytes else { return nil }
            return ClipboardImage.fromPNG(data)
        }
        return ClipboardContent(text, html: html, rtf: rtf, image: decodedImage).untrusted()
    }
}

/// A browser requests the source after reserving clipboard access. Encoding can
/// run in a worker, with the Swift encoder as a last resort when compression
/// and worker APIs are unavailable.
enum WebClipboardImage {
    enum Request: Int32 { case current, raw, png }
    case current
    case raw(CopyPixels)
    case png(Data)
}

@MainActor
final class WebClipboardSession<State> {
    private struct Request: Encodable {
        let operation: String
        var id: String?
        var content: WebClipboardContent?
        var forms: String?
        var allowPlainTextFallback: Bool?
    }
    private enum ReadPurpose {
        case paste(PasteRequest)
        case read(UInt64)
    }
    private struct CutSelection {
        let path: String
        let anchor, cursor: Int
        let text: String
    }

    private let host: WebAppHost<State>
    private var requests: [Request] = []
    private var reads: [String: ReadPurpose] = [:]
    private var pendingWrites: [String: (Result<Void, CopyImageError>) -> Void] = [:]
    private var latestWriteGeneration: UInt64 = 0
    private var writeGenerations: [String: UInt64] = [:]
    private var nextID: UInt64 = 0
    private var pendingCut: CutSelection?
    private var deferredImage: (id: String, source: PendingClipboardImage)?
    private var deferredError: CopyImageError?
    /// Most recent `WebFile` handles delivered by a browser paste or drop (`#2157`).
    private(set) var lastPastedWebFiles: [WebFile] = []
    /// Optional callback invoked when a paste/drop delivers browser `WebFile` handles.
    var onWebFilesPasted: (([WebFile], Double) -> Bool)?

    init(_ host: WebAppHost<State>) {
        self.host = host
        host.runtime.clipboardRouting.hostAnswersRequests = true
        host.runtime.clipboardRouting.copies.webHost = true
        #if os(WASI)
        WebSystemClipboard.shared.mount(true)
        #endif
    }

    /// Claims and returns any `WebFile` handles from the latest paste/drop.
    func takePastedWebFiles() -> [WebFile] {
        defer { lastPastedWebFiles.removeAll(keepingCapacity: true) }
        return lastPastedWebFiles
    }

    // A native cut first asks for the selection. The page commits the edit only after
    // the browser accepts the data, which leaves the selection intact on refusal.
    func copySelection(forCut: Bool) -> Bool {
        pendingCut = nil
        let rt = host.runtime
        let content: ClipboardContent
        if let path = rt.focusedPath, let el = rt.focusedInputElement(at: path), let lens = el.handlers.editLens {
            let edit = rt.withTurnRead(lens.get)
            guard !el.isSecure, !edit.isSecure, !forCut || (el.hasEditAccess && !el.a11yReadOnly) else { return false }
            // Consult `El.onInputCopy` override when present (`Wave 1A` / `#2744`).
            if let onCopy = el.handlers.onInputCopy {
                var tx = rt.makeTx(at: rt.currentTime, sourcePath: rt.focusedPath)
                if let custom = onCopy(&rt.turnState, forCut, &tx) {
                    rt.applyTx(tx, at: rt.currentTime)
                    content = custom
                    if forCut, let text = edit.copy() {
                        pendingCut = CutSelection(path: path, anchor: edit.anchor, cursor: edit.cursor, text: text)
                    }
                    requests.append(Request(operation: "selection", content: WebClipboardContent(content)))
                    return true
                }
                rt.applyTx(tx, at: rt.currentTime)
            }
            guard let text = edit.copy() else { return false }
            let html = edit.isRichEnabled ? edit.selectedHTML() : nil
            content = ClipboardContent(text, html: html)
            if forCut { pendingCut = CutSelection(path: path, anchor: edit.anchor, cursor: edit.cursor, text: text) }
        } else {
            // The page requests data synchronously on a copy gesture. Keep
            // idle frames free of selection scans and use one consistent
            // snapshot for the plain and HTML overrides.
            guard !forCut, rt.selectionState.coordinator.phase.selection != nil,
                  let selection = rt.copySelectionContent() else { return false }
            content = ClipboardContent(selection.text, html: selection.html)
        }
        requests.append(Request(operation: "selection", content: WebClipboardContent(content)))
        return true
    }

    func finishCut(at now: Double) -> Bool {
        let rt = host.runtime
        guard let cut = pendingCut else { return false }
        pendingCut = nil
        guard let key = rt.focusedPath, key == cut.path, let el = rt.focusedInputElement(at: key),
              el.hasEditAccess, !el.a11yReadOnly, !el.isSecure, let lens = el.handlers.editLens else { return false }
        let edit = rt.withTurnRead(lens.get)
        guard !edit.isSecure, edit.anchor == cut.anchor, edit.cursor == cut.cursor,
              edit.selectedText.utf8.elementsEqual(cut.text.utf8) else { return false }
        let mods = ChordBits.modsFromBits(ChordBits.primary, platform: .current)
        let handled = host.handleKeyDown(code: "KeyX", key: "x", mods: mods,
                                         fromField: true, at: now)
        _ = rt.takeCopyRequest() // This cut has already written the browser clipboard.
        return handled
    }

    func cancelCut() { pendingCut = nil }

    @discardableResult
    private func attachWebFiles(
        _ descriptors: [WebFileDescriptor]?, to content: inout ClipboardContent, forms: Clipboard.Forms, at now: Double
    ) -> Bool {
        guard forms == .all, let descriptors, !descriptors.isEmpty else { return false }
        #if os(WASI)
        let files = WebFile.fromEvent(descriptors, requireClaim: true)
        #else
        let files = WebFile.fromEvent(descriptors)
        lastPastedWebFiles = files
        #endif
        guard !files.isEmpty else { return false }
        content.webFiles = files
        return onWebFilesPasted?(files, now) ?? true
    }

    func paste(_ value: WebClipboardContent, at now: Double) -> Bool {
        let rt = host.runtime
        guard rt.acceptsPaste else { return false }
        if let target = rt.pasteTarget {
            guard let el = rt.focusedInputElement(at: target), el.hasEditAccess, !el.a11yReadOnly else { return false }
        }
        let forms = rt.pasteForms(rt.pasteTarget)
        var pasted = value.untrusted
        let deliveredWebFiles = attachWebFiles(value.files, to: &pasted, forms: forms, at: now)
        let incoming = RichClipboardPayload(content: pasted)
        // A paste or drop carrying only files or an image never pastes empty text into a target that takes neither.
        if incoming.pasteIsEmpty {
            return deliveredWebFiles
        }
        guard let content = incoming.answer(forms) else { return deliveredWebFiles }
        defer { host.syncField(activate: false) }
        #if os(WASI)
        return WebSystemClipboard.shared.duringPaste(incoming) {
            rt.hostInput(.keyPress) { rt.deliverPaste(content, at: now) }
        } || deliveredWebFiles
        #else
        return rt.hostInput(.keyPress) { rt.deliverPaste(content, at: now) } || deliveredWebFiles
        #endif
    }

    func prepareImagePaste() -> Bool {
        let rt = host.runtime
        guard rt.acceptsPaste, rt.pasteForms(rt.pasteTarget) == .all else { return false }
        if let target = rt.pasteTarget {
            guard let el = rt.focusedInputElement(at: target), el.hasEditAccess, !el.a11yReadOnly else { return false }
        }
        guard let request = rt.queuePasteRequest(rt.pasteTarget) else { return false }
        _ = rt.clipboardRouting.pastes.takeOutbound(request.id)
        enqueueRead(.paste(request), fromEvent: true)
        return true
    }

    func finishRead(_ id: String, value: WebClipboardContent?) -> Bool {
        guard let purpose = reads.removeValue(forKey: id) else { return false }
        let rt = host.runtime
        // The browser did return the requested read. If focus or the target
        // changed first, acknowledge it once without decoding the payload or
        // claiming any event-scoped files for the new target.
        if case .paste(let request) = purpose, !rt.clipboardRouting.pastes.awaitsReply(request.id) {
            return true
        }
        var content = value?.untrusted ?? ClipboardContent()
        switch purpose {
        case .read(let readID):
            attachWebFiles(value?.files, to: &content, forms: .all, at: rt.currentTime)
            rt.readResult(id: readID, content)
        case .paste(let request):
            let forms = rt.pasteForms(request.target)
            attachWebFiles(value?.files, to: &content, forms: forms, at: rt.currentTime)
            let incoming = RichClipboardPayload(content: content)
            rt.completePaste(request.id, incoming.pasteIsEmpty ? nil : incoming.answer(forms))
        }
        return true
    }

    /// Enqueues an explicit async PNG image copy with `CopyImageError` result reporting (`#2328`).
    @discardableResult
    func enqueueImageCopy(
        _ image: ClipboardImage,
        onResult: @escaping (Result<Void, CopyImageError>) -> Void
    ) -> String {
        guard image.pngData.count <= ClipboardImage.maxImageBytes else {
            onResult(.failure(.tooLarge))
            return ""
        }
        let id = beginImageWrite()
        pendingWrites[id] = onResult
        let content = WebClipboardContent(ClipboardContent(), image: image)
        requests.append(Request(operation: "writeImage", id: id, content: content))
        return id
    }

    private func supersedeImages() {
        latestWriteGeneration &+= 1
        let ids = Array(writeGenerations.keys)
        writeGenerations.removeAll(keepingCapacity: true)
        deferredImage = nil
        deferredError = nil
        for id in ids {
            pendingWrites.removeValue(forKey: id)?(.failure(.superseded))
        }
        requests.removeAll { $0.operation == "writeImage" }
    }

    private func beginImageWrite() -> String {
        supersedeImages()
        nextID &+= 1
        let id = String(nextID)
        writeGenerations[id] = latestWriteGeneration
        return id
    }

    private func enqueueImageSource(_ source: PendingClipboardImage, reply: ClipboardWriteReply?) {
        let id = beginImageWrite()
        deferredImage = (id, source)
        pendingWrites[id] = { [weak runtime = host.runtime] result in
            runtime?.deliverClipboardWrite(reply, result: result)
        }
        requests.append(Request(operation: "writeImage", id: id))
    }

    func extractImage(_ id: String, request: WebClipboardImage.Request) -> WebClipboardImage? {
        guard let deferredImage, deferredImage.id == id, writeGenerations[id] == latestWriteGeneration else { return nil }
        switch request {
        case .current: return .current
        case .raw:
            switch deferredImage.source.extractPixels() {
            case .success(let pixels): return .raw(pixels)
            case .failure(let reason): deferredError = reason
            }
        case .png:
            switch deferredImage.source.encode() {
            case .success(let image): return .png(image.pngData)
            case .failure(let reason): deferredError = reason
            }
        }
        return nil
    }

    func close() {
        let rt = host.runtime
        if rt.clipboardRouting.copies.webHost {
            rt.supersedeWebCopy()
            rt.clipboardRouting.copies.webHost = false
        }
        supersedeImages()
        let callbacks = pendingWrites
        pendingWrites.removeAll()
        for callback in callbacks.values { callback(.failure(.failed("Window closed"))) }
        requests.removeAll()
        reads.removeAll()
    }

    /// Delivers the browser's async clipboard write acknowledgment (`clipboardWriteAck`, `#2328`/`#2744`).
    @discardableResult
    func finishWrite(_ id: String, ok: Bool, errorCode: String? = nil) -> Bool {
        writeGenerations.removeValue(forKey: id)
        guard let callback = pendingWrites.removeValue(forKey: id) else { return false }
        let failure = deferredImage?.id == id ? deferredError : nil
        if deferredImage?.id == id {
            deferredImage = nil
            deferredError = nil
        }
        if let failure {
            callback(.failure(failure))
        } else if ok {
            callback(.success(()))
        } else if errorCode == "too_large" {
            callback(.failure(.tooLarge))
        } else if errorCode == "superseded" {
            callback(.failure(.superseded))
        } else {
            callback(.failure(.failed(errorCode ?? "Clipboard write denied by the browser.")))
        }
        return true
    }

    private func enqueueRead(_ purpose: ReadPurpose, fromEvent: Bool = false) {
        nextID &+= 1
        let id = String(nextID)
        reads[id] = purpose
        let forms: Clipboard.Forms
        switch purpose {
        case .paste(let request): forms = host.runtime.pasteForms(request.target)
        case .read: forms = .all
        }
        let formName: String
        switch forms {
        case .text: formName = "text"
        case .rich: formName = "rich"
        case .all: formName = "all"
        }
        requests.append(Request(operation: fromEvent ? "eventRead" : "read", id: id, forms: formName))
    }

    private func enqueueWrite(_ payload: RichClipboardPayload, reply: ClipboardWriteReply? = nil) {
        supersedeImages()
        var id: String?
        if reply != nil || payload.offer != nil {
            nextID &+= 1
            let key = String(nextID)
            id = key
            pendingWrites[key] = { [weak runtime = host.runtime, offer = payload.offer] result in
                if case .failure = result { offer?.fireLost() }
                runtime?.deliverClipboardWrite(reply, result: result)
            }
        }
        if payload.isConcealed {
            requests.append(Request(operation: "concealed", id: id))
            return
        }
        let content = WebClipboardContent(payload.content, image: payload.image)
        if content.text.isEmpty, content.html == nil, content.rtf == nil, content.png == nil,
           !payload.files.isEmpty || !payload.customPayloads.isEmpty {
            requests.append(Request(operation: "unsupported", id: id))
            return
        }
        let plainTextFallback = !content.text.isEmpty && content.html == nil && content.png == nil
        requests.append(Request(
            operation: "write",
            id: id, content: content,
            allowPlainTextFallback: plainTextFallback ? true : nil
        ))
    }

    func takeRequests() -> Data? {
        let rt = host.runtime
        #if os(WASI)
        for payload in WebSystemClipboard.shared.takeWrites() {
            enqueueWrite(payload)
        }
        #endif
        let reply = rt.clipboardRouting.copies.webReply
        rt.clipboardRouting.copies.webReply = nil
        if let write = rt.takeClipboardWrite() {
            if let slot = write.slot {
                slot.markReleased(.failed("Browsers cannot own and expire a concealed clipboard item"))
                requests.append(Request(operation: "concealed"))
            } else if let source = write.pendingImage {
                enqueueImageSource(source, reply: reply)
            } else {
                enqueueWrite(write.payload, reply: reply)
            }
        } else if let reply {
            rt.deliverClipboardWrite(reply, result: .failure(.superseded))
        }
        // A canceled, evicted or already delivered read has no editor left.
        // Retire browser-side routing as well as the Runtime's bounded ID list.
        if !reads.isEmpty {
            reads = reads.filter { _, purpose in
                if case .paste(let request) = purpose { return rt.clipboardRouting.pastes.awaitsReply(request.id) }
                return true
            }
        }
        for paste in rt.takePasteRequests() { enqueueRead(.paste(paste)) }
        for id in rt.clipboardRouting.readRequests { enqueueRead(.read(id)) }
        rt.clipboardRouting.readRequests.removeAll(keepingCapacity: true)
        guard !requests.isEmpty else { return nil }
        defer { requests.removeAll(keepingCapacity: true) }
        return try? JSONEncoder().encode(requests)
    }
}
