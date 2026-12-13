#if os(Windows)
import CRuneWin32
import Foundation

@MainActor
private final class Win32DragCompletion {
    let deliver: (DragOutcome) -> Void
    init(_ deliver: @escaping (DragOutcome) -> Void) { self.deliver = deliver }
}

private func completeWin32Drag(_ pointer: UnsafeMutableRawPointer?, _ effect: UInt32) {
    guard let pointer else { return }
    let completion = Unmanaged<Win32DragCompletion>.fromOpaque(pointer).takeRetainedValue()
    // OLE and the HWND subclass execute on the main thread which posted the drag.
    MainActor.assumeIsolated {
        let outcome: DragOutcome = switch effect {
        case 1: .copied
        case 2: .moved
        case 4: .linked
        case 0x100: .notAccepted
        case 0x200: .escaped
        default: .cancelled
        }
        completion.deliver(outcome)
    }
}

/// OLE retains this bridge while a target may still request the drag data.
/// The callbacks capture no UI objects, including when Explorer fetches a
/// promised file asynchronously after the originating window is gone.
private final class Win32DragTransfer: Sendable {
    let formats: WindowsDragFormats
    let writer: Win32PromiseWriter

    init(_ item: DragItem) {
        formats = WindowsDragFormats(item)
        writer = Win32PromiseWriter(item.promises)
    }

    private static func copy(_ value: String, into output: UnsafeMutablePointer<UInt16>?,
                             capacity: UInt32) -> Bool {
        guard let output, value.utf16.count < capacity, !value.utf8.contains(0) else { return false }
        let units = Array(value.utf16) + [0]
        output.update(from: units, count: units.count)
        return true
    }

    var provider: RuneWinDragProvider {
        var result = RuneWinDragProvider()
        result.context = Unmanaged.passUnretained(self).toOpaque()
        result.retain = { pointer in
            if let pointer { _ = Unmanaged<Win32DragTransfer>.fromOpaque(pointer).retain() }
        }
        result.release = { pointer in
            if let pointer { Unmanaged<Win32DragTransfer>.fromOpaque(pointer).release() }
        }
        result.count = UInt32(exactly: writer.promises.count) ?? 0
        result.custom = { pointer, object in
            guard let pointer, let object else { return 0 }
            let transfer = Unmanaged<Win32DragTransfer>.fromOpaque(pointer).takeUnretainedValue()
            var offered = false
            for (mime, data) in transfer.formats.registered {
                let name = Array(mime.utf16) + [0]
                let ok = data.withUnsafeBytes { bytes in
                    rune_win_drag_offer_custom(object, name, bytes.bindMemory(to: UInt8.self).baseAddress,
                                               bytes.count) != 0
                }
                offered = offered || ok
            }
            return offered ? 1 : 0
        }
        result.descriptor = { pointer, index, name, capacity, size in
            guard let pointer else { return -1 }
            let writer = Unmanaged<Win32DragTransfer>.fromOpaque(pointer).takeUnretainedValue().writer
            guard writer.names.indices.contains(Int(index)),
                  Win32DragTransfer.copy(writer.names[Int(index)], into: name, capacity: capacity)
            else { return -1 }
            guard let bytes = writer.promises[Int(index)].size else { return 0 }
            size?.pointee = bytes
            return 1
        }
        result.materialize = { pointer, index, output, capacity in
            guard let pointer else { return 0 }
            let writer = Unmanaged<Win32DragTransfer>.fromOpaque(pointer).takeUnretainedValue().writer
            guard let url = try? writer.materialize(Int(index)),
                  let path = url.withUnsafeFileSystemRepresentation({ $0.map(String.init(cString:)) })
            else { return 0 }
            return Win32DragTransfer.copy(path.replacingOccurrences(of: "/", with: "\\"),
                                          into: output, capacity: capacity) ? 1 : 0
        }
        result.cleanup = { pointer in
            guard let pointer else { return }
            Unmanaged<Win32DragTransfer>.fromOpaque(pointer).takeUnretainedValue().writer.cleanup()
        }
        return result
    }
}

@MainActor
final class Win32DragSource {
    private(set) var pending = false

    func begin(window: OpaquePointer, start: DragOutStart, picture: DragImage?, scale: Float,
               done: @escaping (DragOutcome) -> Void) {
        let item = start.item
        var fileList: [UInt16] = []
        for url in item.files {
            guard url.isFileURL, !url.path(percentEncoded: false).utf8.contains(0),
                  let path = url.withUnsafeFileSystemRepresentation({ $0.map(String.init(cString:)) }),
                  !path.isEmpty else { done(.cancelled); return }
            fileList.append(contentsOf: path.replacingOccurrences(of: "/", with: "\\").utf16)
            fileList.append(0)
        }
        if !fileList.isEmpty { fileList.append(0) }

        guard !pending, item.text?.utf8.contains(0) != true else { done(.cancelled); return }
        let transfer = Win32DragTransfer(item)
        let text = transfer.formats.text.map { Array($0.utf16) + [0] } ?? []
        let png = item.pngData ?? Data()
        let pixels = picture?.rgba ?? Data()
        defer { withExtendedLifetime(transfer) {} }
        var payload = RuneWinDragPayload()
        payload.provider = transfer.provider
        payload.within_app = item.withinApp ? 1 : 0
        payload.operations = WindowsDragFormats.effects(item)
        if let picture, let width = Int32(exactly: picture.width), let height = Int32(exactly: picture.height),
           width > 0, height > 0 {
            payload.width = width
            payload.height = height
            let rect = picture.frame(bounds: start.bounds, press: start.press,
                                     natural: Vec2(Float(width) / scale, Float(height) / scale))
            func hotspot(_ value: Float, extent: Int32) -> Int32 {
                guard value.isFinite else { return 0 }
                return Int32(clamping: Int64(max(0, min(Double(extent - 1), Double(value.rounded())))))
            }
            payload.hotspot_x = hotspot((start.press.x - rect.left) * Float(width) / max(rect.width, 1), extent: width)
            payload.hotspot_y = hotspot((start.press.y - rect.top) * Float(height) / max(rect.height, 1), extent: height)
        }
        let completion = Unmanaged.passRetained(Win32DragCompletion { [self] outcome in
            pending = false
            done(outcome)
        }).toOpaque()
        pending = true
        let posted = text.withUnsafeBufferPointer { text in
            fileList.withUnsafeBufferPointer { files in
                pixels.withUnsafeBytes { rgba in
                    png.withUnsafeBytes { png in
                        payload.text = text.isEmpty ? nil : text.baseAddress
                        payload.files = files.baseAddress
                        payload.file_units = files.count
                        payload.png = png.bindMemory(to: UInt8.self).baseAddress
                        payload.png_size = png.count
                        payload.rgba = rgba.bindMemory(to: UInt8.self).baseAddress
                        payload.rgba_size = rgba.count
                        return rune_win_drag_begin(rune_win_hwnd(window), &payload, completeWin32Drag, completion)
                    }
                }
            }
        }
        if posted == 0 { completeWin32Drag(completion, 0) }
    }
}
#endif
