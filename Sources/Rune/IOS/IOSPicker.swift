import Foundation

// MARK: - iOS document picker planning (`platform/ios/picker.rs`, upstream 5d631b188)
//
// Platform-independent `UIDocumentPickerViewController` planning: `UTType` / extension / MIME
// filter mapping, save filename sanitization, runtime request/answer translation, and bounded
// security-scoped resource tracking. Kept free of UIKit types so every rule compiles and runs
// unit tests on macOS (and every other host); the UIKit presenter lives in `IOSFiles.swift`.

/// A Uniform Type Identifier request handed to iOS `UTType` constructors (`picker::ContentTypeSpec`).
public enum IOSContentTypeSpec: Equatable, Hashable, Sendable {
    /// Standard or well-known Uniform Type Identifier (`UTType(_ identifier:)`).
    case identifier(String)
    /// Lowercase filename extension without leading dot (`UTType(filenameExtension:)`).
    case fileExtension(String)
    /// Concrete lowercase MIME type (`UTType(mimeType:)`).
    case mimeType(String)
}

/// Which runtime queue a claimed iOS pick came from, so its answer is routed back correctly.
///
/// Upstream has one `RuntimeCore` dialog slot; swift-rune keeps single-URL dialogs
/// (`Tx.openFile` / `saveFile` / `openFolder` -> `Runtime.takeFileDialog`) apart from multi-file
/// `Tx.openFiles` (`Runtime.takeOpenFiles`), each with its own id counter.
public enum IOSPickSource: Equatable, Hashable, Sendable {
    /// `Runtime.takeFileDialog()` / `Runtime.answerFileDialog(_:_:)`.
    case fileDialog
    /// `Runtime.takeOpenFiles()` / `Runtime.resolveOpenFiles(_:result:at:)`.
    case openFiles
    /// A handle-based `FileDialog.pickFile` / `pickFiles` / `pickSaveFile` request driven by the host.
    case handles
}

/// A claimed iOS file dialog ready to be presented by `UIDocumentPickerViewController`
/// (`picker::IosPickRequest`).
public struct IOSPickRequest: Equatable, Sendable {
    public var id: UInt64
    public var source: IOSPickSource
    public var kind: FileDialogKind
    public var multiple: Bool
    public var handles: Bool
    public var contentTypes: [IOSContentTypeSpec]
    public var suggestedName: String
    public var directory: URL?

    public init(
        id: UInt64,
        source: IOSPickSource = .fileDialog,
        kind: FileDialogKind,
        multiple: Bool,
        handles: Bool,
        contentTypes: [IOSContentTypeSpec],
        suggestedName: String,
        directory: URL?
    ) {
        self.id = id
        self.source = source
        self.kind = kind
        self.multiple = multiple
        self.handles = handles
        self.contentTypes = contentTypes
        self.suggestedName = suggestedName
        self.directory = directory
    }
}

/// Answer for a claimed pick (`file_dialog::DialogAnswer`).
public enum IOSDialogAnswer: Sendable, Equatable {
    case single(URL?)
    case many([URL]?)
    case handles([RuneFileHandle]?)

    public static func == (lhs: IOSDialogAnswer, rhs: IOSDialogAnswer) -> Bool {
        switch (lhs, rhs) {
        case (.single(let a), .single(let b)): return a == b
        case (.many(let a), .many(let b)): return a == b
        case (.handles(let a), .handles(let b)):
            switch (a, b) {
            case (nil, nil): return true
            case (let x?, let y?):
                return x.count == y.count && zip(x, y).allSatisfy { $0.name == $1.name && $0.path == $1.path }
            default: return false
            }
        default: return false
        }
    }
}

/// Outcome delivered for a claimed pick (`file_dialog::DialogOutcome`).
public typealias IOSDialogOutcome = Result<IOSDialogAnswer, FileDialogError>

