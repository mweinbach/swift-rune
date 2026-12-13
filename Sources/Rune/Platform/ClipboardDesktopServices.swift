#if os(Windows) || os(Linux)
import CRuneDesktopServices
import Foundation

// MARK: - Multi-MIME offers and typed reads on the GTK / Wayland / Win32 clipboard services
// (`clipboard/native.rs`, `clipboard/wayland.rs`, `clipboard/x11.rs`, `clipboard/windows.rs`;
// upstream cf4c3dd10 + c8d492dda).
//
// The worker owns data-control and XCB connections. A host with a Wayland
// window data device uses that connection ahead of an idle XWayland board.

extension DesktopServices {
    /// The services' internal names for forms they carry in a platform shape.
    private static let windowsRGBA = "application/x-rune-windows-rgba8"
    private static let windowsPaths = "application/x-rune-windows-file-paths"

    /// Writes every form in one copy, keeping delayed offers native where supported.
    static func writeOffer(_ offer: ClipboardOffer) -> Int? {
        #if os(Linux)
        if LinuxSelectionWorker.detached { return LinuxSelectionWorker.write(offer, primary: false) }
        #endif
        #if os(Windows)
        return write(RichClipboardPayload(offer: offer.windowsProjection()))
        #else
        return write(RichClipboardPayload(offer: offer))
        #endif
    }

    /// Every representation on the clipboard, in the order the services list them.
    static func readFormatList(only: String? = nil, namesOnly: Bool = false) -> [(mime: String, bytes: Data)] {
        guard let list = readNativeList(only: only, namesOnly: namesOnly) else { return [] }
        defer { rune_mime_free(list) }
        var out: [(mime: String, bytes: Data)] = []
        for index in 0..<rune_mime_count(list) {
            var length = 0
            guard let type = rune_mime_type(list, index),
                  let bytes = rune_mime_bytes(list, index, &length) else { continue }
            out.append((String(cString: type), Data(bytes: bytes, count: length)))
        }
        return out
    }

    /// The services' name for a form, as the MIME type apps ask for.
    static func publicMIME(_ type: String) -> String {
        switch type {
        #if os(Windows)
        case WindowsClipboardURL.unicode, WindowsClipboardURL.ansi: return ClipboardMIME.uriList
        #endif
        case windowsPaths: return ClipboardMIME.uriList
        case windowsRGBA: return ClipboardMIME.png
        default: return type
        }
    }

    /// MIME formats the clipboard offers (`clipboard_available_formats`).
    static func availableFormats() -> [String] {
        ClipboardMIME.normalize(readFormatList(namesOnly: true).map { publicMIME($0.mime) })
    }

    /// Raw bytes for `mime` (`clipboard_read_format`): the exact form when the services carry it,
    /// else the standard form projected from what they read (plain-text aliases, PNG from a Windows
    /// bitmap, a URI list from Windows paths, HTML unpacked from CF_HTML).
    static func readFormat(_ mime: String) -> Data? {
        guard ClipboardOffer.isValidMIME(mime) else { return nil }
        let list = readFormatList(only: mime)
        #if os(Linux)
        if LinuxSelectionWorker.workerReads {
            return list.first.flatMap { $0.bytes.count <= ClipboardOffer.maxFormatBytes ? $0.bytes : nil }
        }
        #endif
        if mime != windowsPaths, mime != windowsRGBA,
           let exact = list.first(where: { $0.mime == mime }), exact.bytes.count <= ClipboardOffer.maxFormatBytes {
            #if os(Windows)
            if mime == ClipboardMIME.html { return ClipboardHTMLSanitizer.unpackCFHTML(exact.bytes).map { Data($0.utf8) } }
            if ClipboardMIME.isPlainText(mime) {
                return String(data: exact.bytes, encoding: .utf8).map { Data($0.replacingOccurrences(of: "\r\n", with: "\n").utf8) }
            }
            #endif
            return exact.bytes
        }
        #if os(Windows)
        if ClipboardMIME.nativeType(mime) == ClipboardMIME.uriList {
            let formats = Dictionary(list.map { ($0.mime, $0.bytes) }, uniquingKeysWith: { a, _ in a })
            if let paths = formats[windowsPaths] {
                let files = paths.split(separator: 0).compactMap {
                    String(bytes: $0, encoding: .utf8).map { URL(fileURLWithPath: $0) }
                }
                if !files.isEmpty { return ClipboardURIList.encode(files: files) }
            }
            if let url = WindowsClipboardURL.read(from: formats) { return ClipboardURIList.encodeURL(url) }
        }
        #endif
        guard !list.isEmpty else { return nil }
        let payload = read(sanitizeHTML: false)
        var content = payload.content
        for (type, bytes) in payload.customPayloads.sorted(by: { $0.key < $1.key }) { content = content.withType(type, bytes) }
        return ClipboardOffer.fromContent(content).resolve(mime)
    }

    #if os(Linux)
    private final class PrimaryFormatRead {
        let complete: @Sendable (Data?) -> Void
        init(_ complete: @escaping @Sendable (Data?) -> Void) { self.complete = complete }
    }

    /// Reads PRIMARY's bytes for `mime` and calls `completion` once, possibly on a worker thread
    /// (`ReadPrimaryFormat`). Plain-text MIME names read PRIMARY's text with the services' text
    /// fallbacks (UTF8_STRING, `text/plain`, legacy STRING).
    static func readPrimarySelectionFormat(_ mime: String, _ completion: @escaping @Sendable (Data?) -> Void) {
        if LinuxSelectionWorker.workerWrites {
            LinuxSelectionWorker.readPrimaryAsync(mime, completion: completion)
            return
        }
        if ClipboardMIME.isPlainText(mime) {
            readPrimarySelection { text in completion(text.flatMap { $0.isEmpty ? nil : Data($0.utf8) }) }
            return
        }
        let pending = Unmanaged.passRetained(PrimaryFormatRead { data in
            if let data { completion(data) }
            else { LinuxSelectionWorker.readMissingPrimary(mime, completion: completion) }
        })
        rune_linux_primary_read_format(mime, { context, bytes, count in
            guard let context else { return }
            let request = Unmanaged<PrimaryFormatRead>.fromOpaque(context).takeRetainedValue()
            request.complete(bytes.map { Data(bytes: $0, count: count) })
        }, pending.toOpaque())
    }
    #endif
}
#endif
