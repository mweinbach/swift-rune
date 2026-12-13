import Foundation
import RuneMotion

/// AppKit combines all eager representations on the first writer. A second
/// file remains a separate item, even if the first writer contains a custom
/// type that replaces one of the standard representations.
internal struct MacDragPasteboard: Equatable, Sendable {
    enum Value: Equatable, Sendable {
        case text(String)
        case bytes(Data)
    }

    static let file = "public.file-url"
    static let url = "public.url"
    static let string = "public.utf8-plain-text"
    static let plain = "public.plain-text"
    static let png = "public.png"

    private(set) var order: [String] = []
    private(set) var values: [String: Value] = [:]

    mutating func put(_ identifier: String, _ value: Value) {
        if values.updateValue(value, forKey: identifier) == nil { order.append(identifier) }
    }

    static func items(_ item: DragItem, mapMIME: (String) -> String?) -> [Self] {
        let custom = item.customData.compactMap { field in mapMIME(field.mime).map { ($0, field.data) } }
        let overrides = Set(custom.map { $0.0 })
        var items: [Self] = []
        for path in item.files where path.isFileURL {
            var writer = Self()
            if !items.isEmpty || !overrides.contains(file) { writer.put(file, .text(path.absoluteString)) }
            if !items.isEmpty || !overrides.contains(url) { writer.put(url, .text(path.absoluteString)) }
            if item.text == nil, !items.isEmpty || !overrides.contains(string) {
                writer.put(string, .text(path.path))
            }
            items.append(writer)
        }
        let webURL = item.nativeWebURL
        let validated = webURL.flatMap(ClipboardURIList.appleURLString)
        guard item.pngData != nil || item.text != nil || validated != nil || !custom.isEmpty else { return items }
        if items.isEmpty { items.append(Self()) }
        if let validated, !overrides.contains(url) {
            items[0].put(url, .text(validated))
            if let title = item.urlTitle, !overrides.contains(ClipboardMIME.utiURLName) {
                items[0].put(ClipboardMIME.utiURLName, .text(title))
            }
        }
        if let bytes = item.pngData, !overrides.contains(png) { items[0].put(png, .bytes(bytes)) }
        if let text = item.text ?? (validated == nil ? nil : webURL), !overrides.contains(string) {
            items[0].put(string, .text(text))
        }
        for (type, bytes) in custom { items[0].put(type, .bytes(bytes)) }
        return items
    }

    static func joinedText(_ items: [String?]) -> String? {
        let parts = items.compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}

#if os(macOS)
import AppKit
import UniformTypeIdentifiers

extension MacOSDragOutCoordinator {
    static func pasteboardItems(_ item: DragItem) -> [NSPasteboardItem] {
        MacDragPasteboard.items(item, mapMIME: { pasteboardType(forMime: $0)?.rawValue }).compactMap { value in
            let writer = NSPasteboardItem()
            for identifier in value.order {
                let type = NSPasteboard.PasteboardType(identifier)
                switch value.values[identifier] {
                case .text(let string): writer.setString(string, forType: type)
                case .bytes(let data): writer.setData(data, forType: type)
                case nil: break
                }
            }
            return writer.types.isEmpty ? nil : writer
        }
    }

    static func type(for file: PromisedFile) -> UTType {
        if let mime = file.mimeType, let type = UTType(mimeType: mime, conformingTo: .data) { return type }
        let ext = (file.name as NSString).pathExtension
        if !ext.isEmpty, let type = UTType(filenameExtension: ext, conformingTo: .data) { return type }
        return .data
    }
}
#endif
