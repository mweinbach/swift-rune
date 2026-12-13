import Foundation

// =============================================================================
// X11 XDND v5 drag-out: wire encoding, action atom mapping, and X11 MIME offer
// assembly (`platform/x11/drag_source/protocol.rs`, upstream f173f448f).
//
// swift-rune's live Linux X11 drag-out runs through GTK (`CRuneDesktopServices/
// x11_drag.c`). This file ports upstream's pure, platform-independent XDND
// protocol logic so every encoding and negotiation rule is unit-tested on every
// host without an X server.
// =============================================================================

/// Cross-platform XDND v5 wire encoding, action atom mapping, and X11 MIME offer assembly.
public enum X11Xdnd {
    /// Highest XDND protocol version spoken by Rune's X11 drag source.
    public static let xdndVersion: UInt32 = 5

    /// X11 `UTF8_STRING` target name offered alongside `text/plain;charset=utf-8` for X11 apps.
    public static let targetXDS = "XdndDirectSave0"
    public static let targetUTF8String = "UTF8_STRING"

    // MARK: Atoms

    /// Interned X11 atom IDs required by an XDND v5 drag-out session.
    public struct Atoms: Sendable, Equatable, Hashable {
        public var aware: UInt32
        public var selection: UInt32
        public var enter: UInt32
        public var position: UInt32
        public var status: UInt32
        public var typeList: UInt32
        public var actionList: UInt32
        public var actionDescription: UInt32
        public var drop: UInt32
        public var leave: UInt32
        public var finished: UInt32
        public var proxy: UInt32
        public var actionCopy: UInt32
        public var actionMove: UInt32
        public var actionLink: UInt32
        public var actionAsk: UInt32
        public var actionPrivate: UInt32
        public var targets: UInt32
        public var timestamp: UInt32
        public var incr: UInt32

        public init(
            aware: UInt32, selection: UInt32, enter: UInt32, position: UInt32, status: UInt32,
            typeList: UInt32, actionList: UInt32, actionDescription: UInt32, drop: UInt32,
            leave: UInt32, finished: UInt32, proxy: UInt32, actionCopy: UInt32, actionMove: UInt32,
            actionLink: UInt32, actionAsk: UInt32, actionPrivate: UInt32, targets: UInt32,
            timestamp: UInt32, incr: UInt32
        ) {
            self.aware = aware
            self.selection = selection
            self.enter = enter
            self.position = position
            self.status = status
            self.typeList = typeList
            self.actionList = actionList
            self.actionDescription = actionDescription
            self.drop = drop
            self.leave = leave
            self.finished = finished
            self.proxy = proxy
            self.actionCopy = actionCopy
            self.actionMove = actionMove
            self.actionLink = actionLink
            self.actionAsk = actionAsk
            self.actionPrivate = actionPrivate
            self.targets = targets
            self.timestamp = timestamp
            self.incr = incr
        }

        /// Atom names interned by `x11_ops::intern_xdnd_atoms`, in field order.
        public static let names: [String] = [
            "XdndAware", "XdndSelection", "XdndEnter", "XdndPosition", "XdndStatus",
            "XdndTypeList", "XdndActionList", "XdndActionDescription", "XdndDrop", "XdndLeave",
            "XdndFinished", "XdndProxy", "XdndActionCopy", "XdndActionMove", "XdndActionLink",
            "XdndActionAsk", "XdndActionPrivate", "TARGETS", "TIMESTAMP", "INCR",
        ]

        /// Interns every name in `names` through `intern`; `nil` if any lookup fails.
        public init?(intern: (String) -> UInt32?) {
            var ids: [UInt32] = []
            ids.reserveCapacity(Self.names.count)
            for name in Self.names {
                guard let id = intern(name) else { return nil }
                ids.append(id)
            }
            self.init(
                aware: ids[0], selection: ids[1], enter: ids[2], position: ids[3], status: ids[4],
                typeList: ids[5], actionList: ids[6], actionDescription: ids[7], drop: ids[8],
                leave: ids[9], finished: ids[10], proxy: ids[11], actionCopy: ids[12],
                actionMove: ids[13], actionLink: ids[14], actionAsk: ids[15], actionPrivate: ids[16],
                targets: ids[17], timestamp: ids[18], incr: ids[19]
            )
        }
    }

    // MARK: Operations

