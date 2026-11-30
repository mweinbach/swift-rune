import Foundation
import Rune
import RuneKit

/// Read-only document and source code preview demonstrating opt-in `El.caretBrowsing(true)`
/// on both mounted `El.selectionGroup(true)` blocks and multi-thousand-row `El.virtualRows`
/// (`examples/kit-gallery/src/stories/caret_browsing.rs`).
private let caretBrowsingSampleCode: [String] = [
    "pub fn render_document(lines: &[&str]) -> El {",
    "    let mut group = col()",
    "        .selection_group(true)",
    "        .caret_browsing(true);",
    "    for (idx, line) in lines.iter().enumerate() {",
    "        group = group.child(",
    "            row()",
    "                .gap(12.0)",
    "                .child(text(format!(\"{idx:>2}\")).color(gutter))",
    "                .child(text(*line).selectable(true)),",
    "        );",
    "    }",
    "    group",
    "}",
]

private let caretBrowsingVirtualLineCount = 2_000

public func textCaretBrowsing(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let status = s.pick["cb-status"]
        ?? "Click or Tab into either preview. Arrows, Ctrl/Option+arrows, Home/End, Ctrl/Cmd+Home/End, PageUp/PageDown, Shift+selection, and Cmd/Ctrl+C work across mounted and unmounted virtual_rows."

    var code: El<GalleryState> = col()
        .key("cb-code")
        .label("Mounted source preview")
        .wFull()
        .gap(2.0)
        .selectionGroup(true)
        .caretBrowsing(true)
        .onSelectionChange { state, change, tx in
            let msg: String
            if let sel = change.selection {
                let lineCount = sel.text.split(separator: "\n", omittingEmptySubsequences: false).count
                msg = "Mounted: selected \(sel.text.utf8.count) bytes (\(lineCount) lines)"
            } else {
                msg = "Mounted: caret browsing active (selection collapsed or cleared)"
            }
            state.pick["cb-status"] = msg
            tx.instant()
        }

    for (idx, line) in caretBrowsingSampleCode.enumerated() {
        code = code.child(
            row()
                .wFull()
                .gap(12.0)
                .child(
                    text(String(format: "%2d", idx + 1))
                        .w(20.0)
                        .font(k.ty.mono)
                        .color(k.c.textMuted)
                )
                .child(
                    text(line)
                        .key("cb-line-\(idx)")
                        .font(k.ty.mono)
                        .color(k.c.stdText)
                        .caret(k.c.textStrong, selection: k.selection())
                        .selectable(true)
                )
        )
    }

    let mono = k.ty.mono
    let gutterColor = k.c.textMuted
    let textColor = k.c.stdText
    let caretColor = k.c.textStrong
    let selColor = k.selection()

    let virtualCode: El<GalleryState> = col()
        .key("cb-virtual")
        .label("2,000-line virtual_rows source preview")
        .wFull()
        .growth(GrowthSpec())
        .selectionGroup(true)
        .caretBrowsing(true)
        .onSelectionChange { state, change, tx in
            let msg: String
            if let sel = change.selection {
                let lineCount = sel.text.split(separator: "\n", omittingEmptySubsequences: false).count
                let trunc = sel.truncated() ? " [truncated]" : ""
                msg = "Virtual (2,000 rows): selected \(sel.text.utf8.count) bytes across \(lineCount) lines\(trunc)"
            } else {
                msg = "Virtual (2,000 rows): caret browsing active (selection collapsed or cleared)"
            }
            state.pick["cb-status"] = msg
            tx.instant()
        }
        .virtualRows(
            caretBrowsingVirtualLineCount,
            20.0,
            key: { _, i in "vr-\(i)" },
            build: { _, i in
                let sample = caretBrowsingSampleCode[i % caretBrowsingSampleCode.count]
                return row()
                    .wFull()
                    .h(20.0)
                    .gap(12.0)
                    .child(text(String(format: "%4d", i + 1)).w(36.0).font(mono).color(gutterColor))
                    .child(
                        text(String(format: "// line %04d  %@", i + 1, sample))
                            .key("cb-vline-\(i)")
                            .font(mono)
                            .color(textColor)
                            .caret(caretColor, selection: selColor)
                            .selectable(true)
                    )
            }
        )

    return col()
        .w(560.0)
        .gap(12.0)
        .child(text("Opt-in caret browsing (El::caret_browsing)").font(k.ty.uiMedium).color(k.c.textStrong))
        .child(
            col()
                .key("cb-scroll")
                .wFull()
                .h(140.0)
                .p(12.0)
                .bg(k.c.layer01)
                .border(1.0, k.c.borderWeak)
                .rounded(6.0)
                .scroll(stickBottom: false)
                .child(code)
        )
        .child(text("2,000-row virtual_rows preview (try Shift+PageDown, Shift+Ctrl/Cmd+End, Cmd/Ctrl+C)").font(k.ty.smallMedium).color(k.c.textStrong))
        .child(
            col()
                .key("cb-vscroll")
                .wFull()
                .h(160.0)
                .p(12.0)
                .bg(k.c.layer01)
                .border(1.0, k.c.borderWeak)
                .rounded(6.0)
                .scroll(stickBottom: false)
                .child(virtualCode)
        )
        .child(text(status).key("cb-status").font(k.ty.small).color(k.c.textMuted).wrapText())
}
