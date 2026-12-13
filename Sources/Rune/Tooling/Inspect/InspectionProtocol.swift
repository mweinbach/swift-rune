/// Public wire contract shared by the inspector, editor integration and CLI.
/// The revision identifies the Rust protocol and fixture baseline implemented here.
public enum RuneInspectionProtocol {
    public static let name = "rune-inspect"
    public static let minimumVersion: UInt32 = 1
    public static let version: UInt32 = 2
    public static let runeVersion = "0.0.1"
    public static let runeRevision = "b6db6aed5a00ec9dd75e065baaad68731487102e"
    public static let methods = [
        "hello", "windows", "tree", "tree.diff", "find", "action", "capture.save",
        "snap", "input", "wait", "clock", "window.resize", "window.appearance",
        "window.foreground", "record.start", "record.stop", "quit",
    ]
    public static let actions = [
        "click", "focus", "expand", "collapse", "increment", "decrement", "scrollIntoView", "contextMenu", "custom",
    ]
    public static let maxRequestBytes = 1024 * 1024
    public static let maxInputEvents = 4096
    public static let maxClients = 8
    public static let maxPendingRequests = 256
    public static let maxInflightPerClient = 8
    public static let maxInflightGlobal = 64
    public static let maxPendingWaits = 64
    public static let maxPacedBatches = 16
    public static let maxPendingSnaps = 32
    public static let maxWindowsPipeUnits = 256
    public static let maxAllowKeys = 256
    public static let defaultWaitTimeout: Double = 10
    public static let maxWaitTimeout: Double = 300
    public static let maxClockAdvance: Double = 60
    public static let maxPacedInputSpan: Double = 60

    /// A local Windows pipe name is compared case-insensitively for its
    /// prefix and measured in UTF-16 code units, as required by Win32.
    public static func localPipeName(_ raw: String) -> String? {
        let prefix = "\\\\.\\pipe\\"
        guard raw.utf16.count <= maxWindowsPipeUnits,
              !raw.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        let path = String(raw.map { $0 == "/" ? Character("\\") : $0 })
        guard path.prefix(prefix.count).lowercased() == prefix else { return nil }
        let rest = path.dropFirst(prefix.count)
        let segments = rest.split(separator: "\\", omittingEmptySubsequences: false)
        guard !rest.isEmpty, segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return prefix + rest
    }
}
