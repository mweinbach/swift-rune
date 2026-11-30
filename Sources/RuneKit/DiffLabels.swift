import Foundation

// MARK: - Localisable Diff Labels (`rune_kit::diff::view::labels`)

/// Closure that localises or renames strings emitted by `DiffView`.
/// Returning `nil` or a blank/whitespace-only string keeps the default English text.
public typealias DiffLabelsFn = @Sendable (DiffLabel) -> String?

/// Something `DiffView` names on screen or for assistive technology (`crate::diff::DiffLabel`).
///
/// Pass a closure to `DiffView.labels(_:)` to translate or rename any case. Returning `nil`
/// (or an empty or whitespace-only string) keeps the default English text so controls never
/// lose their accessible names.
public enum DiffLabel: Sendable, Equatable, Hashable {
    /// Accessible name of the diff's outer list (English: `"Diff"`).
    case list
    /// Accessible name of a diff line row (English: `"added line 12: ..."`,
    /// `"removed line 12: ..."`, `"unchanged line 12: ..."`).
    case line(kind: DiffLineKind, number: UInt32, text: String)
    /// Accessible name of the hover `+` button that triggers `DiffView.onComment`
    /// (English: `"Comment on this line"`).
    case commentLine
    /// Visible marker beneath a line that has no trailing line break
    /// (English: `"No newline at end of file"`).
    case noNewlineAtEndOfFile
    /// Visible count (and trailing-gap accessible name) for a `DiffFoldRow.summary` fold row
    /// (English: `"1 unchanged line"` / `"N unchanged lines"`).
    case unchangedLines(UInt32)
    /// Visible count and accessible name for a `DiffFoldRow.lineInfo` fold row
    /// (English: `"1 unmodified line"` / `"N unmodified lines"`).
    case unmodifiedLines(UInt32)
    /// Accessible name of a `DiffFoldRow.summary` fold row followed by a hunk header
    /// (English: `"N unchanged lines, then @@ ..."`).
    case unchangedLinesBefore(count: UInt32, header: String)
    /// Accessible name of the expand-all button on a short fold row
    /// (English: `"Show N hidden lines"`).
    case showHiddenLines(UInt32)
    /// Accessible name of the button that reveals lines above a hunk
    /// (English: `"Show N more lines above"`).
    case showMoreLinesAbove(UInt32)
    /// Accessible name of the button that reveals lines below a hunk
    /// (English: `"Show N more lines below"`).
    case showMoreLinesBelow(UInt32)
    /// Accessible name of the count button that expands all lines of a long `DiffFoldRow.summary`
    /// fold row (English: `"Show all N lines"`).
    case showAllLines(UInt32)
    /// Accessible name of the file header toggle button when the file is collapsed
    /// (English: `"Expand file"`).
    case expandFile
    /// Accessible name of the file header toggle button when the file is expanded
    /// (English: `"Collapse file"`).
    case collapseFile
    /// Visible file status badge in a file header (English: `"Added"`, `"Deleted"`,
    /// `"Renamed"`, `"Copied"`, `"Modified"`). Not shown for `FileStatus.modified`.
    case fileStatus(FileStatus)
    /// Accessible name of a file header (English: `"path, 3 added, 1 removed"` or
    /// `"path, renamed from old, 3 added, 1 removed"`).
    case fileSummary(path: String, renamedFrom: String?, additions: Int, deletions: Int)
    /// Visible text and accessible name of the note row for a binary file
    /// (English: `"Binary file not shown"`).
    case binaryFile
    /// Visible text and accessible name of the note row for a file moved or copied without edits
    /// (English: `"File moved without changes"`).
    case movedWithoutChanges
    /// Visible text and accessible name of the note row for a mode-only change
    /// (English: `"File mode changed"`).
    case modeChanged
    /// Visible text and accessible name of the note row for an added or deleted empty file
    /// (English: `"Empty file"`).
    case emptyFile
    /// Visible text and accessible name of the note row for a file with no hunks
    /// (English: `"No changes"`).
    case noChanges

