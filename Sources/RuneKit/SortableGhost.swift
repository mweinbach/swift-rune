#if !RuneKitCoreOnly || RuneKitSortable
import Rune

struct SortableGhostOptions: Equatable {
    var lockX = false
    var clampToViewport = false
}

struct SortableGhostPayload<State> {
    let content: El<State>
    let isCustom: Bool
}

struct SortablePendingGhost<State> {
    let id: String
    let payload: SortableGhostPayload<State>
    let opacity: Float
}

func sortableUsableRect(_ r: SIMD4<Float>) -> Bool {
    r.x.isFinite && r.y.isFinite && r.z.isFinite && r.w.isFinite && r.z > 0 && r.w > 0
}

/// Constrain in window coordinates before converting to the overlay's local space.
func clampGhostWindowPosition(
    _ raw: Vec2, lockedX: Float?, bounds: SIMD4<Float>?, size: Vec2, options: SortableGhostOptions
) -> Vec2 {
    var p = raw
    if options.lockX, let lockedX, lockedX.isFinite { p.x = lockedX }
    if options.clampToViewport, let bounds, sortableUsableRect(bounds) {
        let width = size.x.isFinite ? max(0, size.x) : 0
        let height = size.y.isFinite ? max(0, size.y) : 0
        p.x = max(bounds.x, min(p.x, bounds.x + bounds.z - width))
        p.y = max(bounds.y, min(p.y, bounds.y + bounds.w - height))
    }
    return p
}

/// Host a detached drag preview above scroll clips. Supply the same list key
/// to the list and to the overlay that receives its preview.
public func watchGhostHost<State>(_ host: El<State>, listKey: String) -> El<State> {
    let measure = SortableMeasure.forList(listKey)
    measure.markExternalHost()
    return host.drawnRectInto(measure.hostRect)
}

/// A dedicated row handle transfers drag, keyboard and accessibility actions
/// to the element chosen by the content builder. Without a state binding the
/// supplied handle remains ordinary content.
public struct SortableHandle<State> {
    private let binder: ((El<State>) -> El<State>)?
    init(_ binder: ((El<State>) -> El<State>)? = nil) { self.binder = binder }
    public func bind(_ handle: El<State>) -> El<State> { binder?(handle) ?? handle }
}

public extension SortableItem {
    static func withHandle(
        _ id: String, _ label: String, _ render: @escaping (SortableHandle<State>) -> El<State>
    ) -> Self {
        var item = Self(id, label, el())
        item.handleContent = render
        return item
    }

    /// Supply custom floating content. Its intrinsic size replaces the source
    /// row's size when using the ghost presentation.
    func ghost(_ content: El<State>) -> Self { ghostWith { content } }

    /// Build the preview only for the active source item.
    func ghostWith(_ build: @escaping () -> El<State>) -> Self {
        var copy = self
        copy.ghostContent = build
        return copy
    }
}

extension SortableItem {
    var hasHandle: Bool { handleContent != nil }

    func resolved(_ handle: SortableHandle<State>) -> El<State> {
        handleContent?(handle) ?? content
    }

    func ghostPayload(_ fallback: @autoclosure () -> El<State>) -> SortableGhostPayload<State> {
        if let ghostContent { return .init(content: ghostContent(), isCustom: true) }
        return defaultPreview(fallback())
    }

    func defaultPreview(_ content: El<State>) -> SortableGhostPayload<State> {
        // The active handle closes over the list measurements. A cached copy
        // retaining those closures could keep the list alive after its window
        // closes mid-drag. The preview is inert and needs only the visuals.
        func detached(_ source: El<State>) -> El<State> {
            var copy = source
            if source.handlers.onDrag != nil || source.handlers.onKey != nil {
                copy.handlers.onDrag = nil
                copy.handlers.onKey = nil
                copy.handlers.onFocusChange = nil
                copy.handlers.onA11yActions = []
            }
            if !source.children.isEmpty { copy.children = source.children.map(detached) }
            return copy
        }
        return .init(content: hasHandle ? detached(content) : content, isCustom: false)
    }
}
#endif
