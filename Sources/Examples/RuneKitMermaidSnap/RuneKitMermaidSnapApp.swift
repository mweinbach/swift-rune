import Foundation
import OpenCodeTheme
import Rune
import RuneKit
import RuneMermaid

/// One ```` ```mermaid ```` fence drawn in a Markdown column with the OpenCode theme
/// (`crates/rune-kit/examples/mermaid_snap.rs`).
public struct MermaidSnapState: Sendable, Equatable {
    public var doc: String
    public var dark: Bool

    public init(doc: String, dark: Bool = true) {
        self.doc = doc
        self.dark = dark
    }
}

@main
public enum RuneKitMermaidSnapApp {
    public static let defaultDiagram = "flowchart LR\n  A[Set MERMAID] --> B[to a .mmd file]"

    public static func makeState(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> MermaidSnapState {
        let path = environment["MERMAID"] ?? ""
        let src: String
        if !path.isEmpty, let fileText = try? String(contentsOfFile: path, encoding: .utf8) {
            src = fileText
        } else {
            src = defaultDiagram
        }
        let trimmed = src.trimmingCharacters(in: .whitespacesAndNewlines)
        let dark = environment["MERMAID_LIGHT"] == nil
        return MermaidSnapState(doc: "```mermaid\n\(trimmed)\n```\n", dark: dark)
    }

    public static func view(_ s: MermaidSnapState, _ cx: inout Cx<MermaidSnapState>) -> El<MermaidSnapState> {
        let kit = OpenCodeTheme.kit(dark: s.dark)
        let md = MarkdownView<MermaidSnapState>(s.doc)
            .style(MarkdownStyle.fromKit(kit))
            .build(kit)
        return col()
            .wFull()
            .hFull()
            .p(16.0)
            .bg(kit.c.bgBase)
            .child(md)
    }

    public static func makeApp(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> App<MermaidSnapState> {
        let initial = makeState(environment: environment)
        return App(
            "Mermaid",
            size: Vec2(712.0, 900.0),
            init: { initial },
            view: view
        )
        .fonts(OpenCodeTheme.fonts)
        .families([OpenCodeTheme.families.sans, OpenCodeTheme.families.mono])
    }

    public static func main() throws {
        try makeApp().run()
    }
}
