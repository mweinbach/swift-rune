import Foundation
import Rune
@testable import RuneKit
import RuneMotion
import Testing

@Suite("Sync 2921 Kit Overlays — Diff")
struct Sync2921KitOverlaysDiffTests {
    // MARK: - Helpers

    private static func numbered(_ n: Int) -> String {
        (1...n).map { "line \($0)\n" }.joined()
    }

    private static func assertUniqueKeys(_ state: DiffState, sourceLocation: SourceLocation = #_sourceLocation) {
        let keys = state.allRowKeys
        let unique = Set(keys)
        #expect(unique.count == keys.count, "Duplicate virtual row keys: \(keys)", sourceLocation: sourceLocation)
    }

    @MainActor
    private static func settle<S>(_ rt: Runtime<S>, time: inout Double, frames: Int = 20, dt: Double = 1.0 / 60.0) {
        for _ in 0..<frames {
            time += dt
            _ = rt.frame(at: time)
        }
    }

    @MainActor
    private static func findBySuffix<S>(_ rt: Runtime<S>, _ suffix: String) -> ElementInfo? {
        let parts = suffix.split(separator: "/").map { part in
            part.hasPrefix("@") ? String(part) : "@\(part)"
        }
        let needle = "/" + parts.joined(separator: "/")
        return rt.elements().first { !$0.exiting && $0.path.hasSuffix(needle) }
    }

    @MainActor
    private static func pressElement<S>(_ rt: Runtime<S>, _ element: ElementInfo, time: inout Double) {
        let p = Vec2(element.rect[0] + element.rect[2] / 2, element.rect[1] + element.rect[3] / 2)
        rt.pointerMove(to: p, at: time)
        time += 1.0 / 60.0
        _ = rt.frame(at: time)
        rt.pointerDown(at: p, at: time)
        rt.pointerUp(at: p, at: time + 0.001)
        settle(rt, time: &time, frames: 8)
    }

    @MainActor
    private static func hasInstanceColor<S>(_ rt: Runtime<S>, color: Color, at time: Double) -> Bool {
        let target = color.premul()
        let frame = rt.renderFrame(at: time)
        return frame.instances.contains { inst in
            abs(inst.fill.x - target.x) < 2e-3
                && abs(inst.fill.y - target.y) < 2e-3
                && abs(inst.fill.z - target.z) < 2e-3
                && abs(inst.fill.w - target.w) < 2e-3
        }
    }

    // MARK: - 1. Hostile & Fuzzed Patches (#1569)

