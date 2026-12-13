#if os(iOS) && canImport(UIKit)
import UIKit

/// The provider may run its writer after UIKit has ended the drag session.
/// A cancelled drag cannot start a new writer.
private final class IOSDragSource: @unchecked Sendable {
    let path: String
    let plan: IOSDragExport
    private let lock = NSLock()
    private var cancelled = false

    init(_ start: DragOutStart) {
        path = start.path
        plan = IOSDragExport(start.item)
    }

    func cancel() { lock.withLock { cancelled = true } }

    nonisolated func writer(_ file: PromisedFile) throws -> URL {
        guard lock.withLock({ !cancelled }) else { throw CancellationError() }
        let folder = try IOSDropStaging.directory()
        do {
            let url = folder.appendingPathComponent(file.name)
            try file.fulfill(to: url)
            return url
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    @MainActor func items() -> [UIDragItem] {
        var result: [UIDragItem] = []
        for file in plan.files {
            if let provider = NSItemProvider(contentsOf: file) {
                provider.suggestedName = file.lastPathComponent
                result.append(UIDragItem(itemProvider: provider))
            }
        }
        for (file, type) in plan.promises {
            let provider = NSItemProvider()
            provider.suggestedName = file.name
            provider.registerFileRepresentation(forTypeIdentifier: type, fileOptions: [], visibility: .all) {
                [self] completion in
                do { completion(try writer(file), false, nil) }
                catch { completion(nil, false, error) }
                return nil
            }
            result.append(UIDragItem(itemProvider: provider))
        }
        if !plan.representations.isEmpty {
            let provider = NSItemProvider()
            provider.suggestedName = plan.title
            for rep in plan.representations {
                provider.registerDataRepresentation(forTypeIdentifier: rep.type, visibility: .all) { completion in
                    completion(rep.data, nil)
                    return nil
                }
            }
            result.append(UIDragItem(itemProvider: provider))
        }
        if let first = result.first, let preview = plan.preview {
            let png = preview.pngData ?? ClipboardImage.encodeRGBAAsPNG(
                width: Int(preview.width), height: Int(preview.height), rgba: preview.rgba)
            if let png, let image = UIImage(data: png) {
                first.previewProvider = {
                    let imageView = UIImageView(image: image)
                    if let size = preview.pointsSize, size.x.isFinite, size.y.isFinite, size.x > 0, size.y > 0 {
                        imageView.frame = CGRect(x: 0, y: 0, width: CGFloat(size.x), height: CGFloat(size.y))
                    }
                    return UIDragPreview(view: imageView)
                }
            }
        }
        return result
    }
}

/// UIKit owns item providers. A fallback from missing image files to an
/// in-memory image can be initiated from a provider's completion queue.
private final class IOSItemProvider: @unchecked Sendable {
    let provider: NSItemProvider
    let item: IOSDropTypes.Item

    init?(_ provider: NSItemProvider) {
        guard let item = IOSDropTypes.classify(provider.registeredTypeIdentifiers, name: provider.suggestedName,
            provider: { provider.hasItemConformingToTypeIdentifier($0) }) else { return nil }
        self.item = item
        self.provider = provider
    }

    func load(at index: Int, into batch: IOSDropBatch) {
        switch item.kind {
        case .file, .image:
            provider.loadFileRepresentation(forTypeIdentifier: item.type) { [weak batch, self] url, error in
                guard let batch else { return }
                let source = error == nil ? url : nil
                let scoped = source?.startAccessingSecurityScopedResource() == true
                defer { if scoped { source?.stopAccessingSecurityScopedResource() } }
                batch.receive(source, at: index, item: item) { [self] in
                    self.loadData(at: index, into: batch)
                }
            }
        case .text, .url:
            loadData(at: index, into: batch)
        }
    }

    private func loadData(at index: Int, into batch: IOSDropBatch) {
        provider.loadDataRepresentation(forTypeIdentifier: item.type) { [weak batch, item] data, error in
            batch?.receive(error == nil ? data : nil, at: index, item: item)
        }
    }
}

@MainActor
final class IOSDragDropDelegate: NSObject, UIDragInteractionDelegate, UIDropInteractionDelegate {
    private var hover = IOSDropHover()
    private var source: IOSDragSource?
    private var batches: [UUID: IOSDropBatch] = [:]
    private var drag: ((Vec2) -> DragOutStart?)?
    private var end: ((String, DragOutcome) -> Void)?
    private var hasTargets: (() -> Bool)?
    private var update: ((IOSDropHover.Step, Vec2, Bool) -> DragOperation?)?
    private var leave: (() -> Void)?
    private var deliver: ((IOSDropStaging.Result, IOSDropHover.Commit) -> Void)?

    func attach<State>(to view: RuneIOSView<State>) {
        view.runtime.setOsDrag(true)
        drag = { [weak view] point in
            guard let view, view.window != nil, view.lifetime.isWakeAlive else { return nil }
            let start = InputTime.scope(at: RuneExecutionContext.hostUptime) {
                view.runtime.beginDragOutAtWindow(point)
            }
            if start != nil { view.wake() }
            return start
        }
        end = { [weak view] path, outcome in
            guard let view, view.lifetime.isWakeAlive else { return }
            view.runtime.queueDragEnd(path: path, outcome)
            view.wake()
        }
        hasTargets = { [weak view] in
            guard let view, view.window != nil, view.lifetime.isWakeAlive else { return false }
            return view.runtime.hasDropTargets()
        }
        update = { [weak view] step, point, move in
            guard let view, view.window != nil, view.lifetime.isWakeAlive else { return nil }
            let operation = InputTime.scope(at: RuneExecutionContext.hostUptime) {
                view.runtime.updateIOSDrop(step, at: point, allowsMove: move)
            }
            view.wake()
            return operation
        }
        leave = { [weak view] in
            guard let view, view.lifetime.isWakeAlive else { return }
            InputTime.scope(at: RuneExecutionContext.hostUptime) {
                view.runtime.dragFilesLeave(at: view.runtime.currentTime)
            }
            view.wake()
        }
        deliver = { [weak view] result, commit in
            guard let view, view.window != nil, view.lifetime.isWakeAlive else { return }
            _ = InputTime.scope(at: RuneExecutionContext.hostUptime) {
                view.runtime.deliverIOSDrop(result, commit: commit)
            }
            view.wake()
        }
        let outbound = UIDragInteraction(delegate: self)
        outbound.isEnabled = true
        view.addInteraction(outbound)
        view.addInteraction(UIDropInteraction(delegate: self))
    }

    func clear() {
        batches.removeAll()
        if hover.leave() { leave?() }
        closeSource(.cancelled)
    }

    private func closeSource(_ outcome: DragOutcome) {
        guard let active = source else { return }
        source = nil
        if outcome == .cancelled { active.cancel() }
        end?(active.path, outcome)
    }

    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession) -> [UIDragItem] {
        guard let view = interaction.view, source == nil else { return [] }
        let point = session.location(in: view)
        guard let start = drag?(Vec2(Float(point.x), Float(point.y))) else { return [] }
        let current = IOSDragSource(start)
        let result = current.items()
        guard !result.isEmpty else { end?(start.path, .cancelled); return [] }
        source = current
        session.localContext = current
        return result
    }

    func dragInteraction(_ interaction: UIDragInteraction, sessionAllowsMoveOperation session: any UIDragSession) -> Bool {
        (session.localContext as? IOSDragSource)?.plan.allowsMove == true
    }

    func dragInteraction(_ interaction: UIDragInteraction, session: any UIDragSession,
                         didEndWith operation: UIDropOperation) {
        guard let finished = session.localContext as? IOSDragSource, finished === source else { return }
        closeSource(operation == .move ? .moved : operation == .copy ? .copied : .cancelled)
        session.localContext = nil
    }

    private func providers(_ session: any UIDropSession) -> [IOSItemProvider] {
        session.items.prefix(IOSDropTypes.maxItems).compactMap { IOSItemProvider($0.itemProvider) }
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession) -> Bool {
        guard hasTargets?() == true else { return false }
        let local = session.localDragSession
        return IOSDropTypes.canHandle(hasTargets: true, local: local != nil,
            withinApp: (local?.localContext as? IOSDragSource)?.plan.withinApp == true,
            supported: !providers(session).isEmpty)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
        guard let view = interaction.view, let step = hover.update(.init(providers(session).map(\.item)))
        else { return UIDropProposal(operation: .cancel) }
        let point = session.location(in: view)
        let operation = update?(step, Vec2(Float(point.x), Float(point.y)), session.allowsMoveOperation)
        hover.record(operation)
        return UIDropProposal(operation: operation == .move ? .move : operation == nil ? .cancel : .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession) {
        if hover.leave() { leave?() }
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession) {
        if hover.leave() { leave?() }
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
        guard let view = interaction.view else { return }
        let point = session.location(in: view)
        let commit = hover.begin(at: Vec2(Float(point.x), Float(point.y)), allowsMove: session.allowsMoveOperation)
        let providers = providers(session)
        guard !providers.isEmpty else { clear(); return }
        let id = UUID()
        let batch = IOSDropBatch(count: providers.count) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let result = self.batches.removeValue(forKey: id)?.take() else { return }
                self.deliver?(result, commit)
            }
        }
        batches[id] = batch
        for (index, provider) in providers.enumerated() { provider.load(at: index, into: batch) }
    }
}
#endif
