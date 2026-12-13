// rune-psychoscript/src/card.rs
import Foundation
import Rune

struct SourceLocation: Equatable {
    let file: String
    let line: Int
    let column: Int?

    static func extract(_ message: String, hasSource: (String) -> Bool) -> Self? {
        func parse(_ s: String) -> Self? {
            let parts = s.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count >= 2, let line = Int(parts[1].trimmingCharacters(in: .whitespaces)), line > 0 else {
                return nil
            }
            let file = parts[0].trimmingCharacters(in: .whitespaces)
            guard !file.isEmpty, hasSource(file) else { return nil }
            var col: Int?
            if parts.count >= 3, let value = Int(parts[2].trimmingCharacters(in: .whitespaces)), value > 0 {
                col = value
            }
            return Self(file: file, line: line, column: col)
        }
        let delimiters = CharacterSet(charactersIn: "(),;'\"")
        for raw in message.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let start = line.lastIndex(of: "("), let end = line.lastIndex(of: ")"), start < end {
                let inside = String(line[line.index(after: start)..<end])
                if let loc = parse(inside) { return loc }
                if let colon = line[..<start].firstIndex(of: ":"),
                   let loc = parse(line[...colon] + inside), loc.column != nil { return loc }
            }
            if let loc = parse(line.hasPrefix("at ") ? String(line.dropFirst(3)) : line) { return loc }
            for token in line.split(whereSeparator: \.isWhitespace) {
                if let loc = parse(token.trimmingCharacters(in: delimiters)) { return loc }
            }
        }
        return nil
    }
}

struct ScriptSnippet {
    struct Line {
        let number: Int
        let code: String
        let isError: Bool
        let caret: String?
    }
    let location: SourceLocation
    let gutterWidth: Int
    let lines: [Line]

    init?(_ source: String, _ location: SourceLocation) {
        var all = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        if all.last?.isEmpty == true { all.removeLast() }
        guard !all.isEmpty, (1...(all.count + 1)).contains(location.line) else { return nil }
        self.location = location
        let focus = min(all.count, location.line)
        let start = max(1, focus - 2), end = min(all.count, focus + 2)
        gutterWidth = max(2, String(end).count)
        lines = (start...end).map { n in
            let (code, caret) = Self.window(all[n - 1], column: n == focus ? location.column : nil)
            return Line(number: n, code: code, isError: n == focus, caret: caret)
        }
    }

    private static func cellWidth(_ c: Unicode.Scalar) -> Int {
        switch c.value {
        case 0x300...0x36F, 0x1AB0...0x1AFF, 0x1DC0...0x1DFF, 0x200B...0x200F,
             0x20D0...0x20FF, 0x3099...0x309A, 0xFE00...0xFE0F, 0xFE20...0xFE2F,
             0x1F3FB...0x1F3FF, 0xE0100...0xE01EF: return 0
        case 0x1100...0x115F, 0x231A...0x231B, 0x2329...0x232A, 0x23E9...0x23F3,
             0x23F8...0x23FA, 0x25FD...0x25FE, 0x2614...0x2615, 0x2648...0x2653,
             0x267F, 0x2693, 0x26A1, 0x26AA...0x26AB, 0x26BD...0x26BE, 0x26C4...0x26C5,
             0x26CE, 0x26D4, 0x26EA, 0x26F2...0x26F3, 0x26F5, 0x26FA, 0x26FD, 0x2705,
             0x270A...0x270B, 0x2728, 0x274C, 0x274E, 0x2753...0x2755, 0x2757,
             0x2795...0x2797, 0x27B0, 0x27BF, 0x2E80...0x303E, 0x3040...0xA4CF,
             0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE10...0xFE19, 0xFE30...0xFE6F,
             0xFF01...0xFF60, 0xFFE0...0xFFE6, 0x1F000...0x1FAFF, 0x20000...0x3FFFD: return 2
        default: return 1
        }
    }
    private static func window(_ raw: Substring, column: Int?) -> (String, String?) {
        let target = max(1, column ?? 1) - 1
        var units = 0, focus = 0
        for c in raw.unicodeScalars {
            if units >= target { break }
            units += c.utf16.count
            focus += c == "\t" ? 2 : 1
        }
        let expanded = raw.replacingOccurrences(of: "\t", with: "  ").unicodeScalars
        let length = expanded.count
        let start = min(max(0, length - 120), max(0, focus - 60))
        let left = start > 0 ? 1 : 0
        var end = min(start + 120 - left, length)
        if end < length { end -= 1 }
        let body = expanded.dropFirst(start).prefix(end - start)
        let code = (left > 0 ? "…" : "") + String(body) + (end < length ? "…" : "")
        guard column != nil else { return (code, nil) }
        let width = body.prefix(max(0, focus - start)).reduce(left) { $0 + cellWidth($1) }
        return (code, String(repeating: " ", count: width) + "^")
    }
}

