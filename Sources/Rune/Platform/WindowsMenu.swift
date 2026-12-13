#if os(Windows)
import CRuneWin32
import Foundation

@MainActor
private final class Win32MenuSelection {
    var select: (UInt32, UInt64) -> Void = { _, _ in }
}

private func win32MenuSelected(_ context: UnsafeMutableRawPointer?, _ command: UInt32, _ revision: UInt64) {
    guard let context else { return }
    let selection = Unmanaged<Win32MenuSelection>.fromOpaque(context).takeUnretainedValue()
    // WM_COMMAND runs in the thread that owns this window and its Rune runtime.
    MainActor.assumeIsolated { selection.select(command, revision) }
}

/// Each standard OS-decorated window owns its Win32 menu bar (`native_menu/win32.rs`, 5edfbe9aa).
/// Replacement builds an independent tree from a `Win32MenuBarPlan` and swaps it atomically once
/// the native menu loop releases its active popup. Custom-titlebar and borderless windows are
/// created with `attached == false`: they never get a bar, and its accelerators stay inactive.
@MainActor
final class WindowsMenu<State> {
    private let window: OpaquePointer
    private let shared: AppShared<State>
    private let attached: Bool
    private let selection = Win32MenuSelection()
    private var native: OpaquePointer?
    /// The revision the native bar currently shows, and the plan it was built from.
    private var revision: UInt64?
    private var plan = Win32MenuBarPlan()
    private var lastAttempt: UInt64?
    private var consumedScans: Set<UInt32> = []

    init(window: OpaquePointer, shared: AppShared<State>, attached: Bool) {
        self.window = window
        self.shared = shared
        self.attached = attached
        selection.select = { [weak self] command, revision in
            guard let self, self.revision == revision, let command = UInt16(exactly: command),
                  let id = plan.commands.lookup(command) else { return }
            _ = AppMenuBridge.fireIfCurrent(id: id, revision: revision, for: shared)
        }
    }

    var hasNativeMenubar: Bool {
        attached && rune_win_menu_attached(native) != 0
    }

    func close() {
        rune_win_menu_close(native)
        native = nil
    }

    func synchronize() {
        guard attached, rune_win_menu_tracking(native) == 0 else { return }
        let snapshot = AppMenuBridge.snapshot(for: shared)
        guard snapshot.revision != lastAttempt else { return }
        lastAttempt = snapshot.revision
        let next = Win32MenuBar.plan(snapshot.items) { RuneLabels.shared.label(for: .menu($0)) }
        do {
            if !next.tops.isEmpty {
                try install(next, revision: snapshot.revision)
            } else if let native, rune_win_menu_install(native, nil, snapshot.revision) == 0 {
                throw MenuError.backend("SetMenu could not remove the window menu")
            }
            // A plan with no named menus attaches no bar, but its tables still replace the old ones.
            plan = next
            revision = snapshot.revision
        } catch {
            AppMenuBridge.recordError((error as? MenuError) ?? .backend(String(describing: error)), for: shared)
        }
    }

    private func install(_ next: Win32MenuBarPlan, revision: UInt64) throws {
        if native == nil {
            native = rune_win_menu_open(rune_win_hwnd(window), Unmanaged.passUnretained(selection).toOpaque(), win32MenuSelected)
        }
        guard let native, let draft = rune_win_menu_begin() else { throw MenuError.backend("CreateMenu failed") }
        defer { rune_win_menu_dispose(draft) }
        for top in next.tops {
            guard try wide(top.title).withUnsafeBufferPointer({ rune_win_menu_section(draft, $0.baseAddress) }) != 0 else {
                throw MenuError.backend("AppendMenuW failed for top-level menu")
            }
            try append(top.entries, to: draft)
        }
        guard rune_win_menu_install(native, draft, revision) != 0 else {
            throw MenuError.backend("SetMenu failed")
        }
    }

