import Testing
@testable import Rune

@Suite("Windows task dialog presentation")
struct MessageDialogTaskTests {
    @Test func customChoicesRemainOrderedAndDefaulted() {
        let dialog = MessageDialog.warning("Overwrite ✨?").title("Title\0!").detail("Details")
            .buttons([.cancel("Keep"), "Open", .destructive("Delete"), .defaultAction("Replace 🦊")])
        let prepared = MessageDialogWindows.PreparedTaskDialog(dialog)
        var calls = 0
        let result = prepared.present { text, length, fields, ids, count, selected, icon, cancel, pressed in
            calls += 1
            #expect(fields == 7)
            #expect(icon == 1)
            #expect(cancel == 1)
            #expect(selected == 1003)
            let labels = ["Title!", "Overwrite ✨?", "Details", "Keep", "Open", "Delete", "Replace 🦊"]
            let encoded: [UInt16] = labels.flatMap { Array($0.utf16) + [UInt16(0)] }
            #expect(Array(UnsafeBufferPointer(start: text, count: Int(length))) == encoded)
            #expect(Array(UnsafeBufferPointer(start: ids, count: Int(count))) == [1000, 1001, 1002, 1003])
            pressed.pointee = 1002
            return 1
        }
        #expect(calls == 1)
        #expect(result == .clicked(2))
    }

    @Test func failedCallsAreDistinctFromDismissal() {
        let prepared = MessageDialogWindows.PreparedTaskDialog(.error("").detail("Details"))
        let failure = prepared.present { _, _, fields, _, count, _, icon, cancel, pressed in
            #expect(fields == 4)
            #expect(icon == 2)
            #expect(count == 1)
            #expect(cancel == 1)
            pressed.pointee = 1000
            return 0
        }
        #expect(failure == nil)
        let dismissed = prepared.present { _, _, _, _, _, _, _, _, pressed in
            pressed.pointee = MessageDialogWindows.win32IDCANCEL
            return 1
        }
        #expect(dismissed == .dismissed)
    }

    @Test func onlySingleOrCancellablePromptsEnableEscape() {
        let paired = MessageDialogWindows.PreparedTaskDialog(.info("?").buttons(["Red", "Blue"]))
        let result = paired.present { _, _, fields, _, _, _, icon, cancel, pressed in
            #expect(fields == 2)
            #expect(icon == 0)
            #expect(cancel == 0)
            pressed.pointee = 1001
            return 1
        }
        #expect(result == .clicked(1))
        let explicit = MessageDialogWindows.PreparedTaskDialog(.info("?").okCancel("Yes", "No"))
        let escape = explicit.present { _, _, _, _, _, _, _, cancel, pressed in
            #expect(cancel == 1)
            pressed.pointee = MessageDialogWindows.win32IDCANCEL
            return 1
        }
        #expect(escape == .clicked(1))
    }
}

@Suite("Message dialog button storage")
struct MessageDialogButtonStorageTests {
    @Test func buttonSlotsRemainCompact() {
        #expect(MemoryLayout<DialogButtonIndex>.size == 4)
        #expect(MemoryLayout<MessageDialogLinux.ZenityPlan>.size <= 56)
        #expect(MemoryLayout<MessageDialogLinux.KdialogPlan>.size <= 40)
        #expect(MemoryLayout<MessageDialogWindows.MessageBoxPlan>.size <= 72)
        var index = DialogButtonIndex(wrappedValue: nil)
        #expect(index.wrappedValue == nil)
        index.wrappedValue = 0
        #expect(index.wrappedValue == 0)
        index.wrappedValue = -1
        #expect(index.wrappedValue == nil)
        #if arch(x86_64) || arch(arm64)
        index.wrappedValue = Int(UInt32.max) - 1
        #expect(index.wrappedValue == Int(UInt32.max) - 1)
        index.wrappedValue = Int(UInt32.max)
        #expect(index.wrappedValue == nil)
        #endif
    }
}

#if os(Linux)
import Foundation

@Suite("Linux message dialog helpers")
struct MessageDialogHelperTests {
    @Test func onlyMissingZenityAllowsFallback() {
        let dialog = MessageDialog("Question").okCancel("Yes", "No")
        var calls: [String] = []
        let unavailable = MessageDialogLinux.Live.show(dialog) { name, _ in
            calls.append(name)
            return .failed
        }
        #expect(unavailable == .unsupported)
        #expect(calls == ["zenity"])
        calls.removeAll()
        let fallback = MessageDialogLinux.Live.show(dialog) { name, _ in
            calls.append(name)
            return name == "zenity" ? .missing : .exited(1, "")
        }
        #expect(fallback == .clicked(1))
        #expect(calls == ["zenity", "kdialog"])
        calls.removeAll()
        let cancelled = MessageDialogLinux.Live.show(dialog) { name, _ in
            calls.append(name)
            return .exited(1, "")
        }
        #expect(cancelled == .clicked(1))
        #expect(calls == ["zenity"])
    }

    @Test func directoriesAreStableAndExecutablesRechecked() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent("zenity")
        let dirs = [root]
        #expect(MessageDialogLinux.Live.programPath("zenity", in: dirs) == nil)
        try fm.createDirectory(at: file, withIntermediateDirectories: false)
        #expect(MessageDialogLinux.Live.programPath("zenity", in: dirs) == nil)
        try fm.removeItem(at: file)
        try Data().write(to: file)
        #expect(MessageDialogLinux.Live.programPath("zenity", in: dirs) == nil)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        #expect(MessageDialogLinux.Live.programPath("zenity", in: dirs) == file.path)
        try fm.removeItem(at: file)
        #expect(MessageDialogLinux.Live.programPath("zenity", in: dirs) == nil)
    }
}
#endif
