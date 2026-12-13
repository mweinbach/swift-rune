import Foundation

/// Browser canvas drag-and-drop bridge (upstream `bf28c3b5a`, `platform/web/drop.rs`).
///
/// Browsers hide dropped filenames until `drop`, so `file_drag_over` drives an opaque file drag
/// through the runtime (hover, move, `dropFeedback`) and reports the resulting `dropEffect` back
/// to the page synchronously; `file_drop` claims the browser `File` handles, routes them to the
/// hit-tested drop target, and reports whether a Rune target claimed the drop so the page falls
/// back to pasting into a focused text field only when none did.
public enum WebDrop {
    /// `DataTransfer.effectAllowed` → allowed operations (`parse_effect_allowed`).
    public static func parseEffectAllowed(_ raw: String?) -> DragOperations {
        switch raw ?? "all" {
        case "none": return []
        case "copy": return .copy
        case "move": return .move
        case "link": return .link
        case "copyMove": return [.copy, .move]
        case "copyLink": return [.copy, .link]
        case "linkMove": return [.link, .move]
        default: return [.copy, .move, .link]
        }
    }

    /// The `dropEffect` for an operation (`format_drop_effect`): one of `copy`, `move`, `link`,
    /// `none`. A combined set picks copy, then move, then link; an "ask" (generic) drop copies.
    public static func formatDropEffect(_ op: DragOperation?) -> String {
        guard let op, !op.isEmpty else { return "none" }
        if op.contains(.copy) { return "copy" }
        if op.contains(.move) { return "move" }
        if op.contains(.link) { return "link" }
        return "copy"
    }

    /// The `rune_web_drop_state` word: bits 0-1 the effect (0 none, 1 copy, 2 move, 3 link),
    /// bit 3 whether a Rune drop target claimed the last drop.
    public static func stateCode(effect: String, claimed: Bool) -> Int32 {
        let e: Int32
        switch effect {
        case "copy": e = 1
        case "move": e = 2
        case "link": e = 3
        default: e = 0
        }
        return e | (claimed ? 8 : 0)
    }

    /// Claims dropped browser files as handles (`claim_drop_handles`): unclaimable ids (already
    /// taken or unknown) are skipped; an empty MIME type and a missing size are dropped.
    public static func claimHandles(
        _ files: [WebFileDescriptor],
        registry: WebFileRegistry = .shared,
        requireClaim: Bool = true
    ) -> [RuneFileHandle] {
        var out: [RuneFileHandle] = []
        for file in files.prefix(WebFile.maxWebFiles) {
            if requireClaim && !registry.claim(id: file.id) { continue }
            out.append(.fromWeb(id: file.id, name: file.name, mimeType: file.type,
                                size: file.size == 0 ? nil : file.size, registry: registry))
        }
        return out
    }
}

/// Decoded DOM drop or drag event. Text is available only for a confirmed drop.
public struct WebDropEvent: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case over = "file_drag_over", leave = "file_drag_leave", drop = "file_drop"
        case textOver = "text_drag_over", textDrop = "text_drop"
    }
    public var kind: Kind
    /// Canvas-local CSS point (`nil` when the browser gave no finite client coordinates).
    public var point: Vec2?
    public var mods: Mods
    public var allowed: DragOperations
    public var files: [WebFileDescriptor]
    public var text: String?

    public init(kind: Kind, point: Vec2? = nil, mods: Mods = .none, allowed: DragOperations = [.copy, .move, .link],
                files: [WebFileDescriptor] = [], text: String? = nil) {
        self.kind = kind
        self.point = point
        self.mods = mods
        self.allowed = allowed
        self.files = files
        self.text = text
    }
}

/// Custom destination for browser file transfers. Plain text uses the runtime's
/// hit-tested text handlers, independent of the files exposed by the page.
@MainActor
public protocol WebDropRouting: AnyObject {
    /// A file drag moved over the canvas. Returns whether hover state changed.
    func webDragOver(at point: Vec2?, mods: Mods, allowed: DragOperations, now: Double) -> Bool
    /// The drag left the canvas.
    func webDragLeave(now: Double)
    /// Files dropped; returns whether a drop target claimed them.
    func webDrop(_ handles: [RuneFileHandle], at point: Vec2?, mods: Mods, allowed: DragOperations, now: Double) -> Bool
    /// The operation the hovered target currently offers.
    var webDropOperation: DragOperation? { get }
}

