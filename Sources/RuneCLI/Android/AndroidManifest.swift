import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Parse the source manifest before aapt2 compiles it to binary XML.
struct AndroidManifest: Equatable {
    let package: String
    let minSDK: UInt32?
    let launcherActivity: String?
    let nativeLibrary: String?

    init(file: URL) throws {
        let text = try ProjectEnvironment.read(file)
        do { try self.init(xml: text) }
        catch { throw CLIError("invalid AndroidManifest.xml (\(file.path)): \(error.localizedDescription)") }
    }

    init(xml: String) throws {
        let parser = XMLParser(data: Data(xml.utf8))
        let reader = Reader()
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), parser.parserError == nil, reader.closedManifest else {
            throw CLIError(parser.parserError?.localizedDescription ?? "missing <manifest> element")
        }
        guard let id = reader.package, !id.isEmpty else { throw CLIError("missing package attribute on <manifest>") }
        try Self.validatePackage(id)
        package = id
        minSDK = reader.minSDK
        launcherActivity = reader.launcher.map { Self.resolveActivity($0, package: id) }
        nativeLibrary = reader.nativeLibrary
    }

    static func resolveActivity(_ name: String, package: String) -> String {
        if name.hasPrefix(".") { return package + name }
        return name.contains(".") ? name : package + "." + name
    }

    static func validatePackage(_ value: String) throws {
        guard value.contains("."), validIdentifier(value, activity: false) else {
            throw CLIError("invalid Android package id '\(value)', expected a dot-separated identifier such as dev.rune.app")
        }
    }

    static func validateActivity(_ value: String) throws {
        let className = value.hasPrefix(".") ? String(value.dropFirst()) : value
        guard validIdentifier(className, activity: true) else {
            throw CLIError("invalid Android activity name '\(value)'")
        }
    }

    private static func validIdentifier(_ value: String, activity: Bool) -> Bool {
        func letter(_ c: UInt8) -> Bool { (65...90).contains(c) || (97...122).contains(c) }
        guard !value.isEmpty else { return false }
        for segment in value.split(separator: ".", omittingEmptySubsequences: false) {
            guard let first = segment.utf8.first, letter(first) || (activity && first == 95) else { return false }
            if !segment.utf8.allSatisfy({ letter($0) || (48...57).contains($0) || $0 == 95 || (activity && $0 == 36) }) {
                return false
            }
        }
        return true
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var closedManifest = false
        private var depth = 0
        var package: String?
        var minSDK: UInt32?
        var launcher: String?
        var nativeLibrary: String?
        private var activity: String?
        private var main = false
        private var standardLauncher = false

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attrs: [String: String] = [:]) {
            let name = attrs["android:name"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            depth += 1
            switch elementName {
            case "manifest" where depth == 1:
                package = attrs["package"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            case "uses-sdk":
                if let value = attrs["android:minSdkVersion"], let api = UInt32(value.trimmingCharacters(in: .whitespaces)),
                   api > 0 { minSDK = api }
            case "activity", "activity-alias": activity = name
            case "intent-filter": main = false; standardLauncher = false
            case "action" where name == "android.intent.action.MAIN": main = true
            case "category" where name == "android.intent.category.LAUNCHER": standardLauncher = true
            case "meta-data" where name == "android.app.lib_name": nativeLibrary = attrs["android:value"]
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if depth == 1, elementName == "manifest" { closedManifest = true }
            depth -= 1
            if elementName == "intent-filter", main && standardLauncher && launcher == nil { launcher = activity }
            if elementName == "activity" || elementName == "activity-alias" { activity = nil }
        }
    }
}
