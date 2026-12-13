import Foundation
import RuneMotion

// Text is never fetched during hover. File and text representations share the same
// session so an outer file target can still claim a dual drag over an inner text target.
extension Runtime {
    @discardableResult
    public func dragText(
        at point: Vec2?, mods: Mods = .none, allowed: DragOperations = .copy,
        operation: DragOperation? = nil, at now: Double = 0
    ) -> Bool {
        let meta = FileDragMeta(mods: mods, allowed: allowed, selected: operation)
        return dragPayload(.text, at: point, meta: meta, at: now)
    }

    @discardableResult
    public func dropText(
        _ text: String, at point: Vec2?, mods: Mods = .none, allowed: DragOperations = .copy,
        operation: DragOperation? = nil, at now: Double = 0
    ) -> Bool {
        let meta = FileDragMeta(mods: mods, allowed: allowed, selected: operation)
        return dropPayload(.text(text), at: point, meta: meta, at: now)
    }

    @discardableResult
    public func dragFilesAndText(
        _ urls: [URL], at point: Vec2?, mods: Mods = .none, allowed: DragOperations = .copy,
        operation: DragOperation? = nil, at now: Double = 0
    ) -> Bool {
        let meta = FileDragMeta(mods: mods, allowed: allowed, selected: operation)
        return dragPayload(.pathsAndText(urls), at: point, meta: meta, at: now)
    }

    @discardableResult
    public func dropFilesAndText(
        _ urls: [URL], text: String, at point: Vec2?, mods: Mods = .none, allowed: DragOperations = .copy,
        operation: DragOperation? = nil, at now: Double = 0
    ) -> Bool {
        let meta = FileDragMeta(mods: mods, allowed: allowed, selected: operation)
        return dropPayload(.pathsAndText(urls, text), at: point, meta: meta, at: now)
    }
}
