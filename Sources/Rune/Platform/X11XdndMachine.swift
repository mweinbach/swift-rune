import Foundation

// =============================================================================
// X11 XDND v5 drag-out state machine (`platform/x11/drag_source/machine.rs`,
// upstream f173f448f).
//
// Tracks `Idle -> Dragging -> WaitingStatusOnDrop | Dropped -> Idle`, enforces
// XDND v5 `XdndPosition` / `XdndStatus` synchronization (coalescing moves while
// awaiting status and honouring suppression rectangles), mutes own-app windows
// when `!withinApp`, serves ICCCM `SelectionRequest`s (`TARGETS`, `TIMESTAMP`,
// direct payloads, and bounded `INCR` transfers), and guarantees `complete`
// fires at most once across every exit path.
// =============================================================================

/// Explicit cross-platform state machine for an X11 XDND v5 drag-out session.
public enum X11XdndMachine {
    /// Seconds to wait for a pending first `XdndStatus` after mouse release before cancelling.
    public static let statusBeforeDropTimeout: Double = 0.5
    /// Seconds to wait in `dropped` for `XdndFinished` on a concrete action.
    public static let dropFinishTimeout: Double = 10
    /// Longer finish window when `XdndActionAsk` may open a target popup menu.
    public static let askFinishTimeout: Double = 60
    /// Maximum concurrent ICCCM `INCR` transfers per drag session.
    public static let maxConcurrentIncr = 8
    /// X11 predefined `ATOM` type atom ID.
    public static let x11AtomType: UInt32 = 4
    /// X11 predefined `INTEGER` type atom ID.
    public static let x11IntegerType: UInt32 = 19

    /// Monotonic identifier for one X11 drag-out session.
    public typealias DragId = UInt64
    public typealias Action = X11Xdnd.Action

    /// Discovered XDND-aware target window (plus its validated `XdndProxy`, equal to `window`
    /// when no proxy is set) and negotiated protocol version (`1...5`).
    public struct TargetInfo: Sendable, Equatable, Hashable {
        public var window: UInt32
        public var proxy: UInt32
        public var version: UInt32

        public init(window: UInt32, proxy: UInt32, version: UInt32) {
            self.window = window
            self.proxy = proxy
            self.version = version
        }
    }

    /// Coalesced pointer/modifier update held while awaiting `XdndStatus`.
    public struct PendingMove: Sendable, Equatable {
        public var rootX: Int16
        public var rootY: Int16
        public var timestamp: UInt32
        public var action: Action
    }

    /// Per-target hover state while `dragging` over an XDND-aware window.
    public struct TargetHover: Sendable, Equatable {
        public var target: TargetInfo
        public var waitingStatus: Bool
        public var receivedStatus: Bool
        public var accepted: Bool
        public var acceptedAction: Action
        public var lastSentAction: Action
        public var suppressRect: X11Xdnd.Rect?
        public var pendingMove: PendingMove?
    }

    /// One offered target atom and its payload bytes.
    public struct Offer: Sendable, Equatable {
        public var atom: UInt32
        public var bytes: [UInt8]

        public var lazyPayload: WaylandDragMime.LazyPayload?

        public init(atom: UInt32, bytes: [UInt8], lazyPayload: WaylandDragMime.LazyPayload? = nil) {
            self.atom = atom
            self.bytes = bytes
            self.lazyPayload = lazyPayload
        }

        func resolve() -> [UInt8]? {
            if let lazyPayload { return lazyPayload.resolve() }
            return bytes
        }
    }

    /// In-flight ICCCM `INCR` multi-chunk selection transfer.
    public struct IncrTransfer: Sendable, Equatable {
        public var requestor: UInt32
        public var property: UInt32
        public var targetAtom: UInt32
        public var payload: [UInt8]
        public var offset: Int
        public var chunkSize: Int
    }

    /// Shared immutable drag-session payload alive across `dragging`, `waitingStatusOnDrop`, `dropped`.
    public struct SessionData: Sendable, Equatable {
        public var dragId: DragId
        public var originWindow: UInt32
        public var sourceWindow: UInt32
        public var timestamp: UInt32
        public var offeredOps: X11Xdnd.Operations
        public var withinApp: Bool
        public var offers: [Offer]
        public var maxDirectBytes: Int
        public var incr: [IncrTransfer]

        var typeAtoms: [UInt32] { offers.map(\.atom) }
    }