/// Pure iOS document picker planning helpers (`platform/ios/picker.rs`).
public enum IOSPicker {
    /// Maximum number of path-based security-scoped URLs kept active simultaneously on one view
    /// (`MAX_ACTIVE_SCOPES`). When exceeded, the oldest entry is evicted so its
    /// `stopAccessingSecurityScopedResource` runs.
    public static let maxActiveScopes = 64

    /// The error used when a second dialog is requested while one is already claimed.
    public static let errAlreadyOpen = "a file dialog is already open"

    // MARK: Filter classification (`file_dialog/filter.rs`)

    /// One normalized entry from a `FileDialogOptions.filters` list (`filter::FilterPattern`).
    public enum FilterPattern: Equatable, Sendable {
        /// Matches any file (`"*"`, `"*.*"`, `"*/*"`).
        case wildcard
        /// A validated lowercase MIME type or media range without parameters (`"image/*"`, `"image/png"`).
        case mime(String)
        /// A file extension stripped of leading wildcards and dots (`"png"`).
        case fileExtension(String)
    }

    /// Parses one raw filter entry (`filter::parse_filter_pattern`), returning `nil` for empty
    /// entries, entries containing interior NULs, or malformed slash strings that are not valid MIME
    /// patterns.
    public static func parseFilterPattern(_ raw: String) -> FilterPattern? {
        if raw.unicodeScalars.contains("\0") { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if trimmed == "*" || trimmed == "*.*" || trimmed == "*/*" { return .wildcard }
        if trimmed.contains("/") {
            return parseMimePattern(trimmed).map(FilterPattern.mime)
        }
        var ext = Substring(trimmed)
        while ext.first == "*" { ext = ext.dropFirst() }
        while ext.first == "." { ext = ext.dropFirst() }
        let cleaned = String(ext).trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "*" { return .wildcard }
        return .fileExtension(cleaned)
    }

    private static func parseMimePattern(_ trimmed: String) -> String? {
        guard let slash = trimmed.firstIndex(of: "/") else { return nil }
        let ty = trimmed[..<slash]
        let sub = trimmed[trimmed.index(after: slash)...]
        if ty.isEmpty || sub.isEmpty || ty == "*" || sub.contains("/") { return nil }
        func isToken(_ s: Substring) -> Bool {
            s.utf8.allSatisfy { b in
                (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
                    || "!#$%&'+-.^_`|~".utf8.contains(b)
            }
        }
        if !isToken(ty) || (sub != "*" && !isToken(sub)) { return nil }
        return asciiLowercased(trimmed)
    }

    private static func asciiLowercased(_ s: String) -> String {
        String(decoding: s.utf8.map { ($0 >= 0x41 && $0 <= 0x5A) ? $0 + 32 : $0 }, as: UTF8.self)
    }

    // MARK: Requests

    /// Builds an `IOSPickRequest` from raw dialog parameters (`picker::build_request`).
    public static func buildRequest(
        id: UInt64,
        source: IOSPickSource = .fileDialog,
        kind: FileDialogKind,
        multiple: Bool,
        handles: Bool,
        options: FileDialogOptions
    ) -> IOSPickRequest {
        IOSPickRequest(
            id: id,
            source: source,
            kind: kind,
            multiple: multiple && kind == .open,
            handles: handles,
            contentTypes: contentTypes(for: kind, filters: options.filters),
            suggestedName: kind == .save ? suggestedSaveFileName(options) : "",
            directory: options.directory
        )
    }

    /// Claims the next pending file dialog from `runtime`, if any (`picker::take_pick`).
    ///
    /// Single-URL dialogs (`Runtime.takeFileDialog`) are claimed first, then multi-file
    /// `Tx.openFiles` requests. Only one dialog can be presented at a time (upstream keeps a single
    /// dialog slot), so any extra queued `openFiles` requests drained alongside the claimed one are
    /// refused with `errAlreadyOpen`. Hosts should only call this while no picker is pending.
    public static func takePick<State>(_ runtime: Runtime<State>, at now: Double? = nil) -> IOSPickRequest? {
        if let pending = runtime.takeFileDialog() {
            return buildRequest(
                id: pending.id,
                source: .fileDialog,
                kind: pending.kind,
                multiple: pending.options.allowsMultipleSelection,
                handles: false,
                options: pending.options
            )
        }
        let queued = runtime.takeOpenFiles()
        guard let first = queued.first else { return nil }
        for extra in queued.dropFirst() {
            runtime.resolveOpenFiles(extra.id, result: .failure(FileDialogError(errAlreadyOpen)), at: now)
        }
        return buildRequest(
            id: first.id,
            source: .openFiles,
            kind: .open,
            multiple: true,
            handles: false,
            options: first.options
        )
    }

    /// Delivers `outcome` for `request` back into `runtime`, routed by `request.source`.
    ///
    /// Single-URL answers arrive through `Runtime.answerFileDialog` (delivered on the next frame,
    /// stale ids ignored); multi-file answers through `Runtime.resolveOpenFiles` (delivered now).
    /// Returns whether a callback was found (always `true` for `.fileDialog`, whose stale ids are
    /// silently ignored by the runtime).
    @discardableResult
    public static func deliver<State>(
        _ outcome: IOSDialogOutcome,
        for request: IOSPickRequest,
        to runtime: Runtime<State>,
        at now: Double? = nil
    ) -> Bool {
        switch request.source {
        case .fileDialog, .handles:
            runtime.answerFileDialog(request.id, singleResult(outcome))
            return true
        case .openFiles:
            return runtime.resolveOpenFiles(request.id, result: filesResult(outcome), at: now)
        }
    }

    /// Collapses an outcome to the runtime's single-URL `FileDialogResult`.
    public static func singleResult(_ outcome: IOSDialogOutcome) -> FileDialogResult {
        switch outcome {
        case .failure(let err): return .failure(err)
        case .success(.single(let url)): return .success(url)
        case .success(.many(let urls)): return .success(urls?.first)
        case .success(.handles(let handles)):
            return .success(handles?.first?.path.map { URL(fileURLWithPath: $0) })
        }
    }

    /// Converts an outcome to the runtime's multi-file `FileDialogFilesResult` (paths).
    public static func filesResult(_ outcome: IOSDialogOutcome) -> FileDialogFilesResult {
        switch outcome {
        case .failure(let err): return .failure(err)
        case .success(.single(let url)): return .success(url.map { [$0.path] })
        case .success(.many(let urls)): return .success(urls?.map(\.path))
        case .success(.handles(let handles)):
            guard let handles else { return .success(nil) }
            return .success(handles.compactMap(\.path))
        }
    }

    /// Converts an outcome to the handle-based `FileHandlesResult` used by `FileDialog.pickFile(s)`.
    public static func handlesResult(_ outcome: IOSDialogOutcome) -> FileHandlesResult {
        switch outcome {
        case .failure(let err): return .failure(err)
        case .success(.handles(let handles)): return .success(handles)
        case .success(.single(let url)): return .success(url.map { [RuneFileHandle.fromPath($0)] })
        case .success(.many(let urls)): return .success(urls.map { $0.map { RuneFileHandle.fromPath($0) } })
        }
    }

    // MARK: Content types

    /// Maps `kind` and `filters` into deduplicated content type specs for
    /// `UIDocumentPickerViewController(forOpeningContentTypes:asCopy:)` (`picker::content_types_for`).
    ///
    /// - `.folder` always resolves to `["public.folder"]`.
    /// - `.save` returns an empty list (Save exports a placeholder URL via `forExporting:asCopy:`).
    /// - `.open` maps wildcards to `["public.item"]`, MIME media ranges to their canonical Apple
    ///   UTIs, known extensions / MIME types to canonical UTIs so equivalent entries deduplicate
    ///   (`jpg`/`jpeg`/`image/jpeg` -> `public.jpeg`), and preserves custom extensions / MIME types for
    ///   dynamic `UTType` resolution. Empty or all-invalid filters fall back to `["public.item"]` so
    ///   UIKit never receives an empty array.
    public static func contentTypes(for kind: FileDialogKind, filters: [FileDialogFilter]) -> [IOSContentTypeSpec] {
        switch kind {
        case .folder:
            return [.identifier("public.folder")]
        case .save:
            return []
        case .open:
            var specs: [IOSContentTypeSpec] = []
            for filter in filters {
                for raw in filter.extensions {
                    guard let pattern = parseFilterPattern(raw) else { continue }
                    let spec: IOSContentTypeSpec
                    switch pattern {
                    case .wildcard:
                        return [.identifier("public.item")]
                    case .mime(let mime):
                        if let uti = mimeRangeToUTI(mime) {
                            if uti == "public.item" { return [.identifier("public.item")] }
                            spec = .identifier(uti)
                        } else if let uti = mimeToUTI(mime) {
                            spec = .identifier(uti)
                        } else {
                            spec = .mimeType(mime)
                        }
                    case .fileExtension(let ext):
                        let lower = asciiLowercased(ext)
                        if let uti = extensionToUTI(lower) {
                            spec = .identifier(uti)
                        } else {
                            spec = .fileExtension(lower)
                        }
                    }
                    if !specs.contains(spec) { specs.append(spec) }
                }
            }
            return specs.isEmpty ? [.identifier("public.item")] : specs
        }
    }

    /// Convenience overload accepting upstream-style `(name, entries)` filter tuples.
    public static func contentTypes(for kind: FileDialogKind, filters: [(String, [String])]) -> [IOSContentTypeSpec] {
        contentTypes(for: kind, filters: filters.map { FileDialogFilter(name: $0.0, extensions: $0.1) })
    }

    // MARK: Save names

    /// Produces a safe single-component filename for iOS Save export placeholder files
    /// (`picker::suggested_save_file_name`).
    ///
    /// Strips directory components, path separators, control characters, and leading dots; falls
    /// back to `"Untitled"` (appending the first concrete filter extension when available).
    public static func suggestedSaveFileName(_ options: FileDialogOptions) -> String {
        if let raw = options.fileName {
            let cleaned = sanitizeFileName(raw)
            if !cleaned.isEmpty { return cleaned }
        }
        if let ext = firstFilterExtension(options.filters) {
            return "Untitled.\(ext)"
        }
        return "Untitled"
    }

    /// Sanitizes a raw user/app-supplied filename into a single safe path component.
    public static func sanitizeFileName(_ raw: String) -> String {
        // Take only the last path segment if a path was supplied.
        let tail: Substring
        if let sep = raw.lastIndex(where: { $0 == "/" || $0 == "\\" }) {
            tail = raw[raw.index(after: sep)...]
        } else {
            tail = Substring(raw)
        }
        var filtered = String.UnicodeScalarView()
        for scalar in tail.unicodeScalars {
            if scalar.properties.generalCategory == .control { continue }
            if scalar == "/" || scalar == "\\" || scalar == ":" { continue }
            filtered.append(scalar)
        }
        var trimmed = Substring(String(filtered).trimmingCharacters(in: .whitespacesAndNewlines))
        while trimmed.first == "." { trimmed = trimmed.dropFirst() }
        let result = String(trimmed).trimmingCharacters(in: .whitespacesAndNewlines)
        if result.isEmpty || result == "." || result == ".." { return "" }
        return result
    }

    private static func firstFilterExtension(_ filters: [FileDialogFilter]) -> String? {
        for filter in filters {
            for raw in filter.extensions {
                if case .fileExtension(let ext)? = parseFilterPattern(raw) {
                    let lower = asciiLowercased(ext)
                    if lower.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") }) {
                        return lower
                    }
                }
            }
        }
        return nil
    }

    // MARK: UTI tables

    /// Maps a MIME media range (`image/*`) to its Apple UTI; unknown ranges widen to `public.item`.
    public static func mimeRangeToUTI(_ mime: String) -> String? {
        guard mime.hasSuffix("/*") else { return nil }
        switch mime.dropLast(2) {
        case "image": return "public.image"
        case "audio": return "public.audio"
        case "video": return "public.movie"
        case "text": return "public.text"
        case "font": return "public.font"
        case "model": return "public.3d-content"
        case "application": return "public.data"
        default: return "public.item"
        }
    }

    /// Maps a concrete MIME type to its canonical Apple UTI.
    public static func mimeToUTI(_ mime: String) -> String? {
        switch mime {
        // Text & structured data
        case "text/plain": return "public.plain-text"
        case "text/html": return "public.html"
        case "text/xml", "application/xml": return "public.xml"
        case "text/csv": return "public.comma-separated-values-text"
        case "text/tab-separated-values": return "public.tab-separated-values-text"
        case "text/markdown": return "net.daringfireball.markdown"
        case "application/json": return "public.json"
        case "application/yaml", "text/yaml": return "public.yaml"
        case "application/rtf", "text/rtf": return "public.rtf"
        case "text/javascript", "application/javascript": return "com.netscape.javascript-source"
        case "text/calendar": return "com.apple.ical.ics"
        case "text/vcard": return "public.vcard"
        // Images
        case "image/png": return "public.png"
        case "image/jpeg": return "public.jpeg"
        case "image/gif": return "com.compuserve.gif"
        case "image/webp": return "org.webmproject.webp"
        case "image/svg+xml": return "public.svg-image"
        case "image/tiff": return "public.tiff"
        case "image/bmp": return "com.microsoft.bmp"
        case "image/x-icon": return "com.microsoft.ico"
        case "image/heic": return "public.heic"
        case "image/heif": return "public.heif"
        case "image/avif": return "public.avif"
        // Audio
        case "audio/mpeg": return "public.mp3"
        case "audio/wav": return "com.microsoft.waveform-audio"
        case "audio/aiff": return "public.aiff-audio"
        case "audio/aac": return "public.aac-audio"
        case "audio/mp4": return "public.mpeg-4-audio"
        case "audio/midi": return "public.midi-audio"
        // Video
        case "video/mp4": return "public.mpeg-4"
        case "video/quicktime": return "com.apple.quicktime-movie"
        case "video/x-msvideo": return "public.avi"
        // Documents & archives
        case "application/pdf": return "com.adobe.pdf"
        case "application/zip": return "public.zip-archive"
        case "application/gzip": return "org.gnu.gnu-zip-archive"
        case "application/x-tar": return "public.tar-archive"
        case "application/epub+zip": return "org.idpf.epub-container"
        case "application/octet-stream": return "public.data"
        default: return nil
        }
    }

    /// Maps a lowercase filename extension to its canonical Apple UTI.
    public static func extensionToUTI(_ ext: String) -> String? {
        switch ext {
        // Text & structured data
        case "txt", "text": return "public.plain-text"
        case "html", "htm": return "public.html"
        case "xml": return "public.xml"
        case "csv": return "public.comma-separated-values-text"
        case "tsv": return "public.tab-separated-values-text"
        case "md", "markdown": return "net.daringfireball.markdown"
        case "json": return "public.json"
        case "yaml", "yml": return "public.yaml"
        case "rtf": return "public.rtf"
        case "js", "mjs", "cjs": return "com.netscape.javascript-source"
        case "ics": return "com.apple.ical.ics"
        case "vcf": return "public.vcard"
        // Images
        case "png": return "public.png"
        case "jpg", "jpeg": return "public.jpeg"
        case "gif": return "com.compuserve.gif"
        case "webp": return "org.webmproject.webp"
        case "svg": return "public.svg-image"
        case "tif", "tiff": return "public.tiff"
        case "bmp": return "com.microsoft.bmp"
        case "ico": return "com.microsoft.ico"
        case "heic": return "public.heic"
        case "heif": return "public.heif"
        case "avif": return "public.avif"
        // Audio
        case "mp3": return "public.mp3"
        case "wav": return "com.microsoft.waveform-audio"
        case "aif", "aiff": return "public.aiff-audio"
        case "aac": return "public.aac-audio"
        case "m4a": return "public.mpeg-4-audio"
        case "mid", "midi": return "public.midi-audio"
        // Video
        case "mp4", "m4v": return "public.mpeg-4"
        case "mov": return "com.apple.quicktime-movie"
        case "avi": return "public.avi"
        // Documents & archives
        case "pdf": return "com.adobe.pdf"
        case "zip": return "public.zip-archive"
        case "gz", "gzip": return "org.gnu.gnu-zip-archive"
        case "tar": return "public.tar-archive"
        case "epub": return "org.idpf.epub-container"
        default: return nil
        }
    }

    // MARK: Outcomes

    /// Converts picked URLs into the matching outcome for a path-based request (`picker::paths_outcome`).
    public static func pathsOutcome(multiple: Bool, urls: [URL]?) -> IOSDialogOutcome {
        guard let urls, let first = urls.first else {
            return .success(multiple ? .many(nil) : .single(nil))
        }
        return .success(multiple ? .many(urls) : .single(first))
    }

    /// Builds an error outcome (`picker::error_outcome`).
    public static func errorOutcome(_ message: String) -> IOSDialogOutcome {
        .failure(FileDialogError(message))
    }

    /// The outcome delivered when the user cancels or swipes the picker away.
    public static func cancelledOutcome(multiple: Bool, handles: Bool) -> IOSDialogOutcome {
        handles ? .success(.handles(nil)) : pathsOutcome(multiple: multiple, urls: nil)
    }
}

// MARK: - Bounded security-scope tracking (`picker::SecurityScopeTracker`)

/// Bounded FIFO registry holding active security-scoped resource guards for path-based file
/// dialogs (`open_file`, `open_files`, `open_folder`, `save_file`).
///
/// - Deduplicates repeated picks of the same path by moving the existing entry to the back and
///   dropping the redundant new guard (so `startAccessingSecurityScopedResource` and
///   `stopAccessingSecurityScopedResource` stay strictly 1:1).
/// - Evicts and drops the oldest entry once `capacity` is exceeded so long-running sessions never
///   exhaust iOS's per-process kernel sandbox extension limit.
///
/// `Guard` is typically `IOSSecurityScopedGuard`, whose `deinit` stops access, so releasing an
/// entry from this tracker is what revokes the sandbox extension.
public struct IOSSecurityScopeTracker<Guard> {
    public let capacity: Int
    private var entries: [(path: String, guard: Guard)] = []

    public init(capacity: Int = IOSPicker.maxActiveScopes) {
        self.capacity = max(capacity, 1)
    }

    /// Registers `scopeGuard` for `path`. If `path` is already tracked, refreshes its recency and
    /// drops the duplicate guard; otherwise appends it and drops the oldest entry if over capacity.
    public mutating func track(_ path: String, _ scopeGuard: Guard) {
        if let pos = entries.firstIndex(where: { $0.path == path }) {
            let existing = entries.remove(at: pos)
            entries.append(existing)
            return // `scopeGuard` is released here.
        }
        if entries.count >= capacity {
            entries.removeFirst()
        }
        entries.append((path: path, guard: scopeGuard))
    }

    /// Whether `path` currently has an active guard tracked.
    public func contains(_ path: String) -> Bool {
        entries.contains { $0.path == path }
    }

    /// Tracked paths, oldest first.
    public var paths: [String] { entries.map(\.path) }

    /// Number of currently tracked guards.
    public var count: Int { entries.count }

    public var isEmpty: Bool { entries.isEmpty }

    /// Drops all tracked guards (for example on view shutdown).
    public mutating func clear() {
        entries.removeAll()
    }
}

extension IOSSecurityScopeTracker: Sendable where Guard: Sendable {}
