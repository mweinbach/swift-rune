#if os(Linux) && canImport(Glibc)
import Glibc

/// Borrow the Wayland connection for poll(2) only. Control wakes use a
/// private pipe, so disarming and joining do not depend on display traffic.
final class LayerShellWatchdogFD: LayerShellWatchdogInput {
    private let display: Int32
    private let signal: Int32
    private let drain: Int32

    init?(display: Int32) {
        guard display >= 0 else { return nil }
        var pair: [Int32] = [-1, -1]
        guard pipe(&pair) == 0 else { return nil }
        for fd in pair {
            guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
                _ = close(pair[0])
                _ = close(pair[1])
                return nil
            }
        }
        self.display = display
        drain = pair[0]
        signal = pair[1]
    }

    deinit {
        _ = close(signal)
        _ = close(drain)
    }

    func wake() {
        var value: UInt8 = 1
        while write(signal, &value, 1) < 0 && errno == EINTR {}
    }

    func clearWake() {
        var data = [UInt8](repeating: 0, count: 128)
        while true {
            let n = read(drain, &data, 128)
            if n <= 0 && (n == 0 || errno != EINTR) { return }
        }
    }

    func waitReadable() -> LayerShellWatchdogPoll {
        var fds = [pollfd(fd: display, events: Int16(POLLIN), revents: 0),
                   pollfd(fd: drain, events: Int16(POLLIN), revents: 0)]
        while true {
            let count = poll(&fds, 2, -1)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return .closed }
            if fds[1].revents != 0 { return .woken }
            if fds[0].revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0 { return .closed }
            if fds[0].revents & Int16(POLLIN) != 0 { return .readable }
        }
    }

    func isReadableNow() -> Bool {
        var fd = pollfd(fd: display, events: Int16(POLLIN), revents: 0)
        return poll(&fd, 1, 0) == 1 && fd.revents == Int16(POLLIN)
    }
}
#endif
