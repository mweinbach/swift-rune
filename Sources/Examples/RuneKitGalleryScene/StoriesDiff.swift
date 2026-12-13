import Foundation
import Rune
import RuneKit

/// Rune's own `DiffView` scenes (`examples/kit-gallery/src/stories/diff.rs`):
/// - `rune-diff--localized`
/// - `rune-diff--custom`
/// - `rune-diff--scroll-bars`
private let diffRenamePatch = """
diff --git a/src/legacy.rs b/src/backoff.rs
similarity index 100%
rename from src/legacy.rs
rename to src/backoff.rs

"""

public func gallerySampleDiff() -> DiffState {
    let middle = (4...36).map { "    let step_\($0) = delay(\($0));\n" }.joined()
    let old = "pub fn retry(tries: u32) -> u32 {\n    let base = 100;\n    let cap = 1000;\n\(middle)    base.min(cap)\n}\n"
    let new = "pub fn retry(tries: u32) -> u32 {\n    let base = 150;\n    let cap = 2000;\n\(middle)    base.saturating_mul(tries).min(cap)\n}\n"
    var files = [FileDiff.fromTexts(path: "src/retry.rs", old: old, new: new)]
    files.append(contentsOf: FileDiff.parse(diffRenamePatch))
    return DiffState(files: files)
}

private func frenchDiffLabel(_ label: DiffLabel) -> String? {
    switch label {
    case .list: return "Différences"
    case .line(let kind, let number, let text):
        let word: String
        switch kind {
        case .added: word = "ligne ajoutée"
        case .removed: word = "ligne supprimée"
        case .context: word = "ligne inchangée"
        default: word = "ligne inchangée"
        }
        return "\(word) \(number) : \(text)"
    case .commentLine: return "Commenter cette ligne"
    case .noNewlineAtEndOfFile: return "Pas de saut de ligne en fin de fichier"
    case .unchangedLines(1): return "1 ligne inchangée"
    case .unchangedLines(let n): return "\(n) lignes inchangées"
    case .unmodifiedLines(1): return "1 ligne non modifiée"
    case .unmodifiedLines(let n): return "\(n) lignes non modifiées"
    case .unchangedLinesBefore(1, let header): return "1 ligne inchangée, puis \(header)"
    case .unchangedLinesBefore(let count, let header): return "\(count) lignes inchangées, puis \(header)"
    case .showHiddenLines(1): return "Afficher 1 ligne masquée"
    case .showHiddenLines(let n): return "Afficher \(n) lignes masquées"
    case .showMoreLinesAbove(let n): return "Afficher \(n) lignes au-dessus"
    case .showMoreLinesBelow(let n): return "Afficher \(n) lignes en dessous"
    case .showAllLines(let n): return "Afficher les \(n) lignes"
    case .expandFile: return "Déplier le fichier"
    case .collapseFile: return "Replier le fichier"
    case .fileStatus(.added): return "Ajouté"
    case .fileStatus(.deleted): return "Supprimé"
    case .fileStatus(.renamed): return "Renommé"
    case .fileStatus(.copied): return "Copié"
    case .fileStatus(.modified): return "Modifié"
    case .fileSummary(let path, let renamedFrom, let additions, let deletions):
        if let old = renamedFrom {
            return "\(path), renommé depuis \(old), \(additions) ajouts, \(deletions) suppressions"
        }
        return "\(path), \(additions) ajouts, \(deletions) suppressions"
    case .binaryFile: return "Fichier binaire non affiché"
    case .movedWithoutChanges: return "Fichier déplacé sans modification"
    case .modeChanged: return "Permissions du fichier modifiées"
    case .emptyFile: return "Fichier vide"
    case .noChanges: return "Aucune modification"
    }
}

