import Foundation

/// Bound inputs before handing a Services request to an application. A
/// Finder item can provide the same file as both public.file-url and public.url.
enum MacOSServiceInput {
    static let maxText = 16 * 1024 * 1024
    static let maxUserData = 64 * 1024
    static let maxURL = 16_384
    static let maxItems = 1_024

    static func bounded(_ value: String?, _ maximum: Int) -> String? {
        guard let value, value.utf8.count <= maximum else { return nil }
        return value
    }

    static func build(
        text: String?, userData: String?,
        items: [(file: String?, url: String?)], fallback: (file: String?, url: String?),
        fetchImage: (_ png: Bool) -> Data?
    ) -> ServiceInput {
        var files: [URL] = []
        var urls: [String] = []
        func localFile(_ value: String?) -> URL? {
            guard let value = bounded(value, maxURL) else { return nil }
            return ClipboardURIList.fileURL(from: value)
        }
        func addURL(_ value: String?, hasFile: Bool) {
            guard let value = bounded(value, maxURL), !value.isEmpty,
                  !hasFile || !value.hasPrefix("file:") else { return }
            urls.append(value)
        }
        for item in items.prefix(maxItems) {
            let local = localFile(item.file)
            if let local { files.append(local) }
            addURL(item.url, hasFile: local != nil)
        }
        if files.isEmpty, let local = localFile(fallback.file) { files.append(local) }
        if urls.isEmpty { addURL(fallback.url, hasFile: !files.isEmpty) }
        var image: [UInt8]?
        for png in [true, false] {
            if let data = fetchImage(png), !data.isEmpty, data.count <= ClipboardImage.maxImageBytes {
                image = Array(data)
                break
            }
        }
        return ServiceInput(
            text: bounded(text, maxText), urls: urls, files: files, image: image,
            userData: bounded(userData, maxUserData)
        )
    }
}

#if os(macOS)
import AppKit
import ObjectiveC

/// AppKit can invoke a dynamically registered selector before the first
/// window has installed its listener. The inbox buffers those launches.
@MainActor
final class MacOSServiceProvider: NSObject {
    private static var registered = Set<String>()
    private let sink: @MainActor (ServiceRequest) -> Void
    var active = false

    init(sink: @escaping @MainActor (ServiceRequest) -> Void) {
        self.sink = sink
        super.init()
    }

    static func selector(for message: String) -> Selector? {
        guard isValidServiceMessage(message) else { return nil }
        return NSSelectorFromString(message + ":userData:error:")
    }

    static func register(_ message: String) -> Bool {
        guard let selector = selector(for: message) else { return false }
        if registered.contains(message) { return true }
        guard class_getInstanceMethod(NSObject.self, selector) == nil else { return false }
        let imp = implementation(message)
        guard class_addMethod(MacOSServiceProvider.self, selector, imp, "v@:@@^@") else {
            imp_removeBlock(imp)
            return false
        }
        registered.insert(message)
        return true
    }

    private struct Arguments: @unchecked Sendable {
        let receiver: AnyObject
        let pasteboard: AnyObject?
        let userData: AnyObject?

        @MainActor
        func invoke(_ message: String) {
            guard let provider = receiver as? MacOSServiceProvider, provider.active else { return }
            let input = MacOSServiceProvider.extract(
                pasteboard as? NSPasteboard, userData: userData as? String
            )
            provider.sink(ServiceRequest(message: message, input: input))
        }
    }

    private nonisolated static func implementation(_ message: String) -> IMP {
        // The caller owns the error out-parameter and pasteboard. Finish
        // copying their values synchronously before AppKit can reuse them.
        let block: @convention(block) (AnyObject, AnyObject?, AnyObject?, UnsafeMutableRawPointer?) -> Void = {
            receiver, board, data, error in
            error?.assumingMemoryBound(to: UnsafeMutableRawPointer?.self).pointee = nil
            let arguments = Arguments(receiver: receiver, pasteboard: board, userData: data)
            if Thread.isMainThread {
                MainActor.assumeIsolated { arguments.invoke(message) }
            } else {
                DispatchQueue.main.sync { arguments.invoke(message) }
            }
        }
        return imp_implementationWithBlock(block)
    }

    static func extract(_ board: NSPasteboard?, userData: String?) -> ServiceInput {
        let items = (board?.pasteboardItems ?? []).prefix(MacOSServiceInput.maxItems).map { item in
            (file: item.string(forType: .fileURL), url: item.string(forType: .URL))
        }
        return MacOSServiceInput.build(
            text: board?.string(forType: .string), userData: userData, items: items,
            fallback: (board?.string(forType: .fileURL), board?.string(forType: .URL)),
            fetchImage: { board?.data(forType: $0 ? .png : .tiff) }
        )
    }
}

@MainActor
final class MacOSServices: ServiceGlue {
    static let shared = MacOSServices()
    private let provider = MacOSServiceProvider { ServiceInbox.shared.receive($0) }

    func handledElsewhere() -> Bool {
        guard let current = NSApplication.shared.servicesProvider else { return false }
        return current !== provider
    }

    func install(_ messages: [String]) -> Bool {
        guard !handledElsewhere() else { return false }
        var installed = false
        for message in messages where MacOSServiceProvider.register(message) { installed = true }
        guard installed else { return false }
        provider.active = true
        NSApplication.shared.servicesProvider = provider
        return true
    }

    func remove() {
        provider.active = false
        if NSApplication.shared.servicesProvider === provider {
            NSApplication.shared.servicesProvider = nil
        }
    }
}
#endif
