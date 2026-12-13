import Foundation
import Rune

#if os(WASI)
private func report(_ value: Int) {
    FileHandle.standardOutput.write(Data("gallery-state \(value)\n".utf8))
}

let gallery = Playground<Int>().enabled(true)
    .trigger("Counter", "b", "Bump") { value, _ in value += 1 }
    .variant("Counter", name: "Warm") { $0 = 41 }
    .variant("Counter", name: "Cold") { $0 = 77 }
let app = App<Int>("Gallery", size: Vec2(960, 620), init: { 0 }) { state, _ in
    report(state)
    let color: Color = switch state {
    case 0: .rgba8(60, 30, 180)
    case 41: .rgba8(40, 130, 70)
    default: .rgba8(230, 75, 40)
    }
    return el().key("screen").wFull().hFull().bg(color)
}
.scene("Gallery/Counter") { value, _ in value = 10 }
.playground(gallery)
.onKey { _, event, tx in
    guard event.key == .text("o") else { return false }
    tx.openPlaygroundAt("gallery-counter", variant: "Warm")
    return true
}
try RuneApp.run(app)
#else
print("Build rune-playground-probe for WASI and open the playground-wasi browser fixture.")
#endif
