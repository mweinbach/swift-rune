import Rune

/// Window-local state for surfaces whose drag outlives a view rebuild.
/// Keep active gestures even when many unrelated overlays share this runtime.
protocol KitGestureSlot: AnyObject {
    init()
    var dragging: Bool { get }
}

private struct KitGestureSlots<Slot: KitGestureSlot> {
    var entries: [KitSourceKey: Slot] = [:]

    mutating func slot(_ key: KitSourceKey, retainedLimit: Int) -> Slot {
        if let existing = entries[key] { return existing }
        if entries.count >= retainedLimit {
            for name in Array(entries.keys) where entries[name]?.dragging == false {
                if isKnownUniquelyReferenced(&entries[name]) { entries[name] = nil }
            }
            if entries.count >= retainedLimit { entries = entries.filter { $0.value.dragging } }
        }
        let created = Slot()
        entries[key] = created
        return created
    }
}

extension KitGestureSlot {
    static func current(_ key: String) -> Self {
        current(key, retainedLimit: 64)
    }

    static func current(_ key: String, retainedLimit: Int) -> Self {
        runtimeSlot(KitGestureSlots<Self>.init).withValue { $0.slot(KitSourceKey(key), retainedLimit: retainedLimit) }
    }
}
