import Foundation

/// The native source publishes text through CF_UNICODETEXT and paths through
/// CF_HDROP. Other formats are registered by name on the same IDataObject.
struct WindowsDragFormats: Sendable {
    private(set) var text: String?
    private(set) var registered: [(name: String, bytes: Data)] = []

    init(_ item: DragItem) {
        text = item.text
        var hasHTML = false
        var hasRTF = false
        var hasPNG = item.pngData != nil
        let url = item.nativeWebURL
        if let url, let wide = WindowsClipboardURL.encodeUnicode(url) {
            registered.append((WindowsClipboardURL.unicode, wide))
            if let ascii = WindowsClipboardURL.encodeASCII(url) {
                registered.append((WindowsClipboardURL.ansi, ascii))
            }
        }

        for (mime, bytes) in item.customData.prefix(DragItem.maxCustomDataEntries)
            where DragItem.isValidMime(mime) && bytes.count <= DragItem.maxCustomDataBytes {
            switch ClipboardMIME.nativeType(mime) {
            case ClipboardMIME.textUTF8:
                guard text == nil, let value = String(data: bytes, encoding: .utf8) else { continue }
                text = value
            case ClipboardMIME.html:
                guard !hasHTML, let packed = Self.encodeHTML(bytes) else { continue }
                registered.append(("HTML Format", packed))
                hasHTML = true
            case ClipboardMIME.rtf:
                guard !hasRTF, !bytes.isEmpty else { continue }
                registered.append(("Rich Text Format", bytes))
                hasRTF = true
            case ClipboardMIME.png:
                guard !hasPNG, !bytes.isEmpty else { continue }
                registered.append(("PNG", bytes))
                hasPNG = true
            default:
                registered.append((mime, bytes))
            }
        }
        if text == nil { text = url }
    }

    /// Windows accepts only concrete operations. An ask-only offer cannot
    /// silently grant permission to copy.
    static func effects(_ item: DragItem) -> UInt32 {
        UInt32(item.operations.intersection([.copy, .move, .link]).rawValue)
    }

    static func encodeHTML(_ bytes: Data) -> Data? {
        var fragment = bytes[...]
        while fragment.last == 0 { fragment = fragment.dropLast() }
        guard let html = String(data: fragment, encoding: .utf8) else { return nil }
        var payload = ClipboardHTMLSanitizer.packCFHTML(html)
        payload.append(0)
        return payload
    }
}
