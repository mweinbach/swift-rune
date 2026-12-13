import Foundation

extension IOSPicker {
    /// Mixed selections prefer the movie representation when a provider also
    /// advertises a poster image. The provider's own fallback remains usable.
    public static func preferredPhotoTypeIdentifier(
        filter: PhotoFilter, hasImage: Bool, hasMovie: Bool, firstRegistered: String?
    ) -> String {
        if filter != .images && hasMovie { return "public.movie" }
        if filter != .videos && hasImage { return "public.image" }
        if let firstRegistered, !firstRegistered.isEmpty { return firstRegistered }
        return "public.item"
    }

    /// Keep the user's title, but prefer the extension of the actual file.
    /// Photos may return JPEG bytes for an asset originally named *.heic.
    public static func resolvePhotoFileName(index: Int, suggestedName: String?, urlFileName: String?) -> String {
        let loaded = urlFileName.map(sanitizeFileName) ?? ""
        let suggested = suggestedName.map(sanitizeFileName) ?? ""
        if suggested.isEmpty { return loaded.isEmpty ? "photo-\(index + 1)" : loaded }
        let ext = (loaded as NSString).pathExtension
        guard !ext.isEmpty else { return suggested }
        let stem = (suggested as NSString).deletingPathExtension
        return (stem.isEmpty ? suggested : stem) + "." + ext
    }

    public static func photoMime(forExtension ext: String) -> String? {
        guard ext.utf8.count <= 4 else { return nil }
        switch ext.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "bmp": return "image/bmp"
        case "tif", "tiff": return "image/tiff"
        case "heic": return "image/heic"
        case "heif": return "image/heif"
        case "avif": return "image/avif"
        case "jxl": return "image/jxl"
        case "mov": return "video/quicktime"
        case "mp4", "m4v": return "video/mp4"
        case "avi": return "video/x-msvideo"
        default: return nil
        }
    }

    #if !os(WASI)
    /// NSItemProvider deletes its file as soon as the completion handler
    /// returns. Copy during that callback, on the provider's worker queue.
    static func copyToTempPhotoHandle(
        source: URL, displayName: String, root: URL = FileManager.default.temporaryDirectory
    ) throws -> RuneFileHandle {
        guard source.isFileURL else { throw FileDialogError("iOS photo picker returned a non-file URL") }
        let file = IOSPicker.sanitizeFileName(displayName)
        let name = file.isEmpty ? "photo" : file
        let directory = root.appendingPathComponent("rune-ios-photo-" + UUID().uuidString, isDirectory: true)
        let url = directory.appendingPathComponent(name, isDirectory: false)
        let manager = FileManager.default
        let attributes = try manager.attributesOfItem(atPath: source.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw FileDialogError("iOS photo picker did not return a regular file")
        }
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            try manager.copyItem(at: source, to: url)
            let copied = try manager.attributesOfItem(atPath: url.path)
            guard copied[.type] as? FileAttributeType == .typeRegular,
                  let bytes = copied[.size] as? NSNumber else {
                throw FileDialogError("could not read the copied photo")
            }
            let provider = IOSPhotoFileProvider(url: url, size: bytes.uint64Value)
            return .fromProvider(name: name, provider: provider)
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }
    #endif
}

#if !os(WASI)
private final class IOSPhotoFileProvider: StreamingFileHandleProvider, Sendable {
    let url: URL
    let mime: String?
    let size: UInt64?

    init(url: URL, size: UInt64) {
        self.url = url
        self.mime = IOSPicker.photoMime(forExtension: url.pathExtension)
        self.size = size
    }

    #if !os(WASI)
    func readRange(offset: UInt64, length: Int) throws -> Data {
        let handle = try Foundation.FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try RuneFileHandle.readFileRange(handle, offset: offset, length: length)
    }
    #endif

    func readData() throws -> Data { try Data(contentsOf: url) }
    func reader() throws -> RuneFileReader { try RuneFileReader(path: url, retaining: self) }

    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}
#endif

/// Item-provider callbacks finish on arbitrary queues. Publish the ordered
/// list once, after the whole selection has either loaded or failed.
final class IOSPhotoBatch: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Int
    private var slots: [Result<RuneFileHandle, PhotoPickerError>?]

    init(count: Int) {
        remaining = count
        slots = Array(repeating: nil, count: count)
    }

    var isActive: Bool { lock.withLock { remaining > 0 } }

    func cancel() {
        lock.withLock {
            remaining = 0
            slots.removeAll()
        }
    }

    func complete(index: Int, result: Result<RuneFileHandle, PhotoPickerError>) -> PhotoPickerResult? {
        let finished = lock.withLock { () -> [Result<RuneFileHandle, PhotoPickerError>?]? in
            guard remaining > 0, slots.indices.contains(index), slots[index] == nil else { return nil }
            slots[index] = result
            remaining -= 1
            guard remaining == 0 else { return nil }
            defer { slots.removeAll() }
            return slots
        }
        guard let finished else { return nil }
        var handles: [RuneFileHandle] = []
        handles.reserveCapacity(finished.count)
        for slot in finished {
            switch slot {
            case .success(let handle): handles.append(handle)
            case .failure(let error): return .failure(error)
            case nil: return .failure(.failed("photo picker finished with a missing asset result"))
            }
        }
        return .success(handles.isEmpty ? nil : handles)
    }
}

