import Foundation
import RuneMotion

internal enum NativeDropPhase: Equatable {
    case enter, move, drop, leave
}

extension Runtime {
    /// A native destination must answer the source before its synchronous callback
    /// returns. The text argument is an empty availability marker on enter. A file
    /// phase still goes through the Swift-specific app callback and FileDropState.
    @discardableResult
    internal func nativeDrop(
        _ phase: NativeDropPhase, at point: Vec2, files: [DroppedFile] = [], text: String? = nil,
        meta: FileDragMeta = .copyDefault, at now: Double
    ) -> DragOperation? {
        hostInput(.pointer) {
            let wasText = draggingText
            let previous = sync2921.activeDropOperation
            var accepted = false
            switch phase {
            case .enter:
                if !files.isEmpty {
                    accepted = receiveFileDrop(.entered(files, at: point), at: now, meta: meta, text: text)
                } else if text != nil {
                    dragPayload(.text, at: point, meta: meta, at: now)
                } else {
                    dragFilesLeave(at: now)
                }
            case .move:
                if wasText {
                    _ = dragPayloadTo(point, meta: meta, at: now)
                } else {
                    accepted = receiveFileDrop(.hovered(at: point), at: now, meta: meta)
                }
            case .drop:
                if !files.isEmpty || text?.isEmpty == false { InputTime.PersonInput.drop.arrived() }
                // Empty offers run no payload callback. A previous file drop
                // must never make a different native offer appear accepted.
                fileDragSession.lastDropClaimed = false
                if !files.isEmpty {
                    accepted = receiveFileDrop(.dropped(files, at: point), at: now, meta: meta, text: text)
                } else if let text, !text.isEmpty {
                    accepted = dropPayload(.text(text), at: point, meta: meta, at: now)
                } else {
                    dragFilesLeave(at: now)
                }
            case .leave:
                if wasText { dragFilesLeave(at: now) }
                else if fileDropState.isHovering { fileDrop(.exited, at: now) }
                else { dragFilesLeave(at: now) }
                return nil
            }
            // A held offer may have arrived before the first layout or after the
            // destination was replaced. Decide against the freshly mounted tree.
            if fileStepsHeld, liveVisible { _ = renderFrame(at: now) }
            if phase == .drop {
                guard accepted || fileDragSession.lastDropClaimed else { return nil }
                return meta.selected ?? previous ?? (meta.allowed.contains(.copy) ? .copy : nil)
            }
            flushDropMove(at: now)
            if let op = sync2921.activeDropOperation { return op }
            guard accepted, !wasText, onFileDrop != nil || onAppFileDrop != nil else { return nil }
            return meta.allowed.contains(.copy) ? .copy : nil
        }
    }
}
