import Foundation
import Testing
@testable import Rune

@Suite("Android document picker dispatch")
struct AndroidDocumentHostTests {
    private struct State {
        var documents: [RuneFileHandle] = []
        var errors: [FileDialogError] = []
        var answers = 0
    }

    private func runtime() -> Runtime<State> {
        let runtime = Runtime(state: State(), viewport: Vec2(160, 90)) { _, _ in el() }
        _ = runtime.frame(at: 0)
        return runtime
    }

    private func open(_ rt: Runtime<State>) {
        rt.update { _, tx in
            tx.pickFiles(FileDialogOptions().filter("Graphics", extensions: ["png", "jpg"])) {
                (state: inout State, answer, _) in
                state.answers += 1
                switch answer {
                case .success(let documents): state.documents = documents ?? []
                case .failure(let error): state.errors.append(error)
                }
            }
        }
    }

    @Test func viewAnswersRespectOpaqueIDsAndContentGrants() throws {
        let message: [String: Any] = ["id": String(UInt64.max), "documents": [
            ["uri": "content://com.example/a", "name": "Résumé 😀.png"],
            ["uri": "content://com.example/path/b.jpg"]
        ]]
        let (id, answer) = try #require(AndroidPicker.answer(JSONSerialization.data(withJSONObject: message)))
        #expect(id == .max)
        #expect(answer == .picked([
            AndroidPickedDocument(uri: "content://com.example/a", name: "Résumé 😀.png"),
            AndroidPickedDocument(uri: "content://com.example/path/b.jpg", name: "")
        ]))
        for bad in ["file:///sensitive", "/etc/hosts", "content:///empty", "content://host/\u{0}foo"] {
            let payload: [String: Any] = ["id": "7", "documents": [["uri": bad]]]
            let decoded = try #require(AndroidPicker.answer(JSONSerialization.data(withJSONObject: payload)))
            #expect(decoded.0 == 7)
            if case .error = decoded.1 { continue }
            Issue.record("An ungranted document URI was accepted")
        }
        #expect(AndroidPicker.answer(Data("{}".utf8)) == nil)
        #expect(AndroidPicker.answer(Data(#"{"id":"3","documents":[]}"#.utf8))?.1 == .cancelled)
        #expect(AndroidPicker.answer(Data(#"{"id":"4","error":"denied"}"#.utf8))?.1 == .error("denied"))
    }

    @Test func openUsesOrderedHandlesAndReleasesTheClaimOnlyOnMatchingAnswer() throws {
        let rt = runtime()
        let host = AndroidDocumentHost()
        open(rt)
        OffscreenScope.suppressDialogs { #expect(host.take(rt) == .none) }
        guard case .start(let request) = host.take(rt) else {
            Issue.record("no Android open request"); return
        }
        #expect(request.action == .open(multiple: true))
        #expect(request.extraMimeTypes == ["image/png", "image/jpeg"])
        let options = try #require(JSONSerialization.jsonObject(with: request.launchData()) as? [String: Any])
        #expect(options["multiple"] as? Bool == true)
        #expect(options["fileName"] == nil)
        #expect(options["extraMimeTypes"] as? [String] == request.extraMimeTypes)
        #expect(host.take(rt) == .none)
        #expect(!host.deliver(to: rt, id: request.id + 1, answer: .cancelled))
        #expect(rt.fileDialogIsShowing)
        let picked = [AndroidPickedDocument(uri: "content://com.example/a", name: "A"),
                      AndroidPickedDocument(uri: "content://com.example/path/b.jpg", name: "")]
        let provider = RuneFileHandle.fromBytes(name: "unused", bytes: Data([42]))
        let accepted = host.deliver(to: rt, id: request.id, answer: .picked(picked)) { uri in
            AndroidDocumentProvider(uri: uri, read: { _ in try provider.readData() },
                                    write: { _, data in try provider.writeData(data) })
        }
        #expect(accepted)
        #expect(!host.deliver(to: rt, id: request.id, answer: .cancelled))
        _ = rt.frame(at: 0.5)
        #expect(rt.state.answers == 1)
        #expect(rt.state.errors.isEmpty)
        #expect(rt.state.documents.map(\.name) == ["A", "b.jpg"])
        #expect(rt.state.documents.allSatisfy { $0.path == nil })
        let file = try #require(rt.state.documents.first)
        try file.writeData(Data([7]))
        #expect(try file.readData() == Data([7]))
        #expect(try provider.readData() == Data([7]))
    }

    @Test func createRequestsCarryTitleAndCancellationIsSuccessfulNil() throws {
        let rt = runtime()
        let host = AndroidDocumentHost()
        rt.update { _, tx in
            tx.pickSaveFile(FileDialogOptions(fileName: "draft.png")) {
                (state: inout State, result, _) in
                state.answers += 1
                if case .failure(let error) = result { state.errors.append(error) }
                if let file = try? result.get() { state.documents.append(file) }
            }
        }
        guard case .start(let request) = host.take(rt) else {
            Issue.record("no Android create request"); return
        }
        #expect(request.action == .create(fileName: "draft.png"))
        let options = try #require(JSONSerialization.jsonObject(with: request.launchData()) as? [String: Any])
        #expect(options["fileName"] as? String == "draft.png")
        #expect(options["mimeType"] as? String == "image/png")
        #expect(options["multiple"] == nil)
        #expect(host.deliver(to: rt, id: request.id, answer: .cancelled))
        _ = rt.frame(at: 1)
        #expect(rt.state.answers == 1 && rt.state.errors.isEmpty && rt.state.documents.isEmpty)
    }

    @Test func pathAndFolderDialogsRefuseOnceAndLeaveTheLaneReusable() {
        let rt = runtime()
        let host = AndroidDocumentHost()
        rt.update { _, tx in
            tx.openFile { (s: inout State, answer, _) in
                if case .failure(let error) = answer { s.errors.append(error) }
            }
        }
        #expect(host.take(rt) == .refused)
        #expect(host.take(rt) == .none)
        _ = rt.frame(at: 1)
        rt.update { _, tx in
            tx.openFolder { (s: inout State, answer, _) in
                if case .failure(let error) = answer { s.errors.append(error) }
            }
        }
        #expect(host.take(rt) == .refused)
        _ = rt.frame(at: 2)
        #expect(rt.state.errors == [FileDialogError(AndroidPicker.errPathUnsupported),
                                    FileDialogError(AndroidPicker.errFolderUnsupported)])
        open(rt)
        guard case .start(let next) = host.take(rt) else {
            Issue.record("The document picker did not recover after path refusal"); return
        }
        rt.cancelFileDialogs()
        #expect(!host.deliver(to: rt, id: next.id, answer: .cancelled))
    }

    @MainActor @Test func launcherOwnershipFollowsTheOriginatingPage() throws {
        func page(_ name: String) -> AppWindowSpec<State> {
            .fromApp(name, App(title: name, size: Vec2(300, 180), state: State()) { _, _ in el() })
        }
        let host = AndroidHostCoordinator()
        host.pages.setInitial([page("root").boxed()])
        host.handle(.surfaceCreated(widthPx: 300, heightPx: 180, scale: 1, dark: false))
        host.handle(.resumed)
        host.handle(.frame)
        let root = try #require((host.pages.topPage as? AndroidTypedPage<State>)?.underlyingRuntime)
        open(root)
        host.handle(.frame)
        host.handle(.frame)
        #expect(root.state.errors == [FileDialogError(AndroidPicker.errNoLauncher)])
        var launched: [AndroidPickRequest] = []
        host.startDocumentPick = { launched.append($0) }
        _ = host.pages.openPage(page("child"))
        host.handle(.frame)
        let child = try #require((host.pages.topPage as? AndroidTypedPage<State>)?.underlyingRuntime)
        open(child)
        host.handle(.frame)
        let oldID = try #require(launched.first?.id)
        _ = host.pages.handleBack()
        open(root)
        host.handle(.frame)
        let current = try #require(launched.last?.id)
        #expect(launched.count == 2 && current != oldID)
        #expect(!host.pages.deliverDocumentPick(oldID, .error("late reply")))
        #expect(host.pages.deliverDocumentPick(current, .cancelled))
        host.handle(.frame)
        #expect(root.state.answers == 2)
        #expect(root.state.errors.count == 1)
    }
}
