import Foundation

// =============================================================================
// X11 XDND v5 wire-driver seams (`drag_source/wire.rs`) and server-query logic
// (`drag_source/x11_ops.rs`), upstream f173f448f + 0f36ed7d3.
//
// Upstream drives these through `x11rb` on a worker thread. swift-rune's live
// X11 drag-out is GTK-driven (`CRuneDesktopServices/x11_drag.c`), so only the
// pure parts are ported: X event -> machine event decoding, machine effect ->
// ordered wire-op execution (ClientMessage encoding, ICCCM SelectionNotify /
// INCR replies), UI-side drag-id bookkeeping, and the window-tree XdndAware /
// XdndProxy target lookup over protocol seams with recording fakes in tests.
// =============================================================================

// MARK: - Wire (`drag_source/wire.rs`)

/// Pure X11 event decoding, effect execution, and UI-thread drag bookkeeping for XDND drag-out.
public enum X11XdndWire {
    public typealias Effect = X11XdndMachine.Effect
    public typealias Event = X11XdndMachine.Event
    public typealias DragId = X11XdndMachine.DragId

    /// Cross-thread cancellation request recorded by the UI thread for the worker.
    public enum CancelReason: UInt8, Sendable, Equatable {
        case none = 0
        case windowClosed = 1
        case shutdown = 2
    }

    /// Machine event for a pending cancellation (`pending_cancel`).
    public static func pendingCancel(_ reason: CancelReason, originWindow: UInt32) -> Event? {
        switch reason {
        case .windowClosed: return .originWindowClosed(window: originWindow)
        case .shutdown: return .shutdown
        case .none: return nil
        }
    }

    /// Decoded X11 event fields consumed by the XDND drag-source loop.
    public enum XEvent: Sendable, Equatable {
        case motionNotify(rootX: Int16, rootY: Int16, time: UInt32, state: UInt16)
        case buttonRelease(detail: UInt8, time: UInt32)
        case keyPress(detail: UInt8, time: UInt32)
        case keyRelease(detail: UInt8, time: UInt32)
        case clientMessage(format: UInt8, type: UInt32, data: [UInt32])
        case selectionRequest(requestor: UInt32, selection: UInt32, target: UInt32, property: UInt32, time: UInt32)
        case selectionClear(selection: UInt32)
        case propertyNotify(window: UInt32, atom: UInt32, deleted: Bool)
        case other
    }

    /// Maps one X event onto the machine (`handle_xevent`), querying the server through `queries`.
    public static func handle<Q: X11XdndWireQueries>(
        _ event: XEvent,
        state: inout X11XdndMachine.State,
        atoms: X11Xdnd.Atoms,
        escapeKeycode: UInt8?,
        queries: Q
    ) -> [Effect] {
        func modifiers(time: UInt32) -> [Effect] {
            guard let p = queries.queryPointer() else { return [] }
            return X11XdndMachine.step(&state, atoms: atoms, event: .modifiersChanged(
                rootX: p.rootX, rootY: p.rootY, timestamp: time, mods: X11XdndOps.modsFromMask(p.mask)
            ))
        }
        switch event {
        case let .motionNotify(rootX, rootY, time, mask):
            let target = queries.findTarget(rootX: rootX, rootY: rootY)
            let isOwn = target.map { queries.isOwnWindow($0.window) } ?? false
            return X11XdndMachine.step(&state, atoms: atoms, event: .pointerMotion(
                rootX: rootX, rootY: rootY, timestamp: time, mods: X11XdndOps.modsFromMask(mask),
                target: target, isOwnWindow: isOwn
            ))
        case let .buttonRelease(detail, time) where detail == 1:
            return X11XdndMachine.step(&state, atoms: atoms, event: .buttonReleased(timestamp: time))
        case let .keyPress(detail, time):
            if let esc = escapeKeycode, esc == detail {
                return X11XdndMachine.step(&state, atoms: atoms, event: .escapePressed)
            }
            return modifiers(time: time)
        case let .keyRelease(_, time):
            return modifiers(time: time)
        case let .clientMessage(format, type, data) where format == 32:
            if type == atoms.status {
                let msg = X11Xdnd.decodeStatus(data, atoms)
                return X11XdndMachine.step(&state, atoms: atoms, event: .xdndStatus(
                    target: msg.target, accepted: msg.accepted, wantPosition: msg.wantPosition,
                    suppressRect: msg.suppressRect, action: msg.action
                ))
            } else if type == atoms.finished {
                let version = state.droppedTargetVersion ?? X11Xdnd.xdndVersion
                let msg = X11Xdnd.decodeFinished(data, targetVersion: version, atoms)
                return X11XdndMachine.step(&state, atoms: atoms, event: .xdndFinished(
                    target: msg.target, accepted: msg.accepted, action: msg.action
                ))
            }
            return []
        case let .selectionRequest(requestor, selection, target, property, time):
            return X11XdndMachine.step(&state, atoms: atoms, event: .selectionRequest(
                requestor: requestor, selection: selection, targetAtom: target, property: property, time: time
            ))
        case let .selectionClear(selection) where selection == atoms.selection:
            return X11XdndMachine.step(&state, atoms: atoms, event: .selectionClear)
        case let .propertyNotify(window, atom, deleted) where deleted:
            return X11XdndMachine.step(&state, atoms: atoms, event: .propertyDeleted(window: window, property: atom))
        default:
            return []
        }
    }

