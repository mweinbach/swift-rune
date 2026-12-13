#if os(Linux)
import CRuneDesktopServices
import Dispatch
import Foundation
import Glibc

/// The window pump blocks at rest. Listen for clock steps on a real-time
/// timerfd and atomic replacement of localtime in its parent directory.
/// Both descriptors share a serial queue and last observed time zone.
final class ClockChangeObserver: @unchecked Sendable {
    private typealias Zone = LocalTimeZoneSource

    private let queue = DispatchQueue(label: "rune.wall-clock", qos: .utility)
    private let path: String
    private let readEnvironment: Bool
    private var zone: Zone
    private let handler: @Sendable (ClockChangeKind) -> Void
    private let timer: Int32
    private let directory: Int32
    private let sources: [DispatchSourceRead]

    init(directory: String = "/etc", readEnvironment: Bool = true,
         _ handler: @escaping @Sendable (ClockChangeKind) -> Void) {
        self.handler = handler
        self.readEnvironment = readEnvironment
        path = directory + "/localtime"
        timer = rune_clock_open_timer()
        self.directory = rune_clock_watch_directory(directory)
        zone = Zone(path: path, readEnvironment: readEnvironment)
        let serial = queue
        sources = [timer, self.directory].filter { $0 >= 0 }.map { fd in
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: serial)
            source.setCancelHandler { _ = Glibc.close(fd) }
            return source
        }
        for source in sources {
            source.setEventHandler { [weak self] in self?.drain() }
            source.activate()
        }
    }

    static func classify(zoneChanged: Bool, timerCancelled: Bool) -> ClockChangeKind? {
        if zoneChanged { return .timeZoneChanged }
        return timerCancelled ? .systemClockAdjusted : nil
    }

    private func drain() {
        if sources.first?.isCancelled == true { return }
        let cancelled = timer >= 0 && rune_clock_drain_timer(timer) != 0
        if directory >= 0 { rune_clock_drain_directory(directory) }
        let current = Zone(path: path, readEnvironment: readEnvironment)
        let event = Self.classify(zoneChanged: current != zone, timerCancelled: cancelled)
        zone = current
        if let event { handler(event) }
    }

    func invalidate() {
        for source in sources { source.cancel() }
    }

    deinit { invalidate() }
}
#elseif os(Windows)
typealias ClockChangeObserver = WindowsClockObserver
#elseif canImport(Darwin)
import Foundation
#if os(macOS)
import AppKit
#endif

@MainActor
final class ClockChangeObserver {
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private let handler: @MainActor (ClockChangeKind) -> Void

    init(_ handler: @escaping @MainActor (ClockChangeKind) -> Void) {
        self.handler = handler
        observe(.default, "NSSystemTimeZoneDidChangeNotification", .timeZoneChanged)
        observe(.default, "NSSystemClockDidChangeNotification", .systemClockAdjusted)
        #if os(macOS)
        observe(NSWorkspace.shared.notificationCenter, "NSWorkspaceDidWakeNotification", .significantTimeChange)
        #else
        observe(.default, "UIApplicationSignificantTimeChangeNotification", .significantTimeChange)
        #endif
    }

    private func observe(_ center: NotificationCenter, _ name: String, _ kind: ClockChangeKind) {
        let token = center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.tokens.isEmpty else { return }
                self.handler(kind)
            }
        }
        tokens.append((center, token))
    }

    func invalidate() {
        for (center, token) in tokens { center.removeObserver(token) }
        tokens.removeAll()
    }

    isolated deinit { invalidate() }
}
#endif
