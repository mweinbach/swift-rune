import Foundation
import Rune
import RuneNotify
#if canImport(Dispatch)
import Dispatch
#endif

let electronAppID = "dev.rune.electron-port"
let electronScheme = "electronport"

enum WindowSlot: String, CaseIterable {
    case main, secondary

    init(_ key: String?) { self = key == "secondary" ? .secondary : .main }
    var other: Self { self == .main ? .secondary : .main }
    var label: String { self == .main ? "Main window" : "Secondary window" }
    var prefsKey: String { "window.\(rawValue)" }
}

/// Keep the tuple encoding used in Electron Port's preferences, including a null restore rect.
struct SavedPlacement: Codable, Sendable {
    let value: WindowPlacement

    init(_ placement: WindowPlacement) { value = placement }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        func point<T: Decodable>(_ c: inout UnkeyedDecodingContainer) throws -> (T, T) {
            var p = try c.nestedUnkeyedContainer()
            let point = (try p.decode(T.self), try p.decode(T.self))
            guard p.isAtEnd else { throw DecodingError.dataCorruptedError(in: p, debugDescription: "Invalid pair") }
            return point
        }
        var result = try WindowPlacement(
            position: point(&c), contentSize: point(&c), scale: c.decode(Double.self),
            maximized: c.decode(Bool.self), fullScreen: c.decode(Bool.self))
        if try !c.decodeNil() {
            var rect = try c.nestedUnkeyedContainer()
            result.restore = (try point(&rect), try point(&rect))
            guard rect.isAtEnd else { throw DecodingError.dataCorruptedError(in: rect, debugDescription: "Invalid rect") }
        }
        guard c.isAtEnd else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid placement") }
        value = result
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode([value.position.0, value.position.1])
        try c.encode([value.contentSize.0, value.contentSize.1])
        try c.encode(value.scale)
        try c.encode(value.maximized)
        try c.encode(value.fullScreen)
        if let (origin, size) = value.restore {
            var rect = c.nestedUnkeyedContainer()
            try rect.encode([origin.0, origin.1])
            try rect.encode([size.0, size.1])
        } else {
            try c.encodeNil()
        }
    }
}

enum UnsavedPrompt: Equatable {
    case none, close(WindowSlot), quit
}

struct Document {
    let id: String
    let title: String
    // Distinguish simultaneous reads of files with identical names.
    let instance = UUID()
    var path: URL?
    var body: TextEdit
    var dirty = false

    init(_ id: String, _ title: String, _ text: String) {
        self.id = id
        self.title = title
        body = TextEdit(text, multiline: true)
    }
}

struct Workspace {
    var docs: [Document] = [
        Document("welcome", "Migration checklist",
                 "Both windows read and mutate this Workspace directly without ipcMain or ipcRenderer.\n\nTry editing text, right-clicking a row in the list, or opening a deep link."),
        Document("ipc-notes", "Single-process state",
                 "UI handlers mutate Workspace on the UI thread.\nBackground tasks run on RuneTask.spawn and push results back with AppHandle.update."),
        Document("packaging", "Bundles & OS APIs",
                 "Window placement, menus, tray icons, file dialogs, and unsaved-close guards run from `swift run`.\nNotifications on macOS and custom URL schemes need a platform bundle or registration."),
    ]
    var nextDocNum = 4
    var mainDoc = 0
    var secondaryDoc = 1
    var prompt = UnsavedPrompt.none
    var quietMode = false
    var status = "Ready · two shared-state windows active"
    var lastDeepLink: String?
    var placements: [WindowSlot: WindowPlacement] = [:]
    let prefs: Prefs
    #if canImport(Dispatch)
    private let placementWriter = DispatchQueue(label: "dev.rune.electron-port.placement")
    #endif
    var appHandle: AppHandle<Workspace>?
    var mainWindow: WindowHandle?
    var secondaryWindow: WindowHandle?

    init(prefs: Prefs = .memory()) {
        self.prefs = prefs
        for slot in WindowSlot.allCases {
            placements[slot] = prefs.get(slot.prefsKey, as: SavedPlacement.self)?.value
        }
    }

    func activeIndex(_ slot: WindowSlot) -> Int {
        min(slot == .main ? mainDoc : secondaryDoc, docs.count - 1)
    }

    mutating func setActiveIndex(_ slot: WindowSlot, _ index: Int) {
        let clamped = min(max(index, 0), docs.count - 1)
        if slot == .main { mainDoc = clamped } else { secondaryDoc = clamped }
    }

