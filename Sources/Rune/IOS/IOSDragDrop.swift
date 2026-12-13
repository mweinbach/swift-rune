import Foundation

struct IOSDragExport: Sendable {
    struct Representation: Equatable, Sendable {
        let type: String
        let data: Data
    }
    let files: [URL]
    let promises: [(file: PromisedFile, type: String)]
    let representations: [Representation]
    let title: String?
    let withinApp: Bool
    let allowsMove: Bool
    let preview: DragImage?

    init(_ item: DragItem) {
        files = item.files
        promises = item.promises.map { file in
            let inferred = IOSDropTypes.uti(extension: (file.name as NSString).pathExtension)
            return (file, file.mimeType.flatMap(IOSDropTypes.uti(mime:)) ?? inferred ?? "public.data")
        }
        withinApp = item.withinApp
        allowsMove = item.allowsMove
        preview = item.image
        let url = item.nativeWebURL.flatMap(ClipboardURIList.sanitizeURL).map(ClipboardURIList.percentEncodeNonASCII)
        title = url == nil ? nil : item.urlTitle
        var entries: [Representation] = []
        if let png = item.pngData { entries.append(.init(type: "public.png", data: png)) }
        if let url { entries.append(.init(type: "public.url", data: Data(url.utf8))) }
        if let text = item.text ?? url { entries.append(.init(type: "public.utf8-plain-text", data: Data(text.utf8))) }
        for part in item.customData where !part.mime.isEmpty {
            let type = IOSDropTypes.uti(mime: part.mime) ?? part.mime
            if !entries.contains(where: { $0.type == type }) {
                entries.append(.init(type: type, data: part.data))
            }
        }
        representations = entries
    }
}

struct IOSDropHover {
    enum Step: Equatable {
        case enter(IOSDropTypes.Plan)
        case move
    }

    struct Commit: Sendable {
        let point: Vec2
        let allowed: DragOperation
        let operation: DragOperation
    }

    private(set) var hovering = false
    private var last: DragOperation?

    static func allowed(_ move: Bool) -> DragOperation { move ? [.copy, .move] : .copy }

    mutating func update(_ plan: IOSDropTypes.Plan) -> Step? {
        guard plan.supported else { return nil }
        defer { hovering = true }
        return hovering ? .move : .enter(plan)
    }

    mutating func record(_ operation: DragOperation?) { last = operation }

    mutating func begin(at point: Vec2, allowsMove: Bool) -> Commit {
        let allowed = Self.allowed(allowsMove)
        let operation = last.flatMap { allowed.contains($0) && !$0.isEmpty ? $0 : nil } ?? .copy
        last = operation
        return Commit(point: point, allowed: allowed, operation: operation)
    }

    mutating func leave() -> Bool {
        defer { self = .init() }
        return hovering
    }
}

extension Runtime {
    /// UIDragInteraction can start a gesture before the pointer's ordinary
    /// drag threshold. Honor occlusion and stop at the first interactive
    /// child rather than lifting a draggable ancestor from underneath it.
    func beginDragOutAtWindow(_ point: Vec2) -> DragOutStart? {
        guard osDragSupported, !isPanicked, let pos = mapWindowPoint(point),
              pos.x >= 0, pos.y >= 0, pos.x < viewport.x, pos.y < viewport.y,
              blockingModal(at: pos) == nil,
              let hit = hitTest(at: pos, predicate: { self.admitsNodeHit($0) && !$0.isHidden }) else { return nil }
        var next: Int? = hit.node.index
        while let index = next, flatNodes.indices.contains(index) {
            let node = flatNodes[index]
            guard !node.isHidden, !node.effectiveInert, !isNodeDisabled(index),
                  hoverAllowed(index), !subtreeExiting(index) else { return nil }
            let handlers = node.el.handlers
            if handlers.dragOut != nil || node.el.attachedDragOutItem != nil {
                guard startDragOut(path: node.path, at: pos, now: currentTime, deferred: true) else { return nil }
                armedDragOut = nil
                return takeDragOut()
            }
            if handlers.hasPress || handlers.onDrag != nil || node.el.hasEditLens || node.el.isModal { return nil }
            next = node.ancestorIndex
        }
        return nil
    }

    func updateIOSDrop(_ step: IOSDropHover.Step, at point: Vec2, allowsMove: Bool) -> DragOperation? {
        let pos = mapWindowPoint(point)
        let meta = FileDragMeta(mods: .none, allowed: IOSDropHover.allowed(allowsMove), selected: nil)
        switch step {
        case .enter(let plan):
            let files = plan.paths.map { URL(fileURLWithPath: $0) }
            let payload: FileDragPayload = files.isEmpty ? .text : (plan.text ? .pathsAndText(files) : .paths(files))
            _ = dragPayload(payload, at: pos, meta: meta, at: currentTime)
        case .move:
            // Projection gaps leave the target without ending the native drag.
            _ = dragPayloadTo(pos, meta: meta, at: currentTime)
        }
        return evaluateDropOperation()
    }

    @discardableResult
    func deliverIOSDrop(_ data: IOSDropStaging.Result, commit: IOSDropHover.Commit) -> Bool {
        let point = mapWindowPoint(commit.point)
        let payload: ExternalDropContent
        switch (data.files.isEmpty, data.text) {
        case (true, nil):
            dragFilesLeave(at: currentTime)
            return false
        case (false, nil): payload = .paths(data.files)
        case (true, .some(let text)): payload = .text(text)
        case (false, .some(let text)): payload = .pathsAndText(data.files, text)
        }
        LaunchMarks.firstInput("drop")
        let meta = FileDragMeta(mods: .none, allowed: commit.allowed, selected: commit.operation)
        return dropPayload(payload, at: point, meta: meta, at: currentTime)
    }
}
