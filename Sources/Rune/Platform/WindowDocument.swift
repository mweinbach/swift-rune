import Foundation
#if os(macOS)
import AppKit
#endif

/// The title supplied by an app remains the fallback while a document
/// supplies the visible title. Reapply both when a new native window mounts.
@MainActor
final class WindowDocument {
    struct Changes: Equatable {
        var title: String?
        /// An explicit nil path clears the proxy icon. An absent change leaves it alone.
        var represented: String??
        var edited: Bool?
    }

    private let titleFromFile: Bool
    private var fallback: String
    private var title: String
    private var represented: String?
    private var edited: Bool?
    private weak var attached: AnyObject?

    init(title: String, options: MacWindowOptions) {
        titleFromFile = options.titleFromFile == true
        fallback = title
        let path = normalizeRepresentedFile(options.representedFile)
        self.title = titleFromFile ? representedFileTitle(path) ?? title : title
        represented = path
        edited = options.documentEdited
    }

    private static func path(_ url: URL) -> String? {
        guard url.isFileURL, let path = normalizeRepresentedFile(url.path) else { return nil }
        // Foundation's path accessor strips the trailing slash. Preserve
        // the caller's directory hint without consulting the filesystem.
        return url.hasDirectoryPath && !path.hasSuffix("/") ? path + "/" : path
    }

    func changes(target: AnyObject, requestedTitle: String?, file: URL??, dirty: Bool?) -> Changes {
        let initial = attached !== target
        attached = target
        let oldTitle = title, oldFile = represented, oldEdited = edited
        if let requestedTitle, requestedTitle != fallback {
            fallback = requestedTitle
            title = requestedTitle
        }
        if let file {
            represented = file.flatMap(Self.path)
            if titleFromFile && (initial || oldFile != represented) {
                title = representedFileTitle(represented) ?? fallback
            }
        }
        if let dirty { edited = dirty }
        return Changes(
            title: initial || oldTitle != title ? title : nil,
            represented: initial || oldFile != represented ? .some(represented) : nil,
            edited: initial || oldEdited != edited ? edited : nil
        )
    }
}

#if os(macOS)
extension Runtime {
    @MainActor
    func attachDocument(_ options: MacWindowOptions, title: String, to window: NSWindow) {
        // An earlier setup transaction takes priority over launch options,
        // and a recreated window receives the latest applied values too.
        sync2921.representedFile.seed(normalizeRepresentedFile(options.representedFile).map {
            URL(fileURLWithPath: $0, isDirectory: representedPathIsDir($0))
        })
        sync2921.documentEdited.seed(options.documentEdited ?? false)
        if sync2921.windowDocument == nil {
            sync2921.windowDocument = WindowDocument(title: title, options: options)
        }
        syncDocument(on: window, initial: true)
        sync2921.representedFile.markApplied()
        sync2921.documentEdited.markApplied()
    }

    @MainActor
    func syncDocument(on window: NSWindow, initial: Bool = false) {
        guard let document = sync2921.windowDocument else {
            if let title = windowTitle, window.title != title { window.title = title }
            return
        }
        let update = document.changes(
            target: window, requestedTitle: windowTitle,
            file: initial ? sync2921.representedFile.current : takeRepresentedFile(),
            dirty: initial ? sync2921.documentEdited.current : takeDocumentEdited())
        if let path = update.represented { MacOSDocumentBridge.setRepresentedFile(path, on: window) }
        if let title = update.title, window.title != title { window.title = title }
        if let edited = update.edited, window.isDocumentEdited != edited {
            MacOSDocumentBridge.setDocumentEdited(edited, on: window)
        }
    }
}
#endif
