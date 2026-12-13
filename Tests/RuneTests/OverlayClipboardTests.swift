// SPDX-License-Identifier: MIT
#if os(Linux)
import Testing
@testable import Rune

@MainActor @Suite struct OverlayClipboardTests {
    @Test func onlyNativeOverlaysBindTheSystemClipboard() {
        let spec = OverlaySpec(name: "clipboard", size: Vec2(40, 20), makeState: { 0 }) { _, _ in
            el().size(40, 20)
        }
        let desktop = OverlayHandle(spec: spec)
        let canvas = OverlayHandle(configured: .init(spec: spec), inCanvas: true)
        #expect(desktop.runtime.boundClipboard === Clipboard.shared)
        #expect(canvas.runtime.boundClipboard == nil)
    }

    @Test func servingHiddenAndShownPrimaryDoesNotCommitOrWaitForADraw() throws {
        var commits = 0
        var reads = 0
        let spec = OverlaySpec(name: "primary", size: Vec2(40, 20), makeState: { 7 }) { _, _ in
            commits += 1
            return el().size(40, 20)
        }
        let panel = OverlayHandle(configured: .init(spec: spec), inCanvas: true)
        let runtime = panel.runtime
        _ = runtime.frame(at: 0)
        for shown in [false, true] {
            if shown {
                panel.show()
                _ = panel.present(at: 1)
            }
            let before = commits
            let dirty = runtime.hasPendingCommit
            let priorReads = reads
            runtime.offerPrimarySelection { state in
                reads += 1
                return String(state as! Int)
            }
            var request: LinuxPrimaryProvider?
            runtime.handOverPrimaryDue { request = $0; return true }
            let installed = try #require(request)
            #expect(reads == priorReads)
            let source = try #require(runtime.clipboardRouting.primary.source)
            #expect(!runtime.primaryTextWanted(source: source &+ 1))
            #expect(!runtime.clipboardRouting.primary.wanted)
            let value = installed.read()
            #expect(value == "7")
            #expect(reads == priorReads + 1)
            #expect(!runtime.clipboardRouting.primary.wanted)
            #expect(runtime.clipboardRouting.primary.served == nil)
            #expect(runtime.hasPendingCommit == dirty)
            #expect(commits == before)
            installed.lost()
            #expect(runtime.clipboardRouting.primary.source == nil)
        }
    }

    @Test func staleCancellationCannotDisarmTheNewPrimarySource() throws {
        let runtime = Runtime(state: "value", viewport: Vec2(40, 20)) { _, _ in el().size(40, 20) }
        var providers = [LinuxPrimaryProvider]()
        for version in 1...2 {
            runtime.offerPrimarySelection { state in "\(state)-\(version)" }
            runtime.handOverPrimaryDue { providers.append($0); return true }
        }
        #expect(providers.count == 2)
        let source = try #require(runtime.clipboardRouting.primary.source)
        providers[0].lost()
        #expect(runtime.clipboardRouting.primary.source == source)
        #expect(providers[1].read() == "value-2")
        providers[1].lost()
        #expect(!runtime.primaryTextWanted(source: source))
    }
}
#endif