    func activeDoc(_ slot: WindowSlot) -> Document { docs[activeIndex(slot)] }
    var unsavedCount: Int { docs.count(where: \.dirty) }

    func syncWindowChrome(_ slot: WindowSlot, _ tx: inout Tx) {
        let doc = activeDoc(slot)
        tx.setDocumentEdited(doc.dirty)
        tx.setTitle("\(doc.title)\(doc.dirty ? " •" : "") — \(slot.label) (Electron Port)")
        let count = unsavedCount
        let desc = count == 1 ? "1 unsaved document" : "\(count) unsaved documents"
        mainWindow?.setTaskbar(Taskbar().badge(UInt32(clamping: count), desc))
    }

    mutating func selectDoc(_ slot: WindowSlot, _ index: Int, _ tx: inout Tx) {
        guard docs.indices.contains(index) else { return }
        setActiveIndex(slot, index)
        status = "\(slot.label): opened \"\(docs[index].title)\""
        syncWindowChrome(slot, &tx)
    }

    mutating func newDoc(_ slot: WindowSlot, _ tx: inout Tx) {
        let number = nextDocNum
        nextDocNum += 1
        var doc = Document("draft-\(number)", "Draft \(number)", "")
        doc.dirty = true
        docs.append(doc)
        setActiveIndex(slot, docs.count - 1)
        status = "Created Draft \(number) (unsaved)"
        syncWindowChrome(slot, &tx)
    }

    mutating func duplicateDoc(_ index: Int, _ slot: WindowSlot, _ tx: inout Tx) {
        guard docs.indices.contains(index) else { return }
        let source = docs[index]
        var copy = Document("\(source.id)-copy-\(nextDocNum)", "\(source.title) (Copy)", source.body.text)
        nextDocNum += 1
        copy.dirty = true
        docs.append(copy)
        setActiveIndex(slot, docs.count - 1)
        status = "Duplicated \"\(copy.title)\""
        syncWindowChrome(slot, &tx)
    }

    mutating func deleteDoc(_ index: Int, _ slot: WindowSlot, _ tx: inout Tx) {
        guard docs.count > 1, docs.indices.contains(index) else { return }
        let removed = docs.remove(at: index)
        mainDoc = min(mainDoc, docs.count - 1)
        secondaryDoc = min(secondaryDoc, docs.count - 1)
        status = "Deleted \"\(removed.title)\""
        syncWindowChrome(slot, &tx)
    }

    mutating func toggleDirty(_ index: Int, _ slot: WindowSlot, _ tx: inout Tx) {
        guard docs.indices.contains(index) else { return }
        docs[index].dirty.toggle()
        let doc = docs[index]
        status = "Marked \"\(doc.title)\" \(doc.dirty ? "unsaved" : "saved")"
        syncWindowChrome(slot, &tx)
    }

    mutating func markCurrentEdited(_ slot: WindowSlot, _ tx: inout Tx) {
        let index = activeIndex(slot)
        guard !docs[index].dirty else { return }
        docs[index].dirty = true
        status = "Edited \"\(docs[index].title)\""
        syncWindowChrome(slot, &tx)
    }

    mutating func saveActive(_ slot: WindowSlot, _ tx: inout Tx) {
        let index = activeIndex(slot)
        docs[index].dirty = false
        status = "Saved \"\(docs[index].title)\""
        syncWindowChrome(slot, &tx)
    }

    mutating func saveAll(_ tx: inout Tx, discard: Bool = false) {
        for i in docs.indices { docs[i].dirty = false }
        prompt = .none
        status = discard ? "Discarded unsaved changes" : "Saved all documents"
        syncWindowChrome(WindowSlot(tx.windowKey), &tx)
    }

    mutating func openFromPaths(_ slot: WindowSlot, _ paths: [URL], _ tx: inout Tx) {
        guard !paths.isEmpty else { return }
        for path in paths {
            let name = path.lastPathComponent.isEmpty ? "Untitled" : path.lastPathComponent
            let id = slugFromName(name, fallback: nextDocNum)
            nextDocNum += 1
            var doc = Document(id, name, "Loading file off the UI thread…")
            doc.path = path
            docs.append(doc)
            let instance = doc.instance
            guard let handle = appHandle else { continue }
            RuneTask.spawn(name: "electron-port read file") {
                let loaded = Result { try String(contentsOf: path, encoding: .utf8) }
                handle.update { state, _ in
                    guard let i = state.docs.firstIndex(where: { $0.instance == instance }),
                          !state.docs[i].dirty else { return }
                    switch loaded {
                    case .success(let text):
                        state.docs[i].body.replaceText(text)
                        state.status = "Loaded \"\(name)\""
                    case .failure(let error):
                        state.docs[i].body.replaceText("Could not read \(path.path): \(error)")
                        state.status = "Could not read \"\(name)\""
                    }
                }
            }
        }
        setActiveIndex(slot, docs.count - 1)
        status = "Opened \(activeDoc(slot).title) in \(slot.label)"
        syncWindowChrome(slot, &tx)
    }