    /// Deadline and terminal outcome tracked while executing effects.
    public struct Progress: Sendable, Equatable {
        /// Absolute monotonic deadline (seconds) for the machine's single timeout.
        public var deadline: Double?
        public var outcome: DragOutcome?

        public init(deadline: Double? = nil, outcome: DragOutcome? = nil) {
            self.deadline = deadline
            self.outcome = outcome
        }
    }

    /// Executes machine effects in order against `ops` (`execute_effects`).
    public static func execute<Ops: X11XdndWireOps>(
        _ effects: [Effect],
        atoms: X11Xdnd.Atoms,
        sourceWindow: UInt32,
        now: Double,
        ops: inout Ops,
        progress: inout Progress
    ) {
        for effect in effects {
            switch effect {
            case let .sendEnter(target, source, typeAtoms):
                ops.sendClientMessage(destination: target.proxy, window: target.window, type: atoms.enter,
                                      data: X11Xdnd.encodeEnter(sourceWindow: source, targetVersion: target.version, typeAtoms: typeAtoms))
            case let .sendPosition(target, source, rootX, rootY, timestamp, action):
                ops.sendClientMessage(destination: target.proxy, window: target.window, type: atoms.position,
                                      data: X11Xdnd.encodePosition(sourceWindow: source, rootX: rootX, rootY: rootY,
                                                                   timestamp: timestamp, actionAtom: action.atom(atoms)))
            case let .sendLeave(target, source):
                ops.sendClientMessage(destination: target.proxy, window: target.window, type: atoms.leave,
                                      data: X11Xdnd.encodeLeave(sourceWindow: source))
            case let .sendDrop(target, source, timestamp):
                ops.sendClientMessage(destination: target.proxy, window: target.window, type: atoms.drop,
                                      data: X11Xdnd.encodeDrop(sourceWindow: source, timestamp: timestamp))
            case let .moveDragIcon(rootX, rootY):
                ops.moveDragIcon(rootX: rootX, rootY: rootY)
            case .ungrabAndHideIcon:
                ops.ungrabPointer()
                ops.ungrabKeyboard()
                ops.unmapWindow(sourceWindow)
                ops.destroyDragIcon()
            case let .replySelectionDirect(requestor, selection, targetAtom, property, time, format, dataType, bytes):
                let ok: Bool
                if format == 32 {
                    ok = ops.changeProperty32(window: requestor, property: property, type: dataType, values: words(bytes))
                } else {
                    ok = ops.changeProperty8(window: requestor, property: property, type: dataType, bytes: bytes)
                }
                ops.sendSelectionNotify(requestor: requestor, selection: selection, target: targetAtom,
                                        property: ok ? property : 0, time: time)
            case let .startSelectionIncr(requestor, selection, targetAtom, property, time, totalLen):
                ops.selectPropertyChange(window: requestor)
                let ok = ops.changeProperty32(window: requestor, property: property, type: atoms.incr, values: [totalLen])
                ops.sendSelectionNotify(requestor: requestor, selection: selection, target: targetAtom,
                                        property: ok ? property : 0, time: time)
            case let .writeIncrChunk(requestor, property, targetAtom, bytes):
                _ = ops.changeProperty8(window: requestor, property: property, type: targetAtom, bytes: bytes)
            case let .refuseSelection(requestor, selection, targetAtom, time):
                ops.sendSelectionNotify(requestor: requestor, selection: selection, target: targetAtom, property: 0, time: time)
            case let .scheduleTimeout(seconds):
                progress.deadline = now + seconds
            case let .complete(_, outcome):
                progress.deadline = nil
                progress.outcome = outcome
            case .flush:
                ops.flush()
            }
        }
    }

