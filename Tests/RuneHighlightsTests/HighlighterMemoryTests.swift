import Testing
@testable import RuneHighlights

@Suite("One-shot syntax memory and checked Wasm ranges", .serialized)
struct HighlighterMemoryTests {
    @Test("Only non-plain highlights allocate linear memory. Idle release is reversible and idempotent")
    func lazyMemory() {
        let h = Highlighter()
        #expect(h.heapBytes == 0)
        #expect(h.highlight("plain text", language: .plain).isEmpty)
        #expect(h.highlight("", language: .rust).isEmpty)
        #expect(h.heapBytes == 0)
        let small = "fn main() { let x = 42; }\n"
        let initial = h.highlight(small, language: .rust)
        let base = h.heapBytes
        let cap = 2 * 1024 * 1024
        #expect(!initial.isEmpty)
        #expect(base > 0 && base <= cap)
        let line = "let value = compute(alpha, beta) + 1; // comment\n"
        let medium = String(repeating: line, count: 100 * 1024 / line.utf8.count)
        let highlighted = h.highlight(medium, language: .rust)
        let retained = h.heapBytes
        #expect(!highlighted.isEmpty)
        #expect(retained > base && retained <= cap)
        h.shrinkIdle()
        #expect(h.heapBytes == 0)
        h.shrinkIdle()
        #expect(h.heapBytes == 0)
        let same = h.highlight(small, language: .rust) == initial
        #expect(same)
        #expect(h.heapBytes > 0 && h.heapBytes <= cap)
        let repeated = h.highlight(medium, language: .rust) == highlighted
        #expect(repeated)
    }

    @Test("A dense document exceeding the two-megabyte cap releases its backing store immediately")
    func largeSource() {
        let h = Highlighter()
        let dense = String(repeating: "a+b+c+d+e+f+g+h+i+j+k+l+m+n+o+p+\n", count: 12_000)
        let spans = h.highlight(dense, language: .rust)
        #expect(!spans.isEmpty)
        #expect(h.heapBytes == 0)
        #expect(!h.highlight("let ok = true;", language: .rust).isEmpty)
        #expect(h.heapBytes > 0 && h.heapBytes <= 2 * 1024 * 1024)
    }

    @Test("Growth reserves bounded slack and catches oversized page counts and addresses")
    func checkedGrowth() throws {
        let module = WasmHighlightsModule()
        let first = module.mem.count / wasmPageSize
        #expect(module.grow(-1) == -1)
        #expect(module.grow(.max) == -1)
        #expect(module.grow(65536) == -1)
        #expect(module.mem.count == first * wasmPageSize)
        #expect(module.grow(10) == Int32(first))
        let next = first + 10
        #expect(module.mem.count == next * wasmPageSize)
        #expect(module.mem.capacity >= next * wasmPageSize)
        #expect(module.mem.capacity < (next + next / 4 + 1) * wasmPageSize)
        #expect(module.mem[(first * wasmPageSize)...].allSatisfy { $0 == 0 })
        #expect(throws: WasmTrap.self) { try module.ld8u(42, UInt64.max) }
        #expect(throws: WasmTrap.self) { try module.ld8u(-1, 0) }
        #expect(throws: WasmTrap.self) { try module.copy(-1, 0, 1) }
        #expect(throws: WasmTrap.self) { try module.fill(0, 255, -1) }
        let last = Int32(module.mem.count)
        try module.fill(last, 1, 0)
        try module.copy(last, last, 0)
    }

    @Test("Identifier host imports validate UTF-8 ranges and retain compatibility forms")
    func identifiers() {
        var input = Array("\u{037A}\u{200C}".utf8)
        #expect(WasmHost.isIdStart(&input, 0, 2) == 1)
        #expect(WasmHost.isIdStart(&input, 2, 3) == 0)
        #expect(WasmHost.isIdContinue(&input, 2, 3) == 1)
        #expect(WasmHost.isIdContinue(&input, -1, -1) == 0)
        #expect(WasmHost.isIdStart(&input, 0, 1) == 0)
        #expect(WasmHost.isIdContinue(&input, 2, 4) == 0)
    }

    @Test("Language aliases use exact spelling with ASCII case folding")
    func names() {
        for (name, language) in Language.aliases {
            #expect(Language.fromName(name.uppercased()) == language)
        }
        for name in ["", "rusty", "rus", "ruſt", "Rust "] {
            #expect(Language.fromName(name) == nil)
        }
    }
}