    /// The built-in English string for this label (`labels::english`).
    public var englishDefault: String {
        DiffLabels.english(self)
    }
}

/// Resolution and deterministic memo fingerprinting for `DiffLabel` (`crate::diff::view::labels`).
internal enum DiffLabels: Sendable {
    /// Resolves `label` through `namer`, falling back to English when `namer` is absent or
    /// returns `nil` or a blank/whitespace-only string.
    static func resolve(_ namer: DiffLabelsFn?, _ label: DiffLabel) -> String {
        if let raw = namer?(label), !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return raw
        }
        return english(label)
    }

    /// Deterministic fingerprint of `namer`'s outputs for memoised diff rows (notes, gaps, and lines).
    /// Returns `0` when no custom namer is installed so default views pay zero per-commit work;
    /// when installed, hashes representative samples across every variant that can appear in a
    /// memoised row so locale or label changes invalidate cached rows while steady frames hit the
    /// memo cache.
    static func fingerprint(_ namer: DiffLabelsFn?) -> UInt64 {
        guard let namer else { return 0 }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        let prime: UInt64 = 0x0000_0100_0000_01b3

        @inline(__always)
        func mix(_ byte: UInt8) {
            hash ^= UInt64(byte)
            hash &*= prime
        }

        mix(1)
        let samples: [DiffLabel] = [
            .line(kind: .addition, number: 1, text: ""),
            .line(kind: .deletion, number: 1, text: ""),
            .line(kind: .context, number: 1, text: ""),
            .commentLine,
            .noNewlineAtEndOfFile,
            .unchangedLines(1),
            .unchangedLines(2),
            .unchangedLines(5),
            .unmodifiedLines(1),
            .unmodifiedLines(2),
            .unmodifiedLines(5),
            .unchangedLinesBefore(count: 2, header: ""),
            .showHiddenLines(2),
            .showMoreLinesAbove(2),
            .showMoreLinesBelow(2),
            .showAllLines(2),
            .binaryFile,
            .movedWithoutChanges,
            .modeChanged,
            .emptyFile,
            .noChanges,
        ]
        for sample in samples {
            let value = resolve(namer, sample)
            for b in value.utf8 {
                mix(b)
            }
            mix(0xff)
        }
        return hash == 0 ? 1 : hash
    }

    static func english(_ label: DiffLabel) -> String {
        switch label {
        case .list:
            return "Diff"
        case let .line(kind, number, text):
            let kindWord: String = switch kind {
            case .addition: "added"
            case .deletion: "removed"
            case .context: "unchanged"
            }
            return "\(kindWord) line \(number): \(text)"
        case .commentLine:
            return "Comment on this line"
        case .noNewlineAtEndOfFile:
            return "No newline at end of file"
        case .unchangedLines(1):
            return "1 unchanged line"
        case .unchangedLines(let n):
            return "\(n) unchanged lines"
        case .unmodifiedLines(1):
            return "1 unmodified line"
        case .unmodifiedLines(let n):
            return "\(n) unmodified lines"
        case let .unchangedLinesBefore(count, header):
            return "\(count) unchanged lines, then \(header)"
        case .showHiddenLines(let n):
            return "Show \(n) hidden lines"
        case .showMoreLinesAbove(let n):
            return "Show \(n) more lines above"
        case .showMoreLinesBelow(let n):
            return "Show \(n) more lines below"
        case .showAllLines(let n):
            return "Show all \(n) lines"
        case .expandFile:
            return "Expand file"
        case .collapseFile:
            return "Collapse file"
        case .fileStatus(let status):
            return status.label
        case let .fileSummary(path, renamedFrom, additions, deletions):
            if let old = renamedFrom {
                return "\(path), renamed from \(old), \(additions) added, \(deletions) removed"
            }
            return "\(path), \(additions) added, \(deletions) removed"
        case .binaryFile:
            return "Binary file not shown"
        case .movedWithoutChanges:
            return "File moved without changes"
        case .modeChanged:
            return "File mode changed"
        case .emptyFile:
            return "Empty file"
        case .noChanges:
            return "No changes"
        }
    }
}