#if os(iOS) && canImport(PhotosUI)
import PhotosUI
import UIKit

@MainActor
final class IOSPhotoPickerCoordinator: NSObject, PHPickerViewControllerDelegate, UIAdaptivePresentationControllerDelegate {
    private var picker: PHPickerViewController?
    private var filter: PhotoFilter = .images
    private var batch: IOSPhotoBatch?
    private var loads: [Progress] = []
    private var completion: (@MainActor (PhotoPickerResult) -> Void)?

    var isPending: Bool { completion != nil }

    @discardableResult
    func pump<State>(
        _ runtime: Runtime<State>, from view: UIView, wake: @escaping @MainActor () -> Void
    ) -> Bool {
        guard !isPending, let request = runtime.takePhotoPicker() else { return false }
        guard let owner = IOSDocumentPickerCoordinator.presentingViewController(for: view) else {
            runtime.answerPhotoPicker(request.id, .failure(.failed("no iOS view controller available to present photo picker")))
            wake()
            return true
        }
        filter = request.options.filter
        var configuration = PHPickerConfiguration()
        configuration.selectionLimit = request.options.selectionLimit ?? 0
        configuration.preferredAssetRepresentationMode = request.options.representation == .compatible ? .compatible : .current
        switch filter {
        case .images: configuration.filter = .images
        case .videos: configuration.filter = .videos
        case .imagesAndVideos: configuration.filter = .any(of: [.images, .videos])
        }
        let picker = PHPickerViewController(configuration: configuration)
        self.picker = picker
        completion = { [weak runtime] result in
            runtime?.answerPhotoPicker(request.id, result)
            wake()
        }
        picker.delegate = self
        owner.present(picker, animated: true)
        picker.presentationController?.delegate = self
        return true
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        guard picker === self.picker, isPending, batch == nil else { return }
        self.picker = nil
        picker.presentationController?.delegate = nil
        picker.dismiss(animated: true)
        guard !results.isEmpty else { finish(.success(nil)); return }
        let batch = IOSPhotoBatch(count: results.count)
        self.batch = batch
        for (index, item) in results.enumerated() {
            let provider = item.itemProvider
            let suggested = provider.suggestedName
            let identifier = IOSPicker.preferredPhotoTypeIdentifier(
                filter: filter,
                hasImage: provider.hasItemConformingToTypeIdentifier("public.image"),
                hasMovie: provider.hasItemConformingToTypeIdentifier("public.movie"),
                firstRegistered: provider.registeredTypeIdentifiers.first
            )
            let progress = provider.loadFileRepresentation(forTypeIdentifier: identifier) {
                @Sendable [weak self] url, error in
                guard batch.isActive else { return }
                let item = Self.copyItem(url: url, error: error, suggested: suggested, index: index)
                guard let answer = batch.complete(index: index, result: item) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.batch === batch else { return }
                    self.finish(answer)
                }
            }
            loads.append(progress)
        }
    }

    nonisolated private static func copyItem(
        url: URL?, error: (any Error)?, suggested: String?, index: Int
    ) -> Result<RuneFileHandle, PhotoPickerError> {
        if let error { return .failure(.failed(error.localizedDescription)) }
        guard let url else { return .failure(.failed("iOS photo picker returned no file URL")) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = IOSPicker.resolvePhotoFileName(index: index, suggestedName: suggested, urlFileName: url.lastPathComponent)
        do { return .success(try IOSPicker.copyToTempPhotoHandle(source: url, displayName: name)) }
        catch { return .failure(.failed("failed to copy selected photo: \(error.localizedDescription)")) }
    }

    private func finish(_ result: PhotoPickerResult) {
        let callback = completion
        completion = nil
        picker = nil
        batch = nil
        loads.removeAll()
        callback?(result)
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard presentationController.presentedViewController === picker else { return }
        finish(.success(nil))
    }

    func shutdown() {
        batch?.cancel()
        batch = nil
        for load in loads { load.cancel() }
        loads.removeAll()
        picker?.delegate = nil
        picker?.presentationController?.delegate = nil
        picker?.dismiss(animated: false)
        picker = nil
        completion = nil
    }
}
#endif
