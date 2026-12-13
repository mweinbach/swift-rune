import Foundation
#if os(Windows) || os(Linux)
import Dispatch
#endif
import RuneMotion
import Testing
@testable import Rune

@Suite("Provider-backed file dialogs")
struct FileDialogHandleTests {
    private struct State {
        var handles: [RuneFileHandle] = []
        var paths: [String] = []
        var saved: SaveFileChoice?
        var delivered = 0
        var error: String?
        var photoError: PhotoPickerError?
    }

    private func makeRuntime() -> Runtime<State> {
        let runtime = Runtime(state: State(), viewport: Vec2(320, 200)) { _, _ in el() }
        _ = runtime.frame(at: 0)
        return runtime
    }

    @Test func providerBackedHandlesSurviveTheFrameAndIgnoreStaleAnswers() throws {
        let runtime = makeRuntime()
        runtime.update(at: 0.01) { _, tx in
            tx.pickFiles(FileDialogOptions(title: "Read").allowDirectories(true)) { (state: inout State, result, _) in
                state.delivered += 1
                state.handles = (try? result.get()) ?? []
            }
        }
        #expect(runtime.fileDialogMultiple && runtime.fileDialogHandles)
        let json = try #require(runtime.fileDialogJSON())
        #expect(json["multiple"] as? Bool == true)
        #expect(json["handles"] as? Bool == true)
        #expect(json["allowDirectories"] as? Bool == true)
        let pending = try #require(runtime.takeFileDialog())
        #expect(runtime.takeFileDialog() == nil)
        runtime.answerFileDialogHandles(pending.id + 1, .success(nil))
        #expect(runtime.fileDialogIsShowing)
        let bytes = RuneFileHandle.fromBytes(name: "a", bytes: Data([1]))
        let other = RuneFileHandle.fromPath("/tmp/other")
        try runtime.resolveFileDialogHandles([bytes, other])
        #expect(!runtime.fileDialogIsShowing)
        #expect(runtime.state.delivered == 0)
        runtime.answerFileDialogHandles(pending.id, .success(nil))
        _ = runtime.frame(at: 0.02)
        #expect(runtime.state.delivered == 1)
        #expect(runtime.state.handles.map(\.name) == ["a", "other"])
        try runtime.state.handles.first?.writeData(Data([7]))
        #expect(try bytes.readData() == Data([7]))
        #expect(throws: FileDialogError.self) { try runtime.resolveFileDialogHandles(nil) }
    }

