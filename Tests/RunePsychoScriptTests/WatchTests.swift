#if !RunePsychoScriptRuntimeOnly && !os(WASI) && canImport(Dispatch)
import Foundation
import Testing
@testable import RunePsychoScript

@Suite("PsychoScript file watching")
struct WatchTests {
    @Test func watchedFiles() {
        for name in ["init.js", "init.jsx", "init.ts", "init.tsx", "views/row.ts", "views/Card.tsx", "data.json"] {
            #expect(ScriptWatch.isWatchedPath(name))
        }
        for name in ["types.d.ts", "Cargo.toml", "icon.svg", "README.md"] {
            #expect(!ScriptWatch.isWatchedPath(name))
        }
    }

    @Test func atomicTypeScriptSavesCoalesceAndFailedSavePreservesRunningVM() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rune-ps-watch-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func write(_ file: String, _ text: String) throws {
            try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        try write("a.ts", "export const a: number = 1;")
        try write("b.ts", "export const b: number = 2;")
        try write("init.ts", """
            import { a } from './a';
            import { b } from './b';
            export default { sum(): number { return a + b; } };
            """)
        let script = Script("watch", try Sources.fromDir(dir))
        #expect(try script.query("sum") == 3)
        try script.watch(dir)
        defer { script.stopWatching() }
        var now = 0.0
        func pollUntil(_ done: () -> Bool) {
            let start = ContinuousClock.now
            while start.duration(to: .now) < .seconds(6) && !done() {
                Thread.sleep(forTimeInterval: 0.015)
                now += 0.015
                _ = script.poll(now)
            }
        }
        Thread.sleep(forTimeInterval: 0.1)
        try write("a.ts", "export const a: number = 10;")
        try write("b.ts", "export const b: number = 20;")
        pollUntil { script.metrics.reloads >= 1 }
        #expect(try script.query("sum") == 30)
        #expect(script.metrics.reloads == 1)
        try write("types.d.ts", "export type Ignored = string;")
        Thread.sleep(forTimeInterval: 0.15)
        _ = script.poll(now + 0.15)
        #expect(script.metrics.reloads == 1)
        try write("a.ts", "export const a = ;")
        pollUntil { script.log.contains { $0.level == .error } }
        #expect(script.log.contains { $0.level == .error })
        #expect(try script.query("sum") == 30)
        #expect(script.metrics.reloads == 1)
        try write("a.ts", "export const a = 22;")
        pollUntil { script.metrics.reloads >= 2 }
        #expect(try script.query("sum") == 42)
        #expect(script.metrics.reloads == 2)
    }
}
#endif
