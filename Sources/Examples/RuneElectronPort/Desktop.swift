import Foundation
import Rune
import RuneNotify

func nativeMenuItems() -> [NativeMenuItem<Workspace>] {
    let file = NativeMenuLocation.named("File")
    let window = NativeMenuLocation.named("Window")
    return [
        .init(id: "file-new", title: "New Document", location: file, keyEquivalent: "mod+n") { s, tx in
            s.newDoc(WindowSlot(tx.windowKey), &tx)
        },
        .init(id: "file-open", title: "Open…", location: file, keyEquivalent: "mod+o") { _, tx in
            openFilesDialog(&tx)
        },
        .init(id: "file-save", title: "Save", location: file, keyEquivalent: "mod+s") { s, tx in
            s.saveActive(WindowSlot(tx.windowKey), &tx)
        },
        .init(id: "file-save-as", title: "Save As…", location: file) { s, tx in saveFileDialog(s, &tx) },
        .separator(location: file),
        .init(id: "file-close", title: "Close Window", location: file, keyEquivalent: "mod+w") { s, tx in
            requestCloseFromUI(&s, &tx)
        },
        .init(id: "file-quit", title: "Quit Electron Port", location: file, keyEquivalent: "mod+q") { s, tx in
            requestQuitFromUI(&s, &tx)
        },
        .init(id: "window-secondary", title: "Focus Secondary Window", location: window) { s, tx in
            s.focusSlot(.secondary, &tx)
        },
        .init(id: "window-notify", title: "Post Background Notification", location: window) { s, tx in
            triggerBackgroundNotification(&s, WindowSlot(tx.windowKey))
        },
    ]
}

func onKey(_ state: inout Workspace, _ event: KeyEvent, _ tx: inout Tx) -> Bool {
    let slot = WindowSlot(tx.windowKey)
    switch event.key {
    case .command("n"): state.newDoc(slot, &tx)
    case .command("o"): openFilesDialog(&tx)
    case .command("s"): state.saveActive(slot, &tx)
    case .command("w"): requestCloseFromUI(&state, &tx)
    case .command("q"): requestQuitFromUI(&state, &tx)
    default: return false
    }
    return true
}

func requestCloseFromUI(_ state: inout Workspace, _ tx: inout Tx) {
    if onCloseRequest(&state, &tx) == .close { tx.closeWindow() }
}

func requestQuitFromUI(_ state: inout Workspace, _ tx: inout Tx) {
    if onQuitRequest(&state, &tx) == .quit { tx.quit() }
}

func onCloseRequest(_ state: inout Workspace, _ tx: inout Tx) -> CloseResponse {
    let slot = WindowSlot(tx.windowKey)
    guard state.activeDoc(slot).dirty else { return .close }
    state.prompt = .close(slot)
    return .defer
}

func onQuitRequest(_ state: inout Workspace, _ tx: inout Tx) -> QuitResponse {
    guard state.unsavedCount > 0 else { return .quit }
    state.prompt = .quit
    return .defer
}

func onPlacement(_ state: inout Workspace, _ placement: WindowPlacement, _ tx: inout Tx) -> Bool {
    state.recordPlacement(WindowSlot(tx.windowKey), placement)
    return false
}

func openFilesDialog(_ tx: inout Tx) {
    let options = FileDialogOptions(title: "Open Documents", allowsMultipleSelection: true)
        .filter("Markdown & Text", extensions: ["md", "txt"])
    tx.openFiles(options) { (s: inout Workspace, result: FileDialogFilesResult, tx: inout Tx) in
        switch result {
        case .success(let paths?):
            s.openFromPaths(WindowSlot(tx.windowKey), paths.map { URL(fileURLWithPath: $0) }, &tx)
        case .success(nil): s.status = "Open dialog cancelled"
        case .failure(let error): s.status = "Open dialog unavailable: \(error)"
        }
    }
}

