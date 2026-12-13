#if os(Windows) || os(Linux)
import CRuneDesktopServices
import Foundation
#if os(Linux)
import CRuneLinux
#endif

enum DesktopServices {
    #if os(Linux)
    static var watchedClipboardRevision: UInt64? {
        var revision: UInt64 = 0
        return rune_clipboard_watch_revision(&revision) != 0 ? revision : nil
    }

    private final class HostWork {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
    }

    // Enter the UI thread before taking Clipboard's mutation lock. A timer
    // expiring a secret and a simultaneous UI paste must never wait on each other.
    static func onLinuxHost<T>(_ body: () -> T, onTimeout: () -> T, directWrite: Bool, clearing: Bool) -> T {
        if directWrite && rune_desktop_linux_focused_write() != 0 { return body() }
        if clearing ? LinuxSelectionWorker.workerReads : LinuxSelectionWorker.workerWrites {
            return ClipboardWorker.shared.performSync(body)
        }
        return withoutActuallyEscaping(body) { body in
            var result: T?
            let work = HostWork { result = .some(body()) }
            let ran = withExtendedLifetime(work) {
                rune_desktop_linux_call_bounded({ context in
                    guard let context else { return }
                    Unmanaged<HostWork>.fromOpaque(context).takeUnretainedValue().run()
                }, Unmanaged.passUnretained(work).toOpaque(), UInt32(RUNE_LINUX_CLIPBOARD_TIMEOUT_MS))
            }
            if ran < 0 { return onTimeout() }
            if ran > 0, let result { return result }
            return ClipboardWorker.shared.performSync(body)
        }
    }

    static func connectLinuxHost(windowID: UInt32 = 0) {
        rune_desktop_linux_set_wheel_scope(rune_linux_collecting_native_input)
        rune_linux_set_native_touch_resolver(rune_desktop_linux_has_native_touch)
        rune_desktop_linux_set_touch_sink(rune_linux_native_touch)
        rune_desktop_linux_connect(windowID)
        ClipboardWorker.shared.wake()
        rune_linux_set_altgr_resolver(rune_desktop_linux_right_alt_is_altgr)
    }
    static func pumpLinuxHost() { rune_desktop_linux_pump() }
    static func disconnectLinuxHost(windowID: UInt32) {
        rune_desktop_linux_forget_touch_window(windowID)
        rune_desktop_linux_disconnect()
    }

    static func installPrimaryProvider(_ provider: LinuxPrimaryProvider) -> Bool {
        guard !LinuxSelectionWorker.detached else { return false }
        let owner = Unmanaged.passRetained(provider)
        let accepted = rune_linux_primary_offer(owner.toOpaque(), { context, reply, output in
            guard let context, let reply else { return }
            let provider = Unmanaged<LinuxPrimaryProvider>.fromOpaque(context).takeUnretainedValue()
            guard var value = provider.read() else { reply(output, nil, 0); return }
            value.withUTF8 { reply(output, $0.baseAddress, $0.count) }
        }, { context in
            guard let context else { return }
            Unmanaged<LinuxPrimaryProvider>.fromOpaque(context).takeRetainedValue().lost()
        }) != 0
        if !accepted { owner.release() }
        return accepted
    }

    static func writePrimarySelection(_ text: String) {
        if LinuxSelectionWorker.workerWrites {
            _ = LinuxSelectionWorker.write(ClipboardOffer().text(text), primary: true)
            return
        }
        var value = text
        value.withUTF8 { rune_linux_primary_write($0.baseAddress, $0.count) }
    }

    private final class PrimaryRead {
        let complete: @Sendable (String?) -> Void
        init(_ complete: @escaping @Sendable (String?) -> Void) { self.complete = complete }
    }

    static func readPrimarySelection(_ completion: @escaping @Sendable (String?) -> Void) {
        if LinuxSelectionWorker.workerWrites {
            LinuxSelectionWorker.readPrimaryAsync(plain) { bytes in
                completion(bytes.flatMap { String(data: $0, encoding: .utf8) })
            }
            return
        }
        let pending = Unmanaged.passRetained(PrimaryRead(completion))
        rune_linux_primary_read({ context, bytes, count in
            guard let context else { return }
            let request = Unmanaged<PrimaryRead>.fromOpaque(context).takeRetainedValue()
            let complete = request.complete
            guard let bytes else {
                LinuxSelectionWorker.readMissingPrimary(DesktopServices.plain) { fallback in
                    complete(fallback.flatMap { String(data: $0, encoding: .utf8) })
                }
                return
            }
            complete(String(bytes: UnsafeBufferPointer(start: bytes, count: count), encoding: .utf8))
        }, pending.toOpaque())
    }
    #endif

