import Foundation
#if canImport(UIKit) && os(iOS)
import UIKit
#endif
#if canImport(UniformTypeIdentifiers) && os(iOS)
import UniformTypeIdentifiers
#endif

// MARK: - iOS document picker results & security-scoped access (`platform/ios/files.rs`, upstream 5d631b188)
//
// Upstream `files.rs` drives `UIDocumentPickerViewController` through objc2 and keeps picked
// URLs' sandbox extensions alive with `startAccessingSecurityScopedResource` /
// `stopAccessingSecurityScopedResource`. The behavior (guard lifetime, outcome building, save
// placeholder export, UTType resolution, presenter lookup) is ported here; the portable parts
// compile and test on macOS, and the UIKit presenter (`IOSDocumentPickerCoordinator`) is gated
// behind `canImport(UIKit) && os(iOS)`.

/// Owns a security-scoped `URL` and calls `stopAccessingSecurityScopedResource` on `deinit` iff
/// `startAccessingSecurityScopedResource` returned `true` (`files::SecurityScopedGuard`).
public final class IOSSecurityScopedGuard: @unchecked Sendable {
    public typealias Start = @Sendable (URL) -> Bool
    public typealias Stop = @Sendable (URL) -> Void

    public let url: URL
    /// The local filesystem path extracted from `url`.
    public let path: String
    /// Whether access was started (and must be stopped on release).
    public let isActive: Bool
    private let stop: Stop

    private init(url: URL, path: String, isActive: Bool, stop: @escaping Stop) {
        self.url = url
        self.path = path
        self.isActive = isActive
        self.stop = stop
    }

    deinit {
        if isActive { stop(url) }
    }

    /// Default `startAccessingSecurityScopedResource` hook (returns `false` off Apple platforms).
    public static let defaultStart: Start = { url in
        #if canImport(Darwin)
        return url.startAccessingSecurityScopedResource()
        #else
        return false
        #endif
    }

    /// Default `stopAccessingSecurityScopedResource` hook.
    public static let defaultStop: Stop = { url in
        #if canImport(Darwin)
        url.stopAccessingSecurityScopedResource()
        #endif
    }

    /// Starts security-scoped access on `url` (when needed) and extracts its local filesystem path
    /// (`SecurityScopedGuard::acquire`). Returns `nil` for non-file URLs or URLs with an empty path,
    /// balancing any started access before returning.
    public static func acquire(
        _ url: URL,
        start: Start = IOSSecurityScopedGuard.defaultStart,
        stop: @escaping Stop = IOSSecurityScopedGuard.defaultStop
    ) -> IOSSecurityScopedGuard? {
        guard url.isFileURL else { return nil }
        let active = start(url)
        let path = url.path
        if path.isEmpty {
            if active { stop(url) }
            return nil
        }
        return IOSSecurityScopedGuard(url: url, path: path, isActive: active, stop: stop)
    }

    /// The display name a `RuneFileHandle` gets for this guard (last path component, or the path).
    public var displayName: String {
        let component = (path as NSString).lastPathComponent
        return (component.isEmpty || component == "/") ? path : component
    }
}

/// `FileHandleProvider` backed by a security-scoped iOS document picker URL
/// (`files::SecurityScopedProvider`). Holding the provider keeps the guard (and thus the sandbox
/// extension) alive for as long as any `RuneFileHandle` clone references it.
public final class IOSSecurityScopedFileHandleProvider: FileHandleProvider, @unchecked Sendable {
    public let scopeGuard: IOSSecurityScopedGuard

    public init(scopeGuard: IOSSecurityScopedGuard) {
        self.scopeGuard = scopeGuard
    }

    #if !os(WASI)
    public func readRange(offset: UInt64, length: Int) throws -> Data {
        let handle = try Foundation.FileHandle(forReadingFrom: URL(fileURLWithPath: scopeGuard.path))
        defer { try? handle.close() }
        return try RuneFileHandle.readFileRange(handle, offset: offset, length: length)
    }
    #endif

    public func readData() throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: scopeGuard.path))
    }

    public func writeData(_ data: Data) throws {
        // `File::create` semantics: create or truncate in place (no atomic rename, which would
        // replace the security-scoped inode with one outside the granted extension).
        try data.write(to: URL(fileURLWithPath: scopeGuard.path))
    }

    /// File size in bytes, if readable (`FileHandleProvider::size`).
    public var size: UInt64? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: scopeGuard.path)
        return (attrs?[.size] as? NSNumber)?.uint64Value
    }
}

/// Pure helpers for turning picker callbacks into outcomes (`platform/ios/files.rs`).
public enum IOSFiles {
    /// Acquires guards for every file URL UIKit handed back, skipping non-file / empty-path URLs
    /// (`extract_security_scoped_urls`).
    public static func acquireGuards(
        _ urls: [URL],
        start: IOSSecurityScopedGuard.Start = IOSSecurityScopedGuard.defaultStart,
        stop: @escaping IOSSecurityScopedGuard.Stop = IOSSecurityScopedGuard.defaultStop
    ) -> [IOSSecurityScopedGuard] {
        urls.compactMap { IOSSecurityScopedGuard.acquire($0, start: start, stop: stop) }
    }