extension Script {
    public func errorCard<State>(_ issue: ScriptError, dark: Bool) -> El<State> {
        func color(_ name: String, _ fallback: Color) -> Color { palette(name, dark) ?? fallback }
        let fg = color("text", dark ? .white : .black)
        let secondary = color("text-secondary", fg.alpha(0.7))
        let danger = Rune.hex("#e5484d") ?? fg
        let border = color("card-border", secondary.alpha(0.25))
        let mono = TextStyle(size: 11, weight: 400).mono()
        let message = issue.message
        let first = message.isEmpty ? "script error" : issue.summary
        var card: El<State> = col().key("js-error").wFull().p(12).gap(8).rounded(8)
            .bg(color("card", .transparent)).border(1, danger)
            .child(text("Stopped drawing: \(first)").font(.init(size: 13, weight: 500)).color(fg).wrapText().wFull())

        if let loc = SourceLocation.extract(message, hasSource: hasSource),
           let source = sourceText(loc.file), let snippet = ScriptSnippet(source, loc) {
            let title = "\(loc.file):\(loc.line)" + (loc.column.map { ":\($0)" } ?? "")
            var excerpt: El<State> = col().key("js-error-snippet").wFull().p(8).gap(2).rounded(6)
                .bg(color("bg", fg.alpha(0.05))).border(1, border)
                .child(text(title).font(TextStyle(size: 10.5, weight: 500).mono()).color(secondary))
            func gutter(_ number: String) -> String {
                String(repeating: " ", count: max(0, snippet.gutterWidth - number.count)) + number + " | "
            }
            for line in snippet.lines {
                var lineRow: El<State> = row().wFull().px(4).py(1).rounded(3)
                    .child(text(gutter(String(line.number))).font(mono).color(line.isError ? danger : secondary))
                    .child(text(line.code).font(mono).color(line.isError ? fg : secondary))
                if line.isError { lineRow = lineRow.bg(danger.alpha(0.14)) }
                excerpt = excerpt.child(lineRow)
                if let caret = line.caret {
                    excerpt = excerpt.child(row().wFull().px(4)
                        .child(text(gutter("")).font(mono).color(secondary))
                        .child(text(caret).font(mono).color(danger)))
                }
            }
            card = card.child(excerpt)
        }

        let stack = message.split(whereSeparator: \.isNewline).dropFirst()
            .filter { !$0.allSatisfy(\.isWhitespace) }.prefix(10).joined(separator: "\n")
        if !stack.isEmpty { card = card.child(text(stack).font(mono).color(secondary).wrapText().wFull()) }
        func button(_ key: String, _ title: String, _ label: String) -> El<State> {
            row().key(key).px(10).py(4).rounded(6)
                .bg(color("control-off", secondary.alpha(0.2))).hover(color("hover", secondary.alpha(0.1)))
                .child(text(title).font(.init(size: 12, weight: 500)).color(fg)).label(label)
        }
        let reload = button("js-reload", "Reload", "Reload script").onClick { [weak self] state, tx in
            guard let self else { return }
            self.aroundWrite(&state, &tx) { transaction in
                guard transaction != nil else { return }
                do { try self.reload(self.sources) }
                catch { self.fail(.from(error)) }
            }
        }
        let copy = button("js-copy-stack", "Copy stack", "Copy error stack trace")
            .onClick { _, tx in tx.copyText(message) }
        return col().wFull().child(card.child(row().gap(8).child(reload).child(copy)))
    }
}
