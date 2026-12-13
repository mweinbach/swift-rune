import Foundation
import RuneMotion

#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

// MARK: - Cross-Platform Testable Drop Naming & Drag-Out Helpers

/// Pure path/extension helpers for macOS drop pasteboard temp extraction and hover stand-ins
/// (`platform/macos/drop.rs`).
public enum DropTempNaming {
    public static let imageTypeExtensions: [(uti: String, ext: String, needsPNGConversion: Bool)] = [
        ("public.png", "png", false),
        ("public.jpeg", "jpg", false),
        ("com.compuserve.gif", "gif", false),
        ("org.webmproject.webp", "webp", false),
        ("public.heic", "heic", false),
        ("public.tiff", "png", true),
    ]

    public static func imageExtension(forUTI uti: String) -> (ext: String, needsPNGConversion: Bool)? {
        let lower = uti.lowercased()
        for entry in imageTypeExtensions where entry.uti == lower {
            return (entry.ext, entry.needsPNGConversion)
        }
        return nil
    }

    /// Generates an unused file name (`stem.ext`, `stem-2.ext`, `stem-3.ext`, ...).
    public static func freeName(stem: String, ext: String, existing: Set<String>) -> String {
        let cleanStem = safeFileStem(stem, fallback: "Item")
        let cleanExt = ext.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let base = cleanExt.isEmpty ? cleanStem : "\(cleanStem).\(cleanExt)"
        if !existing.contains(base) {
            return base
        }
        var n = 2
        while true {
            let candidate = cleanExt.isEmpty ? "\(cleanStem) \(n)" : "\(cleanStem) \(n).\(cleanExt)"
            if !existing.contains(candidate) {
                return candidate
            }
            n += 1
        }
    }

    public static func safeFileStem(_ raw: String, fallback: String = "Image") -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        let sanitized = trimmed.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        if sanitized == "." || sanitized == ".." {
            return fallback
        }
        return sanitized
    }

    /// Stand-in URL used during drag hover when a pasteboard holds promises or image bytes
    /// without an on-disk file URL yet (`File.<ext>` / `Image.<ext>`).
    public static func hoverStandInURL(prefix: String = "File", extension ext: String) -> URL {
        let cleanExt = ext.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let filename = cleanExt.isEmpty ? prefix : "\(prefix).\(cleanExt)"
        return URL(fileURLWithPath: filename)
    }
}

/// Pure `NSDragOperation` / `DragOutcome` / stack offset helpers matching `drag_out/macos.rs`.
public enum MacOSDragOutLogic {
    public static let nsCopyMask: UInt = 1
    public static let nsLinkMask: UInt = 2
    public static let nsGenericMask: UInt = 4
    public static let nsMoveMask: UInt = 16
    public static let nsDeleteMask: UInt = 32

    public static func dragOperationMask(for item: DragItem) -> UInt {
        var mask: UInt = 0
        if item.offers(.copy) { mask |= nsCopyMask }
        if item.offers(.link) { mask |= nsLinkMask }
        if item.offers(.move) { mask |= nsMoveMask }
        return mask == 0 ? nsCopyMask : mask
    }

    public static func operationMask(for mask: UInt, withinApplication: Bool, dropsWithinApp: Bool) -> UInt {
        if withinApplication && !dropsWithinApp {
            return 0
        }
        return mask
    }

    /// Prevents modifier keys from altering/cancelling single-operation drags (`drag_out/macos.rs`).
    public static func ignoreModifierKeys(for item: DragItem) -> Bool {
        var count = 0
        if item.offers(.copy) { count += 1 }
        if item.offers(.link) { count += 1 }
        if item.offers(.move) { count += 1 }
        return count <= 1
    }

    public static func outcome(from operationRawValue: UInt, ended: Bool = true) -> DragOutcome {
        guard ended else { return .cancelled }
        if operationRawValue == 0 {
            return .cancelled
        }
        if (operationRawValue & nsCopyMask) != 0 {
            return .copied
        }
        if (operationRawValue & (nsMoveMask | nsDeleteMask | nsGenericMask)) != 0 {
            return .moved
        }
        if (operationRawValue & nsLinkMask) != 0 {
            return .linked
        }
        return .cancelled
    }

    public static func stackOffset(index: Int) -> Vec2 {
        let step = Float(min(max(0, index), 4)) * 3.0
        return Vec2(step, step)
    }
}

