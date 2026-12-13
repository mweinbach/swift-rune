import Rune

/// Subscribe only to the width, not the trigger's scroll or layout position.
func measuredTriggerWidth(_ primary: String, fallback: String? = nil) -> Float? {
    func measure(_ key: String) -> Float? {
        Rune.layoutWith(key) { rect in
            let value = rect[2]
            return value.isFinite && value > 0 ? value : 0
        }
    }
    guard let measured = measure(primary) ?? fallback.flatMap(measure), measured > 0 else { return nil }
    return measured
}

/// Shared width precedence for a content-sized select and fixed-width combobox.
struct MenuWidth {
    private var fixed: Float?
    private var minimum: Float?
    var matchTrigger = false

    mutating func setFixed(_ width: Float) {
        fixed = width.isFinite ? max(0, width) : nil
    }

    mutating func setMinimum(_ width: Float) {
        minimum = width.isFinite ? max(0, width) : nil
    }

    func listbox<State>(
        _ node: El<State>, anchor: String, defaultMin: Float = 160, defaultMax: Float = 368
    ) -> El<State> {
        if let fixed { return node.w(fixed) }
        if matchTrigger, let width = measuredTriggerWidth(anchor) {
            return node.w(max(minimum ?? 0, width))
        }
        let minWidth = (matchTrigger && minimum == 0) ? defaultMin : (minimum ?? defaultMin)
        return node.minW(minWidth).maxW(max(defaultMax, minWidth))
    }

    func resolveFixed(
        primary: String, fallbackKey: String, fallback: Float, defaultWidth: Float = 280
    ) -> Float {
        if let fixed { return fixed }
        let base: Float
        if matchTrigger, let width = measuredTriggerWidth(primary, fallback: fallbackKey) {
            base = width
        } else if matchTrigger && (!fallback.isFinite || fallback <= 0) {
            base = defaultWidth
        } else {
            base = fallback
        }
        return minimum.map { max(base, $0) } ?? base
    }
}
