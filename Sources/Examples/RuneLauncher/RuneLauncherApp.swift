import Foundation
import Rune

/// Port of `examples/launcher`: a Notes app + ⌘Space launcher panel with freedesktop themed
/// icons (`ImageCache.themedIcon` + `Image.isNotFound` monogram fallback), macOS document state
/// (`MacWindowOptions.representedFile`/`titleFromFile`/`acceptsFirstMouse`, `Tx.setRepresentedFile`,
/// `Tx.setDocumentEdited`), cancellable close/quit requests (`onCloseRequest`/`onQuitRequest`,
/// `CloseResponse`/`QuitResponse`), and 8-way interactive resize strips (`El.windowResize`).
public struct LauncherNoteItem: Sendable {
    public var title: String
    public var file: String
    public var body: String
    public var iconNames: [String]

    public init(title: String, file: String, body: String, iconNames: [String]) {
        self.title = title
        self.file = file
        self.body = body
        self.iconNames = iconNames
    }
}

public let launcherNotes: [LauncherNoteItem] = [
    LauncherNoteItem(
        title: "Groceries",
        file: "groceries.md",
        body: "Oat milk, lemons, basil, sourdough, two avocados.",
        iconNames: ["accessories-text-editor", "text-x-generic", "text-plain"]
    ),
    LauncherNoteItem(
        title: "Trip to Lisbon",
        file: "trip-to-lisbon.md",
        body: "Book the tram tour. Pastéis de nata first.",
        iconNames: ["applications-internet", "web-browser", "text-html"]
    ),
    LauncherNoteItem(
        title: "Reading list",
        file: "reading-list.md",
        body: "The Design of Everyday Things. Thinking in Systems.",
        iconNames: ["accessories-dictionary", "x-office-document", "text-x-generic"]
    ),
    LauncherNoteItem(
        title: "Ideas",
        file: "ideas.md",
        body: "A launcher that opens notes by typing their first letters.",
        iconNames: ["dialog-information", "emblem-favorite", "text-x-generic"]
    ),
]

public func launcherNotePath(index: Int) -> URL {
    let clamped = min(max(0, index), launcherNotes.count - 1)
    return URL(fileURLWithPath: "/tmp/rune-notes/\(launcherNotes[clamped].file)")
}

public enum UnsavedPrompt: String, Sendable, Equatable {
    case none
    case close
    case quit
}

public struct NotesWindowState: Sendable {
    public var selected: Int = 0
    public var focused: Bool = true
    public var representedAttached: Bool = true
    public var edited: [Bool] = Array(repeating: false, count: launcherNotes.count)
    public var prompt: UnsavedPrompt = .none
    public var cache: ImageCache? = nil
    public var icons: [CachedImage] = []

    public init(
        selected: Int = 0,
        focused: Bool = true,
        representedAttached: Bool = true,
        edited: [Bool] = Array(repeating: false, count: launcherNotes.count),
        prompt: UnsavedPrompt = .none,
        cache: ImageCache? = nil,
        icons: [CachedImage] = []
    ) {
        self.selected = selected
        self.focused = focused
        self.representedAttached = representedAttached
        self.edited = edited
        self.prompt = prompt
        self.cache = cache
        self.icons = icons
    }

    public mutating func selectNote(_ index: Int, tx: inout Tx) {
        let clamped = min(max(0, index), launcherNotes.count - 1)
        selected = clamped
        tx.setRepresentedFile(representedAttached ? launcherNotePath(index: clamped) : nil)
        tx.setDocumentEdited(edited[clamped])
    }

    public var hasUnsaved: Bool {
        edited.contains(true)
    }

    public mutating func clearUnsaved(tx: inout Tx) {
        edited = Array(repeating: false, count: launcherNotes.count)
        prompt = .none
        tx.setDocumentEdited(false)
    }