/// Joins concurrent asynchronous file-promise and image-write drop work into a single delivery
/// preserving item order (`platform/macos/drop.rs::PendingDrop`, commit `0d6f2445a`).
/// Lands the drop at most once: callbacks arriving while still registering wait for
/// `finishRegistering()`, and callbacks after delivery (or more than expected) are ignored.
public struct PendingDropJoin: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        /// Receivers are still being asked for their files, so more pieces may be expected.
        case registering
        /// Every piece is expected; the drop lands when the last one finishes.
        case waiting
        /// The drop was handed on; any later callback changes nothing.
        case delivered
    }

    public private(set) var phase: Phase
    public private(set) var expected: Int
    public private(set) var finished: Int
    private var leading: [URL]
    private var promised: [URL]

    public init(expected: Int, leading: [URL] = []) {
        self.phase = .waiting
        self.expected = max(0, expected)
        self.finished = 0
        self.leading = leading
        self.promised = []
    }

    public static func registering(leading: [URL] = []) -> PendingDropJoin {
        var join = PendingDropJoin(expected: 0, leading: leading)
        join.phase = .registering
        return join
    }

    public mutating func addExpected(_ pieces: Int) {
        guard phase == .registering, pieces > 0 else { return }
        let (sum, overflow) = expected.addingReportingOverflow(pieces)
        expected = overflow ? Int.max : sum
    }

    public mutating func finishRegistering() -> [URL]? {
        if phase == .registering {
            phase = .waiting
        }
        return deliverIfDone()
    }

    public mutating func finishLeading(_ urls: [URL]) -> [URL]? {
        guard phase != .delivered else { return nil }
        leading = urls
        return completeOne()
    }

    public mutating func finishPromise(_ url: URL?) -> [URL]? {
        guard phase != .delivered else { return nil }
        if let url {
            promised.append(url)
        }
        return completeOne()
    }

    private mutating func completeOne() -> [URL]? {
        let (sum, overflow) = finished.addingReportingOverflow(1)
        finished = overflow ? Int.max : sum
        return deliverIfDone()
    }

    private mutating func deliverIfDone() -> [URL]? {
        guard phase == .waiting, finished >= expected else { return nil }
        phase = .delivered
        var urls = leading
        urls.append(contentsOf: promised)
        leading.removeAll()
        promised.removeAll()
        return urls
    }
}

#if os(macOS)

// MARK: - macOS Drag Pasteboard Reader (`platform/macos/drop.rs`)

@MainActor
public enum MacOSDropReader {
    private static let dropQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "rune.macos.filePromiseDrop"
        q.maxConcurrentOperationCount = 4
        return q
    }()

    public static var draggedTypes: [NSPasteboard.PasteboardType] {
        var types: [NSPasteboard.PasteboardType] = [
            .fileURL,
            NSPasteboard.PasteboardType("NSFilenamesPboardType"),
            .string,
            NSPasteboard.PasteboardType(MacDragPasteboard.plain),
            .png,
            .tiff,
            NSPasteboard.PasteboardType("public.jpeg"),
            NSPasteboard.PasteboardType("com.compuserve.gif"),
            NSPasteboard.PasteboardType("org.webmproject.webp"),
            NSPasteboard.PasteboardType("public.heic"),
        ]
        for uti in NSFilePromiseReceiver.readableDraggedTypes {
            let pt = NSPasteboard.PasteboardType(uti)
            if !types.contains(pt) {
                types.append(pt)
            }
        }
        return types
    }

    /// Reads hover URLs synchronously (real file URLs, or stand-in `File.<ext>` / `Image.<ext>`).
    public static func hoverURLs(from info: NSDraggingInfo) -> [URL] {
        let pb = info.draggingPasteboard
        let items = inspectItems(in: pb)
        if !items.isEmpty { return items.map { URL(fileURLWithPath: $0.1.hoverPath) } }
        return pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    public static func expectedPromiseFiles(namesCount: Int, typesCount: Int) -> Int {
        namesCount > 0 ? namesCount : max(typesCount, 1)
    }

    /// Holds Objective-C / AppKit objects and guarantees final deallocation occurs on the main
    /// thread even if the last reference drops on a background queue (`platform/macos/drop.rs::Receivers`, `r574`).
    public final class MainThreadReleaseBox<T: AnyObject>: @unchecked Sendable {
        private var objects: [T]

        public init(_ objects: [T]) {
            self.objects = objects
        }

        deinit {
            guard !objects.isEmpty, !Thread.isMainThread else { return }
            let moved = objects
            objects = []
            nonisolated(unsafe) let releaseOnMain = moved
            DispatchQueue.main.async {
                _ = releaseOnMain
            }
        }
    }

    /// Extracts dropped file URLs, materialized `NSFilePromiseReceiver` files, or pasteboard image bytes.
    /// Keep promised receivers alive until the last promised file has been
    /// delivered, including callbacks that race registration of the next item.
    private final class PromiseDropSession: @unchecked Sendable {
        let lock = NSLock()
        var join = PendingDropJoin.registering()
        var heldReceivers: MainThreadReleaseBox<NSFilePromiseReceiver>?
        let deliver: @MainActor ([URL]) -> Void

        init(receivers: [NSFilePromiseReceiver], deliver: @escaping @MainActor ([URL]) -> Void) {
            heldReceivers = MainThreadReleaseBox(receivers)
            self.deliver = deliver
        }

        func finish(_ step: (inout PendingDropJoin) -> [URL]?) {
            guard let urls = lock.withLock({ step(&join) }) else { return }
            DispatchQueue.main.async { [self] in
                deliver(urls)
                heldReceivers = nil
            }
        }
    }

    public static func dropURLs(from info: NSDraggingInfo, completion: @escaping @MainActor ([URL]) -> Void) {
        let pb = info.draggingPasteboard
        let items = inspectItems(in: pb)
        if items.isEmpty {
            completion(pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            return
        }
        var leading: [MacDropEntry] = []
        var hasImages = false
        var hasPromises = false
        for (item, form) in items {
            switch form {
            case .file(let path): leading.append(.file(URL(fileURLWithPath: path)))
            case .image(let uti, _):
                if let image = stageImage(item, uti: uti) {
                    leading.append(image)
                    hasImages = true
                }
            case .promise: hasPromises = true
            }
        }
        if !hasImages, !hasPromises {
            completion(leading.compactMap { $0.fileURL })
            return
        }
        let promises: [NSFilePromiseReceiver] = hasPromises
            ? (pb.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver] ?? [])
            : []
        let session = PromiseDropSession(receivers: promises, deliver: completion)
        session.lock.withLock { session.join.addExpected(1) }
        if hasImages {
            dropQueue.addOperation { [leading] in
                let materialized = MacDropEntry.materialize(leading) { try? TransferStaging.create(.inbound) }
                session.finish { $0.finishLeading(materialized) }
            }
        } else {
            session.finish { $0.finishLeading(leading.compactMap { $0.fileURL }) }
        }
        if !promises.isEmpty, let destination = try? TransferStaging.create(.inbound) {
            for receiver in promises {
                receiver.receivePromisedFiles(atDestination: destination, options: [:], operationQueue: dropQueue) { url, error in
                    session.finish { $0.finishPromise(error == nil ? url : nil) }
                }
                let count = expectedPromiseFiles(namesCount: receiver.fileNames.count, typesCount: receiver.fileTypes.count)
                session.lock.withLock { session.join.addExpected(count) }
            }
        }
        session.finish { $0.finishRegistering() }
    }
}