    /// Active dragging state while pointer and keyboard are grabbed.
    public struct DraggingSession: Sendable, Equatable {
        public var data: SessionData
        public var hover: TargetHover?
    }

    /// Post-release state waiting briefly for the target's first `XdndStatus` before `XdndDrop`.
    public struct WaitingDropSession: Sendable, Equatable {
        public var data: SessionData
        public var target: TargetInfo
        public var dropTimestamp: UInt32
    }

    /// Post-`XdndDrop` state awaiting `XdndFinished` while serving selection requests.
    public struct DroppedSession: Sendable, Equatable {
        public var data: SessionData
        public var target: TargetInfo
        public var statusAction: Action
    }

    /// Explicit lifecycle state of an X11 XDND v5 drag source.
    public enum State: Sendable, Equatable {
        case idle
        case dragging(DraggingSession)
        case waitingStatusOnDrop(WaitingDropSession)
        case dropped(DroppedSession)

        public var isIdle: Bool {
            if case .idle = self { return true }
            return false
        }

        public var activeDragId: DragId? { data?.dragId }

        /// The target version active for decoding `XdndFinished`, if in `dropped`.
        public var droppedTargetVersion: UInt32? {
            if case .dropped(let s) = self { return s.target.version }
            return nil
        }

        public var data: SessionData? {
            switch self {
            case .idle: return nil
            case .dragging(let s): return s.data
            case .waitingStatusOnDrop(let s): return s.data
            case .dropped(let s): return s.data
            }
        }

        mutating func setData(_ data: SessionData) {
            switch self {
            case .idle: break
            case .dragging(var s): s.data = data; self = .dragging(s)
            case .waitingStatusOnDrop(var s): s.data = data; self = .waitingStatusOnDrop(s)
            case .dropped(var s): s.data = data; self = .dropped(s)
            }
        }
    }

    /// Inputs stepping `State`.
    public enum Event: Sendable, Equatable {
        case start(
            dragId: DragId,
            originWindow: UInt32,
            sourceWindow: UInt32,
            timestamp: UInt32,
            offeredOps: X11Xdnd.Operations,
            withinApp: Bool,
            offers: [Offer],
            maxDirectBytes: Int
        )
        case pointerMotion(rootX: Int16, rootY: Int16, timestamp: UInt32, mods: Mods, target: TargetInfo?, isOwnWindow: Bool)
        case modifiersChanged(rootX: Int16, rootY: Int16, timestamp: UInt32, mods: Mods)
        case xdndStatus(target: UInt32, accepted: Bool, wantPosition: Bool, suppressRect: X11Xdnd.Rect?, action: Action)
        case buttonReleased(timestamp: UInt32)
        case escapePressed
        case selectionRequest(requestor: UInt32, selection: UInt32, targetAtom: UInt32, property: UInt32, time: UInt32)
        case propertyDeleted(window: UInt32, property: UInt32)
        case selectionClear
        case xdndFinished(target: UInt32, accepted: Bool, action: Action)
        case timeout
        case originWindowClosed(window: UInt32)
        case displayLost
        case shutdown
    }

    /// Ordered side effects returned by `step` for the X11 wire driver to execute.
    public enum Effect: Sendable, Equatable {
        case sendEnter(target: TargetInfo, sourceWindow: UInt32, typeAtoms: [UInt32])
        case sendPosition(target: TargetInfo, sourceWindow: UInt32, rootX: Int16, rootY: Int16, timestamp: UInt32, action: Action)
        case sendLeave(target: TargetInfo, sourceWindow: UInt32)
        case sendDrop(target: TargetInfo, sourceWindow: UInt32, timestamp: UInt32)
        case moveDragIcon(rootX: Int16, rootY: Int16)
        case ungrabAndHideIcon
        case replySelectionDirect(
            requestor: UInt32,
            selection: UInt32,
            targetAtom: UInt32,
            property: UInt32,
            time: UInt32,
            format: UInt8,
            dataType: UInt32,
            bytes: [UInt8]
        )
        case startSelectionIncr(requestor: UInt32, selection: UInt32, targetAtom: UInt32, property: UInt32, time: UInt32, totalLen: UInt32)
        case writeIncrChunk(requestor: UInt32, property: UInt32, targetAtom: UInt32, bytes: [UInt8])
        case refuseSelection(requestor: UInt32, selection: UInt32, targetAtom: UInt32, time: UInt32)
        /// Arm the single session deadline `seconds` from now.
        case scheduleTimeout(seconds: Double)
        case complete(dragId: DragId, outcome: DragOutcome)
        case flush
    }

