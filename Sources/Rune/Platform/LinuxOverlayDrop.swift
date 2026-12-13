// SPDX-License-Identifier: MIT
#if os(Linux)
import Foundation
import CRuneDesktopServices

enum LinuxOverlayDrop {
    /// A compositor may send leave immediately after an Ask drop. Only
    /// the matching Tx completion or cancellation can release its offer.
    struct PendingAsk {
        private(set) var waiting: FileDragId?

        mutating func route<State>(_ event: RuneOverlayDropEvent, runtime: Runtime<State>,
                                   now: Double, pointsPerUnit: Float = 1) -> DragOperation? {
            if Int(event.phase) == RuneGtkDropCancel {
                _ = take(runtime: runtime, cancel: true)
                return nil
            }
            let operation = LinuxOverlayDrop.route(event, runtime: runtime, now: now,
                                                  pointsPerUnit: pointsPerUnit)
            guard Int(event.phase) == RuneGtkDropCommit, operation == .ask else { return operation }
            guard runtime.hasPendingDropFinish(),
                  let id = FileDragId(nonZero: runtime.fileDragSession.nextId) else { return nil }
            waiting = id
            return operation
        }

        /// Return nil until the user resolves the pending choice. A zero
        /// action explicitly rejects the drop and releases the offer.
        mutating func take<State>(runtime: Runtime<State>, cancel: Bool) -> UInt32? {
            if cancel { runtime.cancelPendingAsk() }
            let replies = runtime.takeDropFinishes()
            guard let id = waiting else { return nil }
            guard !cancel else { waiting = nil; return 0 }
            guard let reply = replies.first(where: { $0.0 == id }) else { return nil }
            waiting = nil
            guard let action = reply.1, action == .copy || action == .move else { return 0 }
            return UInt32(action.rawValue)
        }
    }

    /// Coordinates in the GtkWindow belong to the same logical space as
    /// native pointer input, including custom inverse transforms and zoom.
    static func route<State>(_ event: RuneOverlayDropEvent, runtime: Runtime<State>,
                             now: Double, pointsPerUnit: Float = 1) -> DragOperation? {
        guard Int(event.phase) != RuneGtkDropLeave,
              let point = runtime.mapWindowPoint(Float(event.x) * pointsPerUnit, Float(event.y) * pointsPerUnit) else {
            return runtime.nativeDrop(.leave, at: .zero, at: now)
        }
        let phase: NativeDropPhase
        switch Int(event.phase) {
        case RuneGtkDropEnter: phase = .enter
        case RuneGtkDropMove: phase = .move
        case RuneGtkDropCommit: phase = .drop
        default: return nil
        }
        let allowed = DragOperations(rawValue: UInt8(truncatingIfNeeded: event.allowed))
            .intersection([.copy, .move, .link, .ask])
        let selected = DragOperation(rawValue: UInt8(truncatingIfNeeded: event.selected))
        let mods = Mods(shift: event.shift != 0, ctrl: event.control != 0, alt: event.alt != 0,
                        cmd: false, logo: event.logo != 0)
        let meta = FileDragMeta(mods: mods, allowed: allowed,
            selected: selected.rawValue.nonzeroBitCount == 1 && allowed.contains(selected) ? selected : nil)
        var text: String?
        var files = [DroppedFile]()
        if event.text != 0 && phase == .enter {
            text = "" // Content arrives only on an actual text drop.
        } else if phase != .move {
            guard let bytes = event.bytes, event.count > 0, event.count <= 64 * 1024 * 1024 else {
                return runtime.nativeDrop(.leave, at: point, at: now)
            }
            let payload = Data(bytes: bytes, count: event.count)
            if event.text != 0 {
                text = String(data: payload, encoding: .utf8)
            } else {
                files = ClipboardMIME.parseURIList(payload).map { DroppedFile(url: $0) }
                if phase == .enter && event.has_alternate_text != 0 {
                    text = ""
                } else if phase == .drop, let alternate = event.alternate_text, event.alternate_count > 0,
                          event.alternate_count <= 64 * 1024 * 1024 {
                    text = String(data: Data(bytes: alternate, count: event.alternate_count), encoding: .utf8)
                }
            }
        }
        return runtime.nativeDrop(phase, at: point, files: files, text: text, meta: meta, at: now)
    }
}
#endif
