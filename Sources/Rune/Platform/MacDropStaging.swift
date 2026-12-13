#if !os(WASI)
import Foundation

/// Snapshot data while AppKit still owns the pasteboard item. No Objective-C
/// objects cross the boundary to the TIFF conversion and file-write queue.
internal enum MacDropEntry: Sendable, Equatable {
    case file(URL)
    case image(uti: String, stem: String, data: Data)

    var fileURL: URL? {
        if case .file(let url) = self { return url }
        return nil
    }

    func writeImage(in directory: URL) -> URL? {
        guard case .image(let uti, let stem, let bytes) = self,
              let type = DropTempNaming.imageExtension(forUTI: uti), !bytes.isEmpty else { return nil }
        let payload: Data
        if type.needsPNGConversion {
            #if canImport(ImageIO)
            guard let image = AppleClipboardRaster.png(bytes, limit: AppleClipboardRaster.tiffLimit) else { return nil }
            payload = image.pngData
            #else
            return nil
            #endif
        } else { payload = bytes }
        let existing = Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
        let name = DropTempNaming.freeName(stem: stem, ext: type.ext, existing: existing)
        let target = directory.appendingPathComponent(name)
        do {
            try payload.write(to: target, options: .withoutOverwriting)
            return target
        } catch { return nil }
    }

    static func materialize(_ entries: [Self], directory: () -> URL?) -> [URL] {
        var folder: URL?
        var attempted = false
        var files: [URL] = []
        for entry in entries {
            if let file = entry.fileURL { files.append(file); continue }
            if !attempted {
                folder = directory()
                attempted = true
            }
            if let folder, let image = entry.writeImage(in: folder) { files.append(image) }
        }
        return files
    }
}
#endif

#if os(macOS)
import AppKit
import RuneMotion

internal protocol MacOSDropTarget: AnyObject {
    func nativeDrop(
        _ phase: NativeDropPhase, at point: Vec2, files: [DroppedFile], text: String?,
        meta: FileDragMeta, at now: Double
    ) -> DragOperation?
}

extension Runtime: MacOSDropTarget {}

/// File and text destinations share the hit-test decision of Runtime. No
/// text or image bytes are requested merely to highlight a hover target.
@MainActor
internal final class MacOSDropDestination {
    private var accepted = false
    private var active = false
    private var hasText = false
    private var hasFiles = false

    // Occluded and minimized windows still own input, ordered-out ones
    // do not. File promises can resolve long after performDragOperation.
    private static func shown(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return window.isVisible || window.isMiniaturized
    }

    func hover(_ sender: NSDraggingInfo, target: AnyObject, at point: Vec2, now: Double, entering: Bool) -> NSDragOperation {
        guard let runtime = target as? any MacOSDropTarget else { return [] }
        guard Self.shown(sender.draggingDestinationWindow) else { leave(target, now: now); return [] }
        let meta = FileDragMeta(mods: MacOSKeyMapper.mods(from: NSEvent.modifierFlags))
        let allowed = MacOSDropReader.operation(forSourceMask: sender.draggingSourceOperationMask.rawValue)
        guard allowed != 0 else { leave(target, now: now); return [] }
        let operation: DragOperation?
        if entering || !active {
            let urls = MacOSDropReader.hoverURLs(from: sender)
            hasFiles = !urls.isEmpty
            hasText = MacOSDropReader.hasText(sender.draggingPasteboard)
            guard hasText || hasFiles else { leave(target, now: now); return [] }
            active = true
            operation = runtime.nativeDrop(.enter, at: point, files: urls.map { DroppedFile(url: $0) },
                                           text: hasText ? "" : nil, meta: meta, at: now)
        } else {
            operation = runtime.nativeDrop(.move, at: point, files: [], text: nil, meta: meta, at: now)
        }
        accepted = operation != nil
        return accepted ? NSDragOperation(rawValue: allowed) : []
    }

    func leave(_ target: AnyObject, now: Double) {
        guard active else { return }
        active = false
        accepted = false
        _ = (target as? any MacOSDropTarget)?.nativeDrop(.leave, at: Vec2(0, 0), files: [], text: nil,
                                                        meta: .copyDefault, at: now)
    }

    var ready: Bool { active && accepted }

    func drop(
        _ sender: NSDraggingInfo, target: AnyObject, at point: Vec2,
        now: @escaping @MainActor () -> Double, changed: @escaping @MainActor () -> Void
    ) -> Bool {
        let window = sender.draggingDestinationWindow
        guard ready, Self.shown(window), let runtime = target as? any MacOSDropTarget else {
            leave(target, now: now())
            return false
        }
        let meta = FileDragMeta(mods: MacOSKeyMapper.mods(from: NSEvent.modifierFlags), selected: .copy)
        let text = hasText ? MacOSDropReader.text(sender.draggingPasteboard) : nil
        active = false
        accepted = false
        if !hasFiles {
            let held = runtime.nativeDrop(.drop, at: point, files: [], text: text, meta: meta, at: now())
            changed()
            return held != nil
        }
        MacOSDropReader.dropURLs(from: sender) { [weak runtime, weak window] urls in
            guard let runtime else { return }
            guard Self.shown(window) else {
                _ = runtime.nativeDrop(.leave, at: .zero, files: [], text: nil, meta: .copyDefault, at: now())
                return
            }
            _ = runtime.nativeDrop(.drop, at: point, files: urls.map { DroppedFile(url: $0) },
                                   text: text, meta: meta, at: now())
            changed()
        }
        return true
    }
}

extension MacOSDropReader {
    static func hasText(_ board: NSPasteboard) -> Bool {
        let plain = NSPasteboard.PasteboardType(MacDragPasteboard.plain)
        return board.pasteboardItems?.contains { $0.types.contains(.string) || $0.types.contains(plain) } ?? false
    }

    static func text(_ board: NSPasteboard) -> String? {
        let plain = NSPasteboard.PasteboardType(MacDragPasteboard.plain)
        return MacDragPasteboard.joinedText((board.pasteboardItems ?? []).map {
            $0.string(forType: .string) ?? $0.string(forType: plain)
        })
    }

    static func stageImage(_ item: NSPasteboardItem, uti: String) -> MacDropEntry? {
        guard let bytes = item.data(forType: NSPasteboard.PasteboardType(uti)) else { return nil }
        let stem = item.string(forType: .URL).flatMap(DropTempNaming.urlStem(fromURLString:)) ?? "Image"
        return .image(uti: uti, stem: stem, data: bytes)
    }
}
#endif