    static func finishTimeout(_ action: Action, _ offered: X11Xdnd.Operations) -> Double {
        (action == .ask || offered.contains(.ask)) ? askFinishTimeout : dropFinishTimeout
    }

    /// Native-endian bytes of `value` (`u32::to_ne_bytes`).
    static func neBytes(_ value: UInt32) -> [UInt8] {
        withUnsafeBytes(of: value) { Array($0) }
    }

    static func cancelActive(_ state: inout State, outcome: DragOutcome = .cancelled, flush: Bool, _ out: inout [Effect]) {
        let old = state
        state = .idle
        switch old {
        case .idle:
            break
        case .dragging(let s):
            if flush {
                out.append(.ungrabAndHideIcon)
                if let h = s.hover {
                    out.append(.sendLeave(target: h.target, sourceWindow: s.data.sourceWindow))
                }
            }
            out.append(.complete(dragId: s.data.dragId, outcome: outcome))
            if flush { out.append(.flush) }
        case .waitingStatusOnDrop(let s):
            if flush {
                out.append(.sendLeave(target: s.target, sourceWindow: s.data.sourceWindow))
            }
            out.append(.complete(dragId: s.data.dragId, outcome: outcome))
            if flush { out.append(.flush) }
        case .dropped(let s):
            out.append(.complete(dragId: s.data.dragId, outcome: outcome))
            if flush { out.append(.flush) }
        }
    }

    static func suppressed(_ x: Int16, _ y: Int16, _ action: Action, _ h: TargetHover) -> Bool {
        guard action == h.lastSentAction, let r = h.suppressRect else { return false }
        return X11Xdnd.pointInRect(Int32(x), Int32(y), r)
    }

