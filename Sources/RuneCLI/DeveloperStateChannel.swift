import CRuneDev
import Foundation

/// Own the per-development session state location and a loopback SAVE
/// channel shared by successive child launches. A caller-supplied state
/// path belongs to the caller and survives the end of the session.
final class DevStateHandoff {
    static let fileKey = "RUNE_DEV_STATE_FILE"
    static let controlKey = "RUNE_DEV_STATE_CONTROL"

    let stateFile: URL
    let port: UInt16
    var controlAddress: String { "127.0.0.1:\(port)" }
    private let ownedDirectory: URL?
    private let control: OpaquePointer

    init(using system: ProjectEnvironment = .init()) throws {
        let manager = FileManager.default
        if let path = system.environment[Self.fileKey], !path.isEmpty {
            stateFile = system.path(path)
            ownedDirectory = nil
        } else {
            let directory = manager.temporaryDirectory.appendingPathComponent("rune-dev-\(UUID().uuidString)", isDirectory: true)
            #if os(Windows)
            try manager.createDirectory(at: directory, withIntermediateDirectories: false)
            #else
            try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            #endif
            ownedDirectory = directory
            stateFile = directory.appendingPathComponent("dev-state.bin")
        }
        var port: UInt16 = 0, failure: Int32 = 0
        guard let handle = rune_dev_control_open(&port, &failure) else {
            if let ownedDirectory { try? manager.removeItem(at: ownedDirectory) }
            throw CLIError("unable to open the loopback state channel (system error \(failure))")
        }
        self.control = handle
        self.port = port
    }

    func apply(to process: inout CLIProcess) {
        var env = process.environment ?? ProcessInfo.processInfo.environment
        env[Self.fileKey] = stateFile.path
        env[Self.controlKey] = controlAddress
        process.environment = env
    }

    @discardableResult
    func requestSave(timeout: TimeInterval = 2) -> Bool {
        rune_dev_control_save(control, DevProcess.milliseconds(timeout)) != 0
    }

    deinit {
        rune_dev_control_close(control)
        if let ownedDirectory { try? FileManager.default.removeItem(at: ownedDirectory) }
    }
}