    public mutating func loadIcons(waker: Waker = Waker(), wait: Bool = false) {
        if cache == nil {
            let imageCache = ImageCache(wake: { waker.wake() })
            icons = launcherNotes.map { note in
                imageCache.themedIcon(names: note.iconNames, theme: nil, sizePt: 18.0, scale: 2.0)
            }
            cache = imageCache
        }
        if wait {
            for icon in icons {
                _ = icon.wait()
            }
        }
    }
}

public func notesCloseRequest(_ s: inout NotesWindowState, _ tx: inout Tx) -> CloseResponse {
    if s.hasUnsaved {
        s.prompt = .close
        return .defer
    }
    return .close
}

public func notesQuitRequest(_ s: inout NotesWindowState, _ tx: inout Tx) -> QuitResponse {
    if s.hasUnsaved {
        s.prompt = .quit
        return .defer
    }
    return .quit
}

public struct LauncherWindowState: Sendable {
    public var query: TextEdit
    public var picked: Int = 0
    public var me: AppHandle<LauncherWindowState>
    public var notes: AppHandle<NotesWindowState>
    public var shownCount: Int = 0
    public var cache: ImageCache? = nil
    public var icons: [CachedImage] = []

    public init(
        query: TextEdit = TextEdit(""),
        picked: Int = 0,
        me: AppHandle<LauncherWindowState>,
        notes: AppHandle<NotesWindowState>,
        shownCount: Int = 0,
        cache: ImageCache? = nil,
        icons: [CachedImage] = []
    ) {
        self.query = query
        self.picked = picked
        self.me = me
        self.notes = notes
        self.shownCount = shownCount
        self.cache = cache
        self.icons = icons
    }

    public mutating func loadIcons(waker: Waker = Waker(), wait: Bool = false) {
        if cache == nil {
            let imageCache = ImageCache(wake: { waker.wake() })
            icons = launcherNotes.map { note in
                imageCache.themedIcon(names: note.iconNames, theme: nil, sizePt: 18.0, scale: 2.0)
            }
            cache = imageCache
        }
        if wait {
            for icon in icons {
                _ = icon.wait()
            }
        }
    }
}

public func launcherMatches(_ query: String) -> [Int] {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if q.isEmpty { return Array(launcherNotes.indices) }
    return launcherNotes.indices.filter { launcherNotes[$0].title.lowercased().contains(q) }
}

private func launcherItemIcon<S>(
    _ icon: CachedImage?,
    title: String,
    on: Bool,
    t: ThemeTokens
) -> El<S> {
    if let img = icon, img.size != nil {
        return el().size(18.0, 18.0).pixelsFit(img.pixels, .fit)
    }
    let initial = title.first.map(String.init) ?? "•"
    let bg = on ? Color.white.alpha(0.22) : t.controlOff.alpha(0.75)
    let fg = on ? Color.white : t.textSecondary
    let box: El<S> = el()
        .size(18.0, 18.0)
        .rounded(4.0)
        .bg(bg)
        .center()
        .child(text(initial).font(Tok.Typography.label).color(fg))
    if icon?.isNotFound == true {
        return box
    }
    return box.opacity(0.6)
}

private func openPicked(_ s: inout LauncherWindowState, tx: inout Tx) {
    let found = launcherMatches(s.query.text)
    guard s.picked >= 0 && s.picked < found.count else { return }
    let i = found[s.picked]
    s.notes.update { n, ntx in n.selectNote(i, tx: &ntx) }
    s.notes.focus()
    s.query.clear()
    s.picked = 0
    tx.closeWindow()
}

