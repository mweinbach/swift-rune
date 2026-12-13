import Testing
@testable import RuneKit

@Suite("Markdown shortcut parsing")
struct MarkdownShortcutParserTests {
    @Test func symbolsWordsStrokesAndStandaloneKeys() {
        let cases: [(String, [[String]])] = [
            ("⌘⇧K", [["⌘", "⇧", "K"]]),
            ("⌥⌘K", [["⌥", "⌘", "K"]]),
            ("⌘⏎", [["⌘", "⏎"]]),
            ("⌘,", [["⌘", ","]]),
            ("⌃`", [["⌃", "`"]]),
            ("⌥↑", [["⌥", "↑"]]),
            ("⌘+", [["⌘", "+"]]),
            ("⌘-", [["⌘", "-"]]),
            ("⌘+⇧+K", [["⌘", "⇧", "K"]]),
            ("⌘Page Up", [["⌘", "PAGE UP"]]),
            ("Ctrl+Shift+P", [["CTRL", "SHIFT", "P"]]),
            ("Ctrl+C", [["CTRL", "C"]]),
            ("CTRL+C", [["CTRL", "C"]]),
            ("Cmd+K", [["CMD", "K"]]),
            ("Alt+Enter", [["ALT", "ENTER"]]),
            ("Shift+Tab", [["SHIFT", "TAB"]]),
            ("Alt+F4", [["ALT", "F4"]]),
            ("Ctrl+-", [["CTRL", "-"]]),
            ("Ctrl-+", [["CTRL", "+"]]),
            ("Ctrl+Plus", [["CTRL", "+"]]),
            ("Ctrl+Minus", [["CTRL", "-"]]),
            ("Ctrl+Page Up", [["CTRL", "PAGE UP"]]),
            ("Ctrl-Page Up", [["CTRL", "PAGE UP"]]),
            ("Ctrl-Page Down", [["CTRL", "PAGE DOWN"]]),
            ("Ctrl-Caps Lock", [["CTRL", "CAPS LOCK"]]),
            ("Ctrl-C", [["CTRL", "C"]]),
            ("Cmd-Shift-P", [["CMD", "SHIFT", "P"]]),
            ("Option+Enter", [["OPTION", "ENTER"]]),
            ("Option+↑", [["OPTION", "↑"]]),
            ("Option+Cmd+K", [["OPTION", "CMD", "K"]]),
            ("Cmd+Option+I", [["CMD", "OPTION", "I"]]),
            ("Opt+K", [["OPT", "K"]]),
            ("⌘ K", [["⌘", "K"]]),
            ("⌥ ⌘ K", [["⌥", "⌘", "K"]]),
            ("Ctrl Shift B", [["CTRL", "SHIFT", "B"]]),
            ("Esc", [["ESC"]]),
            ("Backspace", [["BACKSPACE"]]),
            ("PgUp", [["PGUP"]]),
            ("PgDn", [["PGDN"]]),
            ("Page Up", [["PAGE UP"]]),
            ("Page Down", [["PAGE DOWN"]]),
            ("Caps Lock", [["CAPS LOCK"]]),
            ("⌘", [["⌘"]]),
            ("⇧", [["⇧"]]),
            ("⌘⇧", [["⌘", "⇧"]]),
            ("⏎", [["⏎"]]),
            ("⎋", [["⎋"]]),
            ("⌘K ⌘S", [["⌘", "K"], ["⌘", "S"]]),
            ("Ctrl+K Ctrl+C", [["CTRL", "K"], ["CTRL", "C"]]),
            ("Ctrl+f24", [["CTRL", "F24"]]),
            ("Meta-ArrowRight", [["META", "→"]]),
            ("Ctrl+K Ctrl+C Ctrl+D", [["CTRL", "K"], ["CTRL", "C"], ["CTRL", "D"]]),
        ]
        for (raw, expected) in cases {
            #expect(MarkdownShortcutParser.strokes(raw) == expected, "\(raw)")
        }
    }

    @Test func rejectsProseIdentifiersAndAmbiguousChords() {
        let cases = [
            "", " ", "⌘⇧K › Composer chrome", "⌘⇧K › Tables", "Esc to cancel", "DELETE",
            "RETURN", "TAB", "SPACE", "ENTER", "DEL", "ESCAPE",
            "ESC", "esc", "return", "delete", "del", "tab",
            "space", "enter", "super", "mod", "option", "Tab",
            "Enter", "Return", "Delete", "Del", "Space", "Escape",
            "Option", "Option<T>", "Option A", "Option-A", "Option+A", "Option-1",
            "Option+1", "F1", "F12", "F24", "f1", "F0",
            "F25", "←", "→", "↑", "↓", "↖",
            "↘", "␣", "↑↓", "→→→", "⌘⌘", "⌘⌘⌘",
            "shift++", "mod++", "opt++", "win++", "alt++", "alt--",
            "cmd--", "ctrl--", "Ctrl++", "Ctrl--", "⌘++", "mod+1",
            "shift+1", "opt+x", "win+1", "alt-0", "alt-1", "ctrl-1",
            "cmd-0", "cmd+k", "command-menu", "alt-left", "opt-in", "mod-rs",
            "super-fast", "shift-left", "meta-data", "win-arm64", "Ctrl+Ctrl+C", "Ctrl+Control+C",
            "Alt+Opt+K", "⌘⌘K", "⌘+⌘+K", "⌘ ⌘ K", "Ctrl+$", "Ctrl+_",
            "Ctrl+{", "Ctrl+}", "--help", "-v", "a", "K",
            "1", "+", "src/main.rs",
            "Ctrl+F01", "Ctrl+F25", "Ctrl+F0", " Ctrl+C", "Ctrl+C ", "Ctrl\tC",
            "Ctrl+K Ctrl+C Ctrl+D Ctrl+E", String(repeating: "⌘", count: 18),
        ]
        for raw in cases { #expect(MarkdownShortcutParser.strokes(raw) == nil, "\(raw)") }
    }
}
