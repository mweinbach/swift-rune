import Foundation

enum TrayFileDrop {
    static func localPath(_ raw: String) -> String? {
        guard raw.prefix(7).lowercased() == "file://",
              !raw.utf8.contains(where: { $0 == 0 || $0 == 10 || $0 == 13 }) else { return nil }
        let rest = raw.dropFirst(7)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let host = rest[..<slash]
        guard host.isEmpty || host.lowercased() == "localhost" else { return nil }
        let component = rest[slash...].prefix { $0 != "?" && $0 != "#" }
        guard let path = String(component).removingPercentEncoding, path.hasPrefix("/"),
              !path.utf8.contains(0), !path.hasPrefix("/.file/id=") else { return nil }
        var result = path[...]
        let rootEnd = result.index(after: result.startIndex)
        while result.endIndex > rootEnd && result.last == "/" { result.removeLast() }
        return String(result)
    }

    static func files(_ strings: [String]) -> [URL] {
        var seen = Set<Data>()
        return strings.compactMap { raw in
            guard let path = localPath(raw), seen.insert(Data(path.utf8)).inserted else { return nil }
            return URL(fileURLWithPath: path, isDirectory: false)
        }
    }

    static func operation(mask: UInt) -> UInt {
        if mask & 1 != 0 { return 1 }
        return mask & 4
    }
}

#if os(macOS)
import AppKit

/// An opt-in drag destination over the status button. Normal mouse and
/// accessibility hit testing stay with the original button.
@MainActor final class TrayDropView: NSView {
    private weak var owner: SystemTray?

    init(button: NSView, owner: SystemTray) {
        self.owner = owner
        super.init(frame: button.bounds)
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
        button.addSubview(self)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { nil }

    func detach() {
        owner = nil
        unregisterDraggedTypes()
        removeFromSuperview()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func wantsPeriodicDraggingUpdates() -> Bool { false }

    static func read(_ board: NSPasteboard) -> [URL] {
        func resolve(_ value: String) -> String? {
            if TrayFileDrop.localPath(value) != nil { return value }
            // Finder can use a transient /.file/id= reference. Resolve it
            // locally before applying the same file-URL checks to the result.
            guard value.hasPrefix("file:///.file/id="), !value.utf8.contains(0),
                  let file = NSURL(string: value), let resolved = file.filePathURL else { return nil }
            return resolved.absoluteString
        }
        var values = board.pasteboardItems?.compactMap { $0.string(forType: .fileURL).flatMap(resolve) } ?? []
        if values.isEmpty, let raw = board.string(forType: .fileURL), let local = resolve(raw) {
            values.append(local)
        }
        return TrayFileDrop.files(values)
    }

    private func offer(_ sender: NSDraggingInfo) -> (NSDragOperation, [URL]) {
        offer(sender.draggingPasteboard, mask: sender.draggingSourceOperationMask)
    }

    func offer(_ board: NSPasteboard, mask: NSDragOperation) -> (NSDragOperation, [URL]) {
        guard let owner, owner.isVisible, owner.spec.acceptFileDrops else { return ([], []) }
        let op = TrayFileDrop.operation(mask: mask.rawValue)
        guard op != 0 else { return ([], []) }
        let files = Self.read(board)
        return files.isEmpty ? ([], []) : (NSDragOperation(rawValue: op), files)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { offer(sender).0 }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { offer(sender).0 }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { !offer(sender).0.isEmpty }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        performDrop(sender.draggingPasteboard, mask: sender.draggingSourceOperationMask)
    }

    func performDrop(_ board: NSPasteboard, mask: NSDragOperation) -> Bool {
        let files = offer(board, mask: mask).1
        guard !files.isEmpty, let owner else { return false }
        withExtendedLifetime(self) { owner.simulateEvent(.filesDropped(files)) }
        return true
    }
}
#endif