// MARK: - macOS Native Popup Menu Presenter (`popup_menu/macos.rs`)

@MainActor
public final class MacOSPopupMenuPresenter: NSObject {
    private var activeMenu: NSMenu?
    private var activeSession: PopupSession?
    private var lastWindowNumber: Int?
    private var pendingPickedId: String?
    private var tagToId: [Int: String] = [:]

    public var isPresenting: Bool {
        activeSession != nil || activeMenu != nil
    }

    public func present(
        _ show: PopupShow,
        in view: NSView,
        onResolve: @escaping @MainActor (String?) -> Void
    ) {
        guard activeSession == nil else { return }

        var nextTag = 1
        var map: [Int: String] = [:]
        let isRTL = RuneLabels.shared.isRTL || view.userInterfaceLayoutDirection == .rightToLeft
        let placement = show.placement(isRTL: isRTL)
        var positioningItem: NSMenuItem?

        func build(_ popupMenu: PopupMenu, root: Bool = false) -> NSMenu {
            let nsMenu = NSMenu()
            nsMenu.userInterfaceLayoutDirection = isRTL ? .rightToLeft : .leftToRight
            nsMenu.autoenablesItems = false
            for entry in popupMenu.entries {
                switch entry {
                case .separator:
                    nsMenu.addItem(.separator())
                case .item(let item):
                    let tag = nextTag
                    nextTag += 1
                    map[tag] = item.id
                    let (keyChar, keyMask) = Self.parseKeyEquivalent(item.keyEquivalent)
                    let nsItem = NSMenuItem(
                        title: item.title,
                        action: #selector(handleMenuPick(_:)),
                        keyEquivalent: keyChar
                    )
                    if !keyChar.isEmpty {
                        nsItem.keyEquivalentModifierMask = keyMask
                    }
                    nsItem.tag = tag
                    nsItem.target = self
                    nsItem.isEnabled = item.enabled
                    nsItem.state = item.checked ? .on : .off
                    if let sym = item.symbolName {
                        nsItem.image = NSImage(systemSymbolName: sym, accessibilityDescription: item.title)
                        if nsItem.image != nil && nsItem.responds(to: NSSelectorFromString("setPreferredImageVisibility:")) {
                            nsItem.setValue(1, forKey: "preferredImageVisibility")
                        }
                    }
                    if root && placement.positionedId == item.id && positioningItem == nil {
                        positioningItem = nsItem
                    }
                    nsMenu.addItem(nsItem)
                case .submenu(let title, let sub, let enabled):
                    let nsItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                    nsItem.isEnabled = enabled
                    nsItem.submenu = build(sub)
                    nsItem.submenu?.title = title
                    nsMenu.addItem(nsItem)
                }
            }
            return nsMenu
        }

        let nsMenu = build(show.menu, root: true)
        nsMenu.minimumWidth = CGFloat(max(0, placement.minWidth))
        self.tagToId = map
        self.pendingPickedId = nil
        self.activeMenu = nsMenu

        let session = PopupSession { picked in
            Task { @MainActor in
                onResolve(picked)
            }
        }
        self.activeSession = session

        // Defer onto the next run-loop turn so the current render frame finishes before NSMenu tracks.
        let runLoop = CFRunLoopGetMain()
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [weak self, weak view] in
            MainActor.assumeIsolated {
                guard let self, !session.isResolved, self.activeSession === session else {
                    Self.clearMenuTargets(in: nsMenu)
                    session.cancel()
                    return
                }
                var dismissed: PopupDismissal.Anchor?
                if let view, let window = view.window, window.isVisible {
                    self.lastWindowNumber = window.windowNumber
                    MacPopupDismissal.clear()
                    let opened = PopupDismissal.Press(NSApp.currentEvent)
                    let x = CGFloat(placement.at.x) - (isRTL ? nsMenu.size.width : 0)
                    let point = NSPoint(x: x, y: CGFloat(placement.at.y))
                    session.tracking(nsMenu)
                    let chose = nsMenu.popUp(positioning: positioningItem, at: point, in: view)
                    session.tracking(nil)
                    if !chose && self.pendingPickedId == nil {
                        dismissed = PopupDismissal.Anchor(view: view, anchor: show.anchor, opened: opened)
                    }
                }
                Self.clearMenuTargets(in: nsMenu)
                // The nested tracking loop may have cancelled this session and installed a successor.
                guard self.activeSession === session else { return }
                let chosen = self.pendingPickedId
                self.pendingPickedId = nil
                self.activeMenu = nil
                self.tagToId = [:]
                self.activeSession = nil
                if session.resolve(chosen), let dismissed { MacPopupDismissal.suppressRepost(dismissed) }
            }
        }
        CFRunLoopWakeUp(runLoop)
    }

    public func cancel() {
        if let lastWindowNumber { MacPopupDismissal.clear(for: lastWindowNumber) }
        lastWindowNumber = nil
        if let menu = activeMenu {
            menu.cancelTrackingWithoutAnimation()
            Self.clearMenuTargets(in: menu)
        }
        activeMenu = nil
        pendingPickedId = nil
        tagToId = [:]
        let session = activeSession
        activeSession = nil
        session?.cancel()
    }

    /// Recursively clears item target and action across submenus (`OwnedMenu` / `r456`).
    public static func clearMenuTargets(in menu: NSMenu) {
        for item in menu.items {
            item.target = nil
            item.action = nil
            if let sub = item.submenu {
                clearMenuTargets(in: sub)
            }
        }
    }

    @objc private func handleMenuPick(_ sender: NSMenuItem) {
        pendingPickedId = tagToId[sender.tag]
    }

    private static func parseKeyEquivalent(_ raw: String?) -> (String, NSEvent.ModifierFlags) {
        guard let raw, !raw.isEmpty else { return ("", []) }
        if let key = MenuKeyEquivalent(parsing: raw) {
            return (key.key, NSEvent.ModifierFlags(rawValue: key.modifierMask))
        }
        let parts = raw.split(separator: "+").map { String($0).lowercased() }
        guard let last = parts.last else { return ("", []) }
        var mask: NSEvent.ModifierFlags = []
        for mod in parts.dropLast() {
            switch mod {
            case "cmd", "super", "command": mask.insert(.command)
            case "shift": mask.insert(.shift)
            case "alt", "opt", "option": mask.insert(.option)
            case "ctrl", "control": mask.insert(.control)
            default: break
            }
        }
        if parts.count == 1 && !mask.contains(.command) {
            mask.insert(.command)
        }
        return (last, mask)
    }
}

