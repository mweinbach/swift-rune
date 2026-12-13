#if !RuneKitCoreOnly || RuneKitSortable
import Foundation
import Rune

/// Lift opens a landing gap with the dragged row. Ghost keeps the source
/// dimmed and draws a separate preview. Indicator keeps every row in place.
public enum SortableDragPresentation: Sendable, Equatable {
    case lift
    case ghost(opacity: Float = 0.95, sourceOpacity: Float = 0.5)
    case indicator

    public static let defaultGhostOpacity: Float = 0.95
    public static let defaultGhostSourceOpacity: Float = 0.5
    public static let `default` = Self.lift

    public static func ghostWith(opacity: Float, sourceOpacity: Float) -> Self {
        .ghost(opacity: alpha(opacity, defaultGhostOpacity), sourceOpacity: alpha(sourceOpacity, defaultGhostSourceOpacity))
    }

    static func alpha(_ value: Float, _ fallback: Float) -> Float {
        value.isFinite ? min(max(0, value), 1) : fallback
    }
}

public func itemHandleKey(_ listKey: String, _ itemId: String) -> String {
    "\(listKey)-handle-\(itemId)"
}

func dropIndicatorPinOffset(gap: Float, isListEdge: Bool) -> Float {
    isListEdge && gap < 2 ? 0 : -1 - gap * 0.5
}

public func dragGhostKey(_ listKey: String) -> String { "\(listKey)-ghost" }
public func dragCountBadgeKey(_ listKey: String) -> String { "\(listKey)-drag-count" }

func sortableDescription(_ text: String) -> String? {
    text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
}

public extension SortableItem {
    private func with(_ update: (inout Self) -> Void) -> Self {
        var item = self
        update(&item)
        return item
    }

    func description(_ text: String) -> Self { with { $0.descriptionText = sortableDescription(text) } }
    func selected(_ selected: Bool = true) -> Self { with { $0.isSelected = selected } }
    func draggable(_ draggable: Bool) -> Self { with { $0.isDraggable = draggable } }
    func allowDropOnto(_ allow: Bool = true) -> Self { with { $0.dropOnto = allow } }
    func level(_ level: Int) -> Self { with { $0.treeLevel = level } }
    func expanded(_ expanded: Bool) -> Self { with { $0.isExpanded = expanded } }
    func positionInSet(_ position: Int, size: Int) -> Self { with { $0.position = (position, size) } }

    func onPress(_ handler: TxHandler) -> Self { with { $0.press = handler } }
    func onPress(_ handler: @escaping (inout State) -> Void) -> Self { onPress(TxHandler(handler)) }
    func onPress(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self { onPress(TxHandler(handler)) }
    func onDoublePress(_ handler: TxHandler) -> Self { with { $0.doublePress = handler } }
    func onDoublePress(_ handler: @escaping (inout State) -> Void) -> Self { onDoublePress(TxHandler(handler)) }
    func onDoublePressTx(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        onDoublePress(TxHandler(handler))
    }
}

public extension SortableGroup {
    func description(_ text: String) -> Self {
        var copy = self
        copy.descriptionText = sortableDescription(text)
        return copy
    }
}

extension SortableItem {
    func slot(
        _ base: El<State>, tree: Bool, index: Int, count: Int, keyboardFocusable: Bool, kit: Kit
    ) -> El<State> {
        let (pos, size) = position ?? (index + 1, count)
        var slot = base.role(tree ? .treeItem : .listItem).label(label)
            .focusSelected(isSelected).positionInSet(pos, size: size)
        if let descriptionText { slot = slot.description(descriptionText) }
        if let treeLevel { slot = slot.level(treeLevel) }
        if let isExpanded { slot = slot.expanded(isExpanded) }
        if let press { slot = slot.focusable().pressOnReturn().onPress(press) }
        if let doublePress { slot = slot.onDoublePress(doublePress) }
        if press != nil || keyboardFocusable { slot = kit.focusRing(slot, 2, -2) }
        return slot
    }
}

/// Visuals shared by the eagerly built and virtual rows. A virtual lift uses
/// a separate preview so the pointer can travel beyond the source window.
struct SortableItemStyle {
    let listKey: String
    let gap: Float
    let presentation: SortableDragPresentation
    let listSpring: Spring
    let snapshot: SortableState
    let kit: Kit

    var pointerId: String? {
        if case .pointerDragging(let id, _, _, _, _, _, _, _) = snapshot.phase { return id }
        return nil
    }

    var showsBar: Bool {
        if presentation == .lift {
            return snapshot.keyboardLiftedId != nil || snapshot.draggingIds.count > 1
        }
        return true
    }

