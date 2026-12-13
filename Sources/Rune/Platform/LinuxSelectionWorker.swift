#if os(Linux)
import Foundation
import CRuneDesktopServices

enum LinuxSelectionRoute: Equatable {
    case dataControl, windowDevice, x11, toolkit

    static func preferred(dataControl: Bool, windowDevice: Bool, x11: Bool) -> Self {
        if dataControl { return .dataControl }
        if windowDevice { return .windowDevice }
        return x11 ? .x11 : .toolkit
    }

    var usesWorker: Bool { self == .dataControl || self == .x11 }

    func keepConnection(occupied: Bool, windowDevice: Bool) -> Bool {
        self != .x11 || occupied || !windowDevice
    }

    func primary(_ bytes: Data?, x11: () -> Data?) -> Data? {
        if self == .windowDevice && bytes == nil { return x11() }
        return bytes
    }
}

/// A connection belongs to exactly one clipboard worker generation. The
/// service thread pumps ownership and incoming INCR requests even when no
/// toolkits have initialized or all visible windows have gone away.
internal final class LinuxSelectionWorker: @unchecked Sendable {
    static let shared = LinuxSelectionWorker()
    private var connection: OpaquePointer?

    static var detached: Bool {
        ClipboardWorker.shared.isCurrent || rune_desktop_linux_has_host() == 0
    }

    // Only the worker opens, pumps and closes native connections. A negative
    // probe is cached for the worker generation to avoid rebinding on GNOME.
    private var checkedWindowControl = false
    private static var windowReady: Bool { rune_desktop_linux_window_device_ready() != 0 }
    private let ticketLock = NSLock()
    private var fallbackTicket: Int64?
    private var windowTicket: Int64?

    static func withBoard<T>(_ work: (OpaquePointer?) -> T) -> T {
        ClipboardWorker.shared.performSync {
            let ready = windowReady
            if shared.connection == nil && (!ready || !shared.checkedWindowControl) {
                shared.connection = rune_selection_open_preferred(ready ? 1 : 0)
                shared.checkedWindowControl = ready
            }
            return work(shared.connection)
        }
    }

    static var route: LinuxSelectionRoute {
        withBoard { board in
            .preferred(dataControl: rune_selection_data_control(board) != 0,
                       windowDevice: windowReady, x11: board != nil)
        }
    }

    static var workerWrites: Bool { detached || route.usesWorker }
    static var workerReads: Bool { windowOwner == nil && (workerWrites || liveFallback != nil) }

    // An ordinary foreground copy can go straight to the focused seat.
    // Read it back over the same connection, including when a data-control
    // connection could otherwise be opened on demand.
    static var windowOwner: Int64? {
        guard windowReady, !ClipboardWorker.shared.isCurrent,
              let ticket = shared.ticketLock.withLock({ shared.windowTicket }) else { return nil }
        let current = rune_clipboard_revision()
        if current == ticket || current < 0 { return current }
        shared.ticketLock.withLock {
            if shared.windowTicket == ticket { shared.windowTicket = nil }
        }
        return nil
    }

    // A fallback may still own a selection copied before the first window
    // opened. Keep serving that owner even when new writes use wl_data_device.
    static var liveFallback: Int64? {
        guard let ticket = shared.ticketLock.withLock({ shared.fallbackTicket }) else { return nil }
        let current = withBoard { rune_selection_revision($0) }
        return shared.ticketLock.withLock {
            guard shared.fallbackTicket == ticket else { return nil }
            if current == ticket { return ticket }
            shared.fallbackTicket = nil
            return nil
        }
    }

    private static func noteWorkerWrite(_ ticket: Int64) {
        if ticket >= 0 {
            shared.ticketLock.withLock {
                shared.fallbackTicket = ticket
                shared.windowTicket = nil
            }
        }
    }

    static func writeNative(_ list: OpaquePointer, concealed: Bool) -> Int64 {
        if detached {
            let ticket = withBoard { rune_selection_write($0, 0, list, concealed ? 1 : 0) }
            noteWorkerWrite(ticket)
            return ticket
        }
        // Publish before retiring XWayland. An absent seat serial, refused
        // write or queue timeout must leave the old selection intact.
        let ticket = rune_clipboard_write(list, concealed ? 1 : 0)
        guard ticket >= 0 else { return ticket }
        let previous = shared.ticketLock.withLock {
            let old = shared.fallbackTicket
            shared.fallbackTicket = nil
            shared.windowTicket = windowReady ? ticket : nil
            return old
        }
        if let previous {
            // A data-control owner on this seat receives a cancellation. A
            // separate X server might not mirror the new selection. Release
            // only the old X11 generation, outside the UI mutation lock.
            ClipboardWorker.shared.submit {
                if let board = shared.connection, rune_selection_data_control(board) == 0 {
                    _ = rune_selection_clear(board, 0, previous)
                }
            }
        }
        return ticket
    }