// MARK: - macOS File Dialog Presenter (`file_dialog.rs`)

/// Shares panel configuration between the direct picker and a window sheet.
/// Retain the accessory target until the dialog has produced its final answer.
@MainActor
final class MacOSFileDialogPanel: NSObject {
    let panel: NSSavePanel
    private let formats: [FileDialogOptions.MacFormat]
    private var selector: NSPopUpButton?
    private var continuation: CheckedContinuation<RuntimeFileDialogAnswer, Never>?

    init(kind: FileDialogKind, options: FileDialogOptions) {
        formats = kind == .save ? options.macFormats : []
        if kind == .save {
            panel = NSSavePanel()
        } else {
            let open = NSOpenPanel()
            open.canChooseFiles = kind == .open
            open.canChooseDirectories = kind == .folder || (kind == .open && options.allowDirectories)
            open.allowsMultipleSelection = kind == .open && options.allowsMultipleSelection
            if kind == .open, let extensions = options.macOpenExtensions {
                open.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
            }
            panel = open
        }
        super.init()
        if !options.title.isEmpty { panel.title = options.title }
        if let prompt = options.nativeConfirmLabel { panel.prompt = prompt }
        if let message = options.nativeMessage {
            panel.message = message
        } else if options.message == nil, !options.title.isEmpty {
            // Swift has historically shown the title in the sheet itself.
            // Supplying a blank message explicitly opts out of that copy.
            panel.message = options.title
        }
        if kind == .save, let label = options.nativeNameFieldLabel { panel.nameFieldLabel = label }
        panel.directoryURL = options.directory
        if kind != .folder, let name = options.fileName, !name.isEmpty { panel.nameFieldStringValue = name }
        if !formats.isEmpty {
            let label = NSTextField(labelWithString: options.macFilterLabel)
            let popup = NSPopUpButton(frame: .zero, pullsDown: false)
            for format in formats {
                // NSMenu keeps equal labels as distinct selectable formats.
                popup.menu?.addItem(NSMenuItem(title: format.label, action: nil, keyEquivalent: ""))
            }
            popup.selectItem(at: 0)
            popup.target = self
            popup.action = #selector(formatChanged(_:))
            selector = popup
            formatChanged(popup)
            let row = NSStackView(views: [label, popup])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
            row.setFrameSize(row.fittingSize)
            panel.accessoryView = row
            panel.isAccessoryViewDisclosed = true
        }
    }

    @objc private func formatChanged(_ sender: NSPopUpButton) {
        guard formats.indices.contains(sender.indexOfSelectedItem) else { return }
        let extensions = formats[sender.indexOfSelectedItem].allowedExtensions
        panel.allowedContentTypes = extensions?.compactMap { UTType(filenameExtension: $0) } ?? []
        panel.allowsOtherFileTypes = extensions == nil
    }

    func answer(_ response: NSApplication.ModalResponse) -> RuntimeFileDialogAnswer {
        guard response == .OK else { return .urls(nil) }
        if let open = panel as? NSOpenPanel { return .urls(open.urls) }
        let selected = selector?.indexOfSelectedItem ?? -1
        let index = formats.indices.contains(selected) ? formats[selected].index : nil
        return .saved(panel.url.map { SaveFileChoice(path: $0, filterIndex: index) })
    }

