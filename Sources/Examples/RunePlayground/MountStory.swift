import Foundation
import Rune

public struct MountDemo: Sendable {
    public var showTip: Bool = false
    public var rebuilds: Int = 0
    public var mounts: Int = 0
    public var childMounts: Int = 0
    public var status: String = ""

    public init(
        showTip: Bool = false,
        rebuilds: Int = 0,
        mounts: Int = 0,
        childMounts: Int = 0,
        status: String = ""
    ) {
        self.showTip = showTip
        self.rebuilds = rebuilds
        self.mounts = mounts
        self.childMounts = childMounts
        self.status = status
    }

    public static func shown() -> MountDemo {
        MountDemo(showTip: true)
    }
}

public func mountStory() -> Story<MountDemo> {
    Story(path: "Lifecycle/On mount", { MountDemo() }, mountView)
        .trigger("t", "Toggle tooltip") { s, _ in
            s.showTip.toggle()
            if !s.showTip {
                s.status = ""
            }
        }
        .trigger("r", "Rebuild view") { s, _ in s.rebuilds += 1 }
        .variant("Hidden") { _, _ in }
        .variant("Shown") { s, _ in s = MountDemo.shown() }
}

public func mountView(_ s: MountDemo, _ cx: inout Cx<MountDemo>) -> El<MountDemo> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let ok = Tok.accent(4, dark: cx.systemDark)

    let toggleLabel = s.showTip ? "Hide tooltip" : "Show tooltip"
    func button(_ key: String, _ label: String, _ onPress: @escaping (inout MountDemo) -> Void) -> El<MountDemo> {
        row()
            .key(key)
            .h(28)
            .px(12)
            .center()
            .rounded(Tok.Radius.sm)
            .bg(t.controlTrack)
            .hover(t.hover)
            .role(.button)
            .label(label)
            .focusable(true)
            .child(text(label).font(Tok.Typography.label).color(t.text))
            .onClick(onPress)
    }

    var root: El<MountDemo> = col()
        .wFull()
        .hFull()
        .center()
        .p(20)
        .gap(12)
        .child(
            row()
                .gap(8)
                .child(button("toggle-tip", toggleLabel) { state in
                    state.showTip.toggle()
                    if !state.showTip {
                        state.status = ""
                    }
                })
                .child(button("rebuild-tip", "Rebuild view") { state in
                    state.rebuilds += 1
                })
        )

    if s.showTip {
        let ready = !s.status.isEmpty
        var headerRow: El<MountDemo> = row()
            .wFull()
            .centerY()
            .justifyBetween()
            .child(
                text(ready ? s.status : "Pending mount...")
                    .key("mount-tip-status")
                    .font(Tok.Typography.body)
                    .color(ready ? t.text : t.textSecondary)
            )
        if ready {
            headerRow = headerRow.child(
                row()
                    .key("mount-chain-badge")
                    .h(22)
                    .px(8)
                    .center()
                    .rounded(11)
                    .bg(ok)
                    .onMount { state, _ in state.childMounts += 1 }
                    .child(
                        text("chain #\(s.childMounts)")
                            .key("mount-chain-text")
                            .font(Tok.Typography.label)
                            .color(.white)
                    )
            )
        }

        let tip: El<MountDemo> = col()
            .key("mount-tip")
            .w(340)
            .p(14)
            .gap(8)
            .rounded(Tok.Radius.md)
            .bg(t.card)
            .border(1.5, ready ? accent : t.cardBorder)
            .transition(.opacity)
            .role(.status)
            .label("Mounted tooltip")
            .onMount { state, _ in
                state.mounts += 1
                state.status = "Mounted (#\(state.mounts)) in same frame"
            }
            .child(headerRow)
            .child(
                text("panel mounts: \(s.mounts) · badge mounts: \(s.childMounts) · rebuilds: \(s.rebuilds)")
                    .key("mount-counts")
                    .font(Tok.Typography.label)
                    .color(t.textSecondary)
            )
        root = root.child(tip)
    }

    return root
}