    private static let plain = "text/plain;charset=utf-8"
    private static let windowsRGBA = "application/x-rune-windows-rgba8"
    private static let windowsPaths = "application/x-rune-windows-file-paths"
    private static let reserved: Set<String> = {
        var names: Set<String> = [
            plain, "text/plain", "text/html", "text/rtf", "image/png", "text/uri-list",
            windowsPaths, windowsRGBA, Clipboard.concealedPasteboardType, "x-kde-passwordManagerHint",
        ]
        #if os(Windows)
        names.formUnion([WindowsClipboardURL.unicode, WindowsClipboardURL.ansi])
        #endif
        return names
    }()

    static var clipboardRevision: Int {
        #if os(Linux)
        if let owner = LinuxSelectionWorker.windowOwner { return Int(owner) }
        if LinuxSelectionWorker.workerWrites {
            return LinuxSelectionWorker.withBoard { Int(rune_selection_revision($0)) }
        }
        if let ticket = LinuxSelectionWorker.liveFallback { return Int(ticket) }
        return Int(rune_clipboard_revision())
        #else
        return ClipboardWorker.shared.perform { Int(rune_clipboard_revision()) }
        #endif
    }

    static func readNativeList(only: String? = nil, namesOnly: Bool = false) -> OpaquePointer? {
        #if os(Linux)
        if LinuxSelectionWorker.workerReads {
            return LinuxSelectionWorker.read(mime: only, namesOnly: namesOnly)
        }
        return rune_clipboard_read()
        #else
        return ClipboardWorker.shared.performSync { rune_clipboard_read() }
        #endif
    }

    private static func filePath(_ url: URL) -> String? {
        guard url.isFileURL, !url.path(percentEncoded: false).utf8.contains(0) else { return nil }
        return url.withUnsafeFileSystemRepresentation { $0.map(String.init(cString:)) }
    }

    static func write(_ payload: RichClipboardPayload) -> Int? {
        guard let list = rune_mime_create() else { return nil }
        defer { rune_mime_free(list) }
        func add(_ type: String, _ data: Data) -> Bool {
            guard !type.utf8.contains(0) else { return false }
            return data.withUnsafeBytes { raw in
                rune_mime_add(list, type, raw.bindMemory(to: UInt8.self).baseAddress, raw.count) != 0
            }
        }
        let raw = payload.content.text.isEmpty ? (payload.content.url ?? "") : payload.content.text
        if !raw.isEmpty || !payload.isRich {
            #if os(Windows)
            let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\n", with: "\r\n")
            #else
            let text = raw
            #endif
            guard add(plain, Data(text.utf8)) else { return nil }
        }
        if let html = payload.content.html {
            #if os(Windows)
            let data = ClipboardHTMLSanitizer.packCFHTML(html)
            #else
            let data = Data(html.utf8)
            #endif
            guard add("text/html", data) else { return nil }
        }
        if let rtf = payload.content.rtf, !add("text/rtf", Data(rtf.utf8)) { return nil }
        if let image = payload.image ?? payload.content.image {
            guard add("image/png", image.pngData) else { return nil }
            #if os(Windows)
            if let png = ClipboardImage.fromPNG(image.pngData),
               let rgba = png.decodeRGBA() {
                var bitmap = Data()
                withUnsafeBytes(of: png.width.littleEndian) { bitmap.append(contentsOf: $0) }
                withUnsafeBytes(of: png.height.littleEndian) { bitmap.append(contentsOf: $0) }
                bitmap.append(rgba)
                // Keep the original PNG even if Win32 cannot allocate the additional bitmap.
                _ = add(windowsRGBA, bitmap)
            }
            #endif
        }
        let files = payload.files.filter(\.isFileURL)
        if !files.isEmpty {
            #if os(Windows)
            var data = Data()
            for file in files {
                guard let path = filePath(file) else { return nil }
                data.append(contentsOf: path.utf8)
                data.append(0)
            }
            guard add(windowsPaths, data) else { return nil }
            if let raw = payload.offer?.resolve(ClipboardMIME.uriList), !raw.isEmpty {
                guard add(ClipboardMIME.uriList, raw) else { return nil }
            }
            #else
            let uris = ClipboardURIList.encode(files: files)
            guard !uris.isEmpty, add(ClipboardMIME.uriList, uris) else { return nil }
            #endif
        } else if let url = payload.content.url, let encoded = ClipboardURIList.encodeURL(url) {
            #if os(Windows)
            if let wide = WindowsClipboardURL.encodeUnicode(url), !add(WindowsClipboardURL.unicode, wide) { return nil }
            if let ansi = WindowsClipboardURL.encodeASCII(url), !add(WindowsClipboardURL.ansi, ansi) { return nil }
            #endif
            let uris = payload.offer?.resolve(ClipboardMIME.uriList) ?? encoded
            guard add(ClipboardMIME.uriList, uris) else { return nil }
        } else if let raw = payload.offer?.resolve(ClipboardMIME.uriList), !raw.isEmpty {
            guard add(ClipboardMIME.uriList, raw) else { return nil }
        }
        for (type, data) in payload.customPayloads where !reserved.contains(type) {
            guard add(type, data) else { return nil }
        }
        if payload.isConcealed, !add(Clipboard.concealedPasteboardType, Data()) { return nil }
        #if os(Linux)
        let revision = LinuxSelectionWorker.writeNative(list, concealed: payload.isConcealed)
        #else
        let revision = ClipboardWorker.shared.performSync {
            rune_clipboard_write(list, payload.isConcealed ? 1 : 0)
        }
        #endif
        return revision >= 0 ? Int(revision) : nil
    }

