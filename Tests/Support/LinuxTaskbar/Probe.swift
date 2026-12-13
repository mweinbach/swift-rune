import Foundation
@testable import Rune

/// Controlled by test.py. Each instance uses its own session-bus connection and has no UI loop.
@main
struct LauncherProbe {
    static func main() {
        let taskbar = LinuxTaskbar()
        taskbar.setDesktopID("dev.rune.BadgeProbe.desktop")
        taskbar.setMultiprocess(true)
        while let command = readLine() {
            let args = command.split(separator: " ").map(String.init)
            switch args.first {
            case "set":
                guard args.count == 4, let window = UInt64(args[1]), let count = UInt32(args[2]),
                      let progress = TaskbarProgress(rawValue: args[3]) else { fatalError(command) }
                taskbar.set(window, state: TaskbarState(progress: progress, badgeCount: count))
            case "remove":
                guard args.count == 2, let window = UInt64(args[1]) else { fatalError(command) }
                taskbar.remove(window)
            case "single": taskbar.setMultiprocess(false)
            case "multi": taskbar.setMultiprocess(true)
            case "quit": return
            default: fatalError(command)
            }
        }
    }
}