    @Test func pathOnlyConsumersRefuseVirtualFilesWithoutLosingTheRequest() throws {
        let runtime = makeRuntime()
        runtime.update(at: 0.01) { _, tx in
            tx.openFile { (state: inout State, result, _) in
                if let url = try? result.get() { state.paths.append(url.path) }
            }
        }
        let pending = try #require(runtime.takeFileDialog())
        let virtual = RuneFileHandle.fromBytes(name: "private", bytes: Data())
        #expect(throws: FileDialogError("this file dialog requires local filesystem paths")) {
            try runtime.resolveFileDialogHandles([.fromPath("/tmp/a"), virtual])
        }
        #expect(runtime.fileDialog?.id == pending.id)
        try runtime.resolveFileDialogHandle(.fromPath("/tmp/local"))
        _ = runtime.frame(at: 0.02)
        #expect(runtime.state.paths == ["/tmp/local"])
    }

    @Test func legacyAndHandlePickersKeepAllSelectedPaths() throws {
        let runtime = makeRuntime()
        let urls = [URL(fileURLWithPath: "/tmp/a"), URL(fileURLWithPath: "/tmp/b")]
        runtime.update(at: 0.01) { _, tx in
            tx.pickFiles { (state: inout State, result, _) in state.handles = (try? result.get()) ?? [] }
        }
        try runtime.resolveFileDialogFiles(urls)
        _ = runtime.frame(at: 0.02)
        #expect(runtime.state.handles.compactMap(\.path) == urls.map(\.path))
        runtime.update(at: 0.03) { _, tx in
            tx.openFiles { (state: inout State, result, _) in state.paths = (try? result.get()) ?? [] }
        }
        #expect(runtime.fileDialogJSON()?["multiple"] as? Bool == true)
        let pending = try #require(runtime.takeHostedFileDialog())
        #expect(pending.multiple && !pending.handles)
        runtime.answerHostedFileDialog(pending, .success(.urls(urls)))
        #expect(runtime.state.paths == urls.map(\.path))
        #expect(!runtime.hasOpenFilesDialog())
    }

    @Test func saveChoiceMapsThroughTheOriginalFilterList() throws {
        let options = FileDialogOptions().filter("Bad", extensions: ["\0"])
            .filter("Images", extensions: ["*.png", "image/png"])
            .filterLabel("Output")
        for index in [nil, -1, 1, 2, 128] {
            let runtime = makeRuntime()
            runtime.update(at: 0.01) { _, tx in
                tx.saveFileWithFilter(options) { (state: inout State, result, _) in state.saved = try? result.get() }
            }
            #expect(runtime.fileDialogJSON()?["filterLabel"] as? String == "Output")
            let path = URL(fileURLWithPath: "/tmp/a.png")
            try runtime.resolveSaveFileDialog(SaveFileChoice(path: path, filterIndex: index))
            _ = runtime.frame(at: 0.02)
            #expect(runtime.state.saved?.path == path)
            #expect(runtime.state.saved?.filterIndex == (index == 1 ? 1 : nil))
        }
    }

    @Test func photosUseTheSameSlotWithSeparateDeliveryAndUnsupportedResults() throws {
        let runtime = makeRuntime()
        let options = PhotoPickerOptions().unlimited().filter(.imagesAndVideos).representation(.current)
        runtime.update(at: 0.01) { _, tx in
            tx.pickPhotos(options) { (state: inout State, result, _) in state.handles = (try? result.get()) ?? [] }
            tx.pickFile { (state: inout State, result, _) in
                if case .failure(let error) = result { state.error = error.message }
            }
        }
        let json = try #require(runtime.fileDialogJSON())
        #expect(json["kind"] as? String == "photos")
        #expect(json["filter"] as? String == "images-and-videos")
        #expect(json["selectionLimit"] == nil)
        #expect(json["multiple"] as? Bool == true)
        #expect(runtime.takeFileDialog() == nil)
        let pending = try #require(runtime.takePhotoPicker())
        #expect(pending.options == options)
        #expect(runtime.takePhotoPicker() == nil)
        runtime.answerPhotoPicker(pending.id, .success([.fromBytes(name: "a.jpg", bytes: Data([1]))]))
        _ = runtime.frame(at: 0.02)
        #expect(runtime.state.handles.first?.name == "a.jpg")
        #expect(runtime.state.error == "a file dialog is already open")
        runtime.update(at: 0.03) { _, tx in
            tx.pickPhotos { (state: inout State, result, _) in
                if case .failure(let error) = result { state.photoError = error }
            }
        }
        #expect(runtime.fileDialogJSON()?["selectionLimit"] as? Int == 1)
        #expect(runtime.takeHostedFileDialog() == nil)
        _ = runtime.frame(at: 0.04)
        #expect(runtime.state.photoError == .unsupported)
    }

    @Test func cancellationCompletesSingleMultiAndChainedRequests() throws {
        let runtime = makeRuntime()
        runtime.update(at: 0.01) { _, tx in
            tx.pickSaveFile { (state: inout State, result, tx) in
                if case .success(nil) = result { state.delivered += 1 }
                tx.pickFiles { (state: inout State, result, _) in
                    if case .success(nil) = result { state.delivered += 1 }
                }
            }
            tx.openFiles { (state: inout State, result, _) in
                if case .success(nil) = result { state.delivered += 1 }
            }
        }
        let pending = try #require(runtime.takeFileDialog())
        runtime.cancelFileDialogs(at: 0.02)
        runtime.answerFileDialogHandles(pending.id, .success([.fromPath("/tmp/stale")]))
        _ = runtime.frame(at: 0.03)
        #expect(runtime.state.delivered == 3)
        #expect(runtime.fileDialog == nil)
        #expect(!runtime.hasOpenFilesDialog())
    }

    @Test func iosRequestRetainsItsGuardedProviderUntilDelivered() throws {
        let runtime = makeRuntime()
        runtime.update(at: 0.01) { _, tx in
            tx.pickSaveFile { (state: inout State, result, _) in
                if let handle = try? result.get() { state.handles.append(handle) }
            }
        }
        let request = try #require(IOSPicker.takePick(runtime))
        #expect(request.kind == .save && request.handles && request.source == .handles)
        let handle = RuneFileHandle.fromBytes(name: "output", bytes: Data([5]))
        IOSPicker.deliver(.success(.handles([handle])), for: request, to: runtime)
        _ = runtime.frame(at: 0.02)
        #expect(try runtime.state.handles.first?.readData() == Data([5]))
    }

    @Test @MainActor func scriptedProvidersRejectAMismatchedRequestWithoutConsumingIt() async throws {
        let handle = RuneFileHandle.fromBytes(name: "a", bytes: Data())
        let dialog = FileDialog.scriptedHandles([(.open, true, [handle])])
        await #expect(throws: FileDialogError.self) { _ = try await dialog.pickFile() }
        #expect(try await dialog.pickFiles()?.first?.name == "a")
        let path = URL(fileURLWithPath: "/tmp/a")
        let save = FileDialog.scriptedSaves([SaveFileChoice(path: path, filterIndex: 0)])
        let choice = try await save.saveWithFilter(FileDialogOptions().filter("Text", extensions: ["txt"]))
        #expect(choice == SaveFileChoice(path: path, filterIndex: 0))
    }

    @Test func platformFilterNormalizationPreservesLabelsAndOriginalIndices() {
        let options = FileDialogOptions()
            .filter("Bad", extensions: ["", "a\0", "bad///mime"])
            .filter("", extensions: ["image/*", ".png", "*.png"])
            .filter("Plain", extensions: ["text/plain"])
            .filter("All", extensions: ["*", ".txt"])
        #expect(options.macFormats.map(\.index) == [1, 3])
        #expect(options.macFormats.first?.label == "*.png")
        #expect(options.macFormats.first?.allowedExtensions == ["png"])
        #expect(options.macFormats.last?.allowedExtensions == nil)
        #expect(options.macOpenExtensions == nil)
        #expect(options.macFilterLabel == "Format:")
        #expect(Win32FileDialog.formatFiltersIndexed(options).map(\.index) == [1, 3])
        #expect(Win32FileDialog.defaultSaveExtension(options) == "png")
        #expect(options.portalFilters.map(\.index) == [1, 2, 3])
        #expect(options.portalFilters.first?.label == "image/*, *.png, *.png")
        #expect(options.portalFilters.first?.patterns.first == .mime("image/*"))
        #expect(options.portalFilters.first?.patterns.last == .glob("*.[pP][nN][gG]"))
        #expect(FileDialogOptions.portalExtensionGlob("m[!az]2\\A?b") == "*.[mM][!az]2\\A?[bB]")
    }
}

