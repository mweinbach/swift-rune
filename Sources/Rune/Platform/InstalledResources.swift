import Foundation

/// SwiftPM command-line tools normally load a sibling bundle. A signed
/// macOS app moves that bundle into Contents/Resources. Try that location
/// first because evaluating Bundle.module traps if the build tree is gone.
extension Bundle {
    static let runeModule = installedModule("Rune", fallback: .module)

    package static func installedModule(_ target: String, fallback: @autoclosure () -> Bundle) -> Bundle {
        #if os(macOS)
        if Bundle.main.bundleURL.pathExtension == "app",
           let resources = Bundle.main.resourceURL,
           let module = packagedModule(target, in: resources) {
            return module
        }
        #endif
        return fallback()
    }

    #if os(macOS) || os(Linux)
    static func packagedModule(_ target: String, in resources: URL) -> Bundle? {
        // A downstream checkout can change the package identity used in
        // the prefix. Prefer the manifest name, then an unambiguous match.
        let suffix = "_\(target).bundle"
        if let exact = Bundle(url: resources.appendingPathComponent("swift-rune" + suffix, isDirectory: true)) {
            return exact
        }
        let entries = try? FileManager.default.contentsOfDirectory(at: resources,
            includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        let matches = entries?.filter { $0.lastPathComponent.hasSuffix(suffix) }
        guard let matches, matches.count == 1 else { return nil }
        return Bundle(url: matches[0])
    }
    #endif
}
