import Foundation
import Rune

@main
enum WindowScriptProbe {
    struct Pad {
        var hovered = false
        var wheels: [WheelEvent] = []
        var stamps: [Double] = []
        var clicks = 0
    }

    static func main() {
        let app = App(title: "Rune input replay", size: Vec2(360, 240), state: Pad()) { _, _ in
            el().sizeFull().bg(.black)
                .child(
                    el().absolute(x: 20, y: 20).size(100, 80).key("pad").bg(.white)
                        .onHover { state, over, _ in state.hovered = over }
                        .onClick { $0.clicks += 1 }
                        .onWheel { state, event, tx in
                            state.wheels.append(event)
                            if let t = tx.inputTime() { state.stamps.append(t) }
                            return true
                        }
                )
        }.onKey { state, event, tx in
            guard event.key == .enter else { return false }
            precondition(state.hovered && state.clicks == 1, "scripted hover or click lost")
            precondition(state.wheels.count == 2 && state.stamps.count == 2)
            precondition(abs(state.stamps[1] - state.stamps[0] - 0.25) < 1e-5)
            let gap = (state.wheels[1].time ?? 0) - (state.wheels[0].time ?? 0)
            precondition(abs(gap - 0.25) < 1e-5 && state.wheels[1].momentum)
            precondition(abs((tx.inputTime() ?? 0) - state.stamps[1] - 0.15) < 1e-5)
            FileHandle.standardOutput.write(Data("PASS scripted hover, click, wheel and key\n".utf8))
            tx.quit()
            return true
        }
        RuneApp.runOrExit(app)
    }
}