public func notesWindowView(_ s: NotesWindowState, _ cx: inout Cx<NotesWindowState>, desktop: Bool) -> El<NotesWindowState> {
    let t = Tok.theme(dark: true)
    let accent = Tok.accent(0, dark: true)
    let selectedIndex = min(max(0, s.selected), launcherNotes.count - 1)
    let entry = launcherNotes[selectedIndex]
    let isEdited = selectedIndex < s.edited.count ? s.edited[selectedIndex] : false

    func trafficLight(_ c: Color, dot: Bool) -> El<NotesWindowState> {
        let base: El<NotesWindowState> = el()
            .size(12.0, 12.0)
            .rounded(6.0)
            .center()
            .bg(s.focused ? c : t.controlOff)
        if dot {
            return base.child(el().size(4.0, 4.0).rounded(2.0).bg(Color.black.alpha(0.55)))
        }
        return base
    }

    let barTitle = s.representedAttached ? entry.file : "Notes"
    let titleBar: El<NotesWindowState> = row()
        .h(38.0)
        .px(14.0)
        .gap(8.0)
        .itemsCenter()
        .child(trafficLight(Color(r: 1.0, g: 0.37, b: 0.34, a: 1.0), dot: isEdited))
        .child(trafficLight(Color(r: 1.0, g: 0.74, b: 0.18, a: 1.0), dot: false))
        .child(trafficLight(Color(r: 0.16, g: 0.79, b: 0.25, a: 1.0), dot: false))
        .child(spacer())
        .child(text(barTitle).font(Tok.Typography.title).color(t.textSecondary))
        .child(spacer())
        .child(el().w(52.0))

    var list: El<NotesWindowState> = col().key("list").w(170.0).hFull().px(8.0).gap(2.0)
    for (i, item) in launcherNotes.enumerated() {
        let on = i == selectedIndex
        let dirty = i < s.edited.count && s.edited[i]
        let suffix = dirty ? " •" : ""
        let icon: CachedImage? = i < s.icons.count ? s.icons[i] : nil
        list = list.child(
            row()
                .key("note-\(i)")
                .h(30.0)
                .px(10.0)
                .gap(8.0)
                .rounded(6.0)
                .itemsCenter()
                .bg(on ? accent.alpha(0.85) : Color.transparent)
                .child(launcherItemIcon(icon, title: item.title, on: on, t: t))
                .child(text("\(item.title)\(suffix)").font(Tok.Typography.body).color(on ? Color.white : t.text))
                .onClick { state, tx in state.selectNote(i, tx: &tx) }
        )
    }

    func chip(_ key: String, _ labelText: String, active: Bool) -> El<NotesWindowState> {
        row()
            .key(key)
            .role(.button)
            .label(labelText)
            .focusable(true)
            .h(26.0)
            .px(10.0)
            .rounded(6.0)
            .itemsCenter()
            .bg(active ? accent.alpha(0.85) : t.controlOff.alpha(0.75))
            .child(text(labelText).font(Tok.Typography.label).color(active ? Color.white : t.text))
    }

    let toggleEdited: El<NotesWindowState> = chip(
        "toggle-edited",
        isEdited ? "Edited (mark saved)" : "Mark edited",
        active: isEdited
    ).onClick { state, tx in
        let next = !state.edited[state.selected]
        state.edited[state.selected] = next
        tx.setDocumentEdited(next)
    }

    let toggleFile: El<NotesWindowState> = chip(
        "toggle-file",
        s.representedAttached ? "Clear proxy file" : "Attach proxy file",
        active: s.representedAttached
    ).onClick { state, tx in
        state.representedAttached.toggle()
        tx.setRepresentedFile(state.representedAttached ? launcherNotePath(index: state.selected) : nil)
    }

    let docStatus: String = if s.representedAttached {
        "\(launcherNotePath(index: selectedIndex).path) · accepts_first_mouse: false"
    } else {
        "No represented file · accepts_first_mouse: false"
    }

    let page: El<NotesWindowState> = col()
        .key("page")
        .grow(1.0)
        .hFull()
        .p(20.0)
        .gap(10.0)
        .bg(t.bg)
        .child(text(entry.title).font(Tok.Typography.title.lh(22.0)).color(t.text))
        .child(text(entry.body).font(Tok.Typography.body.lh(20.0)).color(t.textSecondary).wrapText())
        .child(spacer())
        .child(row().gap(8.0).child(toggleEdited).child(toggleFile))
        .child(text(docStatus).font(Tok.Typography.label).color(t.textSecondary.alpha(0.75)))
        .child(text("⌘Space to search").font(Tok.Typography.label).color(t.textSecondary.alpha(0.7)))

    var root: El<NotesWindowState> = col()
        .wFull()
        .hFull()
        .bg(t.card)
        .child(desktop ? titleBar : el().h(28.0))
        .child(row().wFull().grow(1.0).child(list).child(page))

    if s.prompt != .none {
        let isQuit = s.prompt == .quit
        let unsaved = s.edited.filter { $0 }.count
        let verb = isQuit ? "quitting" : "closing"
        let promptBody = unsaved == 1
            ? "1 note has unsaved changes. Save before \(verb)?"
            : "\(unsaved) notes have unsaved changes. Save before \(verb)?"
        let discardLabel = isQuit ? "Discard & Quit" : "Discard & Close"
        let saveLabel = isQuit ? "Save & Quit" : "Save & Close"

        let cancel: El<NotesWindowState> = chip("close-cancel", "Cancel", active: false)
            .onClick { state in state.prompt = .none }
        let discard: El<NotesWindowState> = chip("close-discard", discardLabel, active: false)
            .onClick { state, tx in
                state.clearUnsaved(tx: &tx)
                if isQuit { tx.requestQuit() } else { tx.closeWindow() }
            }
        let save: El<NotesWindowState> = chip("close-save", saveLabel, active: true)
            .onClick { state, tx in
                state.clearUnsaved(tx: &tx)
                if isQuit { tx.requestQuit() } else { tx.closeWindow() }
            }

        let dialog: El<NotesWindowState> = col()
            .key("close-confirm-dialog")
            .role(.dialog)
            .label("Unsaved changes")
            .modal(clickOutside: true) { state in state.prompt = .none }
            .w(340.0)
            .p(18.0)
            .gap(12.0)
            .rounded(10.0)
            .bg(t.card)
            .border(1.0, Color.white.alpha(0.14))
            .child(text("Unsaved changes").font(Tok.Typography.title).color(t.text))
            .child(text(promptBody).font(Tok.Typography.body).color(t.textSecondary))
            .child(row().gap(8.0).child(spacer()).child(cancel).child(discard).child(save))

        let scrim: El<NotesWindowState> = el()
            .key("close-confirm-scrim")
            .pin(top: 0.0, right: 0.0, bottom: 0.0, left: 0.0)
            .bg(Color.black.alpha(0.45))
            .center()
            .child(dialog)
        root = root.child(scrim)
    }

    return root
}

