import Foundation

/// Opt-in, process-wide diagnostics. Keep strings and timestamps off the
/// ordinary frame path. Accessibility actions never include their value.
internal enum RuneDiagnosticLog {
    static let regionMiss = ProcessInfo.processInfo.environment["RUNE_REGION_MISS"] != nil
    static let overlayInput = ProcessInfo.processInfo.environment["RUNE_OVERLAY_TRACE_INPUT"] != nil
    static let accessibility = ProcessInfo.processInfo.environment["RUNE_A11Y_LOG"].map { $0 != "0" } ?? false

    static func a11y(_ message: @autoclosure () -> String) {
        if accessibility { RuneStandardIO.error("rune: a11y \(message())\n") }
    }

    @inline(__always)
    static func matches(_ valid: Bool, _ key: String, _ reason: String) -> Bool {
        if !valid && regionMiss { miss(key, reason) }
        return valid
    }

    static func miss(_ key: String, _ reason: String) {
        RuneStandardIO.error("rune-miss \(key) \(reason)\n")
    }
}

extension MemoRead {
    var missReason: String {
        switch self {
        case .layout(let key, _), .layoutWith(let key, _, _), .layoutSize(let key, _): "layout \(key)"
        case .windowLayout(let key, _), .windowLayoutWith(let key, _, _): "window_layout \(key)"
        case .anchorPlacement(let key, _, _): "anchor_placement \(key)"
        case .caret(let key, _): "caret \(key)"
        case .selectionRects: "selection"
        case .fieldSelectionRects(let key, _): "field_selection \(key)"
        case .tracked(let id, let version): "state \(id) v\(version)"
        case .windowSize: "window_size"
        case .windowWidth: "window_width"
        case .windowHeight: "window_height"
        case .visibleViewport: "visible_viewport"
        case .unoccludedViewportSize: "unoccluded_viewport_size"
        case .keyboardResizesViewport: "keyboard_resizes_viewport"
        case .clockGeneration: "clock_generation"
        case .wallWake: "wall_wake"
        }
    }
}