    /// Builds the outcome for picked guards (`files::build_outcome`).
    ///
    /// - Handle requests get `RuneFileHandle`s whose providers own their guards; no guards are
    ///   returned for tracking.
    /// - Path requests get paths, and the guards are returned so the caller can keep them in an
    ///   `IOSSecurityScopeTracker` (the app only receives paths, so something must hold access).
    public static func buildOutcome(
        multiple: Bool,
        handles: Bool,
        guards: [IOSSecurityScopedGuard]
    ) -> (outcome: IOSDialogOutcome, pathGuards: [IOSSecurityScopedGuard]) {
        if guards.isEmpty {
            return (IOSPicker.cancelledOutcome(multiple: multiple, handles: handles), [])
        }
        if handles {
            let fileHandles = guards.map { g in
                RuneFileHandle(
                    name: g.displayName,
                    path: g.path,
                    provider: IOSSecurityScopedFileHandleProvider(scopeGuard: g)
                )
            }
            return (.success(.handles(fileHandles)), [])
        }
        let urls = guards.map { URL(fileURLWithPath: $0.path) }
        return (IOSPicker.pathsOutcome(multiple: multiple, urls: urls), guards)
    }

    private static let seqLock = NSLock()
    nonisolated(unsafe) private static var saveSeq: UInt64 = 1

    /// Creates an empty placeholder file named `suggestedName` inside a fresh temp directory for
    /// `UIDocumentPickerViewController(forExporting:asCopy:)` (`files::create_save_placeholder`).
    public static func createSavePlaceholder(
        suggestedName: String,
        in root: URL = FileManager.default.temporaryDirectory
    ) -> Result<(directory: URL, file: URL), FileDialogError> {
        let seq: UInt64 = seqLock.withLock {
            defer { saveSeq &+= 1 }
            return saveSeq
        }
        let pid = ProcessInfo.processInfo.processIdentifier
        let dir = root.appendingPathComponent("rune-ios-save-\(pid)-\(seq)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return .failure(FileDialogError("failed to prepare iOS save directory: \(error.localizedDescription)"))
        }
        let name = IOSPicker.sanitizeFileName(suggestedName)
        let file = dir.appendingPathComponent(name.isEmpty ? "Untitled" : name, isDirectory: false)
        guard FileManager.default.createFile(atPath: file.path, contents: Data()) else {
            cleanupTempDir(dir)
            return .failure(FileDialogError("failed to prepare iOS save placeholder: could not create \(file.lastPathComponent)"))
        }
        return .success((directory: dir, file: file))
    }

    /// Removes a temporary export directory, ignoring errors (`files::cleanup_temp_dir`).
    public static func cleanupTempDir(_ dir: URL?) {
        guard let dir else { return }
        try? FileManager.default.removeItem(at: dir)
    }
}

#if canImport(UIKit) && os(iOS)

// MARK: - UIKit presenter (`files::present_picker` + `DocumentPickerDelegate` + `ActivePicker`)

/// Resolves `IOSContentTypeSpec`s into `UTType`s, falling back to `public.item` so UIKit never
/// receives an empty array (`files::resolve_ut_types`).
public enum IOSUTTypeResolver {
    public static func resolve(_ specs: [IOSContentTypeSpec]) -> [UTType] {
        var resolved: [UTType] = []
        for spec in specs {
            let type: UTType?
            switch spec {
            case .identifier(let id): type = UTType(id)
            case .fileExtension(let ext): type = UTType(filenameExtension: ext)
            case .mimeType(let mime): type = UTType(mimeType: mime)
            }
            if let type { resolved.append(type) }
        }
        if resolved.isEmpty { resolved.append(.item) }
        return resolved
    }
}