    static func clear(expected: Int?) -> Bool {
        withBoard { board in
            guard rune_selection_clear(board, 0, Int64(expected ?? -1)) != 0 else { return false }
            shared.ticketLock.withLock { shared.fallbackTicket = nil }
            return true
        }
    }

    var session: ClipboardWorker.Session {
        ClipboardWorker.Session(pump: { [self] in
            guard let connection else { return false }
            let busy = rune_selection_pump(connection) != 0
            let backend: LinuxSelectionRoute = rune_selection_data_control(connection) != 0 ? .dataControl : .x11
            if !backend.keepConnection(occupied: busy, windowDevice: Self.windowReady) {
                close()
            }
            return busy
        }, close: { [self] in close() }, alive: { [self] in
            connection == nil || rune_selection_alive(connection) != 0
        })
    }

    private func close() {
        checkedWindowControl = false
        ticketLock.withLock { fallbackTicket = nil }
        if let old = connection {
            connection = nil
            rune_selection_close(old)
        }
    }

    /// Preserve the order and exact MIME identifiers of an explicit offer.
    /// Delayed providers are retained until a request needs their value or
    /// the last native selection is released.
    static func write(_ offer: ClipboardOffer, primary: Bool) -> Int? {
        guard !offer.isEmpty, let list = rune_mime_create() else { return nil }
        defer { rune_mime_free(list) }
        for entry in offer.entries {
            switch entry.payload {
            case .eager(let bytes):
                guard bytes.withUnsafeBytes({ raw in
                    rune_mime_add(list, entry.mime, raw.bindMemory(to: UInt8.self).baseAddress, raw.count)
                }) != 0 else { return nil }
            case .lazy(let provider):
                let retained = Unmanaged.passRetained(provider)
                guard rune_mime_add_provider(list, entry.mime, retained.toOpaque(), { context, output in
                    guard let context, let output else { return }
                    let provider = Unmanaged<ClipboardLazyProvider>.fromOpaque(context).takeUnretainedValue()
                    guard let value = provider.provide(), value.count <= ClipboardOffer.maxFormatBytes else { return }
                    _ = value.withUnsafeBytes { raw in
                        rune_mime_supply(output, raw.bindMemory(to: UInt8.self).baseAddress, raw.count)
                    }
                }, { context in
                    if let context { Unmanaged<ClipboardLazyProvider>.fromOpaque(context).release() }
                }) != 0 else {
                    retained.release()
                    return nil
                }
            }
        }
        let revision = withBoard { rune_selection_write($0, primary ? 1 : 0, list, 0) }
        if !primary { noteWorkerWrite(revision) }
        return revision >= 0 ? Int(revision) : nil
    }

    static func read(primary: Bool = false, mime: String? = nil, namesOnly: Bool = false) -> OpaquePointer? {
        withBoard { board in
            rune_selection_read(board, primary ? 1 : 0, mime, namesOnly ? 1 : 0)
        }
    }

    static func readPrimaryAsync(_ mime: String, completion: @escaping @Sendable (Data?) -> Void) {
        // A hosted provider may need a UI turn to answer a PRIMARY request.
        if ClipboardWorker.shared.isCurrent { completion(readPrimary(mime)) }
        else { ClipboardWorker.shared.submit { completion(readPrimary(mime)) } }
    }

    static func readPrimary(_ mime: String) -> Data? {
        guard ClipboardOffer.isValidMIME(mime) else { return nil }
        return primaryBytes(read(primary: true, mime: mime))
    }

    /// Called only after wl_data_device returned no form. Do not start a
    /// second long-lived X11 owner or make a data-control miss cross seats.
    static func readMissingPrimary(_ mime: String, completion: @escaping @Sendable (Data?) -> Void) {
        guard windowReady, ClipboardOffer.isValidMIME(mime) else { completion(nil); return }
        ClipboardWorker.shared.submit {
            let backend = route
            completion(backend.primary(nil) {
                if rune_selection_owns(shared.connection, 1) != 0 { return readPrimary(mime) }
                return primaryBytes(rune_selection_read_x11_primary(mime))
            })
        }
    }

    private static func primaryBytes(_ list: OpaquePointer?) -> Data? {
        guard let list else { return nil }
        defer { rune_mime_free(list) }
        var length = 0
        guard let bytes = rune_mime_bytes(list, 0, &length) else { return nil }
        return Data(bytes: bytes, count: length)
    }
}
#endif
