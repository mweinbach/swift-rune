import Foundation
import Rune
import RuneKit
import RuneKnobs

// MARK: - Shortcut spans

let galleryShortcutSpans = Knob.choice("Shortcut spans", labels: ["Keycaps", "Code"])
    .about("Render shortcut-only inline code spans as keycap chips or inline code boxes")
let galleryKnobGroups = [KnobGroup("Markdown", region: "md-shortcuts", knobs: [galleryShortcutSpans])]

public func markdownShortcuts(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let sample = "Open `⌘⇧K › Composer chrome` to compare presets, press `⌥⌘K` to toggle live tuning, "
        + "`⌘⏎` to send the prompt, or `Esc` to dismiss."
    let style = MarkdownStyle.fromKit(k)
        .inlineCodeFont(scale: 1, weight: 530)
        .inlineCodePad(4)
        .shortcutKeycaps(s.knobs.get(galleryShortcutSpans) < 0.5)
    return col().key("md-shortcuts").w(492)
        .child(MarkdownView<GalleryState>(sample).selectable().style(style).build(k))
}

// MARK: - Hard Breaks (`stories/hard_breaks.rs`)

private let hardBreaksChatSample = """
First line of a chat message
Second line typed with Shift+Return
Third line with *italic
across lines* and [a link
label](https://rune.dev)

- List item line one
  List item line two

> Quoted line one
> Quoted line two

Inline `code
span` stays on one line, and fences keep their lines:

```rust
let a = 1;
let b = 2;
```
"""

public func markdownHardBreaks(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let c = k.c
    func panel(_ key: String, _ label: String, hardBreaks: Bool) -> El<GalleryState> {
        col()
            .key(key)
            .w(280.0)
            .gap(6.0)
            .child(galleryCaption(k, label))
            .child(
                col()
                    .wFull()
                    .p(12.0)
                    .rounded(k.radius.md)
                    .bg(c.layer01)
                    .border(1.0, c.borderWeak)
                    .child(
                        MarkdownView<GalleryState>(hardBreaksChatSample)
                            .hardBreaks(hardBreaks)
                            .selectable(true)
                            .copySource(true)
                            .build(k)
                            .key("md")
                    )
            )
    }
    return row()
        .gap(16.0)
        .child(panel("hb-default", "Default (CommonMark soft breaks)", hardBreaks: false))
        .child(panel("hb-on", "hard_breaks(true) (chat Shift+Return)", hardBreaks: true))
}

// MARK: - Link Hover (`stories/link_hover.rs`)

private let linkHoverMD = "Rest the pointer over [@alex](mention:alex), inspect [issue #867](https://github.com/anomalyco/rune/issues/867), or hover [a longer wrapped link that continues onto a second line inside the column](https://rune.dev/docs/links) to anchor a URL preview card to the hit line box."

private func linkHoverCopy(_ url: String) -> (String, String) {
    switch url {
    case "mention:alex":
        return ("@alex", "Maintainer · Online — hover card anchored to inline mention")
    case "https://github.com/anomalyco/rune/issues/867":
        return ("Issue #867", "Markdown link hover callback with hovered URL and rect")
    case "https://rune.dev/docs/links":
        return ("Wrapped link", "Anchored to whichever line box of the wrapped link the pointer entered")
    default:
        return ("Link preview", "Hovered inline link")
    }
}

public func markdownLinkHover(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    if let (url, rect) = s.linkHover, rect.count >= 4 {
        let (title, summary) = linkHoverCopy(url)
        let coords = String(format: "rect: [%.1f, %.1f, %.1f, %.1f]", rect[0], rect[1], rect[2], rect[3])
        layer.append(
            el()
                .key("link-hover-anchor")
                .absolute(x: rect[0], y: rect[1])
                .size(rect[2], rect[3])
                .a11yHidden()
        )
        let card: El<GalleryState> = PopoverAnchor.raised(
            k,
            col()
                .w(260.0)
                .p(12.0)
                .gap(4.0)
                .child(text(title).font(k.ty.uiMedium).color(k.c.textStrong))
                .child(text(summary).font(k.ty.small).color(k.c.textBase).wrapText())
                .child(text(url).key("link-hover-url").font(k.ty.small.mono()).color(k.c.textWeak).ellipsis())
                .child(text(coords).key("link-hover-coords").font(k.ty.small.mono()).color(k.c.textWeak)),
            radius: k.radius.md
        )
        .key("link-hover-card")
        .hoverPassesBelow()
        layer.append(
            PopoverAnchor.anchored(k, card, anchor: "link-hover-anchor", placement: .bottomStart, gap: 6.0)
        )
    }

    let status: String
    if let (url, r) = s.linkHover, r.count >= 4 {
        status = String(format: "Hover: %@ at [%.0f, %.0f, %.0f, %.0f]", url, r[0], r[1], r[2], r[3])
    } else {
        status = "Move the pointer over any link to preview its URL and rect."
    }

    return col()
        .w(380.0)
        .gap(12.0)
        .child(text("Link hover preview (Markdown::on_link_hover)").font(k.ty.uiMedium).color(k.c.textStrong))
        .child(
            MarkdownView<GalleryState>(linkHoverMD)
                .selectable(true)
                .onLinkHover { state, url, rect, tx in
                    if tx.pressing() {
                        state.linkHover = nil
                        return
                    }
                    if let url, let rect {
                        state.linkHover = (url, rect)
                    } else {
                        state.linkHover = nil
                    }
                }
                .build(k)
        )
        .child(text(status).key("link-hover-status").font(k.ty.small).color(k.c.textWeak))
}