    @discardableResult
    mutating func openDeepLinkState(_ id: String) -> WindowSlot {
        let index = docs.firstIndex { $0.id == id } ?? docs.count
        if index == docs.count {
            docs.append(Document(id, titleFromSlug(id), "Opened via deep link \(electronScheme)://open/\(id)."))
        }
        let target: WindowSlot = secondaryDoc == index ? .secondary : .main
        if target == .main { mainDoc = index }
        lastDeepLink = "\(electronScheme)://open/\(id)"
        status = "Deep link -> \"\(docs[index].title)\" (\(target.label))"
        return target
    }

    mutating func openDeepLink(_ url: String, _ tx: inout Tx) {
        if let click = RuneNotify.clickFromURL(url), let id = click.get("doc") {
            focusDocumentFromNotification(id, token: click.activationToken, &tx)
            return
        }
        guard let id = parseDeepLink(url) else {
            status = "Ignored unrecognized URL: \(url)"
            return
        }
        let target = openDeepLinkState(id)
        syncWindowChrome(WindowSlot(tx.windowKey), &tx)
        focusSlot(target, &tx)
    }

    mutating func focusDocumentFromNotification(_ id: String, token: String?, _ tx: inout Tx) {
        let target = openDeepLinkState(id)
        status = "Notification click -> \(id) (\(target.label))"
        syncWindowChrome(WindowSlot(tx.windowKey), &tx)
        focusSlot(target, token: token, &tx)
    }

    func focusSlot(_ slot: WindowSlot, token: String? = nil, _ tx: inout Tx) {
        tx.focusWindow(slot.rawValue)
        switch slot {
        case .main:
            if let token { appHandle?.activate(token) } else { appHandle?.open() }
        case .secondary:
            if let token { secondaryWindow?.activate(token) } else { secondaryWindow?.open() }
        }
    }

    mutating func recordPlacement(_ slot: WindowSlot, _ placement: WindowPlacement) {
        placements[slot] = placement
        guard prefs.isPersistent else { return }
        #if canImport(Dispatch)
        placementWriter.async { [prefs] in
            savePlacement(placement, prefs: prefs, slot: slot)
        }
        #else
        savePlacement(placement, prefs: prefs, slot: slot)
        #endif
    }

    func flushPlacementsOnQuit() {
        guard prefs.isPersistent else { return }
        #if canImport(Dispatch)
        // Let previously queued moves finish before persisting the final geometry.
        placementWriter.sync {}
        #endif
        for (slot, placement) in placements {
            savePlacement(placement, prefs: prefs, slot: slot)
        }
    }
}

private func savePlacement(_ placement: WindowPlacement, prefs: Prefs, slot: WindowSlot) {
    do { try prefs.set(slot.prefsKey, value: SavedPlacement(placement)) }
    catch { RuneStandardIO.error("electron-port: failed to persist placement: \(error)\n") }
}

func parseDeepLink(_ url: String) -> String? {
    guard let split = url.range(of: "://"),
          url[..<split.lowerBound].lowercased() == electronScheme else { return nil }
    let path = url[split.upperBound...].prefix { $0 != "?" && $0 != "#" }
    guard path.hasPrefix("open/") else { return nil }
    let id = path.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    return id.isEmpty || id.contains("/") ? nil : id
}

func slugFromName(_ name: String, fallback: Int) -> String {
    var slug = ""
    for ch in name where ch.isASCII {
        if ch.isLetter || ch.isNumber {
            slug += ch.lowercased()
        } else if "-_ ".contains(ch), !slug.isEmpty, slug.last != "-" {
            slug += "-"
        }
    }
    if slug.last == "-" { slug.removeLast() }
    return slug.isEmpty ? "doc-\(fallback)" : slug
}

func titleFromSlug(_ slug: String) -> String {
    slug.split { $0 == "-" || $0 == "_" }.map { word in
        let first = word.prefix(1)
        return (first.first?.isASCII == true ? first.uppercased() : String(first)) + word.dropFirst()
    }.joined(separator: " ")
}
