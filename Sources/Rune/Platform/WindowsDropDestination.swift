#if os(Windows)
import Foundation
import CRuneWin32

extension Win32DropSession {
    /// Translate one synchronous IDropTarget callback. No access to the COM
    /// object or its borrowed buffers escapes this scope.
    internal static func dispatch<State>(
        _ phase: NativeDropPhase, offer: UnsafePointer<RuneWinDropOffer>,
        runtime: Runtime<State>, point: Vec2, mods: Mods, at now: Double
    ) -> Int32 {
        let data = offer.pointee
        let operations = DragOperations(rawValue: UInt8(truncatingIfNeeded: data.allowed & 7))
        let selected = DragOperation(rawValue: UInt8(truncatingIfNeeded: data.selected & 7))
        var modifiers = mods
        modifiers.cmd = mods.ctrl
        let meta = FileDragMeta(mods: modifiers, allowed: operations, selected: selected.isEmpty ? nil : selected)
        var files: [DroppedFile] = []
        var staging: URL?
        if let paths = data.paths {
            for i in 0..<Int(data.path_count) {
                guard let path = paths[i] else { continue }
                files.append(DroppedFile(path: String(decodingCString: path, as: UTF16.self)))
            }
        }
        if let bytes = data.descriptors, data.descriptor_bytes >= 4 {
            let group = Win32PromisedFiles(Data(bytes: bytes, count: Int(data.descriptor_bytes)))
            let single: Int32 = group.totalDescriptors == 1 ? 1 : 0
            if let first = group.entries.first,
               rune_win_drop_has_contents(offer, first.index, single) != 0 {
                if phase == .enter {
                    files += group.entries.map { DroppedFile(path: $0.name, sizeBytes: $0.size) }
                } else if phase == .drop, !selected.isEmpty {
                    let batch = group.materialize { entry, destination in
                        guard let path = destination.withUnsafeFileSystemRepresentation({ $0.map(String.init(cString:)) }) else {
                            return false
                        }
                        let wide = Array(path.replacingOccurrences(of: "/", with: "\\").utf16) + [0]
                        return rune_win_drop_write_contents(
                            offer, entry.index, single, entry.size == nil ? 0 : 1, entry.size ?? 0, wide
                        ) != 0
                    }
                    staging = batch.directory
                    files += batch.files.map { DroppedFile(url: $0) }
                }
            }
        }
        // QueryGetData, GetData and IStream::Read can pump the message loop.
        // A nested enter, leave or unregister supersedes this borrowed offer.
        guard rune_win_drop_is_current(offer) != 0 else {
            if let staging { try? FileManager.default.removeItem(at: staging) }
            return Int32(effectNone)
        }
        let text: String?
        if data.has_text == 0 { text = nil }
        else if phase == .enter { text = "" }
        else { text = String(decoding: UnsafeBufferPointer(start: data.text, count: Int(data.text_length)), as: UTF16.self) }
        let op = runtime.nativeDrop(phase, at: point, files: files, text: text, meta: meta, at: now)
        if let description = runtime.dropFeedback?.description {
            rune_win_drop_description(
                offer, imageType(description.kind),
                descriptionField(description.message), descriptionField(description.insertText)
            )
        }
        let effect = effectBitsForOperation(op, allowed: data.allowed)
        if effect == effectNone, let staging { try? FileManager.default.removeItem(at: staging) }
        return Int32(effect)
    }
}
#endif
