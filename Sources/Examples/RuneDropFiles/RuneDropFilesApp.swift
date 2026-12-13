import Foundation
import Rune

/// Port of `examples/drop-files`: drop zones for pictures, a state-gated folder (`El.acceptsDrag`),
/// any file, passive ancestor strip observers (`El.onDropHoverWithin`, `El.onDropMoveWithin`,
/// `Tx.dragPaths`), multi-file native Open dialog (`Tx.openFiles`), system-opened files
/// (`App.onOpenFiles`), and per-file Open/Reveal actions (`Tx.openPath`, `Tx.revealPath`).
public struct DropFilesState: Sendable {
    public var over: String? = nil
    public var folderRejected: Bool = false
    public var readOnly: Bool = false
    public var stripOver: Bool = false
    public var stripPoint: Vec2? = nil
    public var dragging: [URL] = []
    public var last: (String, [DroppedFile])? = nil
    public var rejectedMsg: String? = nil
    public var actionStatus: String? = nil
    public var dialogNote: String? = nil
    public var dropState = FileDropState()
    public var acceptedImageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic"]

    public init(over: String? = nil, last: (String, [DroppedFile])? = nil) {
        self.over = over
        self.last = last
    }
}

private let rejectRed = Color(r: 0.92, g: 0.34, b: 0.34, a: 1.0)

public func displayFileName(_ url: URL) -> String {
    let last = url.lastPathComponent
    return last.isEmpty ? url.path : last
}

public func formatNames(_ files: [DroppedFile]) -> String {
    files.map(\.name).joined(separator: ", ")
}

public func formatURLNames(_ urls: [URL]) -> String {
    urls.map(displayFileName).joined(separator: ", ")
}

public func dropFilesDropped(_ s: inout DropFilesState, target: String, urls: [URL]) {
    let files = urls.map { DroppedFile(url: $0) }
    s.dropState.handle(.dropped(files, at: .zero))
    print("drop \(target) \(formatNames(files))")
    s.last = (target, files)
    s.rejectedMsg = nil
    s.actionStatus = nil
    s.dialogNote = nil
}

public func dropFilesPicked(_ s: inout DropFilesState, paths: [String]) {
    let files = paths.map { DroppedFile(url: URL(fileURLWithPath: $0)) }
    print("open-files \(formatNames(files))")
    s.last = ("dialog", files)
    s.rejectedMsg = nil
    s.actionStatus = nil
    s.dialogNote = nil
}

public func dropFilesOpenedWithApp(_ s: inout DropFilesState, urls: [URL]) {
    let files = urls.map { DroppedFile(url: $0) }
    print("open-with-app \(formatNames(files))")
    s.last = ("app", files)
    s.rejectedMsg = nil
    s.actionStatus = nil
    s.dialogNote = nil
}

public func dropFilesTriggerPath(_ s: inout DropFilesState, tx: inout Tx, path: String, action: PathAction) {
    let name = displayFileName(URL(fileURLWithPath: path))
    let verb: String
    let result: Result<Void, OpenPathError>
    switch action {
    case .open:
        verb = "Opened"
        result = tx.openPath(path)
    case .reveal:
        verb = "Revealed"
        result = tx.revealPath(path)
    }
    switch result {
    case .success:
        s.actionStatus = "\(verb) \(name)"
    case .failure(let err):
        s.actionStatus = "Failed for \(name): \(err)"
    }
}

private func dropZone(
    _ s: DropFilesState,
    accent: Color,
    key: String,
    title: String,
    detail: String,
    rejected: Bool = false,
    extensions: [String]? = nil
) -> El<DropFilesState> {
    let t = Tok.theme(dark: true)
    let over = s.over == key
    let fill = rejected ? rejectRed.alpha(0.18) : (over ? accent.alpha(0.18) : t.card)
    let border = rejected ? rejectRed : (over ? accent : t.cardBorder)
    var zone: El<DropFilesState> = col()
        .key(key)
        .size(190, 116)
        .p(Tok.Space.S3)
        .gap(Tok.Space.S1)
        .rounded(Tok.Radius.lg)
        .center()
        .bg(fill)
        .border((over || rejected) ? 2 : 1, border)
        .child(text(title).font(Tok.Typography.title).color(t.text))
        .child(text(detail).font(Tok.Typography.label).color(t.textSecondary))
        .onDropHover { state, hovered, _ in
            if hovered {
                state.over = key
            } else if state.over == key {
                state.over = nil
            }
        }
        .onDropFiles { state, urls, _ in
            dropFilesDropped(&state, target: key, urls: urls)
        }
    if let extensions {
        zone = zone.acceptsExtensions(extensions)
    }
    return zone
}

