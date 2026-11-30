import Foundation

/// Shared deterministic Markdown fixtures for large-document memory and frame benchmarks
/// (`crates/rune-kit/examples/markdown_large_bench/fixture.rs`).
public enum MarkdownLargeBenchFixture {
    /// Generates a ~950 KB Markdown document (~10,500 lines, 488 table rows, 190 fenced code blocks
    /// across 6 languages, headings, lists, links, inline code, no images).
    public static func generateLargeGuide() -> String {
        generateGuideScaled(minBytes: 948_000, minCodeBlocks: 190, minTableRows: 488)
    }

    /// The guide's sections repeated until the document is at least `minBytes` long with
    /// `minCodeBlocks` fenced code blocks and `minTableRows` table rows.
    public static func generateGuideScaled(
        minBytes: Int,
        minCodeBlocks: Int,
        minTableRows: Int
    ) -> String {
        var out = ""
        out.reserveCapacity(minBytes + minBytes / 16)
        out += "# Developer Architecture Guide\n\n"
        out += "Comprehensive reference covering layout, rendering, storage, networking, and diagnostics.\n\n"

        let langs = ["rust", "typescript", "json", "python", "bash", "sql"]
        var tableRows = 0
        var codeBlocks = 0
        var sec = 0

        while out.utf8.count < minBytes || codeBlocks < minCodeBlocks || tableRows < minTableRows {
            sec += 1
            out += "## Section \(sec): Subsystem Design and Invariants\n\n"
            for p in 0..<3 {
                out += "Paragraph \(sec).\(p) describes the **key invariants** for `subsystem_\(sec)` including *incremental layout*, "
                    + "[reference links](https://example.com/docs/section-\(sec)/part-\(p)), `inline_code_token_\(p)`, and bounded caches "
                    + "that drop unused allocations once a view settles at rest after navigation.\n\n"
            }
            out += "- Item \(sec).a: validate `FrameBudget` and `CacheLimit` on every state transition.\n"
                + "- Item \(sec).b: ensure virtualized rows and non-virtualized documents both release stale memory.\n"
                + "- Item \(sec).c: track `layout_pass`, `paint_pass`, and `text_shape` counts per commit.\n\n"

            if codeBlocks < minCodeBlocks {
                let lang = langs[codeBlocks % langs.count]
                codeBlocks += 1
                out += "```\(lang)\n"
                for k in 0..<14 {
                    switch lang {
                    case "rust":
                        out += "pub fn handle_event_\(sec)_\(k)(state: &mut State, delta: f32) -> bool { state.count += \(k); delta > 0.0 }\n"
                    case "typescript":
                        out += "export function processItem\(sec)_\(k)(input: readonly string[]): number { return input.length + \(k); }\n"
                    case "json":
                        let comma = k < 13 ? "," : ""
                        out += "  \"field_\(sec)_\(k)\": { \"enabled\": true, \"limit\": \(k * 128), \"name\": \"entry-\(k)\" }\(comma)\n"
                    case "python":
                        out += "def compute_metric_\(sec)_\(k)(values: list[float]) -> float: return sum(values) / max(len(values), \(k) + 1)\n"
                    case "bash":
                        out += "echo \"step \(sec).\(k): checking service_status_\(k) with threshold=$(( \(k) * 64 ))\"\n"
                    default:
                        out += "SELECT id, name, metric_\(k) FROM telemetry_events WHERE section_id = \(sec) AND value > \(k) ORDER BY id LIMIT 50;\n"
                    }
                }
                out += "```\n\n"
            }

            if tableRows < minTableRows {
                out += "| Key | Component | Budget | Notes |\n| --- | --- | --- | --- |\n"
                for r in 0..<12 {
                    if tableRows >= minTableRows {
                        break
                    }
                    tableRows += 1
                    out += "| `key_\(sec)_\(r)` | Component \(sec).\(r) | \((r + 1) * 64) KiB | Verified invariant for row \(tableRows) in section \(sec) |\n"
                }
                out += "\n"
            }
        }
        return out
    }

    /// An ordinary 10-block chat reply (heading, paragraphs with inline code/links, bullet list,
    /// code fence, small table, blockquote, numbered list, closing summary) to guard the common case.
    public static func generateChatMessage() -> String {
        [
            "## Build summary",
            "",
            "The **incremental pass** finished cleanly with `0` warnings across `rune-text` and `rune`. See [the layout notes](https://example.com/layout) for background.",
            "",
            "- Dropped throwaway table measurement layouts from the shared text cache.",
            "- Moved cold inherited paint fields behind indexed side scratch handles.",
            "- Verified bit-identical output on all existing Markdown and gallery tests.",
            "",
            "```rust",
            "pub fn content_widths(text: &str, spans: &[Span], style: TextStyle) -> (f32, f32) {",
            "    with_text(|t| t.content_widths(text, spans, style))",
            "}",
            "```",
            "",
            "| Metric | Before | After |",
            "| --- | --- | --- |",
            "| Cached layouts | 8,422 | 5,458 |",
            "| Inh size | 440 B | 84 B |",
            "",
            "> Headless measurements exclude GPU upload and swap-chain presentation.",
            "",
            "1. Run paired alternating `--profile perf` rounds.",
            "2. Compare medians and keep outliers in the report.",
            "",
            "Let me know if you want to measure a longer thread next.",
            "",
            "### Follow-up",
            "",
            "Part 2 adds opt-in block virtualization for long documents while keeping short messages eager.",
            "",
        ].joined(separator: "\n")
    }
}
