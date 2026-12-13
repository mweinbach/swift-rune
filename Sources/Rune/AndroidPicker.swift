import Foundation
#if os(Android)
import CRuneAndroid
#endif

// MARK: - Android Storage Access Framework Document Picker (platform/android/picker.rs + document.rs)

/// Which Android Storage Access Framework intent `RuneView` should launch (`picker::PickAction`).
public enum AndroidPickAction: Equatable, Sendable {
    /// `Intent.ACTION_OPEN_DOCUMENT` (single or multi-select).
    case open(multiple: Bool)
    /// `Intent.ACTION_CREATE_DOCUMENT` with an optional suggested file name (`Intent.EXTRA_TITLE`).
    case create(fileName: String)
}

/// A handle-based file dialog converted into parameters for `dev.rune.RuneView.startDocumentPick`
/// (`picker::PickRequest`).
public struct AndroidPickRequest: Equatable, Sendable {
    public var id: UInt64
    public var action: AndroidPickAction
    /// Primary MIME type passed to `Intent.setType`.
    public var mimeType: String
    /// Additional MIME types passed to `Intent.EXTRA_MIME_TYPES` for multi-filter open requests.
    public var extraMimeTypes: [String]

    public init(
        id: UInt64,
        action: AndroidPickAction,
        mimeType: String,
        extraMimeTypes: [String] = []
    ) {
        self.id = id
        self.action = action
        self.mimeType = mimeType
        self.extraMimeTypes = extraMimeTypes
    }
}

/// Outcome of polling for a pending file dialog on Android (`picker::PickStep`).
public enum AndroidPickStep: Equatable, Sendable {
    /// No new dialog is waiting to be shown (either none is open or one is already showing).
    case none
    /// A path-based or folder dialog was refused with an error; schedule another frame to run its
    /// callback.
    case refused
    /// A handle-based open or save dialog was claimed and should be launched by `RuneView`.
    case start(AndroidPickRequest)
}

/// One picked document reported back by `RuneView` (`picker::PickedDocument`).
public struct AndroidPickedDocument: Equatable, Sendable {
    public var uri: String
    public var name: String

    public init(uri: String, name: String) {
        self.uri = uri
        self.name = name
    }
}

/// Raw outcome reported back by `RuneView` for a pending `AndroidPickRequest` (`picker::PickAnswer`).
public enum AndroidPickAnswer: Equatable, Sendable {
    /// User chose one or more documents (or created one to save).
    case picked([AndroidPickedDocument])
    /// User cancelled the picker.
    case cancelled
    /// The picker could not be launched or failed.
    case error(String)
}

/// Outcome delivered back to the caller of a handle-based document pick.
public enum AndroidDocumentPickOutcome: Sendable {
    case handles([RuneFileHandle]?)
    case failure(FileDialogError)
}

/// Storage Access Framework document handle provider (`platform/android/document.rs`).
///
/// On Android, opens fresh detached file descriptors through the application ContentResolver
/// (`"r"` for reads, `"wt"` for truncating writes) so callers can read and rewrite the granted
/// `content://` URI without ever holding a filesystem path. Off-Android, accepts injectable
/// read/write closures for deterministic unit tests.
public final class AndroidDocumentProvider: FileHandleProvider, @unchecked Sendable {
    public let uri: String
    private let readImpl: @Sendable (String) throws -> Data
    private let rangeImpl: @Sendable (String, UInt64, Int) throws -> Data
    private let writeImpl: @Sendable (String, Data) throws -> Void

    public init(
        uri: String,
        read: @escaping @Sendable (String) throws -> Data,
        write: @escaping @Sendable (String, Data) throws -> Void,
        readRange: (@Sendable (String, UInt64, Int) throws -> Data)? = nil
    ) {
        self.uri = uri
        self.readImpl = read
        self.writeImpl = write
        self.rangeImpl = readRange ?? { uri, offset, length in
            guard let start = Int(exactly: offset), length > 0 else { return Data() }
            let bytes = try read(uri)
            guard start < bytes.count else { return Data() }
            return Data(bytes.dropFirst(start).prefix(length))
        }
    }

