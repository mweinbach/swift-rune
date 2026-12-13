import Foundation
import Rune

/// Interactive native menus bound to a parent window, with an in-window fallback.
/// Mirrors crates/rune/examples/popup_host.rs.
@main @MainActor
enum RunePopupHostApp {
    static let size = Vec2(500, 300)
    static let rootItems = ["Cut", "Copy", "Paste", "Duplicate", "Share submenu >", "Delete"]
    static let submenuItems = ["Copy link", "Export PNG", "Export SVG"]
    static let shareIndex = 4

    struct MenuState {
        var selected = 0
        let sender: PopupActionSender
    }

    static func rootMenu(_ state: MenuState) -> El<MenuState> {
        var rows: El<MenuState> = col().wFull().gap(2)
        for (index, label) in rootItems.enumerated() {
            let select = index == shareIndex ? state.sender.onPress("open-submenu")
                : state.sender.onPressDismiss("pick", payload: label)
            let item: El<MenuState> = el().key("root-item-\(index)").wFull().h(28).px(10).radius(6)
                .fill(index == state.selected ? oklch(0.38, 0.08, 255) : oklch(0.24, 0.02, 255))
                .hoverFill(oklch(0.36, 0.06, 255))
                .onHoverChange { state, over, _ in if over { state.selected = index } }
                .onPressTxAny(select).child(text(label))
            rows = rows.child(item)
        }
        return el().key("root-menu").sizeFull().p(8).radius(10).fill(oklch(0.21, 0.025, 255))
            .focusable(true).autofocus()
            .onKey { state, event, tx in
                switch event.key {
                case .arrowDown:
                    state.selected = (state.selected + 1) % rootItems.count
                case .arrowUp:
                    state.selected = (state.selected + rootItems.count - 1) % rootItems.count
                case .arrowRight where state.selected == shareIndex, .enter where state.selected == shareIndex:
                    state.sender.emit("open-submenu")
                case .enter, .text(" "), .space:
                    state.sender.emitAndDismiss("pick", payload: rootItems[state.selected], tx: &tx)
                default: return false
                }
                return true
            }
            .child(el().key("root-scroll").sizeFull().scroll().child(rows))
    }

    static func submenu(_ context: PopupContext) -> El<Void> {
        var list: El<Void> = col().sizeFull().p(8).gap(2).radius(10).fill(oklch(0.23, 0.03, 255))
        for item in submenuItems {
            list = list.child(el().key(item).wFull().h(26).px(8).radius(6)
                .hoverFill(oklch(0.38, 0.07, 255))
                .onPressTxAny(context.sender.onPressDismiss("pick-sub", payload: item))
                .child(text(item)))
        }
        return list
    }

    @MainActor
    struct State {
        var host = PopupHost()
        var root: PopupHandle?
        var nested: PopupHandle?
        var fallback: PopupAnchorRect?
        var flipped = false
        var status = "Closed"
        var focusRestores: UInt32 = 0

        var placement: PopupPlacement {
            let anchor = PopupAnchorRect.fromXYWH(24, 64, 160, 32)
            let menuSize = Vec2(200, 148)
            var result = flipped ? PopupPlacement.above(anchor, size: menuSize, gap: 6)
                : PopupPlacement.below(anchor, size: menuSize, gap: 6)
            result.reactive = true
            result.parentSize = size
            return result
        }

        private var resolved: ResolvedPopupPlacement {
            placement.resolveInBounds(.fromXYWH(0, 0, size.x, size.y), scaleFactor: host.scaleFactor)
        }

        mutating func showFallback(_ label: String, _ reason: PopupFallbackReason) {
            fallback = resolved.rect
            status = "\(label): \(reason)"
        }

        mutating func toggleRoot() {
            if let root {
                self.root = nil
                nested = nil
                host.dismiss(root.id)
                status = "Dismissed"
            } else if fallback != nil {
                fallback = nil
                status = "Closed in-window fallback"
            } else {
                var spec = PopupSpec(placement)
                spec.grab = .preferGrab
                let result = host.openStateful(spec, makeState: { MenuState(sender: $0) }) { state, _ in
                    rootMenu(state)
                }
                switch result {
                case .native(let handle):
                    root = handle
                    status = "Native popup \(handle.id) (grab=\(handle.grabAttached))"
                case .fallbackInWindow(let reason):
                    showFallback("FallbackInWindow", reason)
                }
            }
        }

        mutating func openNested() {
            guard let root else {
                status = "Open root native popup first"
                return
            }
            if let nested {
                self.nested = nil
                host.dismiss(nested.id)
            }
            var spec = PopupSpec(.rightOf(.fromXYWH(0, 96, 200, 28), size: Vec2(156, 102), gap: 4),
                                 parent: root.id)
            spec.grab = .preferGrab
            switch host.openInteractive(spec, builder: { submenu($0) }) {
            case .native(let handle):
                nested = handle
                status = "Opened submenu \(handle.id)"
            case .fallbackInWindow(let reason):
                status = "Nested fallback: \(reason)"
            }
        }

