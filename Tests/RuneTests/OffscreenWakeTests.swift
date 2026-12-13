#if !os(WASI)
import Foundation
import Testing
@testable import Rune

@Suite("Compositor offscreen wakes")
struct OffscreenWakeTests {
    private struct State {
        var events: [String] = []
        var picks: [String?] = []
        var files: [FileDialogResult] = []
        var links: [Result<Void, OpenUrlError>] = []
        var multi: [FileDialogFilesResult] = []
        var count = 0
    }

    private final class Idle: Compositor {
        func render(frame: CompositorFrame<State>) {}
    }

    private final class Work: Compositor {
        var action: (Runtime<State>, OffscreenGPU?) -> OffscreenUpdate?
        var finished: [State] = []
        var offscreenWorkPending = true

        init(_ action: @escaping (Runtime<State>, OffscreenGPU?) -> OffscreenUpdate?) {
            self.action = action
        }

        func render(frame: CompositorFrame<State>) { Issue.record("An offscreen wake presented a window frame") }

        func offscreenWake(_ runtime: Runtime<State>, gpu: OffscreenGPU?) -> OffscreenUpdate? {
            #expect(OffscreenScope.dialogsSuppressed)
            offscreenWorkPending = false
            return action(runtime, gpu)
        }

        func offscreenWakeFinished(_ runtime: Runtime<State>) {
            #expect(!OffscreenScope.dialogsSuppressed)
            #expect(!OffscreenScope.refusalKeysSuppressed)
            finished.append(runtime.state)
        }
    }

    private func window() -> Runtime<State> {
        let runtime = Runtime(state: State(), viewport: Vec2(64, 48)) { _, _ in el().size(64, 48) }
        _ = runtime.frame(at: 0)
        return runtime
    }

    private static func popup(_ tx: inout Tx) {
        tx.popupMenu(PopupMenu().item("ok", "Choose"), at: Vec2(2, 1)) {
            (state: inout State, pick, _) in state.picks.append(pick)
        }
    }

    private static func file(_ tx: inout Tx) {
        tx.openFile(FileDialogOptions()) { (state: inout State, result, _) in
            state.files.append(result)
        }
    }

    private static func multi(_ tx: inout Tx) {
        tx.openFiles(FileDialogOptions()) { (state: inout State, result, _) in
            state.multi.append(result)
        }
    }

    @Test func defaultsAndMissingCompositorDoNotRunShell() {
        let rt = window()
        let idle = AnyCompositor(Idle())
        #expect(!idle.offscreenWorkPending)
        func unexpectedGPU() -> OffscreenGPU? {
            Issue.record("Attempted to bind a device with no compositor")
            return nil
        }
        let absent = rt.runOffscreenTurn(nil, gpu: unexpectedGPU(), invalidate: {
            Issue.record("Invalidated")
        }, applyShell: { Issue.record("Ran shell") })
        #expect(absent == nil)
        let result = rt.runOffscreenTurn(idle, gpu: nil, invalidate: {
            Issue.record("Invalidated")
        }, applyShell: { Issue.record("Ran shell") })
        #expect(result == nil)
        #expect(!OffscreenScope.dialogsSuppressed)
    }

    @Test func inputThenUpdatesThenCopyAndShellBeforeCompletion() {
        let rt = window()
        let memory = Clipboard.memory()
        rt.useClipboard(memory)
        rt.globalOnKey = { state, _, tx in
            state.events.append("key")
            tx.copyText("offscreen copy")
            return true
        }
        let work = Work { runtime, gpu in
            #expect(gpu == nil)
            #expect(runtime.state.events == ["key", "update"])
            _ = runtime.frame(at: 1)
            return OffscreenUpdate(usedWindowRenderer: true)
        }
        let comp = AnyCompositor(work)
        #expect(comp.offscreenWorkPending)
        rt.update(at: 0) { _, tx in tx.sendKey(KeyEvent(key: .text("c"))) }
        rt.prepareOffscreenInput(comp, at: 0.5)
        rt.update(at: 1) { state, _ in state.events.append("update") }
        var invalidated = false
        let result = rt.runOffscreenTurn(comp, gpu: nil, invalidate: {
            invalidated = true
        }, applyShell: {
            #expect(invalidated)
            #expect(work.finished.isEmpty)
            #expect(memory.readRich().content.text == "offscreen copy")
            rt.update { state, _ in state.events.append("shell") }
        })
        #expect(result == OffscreenUpdate(usedWindowRenderer: true))
        #expect(!comp.offscreenWorkPending)
        #expect(work.finished.count == 1)
        #expect(work.finished.first?.events == ["key", "update", "shell"])
    }

