#if os(Linux)
import CRuneDesktopServices
import CRuneLinux
import Foundation

/// Per-window native drag session. The SDL host drives it on the same thread as the Runtime.
@MainActor
final class LinuxDragSource {
    private var driver: OpaquePointer?
    private(set) var active = false

    func open<State>(windowID: UInt32, runtime: Runtime<State>) {
        driver = rune_linux_drag_open(windowID)
        runtime.takesDragOutAfterFrame = true
        runtime.setOsDrag(driver != nil)
    }

    func open<State>(overlay: OpaquePointer, runtime: Runtime<State>) {
        driver = rune_linux_overlay_drag_open(rune_overlay_drag_widget(overlay))
        runtime.setOsDrag(driver != nil)
    }

    func poll<State>(runtime: Runtime<State>, at now: Double) {
        guard active else { return }
        let result = rune_linux_drag_poll(driver)
        guard result >= 0 else { return }
        active = false
        runtime.queueDragEnd(Self.outcome(result))
    }

    func beginAfterDrawing<State>(runtime: Runtime<State>, at now: Double, scale: Float,
                                  pixelWidth: Int, pixelHeight: Int) {
        guard !active, let start = runtime.takeDragOut() else { return }
        begin(start, runtime: runtime, at: now, scale: scale, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
    }

    /// GTK must acquire the physical pointer or touch inside its native event.
    /// The overlay framebuffer belongs to GtkGLArea, not the main SDL context.
    func beginOverlayDrag<State>(window: OpaquePointer, scale: Float, runtime: Runtime<State>, at now: Double) -> Bool {
        guard !active, let start = runtime.takeDragOut() else { return false }
        var width: Int32 = 0, height: Int32 = 0
        if start.item.dragImage == nil { _ = rune_overlay_drag_preview(window, &width, &height) }
        begin(start, runtime: runtime, at: now, scale: scale,
              pixelWidth: Int(width), pixelHeight: Int(height), overlay: true)
        return true
    }

    private func begin<State>(_ start: DragOutStart, runtime: Runtime<State>, at now: Double,
                              scale: Float, pixelWidth: Int, pixelHeight: Int, overlay: Bool = false) {
        guard let driver,
              let payload = Self.makePayload(start.item, x11: rune_linux_drag_supports_direct_save(driver) != 0)
        else {
            runtime.queueDragEnd(path: start.path, .cancelled)
            return
        }
        // The server negotiates the final operation for an Ask offer.
        let allowed = start.item.operations.intersection([.copy, .move, .link, .ask])
        let operations = allowed.isEmpty ? DragOperation.copy : allowed
        active = LinuxDragPreview.begin(driver: driver, payload: payload, operations: UInt32(operations.rawValue),
                                        withinApp: start.item.dropsWithinApp, start: start,
                                        scale: scale, pixelWidth: pixelWidth, pixelHeight: pixelHeight, overlay: overlay)
        if !active { runtime.queueDragEnd(path: start.path, .cancelled) }
    }

    func close<State>(runtime: Runtime<State>, at now: Double) {
        if let result = disconnect() { runtime.finishDragOut(result, at: now) }
    }

    func disconnect() -> DragOutcome? {
        let result = active ? Self.outcome(rune_linux_drag_poll(driver)) : nil
        rune_linux_drag_close(driver)
        driver = nil
        active = false
        return result
    }

    static func outcome(_ response: Int32) -> DragOutcome {
        switch response {
        case 1: .copied
        case 2: .moved
        case 4: .linked
        case Int32(RUNE_DRAG_NOT_ACCEPTED): .notAccepted
        case Int32(RUNE_DRAG_ESCAPED): .escaped
        default: .cancelled
        }
    }

    static func makePayload(_ item: DragItem, x11: Bool) -> OpaquePointer? {
        guard let list = rune_mime_create() else { return nil }
        var transferred = false
        defer { if !transferred { rune_mime_free(list) } }

        let offers = x11 ? X11Xdnd.offers(from: item) : WaylandDragMime.offers(from: item)
        for offer in offers {
            if let lazy = offer.lazyPayload {
                let object = Unmanaged.passRetained(lazy)
                guard rune_mime_add_provider(list, offer.mime, object.toOpaque(), { context, output in
                    guard let context, let output,
                          let bytes = Unmanaged<WaylandDragMime.LazyPayload>.fromOpaque(context)
                            .takeUnretainedValue().resolve() else { return }
                    _ = bytes.withUnsafeBufferPointer { rune_mime_supply(output, $0.baseAddress, $0.count) }
                }, { context in
                    if let context { Unmanaged<WaylandDragMime.LazyPayload>.fromOpaque(context).release() }
                }) != 0 else {
                    object.release()
                    return nil
                }
                continue
            }
            let added = offer.bytes.withUnsafeBufferPointer {
                rune_mime_add(list, offer.mime, $0.baseAddress, $0.count)
            }
            guard added != 0 else { return nil }
            if offer.mime == X11Xdnd.targetXDS, let promise = item.promises.first {
                let object = Unmanaged.passRetained(LinuxDirectSave(promise))
                guard rune_mime_direct_save(list, promise.name, object.toOpaque(), { context, bytes, count in
                    guard let context, let bytes else { return UInt8(ascii: "F") }
                    let save = Unmanaged<LinuxDirectSave>.fromOpaque(context).takeUnretainedValue()
                    return save.write(Array(UnsafeBufferPointer(start: bytes, count: count)))
                }, { context in
                    if let context { Unmanaged<LinuxDirectSave>.fromOpaque(context).release() }
                }) != 0 else {
                    object.release()
                    return nil
                }
            }
        }
        transferred = true
        return list
    }
}

/// The receiver controls the destination. Stage the promise privately first
/// and never replace an existing item, including a dangling symbolic link.
internal final class LinuxDirectSave {
    private let promise: PromisedFile

    init(_ promise: PromisedFile) { self.promise = promise }

    func write(_ uri: [UInt8]) -> UInt8 {
        guard let destination = X11Xdnd.parseXdsDestination(uri),
              !FileManager.default.fileExists(atPath: destination.path) else { return UInt8(ascii: "F") }
        do {
            let directory = try TransferStaging.create(.outbound)
            let staged = directory.appendingPathComponent(promise.name)
            try promise.fulfill(to: staged)
            try FileManager.default.copyItem(at: staged, to: destination)
            return UInt8(ascii: "S")
        } catch {
            return UInt8(ascii: "E")
        }
    }
}
#endif
