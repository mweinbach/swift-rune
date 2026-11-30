import Foundation
import Rune
import RuneMotion

/// Port of `crates/rune/examples/matched_zoom.rs`:
/// Matched flight off and back onto a zoomed, panned board (`liveScale` + `liveOffset`) that
/// unmounts while the card is open and mounts again as it flies home.
public struct MatchedZoomState: Sendable {
    public var open: Bool
    public var zoom: Live<Float>
    public var pan: Live<Vec2>

    public init(
        open: Bool = false,
        zoom: Float = 0.5,
        pan: Vec2 = Vec2(60.0, 20.0)
    ) {
        self.open = open
        self.zoom = Live(zoom)
        self.pan = Live(pan)
    }
}

public func matchedZoomView(_ s: MatchedZoomState, _ cx: inout Cx<MatchedZoomState>) -> El<MatchedZoomState> {
    func card(w: Float, h: Float) -> El<MatchedZoomState> {
        el()
            .key("card")
            .matched("card")
            .size(w, h)
            .rounded(8.0)
            .bg(oklch(0.63, 0.22, 27.0))
            .child(
                el()
                    .key("badge")
                    .absolute(x: 10.0, y: 6.0)
                    .size(20.0, 10.0)
                    .rounded(3.0)
                    .bg(.white)
            )
            .onClick { state in state.open.toggle() }
    }

    var root: El<MatchedZoomState> = col()
        .wFull()
        .hFull()
        .bg(oklch(0.18, 0.01, 250.0))

    if s.open {
        root = root.child(card(w: 160.0, h: 80.0).absolute(x: 120.0, y: 20.0))
    } else {
        let board: El<MatchedZoomState> = el()
            .key("board")
            .size(400.0, 300.0)
            .bg(oklch(0.24, 0.02, 250.0))
            .liveScale(s.zoom.binding)
            .liveOffset(s.pan.binding)
            .child(card(w: 100.0, h: 50.0).absolute(x: 40.0, y: 40.0))
        root = root.child(board)
    }
    return root
}

@main
public enum RuneMatchedZoomApp {
    public static func makeSpec() -> AppSpec<MatchedZoomState> {
        AppSpec<MatchedZoomState>(
            title: "Matched zoom",
            size: Vec2(400.0, 300.0),
            state: MatchedZoomState(),
            view: matchedZoomView
        )
        .scene("closed") { $0.open = false }
        .scene("open") { $0.open = true }
    }

    public static func main() throws {
        try RuneApp.run(makeSpec())
    }
}