    /// Upstream `DragOperations` bit set (Copy/Move/Link/Ask) as seen by the X11 drag source.
    ///
    /// Swift's `DragOperation` has no `Ask` bit, so the XDND port carries its own faithful set
    /// (bits match upstream `DragOperation::bit`) plus a lossless bridge from `DragOperation`.
    public struct Operations: OptionSet, Sendable, Hashable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        public static let copy = Operations(rawValue: 1)
        public static let move = Operations(rawValue: 2)
        public static let link = Operations(rawValue: 4)
        public static let ask = Operations(rawValue: 8)
        /// `DragOperations::ALL` (Copy | Move | Link; never Ask).
        public static let all: Operations = [.copy, .move, .link]

        /// Bridges Swift's `DragOperation` (Copy/Move/Link/Ask; `generic` has no XDND action).
        public init(_ operations: DragOperation) {
            var set: Operations = []
            if operations.contains(.copy) { set.insert(.copy) }
            if operations.contains(.move) { set.insert(.move) }
            if operations.contains(.link) { set.insert(.link) }
            if operations.contains(.ask) { set.insert(.ask) }
            self = set
        }

        /// Standard desktop modifier resolution (`DragOperations::resolve`): `Ctrl+Shift` or `Alt`
        /// prefers Link, `Shift` prefers Move, `Ctrl` prefers Copy, then Copy, Move, Link, Ask.
        public func resolve(_ mods: Mods) -> Operations? {
            if isEmpty { return nil }
            if (mods.alt || (mods.ctrl && mods.shift)) && contains(.link) { return .link }
            if mods.shift && !mods.ctrl && contains(.move) { return .move }
            if mods.ctrl && !mods.shift && contains(.copy) { return .copy }
            if contains(.copy) { return .copy }
            if contains(.move) { return .move }
            if contains(.link) { return .link }
            if contains(.ask) { return .ask }
            return nil
        }
    }

    // MARK: Actions

    /// XDND action atom abstraction independent of live X server atom numbering.
    public enum Action: Sendable, Equatable, Hashable, CaseIterable {
        case none
        case copy
        case move
        case link
        case ask
        case `private`

        /// Converts this action to its interned X11 atom ID (`0` for `none`).
        public func atom(_ atoms: Atoms) -> UInt32 {
            switch self {
            case .none: return 0
            case .copy: return atoms.actionCopy
            case .move: return atoms.actionMove
            case .link: return atoms.actionLink
            case .ask: return atoms.actionAsk
            case .private: return atoms.actionPrivate
            }
        }

        /// Decodes an X11 atom ID into an action. Unknown atoms map to `none`.
        public static func fromAtom(_ atom: UInt32, _ atoms: Atoms) -> Action {
            if atom == 0 { return .none }
            if atom == atoms.actionCopy { return .copy }
            if atom == atoms.actionMove { return .move }
            if atom == atoms.actionLink { return .link }
            if atom == atoms.actionAsk { return .ask }
            if atom == atoms.actionPrivate { return .private }
            return .none
        }

        /// Maps a single upstream `DragOperation` bit to its XDND action.
        public static func fromOperation(_ op: Operations) -> Action {
            switch op {
            case .copy: return .copy
            case .move: return .move
            case .link: return .link
            case .ask: return .ask
            default: return .none
            }
        }

        /// Resolves the requested XDND action for the current keyboard modifiers among `offered`.
        public static func resolveForMods(_ offered: Operations, _ mods: Mods) -> Action {
            offered.resolve(mods).map(fromOperation) ?? Action.none
        }

        /// Builds the `XdndActionList` (`ATOM[]`) and NUL-separated `XdndActionDescription`
        /// (`STRING`) properties placed on the source window for `XdndActionAsk` menus.
        ///
        /// Ask-only offers advertise Copy, Move, and Link so targets such as Dolphin/Nautilus
        /// still present a valid action menu.
        public static func actionList(_ offered: Operations, _ atoms: Atoms) -> (atoms: [UInt32], description: [UInt8]) {
            var actionAtoms: [UInt32] = []
            var desc: [UInt8] = []
            let concrete = offered.intersection(.all)
            let list: Operations = (concrete.isEmpty && offered.contains(.ask)) ? .all : concrete
            if list.contains(.copy) {
                actionAtoms.append(atoms.actionCopy)
                desc.append(contentsOf: Array("Copy\0".utf8))
            }
            if list.contains(.move) {
                actionAtoms.append(atoms.actionMove)
                desc.append(contentsOf: Array("Move\0".utf8))
            }
            if list.contains(.link) {
                actionAtoms.append(atoms.actionLink)
                desc.append(contentsOf: Array("Link\0".utf8))
            }
            return (actionAtoms, desc)
        }

        /// Resolves the final `DragOutcome` when `XdndFinished` arrives.
        ///
        /// Under XDND v5 `accepted == false` indicates a rejected drop. Otherwise the v5 finished action
        /// wins, falling back to the last `XdndStatus` action; `Private`/`None`/`Ask` (winit's
        /// `XdndActionPrivate`) resolve to the first offered concrete operation.
        public static func finishedOutcome(
            accepted: Bool,
            finishedAction: Action,
            statusAction: Action,
            offered: Operations,
            targetVersion: UInt32
        ) -> DragOutcome {
            if targetVersion >= 5 && !accepted { return .notAccepted }
            let chosen = (targetVersion >= 5 && finishedAction != .none) ? finishedAction : statusAction
            switch chosen {
            case .copy: return .copied
            case .move: return .moved
            case .link: return .linked
            case .private, .none, .ask:
                if offered.contains(.copy) { return .copied }
                if offered.contains(.move) { return .moved }
                if offered.contains(.link) { return .linked }
                return .copied
            }
        }
    }

    // MARK: Messages

    /// Root-coordinate rectangle `[x, y, w, h]` (XdndStatus suppression rectangle).
    public struct Rect: Sendable, Equatable, Hashable {
        public var x: Int32
        public var y: Int32
        public var width: Int32
        public var height: Int32

        public init(_ x: Int32, _ y: Int32, _ width: Int32, _ height: Int32) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    /// Decoded `XdndStatus` client message sent by the drop target.
    public struct StatusMsg: Sendable, Equatable {
        public var target: UInt32
        public var accepted: Bool
        public var wantPosition: Bool
        /// Suppression rectangle when `!wantPosition && w > 0 && h > 0`.
        public var suppressRect: Rect?
        public var action: Action
    }

    /// Decoded `XdndFinished` client message sent by the drop target.
    public struct FinishedMsg: Sendable, Equatable {
        public var target: UInt32
        public var accepted: Bool
        public var action: Action
    }

    /// Five 32-bit `ClientMessage` data words (`data.l[0..5]`).
    public typealias ClientData = [UInt32]

    @inline(__always)
    static func word(_ data: ClientData, _ i: Int) -> UInt32 { i < data.count ? data[i] : 0 }

    /// Parses an `XdndAware` `ATOM` property's values into the negotiated version (clamped to
    /// `xdndVersion`), or `nil` if the window is not XDND-aware (`version == 0` / empty).
    public static func parseXdndAwareVersion(_ values: [UInt32]) -> UInt32? {
        guard let raw = values.first, raw > 0 else { return nil }
        return min(raw, xdndVersion)
    }

    /// Encodes `XdndEnter`: `l[0]` source XID, `l[1]` `(version << 24) | (types > 3)`,
    /// `l[2..5]` first up to 3 offered target atoms (zero-padded).
    public static func encodeEnter(sourceWindow: UInt32, targetVersion: UInt32, typeAtoms: [UInt32]) -> ClientData {
        let version = min(targetVersion, xdndVersion)
        let moreThanThree: UInt32 = typeAtoms.count > 3 ? 1 : 0
        return [
            sourceWindow,
            (version << 24) | moreThanThree,
            typeAtoms.count > 0 ? typeAtoms[0] : 0,
            typeAtoms.count > 1 ? typeAtoms[1] : 0,
            typeAtoms.count > 2 ? typeAtoms[2] : 0,
        ]
    }

    /// Decodes the `XdndEnter` flags word into `(version, moreThanThree)`.
    public static func decodeEnterFlags(_ flags: UInt32) -> (version: UInt32, moreThanThree: Bool) {
        (flags >> 24, (flags & 1) != 0)
    }

    /// Encodes `XdndPosition`: `l[2]` packs root `(x << 16) | y` (negatives clamp to 0),
    /// `l[3]` server timestamp, `l[4]` requested action atom.
    public static func encodePosition(sourceWindow: UInt32, rootX: Int16, rootY: Int16, timestamp: UInt32, actionAtom: UInt32) -> ClientData {
        let x: UInt32 = rootX < 0 ? 0 : UInt32(UInt16(rootX))
        let y: UInt32 = rootY < 0 ? 0 : UInt32(UInt16(rootY))
        return [sourceWindow, 0, (x << 16) | y, timestamp, actionAtom]
    }

    /// Decodes `XdndPosition` `l[2]` back into root `(x, y)`.
    public static func decodePositionCoords(_ packed: UInt32) -> (x: Int16, y: Int16) {
        (Int16(bitPattern: UInt16((packed >> 16) & 0xFFFF)), Int16(bitPattern: UInt16(packed & 0xFFFF)))
    }

    /// Decodes `XdndStatus` data sent by a target window.
    public static func decodeStatus(_ data: ClientData, _ atoms: Atoms) -> StatusMsg {
        let target = word(data, 0)
        let flags = word(data, 1)
        let accepted = (flags & 1) != 0
        let wantPosition = (flags & 2) != 0
        let rx = Int32((word(data, 2) >> 16) & 0xFFFF)
        let ry = Int32(word(data, 2) & 0xFFFF)
        let rw = Int32((word(data, 3) >> 16) & 0xFFFF)
        let rh = Int32(word(data, 3) & 0xFFFF)
        let rect: Rect? = (!wantPosition && rw > 0 && rh > 0) ? Rect(rx, ry, rw, rh) : nil
        let action: Action = accepted ? Action.fromAtom(word(data, 4), atoms) : .none
        return StatusMsg(target: target, accepted: accepted, wantPosition: wantPosition, suppressRect: rect, action: action)
    }

    /// Encodes `XdndLeave`.
    public static func encodeLeave(sourceWindow: UInt32) -> ClientData {
        [sourceWindow, 0, 0, 0, 0]
    }

    /// Encodes `XdndDrop`.
    public static func encodeDrop(sourceWindow: UInt32, timestamp: UInt32) -> ClientData {
        [sourceWindow, 0, timestamp, 0, 0]
    }

    /// Decodes `XdndFinished` per XDND v5 (v3..=4 targets always report accepted, no action).
    public static func decodeFinished(_ data: ClientData, targetVersion: UInt32, _ atoms: Atoms) -> FinishedMsg {
        let target = word(data, 0)
        let accepted = targetVersion >= 5 ? (word(data, 1) & 1) != 0 : true
        let action: Action = (targetVersion >= 5 && accepted) ? Action.fromAtom(word(data, 2), atoms) : .none
        return FinishedMsg(target: target, accepted: accepted, action: action)
    }

    /// Whether root point `(x, y)` lies inside `rect` (saturating far edges).
    public static func pointInRect(_ x: Int32, _ y: Int32, _ rect: Rect) -> Bool {
        func satAdd(_ a: Int32, _ b: Int32) -> Int32 {
            let (r, o) = a.addingReportingOverflow(b)
            return o ? (b > 0 ? .max : .min) : r
        }
        return x >= rect.x && y >= rect.y && x < satAdd(rect.x, rect.width) && y < satAdd(rect.y, rect.height)
    }

    // MARK: Offers

    /// XDS destinations must designate a single local file. Validate bytes
    /// before URL construction can collapse traversal or truncate at a NUL.
    public static func parseXdsDestination(_ bytes: [UInt8]) -> URL? {
        guard !bytes.isEmpty, !bytes.contains(0), let uri = String(bytes: bytes, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !uri.isEmpty, !uri.hasSuffix("/"), !uri.utf8.contains(where: { [10, 13, 63, 35].contains($0) })
        else { return nil }
        let paths = ClipboardURIList.parseBytes(Data(uri.utf8))
        guard paths.count == 1, let path = paths.first, path.first == 47, path.last != 47,
              !path.split(separator: 47).contains(where: { $0.elementsEqual([46, 46]) }),
              let leaf = path.split(separator: 47).last, !leaf.elementsEqual([46])
        else { return nil }
        return ClipboardURIList.fileURL(from: uri)
    }

    /// XDS is offered only for a single promise, ahead of the URI fallback.
    public static func offers(from item: DragItem) -> [WaylandDragMime.OfferedMime] {
        var offers = WaylandDragMime.offers(from: item)
        if item.promises.count == 1, item.files.isEmpty, !offers.contains(where: { $0.mime == targetXDS }) {
            let count = Set(item.customData.map { $0.mime }).count
            offers.insert(.init(mime: targetXDS, bytes: []), at: min(count, offers.count))
        }
        appendUTF8String(&offers)
        return offers
    }

    /// Appends `UTF8_STRING` mirroring the first `text/plain;charset=utf-8` / `text/plain` entry.
    public static func appendUTF8String(_ offers: inout [WaylandDragMime.OfferedMime]) {
        guard !offers.contains(where: { $0.mime == targetUTF8String }),
              let text = offers.first(where: {
                  $0.mime == WaylandDragMime.mimeTextUtf8 || $0.mime == WaylandDragMime.mimeTextPlain
              }) else { return }
        offers.append(WaylandDragMime.OfferedMime(mime: targetUTF8String, bytes: text.bytes))
    }
}