public func diffLocalized(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let c = k.c
    let fr = !s.is("diff-english")
    let newOnly = !s.is("diff-both-sides")
    let lineInfo = s.is("diff-line-info")
    let split = s.diff.mode == .split

    var view = DiffView<GalleryState>(key: "diff-localized", kit: k, state: \.diff)
        .foldRow(lineInfo ? .lineInfo : .summary)
        .onComment { state, lines, _ in
            state.diffComment = lines
        }
    if fr {
        view = view.labels(frenchDiffLabel)
    }
    if newOnly {
        view = view.commentFilter { _, at in at.side == .new }
    }

    let note: String
    if let r = s.diffComment {
        note = "Commented: file \(r.file) \(r.start.side) \(r.start.line)...\(r.end.line)"
    } else if newOnly {
        note = "Hover an added or unchanged line for + (removed lines filtered out)"
    } else {
        note = "Hover any line for + (both sides enabled)"
    }

    let controls: El<GalleryState> = row()
        .gap(16.0)
        .itemsCenter()
        .flexWrap(true)
        .child(
            Switch<GalleryState>(checked: fr)
                .label("Localized (fr)")
                .onToggle { $0.flip("diff-english") }
                .build(k)
                .key("toggle-locale")
        )
        .child(
            Switch<GalleryState>(checked: newOnly)
                .label("New side only")
                .onToggle { $0.flip("diff-both-sides") }
                .build(k)
                .key("toggle-filter")
        )
        .child(
            Switch<GalleryState>(checked: split)
                .label("Split")
                .onToggle { state in
                    state.diff.setMode(state.diff.mode == .split ? .unified : .split)
                }
                .build(k)
                .key("toggle-split")
        )
        .child(
            Switch<GalleryState>(checked: lineInfo)
                .label("LineInfo fold")
                .onToggle { $0.flip("diff-line-info") }
                .build(k)
                .key("toggle-fold")
        )

    return col()
        .key("diff-story")
        .w(672.0)
        .h(420.0)
        .gap(10.0)
        .child(controls)
        .child(text(note).font(k.ty.small).color(c.textMuted).key("diff-status"))
        .child(
            col()
                .wFull()
                .grow(1.0)
                .minH(0.0)
                .border(1.0, c.borderWeak)
                .clipSoft(0.0)
                .child(view.build(state: s, cx: Cx<GalleryState>(viewport: Vec2(672, 420), systemDark: k.dark)))
        )
}

private func customDiffFiles(ignoreEdgeWS: Bool) -> [FileDiff] {
    let opts = DiffOptions().ignoreEdgeWhitespace(ignoreEdgeWS)
    let oldRS = "pub fn greet(name: &str) -> String {\n   let prefix = \"Hello\";\n  let target = name.trim();\n    format!(\"{prefix}, {target}!\")\n}\n"
    let newRS = "pub fn greet(name: &str) -> String {\n\tlet prefix = \"Hello\";\n  let target = name.trim().to_owned();\n\tformat!(\"{prefix}, {target}!\")\n}\n"
    let oldCfg = "   host = \"localhost\"\n   port = 8080\n   retries = 3\n"
    let newCfg = "\thost = \"localhost\"\n   port = 9090\n\tretries = 3\n"
    return [
        FileDiff.fromTextsWith(path: "src/greet.rs", old: oldRS, new: newRS, options: opts),
        FileDiff.fromTextsWith(path: "config/server.toml", old: oldCfg, new: newCfg, options: opts),
    ]
}

public func galleryCustomDiff() -> DiffState {
    var st = DiffState(files: customDiffFiles(ignoreEdgeWS: true))
    st.setMode(.split)
    return st
}