    @Test func scopesNestAndUnwind() {
        enum Exit: Error { case test }
        #expect(!OffscreenScope.dialogsSuppressed)
        OffscreenScope.suppressDialogs {
            #expect(OffscreenScope.dialogsSuppressed)
            do {
                try OffscreenScope.suppressDialogs {
                    try OffscreenScope.suppressRefusalKeys {
                        #expect(OffscreenScope.dialogsSuppressed)
                        #expect(OffscreenScope.refusalKeysSuppressed)
                        throw Exit.test
                    }
                }
            } catch {}
            #expect(OffscreenScope.dialogsSuppressed)
            #expect(!OffscreenScope.refusalKeysSuppressed)
        }
        #expect(!OffscreenScope.dialogsSuppressed)
    }

    @Test(arguments: [false, true])
    func syntheticMenusLeaveGenuinePendingAndShowingOwnersAlone(showing: Bool) throws {
        let rt = window()
        rt.update { _, tx in Self.popup(&tx) }
        _ = rt.frame(at: 1)
        if showing { _ = try #require(rt.openPopupHeadless()) }
        OffscreenScope.suppressDialogs {
            rt.update { _, tx in Self.popup(&tx) }
            #expect(rt.takePopup() == nil)
        }
        #expect(rt.refuseOffscreenDialogs())
        #expect(!rt.refuseOffscreenDialogs())
        #expect(rt.state.picks == [nil])
        if !showing { _ = try #require(rt.openPopupHeadless()) }
        try rt.resolvePopup("ok")
        #expect(rt.state.picks == [nil, "ok"])
        #expect(!rt.hasPopup)
    }

    @Test func syntheticMenusCannotOpenOrAnswerAnInWindowFallback() throws {
        let rt = window()
        rt.forcePopupMenuFallback = true
        rt.onPopupMenu = { state, _, _ in state.events.append("fallback") }
        OffscreenScope.suppressDialogs {
            rt.update { _, tx in Self.popup(&tx) }
            _ = rt.frame(at: 1)
        }
        #expect(rt.state.events.isEmpty)
        #expect(rt.refuseOffscreenDialogs())
        rt.update { _, tx in Self.popup(&tx) }
        _ = rt.frame(at: 2)
        #expect(rt.state.events == ["fallback"])
        OffscreenScope.suppressDialogs {
            rt.update { _, tx in Self.popup(&tx) }
            _ = rt.frame(at: 3)
        }
        #expect(rt.refuseOffscreenDialogs())
        #expect(rt.state.events == ["fallback"])
        try rt.resolvePopup("ok")
        #expect(rt.state.picks == [nil, nil, "ok"])
    }

    @Test func showingPickerKeepsItsOwnerAndChainedRefusalsDoNotReachLaterFrames() throws {
        let rt = window()
        rt.update { _, tx in Self.file(&tx) }
        let owner = try #require(rt.takeFileDialog())
        OffscreenScope.suppressDialogs {
            rt.update { _, tx in
                tx.openFile(FileDialogOptions()) { (state: inout State, result, tx) in
                    state.files.append(result)
                    Self.file(&tx)
                }
                Self.file(&tx)
                Self.multi(&tx)
            }
        }
        #expect(rt.refuseOffscreenDialogs())
        #expect(rt.state.files == Array(repeating: .failure(OffscreenRequests.fileError), count: 3))
        #expect(rt.state.multi == [.failure(OffscreenRequests.fileError)])
        #expect(rt.fileDialog?.id == owner.id)
        #expect(rt.takeOpenFiles().isEmpty)
        rt.answerFileDialog(owner.id, .success(nil))
        _ = rt.frame(at: 1)
        #expect(rt.state.files.count == 4)
        #expect(rt.state.files.last == .success(nil))
        #expect(!rt.refuseOffscreenDialogs())
        #expect(rt.fileDialog == nil)
    }

    @Test func standaloneRefusalIncludesWaitingPickersWhileHostRefusesOnlySyntheticOnes() {
        let rt = window()
        rt.update { _, tx in Self.file(&tx) }
        let work = Work { runtime, _ in
            runtime.update { _, tx in
                tx.openFile(FileDialogOptions()) { (state: inout State, result, tx) in
                    state.files.append(result)
                    tx.sendKey(KeyEvent(key: .enter))
                }
            }
            return OffscreenUpdate()
        }
        let update = rt.runOffscreenTurn(AnyCompositor(work), gpu: nil, invalidate: {}, applyShell: {})
        #expect(update?.redraw == true)
        #expect(rt.fileDialog != nil)
        #expect(rt.state.files == [.failure(OffscreenRequests.fileError)])
        #expect(rt.pendingSentKeys.isEmpty)
        #expect(rt.refuseOffscreenDialogs())
        #expect(rt.fileDialog == nil)
        #expect(rt.state.files.count == 2)
        #expect(!rt.refuseOffscreenDialogs())
    }

    @Test func syntheticLinksCannotEscapeOrStealDeferredRequests() throws {
        let rt = window()
        rt.update { _, tx in
            _ = try? tx.openUrlThen("https://example.org/real") { (state: inout State, result, _) in
                state.links.append(result)
            }
        }
        OffscreenScope.suppressDialogs {
            rt.update { _, tx in
                _ = tx.openPath("relative/a")
                _ = tx.revealPath("relative/b")
                _ = try? tx.openUrlThen("https://example.org/offscreen") { (state: inout State, result, tx) in
                    state.links.append(result)
                    Self.file(&tx)
                }
            }
        }
        #expect(rt.takePathRequests().isEmpty)
        #expect(rt.refuseOffscreenDialogs())
        #expect(rt.state.files == [.failure(OffscreenRequests.fileError)])
        #expect(rt.state.links.count == 1)
        if case let .failure(error) = rt.state.links.first { #expect(error == OffscreenRequests.linkError) }
        else { Issue.record("Expected a link error") }
        let pending = rt.takeOpenUrlThen()
        #expect(pending.count == 1)
        let real = try #require(pending.first)
        #expect(real.url == "https://example.org/real")
        #expect(rt.resolveOpenUrlThen(real.id, result: .success(())))
        #expect(rt.state.links.count == 2)

        OffscreenScope.suppressDialogs {
            rt.update { _, tx in _ = try? tx.openUrl("https://example.org/no-handler") }
        }
        #expect(rt.takeUrlRequests().isEmpty)
        #expect(rt.refuseOffscreenDialogs())
        #expect(!rt.refuseOffscreenDialogs())
    }

    @Test func wrongPlaygroundTargetDoesNotConsumeAOneShotReply() throws {
        var tx = Tx()
        try tx.openUrlThen("https://example.org/stage") { (state: inout Int, _, _) in
            state += 1
        }
        let reply = try #require(tx.openUrlThenRequests.first)
        var wrong: Any = "chrome"
        var stage: Any = 3
        #expect(!reply.invoke(&wrong, .success(()), &tx))
        #expect(reply.invoke(&stage, .success(()), &tx))
        #expect(!reply.invoke(&stage, .success(()), &tx))
        #expect((stage as? Int) == 4)
    }

    private static func cycle(_ tx: inout Tx) {
        tx.popupMenu(PopupMenu().item("ok", "Choose"), at: Vec2(1, 1)) { (state: inout State, _, tx) in
            state.count += 1
            tx.openFile(FileDialogOptions()) { (state: inout State, _, tx) in
                state.count += 1
                _ = try? tx.openUrlThen("https://example.org/again") { (state: inout State, _, tx) in
                    state.count += 1
                    tx.sendKey(KeyEvent(key: .space))
                    Self.cycle(&tx)
                }
            }
        }
    }

    @Test func alternatingRequestsShareOneBudgetAndLeaveNoPendingInput() {
        let rt = window()
        OffscreenScope.suppressDialogs {
            rt.update { _, tx in Self.cycle(&tx) }
        }
        #expect(rt.refuseOffscreenDialogs())
        #expect(rt.state.count == 64)
        #expect(!rt.refuseOffscreenDialogs())
        #expect(!rt.hasPopup)
        #expect(rt.takeOpenUrlThenRequests().isEmpty)
        #expect(rt.takeFileDialog() == nil)
        #expect(rt.pendingSentKeys.isEmpty)
        _ = rt.frame(at: 1)
        #expect(rt.state.count == 64)
    }

    @Test func drainsRefusalsBeforeCloseAndAgainBeforeCompletion() {
        let rt = window()
        let work = Work { runtime, _ in
            runtime.update { _, tx in
                Self.popup(&tx)
                tx.closeWindow()
            }
            return OffscreenUpdate()
        }
        rt.runOffscreenTurn(AnyCompositor(work), gpu: nil, invalidate: {}, applyShell: {
            #expect(rt.closeWindowRequested)
            #expect(rt.state.picks == [nil])
            rt.update { _, tx in Self.file(&tx) }
        })
        #expect(work.finished.first?.files == [.failure(OffscreenRequests.fileError)])
        #expect(!rt.refuseOffscreenDialogs())
    }
}
#endif

#if !os(WASI)
extension OffscreenWakeTests {
    @Test func syntheticNativeUIIsUnsupportedAndWindowMenusAreConsumed() throws {
        let rt = window()
        OffscreenScope.suppressDialogs {
            #expect(MessageDialog("Offscreen").tryShow() == .unsupported)
            let printJob = PrintJob.pdf(Array("%PDF-1.4\n%%EOF\n".utf8))
            #expect(printJob.print() == .success(.unsupported))
            rt.kitHooks.titlebar.windowMenu = .keyboard
        }
        #expect(rt.refuseOffscreenDialogs())
        #expect(rt.takeWindowMenu() == nil)
        #expect(!rt.refuseOffscreenDialogs())
    }

    @Test func typedPickersPreserveTheirFailureType() {
        let rt = window()
        OffscreenScope.suppressDialogs {
            rt.update { _, tx in
                tx.pickFile { (state: inout State, result, _) in
                    if case .failure(OffscreenRequests.fileError) = result { state.events.append("file") }
                }
                tx.saveFileWithFilter { (state: inout State, result, _) in
                    if case .failure(OffscreenRequests.fileError) = result { state.events.append("save") }
                }
                tx.pickPhotos { (state: inout State, result, _) in
                    if case let .failure(.failed(reason)) = result {
                        #expect(reason == OffscreenRequests.fileError.message)
                        state.events.append("photos")
                    }
                }
            }
        }
        #expect(rt.refuseOffscreenDialogs())
        #expect(rt.state.events == ["file", "save", "photos"])
        #expect(rt.takePhotoPicker() == nil)
        #expect(rt.takeHostedFileDialog() == nil)
    }

    @Test func nestedReadAndPanicRecoveryCannotSendKeys() {
        let rt = window()
        rt.globalOnKey = { state, _, _ in state.events.append("escaped"); return true }
        rt.onPanic { state, report, tx in
            state.events.append(report.message)
            tx.sendKey(KeyEvent(key: .enter))
        }
        OffscreenScope.suppressDialogs {
            rt.update { _, tx in
                tx.openFile(FileDialogOptions()) { (_: inout State, _, tx) in
                    tx.elementAt(10, 10) { (state: inout State, _, tx) in
                        state.events.append("read")
                        tx.sendKey(KeyEvent(key: .text("z")))
                    }
                }
            }
        }
        #expect(rt.refuseOffscreenDialogs())
        _ = rt.frame(at: 1)
        #expect(rt.state.events == ["read"])
        OffscreenScope.suppressDialogs {
            rt.update { _, tx in
                _ = try? tx.openUrlThen("https://example.org/error") { (_: inout State, _, tx) in
                    tx.reportPanic("link failure")
                }
            }
        }
        #expect(rt.refuseOffscreenDialogs())
        #expect(rt.isPanicked)
        #expect(rt.pendingSentKeys.isEmpty)
        #expect(rt.state.events == ["read", "link failure"])
    }

    @Test func cancelSyntheticPopupsRecoversHandlerPanicsAtTeardown() {
        let rt = window()
        rt.onPanic { state, _, tx in
            state.events.append("panic")
            tx.sendKey(KeyEvent(key: .enter))
        }
        OffscreenScope.suppressDialogs {
            rt.update { _, tx in
                tx.popupMenu(PopupMenu().item("ok", "Choose"), at: Vec2(1, 1)) {
                    (_: inout State, _, tx) in tx.reportPanic("popup failure")
                }
            }
        }
        rt.cancelPopups()
        #expect(rt.isPanicked)
        #expect(rt.state.events == ["panic"])
        #expect(rt.pendingSentKeys.isEmpty)
        #expect(!rt.hasPopup)
        #expect(!rt.refuseOffscreenDialogs())
    }

    #if (os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test @MainActor func gpuBorrowsExistingDeviceRestoresFramebufferAndExpires() throws {
        try withTestGLTarget { renderer, capture in
            let rt = window()
            let frame = RenderFrame(width: 12, height: 12, clearColor: SIMD4(0, 1, 0, 1), instances: [
                RenderInstance(rect: SIMD4(0, 0, 12, 6), fill: SIMD4(1, 0, 0, 1)),
            ])
            var escaped: OffscreenGPU?
            var borrowed: GpuHandle?
            var pixels: [UInt8] = []
            var invalidations = 0
            let work = Work { _, device in
                escaped = device
                borrowed = device?.gpuHandle()
                #expect(borrowed?.key == renderer.compositorDeviceKey)
                let active = borrowed?.withOpenGL { resolve in resolve("glGetString") != nil }
                #expect(active == true)
                #expect(device?.deviceKey == renderer.compositorDeviceKey)
                do {
                    pixels = try device?.renderOffscreen(frame).rgba ?? []
                } catch {
                    Issue.record("Failed to read the borrowed GPU \(error)")
                }
                return OffscreenUpdate()
            }
            let result = try capture(12, 12) {
                let update = rt.runOffscreenTurn(
                    AnyCompositor(work), gpu: OffscreenGPU(renderer),
                    invalidate: { invalidations += 1; renderer.releaseDamageCopy() },
                    applyShell: {}
                )
                #expect(update?.usedWindowRenderer == true)
                try renderer.draw(frame)
            }
            #expect(invalidations == 1)
            #expect(pixels == result.rgba)
            #expect(Array(pixels.prefix(4)) == [255, 0, 0, 255])
            #expect(Array(pixels.suffix(4)) == [0, 255, 0, 255])
            let device = try #require(escaped)
            #expect(device.gpuHandle() == nil)
            let inactive = borrowed?.withOpenGL { _ in true }
            #expect(inactive == nil)
            #expect(throws: (any Error).self) { try device.renderOffscreen(frame) }
        }
    }
    #endif
}
#endif
