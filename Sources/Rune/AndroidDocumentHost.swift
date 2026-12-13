import Foundation
#if os(Android)
import CRuneAndroid
#endif

extension AndroidPicker {
    public static let errNoLauncher = "no Android document picker launcher is registered on RuneView"

    static var platformProvider: ((String) -> any FileHandleProvider)? {
        #if os(Android)
        { AndroidDocumentProvider(uri: $0) }
        #else
        nil
        #endif
    }

    static func isContentDocument(_ uri: String) -> Bool {
        guard !uri.utf8.contains(0), let parts = URLComponents(string: uri),
              parts.scheme == "content", let authority = parts.host, !authority.isEmpty else { return false }
        return true
    }

    static func answer(_ data: Data) -> (UInt64, AndroidPickAnswer)? {
        guard let map = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawID = map["id"] as? String, let id = UInt64(rawID) else { return nil }
        if let error = map["error"] as? String { return (id, .error(error)) }
        guard let docs = map["documents"] as? [[String: String]] else {
            return (id, .error("invalid Android document picker result"))
        }
        var picked: [AndroidPickedDocument] = []
        for item in docs {
            guard let uri = item["uri"], isContentDocument(uri) else {
                return (id, .error("Android document picker returned an invalid content URI"))
            }
            picked.append(AndroidPickedDocument(uri: uri, name: item["name"] ?? ""))
        }
        return (id, picked.isEmpty ? .cancelled : .picked(picked))
    }
}

extension AndroidPickRequest {
    func launchData() throws -> Data {
        var options: [String: Any] = ["mimeType": mimeType, "extraMimeTypes": extraMimeTypes]
        switch action {
        case .create(let name):
            options["fileName"] = name
        case .open(let multiple):
            options["multiple"] = multiple
        }
        return try JSONSerialization.data(withJSONObject: options)
    }
}

/// One outstanding SAF request per page. Never expose a content provider URI
/// as a filesystem path. Retain just the provider in returned handles, so the
/// originating Activity may be destroyed before a worker reads the bytes.
final class AndroidDocumentHost {
    private var current: FileDialogPending?

    func take<State>(_ runtime: Runtime<State>, at now: Double? = nil) -> AndroidPickStep {
        guard !OffscreenScope.dialogsSuppressed else { return .none }
        if let current, current.id == runtime.fileDialog?.id { return .none }
        current = nil
        guard let pending = runtime.takeHostedFileDialog(at: now) else { return .none }
        guard pending.handles, pending.kind != .folder else {
            let reason = pending.kind == .folder ? AndroidPicker.errFolderUnsupported : AndroidPicker.errPathUnsupported
            runtime.answerHostedFileDialog(pending, .failure(FileDialogError(reason)), at: now)
            if pending.legacyOpenFiles { runtime.waker.wake() }
            return .refused
        }
        current = pending
        return .start(AndroidPicker.buildRequest(
            id: pending.id, kind: pending.kind, multiple: pending.multiple, options: pending.options))
    }

    @discardableResult
    func deliver<State>(
        to runtime: Runtime<State>, id: UInt64, answer: AndroidPickAnswer, at now: Double? = nil,
        makeProvider: ((String) -> any FileHandleProvider)? = AndroidPicker.platformProvider
    ) -> Bool {
        guard let pending = current, pending.id == id else { return false }
        current = nil
        guard runtime.fileDialog?.id == id else { return false }
        // Cancellations and refusals need no file service. Embedded non-Android
        // launchers must supply their own provider for a successful pick.
        guard let makeProvider else {
            let value: RuntimeFileDialogResult
            switch answer {
            case .error(let message): value = .failure(FileDialogError(message))
            case .cancelled: value = .success(.handles(nil))
            case .picked(let documents):
                value = documents.isEmpty ? .success(.handles(nil))
                    : .failure(FileDialogError("no Android document provider is registered"))
            }
            runtime.answerHostedFileDialog(pending, value, at: now)
            return true
        }
        let result: RuntimeFileDialogResult
        switch AndroidPicker.resolveAnswer(answer, makeProvider: makeProvider) {
        case .handles(let documents):
            let all = pending.kind == .open && pending.multiple
            result = .success(.handles(all ? documents : documents.map { Array($0.prefix(1)) }))
        case .failure(let error):
            result = .failure(error)
        }
        runtime.answerHostedFileDialog(pending, result, at: now)
        return true
    }

    #if os(Android)
    func launch<State>(from runtime: Runtime<State>, peer: OpaquePointer?) {
        guard case .start(let request) = take(runtime) else { return }
        if !Self.start(request, peer: peer) {
            deliver(to: runtime, id: request.id, answer: .error(AndroidPicker.errNoLauncher))
        }
    }

    static func start(_ request: AndroidPickRequest, peer: OpaquePointer?) -> Bool {
        let data = try? request.launchData()
        let started = data.map { data -> Bool in
            guard let count = Int32(exactly: data.count) else { return false }
            return data.withUnsafeBytes { raw in
                rune_android_document_start(peer, request.id, raw.bindMemory(to: UInt8.self).baseAddress, count) != 0
            }
        }
        return started == true
    }
    #endif
}
