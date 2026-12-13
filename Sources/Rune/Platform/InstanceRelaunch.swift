// crates/rune/src/quit/relaunch.rs
#if os(macOS) || os(Linux) || os(Windows)
import Foundation
#if os(Windows)
import CRuneWin32
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A regular relaunch keeps this process's arguments minus one-shot tooling
/// flags. A handed launch uses exactly its caller's raw arguments and cwd.
enum InstanceRelaunch {
    static func filtered(_ arguments: [OSString]) -> [OSString] {
        strippingRelaunchFlags(arguments) { $0.string }
    }

    static func childEnvironment(_ inherited: [String: String], wait: String, parent: UInt32,
                                 token: String?, windows: Bool) -> [String: String] {
        var remove = [RelaunchController.afterEnvVar, RelaunchController.handedEnvVar,
                      "RUNE_INSPECT_SOCKET", "RUNE_INSPECT_BACKGROUND"]
        if token != nil { remove += ["DESKTOP_STARTUP_ID", "XDG_ACTIVATION_TOKEN"] }
        var env = inherited.filter { key, _ in
            !remove.contains(windows ? key.uppercased() : key)
        }
        env[wait] = String(parent)
        if let token { env["XDG_ACTIVATION_TOKEN"] = token }
        return env
    }

    enum Failure: Error {
        case missingExecutable
        case embeddedNUL
        case native(Int32)
    }

    /// CommandLineToArgvW and the CRT halve a run of backslashes before
    /// a quote. Duplicate that run and escape internal quotes. Always
    /// enclosing the argument also preserves empty values and whitespace.
    static func windowsQuoted(_ argument: [UInt16]) -> [UInt16] {
        var output: [UInt16] = [34]
        var slashes = 0
        for unit in argument {
            if unit == 92 {
                slashes += 1
            } else {
                let run = unit == 34 ? (2 * slashes + 1) : slashes
                output.append(contentsOf: repeatElement(92, count: run))
                output.append(unit)
                slashes = 0
            }
        }
        output.append(contentsOf: repeatElement(92, count: slashes * 2))
        output.append(34)
        return output
    }

    #if os(Windows)
    static func nativeValues(_ field: Int) -> [OSString] {
        var strings: [OSString] = []
        rune_win_launch_info(UInt32(field), &strings) { context, value, count in
            guard let context else { return }
            let buffer = UnsafeBufferPointer(start: value, count: count)
            context.assumingMemoryBound(to: [OSString].self).pointee.append(OSString(units: Array(buffer)))
        }
        return strings
    }
    #endif

    static var executable: OSString? {
        #if os(Windows)
        return nativeValues(RUNE_LAUNCH_EXECUTABLE).first
        #else
        #if os(Linux)
        var buffer = [UInt8](repeating: 0, count: 4096)
        let n = buffer.withUnsafeMutableBytes { bytes in
            readlink("/proc/self/exe", bytes.baseAddress!.assumingMemoryBound(to: CChar.self), bytes.count)
        }
        if n > 0, n < buffer.count { return OSString(bytes: Array(buffer.prefix(n))) }
        #endif
        guard let path = Bundle.main.executablePath ?? CommandLine.arguments.first, !path.isEmpty else { return nil }
        return OSString(path)
        #endif
    }

    static func start(_ handoff: InstanceHandoff, wait: String) throws {
        guard let exe = executable else { throw Failure.missingExecutable }
        let pid = UInt32(bitPattern: ProcessInfo.processInfo.processIdentifier)
        #if os(Windows)
        let windows = true
        #else
        let windows = false
        #endif
        let env = childEnvironment(ProcessInfo.processInfo.environment, wait: wait,
                                   parent: pid, token: handoff.token, windows: windows)
        #if os(macOS)
        if let path = exe.string,
           let bundle = RelaunchController.bundleURL(forExecutable: URL(fileURLWithPath: path)) {
            let flags: [OSString] = ["-n", OSString(bundle.path), "--env", OSString("\(wait)=\(pid)"), "--args"]
            let open = try spawn(executable: "/usr/bin/open", arguments: flags + handoff.args,
                                 directory: handoff.cwd, environment: env)
            let status = try collect(open)
            guard status == 0 else { throw Failure.native(status) }
            return
        }
        #endif
        let child = try spawn(executable: exe, arguments: handoff.args, directory: handoff.cwd, environment: env)
        #if !os(Windows)
        // Handoff can precede final teardown. Reap a short-lived child
        // without keeping the previous instance's quit path waiting.
        Thread.detachNewThread { _ = try? collect(child) }
        #else
        _ = child
        #endif
    }