    /// Final teardown after the loop ends (`cleanup_setup`).
    public static func cleanup<Ops: X11XdndWireOps>(sourceWindow: UInt32, ops: inout Ops) {
        ops.ungrabPointer()
        ops.ungrabKeyboard()
        ops.unmapWindow(sourceWindow)
        ops.destroyDragIcon()
        ops.destroyWindow(sourceWindow)
        ops.flush()
    }

    /// Native-endian 32-bit words from `bytes` (`as_chunks::<4>` + `u32::from_ne_bytes`).
    static func words(_ bytes: [UInt8]) -> [UInt32] {
        var out: [UInt32] = []
        out.reserveCapacity(bytes.count / 4)
        var i = 0
        while i + 4 <= bytes.count {
            var w: UInt32 = 0
            withUnsafeMutableBytes(of: &w) { raw in
                for k in 0..<4 { raw[k] = bytes[i + k] }
            }
            out.append(w)
            i += 4
        }
        return out
    }

    /// UI-thread drag-out bookkeeping (`UiDragState`): monotonic ids, the live worker,
    /// pending `on_drag_end` callbacks, and worker-completed outcomes awaiting `pump`.
    public struct Registry: Sendable, Equatable {
        public struct Active: Sendable, Equatable {
            public var dragId: DragId
            public var originWindow: UInt32
        }

        public struct Completion: Sendable, Equatable {
            public var dragId: DragId
            public var outcome: DragOutcome
        }

        public private(set) var nextId: DragId = 1
        public private(set) var active: Active?
        /// Drag ids whose done callback has not run yet (insertion order).
        public private(set) var pending: [DragId] = []
        public private(set) var completed: [Completion] = []

        public init() {}

        /// Stops any prior worker before a new drag; returns the id whose callback gets `cancelled`.
        public mutating func replaceActive() -> DragId? {
            guard let old = active else { return nil }
            active = nil
            completed.removeAll { $0.dragId == old.dragId }
            return takePending(old.dragId)
        }

        /// Allocates the next drag id (wrapping, never 0) and records its pending callback.
        public mutating func allocate() -> DragId {
            let id = nextId
            nextId = max(nextId &+ 1, 1)
            pending.append(id)
            return id
        }

        /// Records the spawned worker for `dragId`.
        public mutating func activate(dragId: DragId, originWindow: UInt32) {
            active = Active(dragId: dragId, originWindow: originWindow)
        }

        /// Worker spawn failed: returns `dragId` if its callback must still report `cancelled`.
        public mutating func spawnFailed(_ dragId: DragId) -> DragId? {
            takePending(dragId)
        }

        /// Worker thread finished with `outcome` (pushed for the next `pump`).
        public mutating func workerCompleted(_ dragId: DragId, _ outcome: DragOutcome) {
            completed.append(Completion(dragId: dragId, outcome: outcome))
        }

