/// Temporary visual concealment leaves the native window and its active
/// pointer grab in place. Hit testing and alpha remain independent inputs.
struct WindowConcealment {
    enum Command: Sendable {
        case query
        case set(Bool)
        case hidden
    }

    private(set) var active = false

    static func acceptsInput(clickThrough: Bool, concealed: Bool, zeroAlpha: Bool) -> Bool {
        !clickThrough && !concealed && !zeroAlpha
    }

    mutating func apply(
        _ command: Command,
        visible: Bool, clickThrough: Bool, zeroAlpha: Bool,
        visual: (Bool) -> Bool,
        acceptsInput: (Bool) -> Bool
    ) -> Bool {
        let next: Bool
        switch command {
        case .query: return active
        case .hidden: next = false
        case .set(let on):
            guard visible || (active && !on) else { return false }
            next = on
        }
        guard next != active else { return true }
        guard visual(next) else { return false }
        let accepts = Self.acceptsInput(clickThrough: clickThrough, concealed: next, zeroAlpha: zeroAlpha)
        guard acceptsInput(accepts) else {
            _ = visual(active)
            return false
        }
        active = next
        return true
    }
}
