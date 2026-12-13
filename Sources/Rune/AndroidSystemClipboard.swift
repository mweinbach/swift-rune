#if os(Android)
import Foundation
import CRuneAndroid

/// Android's process clipboard. Ownership is process-wide, while page-local
/// subscriptions remain attached to the same app runtime as on desktop.
final class AndroidSystemClipboard: AndroidClipboardBackend {
    static let shared = AndroidSystemClipboard()

    func revision() -> UInt64? { UInt64(exactly: rune_android_clipboard_revision()) }

    func write(_ copy: AndroidClipboardWrite) -> Result<Void, AndroidClipboardError> {
        switch AndroidClipboard.prepareForm(copy) {
        case .failure(let error): return .failure(error)
        case .success(let form):
            return write(form) != nil ? .success(()) : .failure(AndroidClipboardError("Android refused the clipboard write"))
        }
    }

    func replace(_ value: RichClipboardPayload) -> Int? {
        var content = value.content
        content.image = value.image
        content.files = value.files
        let copy = AndroidClipboardWrite(content: content, isSecret: value.isConcealed)
        guard case .success(let form) = AndroidClipboard.prepareForm(copy) else { return nil }
        return write(form)
    }

    // Avoid JNI modified UTF-8. A string may contain emoji or an embedded NUL.
    private func write(_ form: AndroidClipboardForm) -> Int? {
        let kind: RuneAndroidClipboardKind
        let text: Data
        let payload: Data
        switch form {
        case .secret(let value):
            kind = RUNE_ANDROID_CLIP_SECRET
            text = Data(value.utf8)
            payload = Data()
        case .text(let value):
            kind = RUNE_ANDROID_CLIP_TEXT
            text = Data(value.utf8)
            payload = Data()
        case let .html(plain, html):
            kind = RUNE_ANDROID_CLIP_HTML
            text = Data(plain.utf8)
            payload = Data(html.utf8)
        case .image(let png):
            kind = RUNE_ANDROID_CLIP_IMAGE
            text = Data()
            payload = png
        }
        guard let n = Int32(exactly: text.count), let m = Int32(exactly: payload.count) else { return nil }
        let revision = text.withUnsafeBytes { plain in
            payload.withUnsafeBytes { rich in
                rune_android_clipboard_write(Int32(kind.rawValue), plain.bindMemory(to: UInt8.self).baseAddress, n,
                                             rich.bindMemory(to: UInt8.self).baseAddress, m)
            }
        }
        return revision >= 0 ? Int(exactly: revision) : nil
    }

    func clear() -> Result<Void, AndroidClipboardError> {
        clear(expected: nil) ? .success(()) : .failure(AndroidClipboardError("Android refused the clipboard clear"))
    }

    func clear(expected: Int?) -> Bool {
        rune_android_clipboard_clear(expected.map(Int64.init) ?? -1) >= 0
    }

    func readText() -> String? { read(mode: 0, sanitizeHTML: false)?.content.text }
    func readContent(all: Bool) -> ClipboardContent? { read(mode: all ? 2 : 1, sanitizeHTML: false)?.content }

    func read(mode: Int32 = 2, sanitizeHTML: Bool) -> RichClipboardPayload? {
        var snapshot = RuneAndroidClipboardSnapshot()
        guard rune_android_clipboard_read(mode, &snapshot) != 0 else { return nil }
        defer { rune_android_clipboard_release(&snapshot) }
        func string(_ field: RuneAndroidClipboardBytes) -> String? {
            field.bytes.map { String(decoding: UnsafeBufferPointer(start: $0, count: Int(field.count)), as: UTF8.self) }
        }
        let png = snapshot.png.bytes.map { Data(bytes: $0, count: Int(snapshot.png.count)) }
        guard var content = AndroidClipboard.assembleContent(text: string(snapshot.text), html: string(snapshot.html),
                                                             png: png) else { return nil }
        if sanitizeHTML { content.html = content.html.map(RichClipboardPayload.sanitizeHTML) }
        return RichClipboardPayload(content: content, isConcealed: snapshot.concealed != 0)
    }
}
#endif