// MARK: - Link Popover (`stories/link_popover.rs`)

private let linkPopoverMD = "Mention [@alex](mention:alex) for review, inspect [#2061](ref:2061), or follow [a longer wrapped reference that spans onto a second line inside the column](ref:wrapped) to anchor a preview card beside the link's first drawn line box."

private func linkPopoverCopy(_ url: String) -> (String, String) {
    switch url {
    case "mention:alex":
        return ("@alex", "Maintainer · Online — review ready on dev")
    case "ref:2061":
        return ("Issue #2061", "Expose Tx::link_rect() for activated inline links")
    case "ref:wrapped":
        return ("Wrapped reference", "Anchored to the first drawn line box of the link")
    default:
        return ("Link", "Activated inline link")
    }
}

public func markdownLinkPopover(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    if let (url, rect) = s.linkPopover, rect.count >= 4 {
        let (title, summary) = linkPopoverCopy(url)
        let coords = String(format: "rect: [%.1f, %.1f, %.1f, %.1f]", rect[0], rect[1], rect[2], rect[3])
        layer.append(
            el()
                .key("link-popover-anchor")
                .absolute(x: rect[0], y: rect[1])
                .size(rect[2], rect[3])
                .a11yHidden()
        )
        let card: El<GalleryState> = PopoverAnchor.raised(
            k,
            col()
                .w(260.0)
                .p(12.0)
                .gap(6.0)
                .child(
                    row()
                        .wFull()
                        .itemsCenter()
                        .justifyBetween()
                        .child(text(title).font(k.ty.uiMedium).color(k.c.textStrong))
                        .child(
                            Button<GalleryState>("Close")
                                .variant(.ghost)
                                .controlSize(.small)
                                .onPress { $0.linkPopover = nil }
                                .build(k)
                                .key("link-popover-close")
                        )
                )
                .child(text(summary).font(k.ty.small).color(k.c.textBase).wrapText())
                .child(text(coords).key("link-popover-coords").font(k.ty.small.mono()).color(k.c.textWeak)),
            radius: k.radius.md
        )
        .key("link-popover-card")
        .role(.dialog)
        .label("\(title) preview")
        .modal(clickOutside: true) { $0.linkPopover = nil }
        layer.append(
            PopoverAnchor.anchored(k, card, anchor: "link-popover-anchor", placement: .bottomStart, gap: 6.0)
        )
    }

    let status: String
    if let (url, r) = s.linkPopover, r.count >= 4 {
        status = String(format: "Open: %@ at [%.0f, %.0f, %.0f, %.0f]", url, r[0], r[1], r[2], r[3])
    } else {
        status = "Click any link, or Tab to one and press Enter or Space."
    }

    return col()
        .w(380.0)
        .gap(12.0)
        .child(text("Link popover (Tx::link_rect)").font(k.ty.uiMedium).color(k.c.textStrong))
        .child(
            MarkdownView<GalleryState>(linkPopoverMD)
                .onLink { state, url, tx in
                    if let rect = tx.linkRect() {
                        state.linkPopover = (url, rect)
                    }
                }
                .build(k)
        )
        .child(text(status).key("link-popover-status").font(k.ty.small).color(k.c.textWeak))
        .child(text("Default link menu (right-click or Shift+F10)").font(k.ty.uiMedium).color(k.c.textStrong))
        .child(
            MarkdownView<GalleryState>("Right-click [Rune docs](https://rune.dev/docs) for Open Link / Copy Link, or try [email](mailto:hi@rune.dev).")
                .selectable(true)
                .onLink { state, url, tx in
                    if let rect = tx.linkRect() {
                        state.linkPopover = (url, rect)
                    }
                }
                .build(k)
        )
        .child(
            text("Opaque key with Link::href vs link_menu(false)")
                .font(k.ty.small)
                .color(k.c.textBase)
                .selectable(true)
                .link(TextLink(16..<26, id: "doc-42").href("https://rune.dev/doc/42"))
                .onLink { state, id, tx in
                    if let rect = tx.linkRect() {
                        state.linkPopover = (id, rect)
                    }
                }
        )
        .child(
            MarkdownView<GalleryState>("Opted out: [plain copy only](https://rune.dev/plain).")
                .selectable(true)
                .linkMenu(false)
                .onLink { _, _, _ in }
                .build(k)
        )
}