private func actionButton(
    key: String,
    label: String,
    accessible: String,
    path: String,
    action: PathAction
) -> El<DropFilesState> {
    let t = Tok.theme(dark: true)
    return el()
        .key(key)
        .role(.button)
        .label(accessible)
        .focusable(true)
        .cursor(.pointer)
        .px(8)
        .py(4)
        .rounded(Tok.Radius.sm)
        .bg(t.card)
        .border(1, t.cardBorder)
        .child(text(label).font(Tok.Typography.label).color(t.text))
        .onClick { state, tx in
            dropFilesTriggerPath(&state, tx: &tx, path: path, action: action)
        }
}

private func fileRow(index: Int, file: DroppedFile) -> El<DropFilesState> {
    let t = Tok.theme(dark: true)
    let name = file.name
    return row()
        .key("file-\(index)")
        .w(594)
        .itemsCenter()
        .gap(8)
        .px(8)
        .py(4)
        .rounded(Tok.Radius.md)
        .bg(t.card)
        .border(1, t.cardBorder)
        .child(text(name).font(Tok.Typography.label).color(t.text).grow(1))
        .child(actionButton(key: "open-\(index)", label: "Open", accessible: "Open \(name)", path: file.path, action: .open))
        .child(actionButton(key: "reveal-\(index)", label: "Reveal", accessible: "Reveal \(name)", path: file.path, action: .reveal))
}