    /// A direct FileDialog.native() call has no window host to cancel the
    /// picker for it. Let AppKit run its normal event loop while the task waits.
    func runStandalone() async -> RuntimeFileDialogAnswer {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: .urls(nil))
                    return
                }
                self.continuation = continuation
                let complete: @MainActor (NSApplication.ModalResponse) -> Void = { [weak self] in
                    self?.finish($0)
                }
                panel.begin(completionHandler: complete)
            }
        } onCancel: {
            Task { @MainActor [self] in
                guard continuation != nil else { return }
                panel.cancel(nil)
                // Cancellation can run before the panel becomes visible.
                // A synchronous or delayed AppKit reply is safe either way.
                finish(.cancel)
            }
        }
    }

    private func finish(_ response: NSApplication.ModalResponse) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: answer(response))
    }
}

@MainActor
public final class MacOSFileDialogPresenter {
    private var activeId: UInt64?
    private var activePanel: NSSavePanel?
    private weak var hostWindow: NSWindow?
    private var ticket: DesktopDialogActivity.Ticket?

    isolated deinit { cancel() }

    public var isPresenting: Bool { activeId != nil }

    public func present(
        _ pending: FileDialogPending,
        in window: NSWindow?,
        onAnswer: @escaping @MainActor (UInt64, FileDialogResult) -> Void
    ) {
        presentHosted(pending, in: window) { result in
            onAnswer(pending.id, result.map { $0.urls?.first })
        }
    }

    internal func presentHosted(
        _ pending: FileDialogPending,
        in window: NSWindow?,
        standalone: Bool = false,
        onAnswer: @escaping @MainActor (RuntimeFileDialogResult) -> Void
    ) {
        guard activeId == nil else { return }
        guard standalone || window != nil else {
            onAnswer(.failure(FileDialogError("no window available for file dialog")))
            return
        }
        let request = MacOSFileDialogPanel(kind: pending.kind, options: pending.options)
        activeId = pending.id
        activePanel = request.panel
        hostWindow = standalone ? nil : window
        // OverlayFileDialogs owns its own ticket and releases it before
        // delivering the answer. An ordinary window uses the sheet's lifetime.
        if !standalone { ticket = .init() }
        let answer: @MainActor (NSApplication.ModalResponse) -> Void = { [weak self] response in
            Task { @MainActor in
                guard let self, self.activeId == pending.id, self.activePanel === request.panel else { return }
                self.activeId = nil
                self.activePanel = nil
                self.hostWindow = nil
                self.ticket = nil
                onAnswer(.success(request.answer(response)))
            }
        }
        if let hostWindow { request.panel.beginSheetModal(for: hostWindow, completionHandler: answer) }
        else { request.panel.begin(completionHandler: answer) }
    }

    public func cancel() {
        defer { ticket = nil }
        guard let panel = activePanel else {
            activeId = nil
            hostWindow = nil
            return
        }
        let win = hostWindow
        activeId = nil
        activePanel = nil
        hostWindow = nil
        if let win { win.endSheet(panel, returnCode: .cancel) }
        else { panel.cancel(nil) }
    }
}

// MARK: - macOS Outbound Drag-Out Host (`drag_out/macos.rs`)

/// AppKit calls the writer after the drag can already have ended, on its operation queue.
private final class MacOSPromiseDelegate: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    private let file: PromisedFile
    private let state: MacOSDragSessionState
    private let queue: OperationQueue

    init(_ file: PromisedFile, state: MacOSDragSessionState, queue: OperationQueue) {
        self.file = file
        self.state = state
        self.queue = queue
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { queue }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        file.name
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping ((any Error)?) -> Void) {
        do {
            try state.fulfill(file, to: url)
            completionHandler(nil)
        } catch let error as CocoaError where error.code == .userCancelled {
            completionHandler(error)
        } catch {
            let cause = error as NSError
            let code = cause.domain == NSPOSIXErrorDomain ? cause.code : 5
            completionHandler(NSError(domain: NSPOSIXErrorDomain, code: code,
                                      userInfo: [NSLocalizedDescriptionKey: cause.localizedDescription]))
        }
    }
}

@MainActor
public final class MacOSDragOutCoordinator {
    private var activeSession: Session?
    private static weak var owner: MacOSDragOutCoordinator?
    private static var escapeFilter = MacOSDragEscapeFilter()

    private static func retireStale() {
        guard let owner,
              escapeFilter.retireIfStale(owner.activeSession?.state, primaryDown: NSEvent.pressedMouseButtons & 1 != 0)
        else { return }
        owner.cancelActive()
    }

    func consumeEscape(_ event: NSEvent) -> Bool {
        guard event.keyCode == 53 else { return false }
        Self.retireStale()
        return Self.escapeFilter.consume(Self.owner?.activeSession?.state, pressed: event.type == .keyDown,
                                         repeating: event.isARepeat, timestamp: event.timestamp)
    }