public func diffCustom(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let c = k.c
    let customHeader = !s.is("diff-default-header")
    let customSyntax = !s.is("diff-default-syntax")
    let ignoreEdgeWS = !s.is("diff-exact-ws")
    let split = s.diffCustom.mode == .split

    var view = DiffView<GalleryState>(key: "diff-custom", kit: k, state: \.diffCustom)
    if customHeader {
        let muted = c.textMuted
        let base = c.textBase
        let faint = c.textFaint
        let headerBackground = c.layer01
        let addFg = c.success.fg
        let delFg = c.danger.fg
        let hover = k.alpha(c.textBase, k.dark ? 0.06 : 0.035)
        let uiMed = k.ty.uiMedium
        let small = k.ty.small
        let triDown = k.glyph.triangleDown
        let triRight = k.glyph.triangleRight
        view = view.fileHeader { state, f, collapsed in
            let file = state.diffCustom.files[f]
            let full = file.path
            let dir: String
            let name: String
            if let slash = full.lastIndex(of: "/") {
                dir = String(full[...slash])
                name = String(full[full.index(after: slash)...])
            } else {
                dir = ""
                name = full
            }
            let status: String
            switch file.status {
            case .added: status = "added"
            case .deleted: status = "deleted"
            case .renamed: status = "renamed"
            case .copied: status = "copied"
            case .modified: status = "modified"
            }
            let adds = file.additionsCount
            let dels = file.deletionsCount
            var bar: El<GalleryState> = row()
                .key("custom-hdr-\(f)")
                .wFull()
                .hFull()
                .bg(headerBackground)
                .px(10.0)
                .gap(8.0)
                .itemsCenter()
                .hover(hover)
                .cursor(.pointer)
                .role(.button)
                .label(collapsed ? "Expand \(full)" : "Collapse \(full)")
                .expanded(!collapsed)
                .onClick { st in st.diffCustom.setCollapsed(file: f, !collapsed) }
                .child(icon(collapsed ? triRight : triDown, size: 14.0).color(muted))
            if !dir.isEmpty {
                bar = bar.child(text(dir).font(uiMed).color(muted))
            }
            bar = bar
                .child(text(name).font(uiMed).color(base))
                .child(text(status).font(small).color(faint))
                .child(row().grow(1.0).a11yHidden())
            if adds > 0 {
                bar = bar.child(text("+\(adds)").font(small).color(addFg))
            }
            if dels > 0 {
                bar = bar.child(text("−\(dels)").font(small).color(delFg))
            }
            return bar
        }
    }
    if customSyntax {
        let theme = SyntaxTheme.fromKit(k)
            .with(.keyword, Color(r: 0.86, g: 0.28, b: 0.62, a: 1.0))
            .with(.string, Color(r: 0.18, g: 0.72, b: 0.48, a: 1.0))
            .with(.function, Color(r: 0.24, g: 0.56, b: 0.94, a: 1.0))
            .with(.number, Color(r: 0.92, g: 0.58, b: 0.18, a: 1.0))
        view = view.syntaxTheme(theme)
    }

    let controls: El<GalleryState> = row()
        .gap(16.0)
        .itemsCenter()
        .flexWrap(true)
        .child(
            Switch<GalleryState>(checked: customHeader)
                .label("Custom header")
                .onToggle { $0.flip("diff-default-header") }
                .build(k)
                .key("toggle-header")
        )
        .child(
            Switch<GalleryState>(checked: customSyntax)
                .label("Custom syntax")
                .onToggle { $0.flip("diff-default-syntax") }
                .build(k)
                .key("toggle-syntax")
        )
        .child(
            Switch<GalleryState>(checked: ignoreEdgeWS)
                .label("Ignore edge ws")
                .onToggle { state in
                    state.flip("diff-exact-ws")
                    let ignore = !state.is("diff-exact-ws")
                    state.diffCustom.setFiles(customDiffFiles(ignoreEdgeWS: ignore))
                }
                .build(k)
                .key("toggle-ws")
        )
        .child(
            Switch<GalleryState>(checked: split)
                .label("Split")
                .onToggle { state in
                    state.diffCustom.setMode(state.diffCustom.mode == .split ? .unified : .split)
                }
                .build(k)
                .key("toggle-split")
        )

    let hint = ignoreEdgeWS
        ? "Spaces vs tab indentation on unchanged lines stays context while each split side keeps its original text"
        : "Exact whitespace comparison marks space-vs-tab indentation lines as changed"

    return col()
        .key("diff-custom-story")
        .w(672.0)
        .h(420.0)
        .gap(10.0)
        .child(controls)
        .child(text(hint).font(k.ty.small).color(c.textMuted).key("diff-custom-status"))
        .child(
            col()
                .wFull()
                .grow(1.0)
                .minH(0.0)
                .border(1.0, c.borderWeak)
                .clipSoft(0.0)
                .child(view.build(state: s, cx: Cx<GalleryState>(viewport: Vec2(672, 420), systemDark: k.dark)))
        )
}

