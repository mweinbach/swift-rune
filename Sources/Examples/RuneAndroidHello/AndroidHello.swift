import Foundation
import Rune

/// Minimal native Android Rune app demonstrating edge-to-edge `Cx.safeArea()`,
/// separate `Cx.keyboardInset()`, dark mode, and Back-to-Escape focus blur
/// (`examples/android-hello/src/lib.rs`).
public struct AndroidHelloState: Sendable, Equatable {
    public var on: Bool
    public var note: TextEdit

    public init(on: Bool = false, note: TextEdit = TextEdit("")) {
        self.on = on
        self.note = note
    }
}

/// View for `android-hello` (`examples/android-hello/src/lib.rs::view`).
public func androidHelloView(_ s: AndroidHelloState, _ cx: inout Cx<AndroidHelloState>) -> El<AndroidHelloState> {
    let dark = cx.systemDark
    let t = Tok.theme(dark: dark)
    let insets = cx.safeArea()
    let top = insets.count > 0 ? insets[0] : 0
    let right = insets.count > 1 ? insets[1] : 0
    let bottom = insets.count > 2 ? insets[2] : 0
    let left = insets.count > 3 ? insets[3] : 0
    let bottomPad = max(bottom, cx.keyboardInset())

    let label: El<AndroidHelloState> = text(s.on ? "Lights on" : "Lights off")
        .font(Tok.Typography.title)
        .color(t.text)

    let knob: El<AndroidHelloState> = el()
        .key("knob")
        .size(22.0, 22.0)
        .rounded(11.0)
        .bg(t.knob)
        .absolute(x: s.on ? 24.0 : 3.0, y: 3.0)
        .animateLayout(Tok.Motion.SNAPPY)

    let switchControl: El<AndroidHelloState> = el()
        .key("switch")
        .role(.switchControl)
        .label("Lights")
        .checked(s.on)
        .focusable(true)
        .size(49.0, 28.0)
        .rounded(14.0)
        .bg(s.on ? Tok.accent(0, dark: dark) : t.controlOff)
        .animate(Tok.Motion.SNAPPY)
        .onClick { state in state.on.toggle() }
        .child(knob)

    let field: El<AndroidHelloState> = textInput(
        key: "note",
        \.note,
        spec: InputSpec(placeholder: "Type a note", placeholderColor: t.textSecondary)
    )
    .font(Tok.Typography.body)
    .label("Note")
    .color(t.text)
    .w(240.0)
    .h(44.0)
    .p(12.0)
    .rounded(10.0)
    .bg(t.card)

    return col()
        .wFull()
        .hFull()
        .pt(16.0 + top)
        .pr(16.0 + right)
        .pb(16.0 + bottomPad)
        .pl(16.0 + left)
        .center()
        .gap(16.0)
        .bg(t.bg)
        .child(label)
        .child(switchControl)
        .child(field)
}

public enum RuneAndroidHello {
    public static func makeSpec() -> AppSpec<AndroidHelloState> {
        AppSpec<AndroidHelloState>(
            title: "Hello Android",
            size: Vec2(360.0, 800.0),
            state: AndroidHelloState(),
            view: androidHelloView
        )
    }

    @MainActor
    public static func start() throws {
        try App<AndroidHelloState>(
            title: "Hello Android",
            size: Vec2(360.0, 800.0),
            state: AndroidHelloState(),
            view: androidHelloView
        ).run()
    }

    /// Loads the bundled `AndroidManifest.xml` resource for parity verification.
    public static func manifestXML() -> String? {
        guard let url = Bundle.module.url(forResource: "AndroidManifest", withExtension: "xml") else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

#if os(Android)
// android.app.NativeActivity loads this entry point from libRuneAndroidHello.so.
@_cdecl("ANativeActivity_onCreate")
public func runeAndroidHelloCreate(_ activity: UnsafeMutableRawPointer, _ savedState: UnsafeRawPointer?, _ size: Int) {
    let address = UInt(bitPattern: activity)
    MainActor.assumeIsolated {
        AndroidApp.attach(to: UnsafeMutableRawPointer(bitPattern: address)!, spec: RuneAndroidHello.makeSpec())
    }
}
#endif
