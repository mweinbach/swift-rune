import Foundation
import Rune

/// Port of `examples/drag-out`: drag a file, an app bundle, text, or a custom MIME payload with
/// a hotspot drag icon out of a Rune window (`--scene custom-mime` for custom MIME + Copy/Move + hotspot).
public struct DragOutState: Sendable {
    public var file: URL
    public var app: URL
    public var customScene: Bool = false
    public var last: (String, DragOutcome)? = nil
    public var dragging: String? = nil

    public init(
        file: URL,
        app: URL,
        customScene: Bool = false,
        last: (String, DragOutcome)? = nil,
        dragging: String? = nil
    ) {
        self.file = file
        self.app = app
        self.customScene = customScene
        self.last = last
        self.dragging = dragging
    }

    public static func initial() -> DragOutState {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Dragged out of Rune.txt")
        try? "This file was dragged out of a Rune window.\n".write(to: file, atomically: true, encoding: .utf8)
        #if os(macOS)
        let exampleApp = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        #else
        let exampleApp = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        #endif
        let app = ProcessInfo.processInfo.environment["DRAG_OUT_APP"].map { URL(fileURLWithPath: $0) } ?? exampleApp
        return DragOutState(file: file, app: app)
    }
}

public func dragOutBadgeIcon() -> DragImage? {
    var rgba = Data(count: 32 * 32 * 4)
    rgba.withUnsafeMutableBytes { raw in
        guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        for i in stride(from: 0, to: 32 * 32 * 4, by: 4) {
            base[i] = 0x00
            base[i + 1] = 0x9F
            base[i + 2] = 0xFF
            base[i + 3] = 0xEE
        }
    }
    return DragImage.rgba(width: 32, height: 32, pixels: rgba)?
        .size(32.0, 32.0)
        .hotspot(8.0, 8.0)
}

public func customMimeDragItem(_ s: DragOutState) -> DragItem {
    var item = DragItem()
        .file(s.file)
        .allowMove()
        .data("x-special/gnome-copied-files", "copy\nfile://\(s.file.path)")
        .data("application/x-kde-cutselection", Data("0".utf8))
        .data("application/x-rune-example", Data("custom-payload".utf8))
    if let icon = dragOutBadgeIcon() {
        item = item.image(icon)
    }
    return item
}

public func dragOutTile(
    _ s: DragOutState,
    key: String,
    title: String,
    detail: String,
    makeItem: @escaping @Sendable (DragOutState) -> DragItem
) -> El<DragOutState> {
    let t = Tok.theme(dark: true)
    let isDragging = s.dragging == key
    let container: El<DragOutState> = col()
    return container
        .key(key)
        .role(.button)
        .cursor(.grab)
        .size(150, 92)
        .p(Tok.Space.S3)
        .gap(Tok.Space.S1)
        .rounded(Tok.Radius.lg)
        .bg(t.card)
        .border(1, t.cardBorder)
        .hover(t.hover)
        .press(t.press)
        .opacity(isDragging ? 0.28 : 1.0)
        .child(text(title).font(Tok.Typography.title).color(t.text))
        .child(text(detail).font(Tok.Typography.label).color(t.textSecondary))
        .dragOut { state in
            makeItem(state).opaque(t.bg)
        }
        .onDragStart { state, _ in
            state.dragging = key
        }
        .onDragOutEnd { state, outcome, _ in
            print("drag-end \(key) \(outcome)")
            state.dragging = nil
            state.last = (key, outcome)
        }
}

public func dragOutView(_ s: DragOutState, _ cx: inout Cx<DragOutState>) -> El<DragOutState> {
    let t = Tok.theme(dark: true)
    let status: String = if let (key, outcome) = s.last {
        "Last drag: \(key), \(outcome)"
    } else if s.customScene {
        "Drag the Copy/Move custom MIME tile (hotspot 8,8)"
    } else {
        "Drag a tile out of the window"
    }

    let tiles: El<DragOutState> = if s.customScene {
        row()
            .gap(Tok.Space.S3)
            .child(dragOutTile(s, key: "custom", title: "Custom MIME", detail: "Copy/Move + hotspot", makeItem: customMimeDragItem))
            .child(dragOutTile(s, key: "file", title: "A file", detail: s.file.lastPathComponent) {
                DragItem().file($0.file).allowMove()
            })
            .child(dragOutTile(s, key: "text", title: "Some text", detail: "Hello from Rune") { _ in
                DragItem().text("Hello from Rune")
            })
    } else {
        row()
            .gap(Tok.Space.S3)
            .child(dragOutTile(s, key: "file", title: "A file", detail: s.file.lastPathComponent) {
                DragItem().file($0.file)
            })
            .child(dragOutTile(s, key: "app", title: "An app", detail: s.app.lastPathComponent) {
                DragItem().file($0.app)
            })
            .child(dragOutTile(s, key: "text", title: "Some text", detail: "Hello from Rune") { _ in
                DragItem().text("Hello from Rune")
            })
    }

    return col()
        .sizeFull()
        .center()
        .gap(Tok.Space.S6)
        .bg(t.bg)
        .child(tiles)
        .child(text(status).key("status").font(Tok.Typography.body).color(t.textSecondary))
}

@main
public enum RuneDragOutApp {
    public static func buildSpec() -> AppSpec<DragOutState> {
        AppSpec<DragOutState>(
            title: "Drag Out",
            size: Vec2(520, 200),
            dark: true,
            state: DragOutState.initial(),
            view: dragOutView
        )
        .scene("custom-mime") { $0.customScene = true }
    }

    public static func main() throws {
        try RuneApp.run(buildSpec())
    }
}