    public func start(
        _ start: DragOutStart,
        in view: NSView,
        snapshot: DragImage? = nil,
        onComplete: @escaping @MainActor (DragOutcome) -> Void
    ) {
        Self.owner?.cancelActive()
        Self.escapeFilter = MacOSDragEscapeFilter()
        guard let dragEvent = makeDragEvent(in: view, press: start.press) else {
            onComplete(.cancelled)
            return
        }
        let state = MacOSDragSessionState()
        let picture = start.preparePicture(snapshot)
        let draggingItems = buildDraggingItems(start: start, picture: picture, state: state)
        guard !draggingItems.isEmpty else {
            onComplete(.cancelled)
            return
        }

        var mutedWindows: [(NSWindow, [NSPasteboard.PasteboardType])] = []
        var mutedViews: [(NSView, [NSPasteboard.PasteboardType])] = []
        if !start.item.dropsWithinApp {
            let regSelector = NSSelectorFromString("registeredDraggedTypes")
            let dragEnterSelector = NSSelectorFromString("draggingEntered:")
            for win in NSApp.windows {
                let winTypes: [NSPasteboard.PasteboardType]
                if win.responds(to: regSelector),
                   let rawTypes = win.perform(regSelector)?.takeUnretainedValue() as? [NSPasteboard.PasteboardType] {
                    winTypes = rawTypes
                } else if let del = win.delegate, del.responds(to: dragEnterSelector) {
                    winTypes = MacOSDropReader.draggedTypes
                } else {
                    winTypes = []
                }
                if !winTypes.isEmpty {
                    mutedWindows.append((win, winTypes))
                    win.unregisterDraggedTypes()
                }
                if let contentView = win.contentView {
                    collectAndMuteRegisteredTypes(in: contentView, excluding: nil, out: &mutedViews)
                }
            }
        }

        let session = Session(
            state: state,
            operationMask: NSDragOperation(rawValue: MacOSDragOutLogic.dragOperationMask(for: start.item)),
            dropsWithinApp: start.item.dropsWithinApp,
            ignoreModifiers: MacOSDragOutLogic.ignoreModifierKeys(for: start.item),
            mutedWindows: mutedWindows,
            mutedViews: mutedViews
        ) { [weak self] outcome in
            if let self, self.activeSession?.state === state {
                self.activeSession = nil
                if Self.owner === self { Self.owner = nil }
            }
            onComplete(outcome)
        }
        self.activeSession = session
        Self.owner = self
        session.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53, !event.isARepeat {
                let timestamp = event.timestamp
                MainActor.assumeIsolated {
                    Self.retireStale()
                    if self?.activeSession?.state === state { Self.escapeFilter.monitor(state, timestamp: timestamp) }
                }
            }
            return event
        }
        let native = view.beginDraggingSession(with: draggingItems, event: dragEvent, source: session)
        native.animatesToStartingPositionsOnCancelOrFail = true
        native.draggingFormation = .none
    }

    public func cancelActive() {
        guard let session = activeSession else { return }
        activeSession = nil
        if Self.owner === self { Self.owner = nil }
        session.cancelAndUnmute()
    }

    private func collectAndMuteRegisteredTypes(
        in view: NSView,
        excluding excluded: NSView?,
        out: inout [(NSView, [NSPasteboard.PasteboardType])]
    ) {
        if view !== excluded && !view.registeredDraggedTypes.isEmpty {
            out.append((view, view.registeredDraggedTypes))
            view.unregisterDraggedTypes()
        }
        for sub in view.subviews {
            collectAndMuteRegisteredTypes(in: sub, excluding: excluded, out: &out)
        }
    }

    private func makeDragEvent(in view: NSView, press: Vec2) -> NSEvent? {
        if let cur = NSApp.currentEvent,
           cur.type == .leftMouseDragged || cur.type == .leftMouseDown {
            return cur
        }
        guard let window = view.window else { return nil }
        let inWindow = view.convert(NSPoint(x: CGFloat(press.x), y: CGFloat(press.y)), to: nil)
        return NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: inWindow,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1.0
        )
    }

    internal func buildDraggingItems(
        start: DragOutStart, picture: DragImage?, state: MacOSDragSessionState
    ) -> [NSDraggingItem] {
        var writers: [any NSPasteboardWriting] = Self.pasteboardItems(start.item).map { $0 }
        if !start.item.promises.isEmpty {
            let queue = OperationQueue()
            queue.name = "rune.macos.filePromiseWrite"
            for file in start.item.promises {
                let delegate = MacOSPromiseDelegate(file, state: state, queue: queue)
                let provider = NSFilePromiseProvider(fileType: Self.type(for: file).identifier, delegate: delegate)
                // AppKit holds a weak delegate, while successful writes may outlive the drag.
                provider.userInfo = delegate
                writers.append(provider)
            }
        }
        let rect: NSRect
        let contents: NSImage
        if let picture, let bytes = picture.resolvedPNGData(), let preview = NSImage(data: bytes) {
            let natural = Vec2(Float(max(1, preview.size.width)), Float(max(1, preview.size.height)))
            let frame = picture.frame(bounds: start.bounds, press: start.press, natural: natural)
            rect = NSRect(x: CGFloat(frame.left), y: CGFloat(frame.top),
                          width: CGFloat(max(1, frame.width)), height: CGFloat(max(1, frame.height)))
            preview.size = rect.size
            contents = preview
        } else if let file = start.item.files.first {
            rect = NSRect(x: CGFloat(start.press.x) - 32, y: CGFloat(start.press.y) - 32, width: 64, height: 64)
            contents = NSWorkspace.shared.icon(forFile: file.path)
            contents.size = rect.size
        } else {
            rect = NSRect(x: CGFloat(start.rect.left), y: CGFloat(start.rect.top),
                          width: CGFloat(max(1, start.rect.width)), height: CGFloat(max(1, start.rect.height)))
            if let file = start.item.promises.first {
                contents = NSWorkspace.shared.icon(for: Self.type(for: file))
            } else {
                contents = fallbackBoxImage(size: rect.size)
            }
        }
        return writers.enumerated().map { index, writer in
            let dragging = NSDraggingItem(pasteboardWriter: writer)
            let offset = MacOSDragOutLogic.stackOffset(index: index)
            dragging.setDraggingFrame(rect.offsetBy(dx: CGFloat(offset.x), dy: CGFloat(offset.y)), contents: contents)
            return dragging
        }
    }

    public static func pasteboardType(forMime mime: String) -> NSPasteboard.PasteboardType? {
        if let ut = UTType(mimeType: mime, conformingTo: .data), !ut.identifier.isEmpty {
            return NSPasteboard.PasteboardType(ut.identifier)
        }
        if let ut = UTType(mimeType: mime), !ut.identifier.isEmpty {
            return NSPasteboard.PasteboardType(ut.identifier)
        }
        return nil
    }

    private func fallbackBoxImage(size: CGSize) -> NSImage {
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor.controlAccentColor.withAlphaComponent(0.25).setFill()
        NSColor.controlAccentColor.withAlphaComponent(0.75).setStroke()
        let path = NSBezierPath(roundedRect: NSRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
        path.fill()
        path.lineWidth = 1.5
        path.stroke()
        img.unlockFocus()
        return img
    }

    @MainActor
    internal final class Session: NSObject, NSDraggingSource {
        let state: MacOSDragSessionState
        var monitor: Any?
        private let operationMask: NSDragOperation
        private let dropsWithinApp: Bool
        private let ignoreModifiers: Bool
        private var mutedWindows: [(NSWindow, [NSPasteboard.PasteboardType])]
        private var mutedViews: [(NSView, [NSPasteboard.PasteboardType])]
        private var completion: (@MainActor (DragOutcome) -> Void)?

        init(
            state: MacOSDragSessionState = MacOSDragSessionState(),
            operationMask: NSDragOperation,
            dropsWithinApp: Bool,
            ignoreModifiers: Bool,
            mutedWindows: [(NSWindow, [NSPasteboard.PasteboardType])],
            mutedViews: [(NSView, [NSPasteboard.PasteboardType])],
            completion: @escaping @MainActor (DragOutcome) -> Void
        ) {
            self.state = state
            self.operationMask = operationMask
            self.dropsWithinApp = dropsWithinApp
            self.ignoreModifiers = ignoreModifiers
            self.mutedWindows = mutedWindows
            self.mutedViews = mutedViews
            self.completion = completion
            super.init()
        }

        isolated deinit {
            finish(with: .cancelled)
        }

        func cancelAndUnmute() {
            finish(with: .cancelled)
        }

        @MainActor
        private func unmuteAll() {
            for (w, types) in mutedWindows { w.registerForDraggedTypes(types) }
            for (v, types) in mutedViews { v.registerForDraggedTypes(types) }
            mutedWindows.removeAll()
            mutedViews.removeAll()
        }

        @MainActor
        internal func finish(with outcome: DragOutcome) {
            guard let outcome = state.finish(outcome) else { return }
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            unmuteAll()
            let cb = completion
            completion = nil
            cb?(outcome)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            guard !state.isCancelled else { return [] }
            let masked = MacOSDragOutLogic.operationMask(
                for: operationMask.rawValue,
                withinApplication: context == .withinApplication,
                dropsWithinApp: dropsWithinApp
            )
            return NSDragOperation(rawValue: masked)
        }

        func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
            ignoreModifiers
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            let resolved = MacOSDragOutLogic.outcome(from: operation.rawValue, ended: true)
            finish(with: resolved)
        }
    }
}

