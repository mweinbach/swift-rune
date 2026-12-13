#if !os(WASI) || !RUNE_BROWSER_ASSETS
import Foundation

protocol LenientParser {
    associatedtype Mark
    func mark() -> Mark
    mutating func undo(_ mark: Mark)
    mutating func readStatement(_ s: String) -> Bool
    func limit() -> ParseFail?
}

struct LenientReader {
    private var skipping: Int = 0
    private var skipped = Skipped()

    mutating func read<P: LenientParser>(_ parser: inout P, line: Int, statement s: String) -> Result<Void, ParseFail> {
        if skipping > 0 {
            if s == "}" {
                skipping -= 1
            } else if s.hasSuffix("{") {
                skipping += 1
            }
            return .success(())
        }
        let m = parser.mark()
        if !parser.readStatement(s) {
            if let fail = parser.limit() {
                return .failure(fail)
            }
            parser.undo(m)
            skipped.record(line: line, statement: s)
            if s.hasSuffix("{") {
                skipping = 1
            }
        }
        return .success(())
    }

    func intoNoItems() -> ParseFail {
        skipped.intoNoItems()
    }
}
#endif
