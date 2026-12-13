import Foundation
import Rune

@main
enum SubpixelOrderProbe {
    static func main() {
        let app = App<Int>(title: "Rune LCD order", size: Vec2(200, 100), state: 0) { _, _ in
            el().sizeFull().bg(.white).center().child(text("Aa").color(.black))
        }
        let handle = app.handle()
        RuneApp.runOrExit(app.onFrameDrawn { runtime in
            let order = runtime.subpixelOrder()
            let mode = runtime.textSystem.smoothing
            precondition(runtime.fontSmoothing == .windfoilRgb && runtime.textSystem.respectUserFontSmoothing)
            precondition(mode == (order.allowsLCD ? .windfoilRgb : .windfoilChromium))
            let message = "system \(SubpixelOrder.systemOrder()) window \(order)\n"
            FileHandle.standardOutput.write(Data(message.utf8))
            handle.quit()
        })
    }
}