public func launcherPanelView(_ s: LauncherWindowState, _ cx: inout Cx<LauncherWindowState>) -> El<LauncherWindowState> {
    let t = Tok.theme(dark: true)
    let accent = Tok.accent(0, dark: true)
    let found = launcherMatches(s.query.text)

    let field: El<LauncherWindowState> = Rune.textInput(key: "query", \.query)
        .label("Search notes")
        .autofocus()
        .font(Tok.Typography.body.lh(26.0))
        .grow(1.0)
        .color(t.text)
        .placeholder("Search notes", color: t.textSecondary)
        .onKey { state, ev, tx in
            let n = launcherMatches(state.query.text).count
            switch ev.key {
            case .arrowDown where n > 0:
                state.picked = (state.picked + 1) % n
                return true
            case .arrowUp where n > 0:
                state.picked = (state.picked + n - 1) % n
                return true
            case .escape:
                tx.closeWindow()
                return true
            default:
                return false
            }
        }
        .onChange { state, _, _ in state.picked = 0 }
        .onSubmit { state, _, tx in openPicked(&state, tx: &tx) }

    var panel: El<LauncherWindowState> = col()
        .key("panel")
        .wFull()
        .grow(1.0)
        .rounded(14.0)
        .clipRounded(14.0)
        .bg(t.card)
        .border(1.0, Color.white.alpha(0.1))
        .child(
            row()
                .h(56.0)
                .px(18.0)
                .gap(12.0)
                .itemsCenter()
                .windowDrag()
                .child(text("⌕").font(Tok.Typography.title.lh(26.0)).color(t.textSecondary))
                .child(field)
        )

    if !found.isEmpty {
        var results: El<LauncherWindowState> = col().key("results").p(6.0).gap(2.0)
        for (rowIdx, noteIdx) in found.enumerated() {
            let on = rowIdx == s.picked
            let icon: CachedImage? = noteIdx < s.icons.count ? s.icons[noteIdx] : nil
            results = results.child(
                row()
                    .key("result-\(noteIdx)")
                    .h(36.0)
                    .px(12.0)
                    .gap(10.0)
                    .rounded(8.0)
                    .itemsCenter()
                    .bg(on ? accent.alpha(0.85) : Color.transparent)
                    .child(launcherItemIcon(icon, title: launcherNotes[noteIdx].title, on: on, t: t))
                    .child(text(launcherNotes[noteIdx].title).font(Tok.Typography.body).color(on ? Color.white : t.text))
            )
        }
        panel = panel
            .child(el().h(1.0).wFull().bg(t.separator))
            .child(results)
    }

    // 8-way interactive resize strips around the borderless launcher window.
    let edge: Float = 6.0
    let corner: Float = 12.0
    let cornerGrip: El<LauncherWindowState> = el()
        .key("resize-se")
        .pin(right: 0.0, bottom: 0.0)
        .size(corner, corner)
        .windowResize(.southEast)
        .child(el().pin(right: 4.0, bottom: 4.0).size(5.0, 5.0).rounded(2.5).bg(Color.white.alpha(0.22)))

    return col()
        .wFull()
        .hFull()
        .child(panel)
        .child(el().key("resize-n").pin(top: 0.0, right: corner, left: corner).h(edge).windowResize(.north))
        .child(el().key("resize-s").pin(right: corner, bottom: 0.0, left: corner).h(edge).windowResize(.south))
        .child(el().key("resize-w").pin(top: corner, bottom: corner, left: 0.0).w(edge).windowResize(.west))
        .child(el().key("resize-e").pin(top: corner, right: 0.0, bottom: corner).w(edge).windowResize(.east))
        .child(el().key("resize-nw").pin(top: 0.0, left: 0.0).size(corner, corner).windowResize(.northWest))
        .child(el().key("resize-ne").pin(top: 0.0, right: 0.0).size(corner, corner).windowResize(.northEast))
        .child(el().key("resize-sw").pin(bottom: 0.0, left: 0.0).size(corner, corner).windowResize(.southWest))
        .child(cornerGrip)
}

