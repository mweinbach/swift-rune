import Foundation
import Rune

/// Port of `examples/web-hello`: a mobile-proportioned Messages app with safe-area insets,
/// toolbar header, scrollable stick-to-bottom message list with scroll-edge fade, `TextEdit`
/// composer, disabled-when-empty Send button, Copy-last action, `App.onFrameDrawn`, and the
/// browser regression proof fixtures (`--proof <name>`).
public struct WebHelloState: Sendable {
    public var messages: [String] = (1...24).map { "Message \($0): Hello from Rune." }
    public var draft = TextEdit("")

    public init() {}

    public mutating func send(tx: inout Tx) {
        let trimmed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        messages.append(draft.text)
        draft.clear()
        tx.scrollToBottom("messages")
    }
}

public func webHelloView(_ s: WebHelloState, _ cx: inout Cx<WebHelloState>) -> El<WebHelloState> {
    let dark = cx.systemDark
    let t = Tok.theme(dark: dark)
    let accent = Tok.accent(0, dark: dark)
    let cardBorder: Float = cx.systemIncreasedContrast() ? 1 : 0
    let safe = cx.safeArea()
    let top = safe.count > 0 ? safe[0] : 0
    let right = safe.count > 1 ? safe[1] : 0
    let bottom = safe.count > 2 ? safe[2] : 0
    let left = safe.count > 3 ? safe[3] : 0

    var messageList: El<WebHelloState> = col()
        .wFull()
        .gap(12)
        .py(16)
    for (i, msg) in s.messages.enumerated() {
        messageList = messageList.child(
            text(msg)
                .key("message-\(i)")
                .font(Tok.Typography.body)
                .color(t.text)
                .wFull()
                .p(16)
                .rounded(12)
                .bg(t.card)
                .border(cardBorder, t.cardBorder)
        )
    }

    let composer: El<WebHelloState> = textInput(key: "composer", \.draft)
        .label("Message")
        .placeholder("Message", color: t.textSecondary)
        .font(Tok.Typography.body)
        .color(t.text)
        .caret(accent)
        .focusRing(accent)
        .grow(1)
        .h(48)
        .p(12)
        .rounded(12)
        .bg(t.card)
        .border(cardBorder, t.cardBorder)
        .onSubmit { state, _, tx in
            state.send(tx: &tx)
        }

    let isDraftEmpty = s.draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let sendButton: El<WebHelloState> = row()
        .key("send")
        .role(.button)
        .label("Send")
        .disabled(isDraftEmpty)
        .h(48)
        .px(16)
        .center()
        .rounded(12)
        .bg(t.controlOff)
        .pressScale(0.96)
        .focusRing(accent)
        .onClick { state, tx in
            state.send(tx: &tx)
        }
        .child(text("Send").font(Tok.Typography.label).color(t.text))

    let copyButton: El<WebHelloState> = row()
        .key("copy")
        .role(.button)
        .label("Copy last")
        .h(44)
        .px(8)
        .center()
        .rounded(8)
        .pressScale(0.96)
        .onClick { state, tx in
            if let last = state.messages.last {
                tx.copyText(last)
            }
        }
        .child(text("Copy last").font(Tok.Typography.label).color(t.textSecondary))

    var title: El<WebHelloState> = text("Messages")
        .font(Tok.Typography.title)
        .color(t.text)
        .grow(1)

    #if os(WASI)
    title = title.onPress { _, tx in try? tx.openUrl("https://www.rust-lang.org/") }
    #endif

    let header: El<WebHelloState> = row()
        .key("header")
        .role(.toolbar)
        .label("Conversation actions")
        .wFull()
        .centerY()
        .child(title)
        .child(copyButton)

    let scroller: El<WebHelloState> = col()
        .key("messages")
        .wFull()
        .grow(1)
        .shrink(1)
        .minH(0)
        .scroll(ScrollSpec.stickBottom())
        .scrollEdgeFade(16.0)
        .child(messageList)

    let composerRow: El<WebHelloState> = row()
        .wFull()
        .gap(8)
        .itemsCenter()
        .child(composer)
        .child(sendButton)

    return col()
        .sizeFull()
        .pt(16.0 + top)
        .pr(16.0 + right)
        .pb(16.0 + bottom)
        .pl(16.0 + left)
        .gap(8)
        .bg(t.bg)
        .child(header)
        .child(scroller)
        .child(composerRow)
}

private final class FrameDrawnRecorder: @unchecked Sendable {
    private let lock = NSLock()
    var count: Int = 0
    var lastMessages: Int = 0
    var lastElements: Int = 0

    func record(messages: Int, elements: Int) {
        lock.withLock {
            count += 1
            lastMessages = messages
            lastElements = elements
        }
    }
}

func makeWebHelloApp(arguments: [String] = Array(CommandLine.arguments.dropFirst())) -> App<WebHelloState> {
    let recorder = FrameDrawnRecorder()
    return App<WebHelloState>(
        title: "Messages",
        size: Vec2(390, 760),
        state: WebHelloState(),
        view: webHelloView
    )
    .args(arguments)
    .scene("default") { _, _ in }
    .scene("sent") { s, _ in
        s.messages.append("Just shipped the Swift port!")
    }
    .onFrameDrawn { rt in
        let messages = rt.state.messages.count, elements = rt.elements().count
        recorder.record(messages: messages, elements: elements)
        WebHelloReports.frame(messages: messages, elements: elements)
    }
}

let rawArgs = Array(CommandLine.arguments.dropFirst())
if let proofIdx = rawArgs.firstIndex(of: "--proof"), proofIdx + 1 < rawArgs.count {
    let proofName = rawArgs[proofIdx + 1]
    var forwardArgs = rawArgs
    forwardArgs.removeSubrange(proofIdx...(proofIdx + 1))
    try WebHelloProofs.run(named: proofName, arguments: forwardArgs)
} else if rawArgs.contains("--list-proofs") {
    for name in WebHelloProofs.allNames {
        print(name)
    }
} else if try !WebHelloProofs.runFromURL() {
    try makeWebHelloApp(arguments: rawArgs).run()
}