    private func append(_ entries: [Win32MenuEntryPlan], to draft: OpaquePointer) throws {
        for entry in entries {
            switch entry {
            case .separator:
                guard rune_win_menu_item(draft, 0, nil, 1, 0) != 0 else {
                    throw MenuError.backend("AppendMenuW failed for separator")
                }
            case .action(let commandId, let label, let flags):
                let enabled = flags & Win32MenuBar.flagGrayed == 0
                let checked = flags & Win32MenuBar.flagChecked != 0
                guard try wide(label).withUnsafeBufferPointer({
                    rune_win_menu_item(draft, UInt32(commandId), $0.baseAddress, enabled ? 1 : 0, checked ? 1 : 0)
                }) != 0 else { throw MenuError.backend("AppendMenuW failed for action item") }
            case .submenu(let label, let flags, let children):
                guard try wide(label).withUnsafeBufferPointer({
                    rune_win_menu_submenu_begin(draft, $0.baseAddress, flags)
                }) != 0 else { throw MenuError.backend("AppendMenuW failed for submenu") }
                try append(children, to: draft)
                guard rune_win_menu_submenu_end(draft) != 0 else { throw MenuError.backend("AppendMenuW failed for submenu") }
            }
        }
    }

    /// Plan labels are already escaped (`Win32MenuBar.escapeTitle`).
    private func wide(_ label: String) throws -> [UInt16] {
        guard !label.utf8.contains(0) else { throw MenuError.invalid("NUL in Windows menu label") }
        return Array(label.utf16) + [0]
    }

    private func match(_ event: KeyEvent, physical: PhysicalKeyCode?) -> (id: String, keysFirst: Bool, revision: UInt64)? {
        guard let revision, let hit = plan.findAccelerator(physical: physical, logical: event, mods: event.mods) else { return nil }
        return (hit.id, hit.keysFirst, revision)
    }

    func lostFocus() { consumedScans.removeAll() }

    func takeRelease(scan: UInt32) -> Bool { consumedScans.remove(scan) != nil }

    /// Named keys and Ctrl shortcuts carry their logical event at WM_KEYDOWN. Ordinary
    /// printable input receives its layout-dependent logical event later at WM_CHAR.
    func keyDown(vk: UInt32, scan: UInt32, shortcut: UnicodeScalar?, mods: Mods, altGr: Bool,
                 deliver: () -> Bool) -> Bool {
        guard !altGr else { return deliver() }
        let mapped = Win32KeyMap.translate(virtualKey: vk, shift: mods.shift)
        let char = shortcut.flatMap { $0.value >= 32 && $0.value != 127 ? String($0) : nil }
        let candidate: Key?
        let waitsForChar: Bool
        switch mapped {
        case .text, nil:
            candidate = char.map(Key.text) ?? mapped
            waitsForChar = !mods.ctrl
        case .space:
            candidate = mapped
            waitsForChar = !(mods.ctrl || mods.alt || mods.logo)
        default:
            candidate = mapped
            waitsForChar = false
        }
        guard let key = candidate else { return deliver() }
        let physical = Win32Keyboard.physicalKey(scan: scan) ?? PhysicalKeyCode.from(key)
        guard let item = match(KeyEvent(key: key, mods: mods), physical: physical) else { return deliver() }
        if item.keysFirst {
            if KeyFallback.$native.withValue(.menu, operation: deliver) { return true }
            return !waitsForChar && AppMenuBridge.fireIfCurrent(id: item.id, revision: item.revision, for: shared)
        }
        if AppMenuBridge.fireIfCurrent(id: item.id, revision: item.revision, for: shared) {
            consumedScans.insert(scan)
            return true
        }
        return deliver()
    }

    func character(_ event: KeyEvent, deliver: () -> Bool) -> Bool {
        guard let item = match(event, physical: nil) else { return deliver() }
        if item.keysFirst {
            return KeyFallback.$native.withValue(.menu, operation: deliver) ||
                AppMenuBridge.fireIfCurrent(id: item.id, revision: item.revision, for: shared)
        }
        return AppMenuBridge.fireIfCurrent(id: item.id, revision: item.revision, for: shared) || deliver()
    }
}
#endif