public func launcherMenuBarView(_ s: (), _ cx: inout Cx<()>) -> El<()> {
    let ink = Color.white.alpha(0.92)
    func item(_ s: String) -> El<()> { text(s).font(Tok.Typography.body).color(ink) }
    return row()
        .wFull()
        .hFull()
        .px(14.0)
        .gap(18.0)
        .itemsCenter()
        .bg(Color.black.alpha(0.22))
        .child(text("◆").font(Tok.Typography.title).color(ink))
        .child(text("Notes").font(Tok.Typography.title).color(ink))
        .child(item("File"))
        .child(item("Edit"))
        .child(item("View"))
        .child(item("Window"))
        .child(spacer())
        .child(item("Sat 9:41"))
}

@main
public enum RuneLauncherApp {
    public static func makeWindows(
        desktop: Bool = CommandLine.arguments.contains("--desktop"),
        displays: [DisplayInfo] = systemDisplays()
    ) -> [AnyWindowSpec] {
        var notes = App<NotesWindowState>(
            "Notes",
            size: Vec2(560.0, 340.0),
            init: { NotesWindowState() },
            view: { s, cx in notesWindowView(s, &cx, desktop: desktop) }
        )
        let notesHandle = notes.handle()
        notes = notes
            .keepRunning()
            .setup { waker in
                notesHandle.update { s, _ in s.loadIcons(waker: waker, wait: false) }
            }
            .scene("themed-icons") { s, _ in
                s.loadIcons(wait: true)
            }
            .scene("document-edited") { s, _ in
                s.loadIcons(wait: true)
                s.edited[0] = true
            }
            .scene("unsaved-close") { s, _ in
                s.loadIcons(wait: true)
                s.edited[0] = true
                s.prompt = .close
            }
            .scene("unsaved-quit") { s, _ in
                s.loadIcons(wait: true)
                s.edited[0] = true
                s.prompt = .quit
            }
            .macosWindow(
                MacWindowOptions(
                    hidesTitle: false,
                    acceptsFirstMouse: false,
                    representedFile: launcherNotePath(index: 0).path,
                    titleFromFile: true
                )
            )
            .onCloseRequest(notesCloseRequest)
            .onQuitRequest(notesQuitRequest)
            .onFocus { s, focused, _ in s.focused = focused }

        let placeholder = App<LauncherWindowState>(
            "Launcher",
            size: Vec2(560.0, 220.0),
            init: {
                LauncherWindowState(query: TextEdit(""), picked: 0, me: AppHandle<LauncherWindowState>(), notes: notesHandle)
            },
            view: launcherPanelView
        )
        let launcherHandle = placeholder.handle()
        let launcher = placeholder
            .windowless()
            .setup { waker in
                launcherHandle.update { s, _ in s.loadIcons(waker: waker, wait: false) }
            }
            .scene("themed-icons") { s, _ in
                s.loadIcons(wait: true)
            }
            .initState {
                var query = TextEdit("")
                query.setCursor(utf8Offset: 0, extendSelection: false)
                return LauncherWindowState(query: query, picked: 0, me: launcherHandle, notes: notesHandle)
            }
            .globalShortcut("cmd+space", label: "Toggle Launcher") { s, _ in
                s.shownCount += 1
                s.me.place(.primary, .edge(.top, margin: 150.0, align: .center, inset: 0.0))
                s.me.show()
            }
            .onFocus { _, focused, tx in
                if !focused { tx.closeWindow() }
            }

        let launcherOptions: ConfiguredWindowOptions
        #if os(macOS)
        launcherOptions = WindowOptions.launcherPanel()
        #else
        launcherOptions = ConfiguredWindowOptions(options: WindowOptions(
            minSize: Vec2(360.0, 140.0),
            resizable: true,
            transparent: true,
            borderless: true,
            visible: false
        ))
        #endif

        var windows: [AnyWindowSpec] = [
            AppWindowSpec.fromApp(notes, key: "notes").boxed(),
            AppWindowSpec.fromApp(launcher, key: "launcher")
                .configuredOptions(launcherOptions)
                .boxed(),
        ]

        if desktop, let d = displays.first(where: \.primary) ?? displays.first {
            let barOpts = WindowOptions(
                minSize: Vec2(0.0, 0.0),
                transparent: true,
                alwaysOnTop: true,
                borderless: true,
                clickThrough: true,
                position: d.position,
                physicalSize: (d.size.0, UInt32((24.0 * d.scale).rounded()))
            )
            let menuBar = App<()>("Menu bar", size: Vec2(0.0, 24.0), init: { () }, view: launcherMenuBarView)
            windows.append(
                AppWindowSpec.fromApp(menuBar, key: "menu-bar")
                    .configuredOptions(barOpts.macos(MacWindowOptions(shadow: false)))
                    .boxed()
            )
        }

        return windows
    }

    public static func main() throws {
        let desktop = CommandLine.arguments.contains("--desktop")
        try runWindows { displays in
            makeWindows(desktop: desktop, displays: displays)
        }
    }
}