        mutating func toggleNested() {
            if let nested {
                self.nested = nil
                host.dismiss(nested.id)
                status = "Closed nested popup"
            } else {
                openNested()
            }
        }

        mutating func reposition() {
            flipped.toggle()
            if let root {
                do {
                    let token = try host.reposition(root.id, placement: placement)
                    status = "Reposition requested (token \(token))"
                } catch {
                    status = "Reposition skipped: \(error)"
                }
            } else if fallback != nil {
                let result = resolved
                fallback = result.rect
                status = "Fallback repositioned (flipped_y=\(result.adjustments.contains(.flipY)))"
            }
        }

        mutating func poll(_ tx: inout Tx) -> Bool {
            let notifications = host.pollEvents()
            let actions = host.drainActions()
            host.scheduleRetryWake(&tx)
            var changed = false
            for action in actions {
                switch action.id {
                case "open-submenu": openNested()
                case "pick": status = "Picked: \(action.payload ?? "")"
                case "pick-sub":
                    status = "Picked submenu: \(action.payload ?? "")"
                    if let root {
                        self.root = nil
                        nested = nil
                        host.dismiss(root.id)
                    }
                default: continue
                }
                changed = true
            }
            for notification in notifications {
                handle(notification)
                switch notification {
                case .keyboardFocusChanged, .pointerButtonOnPopup: continue
                default: changed = true
                }
            }
            return changed
        }

        mutating func handle(_ notification: PopupNotification) {
            switch notification {
            case let .placed(id, rect, scale, _):
                status = String(format: "Placed \(id) at (%.0f, %.0f) %.0fx%.0f @%.2fx",
                                rect.x, rect.y, rect.width, rect.height, scale)
            case let .repositioned(id, token, rect, _, _):
                status = String(format: "Repositioned \(id) (token \(token)) -> (%.0f, %.0f)", rect.x, rect.y)
            case .repositionUnsupported(let id):
                status = "Reposition unsupported for \(id)"
            case let .fallbackRequired(id, reason):
                if root?.id == id {
                    showFallback("Surface fallback", reason)
                } else {
                    status = "Surface fallback for \(id): \(reason)"
                }
            case let .dismissed(id, reason):
                if nested?.id == id { nested = nil }
                if root?.id == id {
                    root = nil
                    nested = nil
                }
                if reason != .surfaceFailed && !status.hasPrefix("Picked") {
                    status = "Dismissed \(id): \(reason)"
                }
            case .restoreParentFocus:
                _ = host.takeParentFocusRestore()
                if focusRestores < .max { focusRestores += 1 }
            case .serialInvalidated(let serial):
                status = "Grab serial \(serial.serial) invalidated"
            case .keyboardFocusChanged, .pointerButtonOnPopup: break
            }
        }
    }

    static func button(_ label: String, press: @escaping (inout State) -> Void) -> El<State> {
        el().key(label).p(8).radius(6).fill(oklch(0.42, 0.03, 255))
            .child(text(label)).onPress(press)
    }

    static func view(_ state: State) -> El<State> {
        let readiness = "PopupHost native ready: \(state.host.isNativeSupported)  ·  focus restores: \(state.focusRestores)"
        let controls: El<State> = row().gap(8)
            .child(button("Toggle menu") { $0.toggleRoot() })
            .child(button("Submenu") { $0.toggleNested() })
            .child(button("Reposition") { $0.reposition() })
        // The native window and the in-window fallback use the same anchor.
        // Keep their placement diagnostics readable while the menu is open.
        let menuVisible = state.root != nil || state.fallback != nil
        let status: El<State> = text(state.status).key("status")
        var header: El<State> = col().p(24).gap(12).child(text(readiness)).child(controls)
        if !menuVisible { header = header.child(status) }
        var root: El<State> = el().size(size.x, size.y).child(header)
        if menuVisible { root = root.child(status.absolute(x: 24, y: size.y - 40)) }
        if let rect = state.fallback {
            var list: El<State> = col().key("fallback").absolute(x: rect.x, y: rect.y)
                .size(rect.width, rect.height).p(8).gap(2).radius(8).fill(oklch(0.24, 0.03, 255))
            for item in rootItems.prefix(4) {
                list = list.child(el().key(item).wFull().h(28).px(8).radius(6)
                    .hoverFill(oklch(0.36, 0.06, 255)).onPress { state in
                        state.status = "Picked (fallback): \(item)"
                        state.fallback = nil
                    }.child(text(item)))
            }
            root = root.child(list)
        }
        return root
    }

    static func makeApp() -> App<State> {
        let app = App("Rune PopupHost demo", size: size, init: { State() }) { state, _ in view(state) }
            .poll { state, _, tx in state.poll(&tx) }
        let handle = app.handle()
        return app.onWindow { window in
            handle.update { state, _ in
                state.host.bindWindow(window)
                state.host.setWaker(Waker { handle.wake() })
            }
        }
        .onFocus { state, focused, _ in state.host.handleParentFocusChanged(focused) }
        .onClose { state, _ in
            state.host.handleParentClosed()
            return true
        }
    }

    static func main() throws { try makeApp().run() }
}