func saveFileDialog(_ state: Workspace, _ tx: inout Tx) {
    let slot = WindowSlot(tx.windowKey)
    let selected = state.activeDoc(slot)
    let options = FileDialogOptions(title: "Save Document", fileName: "\(selected.id).md")
        .filter("Markdown", extensions: ["md"])
    tx.saveFile(options) { (s: inout Workspace, result: FileDialogResult, tx: inout Tx) in
        switch result {
        case .success(let path?):
            guard let handle = s.appHandle, let doc = s.docs.first(where: { $0.instance == selected.instance }) else { return }
            let contents = doc.body.text
            RuneTask.spawn(name: "electron-port save file") {
                let outcome = Result { try contents.write(to: path, atomically: true, encoding: .utf8) }
                handle.update { state, tx in
                    guard let i = state.docs.firstIndex(where: { $0.instance == doc.instance }) else { return }
                    switch outcome {
                    case .success:
                        state.docs[i].path = path
                        // A user can keep editing while the write is in progress.
                        if state.docs[i].body.text == contents { state.docs[i].dirty = false }
                        state.status = "Saved \"\(doc.title)\" to \(path.path)"
                        state.syncWindowChrome(WindowSlot(tx.windowKey), &tx)
                    case .failure(let error):
                        state.status = "Save failed: \(error)"
                    }
                }
            }
        case .success(nil): s.status = "Save dialog cancelled"
        case .failure(let error): s.status = "Save dialog unavailable: \(error)"
        }
    }
}

func openRowContextMenu(_ index: Int, slot: WindowSlot, press: PointerPress,
                        doc: Document, canDelete: Bool, tx: inout Tx) {
    let menu = PopupMenu()
        .item("open-other", "Open in \(slot.other.label)")
        .item("duplicate", "Duplicate")
        .item("toggle-dirty", doc.dirty ? "Mark Saved" : "Mark Unsaved", checked: doc.dirty)
        .item("copy-link", "Copy Deep Link")
        .separator()
        .item("delete", "Delete", enabled: canDelete)
    tx.popupMenu(menu, at: press) { (state: inout Workspace, picked: String?, tx: inout Tx) in
        guard state.docs.indices.contains(index), state.docs[index].instance == doc.instance else { return }
        switch picked {
        case "open-other":
            state.selectDoc(slot.other, index, &tx)
            state.focusSlot(slot.other, &tx)
        case "duplicate": state.duplicateDoc(index, slot, &tx)
        case "toggle-dirty": state.toggleDirty(index, slot, &tx)
        case "copy-link":
            let link = "\(electronScheme)://open/\(doc.id)"
            tx.copyText(link)
            state.status = "Copied \(link)"
        case "delete": state.deleteDoc(index, slot, &tx)
        default: break
        }
    }
}

func triggerBackgroundNotification(_ state: inout Workspace, _ slot: WindowSlot) {
    let doc = state.activeDoc(slot)
    let title = doc.title, id = doc.id, quiet = state.quietMode
    guard let handle = state.appHandle else {
        state.status = "Notification simulated for \"\(title)\" (headless)"
        return
    }
    state.status = "Background task posting notification for \"\(title)\"…"
    RuneTask.spawn(name: "electron-port notify") {
        let note = Notification(id: "doc-\(id)", title: "Review: \(title)")
            .body("Click to focus this document window in Electron Port.")
            .info("doc", id)
            .sound(!quiet)
        let posted = RuneNotify.post(note)
        handle.update { s, _ in
            s.status = posted ? "Posted OS notification for \"\(title)\""
                : "Notification unavailable for \"\(title)\" (macOS requires a bundled .app)"
        }
    }
}

func installNotificationClickHandler(_ handle: AppHandle<Workspace>) {
    RuneNotify.onClick { [weak handle] click in
        let doc = click.get("doc") ?? "welcome"
        handle?.update { state, tx in
            state.focusDocumentFromNotification(doc, token: click.activationToken, &tx)
        }
    }
}
