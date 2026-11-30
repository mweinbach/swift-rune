import Foundation
import Rune
import RuneMotion

/// Port of `crates/rune/examples/hold_layout.rs`:
/// `Transition.holdLayout()` analytic slot collapse in vertical and horizontal flex containers,
/// including mid-exit revival without per-frame layout.
public struct HoldLayoutState: Sendable {
    public var vert: [String]
    public var horiz: [String]

    public init(
        vert: [String] = ["v-a", "v-b", "v-c"],
        horiz: [String] = ["h-a", "h-b", "h-c"]
    ) {
        self.vert = vert
        self.horiz = horiz
    }
}

public func holdLayoutView(_ s: HoldLayoutState, _ cx: inout Cx<HoldLayoutState>) -> El<HoldLayoutState> {
    let vertChildren: [El<HoldLayoutState>] = s.vert.map { k in
        row()
            .key(k)
            .wFull()
            .h(40.0)
            .px(12.0)
            .itemsCenter()
            .rounded(8.0)
            .bg(oklch(0.30, 0.03, 250.0))
            .motion(Spring(duration: 0.35, bounce: 0.0))
            .transition(Transition.opacity.holdLayout())
            .onClick { state in state.vert.removeAll { $0 == k } }
            .child(text(k).font(TextStyle(size: 14.0, weight: 500.0)).color(.white))
    }
    let vert: El<HoldLayoutState> = col()
        .key("vert")
        .w(240.0)
        .gap(6.0)
        .children(vertChildren)

    let horizChildren: [El<HoldLayoutState>] = s.horiz.map { k in
        row()
            .key(k)
            .w(88.0)
            .hFull()
            .px(10.0)
            .itemsCenter()
            .rounded(8.0)
            .bg(oklch(0.36, 0.05, 220.0))
            .motion(Spring(duration: 0.35, bounce: 0.0))
            .transition(Transition.opacity.holdLayout())
            .onClick { state in state.horiz.removeAll { $0 == k } }
            .child(text(k).font(TextStyle(size: 13.0, weight: 500.0)).color(.white))
    }
    let horiz: El<HoldLayoutState> = row()
        .key("horiz")
        .w(320.0)
        .h(36.0)
        .gap(8.0)
        .children(horizChildren)

    let restore: El<HoldLayoutState> = el()
        .key("restore")
        .px(12.0)
        .py(6.0)
        .rounded(6.0)
        .bg(oklch(0.45, 0.12, 250.0))
        .onClick { state in
            state.vert = ["v-a", "v-b", "v-c"]
            state.horiz = ["h-a", "h-b", "h-c"]
        }
        .child(text("Restore").font(TextStyle(size: 13.0, weight: 500.0)).color(.white))

    return col()
        .wFull()
        .hFull()
        .p(20.0)
        .gap(16.0)
        .bg(oklch(0.18, 0.01, 250.0))
        .children([vert, horiz, restore])
}

@main
public enum RuneHoldLayoutApp {
    public static func makeSpec() -> AppSpec<HoldLayoutState> {
        AppSpec<HoldLayoutState>(
            title: "Hold layout",
            size: Vec2(380.0, 280.0),
            state: HoldLayoutState(),
            view: holdLayoutView
        )
    }

    public static func main() throws {
        try RuneApp.run(makeSpec())
    }
}