        /// Drains worker outcomes, joins the matching worker, and returns callbacks to run.
        public mutating func pump() -> [Completion] {
            let outcomes = completed
            completed = []
            var ready: [Completion] = []
            for c in outcomes {
                if active?.dragId == c.dragId { active = nil }
                if takePending(c.dragId) != nil { ready.append(c) }
            }
            return ready
        }

        /// Origin window `xid` closed: stops its worker; returns the id to report `cancelled`.
        public mutating func cancelForWindow(_ xid: UInt32) -> DragId? {
            guard let worker = active, worker.originWindow == xid else { return nil }
            active = nil
            completed.removeAll { $0.dragId == worker.dragId }
            return takePending(worker.dragId)
        }

        /// Event-loop exit: stops any worker and returns every pending id to report `cancelled`.
        public mutating func shutdown() -> [DragId] {
            active = nil
            completed = []
            let ids = pending
            pending = []
            return ids
        }

        private mutating func takePending(_ id: DragId) -> DragId? {
            guard let idx = pending.firstIndex(of: id) else { return nil }
            pending.remove(at: idx)
            return id
        }
    }
}

/// Server queries made while decoding X events (`find_xdnd_target`, own-window registry,
/// `QueryPointer`).
public protocol X11XdndWireQueries {
    func findTarget(rootX: Int16, rootY: Int16) -> X11XdndMachine.TargetInfo?
    func isOwnWindow(_ xid: UInt32) -> Bool
    func queryPointer() -> (rootX: Int16, rootY: Int16, mask: UInt16)?
}

/// Ordered X11 requests issued while executing machine effects.
public protocol X11XdndWireOps {
    /// `SendEvent(destination)` of a format-32 `ClientMessage` addressed to `window`.
    mutating func sendClientMessage(destination: UInt32, window: UInt32, type: UInt32, data: [UInt32])
    mutating func changeProperty32(window: UInt32, property: UInt32, type: UInt32, values: [UInt32]) -> Bool
    mutating func changeProperty8(window: UInt32, property: UInt32, type: UInt32, bytes: [UInt8]) -> Bool
    /// `SendEvent(requestor)` of `SelectionNotify` (`property == 0` means refused).
    mutating func sendSelectionNotify(requestor: UInt32, selection: UInt32, target: UInt32, property: UInt32, time: UInt32)
    /// Selects `PropertyChange` events on `window` (ICCCM `INCR`).
    mutating func selectPropertyChange(window: UInt32)
    mutating func ungrabPointer()
    mutating func ungrabKeyboard()
    mutating func unmapWindow(_ window: UInt32)
    mutating func destroyWindow(_ window: UInt32)
    /// Moves the floating drag icon (no-op when none).
    mutating func moveDragIcon(rootX: Int16, rootY: Int16)
    /// Destroys the floating drag icon (no-op when none).
    mutating func destroyDragIcon()
    mutating func flush()
}

// MARK: - Server queries (`drag_source/x11_ops.rs`)

/// Pure parts of the X11 drag-source server ops: modifier masks, Escape keycode discovery,
/// offer atom interning, XDND source-window properties, and window-tree target lookup.
public enum X11XdndOps {
    public static let xkEscape: UInt32 = 0xFF1B
    public static let maxTreeDepth = 64
    /// X11 predefined `STRING` type atom ID.
    public static let x11StringType: UInt32 = 31
    /// X11 predefined `WINDOW` type atom ID.
    public static let x11WindowType: UInt32 = 33

    /// X11 `KeyButMask` bits.
    public enum KeyButMask {
        public static let shift: UInt16 = 1 << 0
        public static let lock: UInt16 = 1 << 1
        public static let control: UInt16 = 1 << 2
        public static let mod1: UInt16 = 1 << 3
        public static let mod4: UInt16 = 1 << 6
        public static let button1: UInt16 = 1 << 8
    }

    /// `mods_from_mask`: Shift, Control, Mod1 (Alt), Mod4 (Super/logo).
    public static func modsFromMask(_ mask: UInt16) -> Mods {
        Mods(
            shift: mask & KeyButMask.shift != 0,
            ctrl: mask & KeyButMask.control != 0,
            alt: mask & KeyButMask.mod1 != 0,
            logo: mask & KeyButMask.mod4 != 0
        )
    }