    static func spawn(executable: OSString, arguments: [OSString], directory: OSString?,
                      environment: [String: String]) throws -> UInt32 {
        let vars = environment.map { "\($0.key)=\($0.value)" }
        #if os(Windows)
        let fields = ([executable] + arguments).map(\.units)
        guard !fields.contains(where: { $0.contains(0) }), !(directory?.units.contains(0) ?? false),
              !vars.contains(where: { $0.utf16.contains(0) }) else { throw Failure.embeddedNUL }
        let exe = executable.units + [0]
        var command = Array(fields.map(windowsQuoted).joined(separator: [32]))
        command.append(0)
        let cwd = directory.map { $0.units + [0] } ?? []
        var env: [UInt16] = []
        for value in vars.sorted(by: { $0.uppercased() < $1.uppercased() }) {
            env.append(contentsOf: value.utf16)
            env.append(0)
        }
        if env.isEmpty { env.append(0) }
        env.append(0)
        var pid: UInt32 = 0
        let status = cwd.withUnsafeBufferPointer { buffer in
            rune_win_relaunch(exe, command, buffer.isEmpty ? nil : buffer.baseAddress, env, &pid)
        }
        guard status == 0 else { throw Failure.native(Int32(bitPattern: status)) }
        return pid
        #else
        let argv = ([executable] + arguments).map(\.bytes)
        let envp = vars.map { Array($0.utf8) }
        guard !argv.contains(where: { $0.contains(0) }), !(directory?.bytes.contains(0) ?? false),
              !envp.contains(where: { $0.contains(0) }) else { throw Failure.embeddedNUL }
        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t?
        #else
        var actions = posix_spawn_file_actions_t()
        #endif
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        if let directory {
            let path = directory.bytes.map { CChar(bitPattern: $0) } + [0]
            try check(posix_spawn_file_actions_addchdir_np(&actions, path))
        }
        for descriptor in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
            let access = descriptor == STDIN_FILENO ? O_RDONLY : O_WRONLY
            try check(posix_spawn_file_actions_addopen(&actions, descriptor, "/dev/null", access, 0))
        }
        var pid: pid_t = 0
        let error = withPointers(argv) { args in
            withPointers(envp) { env in
                posix_spawn(&pid, args[0]!, &actions, nil, args, env)
            }
        }
        try check(error)
        return UInt32(bitPattern: pid)
        #endif
    }

    #if !os(Windows)
    private static func check(_ error: Int32) throws {
        guard error == 0 else { throw Failure.native(error) }
    }

    /// Contiguous byte storage outlives every pointer passed to posix_spawn.
    private static func withPointers<T>(
        _ fields: [[UInt8]], _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> T
    ) -> T {
        var storage: [CChar] = []
        var offsets: [Int] = []
        for field in fields {
            offsets.append(storage.count)
            storage.append(contentsOf: field.map { CChar(bitPattern: $0) })
            storage.append(0)
        }
        return storage.withUnsafeMutableBufferPointer { bytes in
            var pointers: [UnsafeMutablePointer<CChar>?] = offsets.map { bytes.baseAddress!.advanced(by: $0) }
            pointers.append(nil)
            return pointers.withUnsafeMutableBufferPointer { body($0.baseAddress!) }
        }
    }

    static func collect(_ pid: UInt32) throws -> Int32 {
        var status: Int32 = 0
        while waitpid(pid_t(bitPattern: pid), &status, 0) < 0 {
            if errno != EINTR { throw Failure.native(errno) }
        }
        return status
    }
    #endif
}
#endif
