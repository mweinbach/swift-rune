// crates/rune/src/open_url/instance/windows.rs
#if os(Windows)
import Foundation
import CRuneWin32

extension InstancePipeSession {
    // A scratch run can deliberately delay the reply to exercise a client
    // retry without exposing the launch arguments in diagnostics.
    private static let holdMS: UInt64 = {
        let env = ProcessInfo.processInfo.environment
        guard env["RUNE_DIRS_ROOT"] != nil, let raw = env["RUNE_INSTANCE_HOLD_MS"] else { return 0 }
        return UInt64(raw) ?? 0
    }()

    /// Runs on the dedicated native pipe thread, borrowing the handles
    /// until .close. Read and drain deadlines span every partial completion.
    static func serve(_ pipe: OpaquePointer) {
        var state = Self()
        var buffer = [UInt8](repeating: 0, count: readChunk)
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        func stopped() -> Bool { rune_win_instance_stopped(pipe) != 0 }
        func transfer(_ id: AttemptToken, count: Int, deadline: Double, cancellable: Bool = true,
                      write: UInt8? = nil, draining: Bool = false) -> Event {
            if cancellable && stopped() { return .stopped }
            if let write { buffer[0] = write }
            let ms = UInt32(max(0, min(1000, ((deadline - now()) * 1000).rounded(.up))))
            var done: UInt32 = 0
            let status = rune_win_instance_io(pipe, &buffer, UInt32(count), write == nil ? 0 : 1,
                                               ms, cancellable ? 1 : 0, &done)
            if status == 0 {
                if write != nil { return .wrote(id, Int(done)) }
                if draining { return .drained(id, Int(done)) }
                return .read(id, Array(buffer.prefix(Int(done))))
            }
            if write == nil && status == 109 { return .eof(id) } // ERROR_BROKEN_PIPE
            if cancellable && stopped() { return .stopped }
            return .failed(id, status)
        }

        var effects: [Effect] = [.connect]
        while !effects.isEmpty {
            var next: [Effect] = []
            for effect in effects {
                let event: Event
                switch effect {
                case .connect:
                    if rune_win_instance_connect(pipe) != 0 { event = .connected(now: now()) }
                    else { event = stopped() ? .stopped : .connectFailed }
                case let .read(id, count, deadline):
                    event = transfer(id, count: count, deadline: deadline)
                case .hold:
                    if holdMS != 0 { Thread.sleep(forTimeInterval: Double(holdMS) / 1000) }
                    event = .held(now: now(), stopping: stopped(),
                                  quitting: QuitLifecycle.isQuitting || InstanceLaunches.shared.loopExited)
                case let .write(id, byte, deadline, cancellable):
                    event = transfer(id, count: 1, deadline: deadline, cancellable: cancellable, write: byte)
                case let .drain(id, deadline, cancellable):
                    event = transfer(id, count: 1, deadline: deadline, cancellable: cancellable, draining: true)
                case let .answerFailed(phase, code):
                    RuneStandardIO.error("rune-instance: launch answer failed during \(phase), error \(code). Ignoring this request.\n")
                    continue
                case let .deliver(message):
                    let acted = SingleInstance.handleForwarded(message: message)
                    if holdMS != 0 {
                        let action = acted ? "acted on a launch" : "skipped a launch already acted on"
                        RuneStandardIO.error("rune-instance: \(action)\n")
                    }
                    continue
                case .disconnect:
                    rune_win_instance_disconnect(pipe)
                    continue
                case .close:
                    return
                }
                next.append(contentsOf: state.step(event))
            }
            effects = next
        }
    }
}
#endif
