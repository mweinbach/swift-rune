/// A registration is captured when the view is built. Formatting the file
/// and line is deferred until a callback actually requests another commit.
struct PerfRegistration {
    let file: StaticString
    let line: UInt
    let column: UInt

    var location: String { "\(file):\(line):\(column)" }

    enum Handler: String {
        case hover = "on_hover"
        case hoverChange = "on_hover_change"
        case layout = "on_layout_tx"
        case screenLayout = "on_screen_layout"
        case drawnLayout = "on_drawn_layout_tx"
        case visible = "on_visible"
        case visibleRows = "on_visible_rows"
        case fullyVisibleRows = "on_fully_visible_rows"
        case visibleRowsDetail = "on_visible_rows_detail"
        case intersection = "on_intersection"
        case pointerMove = "on_pointer_move"
        case pointerMoveLocal = "on_pointer_move_local"
        case wheel = "on_wheel"
    }
}

extension ElementHandlers {
    mutating func registerSite(_ slot: PerfRegistration.Handler, _ file: StaticString, _ line: UInt, _ column: UInt) {
        #if DEBUG
        registrationSites[slot] = .init(file: file, line: line, column: column)
        #endif
    }
}

extension CommitMeter {
    func handler<State>(_ kind: PerfRegistration.Handler, path: String, in handlers: ElementHandlers<State>) {
        #if DEBUG
        guard PerfWarn.isEnabled else { return }
        let source = handlers.registrationSites[kind]
        handler(name: kind.rawValue, path: path, at: source?.location)
        #endif
    }
}
