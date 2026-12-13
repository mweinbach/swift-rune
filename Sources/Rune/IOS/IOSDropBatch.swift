#if !os(WASI)
import Foundation

/// Item providers can finish in any order on arbitrary queues. Their
/// temporary URLs are valid only during the callback. Finish the copy there
/// and publish one ordered result after the last provider has completed.
final class IOSDropBatch: @unchecked Sendable {
    typealias Item = IOSDropTypes.Item
    private let lock = NSLock()
    private var staging: IOSDropStaging
    private var folder: URL?
    private var remaining: Set<Int>
    private var retrying: Set<Int> = []
    private var items: [IOSDropStaging.Loaded?]
    private var sent = false
    private let ready: @Sendable () -> Void

    init(count: Int, budget: Int = IOSDropTypes.batchLimit, ready: @escaping @Sendable () -> Void) {
        let count = min(max(0, count), IOSDropTypes.maxItems)
        remaining = Set(0..<count)
        items = Array(repeating: nil, count: count)
        staging = IOSDropStaging(remaining: budget)
        self.ready = ready
    }

    deinit {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func directory() throws -> URL {
        if let folder { return folder }
        let path = try IOSDropStaging.directory()
        folder = path
        return path
    }

    private enum Resolution { case pending, retry, complete }

    private func resolve(_ index: Int, retry: (() -> Void)? = nil, _ work: () throws -> IOSDropStaging.Loaded?) {
        let result = lock.withLock { () -> Resolution in
            guard remaining.contains(index), retry == nil || !retrying.contains(index) else { return .pending }
            items[index] = try? work()
            if items[index] == nil, retry != nil {
                retrying.insert(index)
                return .retry
            }
            remaining.remove(index)
            return remaining.isEmpty ? .complete : .pending
        }
        // A provider may finish synchronously, even on this thread.
        switch result {
        case .pending: break
        case .retry: retry?()
        case .complete: ready()
        }
    }

    func receive(_ file: URL?, at index: Int, item: Item, retryImage: (() -> Void)? = nil) {
        resolve(index, retry: item.kind == .image ? retryImage : nil) {
            guard let file else { return nil }
            let dir = try directory()
            let name = IOSDropStaging.filename(at: index, suggested: item.name,
                                               source: file.lastPathComponent, fallback: item.suffix)
            return .file(try staging.copy(file, name: name, in: dir, limit: IOSDropTypes.fileLimit))
        }
    }

    func receive(_ data: Data?, at index: Int, item: Item) {
        resolve(index) {
            guard let data else { return nil }
            switch item.kind {
            case .text, .url:
                return staging.decode(data, url: item.kind == .url).map(IOSDropStaging.Loaded.text)
            case .file, .image:
                let dir = try directory()
                let name = IOSDropStaging.filename(at: index, suggested: item.name, source: nil, fallback: item.suffix)
                let cap = item.kind == .image ? IOSDropTypes.imageLimit : IOSDropTypes.fileLimit
                return .file(try staging.stage(data, name: name, in: dir, limit: cap))
            }
        }
    }

    func take() -> IOSDropStaging.Result? {
        lock.withLock {
            guard !sent, remaining.isEmpty else { return nil }
            sent = true
            let result = IOSDropStaging.Result(items)
            if !result.files.isEmpty { folder = nil }
            items.removeAll()
            return result
        }
    }
}
#endif
