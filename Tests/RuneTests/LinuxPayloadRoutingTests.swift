#if os(Linux)
import Foundation
import Rune
import Testing

/// scripts/test-linux-payload.py supplies a physical pointer on a private
/// display. The receiver and source have separate runtimes and application state.
@Suite("Native cross-window payload routing", .serialized)
@MainActor
struct LinuxPayloadRoutingTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_PAYLOAD_ROUTE"] != nil))
    func nativePointerTransfersATypedPayloadBetweenWindows() throws {
        let ready = try #require(ProcessInfo.processInfo.environment["RUNE_TEST_PAYLOAD_ROUTE"])
        let receiver = App(title: "Rune payload target", size: Vec2(700, 440), state: [Int]()) { values, _ in
            el().key("folder").sizeFull().bg(values.isEmpty ? .white : .black)
                .onPayloadHover { values, event, _ in
                    if event.entered() { values.append(1) }
                    if event.left() { values.append(2) }
                }
                .onPayloadDropAs(Int.self) { values, item, _, _ in values.append(item) }
        }.windowOptions(WindowOptions(borderless: true, position: (460, 120)))
        let sender = App(title: "Rune payload source", size: Vec2(220, 160), state: [PayloadDragOutcome]()) { values, _ in
            el().key("row").sizeFull().bg(values.isEmpty ? .black : .white).dragPayload(73).dragPreviewLabel("Row")
                .onPayloadDragEnd { outcomes, result, _ in outcomes.append(result) }
        }.windowOptions(WindowOptions(minSize: Vec2(140, 100), borderless: true, position: (100, 180)))
        let control = sender.handle()
        var opened = Set<String>()
        func present(_ key: String) {
            if opened.insert(key).inserted && opened.count == 2 {
                try? String(ProcessInfo.processInfo.processIdentifier).write(
                    toFile: ready, atomically: true, encoding: .utf8
                )
            }
        }
        var entries: [Int] = []
        var ends: [PayloadDragOutcome] = []
        var sawPreview = false
        let target = AppWindowSpec.fromApp("receiver", receiver).onFrameDrawn { runtime in
            present("target")
            entries = runtime.state
            if runtime.appDragPreviewRect() != nil { sawPreview = true }
        }
        let source = AppWindowSpec.fromApp("sender", sender).onFrameDrawn { runtime in
            present("source")
            ends = runtime.state
            if !ends.isEmpty { control.quit() }
        }
        let watchdog = DispatchWorkItem { control.quit() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: watchdog)
        defer { watchdog.cancel() }
        try RuneMultiWindow.runWindows([target.boxed(), source.boxed()], arguments: [])
        #expect(opened.count == 2)
        #expect(sawPreview)
        #expect(entries == [1, 73, 2])
        #expect(ends == [.dropped])
    }
}
#endif
