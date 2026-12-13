import Foundation

/// A chosen destination and the zero-based save format selected in the dialog.
/// A backend without a format selector leaves `filterIndex` unset.
public struct SaveFileChoice: Sendable, Equatable {
    public var path: URL
    public var filterIndex: Int?

    public init(path: URL, filterIndex: Int? = nil) {
        self.path = path
        self.filterIndex = filterIndex
    }

    internal func normalized(for options: FileDialogOptions) -> Self {
        guard let filterIndex, options.filters.indices.contains(filterIndex) else {
            return Self(path: path)
        }
        return self
    }
}

public typealias SaveFileDialogResult = Result<SaveFileChoice?, FileDialogError>

public enum PhotoFilter: String, Equatable, Sendable {
    case images, videos
    case imagesAndVideos = "images-and-videos"
}

public enum PhotoRepresentation: String, Equatable, Sendable {
    case compatible, current
}

public struct PhotoPickerOptions: Equatable, Sendable {
    public var filter: PhotoFilter
    /// Nil permits an unlimited selection. A finite limit is always positive.
    public private(set) var selectionLimit: Int?
    public var representation: PhotoRepresentation

    public init(
        filter: PhotoFilter = .images,
        selectionLimit: Int? = 1,
        representation: PhotoRepresentation = .compatible
    ) {
        self.filter = filter
        self.selectionLimit = selectionLimit.map { max(1, $0) }
        self.representation = representation
    }

    public func filter(_ value: PhotoFilter) -> Self {
        var options = self
        options.filter = value
        return options
    }

    public func selectionLimit(_ limit: Int?) -> Self {
        var options = self
        options.selectionLimit = limit.map { max(1, $0) }
        return options
    }

    public func unlimited() -> Self { selectionLimit(nil) }

    public func representation(_ value: PhotoRepresentation) -> Self {
        var options = self
        options.representation = value
        return options
    }

    public var isMultiple: Bool { selectionLimit != 1 }

    public func toJSONObject() -> [String: Any] {
        var json: [String: Any] = [
            "kind": "photos",
            "filter": filter.rawValue,
            "representation": representation.rawValue,
            "handles": true,
        ]
        if let selectionLimit { json["selectionLimit"] = selectionLimit }
        if isMultiple { json["multiple"] = true }
        return json
    }
}

public enum PhotoPickerError: Error, Sendable, Equatable, CustomStringConvertible {
    case unsupported
    case failed(String)

    public var description: String {
        switch self {
        case .unsupported: "photo library picker is not supported on this platform"
        case .failed(let message): message
        }
    }
}

public typealias PhotoPickerResult = Result<[RuneFileHandle]?, PhotoPickerError>

/// Keep provider-backed handles alive until the answer reaches the transaction.
/// Path and handle APIs share the same slot, cancellation and stale-ID checks.
internal enum RuntimeFileDialogAnswer: Sendable {
    case urls([URL]?)
    case handles([RuneFileHandle]?)
    case saved(SaveFileChoice?)
    case unsupported

    var urls: [URL]? {
        switch self {
        case .urls(let urls): urls
        case .handles(let handles): handles?.compactMap { $0.path.map { URL(fileURLWithPath: $0) } }
        case .saved(let choice): choice.map { [$0.path] }
        case .unsupported: nil
        }
    }

    var handles: [RuneFileHandle]? {
        if case .handles(let handles) = self { return handles }
        return urls?.map { .fromPath($0) }
    }

    var saveChoice: SaveFileChoice? {
        if case .saved(let choice) = self { return choice }
        return urls?.first.map { SaveFileChoice(path: $0) }
    }
}

internal typealias RuntimeFileDialogResult = Result<RuntimeFileDialogAnswer, FileDialogError>
internal typealias RuntimeFileDialogCallback = (inout Any, RuntimeFileDialogResult, inout Tx) -> Void

extension Tx {
    /// Ask the host to pick one readable file, including provider-backed files without a path.
    public mutating func pickFile<State>(
        _ options: FileDialogOptions = FileDialogOptions(),
        _ onAnswer: @escaping (inout State, FileHandleResult, inout Tx) -> Void
    ) {
        enqueuePicker(kind: .open, options: options, handles: true) { (state: inout State, result: RuntimeFileDialogResult, tx: inout Tx) in
            onAnswer(&state, result.map { $0.handles?.first }, &tx)
        }
    }

    public mutating func pickFiles<State>(
        _ options: FileDialogOptions = FileDialogOptions(),
        _ onAnswer: @escaping (inout State, FileHandlesResult, inout Tx) -> Void
    ) {
        enqueuePicker(kind: .open, options: options, handles: true, multiple: true) { (state: inout State, result: RuntimeFileDialogResult, tx: inout Tx) in
            onAnswer(&state, result.map(\.handles), &tx)
        }
    }

    public mutating func pickSaveFile<State>(
        _ options: FileDialogOptions = FileDialogOptions(),
        _ onAnswer: @escaping (inout State, FileHandleResult, inout Tx) -> Void
    ) {
        enqueuePicker(kind: .save, options: options, handles: true) { (state: inout State, result: RuntimeFileDialogResult, tx: inout Tx) in
            onAnswer(&state, result.map { $0.handles?.first }, &tx)
        }
    }

