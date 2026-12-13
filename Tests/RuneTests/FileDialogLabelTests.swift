import Foundation
import Testing
@testable import Rune
#if os(macOS)
import AppKit
#endif

@Suite("File dialog prompts and instructions")
struct FileDialogLabelTests {
    @Test func pendingRequestsPreserveTheRequestedText() {
        let defaults = FileDialogOptions()
        let labels = defaults.confirmLabel(" Öffnen ✓ ").nameFieldLabel("Dateiname:").message("Ein Bild auswählen.")
        #expect(labels == FileDialogOptions(confirmLabel: " Öffnen ✓ ", nameFieldLabel: "Dateiname:",
                                            message: "Ein Bild auswählen."))
        for kind in [FileDialogKind.open, .folder, .save] {
            let plain = FileDialogPending(id: 1, kind: kind, options: defaults).toJSONObject()
            #expect(plain["confirmLabel"] == nil)
            #expect(plain["nameFieldLabel"] == nil)
            #expect(plain["message"] == nil)
            let pending = FileDialogPending(id: 2, kind: kind, options: labels).toJSONObject()
            #expect(pending["confirmLabel"] as? String == " Öffnen ✓ ")
            #expect(pending["nameFieldLabel"] as? String == "Dateiname:")
            #expect(pending["message"] as? String == "Ein Bild auswählen.")
        }
        #expect(labels.nativeConfirmLabel == labels.confirmLabel)
        #expect(labels.nativeNameFieldLabel == labels.nameFieldLabel)
        #expect(labels.nativeMessage == labels.message)
    }

    @Test func nativeLabelsRejectBlankOrTruncatedValuesWithoutChangingTheInspector() {
        for invalid in ["", " \t\n", "\u{85}\u{2003}", "export\0label"] {
            let options = FileDialogOptions(filterLabel: invalid, confirmLabel: invalid,
                                            nameFieldLabel: invalid, message: invalid)
            #expect(options.nativeConfirmLabel == nil)
            #expect(options.nativeNameFieldLabel == nil)
            #expect(options.nativeMessage == nil)
            #expect(options.macFilterLabel == "Format:")
            let pending = FileDialogPending(id: 3, kind: .save, options: options).toJSONObject()
            #expect(pending["confirmLabel"] as? String == invalid)
        }
    }

    #if os(macOS)
    @MainActor @Test func cancellationBeforeOpeningSkipsTheStandalonePanel() async throws {
        let task = Task { @MainActor in
            try await FileDialog.native().open(.init(confirmLabel: "Attach"))
        }
        task.cancel()
        let result = try await task.value
        #expect(result == nil)
    }

    @MainActor @Test func appKitConfiguresOpenFolderAndSaveWithoutPresenting() throws {
        _ = NSApplication.shared
        let options = FileDialogOptions(title: "Attach", fileName: "notes.md", allowsMultipleSelection: true,
                                        allowDirectories: true, confirmLabel: "Select",
                                        nameFieldLabel: "Export as:", message: "Choose files or folders.")
        let open = try #require(MacOSFileDialogPanel(kind: .open, options: options).panel as? NSOpenPanel)
        #expect(open.canChooseFiles && open.canChooseDirectories && open.allowsMultipleSelection)
        #expect(open.prompt == "Select")
        #expect(open.nameFieldStringValue == "notes.md")
        #expect(open.message == "Choose files or folders.")
        let folder = try #require(MacOSFileDialogPanel(kind: .folder, options: options).panel as? NSOpenPanel)
        #expect(folder.canChooseDirectories && !folder.canChooseFiles && !folder.allowsMultipleSelection)
        #expect(folder.prompt == "Select")
        #expect(folder.message == "Choose files or folders.")
        let save = MacOSFileDialogPanel(kind: .save, options: options).panel
        #expect(save.prompt == "Select")
        #expect(save.nameFieldLabel == "Export as:")
        #expect(save.nameFieldStringValue == "notes.md")
        #expect(save.message == "Choose files or folders.")
        let legacy = MacOSFileDialogPanel(kind: .save, options: .init(title: "Export")).panel
        #expect(legacy.title == "Export" && legacy.message == "Export")
    }
    #endif
}