public func galleryScrollBarsDiff() -> DiffState {
    var old = ""
    var new = ""
    for i in 1...48 {
        let tag = String(format: "%02d", i)
        let line = "    let metric_\(tag) = pipeline.measure_stage(\"stage_\(tag)\", config.batch_limit, config.timeout_ms, telemetry.span(\"diff_scroll_\(tag)\"));\n"
        old += line
        if i == 6 || i == 24 || i == 42 {
            new += line.replacingOccurrences(of: "config.batch_limit", with: "config.effective_batch_limit(retry_budget)")
        } else {
            new += line
        }
    }
    let secondOld = "pub fn summarize(items: &[u64]) -> u64 {\n    items.iter().copied().sum()\n}\n"
    let secondNew = "pub fn summarize(items: &[u64]) -> u64 {\n    items.iter().copied().fold(0u64, u64::saturating_add)\n}\n"
    return DiffState(files: [
        FileDiff.fromTexts(path: "src/pipeline/metrics.rs", old: old, new: new),
        FileDiff.fromTexts(path: "src/pipeline/summary.rs", old: secondOld, new: secondNew),
    ])
}

/// `DiffView.scrollBar(true)` and `DiffView.scrollBarStyled` with both axes overflowing in
/// unwrapped unified or split mode, switching to vertical-only when wrapped (upstream 3be7f0191;
/// the split-mode horizontal bar itself comes from kit-5's DiffView port).
public func diffScrollBars(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let c = k.c
    let enabled = !s.is("diff-sb-off")
    let styled = s.is("diff-sb-styled")
    let wrap = s.diffScroll.wrap
    let split = s.diffScroll.mode == .split

    var view = DiffView<GalleryState>(key: "diff-scroll-bars", kit: k, state: \.diffScroll)
    if enabled {
        if styled {
            view = view.scrollBarStyled(
                KitScrollBarStyle.native(thumb: c.borderBase, thumbHover: c.borderStrong)
                    .inside()
                    .alwaysVisible()
                    .track(c.layer02)
                    .trackHover(c.surfaceHover)
            )
        } else {
            view = view.scrollBar(true)
        }
    }

    let controls: El<GalleryState> = row()
        .gap(16.0)
        .itemsCenter()
        .flexWrap(true)
        .child(
            Switch<GalleryState>(checked: enabled)
                .label("Scroll bars")
                .onToggle { $0.flip("diff-sb-off") }
                .build(k)
                .key("toggle-sb")
        )
        .child(
            Switch<GalleryState>(checked: styled)
                .label("Styled always")
                .onToggle { $0.flip("diff-sb-styled") }
                .build(k)
                .key("toggle-styled")
        )
        .child(
            Switch<GalleryState>(checked: wrap)
                .label("Wrap")
                .onToggle { state in state.diffScroll.setWrap(!state.diffScroll.wrap) }
                .build(k)
                .key("toggle-wrap")
        )
        .child(
            Switch<GalleryState>(checked: split)
                .label("Split")
                .onToggle { state in
                    state.diffScroll.setMode(state.diffScroll.mode == .split ? .unified : .split)
                }
                .build(k)
                .key("toggle-split")
        )

    let hint: String
    if !enabled {
        hint = "Scroll bars disabled (default DiffView)"
    } else if wrap {
        hint = "Wrapped mode: vertical scroll bar only, below the 44 pt sticky file header"
    } else if split {
        hint = "Unwrapped split mode: vertical and synchronized horizontal scroll bars with a clear bottom-right corner"
    } else {
        hint = "Unwrapped unified mode: vertical and horizontal scroll bars with a clear bottom-right corner"
    }

    return col()
        .key("diff-scroll-bars-story")
        .w(672.0)
        .h(420.0)
        .gap(10.0)
        .child(controls)
        .child(text(hint).font(k.ty.small).color(c.textMuted).key("diff-sb-status"))
        .child(
            col()
                .wFull()
                .grow(1.0)
                .minH(0.0)
                .border(1.0, c.borderWeak)
                .clipSoft(0.0)
                .child(view.build(state: s, cx: Cx<GalleryState>(viewport: Vec2(672, 420), systemDark: k.dark)))
        )
}
