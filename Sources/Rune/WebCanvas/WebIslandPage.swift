import Foundation
import RuneMotion

/// The DOM creates an actual canvas for each island. Startup is two-phase:
/// Swift reserves the ID and constructs the typed runtime, then the browser
/// acknowledges the mount once its first renderer has initialized.
@MainActor
struct PendingWebIsland {
    let control: IslandControl
    let start: () throws -> WebBrowserSession
    var reject: (String) -> Void = { _ in }
    var closed: () -> Void = {}
    var ownerClosing: () -> Bool = { false }

    func cancel() {
        control.disconnect()
        closed()
    }
}

@MainActor
final class WebIslandPage {
    struct Command: Encodable, Equatable {
        enum Kind: String, Encodable { case mount, redraw, unmount, failure }
        let kind: Kind
        let slot: Int32
        let canvasId: String
        var message: String? = nil
    }

    @MainActor private struct Entry {
        let session: WebBrowserSession
        let control: IslandControl
        let parent: Int32
        let failed: (String) -> Void
        let closed: () -> Void
        let ownerClosing: () -> Bool

        var retiring: Bool {
            control.unmountRequested || ownerClosing() || session.wantsIslandClose()
        }
    }

    private let primary: WebBrowserSession
    private var registry: IslandRegistry
    private var entries: [Int32: Entry] = [:]
    private var queued: [PendingWebIsland] = []
    private var next: Int32 = 1
    private var disposed = false
    var count: Int { entries.count }
    var active: Bool { !disposed }
    var willUnmount: ((Int32) -> Void)?

    init(_ primary: WebBrowserSession) {
        self.primary = primary
        let config = primary.config
        registry = IslandRegistry(primaryCanvas: config.canvasId, primaryAlive: true,
                                  primaryInline: config.canvasId != nil && !config.fullViewport && !config.webDocument)
    }

    func session(_ slot: Int32) -> WebBrowserSession? {
        guard !disposed else { return nil }
        return slot == 0 ? primary : entries[slot]?.session
    }

    func enqueue(_ pending: PendingWebIsland, inline: Bool = false) throws {
        let name = pending.control.canvasId
        guard !disposed else { throw WebIslandError("the browser page is closed") }
        if inline {
            guard try registry.canAttachInlineApp(canvasId: name, embedded: true, document: false) else {
                throw WebIslandError("an inline app requires an inline page host")
            }
        }
        try IslandRegistry.validateCanvasId(name)
        guard !registry.hasCanvas(name), !queued.contains(where: { $0.control.canvasId == name && !$0.control.unmountRequested })
        else { throw WebIslandError("canvas #\(name) is already mounted by a Rune island") }
        queued.append(pending)
        primary.waker.wake()
    }

    /// Never recycle a slot while a delayed removal notification or callback
    /// might still refer to it. A replacement may use the old canvas ID.
    private func start(_ pending: PendingWebIsland, parent: Int32) throws -> Command? {
        let control = pending.control
        if control.unmountRequested || pending.ownerClosing() { pending.cancel(); return nil }
        guard next > 0 else { throw WebIslandError("the web island slot limit was reached") }
        try registry.register(control.id, canvasId: control.canvasId)
        let browser: WebBrowserSession
        do { browser = try pending.start() }
        catch { registry.unregister(control.id); throw error }
        let id = next
        next &+= 1
        entries[id] = Entry(session: browser, control: control, parent: parent,
                            failed: pending.reject, closed: pending.closed, ownerClosing: pending.ownerClosing)
        control.connect(primary.waker)
        return Command(kind: .mount, slot: id, canvasId: control.canvasId)
    }

    func didMount(_ slot: Int32) {
        guard let entry = entries[slot] else { return }
        guard !entry.retiring else {
            // The host will drain commands immediately after the acknowledgement.
            // A stale GPU completion cannot resurrect the closing app.
            primary.waker.wake()
            return
        }
        entry.control.markMounted(true)
    }

    private func remove(_ slot: Int32, reason: String?, into commands: inout [Command]) {
        guard let entry = entries.removeValue(forKey: slot) else { return }
        for child in entries.keys.sorted() where entries[child]?.parent == slot {
            remove(child, reason: nil, into: &commands)
        }
        registry.unregister(entry.control.id)
        if let reason { entry.control.fail(reason) }
        entry.control.disconnect()
        entry.session.closeCanvas()
        for child in entry.session.nextIslands() { child.cancel() }
        if let reason { entry.failed(reason) } else { entry.closed() }
        willUnmount?(slot)
        commands.append(Command(kind: .unmount, slot: slot, canvasId: entry.control.canvasId))
    }

    private var retired: [Command] = []

    func didFail(_ slot: Int32, reason: String) {
        var commands: [Command] = []
        remove(slot, reason: reason, into: &commands)
        retired += commands
    }

    /// Called on the UI thread after input and frame work. Queue draining is
    /// bounded to one generation. Apps created while starting a sibling are
    /// picked up on the next turn, without recursive or reentrant starts.
    func commands(onMountError: (String, String) -> Void = { _, _ in }) -> [Command] {
        guard !disposed else { return [] }
        var commands = retired
        retired.removeAll(keepingCapacity: true)
        let current = entries.keys.sorted()
        for id in current {
            guard let entry = entries[id] else { continue }
            if entry.retiring {
                remove(id, reason: nil, into: &commands)
            } else if entry.control.takeRedrawRequested() {
                entry.session.requestPaint()
                commands.append(Command(kind: .redraw, slot: id, canvasId: entry.control.canvasId))
            }
        }
        let pending = queued
        queued.removeAll(keepingCapacity: true)
        for parent in [Int32(0)] + current {
            guard let owner = session(parent) else { continue }
            let requests = owner.nextIslands() + (parent == 0 ? pending : [])
            for request in requests {
                do {
                    if let mount = try start(request, parent: parent) { commands.append(mount) }
                } catch {
                    let reason = String(describing: error)
                    request.control.fail(reason)
                    request.control.disconnect()
                    request.reject(reason)
                    onMountError(request.control.canvasId, reason)
                }
            }
        }
        return commands
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        var commands: [Command] = []
        for id in entries.keys.sorted() { remove(id, reason: nil, into: &commands) }
        for item in queued + primary.nextIslands() { item.cancel() }
        queued.removeAll()
        retired.removeAll()
        registry.retirePrimary()
    }
}

extension WebBrowserSession {
    func closeCanvas() {
        closePage()
        waker.setCallback {}
        cancelPopups()
        cancelCaptures()
        closeClipboard()
        cancelFileDialogs()
        cancelPreparedText()
        discardGPUCache()
        closePresentation()
    }
}

extension AppWindowSpec {
    /// A window with its own id mounts in the matching DOM canvas. Untargeted
    /// windows share the primary canvas with independently movable chrome.
    public func canvasId(_ name: String) -> Self {
        var copy = self
        copy.browserConfig.canvasId = name
        return copy
    }
}
