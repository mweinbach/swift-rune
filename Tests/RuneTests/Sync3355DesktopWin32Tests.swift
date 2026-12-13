import Foundation
import Testing
@testable import Rune

/// Windows parts of upstream 1f3a96306..dc55e616e: Win32 menu bars (5edfbe9aa), CPU→GPU handover
/// frame policy (258773639), swap-chain slot backpressure (b2b3ced72), and the file-dialog
/// `add_to_recent` option (bf6dd2573).
@Suite("Sync3355 Desktop Win32")
struct Sync3355DesktopWin32Tests {

    // MARK: - Swap-chain slot backpressure (`window/win32/slot_tests.rs`, b2b3ced72)

    /// Takes on a full swap chain, registers the wait, and comes back with a timeout.
    private func timeout(_ slot: inout Win32FrameSlot) -> Win32FrameSlot.CameBack {
        #expect(slot.take(waitable: .timeout, register: { true }) == .later)
        #expect(slot.waiting)
        let outcome = slot.cameBack(.timedOut)
        #expect(!slot.waiting)
        return outcome
    }

    @Test("timeout_budget doubles exponentially and saturates safely")
    func timeoutBudget() {
        #expect(Win32FrameSlot.timeoutBudget(probes: 0) == 50)
        #expect(Win32FrameSlot.timeoutBudget(probes: 1) == 100)
        #expect(Win32FrameSlot.timeoutBudget(probes: 2) == 200)
        #expect(Win32FrameSlot.timeoutBudget(probes: 3) == 400)
        #expect(Win32FrameSlot.timeoutBudget(probes: 27) == .max)
        #expect(Win32FrameSlot.timeoutBudget(probes: 32) == .max)
        #expect(Win32FrameSlot.timeoutBudget(probes: .max) == .max)
        #expect(Win32FrameSlot.waitMilliseconds == 100)
        #expect(Win32FrameSlot.maxDrain == 64)
    }

    @Test("a timeout preserves backpressure instead of drawing")
    func timeoutKeepsBackpressure() {
        var slot = Win32FrameSlot()
        slot.presented()
        #expect(timeout(&slot) == .timedOut)
        #expect(slot.state == .owed(timeouts: 1, probes: 0))
        // Still full: the next gate keeps waiting instead of drawing.
        #expect(slot.take(waitable: .timeout, register: { true }) == .later)
        #expect(slot.waiting)
        slot.reset()
        #expect(slot.state == .free)
    }

    @Test("stale wakes while the wait is pending or nothing waits are ignored")
    func staleWakes() {
        var slot = Win32FrameSlot()
        #expect(slot.cameBack(.signalled) == .stale)
        slot.presented()
        #expect(slot.take(waitable: .timeout, register: { true }) == .later)
        #expect(slot.cameBack(.pending) == .stale)
        #expect(slot.waiting)
        #expect(slot.take(waitable: .timeout, register: { true }) == .later)
        #expect(slot.cameBack(.signalled) == .ready)
        #expect(!slot.waiting)
        #expect(slot.take(waitable: .timeout, register: { true }) == .draw)
    }

    @Test("keeps waiting and owed across an in-place resize reconfigure")
    func resizeReconfigure() {
        var slot = Win32FrameSlot()
        slot.presented()
        #expect(slot.take(waitable: .timeout, register: { true }) == .later)
        slot.reconfigured(ok: true)
        #expect(slot.waiting)
        #expect(slot.take(waitable: .timeout, register: { Issue.record("must not re-register"); return true }) == .later)
        #expect(slot.cameBack(.signalled) == .ready)
        #expect(slot.take(waitable: .timeout, register: { true }) == .draw)

        slot.presented()
        slot.reconfigured(ok: true)
        #expect(slot.take(waitable: .timeout, register: { true }) == .later)
        #expect(slot.waiting)
    }