public func dropFilesView(_ s: DropFilesState, _ cx: inout Cx<DropFilesState>) -> El<DropFilesState> {
    let t = Tok.theme(dark: true)
    let accent = cx.accent()

    let status: String
    if let msg = s.rejectedMsg {
        status = msg
    } else if let note = s.dialogNote {
        status = note
    } else if let (target, files) = s.last {
        if target == "app" {
            status = "Opened with app (\(files.count) files): \(formatNames(files))"
        } else if target == "dialog" {
            status = "Opened \(files.count) files: \(formatNames(files))"
        } else {
            status = "Dropped on \(target): \(formatNames(files))"
        }
    } else {
        status = "Drag files from another app onto a zone, or open several files"
    }

    let preview: String
    if s.dragging.isEmpty {
        preview = "Drag preview: idle"
    } else if let pt = s.stripPoint {
        preview = String(
            format: "Dragging (%d files) at (%.0f, %.0f): %@",
            s.dragging.count, pt.x, pt.y, formatURLNames(s.dragging)
        )
    } else {
        preview = "Dragging (\(s.dragging.count) files): \(formatURLNames(s.dragging))"
    }

    let folderDetail = s.readOnly ? "Read-only (refuses drops)" : "Writable (max 2 files)"
    let toggleLabel = s.readOnly ? "Folder: Read-only" : "Folder: Writable"

    let folderZone = dropZone(
        s,
        accent: accent,
        key: "folder",
        title: "Folder",
        detail: folderDetail,
        rejected: s.folderRejected
    )
    .acceptsDrag { state, info in
        !state.readOnly && info.paths.count <= 2
    }
    .onDropRejectedHover { state, over, _ in
        state.folderRejected = over
    }
    .onDropRejected { state, urls, _ in
        if state.readOnly {
            state.rejectedMsg = "Folder is read-only; refused \(formatURLNames(urls))"
        } else {
            state.rejectedMsg = "Folder takes at most 2 files (got \(urls.count))"
        }
    }

    let strip: El<DropFilesState> = row()
        .key("strip")
        .p(12)
        .gap(12)
        .rounded(Tok.Radius.lg)
        .bg(s.stripOver ? accent.alpha(0.08) : .transparent)
        .border(s.stripOver ? 1.5 : 1.0, s.stripOver ? accent.alpha(0.7) : t.cardBorder)
        // Passive observer container only: do not intercept file drops targeting outer "window".
        .acceptsFiles { _ in false }
        .onDropHoverWithin { state, over, tx in
            state.stripOver = over
            if over {
                state.dragging = tx.dragPaths()
            } else {
                state.dragging.removeAll()
                state.stripPoint = nil
            }
        }
        .onDropMoveWithin { state, p, tx in
            state.stripPoint = Vec2(p.x, p.y)
            let paths = tx.dragPaths()
            if !paths.isEmpty {
                state.dragging = paths
            }
        }
        .child(dropZone(
            s,
            accent: accent,
            key: "pictures",
            title: "Pictures",
            detail: "PNG, JPEG, GIF or HEIC",
            extensions: Array(s.acceptedImageExtensions).sorted()
        ))
        .child(folderZone)
        .child(dropZone(
            s,
            accent: accent,
            key: "anything",
            title: "Anything",
            detail: "Any file"
        ))

    let toggle: El<DropFilesState> = row()
        .key("read-only")
        .px(12)
        .py(8)
        .rounded(Tok.Radius.md)
        .center()
        .role(.switchControl)
        .label("Read-only folder")
        .checked(s.readOnly)
        .focusable(true)
        .bg(s.readOnly ? rejectRed.alpha(0.22) : t.card)
        .border(1, s.readOnly ? rejectRed : t.cardBorder)
        .child(text(toggleLabel).font(Tok.Typography.label).color(t.text))
        .onClick { state in
            state.readOnly.toggle()
        }

    let openFilesBtn: El<DropFilesState> = el()
        .key("open-files")
        .role(.button)
        .label("Open multiple files")
        .focusable(true)
        .px(12)
        .py(8)
        .rounded(Tok.Radius.md)
        .bg(t.card)
        .border(1, t.cardBorder)
        .hover(t.hover)
        .press(t.press)
        .cursor(.pointer)
        .child(text("Open multiple files").font(Tok.Typography.label).color(t.text))
        .onClick { _, tx in
            let options = FileDialogOptions(title: "Open files")
            tx.openFiles(options) { (state: inout DropFilesState, result: FileDialogFilesResult, _) in
                switch result {
                case .success(let files?):
                    dropFilesPicked(&state, paths: files)
                case .success(nil):
                    state.dialogNote = "Open dialog cancelled"
                case .failure(let err):
                    state.dialogNote = "Dialog error: \(err)"
                }
            }
        }

    var root: El<DropFilesState> = col()
        .sizeFull()
        .center()
        .gap(12)
        .p(12)
        .bg(t.bg)
        .child(row().gap(8).child(toggle).child(openFilesBtn))
        .child(strip)
        .child(
            text(preview)
                .key("preview")
                .font(Tok.Typography.label)
                .color(s.stripOver ? accent : t.textSecondary)
        )
        .child(
            text(status)
                .key("status")
                .role(.status)
                .font(Tok.Typography.body)
                .color(t.textSecondary)
        )

    if let (_, files) = s.last {
        var list: El<DropFilesState> = col().key("dropped-list").gap(4)
        for (i, file) in files.prefix(3).enumerated() {
            list = list.child(fileRow(index: i, file: file))
        }
        root = root.child(list)
    }
    if let msg = s.actionStatus {
        root = root.child(text(msg).key("action-status").font(Tok.Typography.label).color(accent))
    }

    return root.onDropFiles { state, urls, _ in
        dropFilesDropped(&state, target: "window", urls: urls)
    }
}

