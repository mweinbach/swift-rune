import Foundation
import Rune

/// State shared by the SwiftUI, UIKit and standalone hosts of `examples/ios-hello`.
public struct IOSHelloState: Sendable, Equatable {
    public var on = false
    public var taps: UInt32 = 0
    public var note = TextEdit("")
    public var focusNote: Bool

    public init(focusNote: Bool = false) {
        self.focusNote = focusNote
    }

    public static func fromEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Self {
        let value = environment["RUNE_IOS_HELLO_FOCUS"] ?? ""
        return Self(focusNote: !value.isEmpty && value != "0")
    }
}

public func iosHelloView(_ state: IOSHelloState, _ cx: inout Cx<IOSHelloState>) -> El<IOSHelloState> {
    let dark = cx.systemDark
    let theme = Tok.theme(dark: dark)
    let accent = Tok.accent(0, dark: dark)
    let insets = cx.safeArea()
    let bottom = max(insets[2], cx.keyboardInset())

    let heading: El<IOSHelloState> = text(state.on ? "Lights on" : "Lights off")
        .font(Tok.Typography.title).color(theme.text)
    let subtitle: El<IOSHelloState> = text("Taps: \(state.taps)")
        .font(Tok.Typography.body).color(theme.textSecondary)
    let knob: El<IOSHelloState> = el().key("knob").size(22, 22).rounded(11).bg(theme.knob)
        .absolute(x: state.on ? 24 : 3, y: 3)
        .animateLayout(Tok.Motion.SNAPPY)
    let toggle: El<IOSHelloState> = el().key("switch")
        .role(.switchControl).label("Lights").checked(state.on).focusable(true)
        .size(49, 28).rounded(14)
        .bg(state.on ? accent : theme.controlOff)
        .animate(Tok.Motion.SNAPPY)
        .onClick { state in
            state.on.toggle()
            state.taps &+= 1
        }
        .child(knob)

    var note: El<IOSHelloState> = textInput(
        key: "note", \.note,
        spec: InputSpec(placeholder: "Write a note…", placeholderColor: theme.textSecondary)
    )
    .font(Tok.Typography.body)
    .label("Note").color(theme.text)
    .caret(accent, selection: accent.alpha(0.28))
    .w(280).minH(44).px(12).py(10)
    .rounded(10).bg(theme.card).border(1, theme.cardBorder)

    if state.focusNote {
        note = note.onMount { state, tx in
            guard state.focusNote else { return }
            state.focusNote = false
            tx.focus("note", ring: false)
        }
    }
    return col().sizeFull()
        .pt(16 + insets[0]).pr(16 + insets[1])
        .pb(16 + bottom).pl(16 + insets[3])
        .center().gap(16).bg(theme.bg)
        .child(heading)
        .child(subtitle)
        .child(el().size(64, 44).center().child(toggle))
        .child(note)
}

public enum RuneIOSHello {
    public static func app(state: IOSHelloState = .fromEnvironment()) -> App<IOSHelloState> {
        App(title: "Hello iOS", size: Vec2(393, 852), state: state, view: iosHelloView)
    }

    @MainActor
    public static func start() throws {
        try app().run()
    }
}