    @Test("clears state on reset, failed reconfigure, lost or invalid waitable, or failed registration")
    func clears() {
        var slot = Win32FrameSlot()
        slot.presented()
        #expect(slot.take(waitable: .timeout, register: { true }) == .later)
        slot.reset()
        #expect(slot.take(waitable: .timeout, register: { true }) == .draw)

        slot.presented()
        #expect(slot.take(waitable: .timeout, register: { true }) == .later)
        slot.reconfigured(ok: false)
        #expect(!slot.waiting)
        #expect(slot.take(waitable: .timeout, register: { true }) == .draw)

        slot.presented()
        slot.reconfigured(ok: false)
        #expect(slot.take(waitable: .timeout, register: { true }) == .draw)

        slot.presented()
        #expect(slot.take(waitable: .timeout, register: { true }) == .later)
        #expect(slot.take(waitable: nil, register: { true }) == .draw, "losing the waitable clears the stale wait")
        #expect(!slot.waiting)

        // WAIT_FAILED / WAIT_ABANDONED on the non-blocking poll frees the slot.
        slot.presented()
        #expect(slot.take(waitable: .failed, register: { true }) == .draw)
        #expect(slot.state == .free)

        // No thread-pool wait: draw.
        slot.presented()
        #expect(slot.take(waitable: .timeout, register: { false }) == .draw)
        #expect(slot.state == .free)
    }

