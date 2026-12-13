/// Client-wide MSAA broadcasts are separate from immediate, node-specific UIA
/// events. Keep one deadline per kind so busy scrolling cannot suppress a
/// structure change. Never retain a timer during animation.
struct WindowsRootEvents {
    private struct Event {
        var pending = false
        var lastSent: Double?

        mutating func consume(_ changed: Bool, moving: Bool, at now: Double, due: inout Double?) -> Bool {
            pending = pending || changed
            guard pending, !moving else { return false }
            if let lastSent, now < lastSent + 0.250 {
                due = min(due ?? .infinity, lastSent + 0.250)
                return false
            }
            pending = false
            lastSent = now
            return true
        }
    }

    private var structure = Event()
    private var location = Event()
    private(set) var deadline: Double?

    mutating func consume(structure changed: Bool = false, moved: Bool = false, moving: Bool,
                          at now: Double) -> (reorder: Bool, moved: Bool) {
        var due: Double?
        let reorder = structure.consume(changed, moving: moving, at: now, due: &due)
        let position = location.consume(moved, moving: moving, at: now, due: &due)
        deadline = due
        return (reorder, position)
    }
}