#if os(Windows) || os(Linux)
extension FileDialogHandleTests {
    @Test func desktopPresenterDeliversOnlyThroughTheHostPump() throws {
        let runtime = makeRuntime()
        let presented = DispatchSemaphore(value: 0)
        let presenter = DesktopFileDialogPresenter { request, parent in
            defer { presented.signal() }
            guard request.kind == .open, request.handles, request.multiple, parent == 42 else {
                return .failure(FileDialogError("unexpected native request"))
            }
            return .success(.urls([URL(fileURLWithPath: "/tmp/a"), URL(fileURLWithPath: "/tmp/b")]))
        }
        runtime.update(at: 0.01) { _, tx in
            tx.pickFiles { (state: inout State, result, _) in state.handles = (try? result.get()) ?? [] }
        }
        presenter.pump(runtime: runtime, parent: 42, at: 0.02)
        try #require(presented.wait(timeout: .now() + 5) == .success)
        #expect(runtime.state.handles.isEmpty)
        let timeout = ProcessInfo.processInfo.systemUptime + 5
        while runtime.fileDialogIsShowing, ProcessInfo.processInfo.systemUptime < timeout {
            presenter.pump(runtime: runtime, parent: 42, at: 0.03)
        }
        _ = runtime.frame(at: 0.04)
        #expect(runtime.state.handles.map(\.name) == ["a", "b"])
    }
}
#endif