    @Test("Hostile and fuzzed patches never panic and always produce unique row keys")
    func hostileAndFuzzedPatchesNeverPanic() {
        func checkState(_ state: inout DiffState) {
            for mode in [DiffMode.unified, .split] {
                state.setMode(mode)
                Self.assertUniqueKeys(state)
                for f in 0..<state.files.count {
                    _ = state.sideLine(file: f, side: .old, line: 1)
                    _ = state.sideLine(file: f, side: .new, line: 1)
                    _ = state.sideLine(file: f, side: .old, line: UInt32.max)
                    _ = state.sideLine(file: f, side: .new, line: UInt32.max)
                    _ = state.highlights(file: f, side: .old, line: 1)
                    _ = state.highlights(file: f, side: .new, line: UInt32.max)
                }
            }
        }

        let cases = [
            "",
            "diff --git\n--- \n+++ \n@@ -4294967295,4294967295 +4294967295,4294967295 @@\n-a\n+b\n\\ No newline",
            "diff --git a/f.rs b/f.rs\n--- a/f.rs\n+++ b/f.rs\n@@ -4294967295,2 +4294967295,2 @@\n let a = 1;\n-let b = 2;\n+let c = 3;\n let d = 4;\n",
            "diff --git a/f.rs b/f.rs\n--- a/f.rs\n+++ b/f.rs\n@@ -1,2 +1,2 @@\n let a = 1;\n-old\n+new\n@@ -1,2 +1,2 @@\n let a = 1;\n-old2\n+new2\n",
            "diff --git \"a/unclosed b/unclosed\n--- \"a/\\777\\x\n+++ b/\n@@ -0,0 +0,0 @@\n",
            "diff --git 🚀 a/x 🚀 b/y\n@@ -1,999999 +1,999999 @@\n+truncated",
            "--- a/f\n+++ b/f\n@@ -10,2 +10,2 @@\n ctx\n-old\n+new\n@@ -2,1 +2,1 @@\n-out_of_order\n+ok\n",
            "--- a/malformed\n+++ b/malformed\n@@ - + @@\n-a\n+b\n",
        ]
        for patch in cases {
            var state = DiffState(files: FileDiff.parse(patch))
            checkState(&state)
        }

        // Deterministic fuzz-style line soup matching upstream model/tests.rs.
        let fragments = [
            "diff --git a/x b/y\n",
            "diff --git \"a/x\" \"b/y\"\n",
            "--- a/x\n",
            "+++ b/y\n",
            "--- /dev/null\n",
            "+++ /dev/null\n",
            "@@ -0,0 +1,2 @@\n",
            "@@ -1,2 +1,2 @@ fn foo()\n",
            "@@ -4294967295,3 +4294967295,3 @@\n",
            "@@ -10,0 +10,0 @@\n",
            "@@ - + @@\n",
            " context\n",
            "-removed\n",
            "+added\n",
            "\\ No newline at end of file\n",
            "Binary files a/x and b/y differ\n",
            "new file mode 100644\n",
            "deleted file mode 100644\n",
            "rename from a\n",
            "rename to b\n",
            "\n",
        ]
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(bound))
        }
        for _ in 0..<200 {
            let count = 1 + next(32)
            let patch = (0..<count).map { _ in fragments[next(fragments.count)] }.joined()
            var state = DiffState(files: FileDiff.parse(patch))
            checkState(&state)
        }
    }

    @Test("Hostile u32::MAX hunks highlight, look up side lines, and render cleanly in Unified and Split modes")
    @MainActor
    func hostileU32MaxHunksHighlightLookupAndRender() {
        let patch = """
            diff --git a/max.rs b/max.rs
            --- a/max.rs
            +++ b/max.rs
            @@ -4294967169,2 +4294967169,2 @@ fn chunk_edge()
             let edge = 1;
            -let old_edge = 2;
            +let new_edge = 3;
            @@ -4294967294,3 +4294967294,3 @@ fn crossing()
             let near = 4;
            -let prev = 5;
            +let next = 6;
             let sat = 7;
            @@ -4294967295,2 +4294967295,2 @@ fn at_max()
             let first_max = "ascii";
            -let del_max = 10;
            +let add_max = "日本語";
             日本語();
            @@ -4294967295,0 +4294967295,0 @@
            """
        let files = FileDiff.parse(patch)
        var s = DiffState(files: files)
        #expect(s.sideLine(file: 0, side: .old, line: 4_294_967_169) == "let edge = 1;")
        #expect(s.sideLine(file: 0, side: .old, line: UInt32.max) == "let prev = 5;")
        #expect(s.sideLine(file: 0, side: .new, line: UInt32.max) == "let next = 6;")
        #expect(!s.highlights(file: 0, side: .new, line: 4_294_967_169).isEmpty)
        #expect(!s.highlights(file: 0, side: .new, line: UInt32.max).isEmpty)
        Self.assertUniqueKeys(s)

        for mode in [DiffMode.unified, .split] {
            s.setMode(mode)
            Self.assertUniqueKeys(s)
            let rt = Runtime<DiffState>(state: DiffState(files: s.files, mode: mode), viewport: Vec2(640, 480)) { st, cx in
                col().wFull().hFull().child(
                    DiffView<DiffState>(key: "diff", kit: .neutral(dark: true), get: { $0 }, set: { $0 = $1 })
                        .build(state: st, cx: cx)
                )
            }
            var t = 0.0
            Self.settle(rt, time: &t, frames: 4)
            rt.update(at: t) { st, tx in
                _ = st.nextHunk(forward: true, keyPrefix: "diff", tx: &tx)
                _ = st.nextHunk(forward: false, keyPrefix: "diff", tx: &tx)
                st.scrollToLine(0, at: DiffLineRef(side: .old, line: UInt32.max), keyPrefix: "diff", tx: &tx)
                st.scrollToLine(0, at: DiffLineRef(side: .new, line: 4_294_967_000), keyPrefix: "diff", tx: &tx)
            }
            Self.settle(rt, time: &t, frames: 4)
        }
    }

    @Test("Overlapping, out-of-order, zero-length, past-EOF, and mismatched-count hunks never panic")
    @MainActor
    func hostileOverlappingOutOfOrderZeroLengthAndMismatchedHunks() throws {
        let cases = [
            """
            diff --git a/overlap.rs b/overlap.rs
            --- a/overlap.rs
            +++ b/overlap.rs
            @@ -1,4 +1,4 @@
             let alpha = "very long ascii line";
            -let beta = 2;
            +let gamma = 3;
             let delta = 4;
             let eps = 5;
            @@ -1,4 +1,4 @@
             日本語
            -removed_dup
            +added_dup
             ctx_dup
             tail_dup
            @@ -2,2 +2,2 @@
             nested_a
             nested_b
            """,
            """
            diff --git a/order.rs b/order.rs
            --- a/order.rs
            +++ b/order.rs
            @@ -200,2 +200,2 @@
             line_200
            -old_201
            +new_201
            @@ -5,2 +5,2 @@
             line_5
            -old_6
            +new_6
            @@ -10000,2 +10000,2 @@
             line_10000
            -old_10001
            +new_10001
            @@ -1,2 +1,2 @@
             line_1
            -old_2
            +new_2
            """,
            """
            diff --git a/zero.rs b/zero.rs
            --- a/zero.rs
            +++ b/zero.rs
            @@ -0,0 +0,0 @@
            """,
            """
            diff --git a/zero_mid.rs b/zero_mid.rs
            --- a/zero_mid.rs
            +++ b/zero_mid.rs
            @@ -50,0 +50,0 @@
            @@ -4294967295,0 +4294967295,0 @@
            """,
            """
            diff --git a/counts.rs b/counts.rs
            --- a/counts.rs
            +++ b/counts.rs
            @@ -1,999999 +1,999999 @@
            -only_old
            +only_new
            @@ -10,5 +10,5 @@
            @@ -20,1 +20,1 @@
            -a
            -extra_a
            +b
            +extra_b
            @@ -30,0 +30,2 @@
            -wrong_side
            +right_side
            """,
            """
            diff --git a/past_eof.rs b/past_eof.rs
            --- a/past_eof.rs
            +++ b/past_eof.rs
            @@ -1000000,2 +1000000,2 @@
             let far = 1;
            -let gone = 2;
            +let here = 3;
            """,
        ]

        for patch in cases {
            for mode in [DiffMode.unified, .split] {
                let s = DiffState(files: FileDiff.parse(patch), mode: mode)
                Self.assertUniqueKeys(s)
                let rt = Runtime<DiffState>(state: s, viewport: Vec2(640, 480)) { st, cx in
                    col().wFull().hFull().child(
                        DiffView<DiffState>(key: "diff", kit: .neutral(dark: true), get: { $0 }, set: { $0 = $1 })
                            .build(state: st, cx: cx)
                    )
                }
                var t = 0.0
                Self.settle(rt, time: &t, frames: 3)
                rt.update(at: t) { st, tx in
                    _ = st.nextHunk(forward: true, keyPrefix: "diff", tx: &tx)
                    _ = st.nextHunk(forward: false, keyPrefix: "diff", tx: &tx)
                }
                Self.settle(rt, time: &t, frames: 2)
            }
        }

        // Out-of-order hunks: sideLine finds earlier-numbered later hunks, and digits fits max line.
        let orderedState = DiffState(files: FileDiff.parse(cases[1]))
        #expect(orderedState.sideLine(file: 0, side: .old, line: 5) == "line_5")
        #expect(orderedState.sideLine(file: 0, side: .new, line: 2) == "new_2")
        #expect(orderedState.sideLine(file: 0, side: .old, line: 10000) == "line_10000")
        #expect(orderedState.digits(file: 0) >= 5)

        // Hunk past EOF on expandable file: expanding stays bounded to the real file length (2 lines).
        var past = FileDiff.fromTexts(path: "short.rs", old: "let a = 1;\nlet b = 2;\n", new: "let a = 1;\nlet b = 2;\n")
        let extra = try #require(FileDiff.parse("--- a/short.rs\n+++ b/short.rs\n@@ -4294967295,2 +4294967295,2 @@\n-old\n+new\n").first)
        past.hunks.append(contentsOf: extra.hunks)
        var st = DiffState(files: [past])
        #expect(st.hidden(file: 0, gap: 0) == 2)
        st.expand(file: 0, gapIndex: 0, direction: .all)
        Self.assertUniqueKeys(st)
        let rtPast = Runtime<DiffState>(state: st, viewport: Vec2(640, 480)) { s, cx in
            DiffView<DiffState>(key: "diff", kit: .neutral(dark: true), get: { $0 }, set: { $0 = $1 }).build(state: s, cx: cx)
        }
        var t = 0.0
        Self.settle(rtPast, time: &t, frames: 3)

        // Manually mismatched hunk counts vs lines never panic.
        var bad = FileDiff.parse("--- a/m.rs\n+++ b/m.rs\n@@ -1,2 +1,2 @@\n-old\n+new\n")
        bad[0].hunks[0].oldCount = Int(UInt32.max)
        bad[0].hunks[0].newCount = 0
        let badState = DiffState(files: bad)
        _ = badState.sideLine(file: 0, side: .old, line: 1)
        _ = badState.sideLine(file: 0, side: .old, line: UInt32.max)
        _ = badState.sideLine(file: 0, side: .new, line: 1)
        _ = badState.highlights(file: 0, side: .old, line: 1)
        _ = badState.highlights(file: 0, side: .old, line: UInt32.max)
        Self.assertUniqueKeys(badState)
    }

    // MARK: - 2. DiffOptions & ignoreEdgeWhitespace (#1946)

    @Test("DiffOptions default matches existing constructors and ignoreEdgeWhitespace trims ASCII space/tab only")
    func diffOptionsDefaultAndIgnoreEdgeWhitespace() {
        #expect(DiffOptions.default == DiffOptions())
        let old = "   keep\n  old\n"
        let new = "\tkeep\n  new\n"
        let plain = FileDiff.fromTexts(path: "a.txt", old: old, new: new)
        let withDefault = FileDiff.fromTexts(path: "a.txt", old: old, new: new, options: .default)
        #expect(plain.hunks == withDefault.hunks)
        #expect(plain.additionsCount == 2 && plain.deletionsCount == 2)

        let renamed = FileDiff.betweenWith(
            oldPath: "old.txt",
            newPath: "new.txt",
            old: old,
            new: new,
            options: DiffOptions().context(0)
        )
        #expect(renamed.status == .renamed(from: "old.txt"))
        #expect(renamed.hunks.count == 1)

        let opts = DiffOptions().ignoreEdgeWhitespace(true)
        // Leading spaces vs tab become context; real change stays a change; per-side text is kept.
        let f = FileDiff.fromTextsWith(path: "a.txt", old: old, new: new, options: opts)
        #expect(f.additionsCount == 1 && f.deletionsCount == 1)
        #expect(f.hunks[0].lines[0].kind == .context)
        #expect(f.sideTextLine(side: .old, line: 1) == "   keep")
        #expect(f.sideTextLine(side: .new, line: 1) == "\tkeep")
        #expect(f.sideTextLine(side: .old, line: 2) == "  old")
        #expect(f.sideTextLine(side: .new, line: 2) == "  new")
        #expect(f.sideTextLine(side: .old, line: 0) == nil)
        #expect(f.sideTextLine(side: .old, line: 3) == nil)

        // Trailing spaces/tabs and whitespace-only lines match.
        let trailing = FileDiff.fromTextsWith(path: "a.txt", old: "keep   \n   \nold\n", new: "keep\t \n\t\nnew\n", options: opts)
        #expect(trailing.additionsCount == 1 && trailing.deletionsCount == 1)
        #expect(trailing.hunks[0].lines[0].kind == .context)
        #expect(trailing.hunks[0].lines[1].kind == .context)
        #expect(trailing.sideTextLine(side: .old, line: 1) == "keep   ")
        #expect(trailing.sideTextLine(side: .new, line: 1) == "keep\t ")

        // Interior whitespace changes remain changes.
        let interior = FileDiff.fromTextsWith(path: "a.txt", old: "a b\n", new: "a  b\n", options: opts)
        #expect(interior.additionsCount == 1 && interior.deletionsCount == 1)
        let interiorTab = FileDiff.fromTextsWith(path: "a.txt", old: "a b\n", new: "a\tb\n", options: opts)
        #expect(interiorTab.additionsCount == 1 && interiorTab.deletionsCount == 1)

        // Non-ASCII whitespace (NBSP) is not ASCII space/tab and stays a change.
        let nbsp = FileDiff.fromTextsWith(path: "a.txt", old: "\u{00A0}keep\n", new: "keep\n", options: opts)
        #expect(nbsp.additionsCount == 1 && nbsp.deletionsCount == 1)

        // Missing final newline still differs even when edge whitespace matches.
        let eof = FileDiff.fromTextsWith(path: "a.txt", old: "   keep", new: "\tkeep\n", options: opts)
        #expect(eof.additionsCount == 1 && eof.deletionsCount == 1)
        let bothEof = FileDiff.fromTextsWith(path: "a.txt", old: "   keep", new: "\tkeep", options: opts)
        #expect(bothEof.hunks.isEmpty)

        // Empty and binary inputs, plus parsed patches returning nil for sideTextLine.
        #expect(FileDiff.fromTextsWith(path: "empty.txt", old: "", new: "", options: opts).hunks.isEmpty)
        #expect(FileDiff.fromTextsWith(path: "bin.dat", old: "a\0b", new: "c\0d", options: opts).isBinary)
        let parsed = FileDiff.parse("--- a/f.txt\n+++ b/f.txt\n@@ -1 +1 @@\n-a\n+b\n")
        #expect(parsed[0].sideTextLine(side: .old, line: 1) == nil)
        #expect(parsed[0].sideTextLine(side: .new, line: 1) == nil)
    }

    // MARK: - 3. Bounded ChunkCache (r472) & rowFrom (#2166)

    @Test("ChunkCache enforces entry and byte FIFO bounds, reuses hits, and clears on file/highlighter change")
    func chunkCacheBoundsAndEviction() throws {
        let plain = SyntaxHighlighter(id: "plain") { _, _ in [] }
        let file = FileDiff.fromTexts(path: "a.rs", old: "let a = 1;\nlet b = 2;\n", new: "let a = 1;\nlet c = 3;\n")

        func touchChunk(_ state: DiffState, _ chunk: UInt32) {
            let line = chunk * ChunkCache.chunkSize + 1
            _ = state.highlights(file: 0, side: .new, line: line)
        }

        // Entry bound (512): touching 600 chunks retains 88..599 and drops 0..87.
        var s = DiffState(files: [file])
        s.setHighlighter(plain)
        for c: UInt32 in 0..<600 {
            touchChunk(s, c)
        }
        #expect(s.highlightCache.count == ChunkCache.defaultMaxEntries)
        #expect(s.highlightCache.contains(file: 0, side: .new, chunk: 599, highlighterId: plain.id))
        #expect(s.highlightCache.contains(file: 0, side: .new, chunk: 88, highlighterId: plain.id))
        #expect(!s.highlightCache.contains(file: 0, side: .new, chunk: 87, highlighterId: plain.id))

        // Byte bound: keep only chunks within budget, while retaining newest even alone over bound.
        var sb = DiffState(files: [file])
        sb.setHighlighter(plain)
        touchChunk(sb, 0)
        let one = sb.highlightCache.bytes
        #expect(one > 0)
        sb.highlightCache.setLimits(maxEntries: 512, maxBytes: one * 3)
        for c: UInt32 in 0..<10 {
            touchChunk(sb, c)
        }
        #expect(sb.highlightCache.count == 3)
        #expect(sb.highlightCache.bytes <= one * 3)
        #expect(sb.highlightCache.contains(file: 0, side: .new, chunk: 9, highlighterId: plain.id))

        sb.highlightCache.setLimits(maxEntries: 512, maxBytes: 1)
        touchChunk(sb, 0)
        touchChunk(sb, 1)
        #expect(sb.highlightCache.count == 1)
        #expect(sb.highlightCache.contains(file: 0, side: .new, chunk: 1, highlighterId: plain.id))

        // Hit reuse (reference identity) and clearing on setHighlighter / setFiles.
        var sh = DiffState(files: [file])
        sh.setHighlighter(plain)
        touchChunk(sh, 0)
        let first = try #require(sh.highlightCache.cachedChunk(file: 0, side: .new, chunk: 0, highlighterId: plain.id))
        touchChunk(sh, 0)
        let second = try #require(sh.highlightCache.cachedChunk(file: 0, side: .new, chunk: 0, highlighterId: plain.id))
        #expect(first === second)
        #expect(sh.highlightCache.count == 1)

        sh.setHighlighter(SyntaxHighlighter(id: "plain-2") { _, _ in [] })
        #expect(sh.highlightCache.count == 0)
        touchChunk(sh, 0)
        #expect(sh.highlightCache.count == 1)
        sh.setFiles([FileDiff.fromTexts(path: "b.txt", old: "a\n", new: "b\n")])
        #expect(sh.highlightCache.count == 0 && sh.highlightCache.bytes == 0)
    }

    @Test("DiffState.rowFrom follows custom lineHeight and falls back to 20pt on 0")
    func rowFromFollowsLineHeight() {
        let old = Self.numbered(30)
        let new = (1...30).map { "new \($0)\n" }.joined()
        let s = DiffState(files: [FileDiff.fromTexts(path: "a.txt", old: old, new: new)])
        #expect(s.allRowKeys.count == 61)
        #expect(s.rowFrom(1, dy: 200) == 11)
        s.setLineHeight(28)
        #expect(s.rowFrom(1, dy: 280) == 11)
        #expect(s.rowFrom(11, dy: -280) == 1)
        s.setLineHeight(0)
        #expect(s.rowFrom(1, dy: 200) == 11)
    }

    // MARK: - 4. Empty File Note (#1931) & A11y Heading Position (diff.json)

    @Test("Parsed added/deleted empty files show 'Empty file' with role 'note' and heading rows omit positionInSet")
    @MainActor
    func parsedEmptyFileShowsEmptyFileNoteAndA11yHeadingOmitsPosition() throws {
        let patch = """
            diff --git a/empty.txt b/empty.txt
            new file mode 100644
            index 0000000..e69de29
            diff --git a/gone.txt b/gone.txt
            deleted file mode 100644
            index e69de29..0000000
            diff --git a/run.sh b/run.sh
            old mode 100644
            new mode 100755
            """
        let rt = Runtime<DiffState>(state: DiffState(files: FileDiff.parse(patch)), viewport: Vec2(800, 600)) { st, cx in
            col().wFull().hFull().child(
                DiffView<DiffState>(key: "diff", kit: .neutral(dark: true), get: { $0 }, set: { $0 = $1 })
                    .build(state: st, cx: cx)
            )
        }
        var t = 0.0
        Self.settle(rt, time: &t, frames: 6)

        func noteLabel(_ key: String) throws -> String {
            let e = try #require(rt.element(byKey: key))
            return e.label ?? ""
        }
        #expect(try noteLabel("diff-empty") == "Empty file")
        #expect(try noteLabel("diff-f1-empty") == "Empty file")
        #expect(try noteLabel("diff-f2-empty") == "File mode changed")

        // A11y golden diff.json: heading row omits positionInSet, while listItem rows carry it.
        func findNode(_ node: AccessibilityNode, id: String) -> AccessibilityNode? {
            if node.id == id { return node }
            for child in node.children {
                if let hit = findNode(child, id: id) { return hit }
            }
            return nil
        }

        let file = FileDiff.fromTexts(path: "src/main.rs", old: "fn main() {\n    old();\n}\n", new: "fn main() {\n    new();\n}\n")
        let rt2 = Runtime<DiffState>(state: DiffState(files: [file]), viewport: Vec2(800, 400)) { st, cx in
            col().wFull().hFull().child(
                DiffView<DiffState>(key: "g", kit: .neutral(dark: true), get: { $0 }, set: { $0 = $1 })
                    .build(state: st, cx: cx)
            )
        }
        Self.settle(rt2, time: &t, frames: 6)
        let snap = rt2.accessibilitySnapshot()
        let heading = try #require(findNode(snap, id: "g-header"))
        #expect(heading.role == .heading)
        #expect(heading.positionInSet == nil)
        let lineRow = try #require(findNode(snap, id: "g-row-0"))
        #expect(lineRow.role == .listItem)
        #expect(lineRow.positionInSet != nil)
    }

    // MARK: - 5. DiffView.codeFont (#2166)

    @Test("DiffView.codeFont sets code row heights and centers comment buttons in Unified and Split modes")
    @MainActor
    func codeFontSetsRowHeightInUnifiedAndSplit() throws {
        struct App {
            var diff: DiffState
            var font: TextStyle?
        }

        func measureRowHeight(mode: DiffMode, font: TextStyle?) -> (rowH: Float, plusOffsetY: Float)? {
            let file = FileDiff.fromTexts(path: "a.rs", old: "a\nb\nc\n", new: "a\nx\nc\n")
            let diff = DiffState(files: [file], mode: mode)
            let rt = Runtime(state: App(diff: diff, font: font), viewport: Vec2(800, 400), pixelScale: 2) { s, cx in
                var view = DiffView<App>(key: "diff", kit: .neutral(dark: true), state: \.diff)
                    .onComment { _, _, _ in }
                if let custom = s.font {
                    view = view.codeFont(custom)
                }
                return col().wFull().hFull().child(view.build(state: s, cx: cx))
            }
            var t = 0.0
            Self.settle(rt, time: &t, frames: 8)
            guard let row = rt.element(byKey: "diff-df0.c1") else { return nil }
            let plusKey = mode == .unified ? "diff-n-0-plus" : "diff-co-0-plus"
            guard let plus = rt.element(byKey: plusKey) else { return nil }
            return (row.rect[3], plus.rect[1] - row.rect[1])
        }

        let mono = Kit.neutral(dark: true).ty.mono
        for mode in [DiffMode.unified, .split] {
            let def = try #require(measureRowHeight(mode: mode, font: nil))
            #expect(abs(def.rowH - 20.0) < 0.5)

            var tall = mono
            tall.size = 12
            tall.lineHeight = 28
            let tallM = try #require(measureRowHeight(mode: mode, font: tall))
            #expect(abs(tallM.rowH - 28.0) < 0.5)
            #expect(abs(tallM.plusOffsetY - 6.0) < 0.5)

            var autoZero = mono
            autoZero.size = 16
            autoZero.lineHeight = 0
            let autoZeroM = try #require(measureRowHeight(mode: mode, font: autoZero))
            #expect(abs(autoZeroM.rowH - 20.0) < 0.5)

            var autoNil = mono
            autoNil.size = 16
            autoNil.lineHeight = nil
            let autoNilM = try #require(measureRowHeight(mode: mode, font: autoNil))
            #expect(abs(autoNilM.rowH - 20.0) < 0.5)
        }
    }

    // MARK: - 6. DiffView.fileHeader, syntaxTheme, & ignoreEdgeWhitespace Split (#1946)

    @Test("DiffView.fileHeader replaces built-in header in list and sticky overlay and toggles collapse")
    @MainActor
    func fileHeaderReplacesBuiltInInListAndStickyOverlay() throws {
        struct App {
            var diff: DiffState
            var customHeader: Bool = true
            var headerClicks: Int = 0
        }

        let wide = String(repeating: "x", count: 220)
        let old = (1...35).map { "let line_\($0) = \"\(wide)\";\n" }.joined()
        let new = old
            .replacingOccurrences(of: "let line_2 =", with: "let changed_2 =")
            .replacingOccurrences(of: "let line_30 =", with: "let changed_30 =")
        let files = [
            FileDiff.fromTexts(path: "src/first.rs", old: old, new: new),
            FileDiff.fromTexts(path: "src/second.rs", old: "a\n", new: "b\n"),
        ]

        let rt = Runtime(state: App(diff: DiffState(files: files)), viewport: Vec2(600, 320), pixelScale: 2) { s, cx in
            var view = DiffView<App>(key: "diff", kit: .neutral(dark: true), state: \.diff)
            if s.customHeader {
                view = view.fileHeader { state, f, collapsed in
                    let path = state.diff.files[f].path
                    let marker = collapsed ? "closed" : "open"
                    return row()
                        .key("custom-header-\(f)")
                        .wFull()
                        .hFull()
                        .px(10)
                        .gap(8)
                        .itemsCenter()
                        .role(.button)
                        .label("Toggle \(path)")
                        .expanded(!collapsed)
                        .onClick { st, _ in
                            st.headerClicks += 1
                            st.diff.setCollapsed(file: f, !collapsed)
                        }
                        .child(text("\(path) [\(marker)]").key("title"))
                }
            }
            return col().wFull().hFull().child(view.build(state: s, cx: cx))
        }
        var t = 0.0
        Self.settle(rt, time: &t, frames: 12)

        // Built-in toggle is gone; custom header fills 44pt height and viewport width inside border.
        #expect(rt.element(byKey: "diff-fold") == nil)
        let header = try #require(rt.element(byKey: "diff-header"))
        #expect(header.role == .heading)
        #expect(abs(header.rect[3] - 44.0) < 0.5)
        #expect(abs(header.rect[2] - 598.0) < 2.5)
        let custom = try #require(rt.element(byKey: "custom-header-0"))
        #expect(abs(custom.rect[2] - header.rect[2]) < 1.0)
        #expect(Self.findBySuffix(rt, "custom-header-0/title")?.text == "src/first.rs [open]")

        // Horizontal scroll keeps custom header pinned near x = 0 (inside 1pt border).
        rt.wheel(WheelEvent(dx: -240, dy: 0), at: Vec2(300, 160), now: t)
        Self.settle(rt, time: &t, frames: 20)
        let pinned = try #require(rt.element(byKey: "diff-header"))
        #expect(pinned.rect[0] <= 1.5 && abs(pinned.rect[2] - header.rect[2]) < 1.0)

        // Scroll down past file 0's header: sticky overlay uses custom header at top.
        for _ in 0..<8 {
            rt.wheel(WheelEvent(dx: 0, dy: -40), at: Vec2(300, 160), now: t)
            t += 1.0 / 60.0
            _ = rt.frame(at: t)
        }
        Self.settle(rt, time: &t, frames: 20)
        let sticky = try #require(rt.element(byKey: "diff-header"))
        #expect(sticky.rect[1] <= 1.5 && abs(sticky.rect[3] - 44.0) < 0.5)
        #expect(Self.findBySuffix(rt, "custom-header-0/title")?.text == "src/first.rs [open]")

        // Clicking sticky custom header toggles collapse via DiffState.setCollapsed.
        let stickyCustom = try #require(rt.element(byKey: "custom-header-0"))
        Self.pressElement(rt, stickyCustom, time: &t)
        #expect(rt.state.headerClicks == 1)
        #expect(rt.state.diff.collapsed(file: 0))
        #expect(Self.findBySuffix(rt, "custom-header-0/title")?.text == "src/first.rs [closed]")
        #expect(rt.element(byKey: "diff-df0.o2") == nil)

        // Clicking again expands file 0 back.
        let collapsedCustom = try #require(rt.element(byKey: "custom-header-0"))
        Self.pressElement(rt, collapsedCustom, time: &t)
        #expect(rt.state.headerClicks == 2)
        #expect(!rt.state.diff.collapsed(file: 0))
        #expect(Self.findBySuffix(rt, "custom-header-0/title")?.text == "src/first.rs [open]")

        // Turning customHeader off restores built-in header without mutating DiffState.
        rt.update(at: t) { s, _ in s.customHeader = false }
        Self.settle(rt, time: &t, frames: 8)
        #expect(rt.element(byKey: "diff-fold") != nil)
        #expect(rt.element(byKey: "custom-header-0") == nil)

        // Empty diff with custom fileHeader builds cleanly.
        rt.update(at: t) { s, _ in
            s.diff = DiffState(files: [])
            s.customHeader = true
        }
        Self.settle(rt, time: &t, frames: 6)
        #expect(rt.element(byKey: "diff-header") == nil)
    }

    @Test("DiffView.syntaxTheme overrides token colors and invalidates memoized rows live")
    @MainActor
    func syntaxThemeOverridesTokenColorsAndInvalidatesRowMemos() {
        struct App {
            var diff: DiffState
            var theme: SyntaxTheme?
        }

        let old = "fn main() {\n    let value = 1;\n}\n"
        let new = "fn main() {\n    let value = 2;\n}\n"
        let magenta = Color(r: 0.91, g: 0.13, b: 0.57, a: 1.0)
        let lime = Color(r: 0.17, g: 0.89, b: 0.23, a: 1.0)
        let themeA = SyntaxTheme.neutral(dark: true).with(.keyword, magenta)
        let themeB = SyntaxTheme.neutral(dark: true).with(.keyword, lime)

        let rt = Runtime(
            state: App(diff: DiffState(files: [FileDiff.fromTexts(path: "main.rs", old: old, new: new)]), theme: nil),
            viewport: Vec2(800, 300),
            pixelScale: 2
        ) { s, cx in
            var view = DiffView<App>(key: "diff", kit: .neutral(dark: true), state: \.diff)
            if let theme = s.theme {
                view = view.syntaxTheme(theme)
            }
            return col().wFull().hFull().child(view.build(state: s, cx: cx))
        }
        rt.setSrgbBlend(false)
        var t = 0.0
        Self.settle(rt, time: &t, frames: 6)

        #expect(!Self.hasInstanceColor(rt, color: magenta, at: t))
        #expect(!Self.hasInstanceColor(rt, color: lime, at: t))

        // Live switch to theme A without mutating DiffState.
        rt.update(at: t) { s, _ in s.theme = themeA }
        Self.settle(rt, time: &t, frames: 6)
        #expect(Self.hasInstanceColor(rt, color: magenta, at: t))
        #expect(!Self.hasInstanceColor(rt, color: lime, at: t))

        // Live switch to theme B without mutating DiffState.
        rt.update(at: t) { s, _ in s.theme = themeB }
        Self.settle(rt, time: &t, frames: 6)
        #expect(!Self.hasInstanceColor(rt, color: magenta, at: t))
        #expect(Self.hasInstanceColor(rt, color: lime, at: t))

        // Clear back to kit default theme.
        rt.update(at: t) { s, _ in s.theme = nil }
        Self.settle(rt, time: &t, frames: 6)
        #expect(!Self.hasInstanceColor(rt, color: lime, at: t))
    }

    @Test("ignoreEdgeWhitespace split renders, labels, selects, and copies per-side text")
    @MainActor
    func ignoreEdgeWhitespaceSplitRendersSelectsAndCopiesPerSide() throws {
        let old = "   keep\n  old\n   after\n  gap1\n    gap_ws\n  gap3\n   tail\n  end_old\n"
        let new = "\tkeep\n  new\n\tafter\n  gap1\n\tgap_ws\n  gap3\n\ttail\n  end_new\n"
        let opts = DiffOptions().context(1).ignoreEdgeWhitespace(true)
        let file = FileDiff.fromTextsWith(path: "a.txt", old: old, new: new, options: opts)
        #expect(file.additionsCount == 2 && file.deletionsCount == 2)

        var state = DiffState(files: [file], mode: .split)
        state.expand(file: 0, gapIndex: 1, direction: .all)

        let rt = Runtime<DiffState>(state: state, viewport: Vec2(900, 500), pixelScale: 2) { s, cx in
            col().wFull().hFull().child(
                DiffView<DiffState>(key: "diff", kit: .neutral(dark: true), get: { $0 }, set: { $0 = $1 })
                    .build(state: s, cx: cx)
            )
        }
        var t = 0.0
        Self.settle(rt, time: &t, frames: 8)

        func rowCodeText(rowKey: String, side: DiffSide) throws -> ElementInfo {
            let rowEl = try #require(rt.element(byKey: rowKey))
            let prefix = side == .old ? "diff-ccode-o-" : "diff-ccode-n-"
            return try #require(rt.elements().first {
                !$0.exiting && $0.path.hasPrefix(rowEl.path + "/")
                    && $0.key?.hasPrefix(prefix) == true && $0.key?.hasSuffix("-text") == true
            })
        }

        // Hunk context line 1: old has 3 spaces, new has tab (expanded display with uncopied pad).
        let old1 = try rowCodeText(rowKey: "diff-df0.c1", side: .old)
        let new1 = try rowCodeText(rowKey: "diff-df0.c1", side: .new)
        #expect(old1.text == "   keep")
        #expect(new1.text == "\t   keep")

        let row1El = try #require(rt.element(byKey: "diff-df0.c1"))
        let listItems1 = rt.elements().filter { !$0.exiting && $0.path.hasPrefix(row1El.path + "/") && $0.role == .listItem }
        #expect(listItems1.contains { $0.label == "unchanged line 1:    keep" })
        #expect(listItems1.contains { $0.label == "unchanged line 1: \tkeep" })

        // Expanded gap context line 5 also preserves per-side text.
        #expect(try rowCodeText(rowKey: "diff-df0.c5", side: .old).text == "    gap_ws")
        #expect(try rowCodeText(rowKey: "diff-df0.c5", side: .new).text == "\t   gap_ws")

        // Gutter line selection copies each side's original text.
        rt.update(at: t) { s, _ in
            s.setSelection(DiffLineRange(file: 0, start: DiffLineRef(side: .old, line: 1), end: DiffLineRef(side: .old, line: 2)))
        }
        #expect(rt.state.selectedText() == "   keep\n  old")
        rt.update(at: t) { s, _ in
            s.setSelection(DiffLineRange(file: 0, start: DiffLineRef(side: .new, line: 1), end: DiffLineRef(side: .new, line: 2)))
        }
        #expect(rt.state.selectedText() == "\tkeep\n  new")
        rt.update(at: t) { s, _ in s.setSelection(nil) }
        Self.settle(rt, time: &t, frames: 6)

        // Drag-selecting and mod+c copying on each split half copies that side's original indentation.
        let copyChord = try Chord.parse("mod+c")
        for (side, expected) in [(DiffSide.old, "   keep"), (DiffSide.new, "\tkeep")] {
            let cell = try rowCodeText(rowKey: "diff-df0.c1", side: side)
            let x0 = cell.rect[0] + 1.0
            let y = cell.rect[1] + 10.0
            let x1 = cell.rect[0] + 200.0
            rt.pointerMove(to: Vec2(x0, y), at: t)
            t += 1.0 / 60.0; _ = rt.frame(at: t)
            rt.pointerDown(at: Vec2(x0, y), at: t)
            t += 1.0 / 60.0; _ = rt.frame(at: t)
            for step in 1...8 {
                let frac = Float(step) / 8.0
                rt.pointerMove(to: Vec2(x0 + (x1 - x0) * frac, y), at: t)
                t += 1.0 / 60.0; _ = rt.frame(at: t)
            }
            rt.pointerUp(at: Vec2(x1, y), at: t)
            t += 1.0 / 60.0; _ = rt.frame(at: t)
            #expect(rt.selectedText() == expected)
            let handled = rt.keyDown(KeyEvent(key: copyChord.key, mods: copyChord.mods), at: t)
            #expect(handled)
            #expect(rt.clipboard.text == expected)
        }
    }

    // MARK: - 7. DiffView.labels & commentFilter (#1914)

    private enum TestLocale: Equatable {
        case englishDefault
        case french
        case german
        case blankFallback
    }

    private enum TestFilterMode: Equatable {
        case none
        case newOnly
        case oldOnly
        case file1FromLine3
        case rejectAll
    }

    private static func frenchLabel(_ label: DiffLabel) -> String? {
        switch label {
        case .list: "FR:Liste"
        case .line(let kind, let number, let text): "FR:\(kind):\(number):\(text)"
        case .commentLine: "FR:Commenter"
        case .noNewlineAtEndOfFile: "FR:PasDeFinDeLigne"
        case .unchangedLines(let n): "FR:Inchangees(\(n))"
        case .unmodifiedLines(let n): "FR:NonModifiees(\(n))"
        case .unchangedLinesBefore(let count, let header): "FR:Avant(\(count)):\(header)"
        case .showHiddenLines(let n): "FR:MontrerCachees(\(n))"
        case .showMoreLinesAbove(let n): "FR:MontrerHaut(\(n))"
        case .showMoreLinesBelow(let n): "FR:MontrerBas(\(n))"
        case .showAllLines(let n): "FR:ToutMontrer(\(n))"
        case .expandFile: "FR:Deplier"
        case .collapseFile: "FR:Replier"
        case .fileStatus(let status): "FR:Statut(\(status))"
        case .fileSummary(let path, let renamedFrom, let additions, let deletions):
            if let from = renamedFrom {
                "FR:Resume(\(path)<-\(from),+\(additions),-\(deletions))"
            } else {
                "FR:Resume(\(path),+\(additions),-\(deletions))"
            }
        case .binaryFile: "FR:Binaire"
        case .movedWithoutChanges: "FR:Deplace"
        case .modeChanged: "FR:Mode"
        case .emptyFile: "FR:Vide"
        case .noChanges: "FR:AucunChangement"
        }
    }

    private static func germanLabel(_ label: DiffLabel) -> String? {
        switch label {
        case .list: "DE:Liste"
        case .line(let kind, let number, let text): "DE:\(kind):\(number):\(text)"
        case .commentLine: "DE:Kommentieren"
        case .noNewlineAtEndOfFile: "DE:KeinZeilenumbruch"
        case .unchangedLines(let n): "DE:Unveraendert(\(n))"
        case .unmodifiedLines(let n): "DE:Unmodifiziert(\(n))"
        case .unchangedLinesBefore(let count, let header): "DE:Vor(\(count)):\(header)"
        case .showHiddenLines(let n): "DE:Versteckt(\(n))"
        case .showMoreLinesAbove(let n): "DE:Oben(\(n))"
        case .showMoreLinesBelow(let n): "DE:Unten(\(n))"
        case .showAllLines(let n): "DE:Alle(\(n))"
        case .expandFile: "DE:Aufklappen"
        case .collapseFile: "DE:Zuklappen"
        case .fileStatus(let status): "DE:Status(\(status))"
        case .fileSummary(let path, let renamedFrom, let additions, let deletions):
            if let from = renamedFrom {
                "DE:Summary(\(path)<-\(from),+\(additions),-\(deletions))"
            } else {
                "DE:Summary(\(path),+\(additions),-\(deletions))"
            }
        case .binaryFile: "DE:Binaer"
        case .movedWithoutChanges: "DE:Verschoben"
        case .modeChanged: "DE:Modus"
        case .emptyFile: "DE:Leer"
        case .noChanges: "DE:KeineAenderungen"
        }
    }

    @Test("DiffView.labels localizes all 20 variants and invalidates memoized rows live")
    @MainActor
    func diffLabelsCoverEveryVariantAndInvalidateMemoOnLocaleSwitch() {
        struct App {
            var diff: DiffState
            var foldRow: DiffFoldRow = .summary
            var locale: TestLocale = .french
        }

        let gapLong = (2...37).map { "mid \($0)\n" }.joined()
        let tail = (39...46).map { "tail \($0)\n" }.joined()
        let old = "old_first\n\(gapLong)old_mid\n\(tail)eof_old"
        let new = "new_first\n\(gapLong)new_mid\n\(tail)eof_new"
        var files = [FileDiff.fromTexts(path: "main.rs", old: old, new: new)]
        let patch = """
            diff --git a/img.png b/img.png
            Binary files a/img.png and b/img.png differ
            diff --git a/old.rs b/moved.rs
            similarity index 100%
            rename from old.rs
            rename to moved.rs
            diff --git a/run.sh b/run.sh
            old mode 100644
            new mode 100755
            diff --git a/src.rs b/copied.rs
            similarity index 100%
            copy from src.rs
            copy to copied.rs
            """
        files.append(contentsOf: FileDiff.parse(patch))
        files.append(FileDiff.betweenWith(oldPath: nil, newPath: "empty_new.txt", old: "", new: "", options: .default))
        files.append(FileDiff.betweenWith(oldPath: "empty_del.txt", newPath: nil, old: "", new: "", options: .default))
        files.append(FileDiff.fromTexts(path: "same.txt", old: "equal\n", new: "equal\n"))

        let rt = Runtime(state: App(diff: DiffState(files: files)), viewport: Vec2(900, 2400), pixelScale: 2) { s, cx in
            var view = DiffView<App>(key: "diff", kit: .neutral(dark: true), state: \.diff)
                .foldRow(s.foldRow)
                .onComment { _, _, _ in }
            switch s.locale {
            case .englishDefault: break
            case .french: view = view.labels(Self.frenchLabel)
            case .german: view = view.labels(Self.germanLabel)
            case .blankFallback: break
            }
            return col().wFull().hFull().child(view.build(state: s, cx: cx))
        }
        var t = 0.0
        Self.settle(rt, time: &t, frames: 10)

        func hasLabel(_ els: [ElementInfo], role: ElementRole, _ text: String) -> Bool {
            els.contains { !$0.exiting && $0.role == role && $0.label == text }
        }
        func hasNoteLabel(_ els: [ElementInfo], _ text: String) -> Bool {
            els.contains { !$0.exiting && ($0.key?.hasSuffix("-empty") == true || $0.key?.hasSuffix("-binary") == true) && $0.label == text }
        }
        func hasText(_ els: [ElementInfo], _ value: String) -> Bool {
            els.contains { !$0.exiting && $0.text == value }
        }

        let frEls = rt.elements()
        #expect(hasLabel(frEls, role: .list, "FR:Liste"))
        #expect(hasLabel(frEls, role: .heading, "FR:Resume(main.rs,+3,-3)"))
        #expect(hasLabel(frEls, role: .button, "FR:Replier"))
        #expect(hasLabel(frEls, role: .listItem, "FR:deletion:1:old_first"))
        #expect(hasLabel(frEls, role: .listItem, "FR:addition:1:new_first"))
        #expect(hasLabel(frEls, role: .listItem, "FR:context:2:mid 2"))
        #expect(hasLabel(frEls, role: .button, "FR:Commenter"))
        #expect(hasText(frEls, "FR:PasDeFinDeLigne"))

        // Summary fold rows: long gap (>20) and short gap (<=20).
        #expect(hasText(frEls, "FR:Inchangees(30)"))
        #expect(hasLabel(frEls, role: .button, "FR:MontrerBas(20)"))
        #expect(hasLabel(frEls, role: .button, "FR:MontrerHaut(20)"))
        #expect(hasLabel(frEls, role: .button, "FR:ToutMontrer(30)"))
        #expect(frEls.contains { !$0.exiting && $0.role == .group && ($0.label?.hasPrefix("FR:Avant(30):@@ ") == true) })
        #expect(hasText(frEls, "FR:Inchangees(2)"))
        #expect(hasLabel(frEls, role: .button, "FR:MontrerCachees(2)"))

        // Notes & statuses (Modified renders no status badge).
        #expect(hasNoteLabel(frEls, "FR:Binaire"))
        #expect(hasText(frEls, "FR:Binaire"))
        #expect(hasNoteLabel(frEls, "FR:Deplace"))
        #expect(hasNoteLabel(frEls, "FR:Mode"))
        #expect(hasNoteLabel(frEls, "FR:Vide"))
        #expect(hasNoteLabel(frEls, "FR:AucunChangement"))
        #expect(hasText(frEls, "FR:Statut(renamed(from: \"old.rs\"))"))
        #expect(hasText(frEls, "FR:Statut(added)"))
        #expect(hasText(frEls, "FR:Statut(deleted)"))
        #expect(hasText(frEls, "FR:Statut(copied)"))
        #expect(!hasText(frEls, "FR:Statut(modified)"))
        #expect(hasLabel(frEls, role: .heading, "FR:Resume(moved.rs<-old.rs,+0,-0)"))

        // Live switch to German without mutating DiffState.
        rt.update(at: t) { s, _ in s.locale = .german }
        Self.settle(rt, time: &t, frames: 8)
        let deEls = rt.elements()
        #expect(hasLabel(deEls, role: .list, "DE:Liste"))
        #expect(hasLabel(deEls, role: .listItem, "DE:addition:1:new_first"))
        #expect(hasLabel(deEls, role: .button, "DE:Kommentieren"))
        #expect(hasText(deEls, "DE:KeinZeilenumbruch"))
        #expect(hasText(deEls, "DE:Unveraendert(30)"))
        #expect(hasLabel(deEls, role: .button, "DE:Alle(30)"))
        #expect(hasNoteLabel(deEls, "DE:Binaer"))
        #expect(hasNoteLabel(deEls, "DE:KeineAenderungen"))
        #expect(!deEls.contains { !$0.exiting && ($0.label?.hasPrefix("FR:") == true) })

        // LineInfo fold row uses unmodifiedLines + showMore/showHidden.
        rt.update(at: t) { s, _ in s.foldRow = .lineInfo }
        Self.settle(rt, time: &t, frames: 8)
        let liEls = rt.elements()
        #expect(hasText(liEls, "DE:Unmodifiziert(30)"))
        #expect(hasLabel(liEls, role: .group, "DE:Unmodifiziert(30)"))
        #expect(hasLabel(liEls, role: .button, "DE:Oben(20)"))
        #expect(hasLabel(liEls, role: .button, "DE:Unten(20)"))
        #expect(hasLabel(liEls, role: .button, "DE:Versteckt(2)"))

        // Switch back to default English without mutating DiffState.
        rt.update(at: t) { s, _ in s.locale = .englishDefault }
        Self.settle(rt, time: &t, frames: 8)
        let enEls = rt.elements()
        #expect(hasLabel(enEls, role: .list, "Diff"))
        #expect(hasLabel(enEls, role: .listItem, "added line 1: new_first"))
        #expect(hasLabel(enEls, role: .button, "Comment on this line"))
        #expect(hasText(enEls, "No newline at end of file"))
        #expect(hasText(enEls, "30 unmodified lines"))
        #expect(hasNoteLabel(enEls, "Binary file not shown"))
        #expect(hasNoteLabel(enEls, "No changes"))
    }

    @Test("Partial/blank labels fall back to English, singular fold counts work, and empty diff builds cleanly")
    @MainActor
    func partialAndBlankLabelsFallBackToEnglishAndSingularFoldCounts() throws {
        // 1. Blank/whitespace/nil fallback including ExpandFile/CollapseFile toggle.
        let rt = Runtime<DiffState>(
            state: DiffState(files: [FileDiff.fromTexts(path: "a.txt", old: "old\n", new: "new\n")]),
            viewport: Vec2(800, 400),
            pixelScale: 2
        ) { s, cx in
            col().wFull().hFull().child(
                DiffView<DiffState>(key: "diff", kit: .neutral(dark: true), get: { $0 }, set: { $0 = $1 })
                    .labels { label in
                        switch label {
                        case .commentLine: "Custom action"
                        case .expandFile: "   "
                        case .collapseFile: ""
                        default: nil
                        }
                    }
                    .onComment { _, _, _ in }
                    .build(state: s, cx: cx)
            )
        }
        var t = 0.0
        Self.settle(rt, time: &t, frames: 8)
        let els = rt.elements()
        #expect(els.contains { !$0.exiting && $0.role == .button && $0.label == "Custom action" })
        #expect(els.contains { !$0.exiting && $0.role == .list && $0.label == "Diff" })
        #expect(els.contains { !$0.exiting && $0.role == .button && $0.label == "Collapse file" })

        let toggle = try #require(rt.element(byKey: "diff-fold"))
        Self.pressElement(rt, toggle, time: &t)
        #expect(rt.elements().contains { !$0.exiting && $0.role == .button && $0.label == "Expand file" })

        // 2. Empty diff with custom labels and commentFilter builds cleanly.
        let rtEmpty = Runtime<DiffState>(state: DiffState(files: []), viewport: Vec2(600, 300), pixelScale: 2) { s, cx in
            col().wFull().hFull().child(
                DiffView<DiffState>(key: "diff", kit: .neutral(dark: true), get: { $0 }, set: { $0 = $1 })
                    .labels(Self.frenchLabel)
                    .onComment { _, _, _ in }
                    .commentFilter { _, at in at.side == .new }
                    .build(state: s, cx: cx)
            )
        }
        Self.settle(rtEmpty, time: &t, frames: 6)
        let emptyEls = rtEmpty.elements()
        #expect(emptyEls.contains { !$0.exiting && $0.role == .list && $0.label == "FR:Liste" })
        #expect(!emptyEls.contains { !$0.exiting && $0.role == .listItem })

        // 3. Singular fold counts: 1 unchanged line / 1 unmodified line.
        struct FoldHost {
            var diff: DiffState
            var foldRow: DiffFoldRow = .summary
        }
        let oneFile = FileDiff.fromTexts(path: "one.txt", old: "old\nl2\nl3\nl4\nl5\n", new: "new\nl2\nl3\nl4\nl5\n")
        let rtOne = Runtime(state: FoldHost(diff: DiffState(files: [oneFile])), viewport: Vec2(800, 400), pixelScale: 2) { s, cx in
            col().wFull().hFull().child(
                DiffView<FoldHost>(key: "diff", kit: .neutral(dark: true), state: \.diff)
                    .foldRow(s.foldRow)
                    .build(state: s, cx: cx)
            )
        }
        Self.settle(rtOne, time: &t, frames: 6)
        let sumEls = rtOne.elements()
        #expect(sumEls.contains { !$0.exiting && $0.text == "1 unchanged line" })
        #expect(sumEls.contains { !$0.exiting && $0.role == .group && $0.label == "1 unchanged line" })

        rtOne.update(at: t) { s, _ in s.foldRow = .lineInfo }
        Self.settle(rtOne, time: &t, frames: 6)
        let infoEls = rtOne.elements()
        #expect(infoEls.contains { !$0.exiting && $0.text == "1 unmodified line" })
        #expect(infoEls.contains { !$0.exiting && $0.role == .group && $0.label == "1 unmodified line" })
    }

    @Test("DiffView.commentFilter restricts plus buttons in Unified & Split, supports per-file predicates, and stays liveOnly clean")
    @MainActor
    func commentFilterRestrictsPlusInUnifiedAndSplitAndLiveOnlyClean() throws {
        struct App {
            var diff: DiffState
            var hasComment: Bool = true
            var filter: TestFilterMode = .none
            var comments: [DiffLineRange] = []
        }

        let old = "ctx1\nold2a\nold2b\nctx3\n"
        let new = "ctx1\nnew2\nctx3\n"
        let rt = Runtime(
            state: App(diff: DiffState(files: [FileDiff.fromTexts(path: "a.txt", old: old, new: new)])),
            viewport: Vec2(800, 500),
            pixelScale: 2
        ) { s, cx in
            var view = DiffView<App>(key: "diff", kit: .neutral(dark: true), state: \.diff)
            if s.hasComment {
                view = view.onComment { st, range, _ in st.comments.append(range) }
            }
            switch s.filter {
            case .none: break
            case .newOnly: view = view.commentFilter { _, at in at.side == .new }
            case .oldOnly: view = view.commentFilter { _, at in at.side == .old }
            case .file1FromLine3: view = view.commentFilter { f, at in f == 1 && at.line >= 3 }
            case .rejectAll: view = view.commentFilter { _, _ in false }
            }
            return col().wFull().hFull().child(view.build(state: s, cx: cx))
        }
        var t = 0.0
        Self.settle(rt, time: &t, frames: 8)

        func plusInRow(_ rowKey: String, keyContains: String? = nil) -> ElementInfo? {
            guard let rowEl = rt.element(byKey: rowKey) else { return nil }
            return rt.elements().first {
                guard !$0.exiting, $0.path.hasPrefix(rowEl.path + "/"), let key = $0.key, key.hasSuffix("-plus") else {
                    return false
                }
                return keyContains.map { key.contains($0) } ?? true
            }
        }

        // Default (no filter): unified shows + on removed, added, and context lines.
        let o2Plus = try #require(plusInRow("diff-df0.o2"))
        #expect(plusInRow("diff-df0.n2") != nil)
        #expect(plusInRow("diff-df0.c4") != nil)
        Self.pressElement(rt, o2Plus, time: &t)
        #expect(rt.state.comments.last == DiffLineRange.line(DiffLineRef(side: .old, line: 2), file: 0))

        // Live switch to NewOnly without mutating DiffState.
        rt.update(at: t) { s, _ in s.filter = .newOnly }
        Self.settle(rt, time: &t, frames: 6)
        #expect(plusInRow("diff-df0.o2") == nil)
        #expect(plusInRow("diff-df0.o3") == nil)
        let n2Plus = try #require(plusInRow("diff-df0.n2"))
        let c4NewPlus = try #require(plusInRow("diff-df0.c4"))
        Self.pressElement(rt, n2Plus, time: &t)
        #expect(rt.state.comments.last == DiffLineRange.line(DiffLineRef(side: .new, line: 2), file: 0))
        Self.pressElement(rt, c4NewPlus, time: &t)
        #expect(rt.state.comments.last == DiffLineRange.line(DiffLineRef(side: .new, line: 3), file: 0))

        // Live switch to OldOnly: context line falls back to Side.old (old line 4).
        rt.update(at: t) { s, _ in s.filter = .oldOnly }
        Self.settle(rt, time: &t, frames: 6)
        #expect(plusInRow("diff-df0.n2") == nil)
        #expect(plusInRow("diff-df0.o2") != nil)
        let c4OldPlus = try #require(plusInRow("diff-df0.c4"))
        Self.pressElement(rt, c4OldPlus, time: &t)
        #expect(rt.state.comments.last == DiffLineRange.line(DiffLineRef(side: .old, line: 4), file: 0))

        // Live switch to RejectAll: zero + buttons anywhere.
        rt.update(at: t) { s, _ in s.filter = .rejectAll }
        Self.settle(rt, time: &t, frames: 6)
        #expect(!rt.elements().contains { !$0.exiting && ($0.key?.hasSuffix("-plus") == true) })

        // Split mode: default, NewOnly (with selection range), OldOnly.
        rt.update(at: t) { s, _ in
            s.diff.setMode(.split)
            s.filter = .none
        }
        Self.settle(rt, time: &t, frames: 6)
        #expect(plusInRow("diff-df0.o2", keyContains: "-so-") != nil)
        #expect(plusInRow("diff-df0.o2", keyContains: "-sn-") != nil)
        #expect(plusInRow("diff-df0.c4", keyContains: "-co-") != nil)
        #expect(plusInRow("diff-df0.c4", keyContains: "-cn-") != nil)

        rt.update(at: t) { s, _ in s.filter = .newOnly }
        Self.settle(rt, time: &t, frames: 6)
        #expect(plusInRow("diff-df0.o2", keyContains: "-so-") == nil)
        #expect(plusInRow("diff-df0.o3", keyContains: "-do-") == nil)
        #expect(plusInRow("diff-df0.c4", keyContains: "-co-") == nil)
        #expect(plusInRow("diff-df0.o2", keyContains: "-sn-") != nil)
        #expect(plusInRow("diff-df0.c4", keyContains: "-cn-") != nil)

        let sel = DiffLineRange(file: 0, start: DiffLineRef(side: .new, line: 2), end: DiffLineRef(side: .new, line: 3))
        rt.update(at: t) { s, _ in s.diff.setSelection(sel) }
        Self.settle(rt, time: &t, frames: 6)
        let splitNewPlus = try #require(plusInRow("diff-df0.o2", keyContains: "-sn-"))
        Self.pressElement(rt, splitNewPlus, time: &t)
        #expect(rt.state.comments.last == sel)

        rt.update(at: t) { s, _ in
            s.diff.setSelection(nil)
            s.filter = .oldOnly
        }
        Self.settle(rt, time: &t, frames: 6)
        #expect(plusInRow("diff-df0.o2", keyContains: "-so-") != nil)
        #expect(plusInRow("diff-df0.o2", keyContains: "-sn-") == nil)
        let splitOldCtxPlus = try #require(plusInRow("diff-df0.c4", keyContains: "-co-"))
        #expect(plusInRow("diff-df0.c4", keyContains: "-cn-") == nil)
        Self.pressElement(rt, splitOldCtxPlus, time: &t)
        #expect(rt.state.comments.last == DiffLineRange.line(DiffLineRef(side: .old, line: 4), file: 0))

        // Per-file & line predicate, plus ignoring filter without onComment (fresh Runtime matching diff_labels.rs).
        let twoFiles = [
            FileDiff.fromTexts(path: "f0.txt", old: "a\nb\nc\nd\n", new: "a\nB\nc\nD\n"),
            FileDiff.fromTexts(path: "f1.txt", old: "a\nb\nc\nd\n", new: "a\nB\nc\nD\n"),
        ]
        let rtTwo = Runtime(
            state: App(diff: DiffState(files: twoFiles), hasComment: true, filter: .file1FromLine3, comments: []),
            viewport: Vec2(800, 900),
            pixelScale: 2
        ) { s, cx in
            var view = DiffView<App>(key: "diff", kit: .neutral(dark: true), state: \.diff)
            if s.hasComment {
                view = view.onComment { st, range, _ in st.comments.append(range) }
            }
            if s.filter == .file1FromLine3 {
                view = view.commentFilter { f, at in f == 1 && at.line >= 3 }
            }
            return col().wFull().hFull().child(view.build(state: s, cx: cx))
        }
        Self.settle(rtTwo, time: &t, frames: 12)
        func plusInRowTwo(_ rowKey: String) -> ElementInfo? {
            guard let rowEl = rtTwo.element(byKey: rowKey) else { return nil }
            return rtTwo.elements().first {
                !$0.exiting && $0.path.hasPrefix(rowEl.path + "/") && ($0.key?.hasSuffix("-plus") == true)
            }
        }
        #expect(plusInRowTwo("diff-df0.n2") == nil)
        #expect(plusInRowTwo("diff-df0.n4") == nil)
        #expect(plusInRowTwo("diff-df1.n2") == nil)
        #expect(plusInRowTwo("diff-df1.c3") != nil)
        let f1n4Plus = try #require(plusInRowTwo("diff-df1.n4"))
        Self.pressElement(rtTwo, f1n4Plus, time: &t)
        #expect(rtTwo.state.comments == [DiffLineRange.line(DiffLineRef(side: .new, line: 4), file: 1)])

        rtTwo.update(at: t) { s, _ in s.hasComment = false }
        Self.settle(rtTwo, time: &t, frames: 6)
        #expect(!rtTwo.elements().contains { !$0.exiting && ($0.key?.hasSuffix("-plus") == true) })

        // Custom labels + commentFilter keep liveOnly events clean.
        let liveOld = (1...30).map { "let v\($0) = \($0);\n" }.joined()
        let liveNew = (1...30).map { $0.isMultiple(of: 5) ? "let v\($0) = \($0) + 1;\n" : "let v\($0) = \($0);\n" }.joined()
        let rtLive = Runtime<DiffState>(
            state: DiffState(files: [FileDiff.fromTexts(path: "a.rs", old: liveOld, new: liveNew)]),
            viewport: Vec2(900, 600),
            pixelScale: 2,
            onKey: { _, _, tx in
                tx.liveOnly()
                return true
            },
            view: { s, cx in
                col().wFull().hFull().child(
                    DiffView<DiffState>(key: "diff", kit: .neutral(dark: true), get: { $0 }, set: { $0 = $1 })
                        .labels(Self.frenchLabel)
                        .onComment { _, _, _ in }
                        .commentFilter { _, at in at.side == .new }
                        .build(state: s, cx: cx)
                )
            }
        )
        Self.settle(rtLive, time: &t, frames: 8)
        rtLive.checkLiveOnly(true)
        t += 0.3
        _ = rtLive.frame(at: t)
        _ = rtLive.keyDown(KeyEvent(key: .f(5)), at: t)
        t += 1.0 / 60.0
        _ = rtLive.frame(at: t)
        #expect(rtLive.liveOnlyWarnings.isEmpty, "Unexpected liveOnly warnings: \(rtLive.liveOnlyWarnings)")
    }

    // MARK: - 8. DiffView.scrollBar, scrollBarStyled (#1971, #2019), & Kit.motion.hover (#2574)

    private enum TestBarConfig {
        case `default`
        case off
        case kit
        case styled(KitScrollBarStyle)
    }

    @Test("DiffView.scrollBar and scrollBarStyled mount, clear sticky header, drag without view commits, and adapt to wrap/split/empty")
    @MainActor
    func scrollBarAndScrollBarStyledModesAndInteractions() throws {
        struct App {
            var diff: DiffState
            var bar: TestBarConfig
            var kit: Kit = .neutral(dark: true)
        }

        func wideTallDiff() -> DiffState {
            let long = "let very_long_identifier_for_horizontal_overflow = compute_something_with_many_arguments(alpha, beta, gamma, delta, epsilon, zeta, eta);"
            let old = (1...60).map { String(format: "fn line_%02d() { %@ }\n", $0, long) }.joined()
            let new = old
                .replacingOccurrences(of: "fn line_05()", with: "fn line_05_changed()")
                .replacingOccurrences(of: "fn line_40()", with: "fn line_40_changed()")
            let f1 = FileDiff.fromTexts(path: "src/wide.rs", old: old, new: new)
            let f2 = FileDiff.fromTexts(path: "src/second.rs", old: "a\nb\nc\n", new: "a\nB\nc\n")
            return DiffState(files: [f1, f2])
        }

        func makeRuntime(_ diff: DiffState, bar: TestBarConfig, kit: Kit = .neutral(dark: true), systemBars: ScrollBars = .always) -> Runtime<App> {
            let rt = Runtime(state: App(diff: diff, bar: bar, kit: kit), viewport: Vec2(480, 260), pixelScale: 1) { s, cx in
                var view = DiffView<App>(kit: s.kit, state: \.diff).key("diff")
                switch s.bar {
                case .default: break
                case .off: view = view.scrollBar(false)
                case .kit: view = view.scrollBar(true)
                case .styled(let style): view = view.scrollBarStyled(style)
                }
                return col().size(480, 260).child(view.build(state: s, cx: cx))
            }
            rt.setSystemScrollBars(systemBars)
            return rt
        }

        func findThumb(_ rt: Runtime<App>, track: String) -> ElementInfo? {
            Self.findBySuffix(rt, "/\(track)/thumb-slot/thumb")
        }

        var t = 0.0

        // 1. Default and disabled mount no scroll bars.
        for cfg in [TestBarConfig.default, .off] {
            let rt = makeRuntime(wideTallDiff(), bar: cfg)
            Self.settle(rt, time: &t, frames: 4)
            #expect(rt.element(byKey: "scroll-bar") == nil)
            #expect(rt.element(byKey: "scroll-bar-x") == nil)
        }

        // 2. Unwrapped scrollBar(true): both bars mount, clear sticky header & bottom-right corner, drag with zero view commits.
        let rt = makeRuntime(wideTallDiff(), bar: .kit)
        rt.checkLiveOnly(false)
        Self.settle(rt, time: &t, frames: 6)

        let vTrack = try #require(rt.element(byKey: "scroll-bar")).rect
        let hTrack = try #require(rt.element(byKey: "scroll-bar-x")).rect
        #expect(vTrack[3] > 100 && hTrack[2] > 200)
        #expect(vTrack[1] >= 44.0)
        #expect(vTrack[1] + vTrack[3] < hTrack[1])
        #expect(hTrack[0] + hTrack[2] < vTrack[0])

        let headerBefore = try #require(rt.element(byKey: "diff-header")).rect
        #expect(abs(headerBefore[2] - 478.0) < 2.5)

        // Drag horizontal thumb: header stays pinned and zero view commits run.
        let commitsBefore = rt.viewCommitCount
        let ht = try #require(findThumb(rt, track: "scroll-bar-x")).rect
        let hx = ht[0] + ht[2] / 2
        let hy = ht[1] + ht[3] / 2
        rt.pointerMove(to: Vec2(hx, hy), at: t)
        rt.pointerDown(at: Vec2(hx, hy), at: t)
        rt.pointerMove(to: Vec2(hx + 120, hy), at: t)
        t += 1.0 / 60.0; _ = rt.frame(at: t)
        rt.pointerUp(at: Vec2(hx + 120, hy), at: t)
        Self.settle(rt, time: &t, frames: 3)
        let headerAfter = try #require(rt.element(byKey: "diff-header")).rect
        #expect(headerAfter[0] <= 1.5)
        #expect(rt.viewCommitCount == commitsBefore)

        // Drag vertical thumb down: mounts sticky header above vertical track.
        let vt = try #require(findThumb(rt, track: "scroll-bar")).rect
        let vx = vt[0] + vt[2] / 2
        let vy = vt[1] + vt[3] / 2
        rt.pointerMove(to: Vec2(vx, vy), at: t)
        rt.pointerDown(at: Vec2(vx, vy), at: t)
        rt.pointerMove(to: Vec2(vx, vy + 80), at: t)
        t += 1.0 / 60.0; _ = rt.frame(at: t)
        rt.pointerUp(at: Vec2(vx, vy + 80), at: t)
        Self.settle(rt, time: &t, frames: 6)
        let sticky = try #require(rt.element(byKey: "diff-header")).rect
        #expect(sticky[1] <= 1.5 && abs(sticky[3] - 44.0) < 0.5)
        #expect(vTrack[1] >= sticky[1] + sticky[3])

        // 3. Wrap & split switching drop horizontal bar and reclaim corner height; back to unified restores both.
        let rtModes = makeRuntime(wideTallDiff(), bar: .kit)
        Self.settle(rtModes, time: &t, frames: 4)
        let vDualH = try #require(rtModes.element(byKey: "scroll-bar")).rect[3]
        #expect(rtModes.element(byKey: "scroll-bar-x") != nil)

        rtModes.update(at: t) { s, _ in s.diff.setWrap(true) }
        Self.settle(rtModes, time: &t, frames: 12)
        let vWrapH = try #require(rtModes.element(byKey: "scroll-bar")).rect[3]
        #expect(rtModes.element(byKey: "scroll-bar-x") == nil)
        #expect(vWrapH > vDualH + 10.0)

        rtModes.update(at: t) { s, _ in
            s.diff.setWrap(false)
            s.diff.setMode(.split)
        }
        Self.settle(rtModes, time: &t, frames: 12)
        // Split mode respects wrap (upstream 3be7f0191): unwrapped mounts both bars; wrapped drops horizontal.
        #expect(rtModes.element(byKey: "scroll-bar") != nil)
        let splitH = try #require(rtModes.element(byKey: "scroll-bar-x"), "unwrapped split mounts horizontal bar").rect
        #expect(splitH[2] > 200, "unwrapped split horizontal track overflows: \(splitH)")

        rtModes.update(at: t) { s, _ in s.diff.setWrap(true) }
        Self.settle(rtModes, time: &t, frames: 12)
        #expect(rtModes.element(byKey: "scroll-bar") != nil)
        #expect(rtModes.element(byKey: "scroll-bar-x") == nil, "wrapped split drops horizontal bar")

        rtModes.update(at: t) { s, _ in s.diff.setWrap(false) }
        Self.settle(rtModes, time: &t, frames: 12)
        #expect(rtModes.element(byKey: "scroll-bar-x") != nil, "unwrapping split restores horizontal bar")

        rtModes.update(at: t) { s, _ in s.diff.setMode(.unified) }
        Self.settle(rtModes, time: &t, frames: 6)
        #expect(rtModes.element(byKey: "scroll-bar") != nil)
        #expect(rtModes.element(byKey: "scroll-bar-x") != nil)

        // 4. scrollBarStyled applies custom width, track fill, alwaysVisible, and explicit trackOffset.
        let trough = Color(r: 0.2, g: 0.25, b: 0.3, a: 1.0)
        let custom = KitScrollBarStyle.neutral(dark: true)
            .alwaysVisible()
            .width(8)
            .hoverWidth(8)
            .track(trough)
            .trackOffset(top: 10, end: 0)
        let rtStyled = makeRuntime(wideTallDiff(), bar: .styled(custom), systemBars: .whenScrolling)
        Self.settle(rtStyled, time: &t, frames: 6)
        let vtStyled = try #require(rtStyled.element(byKey: "scroll-bar"))
        let htStyled = try #require(rtStyled.element(byKey: "scroll-bar-x"))
        #expect(vtStyled.opacity == 1.0 && htStyled.opacity == 1.0)
        #expect(vtStyled.fill == trough && htStyled.fill == trough)
        // 1pt container border + 10pt trackOffset + 2pt trackStartInset = 13pt.
        #expect(abs(vtStyled.rect[1] - 13.0) < 1.5)
        #expect(abs(try #require(findThumb(rtStyled, track: "scroll-bar")).rect[2] - 8.0) < 0.5)
        #expect(abs(try #require(findThumb(rtStyled, track: "scroll-bar-x")).rect[3] - 8.0) < 0.5)

        // 5. Empty diff hides both scroll bars cleanly.
        let rtEmpty = makeRuntime(DiffState(files: []), bar: .kit)
        Self.settle(rtEmpty, time: &t, frames: 4)
        #expect((rtEmpty.element(byKey: "scroll-bar")?.rect[3] ?? 0) == 0)
        #expect((rtEmpty.element(byKey: "scroll-bar-x")?.rect[2] ?? 0) == 0)

        // 6. Kit.motion.hover (#2574) applies smoothly to DiffView rows & chrome without breaking layout.
        var motionKit = Kit.neutral(dark: true)
        let hoverAnim = Anim<Float>(curve: .tween(duration: 0.15, easing: .ease))
        motionKit.motion.hover = (enter: hoverAnim, exit: hoverAnim)
        let rtMotion = makeRuntime(wideTallDiff(), bar: .off, kit: motionKit)
        Self.settle(rtMotion, time: &t, frames: 6)
        let rowEl = try #require(rtMotion.element(byKey: "diff-row-1"))
        rtMotion.pointerMove(to: Vec2(rowEl.rect[0] + 40, rowEl.rect[1] + 10), at: t)
        Self.settle(rtMotion, time: &t, frames: 6)
        #expect(rtMotion.element(byKey: "diff-row-1") != nil)
    }

    @Test("FileDiff.sideTextLine/contextLine and DiffOptions.context(Int.max/UInt32.max) do not overflow")
    func diffExtremeLineNumbersAndContextDoNotOverflow() {
        let diff = FileDiff.fromTextsWith(
            path: "a.txt",
            old: "one\ntwo\nthree\n",
            new: "one\nTWO\nthree\n",
            options: DiffOptions.default.context(Int.max)
        )
        #expect(diff.hunks.count == 1)
        #expect(diff.hunks[0].lines.count == 4)
        #expect(diff.sideTextLine(side: .old, line: UInt32.max) == nil)
        #expect(diff.sideTextLine(side: .new, line: UInt32.max) == nil)
        #expect(diff.contextLine(old: UInt32.max, new: UInt32.max) == nil)
        #expect(diff.sideTextLine(side: .old, line: 1) == "one")

        let diffU32 = FileDiff.fromTextsWith(
            path: "b.txt",
            old: "a\nb\n",
            new: "a\nB\n",
            options: DiffOptions.default.context(UInt32.max)
        )
        #expect(diffU32.hunks.count == 1)
    }
}