    public mutating func saveFileWithFilter<State>(
        _ options: FileDialogOptions = FileDialogOptions(),
        _ onAnswer: @escaping (inout State, SaveFileDialogResult, inout Tx) -> Void
    ) {
        enqueuePicker(kind: .save, options: options) { (state: inout State, result: RuntimeFileDialogResult, tx: inout Tx) in
            onAnswer(&state, result.map(\.saveChoice), &tx)
        }
    }

    public mutating func pickPhotos<State>(
        _ options: PhotoPickerOptions = PhotoPickerOptions(),
        _ onAnswer: @escaping (inout State, PhotoPickerResult, inout Tx) -> Void
    ) {
        enqueuePicker(
            kind: .open, options: FileDialogOptions(), handles: true,
            multiple: options.isMultiple, photos: options
        ) { (state: inout State, result: RuntimeFileDialogResult, tx: inout Tx) in
            let photos: PhotoPickerResult
            switch result {
            case .success(.unsupported): photos = .failure(.unsupported)
            case .failure(let error): photos = .failure(.failed(error.message))
            case .success(let answer):
                photos = .success(answer.handles.flatMap { $0.isEmpty ? nil : $0 })
            }
            onAnswer(&state, photos, &tx)
        }
    }

    internal mutating func enqueuePicker<State>(
        kind: FileDialogKind, options: FileDialogOptions, handles: Bool = false,
        multiple: Bool = false, photos: PhotoPickerOptions? = nil,
        _ onAnswer: @escaping (inout State, RuntimeFileDialogResult, inout Tx) -> Void
    ) {
        var options = options
        options.allowsMultipleSelection = multiple
        let request = ErasedFileDialogRequest(
            kind: kind, options: options, handles: handles, photos: photos
        ) { anyState, result, tx in
            guard var typed = anyState as? State else { return }
            onAnswer(&typed, result, &tx)
            anyState = typed
        }
        var actions = (runtimeActions["erasedActions"] as? [ErasedRuntimeAction]) ?? []
        actions.append(.fileDialog(request))
        runtimeActions["erasedActions"] = actions
    }
}

extension Runtime {
    public var fileDialogMultiple: Bool { fileDialog?.multiple ?? hasOpenFilesDialog() }
    public var fileDialogHandles: Bool { fileDialog?.handles ?? false }

    public func takePhotoPicker() -> (id: UInt64, options: PhotoPickerOptions)? {
        guard case .requested(let entry) = runtimeFileDialogState, let photos = entry.pending.photos else { return nil }
        runtimeFileDialogState = .showing(entry)
        return (entry.pending.id, photos)
    }

    public func answerFileDialogHandles(_ id: UInt64, _ result: FileHandlesResult) {
        finishFileDialog(id, result.map(RuntimeFileDialogAnswer.handles))
    }

    public func answerPhotoPicker(_ id: UInt64, _ result: PhotoPickerResult) {
        guard fileDialog?.photos != nil else { return }
        switch result {
        case .failure(.unsupported): finishFileDialog(id, .success(.unsupported))
        case .failure(.failed(let why)): finishFileDialog(id, .failure(FileDialogError(why)))
        case .success(let handles): answerFileDialogHandles(id, .success(handles))
        }
    }

    public func resolveFileDialogHandle(_ handle: RuneFileHandle?) throws {
        try resolveFileDialogHandles(handle.map { [$0] })
    }

    public func resolveFileDialogHandles(_ handles: [RuneFileHandle]?) throws {
        guard fileDialog != nil || hasOpenFilesDialog() else { throw FileDialogError("no file dialog is open") }
        if !fileDialogHandles, handles?.contains(where: { $0.path == nil }) == true {
            throw FileDialogError("this file dialog requires local filesystem paths")
        }
        if let pending = fileDialog {
            answerFileDialogHandles(pending.id, .success(handles))
        } else {
            try resolveFileDialogFiles(RuntimeFileDialogAnswer.handles(handles).urls)
        }
    }

    public func resolveSaveFileDialog(_ choice: SaveFileChoice?) throws {
        guard let pending = fileDialog else { throw FileDialogError("no file dialog is open") }
        finishFileDialog(pending.id, .success(.saved(choice?.normalized(for: pending.options))))
    }

    /// The existing openFiles queue delivers callbacks immediately. Only expose one
    /// request at a time to a modal host, while retaining that callback contract.
    internal func takeHostedFileDialog(at now: Double? = nil) -> FileDialogPending? {
        guard !OffscreenScope.dialogsSuppressed else { return nil }
        if let photo = takePhotoPicker() {
            answerPhotoPicker(photo.id, .failure(.unsupported))
            return nil
        }
        if let pending = takeFileDialog() { return pending }
        guard !fileDialogIsShowing else { return nil }
        let batch = takeOpenFiles()
        guard let first = batch.first else { return nil }
        for other in batch.dropFirst() {
            resolveOpenFiles(other.id, result: .failure(FileDialogError("a file dialog is already open")), at: now)
        }
        var options = first.options
        options.allowsMultipleSelection = true
        var pending = FileDialogPending(id: first.id, kind: .open, options: options)
        pending.legacyOpenFiles = true
        return pending
    }

    internal func answerHostedFileDialog(
        _ pending: FileDialogPending, _ result: RuntimeFileDialogResult, at now: Double? = nil
    ) {
        if pending.legacyOpenFiles {
            resolveOpenFiles(pending.id, result: result.map { $0.urls?.map(\.path) }, at: now)
        } else {
            finishFileDialog(pending.id, result)
        }
    }
}