/// Shared macOS NSPasteboard <-> Runtime clipboard sync helper supporting `public.html`, RTF, PNG, and plain text (#832).
@MainActor
public enum MacOSClipboardSync {
    @discardableResult
    public static func dispatchKeyWithSync<State>(
        _ event: KeyEvent,
        runtime: Runtime<State>,
        isRepeat: Bool = false,
        at now: Double
    ) -> Bool {
        dispatchKeyWithSync(event, runtime: runtime, editingCommands: KeyCommands(), isRepeat: isRepeat, at: now)
    }

    static func dispatchKeyWithSync<State>(
        _ event: KeyEvent, runtime: Runtime<State>, editingCommands: [KeyEvent], isRepeat: Bool, at now: Double
    ) -> Bool {
        withClipboard(event, runtime: runtime) {
            runtime.keyDown(event, editingCommands: editingCommands, isRepeat: isRepeat, at: now)
        }
    }

    static func dispatchKeyWithSync<State>(
        _ event: KeyEvent, runtime: Runtime<State>, raw: RawKeyEvent? = nil, editingCommands: KeyCommands, isRepeat: Bool, at now: Double
    ) -> Bool {
        withClipboard(event, runtime: runtime) {
            if let raw, let physical = raw.physicalInput {
                return runtime.physicalInput(physical, fallbackKey: event, baseChar: raw.baseCharacter,
                                             editingCommands: editingCommands, at: now)
            }
            return runtime.keyDown(event, editingCommands: editingCommands, isRepeat: isRepeat, at: now)
        }
    }