    @Test("recovers immediately on signal, drop, or replacement after timeouts")
    func recovers() {
        var slot = Win32FrameSlot()
        slot.presented()
        for _ in 0..<3 { #expect(timeout(&slot) == .timedOut) }
        #expect(slot.take(waitable: nil, register: { true }) == .draw)

        slot.presented()
        #expect(timeout(&slot) == .timedOut)
        #expect(slot.take(waitable: .signalled, register: { true }) == .draw)

        slot.presented()
        for _ in 0..<3 { #expect(timeout(&slot) == .timedOut) }
        #expect(slot.take(waitable: .timeout, register: { true }) == .later)
        #expect(slot.cameBack(.signalled) == .ready)
        #expect(slot.take(waitable: .timeout, register: { true }) == .draw)
    }

    @Test("backs off unconfirmed probes exponentially and resets on signal")
    func probesBackOff() {
        var slot = Win32FrameSlot()
        slot.presented()
        for _ in 0..<(Win32FrameSlot.timeoutBudget(probes: 0) - 1) { #expect(timeout(&slot) == .timedOut) }
        #expect(timeout(&slot) == .probe)
        #expect(slot.state == .probing(probes: 1))
        #expect(slot.take(waitable: .timeout, register: { true }) == .draw)

        // Presenting the unconfirmed probe doubles the next budget.
        slot.presented()
        #expect(slot.state == .owed(timeouts: 0, probes: 1))
        for _ in 0..<(Win32FrameSlot.timeoutBudget(probes: 1) - 1) { #expect(timeout(&slot) == .timedOut) }
        #expect(timeout(&slot) == .probe)
        #expect(slot.take(waitable: .timeout, register: { true }) == .draw)

        // Each unpaid probe consumes one release before a new draw can start.
        slot.presented()
        #expect(slot.surplus == 2)
        #expect(slot.take(waitable: .signalled, register: { true }) == .later)
        #expect(slot.cameBack(.signalled) == .debtPaid)
        #expect(slot.take(waitable: .signalled, register: { true }) == .draw)
        slot.presented()
        #expect(slot.state == .owed(timeouts: 0, probes: 0))
        for _ in 0..<(Win32FrameSlot.timeoutBudget(probes: 0) - 1) { #expect(timeout(&slot) == .timedOut) }
        #expect(timeout(&slot) == .probe)
    }

    @Test("came-back raw values match the C++ RunePresentQueue::awakened codes")
    func cameBackCodes() {
        #expect(Win32FrameSlot.CameBack.stale.rawValue == 0)
        #expect(Win32FrameSlot.CameBack.ready.rawValue == 1)
        #expect(Win32FrameSlot.CameBack.timedOut.rawValue == 2)
        #expect(Win32FrameSlot.CameBack.probe.rawValue == 3)
        #expect(Win32FrameSlot.CameBack.debtPaid.rawValue == 5)
        #expect(Win32FrameSlot.CameBack.recreateSurface.rawValue == 6)
        #expect(Win32FrameSlot.WaitOutcome.pending.rawValue == 0)
        #expect(Win32FrameSlot.WaitOutcome.signalled.rawValue == 1)
        #expect(Win32FrameSlot.WaitOutcome.timedOut.rawValue == 2)
    }

    // MARK: - Handover keeps the previous CPU frame (`window/win32/handover_tests.rs`, 258773639)

    private static let allReasons: [NeedsGpu] = [
        .linearBlend, .nativeSurfaces, .slugText, .compositor, .atlasResets, .effect, .rotatedLayer,
        .filteredLayer, .layerBlurUnsupported, .backdropInLayer, .outlineGlyph, .unbalancedLayer,
        .unknownKind(99), .target,
    ]

    @Test("drift counting runs only for an exact same-scene CPU frame")
    func driftCounting() {
        #expect(Win32CpuHandover.shouldCountDrift(shownCopied: true, lastFrame: .exact))
        for last in [Win32CpuLastFrame.none, .degraded, .held] {
            #expect(!Win32CpuHandover.shouldCountDrift(shownCopied: true, lastFrame: last))
        }
        for last in [Win32CpuLastFrame.none, .exact, .degraded, .held] {
            #expect(!Win32CpuHandover.shouldCountDrift(shownCopied: false, lastFrame: last))
        }
        #expect(Win32CpuHandover.driftSkipMessage(.held)
                == "rune: cpu boot drift: none to count, the CPU held its previous frame for the GPU")
        #expect(Win32CpuHandover.driftSkipReason(.degraded) == "the last CPU frame painted degraded")
        #expect(Win32CpuHandover.driftSkipReason(.none) == "the CPU showed no frame (the first needed the GPU)")
        #expect(Win32CpuHandover.driftSkipReason(.exact) == "the CPU showed no frame (the first needed the GPU)")
    }

    @Test("handover keeps the previous CPU frame instead of painting degraded effect slots")
    func handoverKeepsPreviousFrame() {
        for reason in Self.allReasons {
            #expect(Win32CpuHandover.needsGpuFrameAction(firstFrameReady: false, handingOver: false, reason: reason) == .waitForGpu)
            #expect(Win32CpuHandover.needsGpuFrameAction(firstFrameReady: false, handingOver: true, reason: reason) == .waitForGpu)
            #expect(Win32CpuHandover.needsGpuFrameAction(firstFrameReady: true, handingOver: true, reason: reason) == .keepPreviousFrame)
            let onCpu = Win32CpuHandover.needsGpuFrameAction(firstFrameReady: true, handingOver: false, reason: reason)
            #expect(onCpu == (reason.isDegradable ? .paintDegraded : .keepPreviousFrame))
        }
        #expect(Win32CpuHandover.lastFrame(after: .keepPreviousFrame, degradedPainted: false) == .held)
        #expect(Win32CpuHandover.lastFrame(after: .waitForGpu, degradedPainted: false) == .held)
        #expect(Win32CpuHandover.lastFrame(after: .paintDegraded, degradedPainted: true) == .degraded)
        #expect(Win32CpuHandover.lastFrame(after: .paintDegraded, degradedPainted: false) == .held)
        #expect(Win32CpuHandover.dibCapResumesHandover(handingOver: true, paused: true))
        #expect(!Win32CpuHandover.dibCapResumesHandover(handingOver: true, paused: false))
        #expect(!Win32CpuHandover.dibCapResumesHandover(handingOver: false, paused: true))
    }

    // MARK: - Win32 menu bars (`native_menu/win32_tests.rs`, 5edfbe9aa)

    private typealias Item = NativeMenuItem<Int>

    private func item(_ title: String, id: String, menu: String, key: String? = nil, keysFirst: Bool = false,
                      enabled: Bool = true, checked: Bool = false, after: String? = nil) -> Item {
        Item(id: id, title: title, location: .named(menu), afterId: after, keyEquivalent: key,
             keysFirst: keysFirst, enabled: enabled, checked: checked, action: { _, _ in })
    }

    @Test("label escaping and accelerator hint formatting")
    func labels() {
        #expect(Win32MenuBar.escapeTitle("Save & Close") == "Save && Close")
        #expect(Win32MenuBar.escapeTitle("Tab\tHere") == "Tab Here")
        #expect(Win32MenuBar.formatItemLabel("Copy & Paste", equivalent: nil) == "Copy && Paste")
        #expect(Win32MenuBar.formatItemLabel("Toggle Sidebar", equivalent: Chord(parsing: "mod+b")) == "Toggle Sidebar\tCtrl+B")
        #expect(Win32MenuBar.formatItemLabel("Playground", equivalent: Chord(parsing: "mod+shift+d")) == "Playground\tCtrl+Shift+D")
    }

    @Test("item and submenu flags encode enabled and checked state")
    func flags() {
        let s = Win32MenuBar.flagString, g = Win32MenuBar.flagGrayed, c = Win32MenuBar.flagChecked, p = Win32MenuBar.flagPopup
        #expect(Win32MenuBar.actionFlags(enabled: true, checked: false) == s)
        #expect(Win32MenuBar.actionFlags(enabled: false, checked: false) == s | g)
        #expect(Win32MenuBar.actionFlags(enabled: true, checked: true) == s | c)
        #expect(Win32MenuBar.actionFlags(enabled: false, checked: true) == s | g | c)
        #expect(Win32MenuBar.submenuFlags(enabled: true, checked: false) == s | p)
        #expect(Win32MenuBar.submenuFlags(enabled: false, checked: false) == s | p | g)
        #expect(Win32MenuBar.submenuFlags(enabled: true, checked: true) == s | p | c)
        #expect(Win32MenuBar.submenuFlags(enabled: false, checked: true) == s | p | g | c)
        #expect(Win32MenuBar.topMenuFlags() == s | p)
        #expect(Win32MenuBar.flagSeparator == 0x800)
    }

    @Test("command table allocates, looks up and refuses disabled or out-of-range ids")
    func commandTable() {
        var table = Win32MenuCommandTable()
        let first = table.alloc("sidebar", enabled: true)!
        let second = table.alloc("inspector", enabled: false)!
        let third = table.alloc("console", enabled: true)!
        #expect(first == Win32MenuBar.commandBase)
        #expect(second == Win32MenuBar.commandBase + 1)
        #expect(third == Win32MenuBar.commandBase + 2)
        #expect(table.count == 3)
        #expect(table.lookup(first) == "sidebar")
        #expect(table.lookup(second) == nil, "disabled item must not dispatch")
        #expect(table.lookup(third) == "console")
        #expect(table.lookup(Win32MenuBar.commandBase - 1) == nil)
        #expect(table.lookup(Win32MenuBar.commandBase + 3) == nil)
        #expect(table.lookup(0) == nil)
        #expect(table.lookup(Win32MenuBar.commandMax) == nil)

        #expect(Win32MenuBar.menuCommandId(wparam: UInt(first), lparam: 0) == first)
        #expect(Win32MenuBar.menuCommandId(wparam: UInt(Win32MenuBar.commandMax), lparam: 0) == Win32MenuBar.commandMax)
        #expect(Win32MenuBar.menuCommandId(wparam: UInt(first), lparam: 1) == nil, "child control HWND in lparam")
        #expect(Win32MenuBar.menuCommandId(wparam: (1 << 16) | UInt(first), lparam: 0) == nil, "non-menu notify code")
        #expect(Win32MenuBar.menuCommandId(wparam: 1, lparam: 0) == nil, "below commandBase")
        #expect(Win32MenuBar.menuCommandId(wparam: UInt(Win32MenuBar.commandMax) + 1, lparam: 0) == nil, "above commandMax")

        var full = Win32MenuCommandTable()
        let capacity = Int(Win32MenuBar.commandMax - Win32MenuBar.commandBase) + 1
        for index in 0..<capacity { #expect(full.alloc("item\(index)", enabled: true) != nil) }
        #expect(full.alloc("overflow", enabled: true) == nil)
    }

    @Test("plan groups, orders anchors and propagates disabled submenus")
    func plan() {
        let items: [Item] = [
            // macOS-only locations are omitted from the Win32 menu bar.
            .about(title: "About App", id: "about") { _, _ in },
            Item(id: "prefs", title: "Preferences", action: { _, _ in }),
            Item(id: "dock", title: "Dock Action", location: .dock, action: { _, _ in }),
            item("Docs", id: "docs", menu: "Help"),
            item("Sidebar", id: "sidebar", menu: "View", key: "mod+b", checked: true),
            .separator(location: .named("View")),
            item("After Sidebar 1", id: "after-1", menu: "View", after: "sidebar"),
            item("After Sidebar 2", id: "after-2", menu: "View", after: "sidebar"),
            item("Unknown Anchor", id: "unknown-anchor", menu: "View", after: "paste:"),
            .submenu(id: "disabled-group", title: "Disabled Group", location: .named("View"), enabled: false,
                     items: [Item(id: "blocked", title: "Blocked Leaf", keyEquivalent: "mod+k", action: { _, _ in })]),
            item("Run Script", id: "run", menu: "Tools"),
            item("New", id: "new", menu: "File"),
            item("Copy", id: "copy", menu: "Edit"),
            item("Minimize", id: "min", menu: "Window"),
        ]
        let plan = Win32MenuBar.plan(items) { $0 == "View" ? "Ansicht & Layout" : $0 }
        #expect(plan.tops.map(\.name) == ["File", "Edit", "View", "Tools", "Window", "Help"])
        let view = plan.tops[2]
        #expect(view.title == "Ansicht && Layout")
        #expect(view.entries.count == 6)

        guard case .action(let sidebar, let label, let sidebarFlags) = view.entries[0] else {
            Issue.record("expected Sidebar action"); return
        }
        #expect(label == "Sidebar\tCtrl+B")
        #expect(sidebarFlags == Win32MenuBar.actionFlags(enabled: true, checked: true))
        #expect(plan.commands.lookup(sidebar) == "sidebar")
        guard case .action(let after1, _, _) = view.entries[1], case .action(let after2, _, _) = view.entries[2] else {
            Issue.record("expected chained after(sidebar) items"); return
        }
        #expect(plan.commands.lookup(after1) == "after-1")
        #expect(plan.commands.lookup(after2) == "after-2")
        #expect(view.entries[3] == .separator)
        guard case .action(let unknown, _, _) = view.entries[4] else { Issue.record("expected unknown anchor"); return }
        #expect(plan.commands.lookup(unknown) == "unknown-anchor")

        // A disabled submenu grays itself and its child, suppressing lookup and accelerator.
        guard case .submenu(_, let subFlags, let children) = view.entries[5],
              case .action(let blocked, _, let blockedFlags) = children[0] else {
            Issue.record("expected disabled submenu"); return
        }
        #expect(subFlags == Win32MenuBar.submenuFlags(enabled: false, checked: false))
        #expect(blockedFlags == Win32MenuBar.actionFlags(enabled: false, checked: false))
        #expect(plan.commands.lookup(blocked) == nil)
        #expect(plan.accelerators.map(\.id) == ["sidebar"])

        // A snapshot with only app/dock items produces an empty plan, so no bar attaches.
        let macOnly: [Item] = [
            .about(title: "About") { _, _ in },
            Item(title: "Dock", location: .dock, action: { _, _ in }),
        ]
        let empty = Win32MenuBar.plan(macOnly) { $0 }
        #expect(empty.tops.isEmpty)
        #expect(empty.commands.count == 0)
    }

    @Test("accelerator matching respects keysFirst, enabled state and layouts")
    func accelerators() {
        let items: [Item] = [
            item("Sidebar", id: "sidebar", menu: "View", key: "ctrl+b"),
            item("Inspector", id: "inspector", menu: "View", key: "ctrl+shift+i", keysFirst: true),
            item("Reload", id: "reload", menu: "View", key: "f5"),
            item("Zoom In", id: "zoom-in", menu: "View", key: "ctrl+="),
            item("Disabled", id: "disabled", menu: "View", key: "ctrl+d", enabled: false),
        ]
        let plan = Win32MenuBar.plan(items) { $0 }
        let ctrl = Mods(ctrl: true)
        let ctrlShift = Mods(shift: true, ctrl: true)

        // Logical letter match works even when the physical key differs (Dvorak Ctrl+B).
        let hit = plan.findAccelerator(physical: .keyN, logical: KeyEvent(key: .command("b"), mods: ctrl), mods: ctrl)
        #expect(hit?.id == "sidebar" && hit?.keysFirst == false)
        // Physical KeyB typing 'x' on Dvorak must not falsely fire Ctrl+B.
        #expect(plan.findAccelerator(physical: .keyB, logical: KeyEvent(key: .command("x"), mods: ctrl), mods: ctrl) == nil)
        // keysFirst propagates.
        let inspector = plan.findAccelerator(physical: .keyI, logical: KeyEvent(key: .command("i"), mods: ctrlShift), mods: ctrlShift)
        #expect(inspector?.id == "inspector" && inspector?.keysFirst == true)
        // Non-letter keys match by physical key + modifiers.
        #expect(plan.findAccelerator(physical: .f5, logical: nil, mods: .none)?.id == "reload")
        #expect(plan.findAccelerator(physical: .equal, logical: nil, mods: ctrl)?.id == "zoom-in")
        // A disabled item never matches.
        #expect(plan.findAccelerator(physical: .keyD, logical: KeyEvent(key: .command("d"), mods: ctrl), mods: ctrl) == nil)
        #expect(plan.accelerators.count == 4)
    }

    @Test("only standard OS-decorated windows attach a menu bar")
    func attach() {
        #expect(Win32MenuBar.shouldAttach(customTitlebar: false, borderless: false))
        #expect(!Win32MenuBar.shouldAttach(customTitlebar: true, borderless: false))
        #expect(!Win32MenuBar.shouldAttach(customTitlebar: false, borderless: true))
        #expect(!Win32MenuBar.shouldAttach(customTitlebar: true, borderless: true))
    }

    // MARK: - File dialog add_to_recent (`file_dialog/tests.rs`, bf6dd2573)

    @Test("options default to addToRecent true and the builder toggles it")
    func addToRecentDefaults() {
        #expect(FileDialogOptions().addToRecent)
        let spread = FileDialogOptions(title: "Subtitles")
        #expect(spread.addToRecent)
        let privateOptions = spread.addToRecent(false)
        #expect(!privateOptions.addToRecent)
        #expect(privateOptions.title == "Subtitles")
        #expect(privateOptions.addToRecent(true).addToRecent)
    }

    @Test("headless tree JSON records addToRecent only when opted out")
    @MainActor
    func addToRecentJSON() throws {
        struct S { var answers = 0 }
        let rt = Runtime(state: S(), viewport: Vec2(200, 100), pixelScale: 1.0, view: { _, _ in
            el().key("private").w(80).h(20)
        })
        _ = rt.frame(at: 0)
        rt.update(at: 0.01) { _, tx in
            tx.openFile(FileDialogOptions(title: "Pick Subtitle").addToRecent(false)) { (st: inout S, _: FileDialogResult, _) in
                st.answers += 1
            }
        }
        _ = rt.frame(at: 0.02)
        let json = try #require(rt.fileDialogJSON())
        #expect(json["kind"] as? String == "open")
        #expect(json["title"] as? String == "Pick Subtitle")
        #expect((json["filters"] as? [Any])?.isEmpty == true)
        #expect(json["addToRecent"] as? Bool == false)
        #expect(json.count == 4)

        let opted = FileDialogPending(id: 1, kind: .save, options: FileDialogOptions(title: "Save"))
        #expect(opted.toJSONObject()["addToRecent"] == nil)
    }

    // MARK: - Win32 IFileDialog configuration (`file_dialog/windows_tests.rs`, bf6dd2573)

    private static let fosPathMustExist: UInt32 = 0x0000_0800
    private static let fosFileMustExist: UInt32 = 0x0000_1000
    private static let fosOverwritePrompt: UInt32 = 0x0000_0002

    @Test("dialog options default omits FOS_DONTADDTORECENT and preserves base flags")
    func dialogOptionsDefault() {
        let base = Self.fosPathMustExist | Self.fosFileMustExist | Win32FileDialog.fosNoChangeDir
        let flags = Win32FileDialog.dialogOptions(base: base, kind: .open, multiple: false, options: FileDialogOptions())
        #expect(flags & Win32FileDialog.fosForceFileSystem != 0)
        #expect(flags & base == base)
        #expect(flags & Win32FileDialog.fosDontAddToRecent == 0)
        #expect(flags & Win32FileDialog.fosAllowMultiSelect == 0)
        #expect(flags & Win32FileDialog.fosPickFolders == 0)
    }

    @Test("opting out sets FOS_DONTADDTORECENT for every kind; opting in clears it")
    func dialogOptionsOptOut() {
        let options = FileDialogOptions().addToRecent(false)
        for (kind, multiple) in [(FileDialogKind.open, false), (.open, true), (.save, false), (.folder, false)] {
            let flags = Win32FileDialog.dialogOptions(base: Self.fosOverwritePrompt, kind: kind, multiple: multiple, options: options)
            #expect(flags & Win32FileDialog.fosDontAddToRecent != 0, "\(kind) multiple=\(multiple)")
        }
        let cleared = Win32FileDialog.dialogOptions(base: Win32FileDialog.fosDontAddToRecent | Self.fosPathMustExist,
                                                    kind: .open, multiple: false, options: FileDialogOptions().addToRecent(true))
        #expect(cleared & Win32FileDialog.fosDontAddToRecent == 0)
        #expect(cleared & Self.fosPathMustExist != 0)
    }

    @Test("multiselect and pick-folders only when applicable")
    func dialogOptionsKinds() {
        let options = FileDialogOptions()
        let openMany = Win32FileDialog.dialogOptions(base: 0, kind: .open, multiple: true, options: options)
        #expect(openMany & Win32FileDialog.fosAllowMultiSelect != 0)
        #expect(openMany & Win32FileDialog.fosPickFolders == 0)
        let folder = Win32FileDialog.dialogOptions(base: 0, kind: .folder, multiple: true, options: options)
        #expect(folder & Win32FileDialog.fosPickFolders != 0)
        #expect(folder & Win32FileDialog.fosAllowMultiSelect == 0)
        let save = Win32FileDialog.dialogOptions(base: Self.fosOverwritePrompt, kind: .save, multiple: true, options: options)
        #expect(save & Self.fosOverwritePrompt != 0)
        #expect(save & (Win32FileDialog.fosAllowMultiSelect | Win32FileDialog.fosPickFolders) == 0)
    }

    @Test("filters and default save extension normalize patterns")
    func filters() {
        let options = FileDialogOptions()
            .filter("Subtitles", extensions: ["srt", ".vtt", "*.ass"])
            .filter("Empty", extensions: [])
            .filter("", extensions: ["wav", "flac"])
            .filter("All files", extensions: ["*"])
        let formatted = Win32FileDialog.formatFilters(options)
        #expect(formatted.map(\.label) == ["Subtitles", "*.wav;*.flac", "All files"])
        #expect(formatted.map(\.spec) == ["*.srt;*.vtt;*.ass", "*.wav;*.flac", "*.*"])
        #expect(Win32FileDialog.defaultSaveExtension(options) == "srt")
        #expect(Win32FileDialog.defaultSaveExtension(FileDialogOptions().filter("All", extensions: ["*", ""])) == nil)
    }

    @Test("format directory normalizes slashes and rejects empty or NUL")
    func formatDirectory() {
        #expect(Win32FileDialog.formatDirectory("Z:/work/project") == "Z:\\work\\project")
        #expect(Win32FileDialog.formatDirectory("") == nil)
        #expect(Win32FileDialog.formatDirectory("Z:/bad\0dir") == nil)
    }
}
