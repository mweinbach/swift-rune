import Foundation

/// Pure Win32 `IFileDialog` configuration (`file_dialog/windows.rs`, upstream bf6dd2573).
///
/// The native dialog runs in `CRuneDesktopServices/windows.c` (`rune_picker_show`); these helpers
/// compute its option mask, filter specs, default save extension and starting folder so they
/// compile and test on every platform.
public enum Win32FileDialog {
    /// `FILEOPENDIALOGOPTIONS` bits (`shobjidl_core.h`).
    public static let fosNoChangeDir: UInt32 = 0x0000_0008
    public static let fosPickFolders: UInt32 = 0x0000_0020
    public static let fosForceFileSystem: UInt32 = 0x0000_0040
    public static let fosAllowMultiSelect: UInt32 = 0x0000_0200
    public static let fosDontAddToRecent: UInt32 = 0x0200_0000

    /// The option mask for `kind`, `multiple` and `options` on top of the dialog's default `base`
    /// flags from `IFileDialog::GetOptions` (`windows::dialog_options`). `addToRecent == false`
    /// sets `FOS_DONTADDTORECENT`; `true` clears it.
    public static func dialogOptions(base: UInt32, kind: FileDialogKind, multiple: Bool,
                                     options: FileDialogOptions) -> UInt32 {
        var flags = base | fosForceFileSystem
        if kind == .folder { flags |= fosPickFolders }
        if kind == .open && multiple { flags |= fosAllowMultiSelect }
        if options.addToRecent {
            flags &= ~fosDontAddToRecent
        } else {
            flags |= fosDontAddToRecent
        }
        return flags
    }

    /// `options.filters` as `(label, spec)` pairs for `COMDLG_FILTERSPEC` (`windows::format_filters`):
    /// empty extension lists are skipped, bare extensions become `*.ext`, wildcards become `*.*`,
    /// and an empty label falls back to the spec.
    public static func formatFilters(_ options: FileDialogOptions) -> [(label: String, spec: String)] {
        options.filters.compactMap { filter in
            let patterns = filter.extensions.filter { !$0.contains("\0") }.map(formatExtensionPattern)
            guard !patterns.isEmpty else { return nil }
            let spec = patterns.joined(separator: ";")
            let label = filter.name.isEmpty || filter.name.contains("\0") ? spec : filter.name
            return (label, spec)
        }
    }

    /// `ext`, `.ext` or `*.ext` → `*.ext`; empty or `*` → `*.*` (`windows::format_extension_pattern`).
    public static func formatExtensionPattern(_ pattern: String) -> String {
        let ext = trimmed(pattern)
        return ext.isEmpty || ext == "*" ? "*.*" : "*.\(ext)"
    }

    /// The first concrete (non-wildcard) extension for `IFileDialog::SetDefaultExtension` on Save
    /// dialogs (`windows::default_save_extension`).
    public static func defaultSaveExtension(_ options: FileDialogOptions) -> String? {
        for ext in options.filters.flatMap(\.extensions) where !ext.contains("\0") {
            let candidate = trimmed(ext)
            if !candidate.isEmpty, candidate != "*", !candidate.contains("*"), !candidate.contains("?") {
                return candidate
            }
        }
        return nil
    }

    /// A starting directory for `SHCreateItemFromParsingName`, which needs backslashes
    /// (`windows::format_directory`).
    public static func formatDirectory(_ path: String) -> String? {
        guard !path.isEmpty, !path.contains("\0") else { return nil }
        return path.replacingOccurrences(of: "/", with: "\\")
    }

    /// Strips leading `*` then leading `.` characters (Rust `trim_start_matches('*').trim_start_matches('.')`).
    private static func trimmed(_ pattern: String) -> String {
        String(pattern.drop { $0 == "*" }.drop { $0 == "." })
    }
}