    private static func withClipboard<State>(
        _ event: KeyEvent, runtime: Runtime<State>, dispatch: () -> Bool
    ) -> Bool {
        if event.mods.cmd, (event.key == .command("v") || event.key == .text("v") || event.key == .text("V")) {
            let rich = Clipboard.shared.readRich()
            if !rich.content.text.isEmpty || rich.content.html != nil || rich.content.rtf != nil || rich.image != nil {
                runtime.richClipboard = rich
                runtime.clipboard = rich.content
            }
        }
        let prevClip = runtime.clipboard
        let prevRich = runtime.richClipboard
        let handled = runtime.withKeyFallback(KeyFallback.native, dispatch)
        if runtime.richClipboard != prevRich {
            Clipboard.shared.writeRich(runtime.richClipboard)
        } else if runtime.clipboard != prevClip,
                  !runtime.clipboard.text.isEmpty || runtime.clipboard.html != nil || runtime.clipboard.rtf != nil {
            Clipboard.shared.writeRich(RichClipboardPayload(content: runtime.clipboard))
        }
        return handled
    }
}

#endif

/// Discovered pasteboard item flavor for macOS incoming drags (`platform/macos/drop.rs::Item`).
public enum DropPasteboardItem: Sendable, Equatable {
    case file(String)
    case promise(extension: String?)
    case image(uti: String, extension: String)

    public var hoverPath: String {
        switch self {
        case .file(let path):
            return path
        case .promise(let ext):
            if let ext, !ext.isEmpty {
                return "File.\(ext)"
            }
            return "File"
        case .image(_, let ext):
            return "Image.\(ext)"
        }
    }
}

/// Coalescing drag-destination step queue matching `platform/macos/drop.rs::Step`.
public enum MacOSDropStep: Sendable, Equatable {
    case enter([String], Vec2)
    case move(Vec2)
    case drop([String], Vec2)
    case leave
}

public struct MacOSDropQueue: Sendable, Equatable {
    public private(set) var steps: [MacOSDropStep] = []
    public private(set) var isOver: Bool = false

    public init() {}

    public mutating func push(_ step: MacOSDropStep) {
        if case .move = step, case .move? = steps.last {
            steps.removeLast()
        }
        switch step {
        case .enter, .move:
            isOver = true
        case .drop, .leave:
            isOver = false
        }
        steps.append(step)
    }

    public mutating func take() -> [MacOSDropStep] {
        let taken = steps
        steps.removeAll(keepingCapacity: false)
        return taken
    }
}

extension DropTempNaming {
    public static func filePath(fromURLString raw: String) -> String? {
        guard let url = URL(string: raw), url.isFileURL else { return nil }
        return url.path
    }

    public static func extensionForPromisedUTI(_ uti: String) -> String? {
        switch uti {
        case "public.png": return "png"
        case "public.jpeg": return "jpg"
        case "public.tiff": return "tiff"
        case "public.heic": return "heic"
        case "com.compuserve.gif": return "gif"
        case "org.webmproject.webp": return "webp"
        case "com.adobe.pdf": return "pdf"
        case "public.utf8-plain-text", "public.plain-text": return "txt"
        case "public.json": return "json"
        case "public.svg-image": return "svg"
        case "public.mpeg-4": return "mp4"
        case "com.apple.quicktime-movie": return "mov"
        default: return nil
        }
    }

    public static func urlStem(fromURLString raw: String) -> String? {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        let last = url.lastPathComponent
        guard !last.isEmpty, last != "/" else { return nil }
        let stem = url.deletingPathExtension().lastPathComponent
        guard stem != ".", stem != "..", !stem.isEmpty, stem.utf8.count <= 80,
              stem.utf8.allSatisfy({ $0 > 31 && $0 < 127 && $0 != 58 && $0 != 92 && $0 != 47 }) else { return nil }
        return stem
    }
}

#if os(macOS)
extension MacOSDropReader {
    /// Operation selection matching `platform/macos/drop.rs::operation` (`Copy` (1), else `Generic` (4), else 0).
    public static func operation(forSourceMask mask: UInt) -> UInt {
        let copyMask = NSDragOperation.copy.rawValue
        let genericMask = NSDragOperation.generic.rawValue
        if (mask & copyMask) != 0 { return copyMask }
        if (mask & genericMask) != 0 { return genericMask }
        return 0
    }

    /// Reads ordered pasteboard items (`file`, `promise`, `image`) matching `platform/macos/drop.rs::items`.
    public static func inspectItems(in pasteboard: NSPasteboard) -> [(NSPasteboardItem, DropPasteboardItem)] {
        let promises = Set(NSFilePromiseReceiver.readableDraggedTypes)
        let fileURLType = NSPasteboard.PasteboardType("public.file-url")
        let promisedUTIType = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content-type")
        guard let list = pasteboard.pasteboardItems else { return [] }
        var out: [(NSPasteboardItem, DropPasteboardItem)] = []
        for item in list {
            let types = item.types.map(\.rawValue)
            if types.contains("public.file-url"),
               let rawURL = item.string(forType: fileURLType),
               let path = DropTempNaming.filePath(fromURLString: rawURL) {
                out.append((item, .file(path)))
            } else if types.contains(where: { promises.contains($0) }) {
                let uti = item.string(forType: promisedUTIType)
                out.append((item, .promise(extension: uti.flatMap(DropTempNaming.extensionForPromisedUTI))))
            } else if let matched = DropTempNaming.imageTypeExtensions.first(where: { types.contains($0.uti) }) {
                out.append((item, .image(uti: matched.uti, extension: matched.ext)))
            }
        }
        return out
    }

    public static func writeImage(
        from item: NSPasteboardItem,
        uti: String,
        extension ext: String,
        directory: URL
    ) -> URL? {
        guard let type = DropTempNaming.imageExtension(forUTI: uti), type.ext == ext else { return nil }
        return stageImage(item, uti: uti)?.writeImage(in: directory)
    }
}
#endif