    #if os(Android)
    private static func openDocument(_ uri: String, mode: String) throws -> FileHandle {
        let fd = uri.withCString { name in
            mode.withCString { rune_android_open_document_fd(name, $0) }
        }
        guard fd >= 0 else {
            throw FileDialogError("failed to open Android document for \(mode == "r" ? "reading" : "writing"): \(uri)")
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    /// Creates a provider backed by ContentResolver. Each operation owns a
    /// fresh descriptor so a range read cannot disturb concurrent readers.
    public convenience init(uri: String) {
        self.init(
            uri: uri,
            read: { try Self.openDocument($0, mode: "r").readToEnd() ?? Data() },
            write: { try Self.openDocument($0, mode: "wt").write(contentsOf: $1) },
            readRange: { uri, offset, length in
                let file = try Self.openDocument(uri, mode: "r")
                return try RuneFileHandle.readFileRange(file, offset: offset, length: length)
            }
        )
    }
    #endif

    public func readData() throws -> Data {
        try readImpl(uri)
    }

    public func readRange(offset: UInt64, length: Int) throws -> Data {
        guard length > 0 else { return Data() }
        return try rangeImpl(uri, offset, length)
    }

    public func writeData(_ data: Data) throws {
        try writeImpl(uri, data)
    }
}

/// Queued file dialog entry tracked by `AndroidDocumentPickCoordinator`.
public struct AndroidPendingFileDialog {
    public let id: UInt64
    public let kind: FileDialogKind
    public let multiple: Bool
    public let handles: Bool
    public let options: FileDialogOptions
    public var claimed: Bool
    public let onAnswer: (AndroidDocumentPickOutcome) -> Void

    public init(
        id: UInt64,
        kind: FileDialogKind,
        multiple: Bool,
        handles: Bool,
        options: FileDialogOptions,
        claimed: Bool = false,
        onAnswer: @escaping (AndroidDocumentPickOutcome) -> Void
    ) {
        self.id = id
        self.kind = kind
        self.multiple = multiple
        self.handles = handles
        self.options = options
        self.claimed = claimed
        self.onAnswer = onAnswer
    }
}

/// Request-ID-fenced coordinator for Android SAF handle-based pickers (`picker::take_pick` +
/// `picker::deliver_pick` + stale-ID fencing).
public final class AndroidDocumentPickCoordinator {
    private var nextId: UInt64 = 1
    private var pending: AndroidPendingFileDialog?

    public init() {}

    public var hasPendingDialog: Bool { pending != nil }
    public var pendingDialogId: UInt64? { pending?.id }

    /// Enqueues a file dialog request. Returns its request ID, or `nil` if one is already open.
    @discardableResult
    public func request(
        kind: FileDialogKind,
        multiple: Bool = false,
        handles: Bool = true,
        options: FileDialogOptions = FileDialogOptions(),
        onAnswer: @escaping (AndroidDocumentPickOutcome) -> Void
    ) -> UInt64? {
        guard pending == nil else { return nil }
        let id = nextId
        nextId &+= 1
        pending = AndroidPendingFileDialog(
            id: id,
            kind: kind,
            multiple: multiple,
            handles: handles,
            options: options,
            claimed: false,
            onAnswer: onAnswer
        )
        return id
    }

    /// Claims the next pending dialog, refusing folder and path-based dialogs immediately and
    /// translating handle-based open/save dialogs into an `AndroidPickRequest` (`picker::take_pick`).
    public func takePick() -> AndroidPickStep {
        guard var current = pending, !current.claimed else {
            return .none
        }
        if current.kind == .folder {
            pending = nil
            current.onAnswer(.failure(FileDialogError(AndroidPicker.errFolderUnsupported)))
            return .refused
        }
        if !current.handles {
            pending = nil
            current.onAnswer(.failure(FileDialogError(AndroidPicker.errPathUnsupported)))
            return .refused
        }
        current.claimed = true
        pending = current
        return .start(AndroidPicker.buildRequest(
            id: current.id,
            kind: current.kind,
            multiple: current.multiple,
            options: current.options
        ))
    }

    /// Delivers a picker outcome for `id`. Ignores stale request IDs that do not match the active
    /// pending dialog (`picker::deliver_pick`).
    @discardableResult
    public func deliverPick(
        id: UInt64,
        answer: AndroidPickAnswer,
        makeProvider: (String) -> any FileHandleProvider
    ) -> Bool {
        guard let current = pending, current.id == id else {
            return false
        }
        pending = nil
        let outcome = AndroidPicker.resolveAnswer(answer, makeProvider: makeProvider)
        current.onAnswer(outcome)
        return true
    }

    /// Cancels any active pending dialog (e.g., when its page closes).
    public func cancel() {
        guard let current = pending else { return }
        pending = nil
        current.onAnswer(.handles(nil))
    }
}

/// Platform-independent Android document picker request/response translation over `RuneFileHandle`
/// (`platform/android/picker.rs`).
public enum AndroidPicker {
    public static let errFolderUnsupported = "folder dialogs are not supported on Android"
    public static let errPathUnsupported =
        "path-based file dialogs are not supported on Android; use pick_file, pick_files, or pick_save_file"

    /// Refuses path-based and folder dialogs queued on a `Runtime<State>` via its `fileDialog`
    /// queue (`Runtime.takeFileDialog` / `Runtime.answerFileDialog`).
    public static func refuseUnsupportedRuntimeDialog<State>(
        in runtime: Runtime<State>
    ) -> Bool {
        guard let pending = runtime.takeFileDialog() else {
            return false
        }
        let message = pending.kind == .folder ? errFolderUnsupported : errPathUnsupported
        runtime.answerFileDialog(pending.id, .failure(FileDialogError(message)))
        return true
    }

    /// Translates an `AndroidPickAnswer` into an `AndroidDocumentPickOutcome`, wrapping each picked
    /// URI in a `RuneFileHandle` backed by `makeProvider`.
    public static func resolveAnswer(
        _ answer: AndroidPickAnswer,
        makeProvider: (String) -> any FileHandleProvider
    ) -> AndroidDocumentPickOutcome {
        switch answer {
        case .cancelled:
            return .handles(nil)
        case .error(let msg):
            return .failure(FileDialogError(msg))
        case .picked(let docs):
            if docs.isEmpty {
                return .handles(nil)
            }
            let handles = docs.map { doc -> RuneFileHandle in
                let name = doc.name.isEmpty ? fallbackDisplayName(doc.uri) : doc.name
                return RuneFileHandle(name: name, path: nil, provider: makeProvider(doc.uri))
            }
            return .handles(handles)
        }
    }

    /// Builds an `AndroidPickRequest` from dialog kind, multiplicity, and options (`picker::build_request`).
    public static func buildRequest(
        id: UInt64,
        kind: FileDialogKind,
        multiple: Bool,
        options: FileDialogOptions
    ) -> AndroidPickRequest {
        let filterPairs = options.filters.map { ($0.name, $0.extensions) }
        switch kind {
        case .save:
            let fileName = options.fileName ?? ""
            let mimeType = createMimeType(fileName: fileName, filters: filterPairs)
            return AndroidPickRequest(
                id: id,
                action: .create(fileName: fileName),
                mimeType: mimeType,
                extraMimeTypes: []
            )
        case .open, .folder:
            let (mimeType, extraMimeTypes) = openMimeTypes(filters: filterPairs)
            return AndroidPickRequest(
                id: id,
                action: .open(multiple: multiple),
                mimeType: mimeType,
                extraMimeTypes: extraMimeTypes
            )
        }
    }

    /// Computes `(primaryType, extraMimeTypes)` for `ACTION_OPEN_DOCUMENT` (`picker::open_mime_types`).
    ///
    /// If no filters are provided, or any filter includes a wildcard or an unrecognized extension,
    /// falls back to `("*/*", [])` so DocumentsUI never greys out valid files.
    public static func openMimeTypes(filters: [(String, [String])]) -> (String, [String]) {
        var mimes: [String] = []
        var anyExtension = false
        for (_, extensions) in filters {
            for raw in extensions {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { continue }
                anyExtension = true
                guard let mime = filterEntryToMime(trimmed) else {
                    return ("*/*", [])
                }
                if mime == "*/*" {
                    return ("*/*", [])
                }
                if !mimes.contains(mime) {
                    mimes.append(mime)
                }
            }
        }
        if !anyExtension || mimes.isEmpty {
            return ("*/*", [])
        } else if mimes.count == 1 {
            return (mimes[0], [])
        } else {
            return ("*/*", mimes)
        }
    }

    /// Computes the concrete MIME type for `ACTION_CREATE_DOCUMENT` (`picker::create_mime_type`):
    /// 1. Extension of `fileName` when recognized.
    /// 2. First concrete MIME type from `filters`.
    /// 3. `"application/octet-stream"`.
    public static func createMimeType(fileName: String, filters: [(String, [String])]) -> String {
        if let dotIdx = fileName.lastIndex(of: ".") {
            let ext = String(fileName[fileName.index(after: dotIdx)...])
            if !ext.isEmpty, let mime = extensionToMime(ext) {
                return mime
            }
        }
        for (_, extensions) in filters {
            for raw in extensions {
                if let mime = filterEntryToMime(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                   !mime.contains("*") {
                    return mime
                }
            }
        }
        return "application/octet-stream"
    }

    private static func filterEntryToMime(_ entry: String) -> String? {
        if entry == "*" || entry == "*.*" || entry == "*/*" {
            return "*/*"
        }
        if let slashIdx = entry.firstIndex(of: "/") {
            let ty = entry[..<slashIdx]
            let sub = entry[entry.index(after: slashIdx)...]
            if !ty.isEmpty && !sub.isEmpty && !entry.contains(where: \.isWhitespace) {
                return entry.lowercased()
            }
        }
        var ext = Substring(entry)
        while ext.first == "*" { ext = ext.dropFirst() }
        while ext.first == "." { ext = ext.dropFirst() }
        if ext.isEmpty || ext == "*" {
            return "*/*"
        }
        return extensionToMime(String(ext))
    }

    /// Maps common file extensions to IANA MIME types recognized by Android DocumentsUI
    /// (`picker::extension_to_mime`).
    public static func extensionToMime(_ ext: String) -> String? {
        var trimmed = Substring(ext.trimmingCharacters(in: .whitespacesAndNewlines))
        while trimmed.first == "." { trimmed = trimmed.dropFirst() }
        let lower = String(trimmed).lowercased()
        switch lower {
        // Text & structured data
        case "txt", "text", "log", "ini", "cfg", "conf", "env": return "text/plain"
        case "md", "markdown": return "text/markdown"
        case "csv": return "text/csv"
        case "tsv": return "text/tab-separated-values"
        case "html", "htm": return "text/html"
        case "css": return "text/css"
        case "js", "mjs", "cjs": return "text/javascript"
        case "ts", "mts", "cts": return "text/typescript"
        case "json", "jsonl": return "application/json"
        case "xml": return "application/xml"
        case "yaml", "yml": return "application/yaml"
        case "toml": return "application/toml"
        case "rtf": return "application/rtf"
        case "ics": return "text/calendar"
        case "vcf": return "text/vcard"
        // Code
        case "rs": return "text/x-rust"
        case "py": return "text/x-python"
        case "c", "h": return "text/x-c"
        case "cc", "cpp", "cxx", "hpp": return "text/x-c++"
        case "java": return "text/x-java-source"
        case "kt", "kts": return "text/x-kotlin"
        case "sh": return "application/x-sh"
        case "sql": return "application/sql"
        // Images
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "bmp": return "image/bmp"
        case "ico": return "image/x-icon"
        case "avif": return "image/avif"
        case "heic": return "image/heic"
        case "heif": return "image/heif"
        case "tif", "tiff": return "image/tiff"
        // Audio
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "ogg", "oga": return "audio/ogg"
        case "opus": return "audio/opus"
        case "flac": return "audio/flac"
        case "aac": return "audio/aac"
        case "m4a": return "audio/mp4"
        case "weba": return "audio/webm"
        // Video
        case "mp4", "m4v": return "video/mp4"
        case "webm": return "video/webm"
        case "mov": return "video/quicktime"
        case "mkv": return "video/x-matroska"
        case "avi": return "video/x-msvideo"
        case "ogv": return "video/ogg"
        // Documents & archives
        case "pdf": return "application/pdf"
        case "doc": return "application/msword"
        case "docx": return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "xls": return "application/vnd.ms-excel"
        case "xlsx": return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        case "ppt": return "application/vnd.ms-powerpoint"
        case "pptx": return "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        case "odt": return "application/vnd.oasis.opendocument.text"
        case "ods": return "application/vnd.oasis.opendocument.spreadsheet"
        case "epub": return "application/epub+zip"
        case "zip": return "application/zip"
        case "gz", "gzip": return "application/gzip"
        case "tar": return "application/x-tar"
        case "7z": return "application/x-7z-compressed"
        case "rar": return "application/vnd.rar"
        // Fonts & binaries
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "wasm": return "application/wasm"
        case "bin": return "application/octet-stream"
        default: return nil
        }
    }

    /// Derives a fallback display name when a document provider returns no `DISPLAY_NAME` column
    /// (`picker::fallback_display_name`).
    public static func fallbackDisplayName(_ uri: String) -> String {
        let withoutQuery: Substring
        if let idx = uri.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            withoutQuery = uri[..<idx]
        } else {
            withoutQuery = Substring(uri)
        }
        let lastSegment: Substring
        if let slashIdx = withoutQuery.lastIndex(of: "/") {
            lastSegment = withoutQuery[withoutQuery.index(after: slashIdx)...]
        } else {
            lastSegment = withoutQuery
        }
        let decoded = percentDecode(String(lastSegment))
        let candidateSub: Substring
        if let sepIdx = decoded.lastIndex(where: { $0 == "/" || $0 == ":" }) {
            candidateSub = decoded[decoded.index(after: sepIdx)...]
        } else {
            candidateSub = Substring(decoded)
        }
        let candidate = candidateSub.trimmingCharacters(in: .whitespacesAndNewlines)
        return candidate.isEmpty ? "document" : candidate
    }

    private static func percentDecode(_ input: String) -> String {
        let bytes = Array(input.utf8)
        func hexDigit(_ b: UInt8) -> UInt8? {
            switch b {
            case 0x30...0x39: return b - 0x30
            case 0x41...0x46: return b - 0x41 + 10
            case 0x61...0x66: return b - 0x61 + 10
            default: return nil
            }
        }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x25, i + 2 < bytes.count,
               let hi = hexDigit(bytes[i + 1]),
               let lo = hexDigit(bytes[i + 2]) {
                out.append((hi << 4) | lo)
                i += 3
            } else {
                out.append(bytes[i])
                i += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}