    static func read(sanitizeHTML: Bool) -> RichClipboardPayload {
        guard let list = readNativeList() else { return RichClipboardPayload() }
        defer { rune_mime_free(list) }
        var formats: [String: Data] = [:]
        var order: [String] = []
        for index in 0..<rune_mime_count(list) {
            var length = 0
            guard let type = rune_mime_type(list, index),
                  let bytes = rune_mime_bytes(list, index, &length) else { continue }
            let mime = String(cString: type)
            order.append(mime)
            formats[mime] = Data(bytes: bytes, count: length)
        }
        let rawText = ClipboardMIME.match(order, plain).flatMap { formats[$0] }
            .flatMap { String(data: $0, encoding: .utf8) }
        #if os(Windows)
        let text = rawText?.replacingOccurrences(of: "\r\n", with: "\n")
        #else
        let text = rawText
        #endif
        #if os(Windows)
        let html = formats["text/html"].flatMap(ClipboardHTMLSanitizer.unpackCFHTML)
        #else
        let html = formats["text/html"].flatMap { String(data: $0, encoding: .utf8) }
        #endif
        let rtf = formats["text/rtf"].flatMap { String(data: $0, encoding: .utf8) }
        var image = formats["image/png"].flatMap(ClipboardImage.fromPNG)
        #if os(Windows)
        if image == nil, let bitmap = formats[windowsRGBA], bitmap.count >= 8 {
            let (width, height) = bitmap.withUnsafeBytes { bytes in
                (UInt32(littleEndian: bytes.loadUnaligned(as: UInt32.self)),
                 UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
            }
            image = ClipboardImage.fromRGBA(width: width, height: height, rgba: bitmap.dropFirst(8))
        }
        #endif
        let files: [URL]
        if let data = formats[windowsPaths] {
            files = data.split(separator: 0).compactMap {
                String(bytes: $0, encoding: .utf8).map { URL(fileURLWithPath: $0) }
            }
        } else if let data = formats[ClipboardMIME.uriList] {
            files = ClipboardURIList.parseFileURLs(data)
        } else {
            files = []
        }
        let firstURL = formats[ClipboardMIME.uriList].flatMap(ClipboardURIList.parseFirstURL)
        #if os(Windows)
        let url = files.isEmpty ? (WindowsClipboardURL.read(from: formats) ?? firstURL) : nil
        #else
        let url = firstURL
        #endif
        let types = ClipboardMIME.normalize(order.map(publicMIME))
        let content = ClipboardContent.fromReadForms(ClipboardReadForms(
            text: text, html: html, rtf: rtf, image: image, files: files, url: url, offeredTypes: types
        )) ?? ClipboardContent()
        return RichClipboardPayload(
            content: sanitizeHTML ? content.untrusted() : content,
            image: image, files: files, customPayloads: formats.filter { !reserved.contains($0.key) },
            isConcealed: formats[Clipboard.concealedPasteboardType] != nil
                || formats["x-kde-passwordManagerHint"] == Data("secret".utf8)
        )
    }

    static func clear(expected: Int? = nil) -> Bool {
        #if os(Linux)
        if LinuxSelectionWorker.workerReads {
            return LinuxSelectionWorker.clear(expected: expected)
        }
        return rune_clipboard_clear(Int64(expected ?? -1)) != 0
        #else
        return ClipboardWorker.shared.perform { rune_clipboard_clear(Int64(expected ?? -1)) != 0 }
        #endif
    }

    static func openURL(_ request: OpenUrlRequest) throws {
        #if os(Linux)
        // Live Wayland windows hand off an `xdg_activation_v1` token first (`7515dc393`).
        if WaylandExternalLinkLauncher.shared.deferOpen(request) { return }
        #endif
        guard rune_desktop_open_url(UrlOpener.percentEncodeNonAscii(request.url)) != 0 else {
            throw OpenUrlError.failed("the desktop has no available handler for this URL")
        }
    }

    static func portalParentWindow(xid: UInt32, waylandHandle: String?) -> String {
        WaylandForeign.portalParentWindow(xid: xid, waylandHandle: waylandHandle)
    }

    static func choose(kind: FileDialogKind, options: FileDialogOptions) throws -> [URL]? {
        try chooseAnswer(kind: kind, options: options).urls
    }

    static func chooseAnswer(
        kind: FileDialogKind, options: FileDialogOptions, parent: UInt = 0,
        portal: DesktopFilePortal = DesktopFilePortal()
    ) throws(FileDialogError) -> RuntimeFileDialogAnswer {
        guard let picker = rune_picker_create() else { throw FileDialogError("could not create file chooser") }
        defer { rune_picker_free(picker) }
        rune_picker_add_to_recent(picker, options.addToRecent ? 1 : 0)
        guard rune_picker_labels(picker, options.nativeConfirmLabel ?? "", options.nativeNameFieldLabel ?? "") != 0 else {
            throw FileDialogError("could not allocate file chooser labels")
        }
        #if os(Windows)
        rune_picker_parent(picker, parent)
        if portal.standalone { rune_picker_standalone(picker) }
        let filters = Win32FileDialog.formatFiltersIndexed(options)
        for filter in filters {
            guard rune_picker_filter(picker, filter.label, filter.spec) != 0 else {
                throw FileDialogError("invalid file chooser filter")
            }
        }
        if kind == .save, let ext = Win32FileDialog.defaultSaveExtension(options) {
            guard rune_picker_default_extension(picker, ext) != 0 else { throw FileDialogError("out of memory") }
        }
        let directory = options.directory.flatMap(filePath).flatMap(Win32FileDialog.formatDirectory) ?? ""
        #else
        let filters = options.portalFilters
        for filter in filters {
            let accepted = filter.encodedPatterns.withUnsafeBufferPointer { bytes in
                rune_picker_filter_items(picker, filter.label, bytes.baseAddress, bytes.count) != 0
            }
            guard accepted else { throw FileDialogError("invalid file chooser filter") }
        }
        let directory = options.directory.flatMap(filePath) ?? ""
        #endif
        let save: Int32 = kind == .save ? 1 : 0
        let folder: Int32 = kind == .folder ? 1 : 0
        let multiple: Int32 = options.allowsMultipleSelection ? 1 : 0
        var result: Int32 = -2
        #if os(Linux)
        result = rune_portal_picker_show(portal.job, picker, save, folder, multiple,
                                         options.title, directory, options.fileName ?? "")
        if result == -1, let reason = rune_portal_picker_error(portal.job) {
            throw FileDialogError(String(cString: reason))
        }
        if result == -2 {
            // Preserve the GTK fallback on desktop installations with no portal.
            result = rune_picker_show_fallback(portal.job, picker, save, folder, multiple, options.title,
                                               directory, options.fileName ?? "")
        }
        #else
        result = portal.perform {
            rune_picker_show(picker, save, folder, multiple, options.title, directory, options.fileName ?? "")
        }
        #endif
        if result == 0 { return .urls(nil) }
        guard result > 0 else { throw FileDialogError("the desktop file chooser is unavailable") }
        let urls = (0..<rune_picker_count(picker)).compactMap { index in
            rune_picker_path(picker, index).map { URL(fileURLWithPath: String(cString: $0)) }
        }
        if kind == .save, let path = urls.first {
            let index = rune_picker_selected_filter(picker) - 1
            let originalIndex = filters.indices.contains(index) ? filters[index].index : nil
            return .saved(SaveFileChoice(path: path, filterIndex: originalIndex))
        }
        return .urls(urls)
    }
}
#endif