    /// First keycode whose keysym row contains `XK_Escape` (`find_escape_keycode`).
    public static func findEscapeKeycode(minKeycode: UInt8, maxKeycode: UInt8, keysymsPerKeycode: UInt8, keysyms: [UInt32]) -> UInt8? {
        guard maxKeycode >= minKeycode else { return nil }
        let per = Int(keysymsPerKeycode)
        guard per > 0 else { return nil }
        var idx = 0
        var start = 0
        while start + per <= keysyms.count {
            if keysyms[start..<(start + per)].contains(xkEscape) {
                return UInt8(exactly: Int(minKeycode) + idx)
            }
            idx += 1
            start += per
        }
        return nil
    }

    /// Largest direct (non-`INCR`) selection reply: `max_request_bytes / 4` clamped to `4096...262144`.
    public static func maxDirectBytes(maximumRequestBytes: Int) -> Int {
        min(max(maximumRequestBytes / 4, 4096), 262_144)
    }

    /// Interns offered MIME names into deduplicated non-zero target atoms; `nil` if any intern
    /// fails or nothing remains.
    public static func internOffers(_ offers: [WaylandDragMime.OfferedMime], intern: (String) -> UInt32?) -> [X11XdndMachine.Offer]? {
        var out: [X11XdndMachine.Offer] = []
        for offer in offers {
            guard let atom = intern(offer.mime) else { return nil }
            if atom != 0 && !out.contains(where: { $0.atom == atom }) {
                out.append(X11XdndMachine.Offer(atom: atom, bytes: offer.bytes, lazyPayload: offer.lazyPayload))
            }
        }
        return out.isEmpty ? nil : out
    }

    /// One property write on the source window.
    public enum PropertyWrite: Sendable, Equatable {
        case atoms32(property: UInt32, type: UInt32, values: [UInt32])
        case bytes8(property: UInt32, type: UInt32, bytes: [UInt8])
    }

    /// `XdndTypeList` plus (when non-empty) `XdndActionList` / `XdndActionDescription`.
    public static func xdndPropertyWrites(atoms: X11Xdnd.Atoms, offeredOps: X11Xdnd.Operations, offers: [X11XdndMachine.Offer]) -> [PropertyWrite] {
        var writes: [PropertyWrite] = [.atoms32(property: atoms.typeList, type: X11XdndMachine.x11AtomType, values: offers.map(\.atom))]
        let (actionAtoms, desc) = X11Xdnd.Action.actionList(offeredOps, atoms)
        if !actionAtoms.isEmpty {
            writes.append(.atoms32(property: atoms.actionList, type: X11XdndMachine.x11AtomType, values: actionAtoms))
            writes.append(.bytes8(property: atoms.actionDescription, type: x11StringType, bytes: desc))
        }
        return writes
    }

    /// Viewability and geometry of a top-level child of root.
    public struct WindowGeometry: Sendable, Equatable {
        public var viewable: Bool
        public var x: Int16
        public var y: Int16
        public var width: UInt16
        public var height: UInt16
        public var borderWidth: UInt16

        public init(viewable: Bool, x: Int16, y: Int16, width: UInt16, height: UInt16, borderWidth: UInt16 = 0) {
            self.viewable = viewable
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.borderWidth = borderWidth
        }
    }

    /// `GetProperty` reply (format and 32-bit values).
    public struct Property32: Sendable, Equatable {
        public var format: UInt8
        public var values: [UInt32]

        public init(format: UInt8, values: [UInt32]) {
            self.format = format
            self.values = values
        }
    }

