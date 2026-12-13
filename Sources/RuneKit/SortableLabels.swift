#if !RuneKitCoreOnly || RuneKitSortable
import Foundation
import Rune

/// Per-list text overrides. A blank result falls back to the default label.
/// Announcement positions are one-based, including across group boundaries.
public enum SortableLabel: Sendable, Hashable {
    case moveUp
    case moveDown
    case dropItemsHere
    case announceLift(item: String, group: String?, position: Int, total: Int)
    case announceMovePreview(item: String, group: String?, position: Int, total: Int)
    case announceDrop(item: String, group: String?, position: Int, total: Int)
    case announceKept(item: String, group: String?, position: Int, total: Int)
    case announceDirectMove(item: String, group: String?, position: Int, total: Int)
    case announceCancelled(item: String)

    func resolve(_ labels: SortableLabels?) -> String {
        func nonblank(_ text: String?) -> String? {
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return text
        }
        if let override = nonblank(labels?(self)) { return override }
        switch self {
        case .moveUp: return nonblank(RuneLabels.shared.label(for: .moveUp)) ?? "Move up"
        case .moveDown: return nonblank(RuneLabels.shared.label(for: .moveDown)) ?? "Move down"
        case .dropItemsHere: return "Drop items here"
        case let .announceLift(item, group, position, total):
            return "Picked up \(item)" + (group.map { " in \($0)" } ?? "") +
                ", position \(position) of \(total). Use Up and Down arrows to move, Enter or Space to drop, Escape to cancel."
        case let .announceMovePreview(item, group, position, total):
            return item + (group.map { ", \($0)" } ?? "") + ", position \(position) of \(total)"
        case let .announceDrop(item, group, position, total):
            return "Dropped \(item)" + (group.map { " in \($0)," } ?? " at") + " position \(position) of \(total)"
        case let .announceKept(item, group, position, total):
            return "\(item) kept" + (group.map { " in \($0)," } ?? " at") + " position \(position) of \(total)"
        case let .announceDirectMove(item, group, position, total):
            return "Moved \(item) to" + (group.map { " \($0)," } ?? "") + " position \(position) of \(total)"
        case let .announceCancelled(item):
            return "Reorder cancelled. \(item) returned to original position."
        }
    }
}

typealias SortableLabels = (SortableLabel) -> String?

func sortableAnnouncement(
    _ constructor: (String, String?, Int, Int) -> SortableLabel,
    item: String, target: SortableTarget, layout: SortableLayout, fromGroup: String?,
    labels: SortableLabels?
) -> String {
    let destination = layout.group(target.group)
    let count: Int
    if let destination {
        count = destination.id == fromGroup ? max(1, destination.items.count) : destination.items.count + 1
    } else {
        count = target.index + 1
    }
    let group = target.group.map { id -> String in
        if let title = destination?.label, !title.isEmpty { return title }
        return id
    }
    return constructor(item, group, target.index + 1, count).resolve(labels)
}
#endif