    func inner<State>(
        _ item: SortableItem<State>, group: String?, index: Int,
        acceptsDrop: Bool, hideInlineLift: Bool
    ) -> El<State> {
        let primary = pointerId == item.id
        let inGroup = pointerId != nil && snapshot.draggingIds.contains(item.id)
        let keyboard = snapshot.keyboardLiftedId == item.id
        let onto = acceptsDrop && !inGroup && snapshot.isDropOntoTarget(group, item.id)
        var inner: El<State> = el().key("inner").wFull().rounded(kit.radius.sm)
            .opacityMotion(Anim<Float>.instant).child(item.content)
        if presentation == .lift {
            let shift = primary && hideInlineLift ? 0 : snapshot.itemShift(group: group, index: index, gap: gap)
            inner = inner.matched("\(listKey)-fly-\(item.id)").matchedMotion(listSpring).offset(0, shift)
            if primary {
                if hideInlineLift { return inner.opacity(0).motionIntent(.cut) }
                if snapshot.draggingIds.count > 1 { inner = inner.child(countBadge(snapshot.draggingIds.count)) }
                return kit.elevate(
                    inner.raise().offsetMotion(Anim<Vec2>.instant).bg(over(kit.c.layer02, kit.c.bgBase)),
                    kit.elevation.raised
                )
            }
        }
        if inGroup {
            let alpha: Float
            if case .ghost(_, let sourceOpacity) = presentation {
                alpha = SortableDragPresentation.alpha(sourceOpacity, SortableDragPresentation.defaultGhostSourceOpacity)
            } else {
                alpha = 0.45
            }
            return inner.opacity(alpha).motionIntent(.cut)
        }
        if onto || keyboard {
            return inner.bg(kit.c.bgAccent.alpha(onto ? 0.14 : 0.10)).border(1.5, kit.c.borderFocus)
        }
        return inner
    }

    func withIndicator<State>(_ slot: El<State>, group: String?, index: Int, count: Int) -> El<State> {
        guard showsBar, !snapshot.isTargetNoop, let target = snapshot.target,
              !target.onHeader, target.group == group else { return slot }
        if target.gap == index {
            let edge = dropIndicatorPinOffset(gap: gap, isListEdge: target.gap == 0)
            return slot.child(dropBar().pin(top: edge, right: 0, left: 0))
        }
        if target.gap == count && index + 1 == count {
            let edge = dropIndicatorPinOffset(gap: gap, isListEdge: true)
            return slot.child(dropBar().pin(right: 0, bottom: edge, left: 0))
        }
        return slot
    }

    func dropBar<State>() -> El<State> {
        el().key("\(listKey)-drop-bar").h(2).rounded(min(kitNonNeg(kit.radius.xs), 1)).bg(kit.c.borderFocus)
            .transition(.none).motionIntent(.cut)
    }

    func countBadge<State>(_ count: Int) -> El<State> {
        el().key(dragCountBadgeKey(listKey)).pin(top: 4, right: 6)
            .h(18).minW(18).px(5).rounded(9).center().bg(kit.c.bgAccent)
            .a11yHidden().focusable(false).hoverPassesBelow().wheelPassesBelow()
            .child(text(String(count)).font(kit.ty.smallMedium).color(kit.c.textContrast))
    }

    func handleTarget<State>(
        _ base: El<State>, id: String, label: String, focusRing: Bool
    ) -> (El<State>, String) {
        var handle = base
        let key = base.keyId.flatMap { $0.isEmpty ? nil : $0 } ?? itemHandleKey(listKey, id)
        if base.keyId != key { handle = handle.key(key) }
        if base.a11yLabel == nil, sortableDescription(label) != nil { handle = handle.label(label) }
        if focusRing { handle = kit.focusRing(handle, 2, -2) }
        return (handle, key)
    }

    func ghost<State>(
        _ content: El<State>, opacity: Float, measure: SortableMeasure, isCustom: Bool = false
    ) -> El<State> {
        let rect = isCustom ? nil : snapshot.draggedRect.flatMap { sortableUsableRect($0) ? $0 : nil }
        let size = rect.map { Vec2($0.z, $0.w) } ?? .zero
        measure.updateGhostOffset(snapshot.ghostPosition, lockedX: snapshot.ghostLockedX, fallback: size)
        let alpha = SortableDragPresentation.alpha(opacity, SortableDragPresentation.defaultGhostOpacity)
        var preview: El<State> = el().key(dragGhostKey(listKey))
            .absolute(x: 0, y: 0).liveOffset(measure.ghostOffset).drawnRectInto(measure.ghostRect)
            .chainOnDrawnLayoutTx { _, _, tx in measure.refreshClampedGhost(); tx.liveOnly() }
            .rounded(kit.radius.sm).bg(over(kit.c.layer02, kit.c.bgBase))
            .layerOpacity(alpha).raise().transition(.none).motionIntent(.cut)
            .a11yHidden().focusable(false).inert().hoverPassesBelow().wheelPassesBelow().child(content)
        if snapshot.draggingIds.count > 1 { preview = preview.child(countBadge(snapshot.draggingIds.count)) }
        if let rect { preview = preview.size(rect.z, rect.w) }
        return kit.elevate(preview, kit.elevation.raised)
    }
}
#endif