    /// Walks the window tree from `root` at `(rootX, rootY)` to the first XDND-aware window
    /// (skipping `sourceWindow` / `iconWindow`), validating `XdndProxy` when set.
    public static func findXdndTarget<Q: X11XdndTreeQuery>(
        _ q: Q, root: UInt32, rootX: Int16, rootY: Int16,
        sourceWindow: UInt32, iconWindow: UInt32, atoms: X11Xdnd.Atoms
    ) -> X11XdndMachine.TargetInfo? {
        guard var cur = topmostChildAt(q, root: root, rootX: rootX, rootY: rootY, skipA: sourceWindow, skipB: iconWindow) else {
            return nil
        }
        for _ in 0..<maxTreeDepth {
            if let info = queryXdndAware(q, window: cur, atoms: atoms) { return info }
            guard let next = q.translateCoordinates(src: root, dst: cur, x: rootX, y: rootY) else { return nil }
            if next == 0 || next == cur || next == sourceWindow || next == iconWindow { break }
            cur = next
        }
        return nil
    }

    static func topmostChildAt<Q: X11XdndTreeQuery>(_ q: Q, root: UInt32, rootX: Int16, rootY: Int16, skipA: UInt32, skipB: UInt32) -> UInt32? {
        guard let child = q.translateCoordinates(src: root, dst: root, x: rootX, y: rootY) else { return nil }
        if child == 0 { return root }
        if child != skipA && child != skipB { return child }
        // Our click-through preview was topmost; walk root's children top-to-bottom beneath it.
        guard let children = q.queryTreeChildren(root) else { return nil }
        let px = Int32(rootX)
        let py = Int32(rootY)
        for win in children.reversed() where win != skipA && win != skipB {
            guard let g = q.windowGeometry(win), g.viewable else { continue }
            let x0 = Int32(g.x)
            let y0 = Int32(g.y)
            let x1 = x0 + Int32(g.width) + 2 * Int32(g.borderWidth)
            let y1 = y0 + Int32(g.height) + 2 * Int32(g.borderWidth)
            if px >= x0 && px < x1 && py >= y0 && py < y1 { return win }
        }
        return root
    }

    /// `XdndProxy` first (must point back to itself and hold `XdndAware`), then `XdndAware`.
    public static func queryXdndAware<Q: X11XdndTreeQuery>(_ q: Q, window: UInt32, atoms: X11Xdnd.Atoms) -> X11XdndMachine.TargetInfo? {
        if let r = q.property32(window: window, property: atoms.proxy, type: x11WindowType), r.format == 32,
           let proxy = r.values.first, proxy != 0, proxy != window,
           let rp = q.property32(window: proxy, property: atoms.proxy, type: x11WindowType), rp.format == 32,
           rp.values.first == proxy,
           let version = readAwareVersion(q, window: proxy, awareAtom: atoms.aware) {
            return X11XdndMachine.TargetInfo(window: window, proxy: proxy, version: version)
        }
        guard let version = readAwareVersion(q, window: window, awareAtom: atoms.aware) else { return nil }
        return X11XdndMachine.TargetInfo(window: window, proxy: window, version: version)
    }

    static func readAwareVersion<Q: X11XdndTreeQuery>(_ q: Q, window: UInt32, awareAtom: UInt32) -> UInt32? {
        guard let r = q.property32(window: window, property: awareAtom, type: X11XdndMachine.x11AtomType), r.format == 32 else {
            return nil
        }
        return X11Xdnd.parseXdndAwareVersion(r.values)
    }
}

/// Window-tree queries used by `X11XdndOps.findXdndTarget`.
public protocol X11XdndTreeQuery {
    /// `TranslateCoordinates(src, dst, x, y).child` (`0` = none); `nil` on error.
    func translateCoordinates(src: UInt32, dst: UInt32, x: Int16, y: Int16) -> UInt32?
    /// `QueryTree(window).children` bottom-to-top; `nil` on error.
    func queryTreeChildren(_ window: UInt32) -> [UInt32]?
    /// Map state and geometry; `nil` on error.
    func windowGeometry(_ window: UInt32) -> X11XdndOps.WindowGeometry?
    /// `GetProperty(window, property, type, 0, 1)`; `nil` on error.
    func property32(window: UInt32, property: UInt32, type: UInt32) -> X11XdndOps.Property32?
}