extension WebAppHost {
    /// Applies a page drop event and records the effect/claim word the page reads back
    /// (`Running::handle_file_drop`). Returns whether a frame should follow.
    @discardableResult
    public func handleFileDrop(_ event: WebDropEvent, at now: Double) -> Bool {
        let point = event.point.map { point in
            let view = runtime.inputPoint(fromWindow: point)
            return Vec2(view.x, view.y + runtime.pageWindow.start)
        }
        let routing: any WebDropRouting = dropRouting ?? WebRuntimeDropRouting(runtime)
        switch event.kind {
        case .over:
            let changed = routing.webDragOver(at: point, mods: event.mods, allowed: event.allowed, now: now)
            if changed && dropRouting == nil { commitDropFrame(at: now) }
            dropState = WebDrop.stateCode(effect: WebDrop.formatDropEffect(routing.webDropOperation), claimed: false)
            return changed
        case .textOver:
            runtime.dispatchModifiers(event.mods, at: now)
            let changed = runtime.dragText(at: point, mods: event.mods, allowed: event.allowed, at: now)
            if changed { commitDropFrame(at: now) }
            let effect = WebDrop.formatDropEffect(runtime.dropFeedback?.resolvedOperation(event.mods))
            dropState = WebDrop.stateCode(effect: effect, claimed: false)
            return changed
        case .leave:
            guard runtime.webFileDragActive else { return false }
            if runtime.draggingText { runtime.dragFilesLeave(at: now) }
            else { routing.webDragLeave(now: now) }
            commitDropFrame(at: now)
            dropState = 0
            return true
        case .drop:
            let handles = WebDrop.claimHandles(event.files)
            let claimed: Bool
            if let dropRouting {
                claimed = dropRouting.webDrop(handles, at: point, mods: event.mods, allowed: event.allowed, now: now)
            } else {
                runtime.dropFileHandles(handles, at: point, mods: event.mods, allowed: event.allowed, at: now)
                commitDropFrame(at: now)
                claimed = runtime.takeLastDropClaimed()
            }
            dropState = WebDrop.stateCode(effect: "none", claimed: claimed)
            return true
        case .textDrop:
            guard let text = event.text, !text.isEmpty else {
                if runtime.webFileDragActive {
                    runtime.dragFilesLeave(at: now)
                    commitDropFrame(at: now)
                }
                dropState = 0
                return false
            }
            runtime.dropText(text, at: point, mods: event.mods, allowed: event.allowed, at: now)
            commitDropFrame(at: now)
            dropState = WebDrop.stateCode(effect: "none", claimed: runtime.takeLastDropClaimed())
            return true
        }
    }
}

/// Default routing over the runtime's existing file-drag API (see `WebDropRouting`).
@MainActor
final class WebRuntimeDropRouting<State>: WebDropRouting {
    private let runtime: Runtime<State>
    init(_ runtime: Runtime<State>) { self.runtime = runtime }

    func webDragOver(at point: Vec2?, mods: Mods, allowed: DragOperations, now: Double) -> Bool {
        // `handle_file_drag_over`: an in-progress drag follows the pointer; otherwise the
        // browser's opaque handle drag enters (`drag_file_handles_with`).
        runtime.dispatchModifiers(mods, at: now)
        return runtime.dragPayload(.opaqueHandles, at: point,
                                   meta: FileDragMeta(mods: mods, allowed: allowed), at: now)
    }

    func webDragLeave(now: Double) {
        runtime.dragFilesLeave(at: now)
    }

    func webDrop(_ handles: [RuneFileHandle], at point: Vec2?, mods: Mods, allowed: DragOperations, now: Double) -> Bool {
        // `handle_file_drop`: route the claimed handles to `El.onDropFileHandles` targets and
        // report whether one claimed them (`take_last_drop_claimed`); when none did, the page
        // falls back to pasting the files into a focused text field.
        runtime.dropFileHandles(handles, at: point, mods: mods, allowed: allowed, at: now)
        return runtime.takeLastDropClaimed()
    }

    var webDropOperation: DragOperation? { runtime.sync2921.activeDropOperation }
}

extension Runtime {
    /// A drag still waiting for a rebuild also needs a matching leave event.
    var webFileDragActive: Bool { draggingFiles() || fileStepsHeld }
}
