import CRuneDev
import Foundation

/// A development child has its own process group. Interrupt, terminate,
/// then reap the entire launch without signalling the CLI's group.
final class DevProcess {
    private let handle: OpaquePointer
    private var done = false

    var id: UInt32? {
        let value = rune_dev_pid(handle)
        return value == 0 ? nil : value
    }
    static var inputTTY: Bool { rune_dev_is_tty(0) != 0 }
    static var outputTTY: Bool { rune_dev_is_tty(1) != 0 }
    static var interrupted: Bool { rune_dev_interrupted() != 0 }

    static func withInterrupts<T>(_ body: () throws -> T) throws -> T {
        guard rune_dev_begin_interrupts() != 0 else { throw CLIError("cannot register the development interrupt handler") }
        defer { rune_dev_end_interrupts() }
        return try body()
    }

    init(_ command: CLIProcess, interactive: Bool = false) throws {
        let environment = command.environment ?? ProcessInfo.processInfo.environment
        let directory = command.directory ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let tool = try Self.executable(command.executable, directory: directory, environment: environment)
        let argv = [tool] + command.arguments
        let env = environment.keys.sorted { $0.lowercased() < $1.lowercased() }.map { "\($0)=\(environment[$0] ?? "")" }
        var failure: Int32 = 0
        let child = try Self.withCStringArray(argv) { args in
            try Self.withCStringArray(env) { values in
                rune_dev_spawn(args, values, directory.path, interactive ? 1 : 0, &failure)
            }
        }
        guard let child else {
            #if os(Windows)
            let description = "Windows error \(failure)"
            #else
            let description = POSIXErrorCode(rawValue: failure).map { POSIXError($0).localizedDescription } ?? "error \(failure)"
            #endif
            throw CLIError("failed to launch \(command.executable): \(description)")
        }
        handle = child
    }

    static func executable(_ name: String, directory: URL, environment: [String: String]) throws -> String {
        guard !name.isEmpty, !name.utf8.contains(0) else { throw CLIError("invalid development command") }
        let system = ProjectEnvironment(directory: directory, environment: environment)
        if name.contains("/") || name.contains("\\") { return system.path(name).path }
        #if os(Windows)
        let separator: Character = ";"
        let file = name.lowercased().hasSuffix(".exe") ? name : name + ".exe"
        let path = environment["PATH"] ?? environment["Path"]
        #else
        let separator: Character = ":"
        let file = name
        let path = environment["PATH"]
        #endif
        if let path {
            for folder in path.split(separator: separator, omittingEmptySubsequences: false) {
                let url = system.path(String(folder)).appendingPathComponent(file)
                if ProjectEnvironment.isFile(url), FileManager.default.isExecutableFile(atPath: url.path) { return url.path }
            }
        }
        throw CLIError("cannot find \(name) on PATH")
    }

    private static func withCStringArray<R>(
        _ strings: [String],
        _ body: (UnsafePointer<UnsafePointer<CChar>?>) throws -> R
    ) throws -> R {
        guard !strings.contains(where: { $0.utf8.contains(0) }) else {
            throw CLIError("development argument or environment contains an embedded NUL")
        }
        let buffers: [[CChar]] = strings.map { Array($0.utf8CString) }
        let bytes = buffers.flatMap { $0 }
        return try bytes.withUnsafeBufferPointer { storage in
            var pointers = [UnsafePointer<CChar>?]()
            pointers.reserveCapacity(buffers.count + 1)
            var offset = 0
            for buffer in buffers {
                pointers.append(storage.baseAddress?.advanced(by: offset))
                offset += buffer.count
            }
            pointers.append(nil)
            return try pointers.withUnsafeBufferPointer { try body($0.baseAddress!) }
        }
    }

    func tryWait() throws -> Int32? {
        guard !done else { return nil }
        var value: Int32 = 0
        switch rune_dev_try_wait(handle, &value) {
        case 0: return nil
        case 1: done = true; return value
        default: throw CLIError("could not wait for the development child")
        }
    }

    func stop(timeout: TimeInterval = 3.0) {
        if done { return }
        rune_dev_stop(handle, Self.milliseconds(timeout))
        done = true
    }

    static func milliseconds(_ seconds: TimeInterval) -> UInt32 {
        guard seconds > 0 else { return 0 }
        return UInt32(min((seconds * 1000).rounded(.up), Double(UInt32.max)))
    }

    deinit { rune_dev_destroy(handle) }
}