@main
public enum RuneDropFilesApp {
    /// Embedded upstream `examples/drop-files/scripts/drop.json`.
    public static let dropScriptJSON = #"""
    [
      {"t": 0.1, "drag_files": {"paths": ["photo.png", "notes.txt"], "key": "anything"}},
      {"t": 0.3, "drag_files": {"paths": ["photo.png", "notes.txt"], "key": "folder"}},
      {"t": 0.5, "drop_files": {"paths": ["photo.png", "notes.txt"], "key": "folder"}},
      {"t": 0.7, "drag_files": {"paths": ["a.txt", "b.txt", "c.txt"], "key": "folder"}},
      {"t": 0.9, "drop_files": {"paths": ["a.txt", "b.txt", "c.txt"], "key": "folder"}},
      {"t": 1.1, "press": "read-only"},
      {"t": 1.2, "drag_files": {"paths": ["photo.png"], "key": "folder"}},
      {"t": 1.4, "drag_files": {"paths": ["photo.png", "notes.txt"], "key": "pictures"}},
      {"t": 1.6, "drop_files": {"paths": ["photo.png", "notes.txt"], "key": "pictures"}},
      {"t": 1.8, "drag_files": "leave"}
    ]
    """#

    /// Embedded upstream `examples/drop-files/scripts/open-files.json`.
    public static let openFilesScriptJSON = #"""
    [
      {"t": 0.05, "type": "tap", "key": "open-files"},
      {"t": 0.2, "type": "file-dialog", "paths": ["report-1.csv", "report-2.csv", "summary.csv"]},
      {"t": 0.35, "type": "tap", "key": "open-files"},
      {"t": 0.5, "type": "file-dialog-cancel"}
    ]
    """#

    /// Embedded upstream `examples/drop-files/scripts/open-with-app.json`.
    public static let openWithAppScriptJSON = #"""
    [
      {"t": 0.1, "open_files": ["archive.torrent", "readme.md"]}
    ]
    """#

    public static func buildSpec() -> AppSpec<DropFilesState> {
        AppSpec<DropFilesState>(
            title: "Drop Files",
            size: Vec2(680, 420),
            dark: true,
            state: DropFilesState(),
            view: dropFilesView
        )
        .scene("idle") { $0.over = nil; $0.last = nil }
        .scene("hover-pictures") { $0.over = "pictures"; $0.last = nil }
        .scene("dropped-pictures") {
            $0.over = nil
            $0.last = ("pictures", [DroppedFile(path: "/tmp/a.png", name: "a.png", sizeBytes: 2048)])
        }
        .scene("dropped-window") {
            $0.over = nil
            $0.last = ("window", [DroppedFile(path: "/tmp/notes.txt", name: "notes.txt", sizeBytes: 512)])
        }
        .scene("dropped") {
            $0.over = nil
            $0.last = ("anything", [
                DroppedFile(url: URL(fileURLWithPath: "photo.png")),
                DroppedFile(url: URL(fileURLWithPath: "notes.txt")),
            ])
        }
        .scene("opened-with-app") {
            $0.over = nil
            $0.last = ("app", [
                DroppedFile(url: URL(fileURLWithPath: "archive.torrent")),
                DroppedFile(url: URL(fileURLWithPath: "readme.md")),
            ])
        }
    }

    public static func makeApp() -> App<DropFilesState> {
        App<DropFilesState>(
            title: "Drop Files",
            size: Vec2(680, 420),
            dark: true,
            state: DropFilesState(),
            view: dropFilesView
        )
        .onOpenFiles { state, urls, _ in
            dropFilesOpenedWithApp(&state, urls: urls)
        }
        .scene("dropped") { s, _ in
            s.over = nil
            s.last = ("anything", [
                DroppedFile(url: URL(fileURLWithPath: "photo.png")),
                DroppedFile(url: URL(fileURLWithPath: "notes.txt")),
            ])
        }
        .scene("opened-with-app") { s, _ in
            s.over = nil
            s.last = ("app", [
                DroppedFile(url: URL(fileURLWithPath: "archive.torrent")),
                DroppedFile(url: URL(fileURLWithPath: "readme.md")),
            ])
        }
    }

    public static func main() throws {
        try makeApp().run()
    }
}