    /// Advances `state` by `event` and returns the ordered side effects to perform.
    public static func step(_ state: inout State, atoms: X11Xdnd.Atoms, event: Event) -> [Effect] {
        var out: [Effect] = []
        switch event {
        case let .start(dragId, originWindow, sourceWindow, timestamp, offeredOps, withinApp, offers, maxDirectBytes):
            if !state.isIdle {
                cancelActive(&state, flush: true, &out)
            }
            if offers.isEmpty {
                out.append(.complete(dragId: dragId, outcome: .cancelled))
                return out
            }
            state = .dragging(DraggingSession(
                data: SessionData(
                    dragId: dragId,
                    originWindow: originWindow,
                    sourceWindow: sourceWindow,
                    timestamp: timestamp,
                    offeredOps: offeredOps,
                    withinApp: withinApp,
                    offers: offers,
                    maxDirectBytes: max(maxDirectBytes, 1024),
                    incr: []
                ),
                hover: nil
            ))

        case let .pointerMotion(rootX, rootY, timestamp, mods, target, isOwnWindow):
            guard case .dragging(var s) = state else { return out }
            out.append(.moveDragIcon(rootX: rootX, rootY: rootY))
            let effectiveTarget = (isOwnWindow && !s.data.withinApp) ? nil : target
            let action = Action.resolveForMods(s.data.offeredOps, mods)
            let sameTarget: Bool
            switch (s.hover, effectiveTarget) {
            case let (h?, t?): sameTarget = h.target.window == t.window
            case (nil, nil): sameTarget = true
            default: sameTarget = false
            }
            if !sameTarget {
                if let old = s.hover {
                    s.hover = nil
                    out.append(.sendLeave(target: old.target, sourceWindow: s.data.sourceWindow))
                }
                if let t = effectiveTarget {
                    out.append(.sendEnter(target: t, sourceWindow: s.data.sourceWindow, typeAtoms: s.data.typeAtoms))
                    out.append(.sendPosition(target: t, sourceWindow: s.data.sourceWindow, rootX: rootX, rootY: rootY, timestamp: timestamp, action: action))
                    s.hover = TargetHover(
                        target: t,
                        waitingStatus: true,
                        receivedStatus: false,
                        accepted: false,
                        acceptedAction: .none,
                        lastSentAction: action,
                        suppressRect: nil,
                        pendingMove: nil
                    )
                }
                out.append(.flush)
            } else if var h = s.hover {
                if h.waitingStatus {
                    h.pendingMove = PendingMove(rootX: rootX, rootY: rootY, timestamp: timestamp, action: action)
                } else if !suppressed(rootX, rootY, action, h) {
                    h.waitingStatus = true
                    h.lastSentAction = action
                    out.append(.sendPosition(target: h.target, sourceWindow: s.data.sourceWindow, rootX: rootX, rootY: rootY, timestamp: timestamp, action: action))
                    out.append(.flush)
                }
                s.hover = h
            } else {
                out.append(.flush)
            }
            state = .dragging(s)

        case let .modifiersChanged(rootX, rootY, timestamp, mods):
            guard case .dragging(var s) = state, var h = s.hover else { return out }
            let action = Action.resolveForMods(s.data.offeredOps, mods)
            if action == h.lastSentAction { return out }
            if h.waitingStatus {
                h.pendingMove = PendingMove(rootX: rootX, rootY: rootY, timestamp: timestamp, action: action)
            } else {
                h.waitingStatus = true
                h.lastSentAction = action
                out.append(.sendPosition(target: h.target, sourceWindow: s.data.sourceWindow, rootX: rootX, rootY: rootY, timestamp: timestamp, action: action))
                out.append(.flush)
            }
            s.hover = h
            state = .dragging(s)

        case let .xdndStatus(target, accepted, wantPosition, suppressRect, action):
            switch state {
            case .dragging(var s):
                guard var h = s.hover, h.target.window == target else { return out }
                h.waitingStatus = false
                h.receivedStatus = true
                h.accepted = accepted
                h.acceptedAction = accepted ? action : .none
                h.suppressRect = (accepted && !wantPosition) ? suppressRect : nil
                if let pm = h.pendingMove {
                    h.pendingMove = nil
                    if !suppressed(pm.rootX, pm.rootY, pm.action, h) {
                        h.waitingStatus = true
                        h.lastSentAction = pm.action
                        out.append(.sendPosition(target: h.target, sourceWindow: s.data.sourceWindow, rootX: pm.rootX, rootY: pm.rootY, timestamp: pm.timestamp, action: pm.action))
                        out.append(.flush)
                    }
                }
                s.hover = h
                state = .dragging(s)
            case .waitingStatusOnDrop(let wd):
                guard wd.target.window == target else { return out }
                state = .idle
                if accepted {
                    let timeout = finishTimeout(action, wd.data.offeredOps)
                    out.append(.sendDrop(target: wd.target, sourceWindow: wd.data.sourceWindow, timestamp: wd.dropTimestamp))
                    out.append(.scheduleTimeout(seconds: timeout))
                    out.append(.flush)
                    state = .dropped(DroppedSession(data: wd.data, target: wd.target, statusAction: action))
                } else {
                    out.append(.sendLeave(target: wd.target, sourceWindow: wd.data.sourceWindow))
                    out.append(.complete(dragId: wd.data.dragId, outcome: .notAccepted))
                    out.append(.flush)
                }
            case .idle, .dropped:
                break
            }

        case let .buttonReleased(timestamp):
            guard case .dragging(let s) = state else { return out }
            state = .idle
            out.append(.ungrabAndHideIcon)
            if let h = s.hover, h.accepted {
                let timeout = finishTimeout(h.acceptedAction, s.data.offeredOps)
                out.append(.sendDrop(target: h.target, sourceWindow: s.data.sourceWindow, timestamp: timestamp))
                out.append(.scheduleTimeout(seconds: timeout))
                out.append(.flush)
                state = .dropped(DroppedSession(data: s.data, target: h.target, statusAction: h.acceptedAction))
            } else if let h = s.hover, h.waitingStatus && !h.receivedStatus {
                out.append(.scheduleTimeout(seconds: statusBeforeDropTimeout))
                out.append(.flush)
                state = .waitingStatusOnDrop(WaitingDropSession(data: s.data, target: h.target, dropTimestamp: timestamp))
            } else if let h = s.hover {
                out.append(.sendLeave(target: h.target, sourceWindow: s.data.sourceWindow))
                out.append(.complete(dragId: s.data.dragId, outcome: .notAccepted))
                out.append(.flush)
            } else {
                out.append(.complete(dragId: s.data.dragId, outcome: .notAccepted))
                out.append(.flush)
            }

        case .escapePressed:
            if case .dragging = state {
                cancelActive(&state, outcome: .escaped, flush: true, &out)
            }

        case let .selectionRequest(requestor, selection, targetAtom, property, time):
            guard var data = state.data else {
                out.append(.refuseSelection(requestor: requestor, selection: selection, targetAtom: targetAtom, time: time))
                out.append(.flush)
                return out
            }
            if selection != atoms.selection {
                out.append(.refuseSelection(requestor: requestor, selection: selection, targetAtom: targetAtom, time: time))
                out.append(.flush)
                return out
            }
            // ICCCM 2.2: obsolete requestors may pass property == None; use the target atom instead.
            let destProp = property == 0 ? targetAtom : property
            if targetAtom == atoms.targets {
                var list: [UInt32] = [atoms.targets, atoms.timestamp]
                for offer in data.offers where !list.contains(offer.atom) {
                    list.append(offer.atom)
                }
                out.append(.replySelectionDirect(
                    requestor: requestor, selection: selection, targetAtom: targetAtom, property: destProp,
                    time: time, format: 32, dataType: x11AtomType, bytes: list.flatMap(neBytes)
                ))
                out.append(.flush)
                return out
            }
            if targetAtom == atoms.timestamp {
                out.append(.replySelectionDirect(
                    requestor: requestor, selection: selection, targetAtom: targetAtom, property: destProp,
                    time: time, format: 32, dataType: x11IntegerType, bytes: neBytes(data.timestamp)
                ))
                out.append(.flush)
                return out
            }
            guard let payload = data.offers.first(where: { $0.atom == targetAtom })?.resolve() else {
                out.append(.refuseSelection(requestor: requestor, selection: selection, targetAtom: targetAtom, time: time))
                out.append(.flush)
                return out
            }
            if payload.count <= data.maxDirectBytes {
                out.append(.replySelectionDirect(
                    requestor: requestor, selection: selection, targetAtom: targetAtom, property: destProp,
                    time: time, format: 8, dataType: targetAtom, bytes: payload
                ))
            } else if data.incr.count < maxConcurrentIncr {
                let totalLen = UInt32(clamping: payload.count)
                data.incr.removeAll { $0.requestor == requestor && $0.property == destProp }
                data.incr.append(IncrTransfer(
                    requestor: requestor, property: destProp, targetAtom: targetAtom,
                    payload: payload, offset: 0, chunkSize: data.maxDirectBytes
                ))
                state.setData(data)
                out.append(.startSelectionIncr(
                    requestor: requestor, selection: selection, targetAtom: targetAtom,
                    property: destProp, time: time, totalLen: totalLen
                ))
            } else {
                out.append(.refuseSelection(requestor: requestor, selection: selection, targetAtom: targetAtom, time: time))
            }
            out.append(.flush)

        case let .propertyDeleted(window, property):
            guard var data = state.data,
                  let pos = data.incr.firstIndex(where: { $0.requestor == window && $0.property == property }) else {
                return out
            }
            var xfer = data.incr[pos]
            if xfer.offset < xfer.payload.count {
                let end = min(xfer.offset + xfer.chunkSize, xfer.payload.count)
                let chunk = Array(xfer.payload[xfer.offset..<end])
                xfer.offset = end
                data.incr[pos] = xfer
                out.append(.writeIncrChunk(requestor: xfer.requestor, property: xfer.property, targetAtom: xfer.targetAtom, bytes: chunk))
            } else {
                out.append(.writeIncrChunk(requestor: xfer.requestor, property: xfer.property, targetAtom: xfer.targetAtom, bytes: []))
                data.incr.remove(at: pos)
            }
            state.setData(data)
            out.append(.flush)

        case let .xdndFinished(target, accepted, action):
            guard case .dropped(let d) = state, d.target.window == target else { return out }
            state = .idle
            let outcome = Action.finishedOutcome(
                accepted: accepted,
                finishedAction: action,
                statusAction: d.statusAction,
                offered: d.data.offeredOps,
                targetVersion: d.target.version
            )
            out.append(.complete(dragId: d.data.dragId, outcome: outcome))
            out.append(.flush)

        case .selectionClear:
            cancelActive(&state, flush: true, &out)

        case .timeout:
            switch state {
            case .waitingStatusOnDrop, .dropped: cancelActive(&state, flush: true, &out)
            default: break
            }

        case let .originWindowClosed(window):
            if let data = state.data, data.originWindow == window {
                cancelActive(&state, flush: true, &out)
            }

        case .displayLost:
            cancelActive(&state, flush: false, &out)

        case .shutdown:
            cancelActive(&state, flush: true, &out)
        }
        return out
    }
}
