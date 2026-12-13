import Foundation
#if os(macOS)
import AppKit
#endif

/// Options for AppKit's standard About panel. Fields left unset use the bundle defaults.
public struct AboutPanel: Sendable, Equatable {
    private var applicationName: String?
    private var applicationVersion: String?
    private var buildNumber: String?
    private var copyrightText: String?
    private var creditsText: String?
    private var iconBytes: Data?

    public init() {}

    public func name(_ name: String) -> Self { var copy = self; copy.applicationName = name; return copy }
    public func version(_ version: String) -> Self { var copy = self; copy.applicationVersion = version; return copy }
    /// An empty build string suppresses the parenthesized bundle build number.
    public func build(_ build: String) -> Self { var copy = self; copy.buildNumber = build; return copy }
    public func copyright(_ copyright: String) -> Self { var copy = self; copy.copyrightText = copyright; return copy }
    public func credits(_ credits: String) -> Self { var copy = self; copy.creditsText = credits; return copy }

    public func icon<Bytes: Sequence>(_ bytes: Bytes) -> Self where Bytes.Element == UInt8 {
        var copy = self
        copy.iconBytes = Data(bytes)
        return copy
    }

    public enum Failure: Error, LocalizedError, Sendable, Equatable {
        case unsupported, notMainThread, unreadableIcon
        public var errorDescription: String? {
            switch self {
            case .unsupported: return "AboutPanel.show is only supported on macOS"
            case .notMainThread: return "AboutPanel.show must be called on the main thread"
            case .unreadableIcon: return "The About panel icon could not be read by AppKit"
            }
        }
    }

    /// Shows the nonmodal system panel. Call this on the main thread from a menu action.
    public func show() throws {
        #if os(macOS)
        guard Thread.isMainThread else { throw Failure.notMainThread }
        try MainActor.assumeIsolated {
            let options = try nativeOptions()
            NSApplication.shared.orderFrontStandardAboutPanel(options: options)
        }
        #else
        throw Failure.unsupported
        #endif
    }

    internal enum OptionValue: Sendable, Equatable {
        case string(String)
        case attributedString(String)
        case image(Data)
    }

    internal var options: [String: OptionValue] {
        var result: [String: OptionValue] = [:]
        if let applicationName { result["ApplicationName"] = .string(applicationName) }
        if let applicationVersion { result["ApplicationVersion"] = .string(applicationVersion) }
        if let buildNumber { result["Version"] = .string(buildNumber) }
        if let copyrightText { result["Copyright"] = .string(copyrightText) }
        if let creditsText { result["Credits"] = .attributedString(creditsText) }
        if let iconBytes { result["ApplicationIcon"] = .image(iconBytes) }
        return result
    }

    #if os(macOS)
    @MainActor
    internal func nativeOptions() throws -> [NSApplication.AboutPanelOptionKey: Any] {
        var result: [NSApplication.AboutPanelOptionKey: Any] = [:]
        for (name, value) in options {
            let key = NSApplication.AboutPanelOptionKey(rawValue: name)
            switch value {
            case .string(let text):
                result[key] = text
            case .attributedString(let text):
                result[key] = NSAttributedString(string: text, attributes: [
                    .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                    .foregroundColor: NSColor.labelColor,
                ])
            case .image(let bytes):
                guard let image = NSImage(data: bytes), image.size.width > 0, image.size.height > 0 else {
                    throw Failure.unreadableIcon
                }
                result[key] = image
            }
        }
        return result
    }
    #endif
}