/// Presents `UIDocumentPickerViewController` for claimed `IOSPickRequest`s and turns its delegate
/// callbacks into `IOSDialogOutcome`s, keeping path-based picks' security-scoped access alive in a
/// bounded tracker. One coordinator per hosted Rune view; only one picker is active at a time.
@MainActor
public final class IOSDocumentPickerCoordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    public typealias Completion = @MainActor (IOSPickRequest, IOSDialogOutcome) -> Void

    private struct Active {
        var request: IOSPickRequest
        var picker: UIDocumentPickerViewController
        var tempDir: URL?
        var completion: Completion?
    }

    private var active: Active?
    /// Active security scopes for path-based picks (bounded FIFO, `MAX_ACTIVE_SCOPES`).
    public private(set) var scopes = IOSSecurityScopeTracker<IOSSecurityScopedGuard>()

    public override init() {
        super.init()
    }

    /// Whether a presented picker has not yet delivered its one-shot pick or cancel callback.
    public var isPending: Bool { active?.completion != nil }

    /// The id of the active request, if any.
    public var activeRequestID: UInt64? { active?.request.id }

    /// Walks the responder chain from `view`, falling back to `view.window.rootViewController`,
    /// then advances through already-presented controllers to the topmost presenter
    /// (`files::presenting_view_controller`).
    public static func presentingViewController(for view: UIView) -> UIViewController? {
        var candidate: UIViewController?
        var responder: UIResponder? = view.next
        while let r = responder {
            if let vc = r as? UIViewController { candidate = vc; break }
            responder = r.next
        }
        if candidate == nil { candidate = view.window?.rootViewController }
        guard var top = candidate else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    /// Presents a native document picker for `request` over `view`'s view controller.
    ///
    /// Returns an error outcome (and does not call `completion`) if the picker could not be
    /// presented; the caller must deliver it. Otherwise `completion` runs exactly once on pick,
    /// cancel, or swipe-to-dismiss.
    @discardableResult
    public func present(
        _ request: IOSPickRequest,
        from view: UIView,
        completion: @escaping Completion
    ) -> IOSDialogOutcome? {
        guard let presenter = Self.presentingViewController(for: view) else {
            return IOSPicker.errorOutcome("no iOS view controller available to present document picker")
        }
        return present(request, over: presenter, completion: completion)
    }

    /// Presents a native document picker for `request` over `presenter`.
    @discardableResult
    public func present(
        _ request: IOSPickRequest,
        over presenter: UIViewController,
        completion: @escaping Completion
    ) -> IOSDialogOutcome? {
        if isPending {
            return IOSPicker.errorOutcome(IOSPicker.errAlreadyOpen)
        }
        dismissAndCleanup()

        let picker: UIDocumentPickerViewController
        var tempDir: URL?
        switch request.kind {
        case .open, .folder:
            picker = UIDocumentPickerViewController(
                forOpeningContentTypes: IOSUTTypeResolver.resolve(request.contentTypes),
                asCopy: false
            )
            picker.allowsMultipleSelection = request.multiple
        case .save:
            switch IOSFiles.createSavePlaceholder(suggestedName: request.suggestedName) {
            case .failure(let err):
                return .failure(err)
            case .success(let made):
                picker = UIDocumentPickerViewController(forExporting: [made.file], asCopy: false)
                tempDir = made.directory
            }
        }
        if let dir = request.directory, !dir.path.isEmpty {
            picker.directoryURL = dir
        }
        picker.delegate = self
        picker.presentationController?.delegate = self
        active = Active(request: request, picker: picker, tempDir: tempDir, completion: completion)
        presenter.present(picker, animated: true)
        return nil
    }

    /// Disarms delegate callbacks, removes any temporary export folder, and dismisses the sheet if
    /// it is still presented (`ActivePicker::dismiss_and_cleanup`).
    public func dismissAndCleanup() {
        guard let current = active else { return }
        active = nil
        IOSFiles.cleanupTempDir(current.tempDir)
        if current.picker.presentingViewController != nil {
            current.picker.dismiss(animated: false)
        }
    }

    /// Dismisses any picker and releases every tracked security scope (view teardown).
    public func shutdown() {
        dismissAndCleanup()
        scopes.clear()
    }

    private func takeCallback() -> (IOSPickRequest, Completion)? {
        guard var current = active, let completion = current.completion else { return nil }
        current.completion = nil
        active = current
        IOSFiles.cleanupTempDir(current.tempDir)
        active?.tempDir = nil
        return (current.request, completion)
    }

    private func finishCancelled() {
        guard let (request, completion) = takeCallback() else { return }
        completion(request, IOSPicker.cancelledOutcome(multiple: request.multiple, handles: request.handles))
    }

    // MARK: UIDocumentPickerDelegate

    public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let (request, completion) = takeCallback() else { return }
        let guards = IOSFiles.acquireGuards(urls)
        let built = IOSFiles.buildOutcome(multiple: request.multiple, handles: request.handles, guards: guards)
        for g in built.pathGuards {
            scopes.track(g.path, g)
        }
        completion(request, built.outcome)
    }

    public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finishCancelled()
    }

    // MARK: UIAdaptivePresentationControllerDelegate

    public func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        finishCancelled()
    }

    // MARK: Runtime pump

    /// Claims the next pending runtime file dialog (if no picker is pending), presents it over
    /// `view`, and delivers the answer back into `runtime`, calling `wake` so the host schedules a
    /// frame (`view.rs` file-dialog pump). Returns whether a dialog was claimed.
    @discardableResult
    public func pump<State>(
        _ runtime: Runtime<State>,
        from view: UIView,
        wake: @escaping @MainActor () -> Void = {}
    ) -> Bool {
        guard !isPending, let request = IOSPicker.takePick(runtime) else { return false }
        if let failed = present(request, from: view, completion: { request, outcome in
            IOSPicker.deliver(outcome, for: request, to: runtime)
            wake()
        }) {
            IOSPicker.deliver(failed, for: request, to: runtime)
            wake()
        }
        return true
    }
}

#endif
