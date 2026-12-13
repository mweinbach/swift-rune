import Foundation
import Rune
#if os(macOS)
import AppKit
#endif

/// Measures the native Option-Down path through AppKit and Rune's keys-first menu.
@main
enum RuneMenuRepeatProfileApp {
    struct State: Equatable {
        var keys = 0
        var repeats = 0
        var menu = 0
    }

    static let sampleCount = 30

    static func makeApp() -> App<State> {
        App(title: "Menu repeat profile", size: Vec2(400, 200), state: State()) { state, _ in
            text("Navigation presses: \(state.keys)")
        }
        .onKey { state, event, tx in
            guard event.key == .arrowDown, event.mods.alt else { return false }
            state.keys += 1
            if tx.keyRepeat() { state.repeats += 1 }
            return true
        }
        .menuItem(NativeMenuItem(title: "Next session", location: .named("Go"),
                                 keyEquivalent: "alt+down", keysFirst: true) { state, _ in
            state.menu += 1
        })
    }

    #if os(macOS)
    @MainActor
    private static func profile(_ handle: AppHandle<State>) {
        let application = NSApplication.shared
        guard let window = application.keyWindow else { fatalError("Missing profile window") }
        var samples: [Double] = []
        for index in 0..<sampleCount {
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\u{f701}",
                charactersIgnoringModifiers: "\u{f701}", isARepeat: index > 0, keyCode: 125
            ) else { fatalError("Unable to construct Option-Down") }
            let start = DispatchTime.now().uptimeNanoseconds
            application.sendEvent(event)
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        print("native_dispatch_ms=\(samples)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            handle.update { state, _ in
                print("keys=\(state.keys) repeats=\(state.repeats) menu=\(state.menu)")
                precondition(state == State(keys: sampleCount, repeats: sampleCount - 1, menu: 0))
                handle.quit()
            }
        }
    }
    #endif

    @MainActor static func main() throws {
        if isHeadless() {
            try makeApp().run()
            return
        }
        #if os(macOS)
        let app = makeApp()
        let handle = app.handle()
        try app.onReady { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { profile(handle) }
        }.run()
        #endif
    }
}
